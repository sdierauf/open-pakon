import Foundation
import PakonProto
import PakonScan

public struct VirtualScannerConfig: Sendable {
    public var model: ScannerModel
    public var eepromSections: [(String, [UInt8])]
    public var filmRawData: Data
    public var leadWhiteChunks: Int
    public var trailWhiteChunks: Int
    public var dxBlocks: [[UInt8]]
    public var chunkBytes: Int
    public var ejectClearAfterPolls: Int
    public var paceChunkDelayMs: UInt32
    public var paceChunkLimit: Int
    public var dxEveryChunks: Int

    public init(
        model: ScannerModel = .f135Plus,
        eepromSections: [(String, [UInt8])],
        filmRawData: Data,
        leadWhiteChunks: Int = 6,
        trailWhiteChunks: Int = 28,
        dxBlocks: [[UInt8]] = [],
        chunkBytes: Int = Calib.chunkBytes,
        ejectClearAfterPolls: Int = 4,
        paceChunkDelayMs: UInt32 = 0,
        paceChunkLimit: Int = 0,
        dxEveryChunks: Int = 8
    ) {
        self.model = model
        self.eepromSections = eepromSections
        self.filmRawData = filmRawData
        self.leadWhiteChunks = leadWhiteChunks
        self.trailWhiteChunks = trailWhiteChunks
        self.dxBlocks = dxBlocks
        self.chunkBytes = max(2, chunkBytes)
        self.ejectClearAfterPolls = max(0, ejectClearAfterPolls)
        self.paceChunkDelayMs = paceChunkDelayMs
        self.paceChunkLimit = max(0, paceChunkLimit)
        self.dxEveryChunks = max(1, dxEveryChunks)
    }

    public static func loadEepromSections(from dir: URL) -> [(String, [UInt8])] {
        EEPROMReader.sections.compactMap { name, _, _ in
            let url = dir.appendingPathComponent(EEPROMReader.filename(for: name))
            guard let data = try? Data(contentsOf: url) else { return nil }
            return (name, [UInt8](data))
        }
    }

    private static func hexToData(_ hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
            i += 2
        }
        return out
    }

    public static func loadDxBlocks(fromHexFile url: URL) -> [[UInt8]] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var blocks: [[UInt8]] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let clean = line.trimmingCharacters(in: .whitespaces)
            if clean.isEmpty || clean.hasPrefix("#") { continue }
            guard let data = hexToData(clean) else { continue }
            let bytes = [UInt8](data)
            if bytes.count == DX.replyLen {
                blocks.append(bytes)
            } else if bytes.count == DX.replyLen + 4, bytes[0] == PacketType.read.rawValue {
                blocks.append(Array(bytes[4..<(4 + DX.replyLen)]))
            }
        }
        return blocks
    }
}

public final class VirtualPakonLink: PakonLink, @unchecked Sendable {
    public let config: VirtualScannerConfig

    private let lock = NSLock()
    private let sectionMap: [String: [UInt8]]
    private let whiteChunk: Data
    private var lastReply: [UInt8] = []
    private var streamCursor = 0
    private var totalFilmChunks = 0
    private var sensorPolls = 0
    private var dxIndex = 0
    private var hostEventPending = false
    private var lowEventStatus: UInt8 = 0
    private var streamActive = false

    public init(config: VirtualScannerConfig) {
        self.config = config
        var map: [String: [UInt8]] = [:]
        for (name, bytes) in config.eepromSections {
            map[name] = bytes
        }
        self.sectionMap = map

        let sampleCount = config.chunkBytes / 2
        var white = [UInt16](repeating: 0xF000, count: sampleCount)
        self.whiteChunk = white.withUnsafeMutableBytes { Data($0) }
        self.totalFilmChunks = (config.filmRawData.count + config.chunkBytes - 1) / config.chunkBytes
    }

    public func startImageStream(chunk: Int, depth: Int) throws {
        lock.lock()
        streamActive = true
        lock.unlock()
    }

    public func stopImageStream() {
        lock.lock()
        streamActive = false
        lock.unlock()
    }

    public func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data {
        // EEPROM select (0x40, 0xA4, value=0x00A5, index=0x1234)
        if xfer.requestType == 0x40 && xfer.request == 0xA4 {
            return Data()
        }
        // EEPROM read (0xC0, 0xA9, value=offset, index=0x1234, length=size)
        if xfer.requestType == 0xC0 && xfer.request == 0xA9 {
            let offset = Int(xfer.value)
            let length = Int(xfer.length)
            for (name, baseOffset, sectionLen) in EEPROMReader.sections {
                let start = Int(baseOffset)
                let end = start + sectionLen
                if offset >= start && offset < end, let bytes = sectionMap[name] {
                    let rel = offset - start
                    guard rel < bytes.count else { return Data() }
                    let avail = min(length, bytes.count - rel)
                    return Data(bytes[rel..<(rel + avail)])
                }
            }
            return Data()
        }
        return Data()
    }

    public func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
        let bytes = [UInt8](wire)
        let f = try Frame.parse(bytes)
        let addr = f.addr

