import Foundation
import PakonProto

public struct LinkSessionManifest: Codable, Equatable, Sendable {
    public var version: Int
    public var recordedAt: String
    public var scannerModel: String?
    public var serial: UInt32?
    public var coldDetected: Bool
    public var firmwareLoaded: Bool
    public var firmwareSource: String?
    public var notes: String?

    public init(
        version: Int = 1,
        recordedAt: String = LinkTraceRecorder.isoTimestamp(),
        scannerModel: String? = nil,
        serial: UInt32? = nil,
        coldDetected: Bool = false,
        firmwareLoaded: Bool = false,
        firmwareSource: String? = nil,
        notes: String? = nil
    ) {
        self.version = version
        self.recordedAt = recordedAt
        self.scannerModel = scannerModel
        self.serial = serial
        self.coldDetected = coldDetected
        self.firmwareLoaded = firmwareLoaded
        self.firmwareSource = firmwareSource
        self.notes = notes
    }
}

public struct LinkTraceEvent: Codable, Equatable, Sendable {
    public var t: Double
    public var op: String
    public var kind: String?
    public var source: String?
    public var reqType: UInt8?
    public var req: UInt8?
    public var val: UInt16?
    public var idx: UInt16?
    public var len: Int?
    public var maxLen: Int?
    public var chunk: Int?
    public var depth: Int?
    public var tx: String?
    public var rx: String?
    public var offset: UInt64?
    public var n: Int?
    public var err: String?

    public init(
        t: Double,
        op: String,
        kind: String? = nil,
        source: String? = nil,
        reqType: UInt8? = nil,
        req: UInt8? = nil,
        val: UInt16? = nil,
        idx: UInt16? = nil,
        len: Int? = nil,
        maxLen: Int? = nil,
        chunk: Int? = nil,
        depth: Int? = nil,
        tx: String? = nil,
        rx: String? = nil,
        offset: UInt64? = nil,
        n: Int? = nil,
        err: String? = nil
    ) {
        self.t = t
        self.op = op
        self.kind = kind
        self.source = source
        self.reqType = reqType
        self.req = req
        self.val = val
        self.idx = idx
        self.len = len
        self.maxLen = maxLen
        self.chunk = chunk
        self.depth = depth
        self.tx = tx
        self.rx = rx
        self.offset = offset
        self.n = n
        self.err = err
    }
}

enum LinkTraceEncoding {
    static func bytesToHex(_ bytes: [UInt8]) -> String {
        if bytes.isEmpty { return "" }
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8](repeating: 0, count: bytes.count * 2)
        for i in 0..<bytes.count {
            let b = bytes[i]
            out[2 * i] = digits[Int(b >> 4)]
            out[2 * i + 1] = digits[Int(b & 0x0F)]
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func dataToHex(_ data: Data) -> String {
        if data.isEmpty { return "" }
        return data.withUnsafeBytes { raw in
            let digits = Array("0123456789abcdef".utf8)
            var out = [UInt8](repeating: 0, count: raw.count * 2)
            for i in 0..<raw.count {
                let b = raw[i]
                out[2 * i] = digits[Int(b >> 4)]
                out[2 * i + 1] = digits[Int(b & 0x0F)]
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    static func hexToData(_ hex: String) -> Data? {
        if hex.isEmpty { return Data() }
        let utf8 = Array(hex.utf8)
        guard utf8.count % 2 == 0 else { return nil }
        var out = [UInt8](repeating: 0, count: utf8.count / 2)
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            case 65...70: return c - 55
            default: return nil
            }
        }
        for i in 0..<out.count {
            guard let hi = nibble(utf8[2 * i]), let lo = nibble(utf8[2 * i + 1]) else {
                return nil
            }
            out[i] = (hi << 4) | lo
        }
        return Data(out)
    }

    static func encodeError(_ error: Error) -> String {
        if let se = error as? ScanError {
            switch se {
            case .timeout: return "timeout"
            case .stall: return "stall"
            case .noDevice: return "noDevice"
            case .proto(let s): return "proto:\(s)"
            case .status(let s): return String(format: "status:0x%02x", s)
            case .param(let s): return "param:\(s)"
            case .usb(let s): return "usb:\(s)"
            case .lamp(let f):
                if let f { return String(format: "lamp:0x%02x", f) }
                return "lamp:none"
            }
        }
        return "usb:\(error.localizedDescription)"
    }

    static func decodeError(_ s: String) -> ScanError {
        if s == "timeout" { return .timeout }
        if s == "stall" { return .stall }
        if s == "noDevice" { return .noDevice }
        if s.hasPrefix("proto:") { return .proto(String(s.dropFirst(6))) }
        if s.hasPrefix("param:") { return .param(String(s.dropFirst(6))) }
        if s.hasPrefix("usb:") { return .usb(String(s.dropFirst(4))) }
        if s.hasPrefix("status:") {
            let body = String(s.dropFirst(7)).replacingOccurrences(of: "0x", with: "")
            return .status(UInt8(body, radix: 16) ?? 0xFF)
        }
        if s.hasPrefix("lamp:") {
            let body = String(s.dropFirst(5))
            if body == "none" { return .lamp(nil) }
            let hex = body.replacingOccurrences(of: "0x", with: "")
            return .lamp(UInt8(hex, radix: 16))
        }
        return .usb(s)
    }
}

public final class LinkTraceRecorder: @unchecked Sendable {
    public let directory: URL
    public let manifestURL: URL
    public let wireURL: URL
    public let imageURL: URL
    public let maxImageBytes: UInt64?

    private let lock = NSLock()
    private let startUptime: TimeInterval
    private let encoder = JSONEncoder()
    private let prettyEncoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()
    private let wireHandle: FileHandle
    private let imageHandle: FileHandle
    private var imageOffset: UInt64 = 0
    private var manifest: LinkSessionManifest

    public static func isoTimestamp() -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt.string(from: Date())
    }

    public init(
        directory: URL,
        maxImageBytes: UInt64? = nil,
        initialManifest: LinkSessionManifest = LinkSessionManifest()
    ) throws {
        self.directory = directory
        self.manifestURL = directory.appendingPathComponent("manifest.json")
        self.wireURL = directory.appendingPathComponent("wire.jsonl")
        self.imageURL = directory.appendingPathComponent("image.bin")
        self.maxImageBytes = maxImageBytes
        self.startUptime = ProcessInfo.processInfo.systemUptime
        self.manifest = initialManifest

        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: wireURL.path) {
            fm.createFile(atPath: wireURL.path, contents: nil)
        }
        if !fm.fileExists(atPath: imageURL.path) {
            fm.createFile(atPath: imageURL.path, contents: nil)
        }
        self.wireHandle = try FileHandle(forWritingTo: wireURL)
        self.imageHandle = try FileHandle(forWritingTo: imageURL)
        self.wireHandle.seekToEndOfFile()
        self.imageOffset = self.imageHandle.seekToEndOfFile()

        try writeManifestLocked()
    }

