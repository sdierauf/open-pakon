import Foundation
import Testing
import PakonTestFixtures
@testable import PakonProto
@testable import PakonUSB
@testable import PakonScan

final class MockAsyncPipe: AsyncBulkPipe, @unchecked Sendable {
    let maxPacketSize: Int
    private let callbackQueue = DispatchQueue(label: "MockAsyncPipe.cb", qos: .userInteractive)
    var started = false
    var stopped = false
    var clearedHalt = 0
    var aborted = 0
    var queue: [(status: USBError?, data: [UInt8], partialCancel: Bool)] = []
    var inFlight: [(idx: Int, ptr: UnsafeMutablePointer<UInt8>, cb: @Sendable (AsyncReadCompletion) -> Void)] = []

    init(maxPacketSize: Int = 512) {
        self.maxPacketSize = maxPacketSize
    }

    func startAsync() throws(USBError) { started = true }
    func stopAsync() { stopped = true }
    func abortPipe() {
        aborted += 1
        let pending = inFlight
        inFlight.removeAll()
        for item in pending {
            item.cb(AsyncReadCompletion(bufferIndex: item.idx, status: .timeout, actualLength: 0))
        }
    }
    func clearHalt() { clearedHalt += 1 }

    func submitRead(
        bufferIndex: Int,
        pointer: UnsafeMutablePointer<UInt8>,
        length: Int,
        timeoutMs: UInt32,
        onComplete: @escaping @Sendable (AsyncReadCompletion) -> Void
    ) -> USBError? {
        if !queue.isEmpty {
            let next = queue.removeFirst()
            let n = min(next.data.count, length)
            if n > 0 {
                _ = next.data.withUnsafeBytes { memcpy(pointer, $0.baseAddress!, n) }
            }
            callbackQueue.async {
                onComplete(AsyncReadCompletion(bufferIndex: bufferIndex, status: next.status, actualLength: n, cancelledWithPartial: next.partialCancel))
            }
        } else {
            inFlight.append((bufferIndex, pointer, onComplete))
        }
        return nil
    }
}

final class SimLink: PakonLink {
    var sent: [[UInt8]] = []
    var imageQueue: [Result<Data, ScanError>] = []
    var busyPollsRemaining = 0
    var statusCodeSequence: [UInt8] = []
    var hostEventPending = false
    var lowEventStatus: UInt8 = 0
    var dxBlockReply: [UInt8]? = nil
    var lampFlags: UInt8 = PakonConstants.lampStable
    var lampTempSeq: [Double] = [40.0]
    var sensorLevels: [UInt8] = [190, 200, 190, 200]
    var isPlus = false
    var bootPresent = false
    var lastSentReply: [UInt8] = []
    var streamStarted = 0
    var streamStopped = 0
    var onSendCmd: ((Frame, Int) throws -> Void)? = nil

    private var tempIdx = 0

    func startImageStream(chunk: Int, depth: Int) throws { streamStarted += 1 }
    func stopImageStream() { streamStopped += 1 }

    func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data {
        try USBPolicy.checkRequest(bmRequestType: xfer.requestType, request: xfer.request)
        return Data()
    }

    func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int {
        guard !imageQueue.isEmpty else { throw ScanError.timeout }
        let next = imageQueue.removeFirst()
        switch next {
        case .failure(let e): throw e
        case .success(let d):
            let n = min(d.count, buffer.count)
            if n > 0, let base = buffer.baseAddress {
                _ = d.withUnsafeBytes { memcpy(base, $0.baseAddress!, n) }
            }
            return n
        }
    }

    func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
        let bytes = [UInt8](wire)
        sent.append(bytes)
        let f = try Frame.parse(bytes)
        let addr = f.addr
        if let hook = onSendCmd {
            try hook(f, sent.count)
        }

        if f.rawType == PacketType.readStatus.rawValue {
            if addr == BusAddress.host.rawValue {
                let flags: UInt8 = hostEventPending ? PakonConstants.hostFlagEvent : 0
                lastSentReply = [3, 2, addr, flags]
            } else if busyPollsRemaining > 0 {
                busyPollsRemaining -= 1
                lastSentReply = [3, 2, addr, 0x01]
            } else {
                lastSentReply = [3, 2, addr, 0x00]
            }
            return bytes.count
        }

        if f.rawType == PacketType.read.rawValue {
            let reg = f.data.count >= 3 ? f.data[2] : 0
            if reg == 0x02 {
                if addr == (isPlus ? BusAddress.picLPlus.rawValue : BusAddress.picL.rawValue), lowEventStatus != 0 {
                    lastSentReply = [1, 3, addr, 0x80, lowEventStatus]
                    lowEventStatus = 0
                    hostEventPending = false
                } else {
                    lastSentReply = [1, 3, addr, 0x00, 0x00]
                }
            } else if reg == 0x90 {
                let payload = dxBlockReply ?? [UInt8](repeating: 0, count: DX.replyLen)
                lastSentReply = [1, UInt8(2 + payload.count), addr, 0x00] + payload
            } else if reg == 0x83 {
                lastSentReply = [1, 3, addr, 0x00, lampFlags]
            } else if reg == 0x88 {
                let temp = lampTempSeq[min(tempIdx, lampTempSeq.count - 1)]
                tempIdx += 1
                let raw = Int16((temp * 16.0).rounded())
                let lo = UInt8(bitPattern: Int8(truncatingIfNeeded: raw & 0xFF))
                let hi = UInt8(bitPattern: Int8(truncatingIfNeeded: (raw >> 8) & 0xFF))
                lastSentReply = [1, 6, addr, 0x00, lo, hi, 0xCD, 0x01]
            } else if reg == 0x93 {
                lastSentReply = [1, 6, addr, 0x00] + sensorLevels
            } else {
                let n = f.data.count >= 2 ? Int(f.data[1]) : 1
                lastSentReply = [1, UInt8(2 + n), addr, 0x00] + [UInt8](repeating: 0, count: n)
            }
            return bytes.count
        }

        // Command or Write
        if f.rawType == PacketType.command.rawValue && f.data == [addr, 0, 0] {
            // Presence probe
            let isPresent: Bool
            if addr == BusAddress.bootPicMPlus.rawValue || addr == BusAddress.bootPicM.rawValue {
                isPresent = bootPresent
            } else if addr == BusAddress.picMPlus.rawValue {
                isPresent = isPlus
            } else if addr == BusAddress.picM.rawValue {
                isPresent = !isPlus
            } else {
                isPresent = false
            }
            lastSentReply = [7, 2, addr, isPresent ? 0 : 1]
            return bytes.count
        }

        let st = statusCodeSequence.isEmpty ? 0 : statusCodeSequence.removeFirst()
        lastSentReply = [7, 2, addr, st]
        return bytes.count
    }

    func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
        Data(lastSentReply.prefix(maxLength))
    }
}

final class CaptureTap: LiveTap {
    var info: LiveInfo?
    var bytes = Data()
    func configure(_ info: LiveInfo) { self.info = info }
    func push(_ bytes: Data) { self.bytes.append(bytes) }
}

@Suite("Scan and USB")
struct ScanTests {
    private var repoRoot: URL { TestFixtures.repoRoot }

    @Test func usbPolicyAndChunkAlignment() throws {
        #expect(USBPolicy.alignChunkSize(513, maxPacketSize: 512) == 1024)
        #expect(USBPolicy.alignChunkSize(20480, maxPacketSize: 512) == 20480)
        #expect(USBPolicy.alignChunkSize(1, maxPacketSize: 0) == 1)

        #expect(throws: USBError.self) { try USBPolicy.checkRequest(bmRequestType: 0x40, request: 0xA2) }
        #expect(throws: USBError.self) { try USBPolicy.checkRequest(bmRequestType: 0xC0, request: 0xA2) }
        #expect(throws: USBError.self) { try USBPolicy.checkRequest(bmRequestType: 0x60, request: 0xA0) }
        try USBPolicy.checkRequest(bmRequestType: 0x00, request: 0xA2)
        try USBPolicy.checkRequest(bmRequestType: 0x40, request: 0xA0)
    }