        lock.lock()
        defer { lock.unlock() }

        let isPlus = (config.model == .f135Plus)
        let lowAddr = isPlus ? BusAddress.picLPlus.rawValue : BusAddress.picL.rawValue

        if f.rawType == PacketType.readStatus.rawValue {
            if addr == BusAddress.host.rawValue {
                let flags: UInt8 = hostEventPending ? PakonConstants.hostFlagEvent : 0
                lastReply = [PacketType.readStatus.rawValue, 2, addr, flags]
            } else {
                lastReply = [PacketType.readStatus.rawValue, 2, addr, 0x00]
            }
            return bytes.count
        }

        if f.rawType == PacketType.read.rawValue {
            let reg = f.data.count >= 3 ? f.data[2] : 0
            if reg == 0x02 {
                if addr == lowAddr, lowEventStatus != 0 {
                    lastReply = [PacketType.read.rawValue, 3, addr, 0x80, lowEventStatus]
                    lowEventStatus = 0
                    hostEventPending = false
                } else {
                    lastReply = [PacketType.read.rawValue, 3, addr, 0x00, 0x00]
                }
            } else if reg == 0x90 {
                let payload: [UInt8]
                if dxIndex < config.dxBlocks.count {
                    payload = config.dxBlocks[dxIndex]
                    dxIndex += 1
                } else {
                    payload = [UInt8](repeating: 0, count: DX.replyLen)
                }
                lastReply = [PacketType.read.rawValue, UInt8(2 + payload.count), addr, 0x00] + payload
            } else if reg == 0x83 {
                lastReply = [PacketType.read.rawValue, 3, addr, 0x00, PakonConstants.lampStable]
            } else if reg == 0x88 {
                let raw = Int16((40.0 * 16.0).rounded())
                let lo = UInt8(truncatingIfNeeded: raw & 0xFF)
                let hi = UInt8(truncatingIfNeeded: (raw >> 8) & 0xFF)
                lastReply = [PacketType.read.rawValue, 6, addr, 0x00, lo, hi, 0xCD, 0x01]
            } else if reg == 0x93 {
                sensorPolls += 1
                let levels: [UInt8] = sensorPolls <= config.ejectClearAfterPolls
                    ? [40, 40, 40, 40]
                    : [200, 200, 200, 200]
                lastReply = [PacketType.read.rawValue, 6, addr, 0x00] + levels
            } else {
                let n = f.data.count >= 2 ? Int(f.data[1]) : 1
                lastReply = [PacketType.read.rawValue, UInt8(2 + n), addr, 0x00] + [UInt8](repeating: 0, count: n)
            }
            return bytes.count
        }

        // Presence probes: [addr, 0, 0]
        if f.rawType == PacketType.command.rawValue && f.data == [addr, 0, 0] {
            let isPresent: Bool
            if addr == BusAddress.bootPicMPlus.rawValue || addr == BusAddress.bootPicM.rawValue {
                isPresent = false
            } else if addr == BusAddress.picMPlus.rawValue {
                isPresent = isPlus
            } else if addr == BusAddress.picM.rawValue {
                isPresent = !isPlus
            } else {
                isPresent = false
            }
            lastReply = [PacketType.response.rawValue, 2, addr, isPresent ? 0x00 : 0x01]
            return bytes.count
        }

        // All other commands / writes succeed with ACK.
        lastReply = [PacketType.response.rawValue, 2, addr, 0x00]
        return bytes.count
    }

    public func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
        lock.lock()
        let reply = lastReply
        lock.unlock()
        guard !reply.isEmpty else { throw ScanError.timeout }
        return Data(reply.prefix(maxLength))
    }

    public func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int {
        lock.lock()
        let idx = streamCursor
        let leadEnd = config.leadWhiteChunks
        let filmEnd = leadEnd + totalFilmChunks
        let totalChunks = filmEnd + config.trailWhiteChunks
        guard idx < totalChunks else {
            lock.unlock()
            throw ScanError.timeout
        }
        streamCursor += 1

        if idx >= leadEnd && idx < filmEnd && dxIndex < config.dxBlocks.count && !hostEventPending {
            let filmIdx = idx - leadEnd
            if filmIdx > 0 && filmIdx % config.dxEveryChunks == 0 {
                hostEventPending = true
                lowEventStatus = 0x20
            }
        }
        lock.unlock()

        let delayMs = config.paceChunkDelayMs
        if delayMs > 0 && (config.paceChunkLimit == 0 || idx < config.paceChunkLimit) {
            usleep(delayMs * 1000)
        }

        let chunk: Data
        if idx < leadEnd || idx >= filmEnd {
            chunk = whiteChunk
        } else {
            let filmIdx = idx - leadEnd
            let start = filmIdx * config.chunkBytes
            let end = min(start + config.chunkBytes, config.filmRawData.count)
            chunk = config.filmRawData.subdata(in: start..<end)
        }

        let n = min(chunk.count, buffer.count)
        if n > 0, let base = buffer.baseAddress {
            _ = chunk.withUnsafeBytes { memcpy(base, $0.baseAddress!, n) }
        }
        return n
    }
}