    deinit {
        flush()
        try? wireHandle.close()
        try? imageHandle.close()
    }

    public func currentTime() -> Double {
        max(0, ProcessInfo.processInfo.systemUptime - startUptime)
    }

    public func currentManifest() -> LinkSessionManifest {
        lock.lock()
        defer { lock.unlock() }
        return manifest
    }

    public func updateManifest(_ body: (inout LinkSessionManifest) -> Void) {
        lock.lock()
        body(&manifest)
        try? writeManifestLocked()
        lock.unlock()
    }

    private func writeManifestLocked() throws {
        let data = try prettyEncoder.encode(manifest)
        try data.write(to: manifestURL, options: .atomic)
    }

    public func recordEvent(_ event: LinkTraceEvent) {
        lock.lock()
        defer { lock.unlock() }
        guard var data = try? encoder.encode(event) else { return }
        data.append(0x0A)
        try? wireHandle.write(contentsOf: data)
    }

    public func recordImageChunk(_ data: Data) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let off = imageOffset
        guard !data.isEmpty else { return off }
        if let cap = maxImageBytes {
            if imageOffset >= cap {
                return off
            }
            let remaining = Int(min(UInt64(data.count), cap - imageOffset))
            if remaining > 0 {
                let slice = remaining == data.count ? data : data.prefix(remaining)
                try? imageHandle.write(contentsOf: slice)
                imageOffset &+= UInt64(slice.count)
            }
        } else {
            try? imageHandle.write(contentsOf: data)
            imageOffset &+= UInt64(data.count)
        }
        return off
    }

    public func flush() {
        lock.lock()
        defer { lock.unlock() }
        try? wireHandle.synchronize()
        try? imageHandle.synchronize()
    }
}

public final class RecordingPakonLink: PakonLink {
    public let inner: PakonLink
    public let recorder: LinkTraceRecorder

    public init(inner: PakonLink, recorder: LinkTraceRecorder) {
        self.inner = inner
        self.recorder = recorder
    }