    @Test func ringStreamLeftoverAndDeferredStall() throws {
        let pipe = MockAsyncPipe(maxPacketSize: 512)
        pipe.queue = [
            (nil, Array(0..<200), false),
            (.stall, Array(200..<210), false),
        ]
        let ring = try RingStream(pipe: pipe, chunkSize: 512, depth: 1)
        defer { ring.stop() }

        var buf1 = [UInt8](repeating: 0, count: 120)
        let n1 = try buf1.withUnsafeMutableBytes { try ring.read(into: $0, timeoutMs: 10_000) }
        #expect(n1 == 120)
        #expect(buf1 == Array(0..<120))

        var buf2 = [UInt8](repeating: 0, count: 120)
        let n2 = try buf2.withUnsafeMutableBytes { try ring.read(into: $0, timeoutMs: 10_000) }
        #expect(n2 == 80)
        #expect(Array(buf2[0..<80]) == Array(120..<200))

        // Next read hits the stall URB which had 10 partial bytes -> delivers 10 bytes, defers .stall
        var buf3 = [UInt8](repeating: 0, count: 64)
        let n3 = try buf3.withUnsafeMutableBytes { try ring.read(into: $0, timeoutMs: 10_000) }
        #expect(n3 == 10)
        #expect(Array(buf3[0..<10]) == Array(200..<210))
        #expect(pipe.clearedHalt == 1)

        // Subsequent read surfaces the deferred stall
        #expect(throws: USBError.stall) {
            _ = try buf3.withUnsafeMutableBytes { try ring.read(into: $0, timeoutMs: 10_000) }
        }
    }

    @Test func simCommandRetriesAndBootloaderSafety() throws {
        let sim = SimLink()
        sim.busyPollsRemaining = 3
        sim.statusCodeSequence = [3, 6, 8] // retry 3, retry 6, accept 8

        var seq = FrameSeq()
        seq.writeU8(BusAddress.picL.rawValue, 0x80, 0x01)
        try ScanCommand.runSeq(sim, seq: seq, timeoutMs: 1000)
        #expect(sim.busyPollsRemaining == 0)

        // Zero-send safety abort on bootloader
        let simBoot = SimLink()
        var bad = FrameSeq()
        bad.push(.command, [BusAddress.bootPicL.rawValue, 0, 0x0C])
        #expect(throws: ScanError.self) { try ScanCommand.runSeq(simBoot, seq: bad, timeoutMs: 1000) }
        #expect(simBoot.sent.isEmpty)
    }

    @Test func sessionOpenAndBootloaderRejection() throws {
        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))

        let sim = SimLink()
        let session = try SessionOps.setupSession(sim, eeprom: eeprom, base: 16, ir: true, timeoutMs: 1000, out: { _ in })
        #expect(session.model == .f135)
        #expect(session.ir)

        let simBoot = SimLink()
        simBoot.bootPresent = true
        #expect(throws: ScanError.self) {
            _ = try SessionOps.setupSession(simBoot, eeprom: eeprom, base: 16, ir: true, timeoutMs: 1000, out: { _ in })
        }

        let simPlus = SimLink()
        simPlus.isPlus = true
        #expect(throws: ScanError.self) {
            _ = try SessionOps.setupSession(simPlus, eeprom: eeprom, base: 16, ir: true, timeoutMs: 1000, out: { _ in })
        }
    }

    @Test func waitLampFaultAndSteadyCold() throws {
        let sim = SimLink()
        sim.lampFlags = PakonConstants.lampFault
        sim.lampTempSeq = [28.0]
        #expect(throws: ScanError.lamp(PakonConstants.lampFault)) {
            try ScanCommand.waitLampWithStop(sim, low: 0x20, scn: 0x24, timeoutMs: 100, limitSeconds: 2.0, ignoreFault: false, stop: AtomicFlag(false)) { _, _ in }
        }

        // With ignoreFault, verify hot reject (>= 42 C) immediately
        let simHot = SimLink()
        simHot.lampFlags = PakonConstants.lampFault
        simHot.lampTempSeq = [42.0]
        #expect(throws: ScanError.lamp(PakonConstants.lampFault)) {
            try ScanCommand.waitLampWithStop(simHot, low: 0x20, scn: 0x24, timeoutMs: 100, limitSeconds: 2.0, ignoreFault: true, stop: AtomicFlag(false)) { _, _ in }
        }
    }

    @Test func teardownGuardOnExit() throws {
        let sim = SimLink()
        do {
            var seq = FrameSeq()
            let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)
            _ = TeardownGuard(link: sim, st: st, timeoutMs: 1000)
        }
        // Verify teardown sent SCN 0xA2 after LOW 0x92
        let hasA2 = sim.sent.contains { $0 == [0x04, 0x03, 0x24, 0x00, 0xA2] }
        let has92 = sim.sent.contains { $0 == [0x04, 0x03, 0x20, 0x00, 0x92] }
        #expect(has92 && hasA2)
    }

    @Test func scanLoopLeadTrimAndStripMode() throws {
        func makeChunk(val: UInt16) -> Data {
            var d = Data(count: Calib.chunkBytes)
            d.withUnsafeMutableBytes { raw in
                for i in 0..<(Calib.chunkBytes / 2) {
                    raw.storeBytes(of: val.littleEndian, toByteOffset: 2 * i, as: UInt16.self)
                }
            }
            return d
        }

        let sim = SimLink()
        let white = makeChunk(val: 62000)
        let film = makeChunk(val: 20000)
        // 30 white chunks (exceeds 200-row Lead), then 5 film chunks, then 24 white chunks (end of strip 1), then stop
        sim.imageQueue = Array(repeating: .success(white), count: 30)
            + Array(repeating: .success(film), count: 5)
            + Array(repeating: .success(white), count: Int(Scanner.trailWhite))

        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)
        let stop = AtomicFlag(false)
        var roll = DxRoll()
        let tap = CaptureTap()
        var written = Data()
        let rowBytes = 4096 // 5 chunks = 102400 B -> 25 rows; 200 rows = 819200 B

        let stats = try Scanner.scanLoopWithTap(
            sim,
            st: st,
            writeChunk: { written.append($0) },
            flush: {},
            rowBytes: rowBytes,
            timeoutMs: 100,
            maxBytes: 0,
            white: (Scanner.whiteThreshCode, Scanner.whiteFracCodePct),
            stop: stop,
            roll: &roll,
            strips: nil,
            feedWaitSeconds: 5.0,
            tap: tap,
            out: { _ in }
        )

        #expect(stats.filmSeen)
        #expect(written == tap.bytes)
        #expect(sim.streamStarted == 1 && sim.streamStopped == 1)
    }

    @Test func ejectTailAndPanelLEDs() throws {
        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)

        let sim = SimLink()
        sim.sensorLevels = [200, 200, 200, 200]
        let end = try Transport.ejectTailWith(
            sim, st: st, eeprom: eeprom, timeoutMs: 500,
            minRun: 0.01, maxRun: 2.0, pollInterval: 0.005,
            stop: AtomicFlag(false), out: { _ in }
        )
        #expect(end == .stripOut)
        // Panel ejecting (0x0217) was written
        let hasEjectLed = sim.sent.contains { $0 == [0x02, 0x06, 0x24, 0x03, 0x82, 0x09, 0x17, 0x02] }
        #expect(hasEjectLed)
    }

    @Test func eepromReaderStopsAtFirstFailure() {
        final class MockRomLink: PakonLink {
            var bytes: [UInt8] = (0..<0xC00).map { (i: Int) -> UInt8 in
                UInt8(truncatingIfNeeded: i * 7 + i / 256)
            }
            var selected = false
            var failAt: UInt16? = nil
            var reads: [(UInt16, UInt16)] = []

            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int { 0 }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data { Data() }
            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ x: ControlXfer, timeoutMs: UInt32) throws -> Data {
                if x.requestType == 0x40 && x.request == 0xA4 {
                    selected = true
                    return Data()
                }
                if x.requestType == 0xC0 && x.request == 0xA9 {
                    precondition(selected)
                    selected = false
                    reads.append((x.value, x.length))
                    if failAt == x.value { throw ScanError.timeout }
                    let a = Int(x.value)
                    return Data(bytes[a..<(a + Int(x.length))])
                }
                fatalError("unexpected control")
            }
        }

        let rom1 = MockRomLink()
        let got1 = EEPROMReader.readSections(rom1)
        #expect(got1.error == nil)
        #expect(got1.data.count == 4)
        #expect(got1.data[0].1 == Array(rom1.bytes[0..<398]))
        #expect(got1.data[3].1 == Array(rom1.bytes[0xA00..<(0xA00 + 36)]))

        let rom2 = MockRomLink()
        rom2.failAt = 0x408
        let got2 = EEPROMReader.readSections(rom2)
        #expect(got2.data.count == 2)
        #expect(got2.data[1].1.count == 8)
        #expect(got2.error?.hasPrefix("sectionA_backup: EEPROM read") == true)
    }

    @Test func everyPakscanPassesReplaySafetyCheck() throws {
        let res = repoRoot.appendingPathComponent("resources")
        let dirs = [res, res.appendingPathComponent("f135plus")]
        var count = 0
        for d in dirs {
            let items = try FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)
            for p in items where p.pathExtension == "pakscan" {
                let lines = try ScriptParser.parseFile(p)
                try ScriptParser.checkScript(lines)
                count += 1
            }
        }
        #expect(count >= 6)
    }

    @Test func classifyChunkAndBridgeOpenTimeoutCap() throws {
        var whiteBuf = [UInt8](repeating: 0, count: 1024)
        whiteBuf.withUnsafeMutableBytes { raw in
            for i in 0..<512 {
                raw.storeBytes(of: UInt16(60000).littleEndian, toByteOffset: 2 * i, as: UInt16.self)
            }
        }
        let w = whiteBuf.withUnsafeBytes {
            Scanner.classifyChunk($0, whiteThresh: Scanner.whiteThreshCode, whiteFracPct: Scanner.whiteFracCodePct)
        }
        #expect(w.isWhite && !w.hasFilm)

        var filmBuf = [UInt8](repeating: 0, count: 1024)
        filmBuf.withUnsafeMutableBytes { raw in
            for i in 0..<512 {
                raw.storeBytes(of: UInt16(20000).littleEndian, toByteOffset: 2 * i, as: UInt16.self)
            }
        }
        let f = filmBuf.withUnsafeBytes {
            Scanner.classifyChunk($0, whiteThresh: Scanner.whiteThreshCode, whiteFracPct: Scanner.whiteFracCodePct)
        }
        #expect(!f.isWhite && f.hasFilm)

        var darkBuf = [UInt8](repeating: 0, count: 1024)
        darkBuf.withUnsafeMutableBytes { raw in
            for i in 0..<512 {
                raw.storeBytes(of: UInt16(500).littleEndian, toByteOffset: 2 * i, as: UInt16.self)
            }
        }
        let d = darkBuf.withUnsafeBytes {
            Scanner.classifyChunk($0, whiteThresh: Scanner.whiteThreshCode, whiteFracPct: Scanner.whiteFracCodePct)
        }
        #expect(!d.isWhite && !d.hasFilm)

        final class TimeoutCaptureLink: PakonLink {
            var recvTimeouts: [UInt32] = []
            var sentFrames: [[UInt8]] = []
            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
                sentFrames.append([UInt8](wire))
                return wire.count
            }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                recvTimeouts.append(timeoutMs)
                throw ScanError.timeout
            }
            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data { Data() }
        }

        let cap = TimeoutCaptureLink()
        ScanCommand.bridgeOpen(cap, timeoutMs: 2000)
        #expect(cap.sentFrames.count == 2)
        #expect(cap.recvTimeouts == [200, 25, 200, 25])
    }

    @Test func probeReadBulkUnpacksLittleEndianU16() throws {
        let sim = SimLink()
        var chunk = Data(count: Calib.chunkBytes)
        chunk.withUnsafeMutableBytes { raw in
            for i in 0..<(Calib.chunkBytes / 2) {
                let val = UInt16((i * 13 + 7) & 0xFFFF)
                raw.storeBytes(of: val.littleEndian, toByteOffset: 2 * i, as: UInt16.self)
            }
        }
        sim.imageQueue = Array(repeating: .success(chunk), count: 40)
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)
        let samples = try Calib.probeRead(sim, st: st, timeoutMs: 100, stop: AtomicFlag(false), out: { _ in })
        #expect(samples.count == 40 * (Calib.chunkBytes / 2))
        #expect(samples[0] == 7)
        #expect(samples[1] == 20)
        let expected100: UInt16 = UInt16(truncatingIfNeeded: 100 * 13 + 7)
        #expect(samples[100] == expected100)
    }

    @Test func leadBufferTrimStaysBoundedAndZeroIndexed() {
        let row = 16
        let cap = 64
        var lead = Scanner.LeadBuffer(cap: cap, row: row)
        let initialCap = lead.data.capacity
        let chunk = Data((0..<24).map { UInt8($0) })
        // Push well over 2 * cap to trigger multiple trims
        for _ in 0..<20 {
            lead.push(chunk)
            #expect(lead.data.startIndex == 0)
            #expect(lead.data.count <= 2 * cap)
        }
        lead.trim()
        #expect(lead.data.startIndex == 0)
        #expect(lead.data.count <= cap + row - 1)
        #expect(lead.data.capacity <= initialCap)
    }

    @Test func scanLoopMultiStripMode() throws {
        func makeChunk(val: UInt16) -> Data {
            var d = Data(count: Calib.chunkBytes)
            d.withUnsafeMutableBytes { raw in
                for i in 0..<(Calib.chunkBytes / 2) {
                    raw.storeBytes(of: val.littleEndian, toByteOffset: 2 * i, as: UInt16.self)
                }
            }
            return d
        }

        let sim = SimLink()
        let white = makeChunk(val: 62000)
        let film = makeChunk(val: 20000)
        let trail = Int(Scanner.trailWhite)
        // Strip 1: 10 white, 3 film, trail white; Strip 2: 4 film, trail white; then timeout -> stop via maxStrips or empty wait
        sim.imageQueue =
            Array(repeating: .success(white), count: 10)
            + Array(repeating: .success(film), count: 3)
            + Array(repeating: .success(white), count: trail)
            + Array(repeating: .success(white), count: 2)
            + Array(repeating: .success(film), count: 4)
            + Array(repeating: .success(white), count: trail)

        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)
        let stop = AtomicFlag(false)
        var roll = DxRoll()
        let tap = CaptureTap()
        var written = Data()
        var logs: [String] = []
        let rowBytes = 4096
        let mode = StripMode(pitch: 1603, trigger: 0x0100)

        let stats = try Scanner.scanLoopWithTap(
            sim,
            st: st,
            writeChunk: {
                written.append($0)
                // Stop once strip 2 finishes
                if logs.contains(where: { $0.contains("strip 2 done") }) {
                    stop.value = true
                }
            },
            flush: {},
            rowBytes: rowBytes,
            timeoutMs: 100,
            maxBytes: 0,
            white: (Scanner.whiteThreshCode, Scanner.whiteFracCodePct),
            stop: stop,
            roll: &roll,
            strips: mode,
            feedWaitSeconds: 5.0,
            tap: tap,
            out: { line in
                logs.append(line)
                if line.contains("strip 2 done") {
                    stop.value = true
                }
            }
        )

        #expect(stats.filmSeen)
        #expect(stats.strips.count == 2)
        #expect(stats.strips[0].end > stats.strips[0].start)
        #expect(stats.strips[1].start >= stats.strips[0].end)
        #expect(stats.strips[1].end > stats.strips[1].start)
        #expect(written == tap.bytes)
        #expect(logs.contains { $0.contains("stop on \(Scanner.trailWhite) trailing open-gate chunks") })
    }

    @Test func chunkHasFilmSmallInlineData() {
        // Empty and 1-byte inline Data
        #expect(!Scanner.chunkHasFilm(Data()))
        #expect(!Scanner.chunkHasFilm(Data([0xFF])))
        // 2-byte inline Data above threshold (20000 LE = [0x20, 0x4E])
        #expect(Scanner.chunkHasFilm(Data([0x20, 0x4E])))
        // 2-byte inline Data below threshold (500 LE = [0xF4, 0x01])
        #expect(!Scanner.chunkHasFilm(Data([0xF4, 0x01])))
        // 10-byte inline Data (odd slice offset) with film values
        var bytes = [UInt8](repeating: 0, count: 11)
        for i in 0..<5 {
            let v = UInt16(20000).littleEndian
            bytes[1 + 2 * i] = UInt8(v & 0xFF)
            bytes[1 + 2 * i + 1] = UInt8(v >> 8)
        }
        let slice = Data(bytes).dropFirst()
        #expect(Scanner.chunkHasFilm(slice))
    }

    @Test func scriptParserRejectsNegativeImageLength() throws {
        #expect(throws: ScriptError.self) {
            _ = try ScriptParser.parse("M -1\n")
        }
        #expect(throws: ScriptError.self) {
            _ = try ScriptParser.parse("M -4096\n")
        }
        let ok = try ScriptParser.parse("M 0\nM 20480\n")
        #expect(ok == [.image(0), .image(20480)])
    }

    @Test func probeReadCarriesOddByteAndRethrowsError() throws {
        let sim = SimLink()
        // Split [0x01, 0x02, 0x03, 0x04, 0x05, 0x06] across odd-sized reads
        sim.imageQueue = [
            .success(Data([0x01, 0x02, 0x03])),
            .success(Data([0x04, 0x05, 0x06])),
        ] + Array(repeating: .success(Data([0x07, 0x08])), count: 38)
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)
        let samples = try Calib.probeRead(sim, st: st, timeoutMs: 100, stop: AtomicFlag(false), out: { _ in })
        #expect(samples[0] == 0x0201)
        #expect(samples[1] == 0x0403)
        #expect(samples[2] == 0x0605)
        #expect(samples[3] == 0x0807)

        let simErr = SimLink()
        simErr.imageQueue = [.failure(ScanError.noDevice)]
        #expect(throws: ScanError.noDevice) {
            _ = try Calib.probeRead(simErr, st: st, timeoutMs: 100, stop: AtomicFlag(false), out: { _ in })
        }
    }

    @Test func lightCalBoundsGuards() {
        let sample = [UInt16](repeating: 1000, count: 4000)
        // Small linePx that would divide by zero in win()
        #expect(LightCal.findOrigin(sample, linePx: 6, blackPx: 1, minContrast: 100) == nil)
        #expect(LightCal.findOrigin(sample, linePx: 12, blackPx: 2, minContrast: 100) == nil)
        // Negative origin / px0
        #expect(LightCal.statsRange(sample, linePx: 100, ir: true, origin: -1, px0: 0, px1: 10) == nil)
        #expect(LightCal.statsRange(sample, linePx: 100, ir: true, origin: 0, px0: -1, px1: 10) == nil)
        // Negative origin / undersized sum
        var smallSum = [Double](repeating: 0, count: 10)
        var lines = 0
        #expect(LightCal.columnAccum(sample, linePx: 100, ir: true, origin: -1, sum: &smallSum, lines: &lines) == 0)
        #expect(LightCal.columnAccum(sample, linePx: 100, ir: true, origin: 0, sum: &smallSum, lines: &lines) == 0)
    }

    @Test func commandAllowlistAndDxSafety() throws {
        let sim = SimLink()
        // Reject unknown / EEPROM addresses, non-outbound packet types, and non-probe bootloader cmds
        let badFrames: [Frame] = [
            try Frame(type: .write, data: [0xA2, 0x01, 0x00, 0x00]),
            try Frame(type: .write, data: [0xA4, 0x01, 0x00, 0x00]),
            try Frame(type: .command, data: [0x55, 0x00, 0x01]),
            try Frame.parse([0x00, 0x03, 0x20, 0x00, 0x8A]),
            try Frame.parse([0x05, 0x03, 0x20, 0x00, 0x8A]),
            try Frame(type: .response, data: [BusAddress.picL.rawValue, 0x00]),
            try Frame(type: .command, data: [BusAddress.bootPicL.rawValue, 0x00, 0x0C]),
        ]
        for f in badFrames {
            #expect(throws: ScanError.self) {
                try ScanCommand.cmd(sim, frame: f, reply: true, timeoutMs: 100)
            }
        }
        #expect(sim.sent.isEmpty)

        // Bootloader presence probe is allowed in ScanCommand.cmd
        let probe = try Frame(type: .command, data: [BusAddress.bootPicL.rawValue, 0x00, 0x00])
        _ = try ScanCommand.cmd(sim, frame: probe, reply: true, timeoutMs: 100)
        #expect(sim.sent.count == 1)

        // runSeqDx rejects bootloader presence probes and unknown addresses
        let simSeq = SimLink()
        for f in [probe, try Frame(type: .write, data: [0xA2, 0x01, 0x00, 0x00]), try Frame(type: .write, data: [0x55, 0x01, 0x00, 0x00])] {
            var seq = FrameSeq()
            seq.push(f.packetType!, f.data)
            var roll: DxRoll? = nil
            #expect(throws: ScanError.self) {
                try ScanCommand.runSeqDx(simSeq, seq: seq, timeoutMs: 100, low: BusAddress.picL.rawValue, roll: &roll)
            }
        }
        #expect(simSeq.sent.isEmpty)
    }

    @Test func calibLedsRejectsOverflowWithoutTrapping() throws {
        #expect(throws: ScanError.self) { _ = try Calib.leds([256, 0, 0, 0]) }
        #expect(throws: ScanError.self) { _ = try Calib.leds([0, 300, 0, 0]) }
        #expect(throws: ScanError.self) { _ = try Calib.leds([1, 2, 3]) }
        let ok = try Calib.leds([1, 2, 3, 4])
        #expect(ok == LedValues(r: 1, g: 2, b: 3, ir: 4))
    }

    @Test func calibReuseFallsBackOnParamError() throws {
        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))
        let sim = SimLink()
        let session = try SessionOps.setupSession(sim, eeprom: eeprom, base: 16, ir: true, timeoutMs: 100, out: { _ in })

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-cal-reuse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let lp = Int(session.st.reg5 - session.st.reg4)
        let now = Int64(Date().timeIntervalSince1970)
        // cur[0] = 200 is valid for CalCache (<= 255) but exceeds F-135 LED ceiling so Setup.leds throws ScanError.param
        let rec = CalRecord(
            serial: eeprom.serial,
            offset: UInt32(session.offset),
            film: .c41,
            when: now,
            whenFull: now,
            gain: [13, 13, 13],
            off: [0, 0, 0],
            cur: [200, 1, 1, 1],
            duty: [100, 100, 100, 100],
            linePx: lp,
            linesDark: 128,
            linesBright: 128,
            dark: [Double](repeating: 300.0, count: LightCal.nch * lp),
            bright: [Double](repeating: 60000.0, count: LightCal.nch * lp)
        )
        let path = try #require(CalCache.path(dir: tmpDir, film: .c41, base: session.base, ir: session.ir))
        try CalCache.save(rec, to: path)

        // Full calibration probeRead will hit noDevice instead of returning a reuse ScanError.param
        sim.imageQueue = [.failure(ScanError.noDevice)]
        var logs: [String] = []
        #expect(throws: ScanError.noDevice) {
            _ = try Calib.scanCalibrateWithStop(
                sim,
                session: session,
                timeoutMs: 100,
                eepromDir: tmpDir,
                film: .c41,
                force: false,
                stop: AtomicFlag(false),
                out: { logs.append($0) }
            )
        }
        #expect(logs.contains { $0.contains("saved calibration rejected") })
    }

    @Test func teardownContinuesPastIntermediateErrorsAndRunsAcquireOffAndMotorStop() throws {
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)
        let acquireOff = [UInt8](try Frame(type: .write, data: [0x24, 0x03, PakonConstants.bankCCD, 0x00, UInt8((st.reg0 & ~1) & 0xFF), UInt8((st.reg0 & ~1) >> 8)]).toData())
        let ledsOff = [UInt8](try Frame(type: .write, data: [0x20, 0x01, 0x80, 0x00]).toData())
        let resetHost = [UInt8](try Frame(type: .write, data: [BusAddress.host.rawValue, 0x01, 0x84, 0x02]).toData())
        let dxStop = [UInt8](try Frame(type: .command, data: [0x20, 0x00, 0x92]).toData())
        let motorStop = [UInt8](try Frame(type: .command, data: [0x24, 0x00, 0xA2]).toData())

        let sim = SimLink()
        sim.onSendCmd = { f, _ in
            if f.addr == 0x20 && f.rawType == PacketType.write.rawValue && f.data.count >= 3 && f.data[2] == 0x80 {
                throw ScanError.timeout
            }
            if f.addr == BusAddress.host.rawValue && f.rawType == PacketType.write.rawValue && f.data.count >= 3 && f.data[2] == 0x84 {
                throw ScanError.status(0x20)
            }
            if f.addr == 0x20 && f.rawType == PacketType.command.rawValue && f.data == [0x20, 0x00, 0x8A] {
                throw ScanError.status(0x20)
            }
            if f.addr == 0x20 && f.rawType == PacketType.command.rawValue && f.data == [0x20, 0x00, 0x92] {
                throw ScanError.proto("dx stop failed")
            }
        }

        #expect(throws: ScanError.timeout) {
            try SessionOps.teardown(sim, st: st, timeoutMs: 100)
        }
        #expect(sim.sent.contains(acquireOff))
        #expect(sim.sent.contains(ledsOff))
        #expect(sim.sent.contains(resetHost))
        #expect(sim.sent.contains(dxStop))
        #expect(sim.sent.contains(motorStop))
    }

    @Test func teardownContinuesWhenAcquireOffFailsWithNonNoDeviceError() throws {
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)
        let ledsOff = [UInt8](try Frame(type: .write, data: [0x20, 0x01, 0x80, 0x00]).toData())
        let motorStop = [UInt8](try Frame(type: .command, data: [0x24, 0x00, 0xA2]).toData())

        let sim = SimLink()
        sim.onSendCmd = { f, _ in
            if f.addr == 0x24 && f.rawType == PacketType.write.rawValue && f.data.count >= 4
                && f.data[2] == PakonConstants.bankCCD && f.data[3] == 0x00 {
                throw ScanError.timeout
            }
        }

        #expect(throws: ScanError.timeout) {
            try SessionOps.teardown(sim, st: st, timeoutMs: 100)
        }
        #expect(sim.sent.contains(ledsOff))
        #expect(sim.sent.contains(motorStop))
    }

    @Test func teardownAbortsImmediatelyOnNoDevice() throws {
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)
        let resetHost = [UInt8](try Frame(type: .write, data: [BusAddress.host.rawValue, 0x01, 0x84, 0x02]).toData())
        let resetLow = [UInt8](try Frame(type: .command, data: [0x20, 0x00, 0x8A]).toData())
        let dxStop = [UInt8](try Frame(type: .command, data: [0x20, 0x00, 0x92]).toData())
        let motorStop = [UInt8](try Frame(type: .command, data: [0x24, 0x00, 0xA2]).toData())

        let sim = SimLink()
        sim.onSendCmd = { f, _ in
            if f.addr == 0x20 && f.rawType == PacketType.write.rawValue && f.data.count >= 3 && f.data[2] == 0x80 {
                throw ScanError.noDevice
            }
        }

        #expect(throws: ScanError.noDevice) {
            try SessionOps.teardown(sim, st: st, timeoutMs: 100)
        }
        #expect(!sim.sent.contains(resetHost))
        #expect(!sim.sent.contains(resetLow))
        #expect(!sim.sent.contains(dxStop))
        #expect(!sim.sent.contains(motorStop))
    }

    @Test func scanCodeWithTapSkipsEjectTailWhenTeardownFails() throws {
        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-td-eject-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        // Pre-populate a valid calibration record so scanCodeWithTap skips full calibration.
        let mode = try Setup.scanMode(model: .f135, base: 16, ir: true, eepromOffset: eeprom.base(.b16).offset)
        let lp = Int(mode.pixelEnd - mode.pixelStart)
        let now = Int64(Date().timeIntervalSince1970)
        let rec = CalRecord(
            serial: eeprom.serial,
            offset: UInt32(eeprom.base(.b16).offset),
            film: .c41,
            when: now,
            whenFull: now,
            gain: [13, 13, 13],
            off: [0, 0, 0],
            cur: [1, 1, 1, 1],
            duty: [100, 100, 100, 100],
            linePx: lp,
            linesDark: 128,
            linesBright: 128,
            dark: [Double](repeating: 300.0, count: LightCal.nch * lp),
            bright: [Double](repeating: 60000.0, count: LightCal.nch * lp)
        )
        let calPath = try #require(CalCache.path(dir: tmpDir, film: .c41, base: 16, ir: true))
        try CalCache.save(rec, to: calPath)

        func makeChunk(val: UInt16) -> Data {
            var d = Data(count: Calib.chunkBytes)
            d.withUnsafeMutableBytes { raw in
                for i in 0..<(Calib.chunkBytes / 2) {
                    raw.storeBytes(of: val.littleEndian, toByteOffset: 2 * i, as: UInt16.self)
                }
            }
            return d
        }

        let sim = SimLink()
        let white = makeChunk(val: 62000)
        let film = makeChunk(val: 20000)
        sim.imageQueue =
            Array(repeating: .success(white), count: 2)
            + Array(repeating: .success(film), count: 4)
            + Array(repeating: .success(white), count: Int(Scanner.trailWhite))

        // Inject a non-noDevice fault on LOW 0x92 (DX stop) during teardown.
        sim.onSendCmd = { f, _ in
            if f.addr == 0x20 && f.rawType == PacketType.command.rawValue && f.data == [0x20, 0x00, 0x92] {
                throw ScanError.timeout
            }
        }

        let imageURL = tmpDir.appendingPathComponent("scan.raw")
        var logs: [String] = []
        let stats = try Scanner.scanCodeWithTap(
            sim,
            eeprom: eeprom,
            eepromDir: tmpDir,
            image: imageURL,
            opt: ScanOptions(base: 16, ir: true, film: .c41, timeoutMs: 100),
            stop: AtomicFlag(false),
            tap: CaptureTap(),
            out: { logs.append($0) }
        )

        #expect(stats.filmSeen)
        #expect(logs.contains { $0.contains("teardown (code-built): FAILED") })

        let dxStop = [UInt8](try Frame(type: .command, data: [0x20, 0x00, 0x92]).toData())
        let motorRun = [UInt8](try Frame(type: .command, data: [0x24, 0x00, 0xA0]).toData())
        let panelEjecting: [UInt8] = [0x02, 0x06, 0x24, 0x03, PakonConstants.bankCCD, 0x09, 0x17, 0x02]
        let motorStop = [UInt8](try Frame(type: .command, data: [0x24, 0x00, 0xA2]).toData())

        let tdIdx = try #require(sim.sent.firstIndex(of: dxStop))
        let afterTeardown = sim.sent[(tdIdx + 1)...]
        #expect(afterTeardown.contains(motorStop))
        #expect(!afterTeardown.contains(motorRun))
        #expect(!afterTeardown.contains(panelEjecting))
    }

    @Test func f135MotorStopRetriesOnceOnTransientFailure() throws {
        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)

        let sim = SimLink()
        sim.sensorLevels = [200, 200, 200, 200]
        var a2Attempts = 0
        sim.onSendCmd = { f, _ in
            if f.addr == 0x24 && f.rawType == PacketType.command.rawValue && f.data == [0x24, 0x00, 0xA2] {
                a2Attempts += 1
                if a2Attempts == 1 {
                    throw ScanError.timeout
                }
            }
        }

        let end = try Transport.ejectTailWith(
            sim, st: st, eeprom: eeprom, timeoutMs: 100,
            minRun: 0.01, maxRun: 2.0, pollInterval: 0.005,
            stop: AtomicFlag(false), out: { _ in }
        )
        #expect(end == .stripOut)
        #expect(a2Attempts == 2)
    }

    @Test func f135MotorStopDoesNotRetryOnNoDevice() throws {
        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)

        let sim = SimLink()
        sim.sensorLevels = [200, 200, 200, 200]
        var a2Attempts = 0
        sim.onSendCmd = { f, _ in
            if f.addr == 0x24 && f.rawType == PacketType.command.rawValue && f.data == [0x24, 0x00, 0xA2] {
                a2Attempts += 1
                throw ScanError.noDevice
            }
        }

        #expect(throws: ScanError.noDevice) {
            _ = try Transport.ejectTailWith(
                sim, st: st, eeprom: eeprom, timeoutMs: 100,
                minRun: 0.01, maxRun: 2.0, pollInterval: 0.005,
                stop: AtomicFlag(false), out: { _ in }
            )
        }
        #expect(a2Attempts == 1)
    }

    @Test func scanCodeWithTapPropagatesMidScanNoDeviceAndSkipsEjectTail() throws {
        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-mid-unplug-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let mode = try Setup.scanMode(model: .f135, base: 16, ir: true, eepromOffset: eeprom.base(.b16).offset)
        let lp = Int(mode.pixelEnd - mode.pixelStart)
        let now = Int64(Date().timeIntervalSince1970)
        let rec = CalRecord(
            serial: eeprom.serial,
            offset: UInt32(eeprom.base(.b16).offset),
            film: .c41,
            when: now,
            whenFull: now,
            gain: [13, 13, 13],
            off: [0, 0, 0],
            cur: [1, 1, 1, 1],
            duty: [100, 100, 100, 100],
            linePx: lp,
            linesDark: 128,
            linesBright: 128,
            dark: [Double](repeating: 300.0, count: LightCal.nch * lp),
            bright: [Double](repeating: 60000.0, count: LightCal.nch * lp)
        )
        let calPath = try #require(CalCache.path(dir: tmpDir, film: .c41, base: 16, ir: true))
        try CalCache.save(rec, to: calPath)

        func makeChunk(val: UInt16) -> Data {
            var d = Data(count: Calib.chunkBytes)
            d.withUnsafeMutableBytes { raw in
                for i in 0..<(Calib.chunkBytes / 2) {
                    raw.storeBytes(of: val.littleEndian, toByteOffset: 2 * i, as: UInt16.self)
                }
            }
            return d
        }

        let sim = SimLink()
        sim.imageQueue = [
            .success(makeChunk(val: 20000)),
            .failure(ScanError.noDevice),
        ]
        let imageURL = tmpDir.appendingPathComponent("scan.raw")
        #expect(throws: ScanError.noDevice) {
            _ = try Scanner.scanCodeWithTap(
                sim,
                eeprom: eeprom,
                eepromDir: tmpDir,
                image: imageURL,
                opt: ScanOptions(base: 16, ir: true, film: .c41, timeoutMs: 100),
                stop: AtomicFlag(false),
                tap: CaptureTap(),
                out: { _ in }
            )
        }
        let panelEjecting: [UInt8] = [0x02, 0x06, 0x24, 0x03, PakonConstants.bankCCD, 0x09, 0x17, 0x02]
        #expect(!sim.sent.contains(panelEjecting))
    }

    @Test func scanLoopStripWaitAbortsAfterFiveConsecutiveUsbErrors() throws {
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)
        func makeChunk(val: UInt16) -> Data {
            var d = Data(count: Calib.chunkBytes)
            d.withUnsafeMutableBytes { raw in
                for i in 0..<(Calib.chunkBytes / 2) {
                    raw.storeBytes(of: val.littleEndian, toByteOffset: 2 * i, as: UInt16.self)
                }
            }
            return d
        }

        let sim = SimLink()
        // One film chunk then trailWhite white chunks to finish strip 1 and enter waiting != nil
        sim.imageQueue =
            [.success(makeChunk(val: 20000))]
            + Array(repeating: .success(makeChunk(val: 62000)), count: Int(Scanner.trailWhite))
            + Array(repeating: .failure(ScanError.usb("broken pipe")), count: 10)

        var roll = DxRoll()
        let start = Date()
        let expectedErr = ScanError.usb("broken pipe")
        #expect(throws: expectedErr) {
            _ = try Scanner.scanLoopWithTap(
                sim,
                st: st,
                writeChunk: { _ in },
                flush: {},
                rowBytes: 1024,
                timeoutMs: 100,
                maxBytes: 0,
                white: (Scanner.whiteThreshCode, Scanner.whiteFracCodePct),
                stop: AtomicFlag(false),
                roll: &roll,
                strips: StripMode(pitch: 1600, trigger: 0x0010),
                tap: CaptureTap(),
                out: { _ in }
            )
        }
        #expect(Date().timeIntervalSince(start) < 5.0)
    }

    @Test func transportAndEjectTailAbortImmediatelyOnNoDevice() throws {
        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)

        let simEject = SimLink()
        simEject.onSendCmd = { f, _ in
            if f.rawType == PacketType.read.rawValue && f.data.count >= 3 && f.data[2] == 0x93 {
                throw ScanError.noDevice
            }
        }
        let t0 = Date()
        #expect(throws: ScanError.noDevice) {
            _ = try Transport.ejectTailWith(
                simEject, st: st, eeprom: eeprom, timeoutMs: 100,
                minRun: 5.0, maxRun: 60.0, pollInterval: 0.01,
                stop: AtomicFlag(false), out: { _ in }
            )
        }
        #expect(Date().timeIntervalSince(t0) < 2.0)

        let simTransport = SimLink()
        var motorStarted = false
        simTransport.onSendCmd = { f, _ in
            if f.addr == 0x24 && f.rawType == PacketType.command.rawValue && f.data == [0x24, 0x00, 0xA0] {
                motorStarted = true
            }
            if motorStarted && f.addr == BusAddress.host.rawValue && f.rawType == PacketType.readStatus.rawValue {
                throw ScanError.noDevice
            }
        }
        let t1 = Date()
        #expect(throws: ScanError.noDevice) {
            _ = try Transport.transport(
                simTransport, eeprom: eeprom, eject: true, limitSeconds: 60.0,
                timeoutMs: 100, stop: AtomicFlag(false), out: { _ in }
            )
        }
        #expect(Date().timeIntervalSince(t1) < 2.0)
    }

    @Test func scanCalibrateWithStopRethrowsNoDeviceOnRefreshFailure() throws {
        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-cal-refresh-nod-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let sim = SimLink()
        let session = try SessionOps.setupSession(sim, eeprom: eeprom, base: 16, ir: true, timeoutMs: 100) { _ in }
        let lp = Int(session.st.reg5 - session.st.reg4)
        let now = Int64(Date().timeIntervalSince1970)
        // Age the record past refresh threshold (e.g. 2 hours old) so CalCache.needed returns .refresh
        let rec = CalRecord(
            serial: eeprom.serial,
            offset: UInt32(session.offset),
            film: .c41,
            when: now - 3600 * 2,
            whenFull: now - 3600 * 2,
            gain: [13, 13, 13],
            off: [0, 0, 0],
            cur: [1, 1, 1, 1],
            duty: [100, 100, 100, 100],
            linePx: lp,
            linesDark: 128,
            linesBright: 128,
            dark: [Double](repeating: 300.0, count: LightCal.nch * lp),
            bright: [Double](repeating: 60000.0, count: LightCal.nch * lp)
        )
        let calPath = try #require(CalCache.path(dir: tmpDir, film: .c41, base: 16, ir: true))
        try CalCache.save(rec, to: calPath)

        var logs: [String] = []
        sim.imageQueue = [.failure(ScanError.noDevice)]
        #expect(throws: ScanError.noDevice) {
            _ = try Calib.scanCalibrateWithStop(
                sim,
                session: session,
                timeoutMs: 100,
                eepromDir: tmpDir,
                film: .c41,
                force: false,
                stop: AtomicFlag(false),
                out: { logs.append($0) }
            )
        }
        #expect(!logs.contains { $0.contains("calibrating from scratch") })
    }

    @Test func scanErrorMapsUSBStall() {
        #expect(ScanError.from(.stall) == .stall)
        #expect(ScanError.stall.errorDescription == "endpoint stalled")
        let encoded = LinkTraceEncoding.encodeError(ScanError.stall)
        #expect(encoded == "stall")
        #expect(LinkTraceEncoding.decodeError(encoded) == .stall)
    }

    @Test func runOneRejectsMismatchedReadLengthAndDrains() throws {
        final class StaleQueueLink: PakonLink {
            var queue: [Result<Data, ScanError>] = []
            var recvCalls = 0
            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int { wire.count }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                recvCalls += 1
                guard !queue.isEmpty else { throw ScanError.timeout }
                return try queue.removeFirst().get()
            }
            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data { Data() }
        }

        let link = StaleQueueLink()
        // Stale 6-byte lampTemps reply queued ahead of a 1-byte lampFlags read (expected 3 data bytes),
        // followed by another stale reply that should be drained.
        link.queue = [
            .success(Data([0x01, 0x06, 0x20, 0x00, 0x80, 0x02, 0xCD, 0x01])),
            .success(Data([0x01, 0x03, 0x20, 0x00, 0x02])),
        ]
        var seq = FrameSeq()
        seq.readReg(BusAddress.picL.rawValue, 0x01, 0x83)
        do {
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: 100)
            Issue.record("Expected ScanError.proto for mismatched read length")
        } catch .proto {
            // expected
        } catch {
            Issue.record("Expected ScanError.proto, got \(error)")
        }
        #expect(link.queue.isEmpty)
        #expect(link.recvCalls == 3) // 1 mismatched reply + 1 drained stale reply + 1 timeout ending drain
    }

    @Test func transportReadLevelsRejectsOversizedDxReply() throws {
        final class DxSpoofLink: PakonLink {
            var lastSent: [UInt8] = []
            var sensorReads = 0
            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
                lastSent = [UInt8](wire)
                return wire.count
            }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                let f = try Frame.parse(lastSent)
                if f.rawType == PacketType.readStatus.rawValue {
                    return Data([0x03, 0x02, f.addr, 0x00])
                }
                if f.rawType == PacketType.read.rawValue && f.data.count >= 3 && f.data[2] == 0x93 {
                    sensorReads += 1
                    // Return a 32-byte DX-sized reply containing values >= 170 (would spoof "clear" if not exact-length checked)
                    return Data([0x01, UInt8(2 + DX.replyLen), f.addr, 0x00] + [UInt8](repeating: 200, count: DX.replyLen))
                }
                return Data([0x07, 0x02, f.addr, 0x00])
            }
            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data { Data() }
        }

        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: 0x20, scn: 0x24, ledPeriod: PakonConstants.ledPeriodF135)
        let link = DxSpoofLink()

        // With minRun > maxRun, if readLevels returned nil only after minRun it would return .stripOut;
        // before minRun, returning nil falls through until maxRun and ends with .timeLimit.
        let end = try Transport.ejectTailWith(
            link, st: st, eeprom: eeprom, timeoutMs: 100,
            minRun: 5.0, maxRun: 0.05, pollInterval: 0.01,
            stop: AtomicFlag(false), out: { _ in }
        )
        #expect(link.sensorReads > 0)
        #expect(end == .timeLimit)
    }

    @Test func bridgeOpenDrainsStaleReplyAfterTimeoutBeforeProbePic() {
        final class BridgeDrainLink: PakonLink {
            var recvQueue: [Result<Data, ScanError>] = []
            var sentFrames: [[UInt8]] = []
            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
                sentFrames.append([UInt8](wire))
                return wire.count
            }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                guard !recvQueue.isEmpty else { throw ScanError.timeout }
                return try recvQueue.removeFirst().get()
            }
            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data { Data() }
        }

        let link = BridgeDrainLink()
        // HostReset times out, then delayed stale HostReset reply arrives during drain.
        // HostSetMode times out with nothing queued.
        // probePic then reads the fresh .present reply for 0x24.
        link.recvQueue = [
            .failure(.timeout),
            .success(Data([0x07, 0x02, BusAddress.host.rawValue, 0x00])), // stale HostReset reply
            .failure(.timeout), // stops drain 1
            .failure(.timeout), // HostSetMode timeout
            .failure(.timeout), // stops drain 2
            .success(Data([0x07, 0x02, BusAddress.picM.rawValue, 0x00])), // fresh probePic(0x24) reply
        ]
        ScanCommand.bridgeOpen(link, timeoutMs: 500)
        let state = ScanCommand.probePic(link, addr: BusAddress.picM.rawValue, timeoutMs: 500)
        #expect(state == .present)
        #expect(link.recvQueue.isEmpty)
    }

    @Test func runOneRetriesAfterStallAndDrains() throws {
        final class StallOnceLink: PakonLink {
            var writeAttempts = 0
            var drainedStale = false
            var lastSent: [UInt8] = []
            var phase: Int = 0
            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
                lastSent = [UInt8](wire)
                let f = try Frame.parse(lastSent)
                if f.rawType == PacketType.write.rawValue {
                    writeAttempts += 1
                    phase = writeAttempts == 1 ? 1 : 3
                } else {
                    phase = 4
                }
                return wire.count
            }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                switch phase {
                case 1:
                    phase = 2
                    throw ScanError.stall
                case 2:
                    if !drainedStale {
                        drainedStale = true
                        return Data([0x07, 0x02, BusAddress.picL.rawValue, 0x09]) // stale reply to discard
                    }
                    throw ScanError.timeout
                case 3:
                    return Data([0x07, 0x02, BusAddress.picL.rawValue, 0x00])
                default:
                    return Data([0x03, 0x02, BusAddress.picL.rawValue, 0x00])
                }
            }
            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data { Data() }
        }

        let link = StallOnceLink()
        var seq = FrameSeq()
        seq.writeU8(BusAddress.picL.rawValue, 0x80, 0x01)
        try ScanCommand.runSeq(link, seq: seq, timeoutMs: 100)
        #expect(link.writeAttempts == 2)
        #expect(link.drainedStale)
    }

    @Test func runOneDoesNotRetryNoDevice() throws {
        final class NoDeviceOnceLink: PakonLink {
            var sendCalls = 0
            var recvCalls = 0
            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
                sendCalls += 1
                return wire.count
            }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                recvCalls += 1
                throw ScanError.noDevice
            }
            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data { Data() }
        }

        let link = NoDeviceOnceLink()
        var seq = FrameSeq()
        seq.writeU8(BusAddress.picL.rawValue, 0x80, 0x01)
        #expect(throws: ScanError.noDevice) {
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: 100)
        }
        #expect(link.sendCalls == 1)
        #expect(link.recvCalls == 1) // no retry and no drain
    }

    @Test func eepromLayoutDecodeNormalizesPartialAndOversizedArrays() {
        for count in [0, 1, 2, 3, 5] {
            let input = Array<[UInt8]?>(repeating: nil, count: count)
            let decoded = EepromLayout.decode(input)
            #expect(!decoded.decodable)
            #expect(decoded.warnings.contains { $0.contains("expected 4 EEPROM sections, got \(count)") })
            #expect(decoded.valid.count == 4)
            #expect(decoded.selected.count == 2)
        }
    }

    @Test func eepromSectionsIsCompleteAndReadSerialAndTypeFallback() throws {
        let dir16402 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135plus-16402")
        let loaded = EepromLayout.loadDir(dir16402)
        let copyBytes: [[UInt8]] = try loaded.map { try #require($0) }

        final class FixtureRomLink: PakonLink {
            var rom: [UInt8]
            var selected = false
            var failAt: UInt16? = nil
            var shortAt: UInt16? = nil
            var noDeviceAt: UInt16? = nil

            init(sections: [[UInt8]]) {
                var buf = [UInt8](repeating: 0xFF, count: 0xC00)
                for (idx, data) in sections.enumerated() {
                    let off = Int(EEPROMReader.sections[idx].1)
                    buf.replaceSubrange(off..<(off + data.count), with: data)
                }
                self.rom = buf
            }

            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int { 0 }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data { Data() }
            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ x: ControlXfer, timeoutMs: UInt32) throws -> Data {
                if x.requestType == 0x40 && x.request == 0xA4 {
                    selected = true
                    return Data()
                }
                if x.requestType == 0xC0 && x.request == 0xA9 {
                    precondition(selected)
                    selected = false
                    if noDeviceAt == x.value { throw ScanError.noDevice }
                    if failAt == x.value { throw ScanError.timeout }
                    let a = Int(x.value)
                    let len = (shortAt == x.value) ? max(1, Int(x.length) - 2) : Int(x.length)
                    return Data(rom[a..<(a + len)])
                }
                fatalError("unexpected control")
            }
        }

        // Complete read succeeds
        let fullLink = FixtureRomLink(sections: copyBytes)
        let full = EEPROMReader.readSections(fullLink)
        #expect(full.isComplete)
        #expect(full.error == nil)
        #expect(!full.sawNoDevice)

        // Failure on copy 2 (index 1) yields isComplete == false and decode never traps
        let failCopy2 = FixtureRomLink(sections: copyBytes)
        failCopy2.failAt = 0x408
        let gotCopy2 = EEPROMReader.readSections(failCopy2)
        #expect(!gotCopy2.isComplete)
        #expect(gotCopy2.data.count == 2)
        let decodedCopy2 = EepromLayout.decode(gotCopy2.data.map { Optional($0.1) })
        #expect(!decodedCopy2.decodable)
        #expect(decodedCopy2.warnings.contains { $0.contains("expected 4 EEPROM sections, got 2") })

        // Failure/truncation on copy 4 yields isComplete == false
        let truncCopy4 = FixtureRomLink(sections: copyBytes)
        truncCopy4.shortAt = 0xA08
        let gotCopy4 = EEPROMReader.readSections(truncCopy4)
        #expect(!gotCopy4.isComplete)
        #expect(gotCopy4.data.count == 4)
        #expect(gotCopy4.error?.hasPrefix("sectionB_backup:") == true)

        // readSerialAndType uses primary when valid (F135-2233 has valid primary)
        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let bytes2233: [[UInt8]] = try EepromLayout.loadDir(dir2233).map { try #require($0) }
        let primaryLink = FixtureRomLink(sections: bytes2233)
        let probedPrimary = try EEPROMReader.readSerialAndType(primaryLink)
        #expect(probedPrimary?.serial == 2233)
        #expect(probedPrimary?.scannerType == UInt16(EepromLayout.typeF135))

        // readSerialAndType falls back to backup when primary fails
        let backupLink = FixtureRomLink(sections: bytes2233)
        backupLink.failAt = 0x008
        let probedBackup = try EEPROMReader.readSerialAndType(backupLink)
        #expect(probedBackup?.serial == 2233)
        #expect(probedBackup?.scannerType == UInt16(EepromLayout.typeF135))

        // F135plus-16402 fixture has corrupt primary, valid backup -> falls back to backup
        let probed16402 = try EEPROMReader.readSerialAndType(fullLink)
        #expect(probed16402?.serial == 16402)
        #expect(probed16402?.scannerType == UInt16(EepromLayout.typeF135Plus))

        // readSerialAndType propagates ScanError.noDevice
        let goneLink = FixtureRomLink(sections: bytes2233)
        goneLink.noDeviceAt = 0x000
        #expect(throws: ScanError.noDevice) {
            _ = try EEPROMReader.readSerialAndType(goneLink)
        }
    }

    @Test func openCheckWarmReopenTimeoutsReachIdle() throws {
        enum RecvStep {
            case timeout
            case data(Data)
        }

        final class WarmReopenLink: PakonLink {
            var lastAddr: UInt8 = 0
            var queue: [RecvStep]
            var recordedCalls: [(UInt8, UInt32)] = []

            init(queue: [RecvStep]) {
                self.queue = queue
            }

            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
                lastAddr = wire.count >= 3 ? wire[2] : 0
                return wire.count
            }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                recordedCalls.append((lastAddr, timeoutMs))
                guard !queue.isEmpty else { throw ScanError.timeout }
                switch queue.removeFirst() {
                case .timeout: throw ScanError.timeout
                case .data(let d): return d
                }
            }
            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data { Data() }
        }

        // Warm re-open: both open and open-2 time out (clamped to <= 200ms),
        // a late non-matching stale packet after open-2 is drained during the 25ms drain read,
        // and probePic receives the full 2000ms timeout and succeeds.
        let stalePacket = Data([0x07, 0x02, 0x10, 0x99])
        let warmQueue: [RecvStep] = [
            .timeout, // open (200ms) -> timeout
            .timeout, // open drain (25ms) -> empty
            .timeout, // open-2 (200ms) -> timeout
            .data(stalePacket), // open-2 drain #1 (25ms) -> stale packet drained
            .timeout, // open-2 drain #2 (25ms) -> empty
            .data(Data([0x07, 0x02, BusAddress.picMPlus.rawValue, 0x00])), // probe 0x44 present
            .data(Data([0x07, 0x02, BusAddress.bootPicMPlus.rawValue, 0x01])), // probe 0x46 absent
            .data(Data([0x07, 0x02, BusAddress.picM.rawValue, 0x01])), // probe 0x24 absent
        ]
        let warm = WarmReopenLink(queue: warmQueue)
        var lines: [String] = []
        let report = SessionOps.openCheck(warm, timeoutMs: 2000) { lines.append($0) }
        #expect(report.model == .f135Plus)
        #expect(report.failures == 0)
        #expect(warm.queue.isEmpty)
        let noReplyLines = lines.filter { $0.contains("no reply (normal after first open)") }
        #expect(noReplyLines.count == 2)
        #expect(lines.last == "open handshake: reached Idle")
        let hostTimeouts = warm.recordedCalls.filter { $0.0 == BusAddress.host.rawValue }.map(\.1)
        #expect(hostTimeouts == [200, 25, 200, 25, 25])
        let picTimeouts = warm.recordedCalls.filter { $0.0 == BusAddress.picMPlus.rawValue }.map(\.1)
        #expect(picTimeouts == [2000])

        // Verify RecordingPakonLink -> ReplayingPakonLink round-trip lockstep for openCheck with timeouts + drain.
        let traceDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-opencheck-replay-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: traceDir) }
        let recorder = try LinkTraceRecorder(directory: traceDir)
        let recLink = RecordingPakonLink(inner: WarmReopenLink(queue: warmQueue), recorder: recorder)
        var recLines: [String] = []
        let recReport = SessionOps.openCheck(recLink, timeoutMs: 2000) { recLines.append($0) }
        recorder.flush()
        #expect(recReport == OpenReport(model: .f135Plus, failures: 0))

        let replayer = try LinkTraceReplayer(directory: traceDir)
        let replayLink = ReplayingPakonLink(replayer: replayer, strictCommandMatch: true)
        var replayLines: [String] = []
        let replayReport = SessionOps.openCheck(replayLink, timeoutMs: 2000) { replayLines.append($0) }
        #expect(replayReport == recReport)
        #expect(replayLines == recLines)
        #expect(replayer.isExhausted)
        #expect(replayer.mismatchError == nil)

        // Malformed zero-filled replies (the pre-fix IOKit ReadPipeTO timeout symptom) fail with INCOMPLETE.
        let malformed = WarmReopenLink(queue: [
            .data(Data(repeating: 0, count: pakonPacketSize)),
            .data(Data(repeating: 0, count: pakonPacketSize)),
            .data(Data([0x07, 0x02, BusAddress.picMPlus.rawValue, 0x00])),
            .data(Data([0x07, 0x02, BusAddress.bootPicMPlus.rawValue, 0x01])),
            .data(Data([0x07, 0x02, BusAddress.picM.rawValue, 0x01])),
        ])
        var badLines: [String] = []
        let badReport = SessionOps.openCheck(malformed, timeoutMs: 2000) { badLines.append($0) }
        #expect(badReport.model == .f135Plus)
        #expect(badReport.failures == 2)
        #expect(badLines.last == "open handshake: INCOMPLETE")
    }

    @Test func replayClockAndHardwareGuardContracts() throws {
        let clock = ReplayScanClock()
        #expect(clock.now() == 0)
        clock.sleep(seconds: 0.25)
        #expect(clock.now() == 0.25)

        let stop = AtomicFlag(false)
        try clock.sleepInterruptible(milliseconds: 200, stop: stop, stepMs: 50)
        #expect(abs(clock.now() - 0.45) < 1e-9)

        stop.value = true
        #expect(throws: ScanError.proto("stopped")) {
            try clock.sleepInterruptible(milliseconds: 100, stop: stop)
        }

        // HardwareGuard runs cleanup on deinit when not finished/disarmed
        var cleanups = 0
        do {
            _ = HardwareGuard { cleanups += 1 }
        }
        #expect(cleanups == 1)

        // finish() runs cleanup exactly once and prevents deinit cleanup
        do {
            let g = HardwareGuard { cleanups += 1 }
            try g.finish()
        }
        #expect(cleanups == 2)

        // disarm() suppresses cleanup completely
        do {
            let g = HardwareGuard { cleanups += 1 }
            g.disarm()
        }
        #expect(cleanups == 2)
    }

    @Test func pakonLinkTypedCommandSend() throws {
        let sim = SimLink()
        sim.sensorLevels = [181, 182, 183, 184]
        sim.lampFlags = PakonConstants.lampStable
        sim.lampTempSeq = [38.5]

        let levels = try sim.send(SenseReadCommand(low: BusAddress.picL.rawValue), timeoutMs: 100)
        #expect(levels == [181, 182, 183, 184])

        let flags = try sim.send(LampFlagsCommand(low: BusAddress.picL.rawValue), timeoutMs: 100)
        #expect(flags == PakonConstants.lampStable)

        let temps = try sim.send(LampTempsCommand(low: BusAddress.picL.rawValue), timeoutMs: 100)
        #expect(temps.0 == 38.5)
    }
}