    public func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
        let t = recorder.currentTime()
        let tx = LinkTraceEncoding.dataToHex(wire)
        do {
            let n = try inner.sendCmd(wire, timeoutMs: timeoutMs)
            recorder.recordEvent(LinkTraceEvent(t: t, op: "sendCmd", len: wire.count, tx: tx, n: n))
            return n
        } catch {
            recorder.recordEvent(LinkTraceEvent(t: t, op: "sendCmd", len: wire.count, tx: tx, err: LinkTraceEncoding.encodeError(error)))
            throw error
        }
    }

    public func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
        let t = recorder.currentTime()
        do {
            let d = try inner.recvCmd(maxLength: maxLength, timeoutMs: timeoutMs)
            recorder.recordEvent(LinkTraceEvent(t: t, op: "recvCmd", maxLen: maxLength, rx: LinkTraceEncoding.dataToHex(d), n: d.count))
            return d
        } catch {
            recorder.recordEvent(LinkTraceEvent(t: t, op: "recvCmd", maxLen: maxLength, err: LinkTraceEncoding.encodeError(error)))
            throw error
        }
    }

    public func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int {
        let t = recorder.currentTime()
        do {
            let n = try inner.recvImage(into: buffer, timeoutMs: timeoutMs)
            let chunk: Data
            if n > 0, let base = buffer.baseAddress {
                chunk = Data(bytes: base, count: n)
            } else {
                chunk = Data()
            }
            let off = recorder.recordImageChunk(chunk)
            recorder.recordEvent(LinkTraceEvent(t: t, op: "recvImage", len: n, offset: off, n: n))
            return n
        } catch {
            recorder.recordEvent(LinkTraceEvent(t: t, op: "recvImage", err: LinkTraceEncoding.encodeError(error)))
            throw error
        }
    }

    public func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data {
        let t = recorder.currentTime()
        let tx = xfer.data.isEmpty ? nil : LinkTraceEncoding.bytesToHex(xfer.data)
        do {
            let d = try inner.control(xfer, timeoutMs: timeoutMs)
            recorder.recordEvent(LinkTraceEvent(
                t: t,
                op: "control",
                reqType: xfer.requestType,
                req: xfer.request,
                val: xfer.value,
                idx: xfer.index,
                len: Int(xfer.length),
                tx: tx,
                rx: LinkTraceEncoding.dataToHex(d),
                n: d.count
            ))
            return d
        } catch {
            recorder.recordEvent(LinkTraceEvent(
                t: t,
                op: "control",
                reqType: xfer.requestType,
                req: xfer.request,
                val: xfer.value,
                idx: xfer.index,
                len: Int(xfer.length),
                tx: tx,
                err: LinkTraceEncoding.encodeError(error)
            ))
            throw error
        }
    }

    public func startImageStream(chunk: Int, depth: Int) throws {
        let t = recorder.currentTime()
        do {
            try inner.startImageStream(chunk: chunk, depth: depth)
            recorder.recordEvent(LinkTraceEvent(t: t, op: "startImageStream", chunk: chunk, depth: depth))
        } catch {
            recorder.recordEvent(LinkTraceEvent(t: t, op: "startImageStream", chunk: chunk, depth: depth, err: LinkTraceEncoding.encodeError(error)))
            throw error
        }
    }

    public func stopImageStream() {
        let t = recorder.currentTime()
        inner.stopImageStream()
        recorder.recordEvent(LinkTraceEvent(t: t, op: "stopImageStream"))
    }
}

public final class LinkTraceReplayer: @unchecked Sendable {
    public let directory: URL
    public let manifest: LinkSessionManifest
    public let events: [LinkTraceEvent]

    private let lock = NSLock()
    private let imageHandle: FileHandle?
    private let imageSize: UInt64
    private var cursor = 0

    public init(directory: URL) throws {
        self.directory = directory
        let manifestURL = directory.appendingPathComponent("manifest.json")
        let wireURL = directory.appendingPathComponent("wire.jsonl")
        let imageURL = directory.appendingPathComponent("image.bin")

        let manifestData = try Data(contentsOf: manifestURL)
        self.manifest = try JSONDecoder().decode(LinkSessionManifest.self, from: manifestData)

        let wireText = try String(contentsOf: wireURL, encoding: .utf8)
        let dec = JSONDecoder()
        var parsed: [LinkTraceEvent] = []
        for line in wireText.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            parsed.append(try dec.decode(LinkTraceEvent.self, from: Data(trimmed.utf8)))
        }
        self.events = parsed

        if FileManager.default.fileExists(atPath: imageURL.path) {
            let fh = try FileHandle(forReadingFrom: imageURL)
            self.imageHandle = fh
            self.imageSize = fh.seekToEndOfFile()
            fh.seek(toFileOffset: 0)
        } else {
            self.imageHandle = nil
            self.imageSize = 0
        }
    }

    deinit {
        try? imageHandle?.close()
    }

    public var currentCursor: Int {
        lock.lock()
        defer { lock.unlock() }
        return cursor
    }

    public func reset() {
        lock.lock()
        cursor = 0
        lock.unlock()
    }

    func nextEvent(expectedOp: String) throws -> LinkTraceEvent {
        lock.lock()
        defer { lock.unlock() }
        // Skip session-level boundary events (open/close/firmware) when advancing wire ops.
        while cursor < events.count {
            let op = events[cursor].op
            if op == "open" || op == "close" || op == "firmware" {
                cursor += 1
                continue
            }
            break
        }
        guard cursor < events.count else {
            throw ScanError.proto("replay exhausted at cursor \(cursor), expected \(expectedOp)")
        }
        let ev = events[cursor]
        guard ev.op == expectedOp else {
            throw ScanError.proto("replay mismatch at cursor \(cursor): expected \(expectedOp), got \(ev.op)")
        }
        cursor += 1
        return ev
    }

    func skipBoundaryEvents(matching ops: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        while cursor < events.count, ops.contains(events[cursor].op) {
            cursor += 1
        }
    }

    func readImage(offset: UInt64, length: Int) throws -> Data {
        guard length > 0 else { return Data() }
        lock.lock()
        defer { lock.unlock() }
        guard let fh = imageHandle else {
            throw ScanError.usb("replay image.bin missing")
        }
        guard offset + UInt64(length) <= imageSize else {
            throw ScanError.usb("replay image.bin truncated at offset \(offset) len \(length) (size \(imageSize))")
        }
        try fh.seek(toOffset: offset)
        let data = try fh.read(upToCount: length) ?? Data()
        guard data.count == length else {
            throw ScanError.usb("replay short read from image.bin: expected \(length), got \(data.count)")
        }
        return data
    }
}

public final class ReplayingPakonLink: PakonLink {
    public let replayer: LinkTraceReplayer
    public let strictCommandMatch: Bool

    public init(replayer: LinkTraceReplayer, strictCommandMatch: Bool = true) {
        self.replayer = replayer
        self.strictCommandMatch = strictCommandMatch
    }

    public convenience init(directory: URL, strictCommandMatch: Bool = true) throws {
        self.init(replayer: try LinkTraceReplayer(directory: directory), strictCommandMatch: strictCommandMatch)
    }

    public func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
        let ev = try replayer.nextEvent(expectedOp: "sendCmd")
        if strictCommandMatch, let recordedTx = ev.tx {
            let actualTx = LinkTraceEncoding.dataToHex(wire)
            if actualTx != recordedTx {
                throw ScanError.proto("replay mismatch sendCmd: expected \(recordedTx), got \(actualTx)")
            }
        }
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        return ev.n ?? wire.count
    }

    public func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
        let ev = try replayer.nextEvent(expectedOp: "recvCmd")
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        guard let rx = ev.rx, let data = LinkTraceEncoding.hexToData(rx) else {
            throw ScanError.proto("replay invalid recvCmd rx hex")
        }
        return data
    }

    public func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int {
        let ev = try replayer.nextEvent(expectedOp: "recvImage")
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        let len = ev.len ?? ev.n ?? 0
        if len == 0 { return 0 }
        guard let offset = ev.offset else {
            throw ScanError.proto("replay recvImage missing offset")
        }
        let data = try replayer.readImage(offset: offset, length: len)
        let n = min(data.count, buffer.count)
        if n > 0, let base = buffer.baseAddress {
            _ = data.withUnsafeBytes { memcpy(base, $0.baseAddress!, n) }
        }
        return n
    }

    public func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data {
        let ev = try replayer.nextEvent(expectedOp: "control")
        if strictCommandMatch {
            if let rt = ev.reqType, rt != xfer.requestType {
                throw ScanError.proto(String(format: "replay mismatch control reqType: expected 0x%02x, got 0x%02x", rt, xfer.requestType))
            }
            if let r = ev.req, r != xfer.request {
                throw ScanError.proto(String(format: "replay mismatch control req: expected 0x%02x, got 0x%02x", r, xfer.request))
            }
            if let v = ev.val, v != xfer.value {
                throw ScanError.proto(String(format: "replay mismatch control val: expected 0x%04x, got 0x%04x", v, xfer.value))
            }
            if let i = ev.idx, i != xfer.index {
                throw ScanError.proto(String(format: "replay mismatch control idx: expected 0x%04x, got 0x%04x", i, xfer.index))
            }
            let actualTx = xfer.data.isEmpty ? nil : LinkTraceEncoding.bytesToHex(xfer.data)
            if ev.tx != actualTx {
                throw ScanError.proto("replay mismatch control tx: expected \(ev.tx ?? "nil"), got \(actualTx ?? "nil")")
            }
        }
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        guard let rx = ev.rx, let data = LinkTraceEncoding.hexToData(rx) else {
            return Data()
        }
        return data
    }

    public func startImageStream(chunk: Int, depth: Int) throws {
        let ev = try replayer.nextEvent(expectedOp: "startImageStream")
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
    }

    public func stopImageStream() {
        _ = try? replayer.nextEvent(expectedOp: "stopImageStream")
    }
}
