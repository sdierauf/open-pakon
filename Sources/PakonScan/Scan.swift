import Foundation
import PakonProto
import PakonSidecar

public struct LiveInfo {
    public var rowSamples: Int
    public var width: Int
    public var ir: Bool
    public var film: FilmKind
    public var cal: CalResult
    public var scanDuty: [UInt16]

    public init(rowSamples: Int, width: Int, ir: Bool, film: FilmKind, cal: CalResult, scanDuty: [UInt16]) {
        self.rowSamples = rowSamples
        self.width = width
        self.ir = ir
        self.film = film
        self.cal = cal
        self.scanDuty = scanDuty
    }
}

public protocol LiveTap: AnyObject {
    func configure(_ info: LiveInfo)
    func push(_ bytes: Data)
}

public final class NoopLiveTap: LiveTap {
    public init() {}
    public func configure(_ info: LiveInfo) {}
    public func push(_ bytes: Data) {}
}

public struct StripMode: Equatable, Sendable {
    public static let maxStrips = 15
    public static let stripWaitSeconds: TimeInterval = 300.0
    public static let maxStripFrames = 6

    public var pitch: Int
    public var trigger: UInt16

    public init(pitch: Int, trigger: UInt16) {
        self.pitch = pitch
        self.trigger = trigger
    }

    public var maxRows: Int {
        Self.maxStripFrames * pitch + pitch / 4
    }
}

public struct StripRec: Equatable, Sendable {
    public var start: Int
    public var film: Int
    public var end: Int
    public var dx: [UInt8]
}

public struct LoopStats: Equatable, Sendable {
    public var bytes: UInt64 = 0
    public var written: UInt64 = 0
    public var reads: UInt64 = 0
    public var cmds: UInt64 = 0
    public var errors: UInt64 = 0
    public var events: UInt32 = 0
    public var overflows: UInt32 = 0
    public var filmSeen: Bool = false
    public var strips: [StripRec] = []
}

public struct ScanOptions: Equatable, Sendable {
    public var base: UInt32
    public var ir: Bool
    public var film: FilmKind
    public var recalibrate: Bool
    public var maxBytes: UInt64
    public var strips: Bool
    public var ignoreLamp: Bool
    public var timeoutMs: UInt32

    public init(
        base: UInt32 = 16,
        ir: Bool = true,
        film: FilmKind = .c41,
        recalibrate: Bool = false,
        maxBytes: UInt64 = 4096 << 20,
        strips: Bool = false,
        ignoreLamp: Bool = false,
        timeoutMs: UInt32 = 1000
    ) {
        self.base = base
        self.ir = ir
        self.film = film
        self.recalibrate = recalibrate
        self.maxBytes = maxBytes
        self.strips = strips
        self.ignoreLamp = ignoreLamp
        self.timeoutMs = timeoutMs
    }
}

public enum ScanTelemetryPhase: String, Sendable {
    case warmingLamp
    case calibrating
    case waitingForFilm
    case scanning
    case stripComplete
    case ejecting
}

public struct ScanTelemetry: Sendable {
    public var phase: ScanTelemetryPhase
    public var bytesWritten: UInt64
    public var rowsApprox: Int
    public var stripIndex: Int
    public var dxFilm: (product: UInt8, generation: UInt8)?

    public init(
        phase: ScanTelemetryPhase,
        bytesWritten: UInt64 = 0,
        rowsApprox: Int = 0,
        stripIndex: Int = 0,
        dxFilm: (product: UInt8, generation: UInt8)? = nil
    ) {
        self.phase = phase
        self.bytesWritten = bytesWritten
        self.rowsApprox = rowsApprox
        self.stripIndex = stripIndex
        self.dxFilm = dxFilm
    }
}

public struct ReplayStats: Equatable, Sendable {
    public var cmds: UInt64 = 0
    public var reads: UInt64 = 0
    public var bytes: UInt64 = 0
    public var errors: UInt64 = 0
    public var stoppedEarly: Bool = false
    public var interrupted: Bool = false
    public var teardownSent: Bool = false
}

public enum Scanner {
    public static let whiteThresh: UInt16 = 40000
    public static let whiteFracPct = 60
    public static let whiteThreshCode: UInt16 = 55000
    public static let whiteFracCodePct = 45
    public static let trailWhite: UInt32 = 24
    public static let sustainedNonWhite: UInt32 = 16
    public static let maxEmpty: UInt32 = 2
    public static let loadWait: UInt32 = 24
    public static let feedWaitSeconds: TimeInterval = 120.0
    public static let filmThresh: UInt16 = 8000
    public static let filmFracPct = 10
    private static let replayMaxRead = 65536

    public static func pitchRows(base: UInt32) -> Int {
        switch base {
        case 4: return 1603
        case 8: return 2405
        default: return 3206
        }
    }

    public static func classifyChunk(
        _ raw: UnsafeRawBufferPointer,
        whiteThresh: UInt16,
        whiteFracPct: Int
    ) -> (isWhite: Bool, hasFilm: Bool) {
        let n = raw.count / 2
        guard n > 0, let base = raw.baseAddress else { return (false, false) }
        var whiteCount = 0
        var filmCount = 0
        #if _endian(little)
        if (UInt(bitPattern: base) & 1) == 0 {
            let ptr = base.assumingMemoryBound(to: UInt16.self)
            for i in 0..<n {
                let v = ptr[i]
                if v > whiteThresh { whiteCount += 1 }
                if v > filmThresh { filmCount += 1 }
            }
        } else {
            for i in 0..<n {
                let v = raw.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self).littleEndian
                if v > whiteThresh { whiteCount += 1 }
                if v > filmThresh { filmCount += 1 }
            }
        }
        #else
        for i in 0..<n {
            let v = raw.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self).littleEndian
            if v > whiteThresh { whiteCount += 1 }
            if v > filmThresh { filmCount += 1 }
        }
        #endif
        let isWhite = whiteCount * 100 >= n * whiteFracPct
        let hasFilm = !isWhite && (filmCount * 100 >= n * filmFracPct)
        return (isWhite, hasFilm)
    }

    public static func chunkIsWhite(_ buf: Data, thresh: UInt16, fracPct: Int) -> Bool {
        buf.withUnsafeBytes { raw in
            classifyChunk(raw, whiteThresh: thresh, whiteFracPct: fracPct).isWhite
        }
    }

    public static func chunkHasFilm(_ buf: Data) -> Bool {
        let n = buf.count / 2
        guard n > 0 else { return false }
        var count = 0
        buf.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            #if _endian(little)
            if (UInt(bitPattern: base) & 1) == 0 {
                let ptr = base.assumingMemoryBound(to: UInt16.self)
                for i in 0..<n {
                    if ptr[i] > filmThresh { count += 1 }
                }
                return
            }
            #endif
            for i in 0..<n {
                let v = raw.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self).littleEndian
                if v > filmThresh { count += 1 }
            }
        }
        return count * 100 >= n * filmFracPct
    }

    private final class AsyncChunkWriter: @unchecked Sendable {
        private static let ringSlots = 4
        private let fh: FileHandle
        private let queue = DispatchQueue(label: "pakon.scan.writer", qos: .utility)
        private let bufferLimit: Int
        private let inFlightSem = DispatchSemaphore(value: ringSlots - 1)
        private let stateLock = NSLock()
        private var writeError: Error?
        private var activeBuffer: Data
        private var freeBuffers: [Data]

        init(fileHandle: FileHandle, bufferLimit: Int = 1 << 20) {
            self.fh = fileHandle
            self.bufferLimit = bufferLimit
            self.activeBuffer = Data()
            self.activeBuffer.reserveCapacity(bufferLimit)
            self.freeBuffers = (0..<(Self.ringSlots - 1)).map { _ in
                var d = Data()
                d.reserveCapacity(bufferLimit)
                return d
            }
        }

        private func currentError() -> Error? {
            stateLock.lock()
            defer { stateLock.unlock() }
            return writeError
        }

        private func setErrorIfNil(_ err: Error) {
            stateLock.lock()
            if writeError == nil { writeError = err }
            stateLock.unlock()
        }

        func write(_ d: Data) throws {
            if let err = currentError() { throw err }
            activeBuffer.append(d)
            if activeBuffer.count >= bufferLimit {
                try submitActiveBuffer()
            }
        }

        private func submitActiveBuffer() throws {
            inFlightSem.wait()
            if let err = currentError() {
                inFlightSem.signal()
                throw err
            }
            stateLock.lock()
            var toWrite = activeBuffer
            var next = freeBuffers.popLast() ?? Data()
            next.removeAll(keepingCapacity: true)
            activeBuffer = next
            stateLock.unlock()

            queue.async { [self] in
                defer {
                    toWrite.removeAll(keepingCapacity: true)
                    self.stateLock.lock()
                    self.freeBuffers.append(toWrite)
                    self.stateLock.unlock()
                    self.inFlightSem.signal()
                }
                if self.currentError() != nil { return }
                do {
                    try self.fh.write(contentsOf: toWrite)
                } catch {
                    self.setErrorIfNil(error)
                }
            }
        }

        func drain() {
            queue.sync {}
        }

        func flush() throws {
            var submitErr: Error?
            if !activeBuffer.isEmpty {
                do {
                    try submitActiveBuffer()
                } catch {
                    submitErr = error
                }
            }
            var syncErr: Error?
            queue.sync {
                if self.currentError() == nil {
                    do {
                        try self.fh.synchronize()
                    } catch {
                        syncErr = error
                    }
                }
            }
            if let err = currentError() ?? submitErr ?? syncErr {
                throw err
            }
        }
    }

    struct LeadBuffer {
        var data = [UInt8]()
        let cap: Int
        let row: Int

        init(cap: Int, row: Int) {
            self.cap = max(0, cap)
            self.row = max(1, row)
            self.data.reserveCapacity(2 * self.cap + Calib.chunkBytes)
        }

        mutating func push(_ chunk: Data) {
            data.append(contentsOf: chunk)
            if data.count > 2 * cap {
                trim()
            }
        }

        mutating func trim() {
            let excess = max(0, data.count - cap)
            let drop = excess - (excess % row)
            if drop > 0 {
                data.removeSubrange(0..<drop)
            }
        }

        mutating func flush(to writer: (Data) throws -> Void, stats s: inout LoopStats, tap: LiveTap?) throws {
            trim()
            let out = Data(data)
            do {
                try writer(out)
            } catch {
                s.errors += 1
                throw error
            }
            s.written += UInt64(out.count)
            tap?.push(out)
            data.removeAll(keepingCapacity: true)
        }
    }

    public static func scanLoopWithTap(
        _ link: PakonLink,
        st: SetupState,
        writeChunk: (Data) throws -> Void,
        flush: () throws -> Void,
        rowBytes: Int,
        timeoutMs: UInt32,
        maxBytes: UInt64,
        white: (UInt16, Int),
        stop: AtomicFlag,
        roll: inout DxRoll,
        strips: StripMode?,
        feedWaitSeconds: TimeInterval = Scanner.feedWaitSeconds,
        tap: LiveTap,
        telemetry: ((ScanTelemetry) -> Void)? = nil,
        out: ScanOut
    ) throws -> LoopStats {
        let stream = try ImageStreamGuard(link: link, chunk: Calib.chunkBytes, depth: Calib.streamDepth)
        let activeLink = stream.link
        var s = LoopStats()
        var buf = [UInt8](repeating: 0, count: Calib.chunkBytes)
        var trailWhite: UInt32 = 0
        var idle: UInt32 = 0
        var nonWhiteRun: UInt32 = 0
        var nonWhiteRow = 0
        var ioErr: Error? = nil
        let started = Date()

        var inStrip = false
        var waiting: Date? = nil
        var stripStart = 0
        var filmRow = 0
        var codeMark = 0
        var warnedLong = false
        let row = max(rowBytes, 1)
        var holding = true
        var lead = LeadBuffer(cap: pakonLeadRows * row, row: row)
        var pendingDark = Data()
        let telemetryIntervalNs: UInt64 = 100_000_000
        var lastTelemetryNs: UInt64 = 0
        var lastTelemetryDx: (UInt8, UInt8)? = nil
        var scanningTelemetrySent = false

        func rowsWritten() -> Int { Int(s.written) / row }
        func newCodes(from mark: Int) -> [UInt8] {
            let start = min(mark, roll.code.count)
            return roll.code[start...].map(\.frameRaw)
        }

        out("  [sm] driven image phase: read 0x86 + event service (no re-arm); stop on \(Self.trailWhite) trailing open-gate chunks, \(maxEmpty) empty windows after film, \(maxBytes >> 20) MB cap, or Stop")
        if strips != nil {
            out("  [sm] strip mode: up to \(StripMode.maxStrips) strips; ends on Stop or \(Int(StripMode.stripWaitSeconds)) s with no new strip")
        }

        while true {
            if stop.value {
                out("  [sm] stop requested -> end of roll (\(s.bytes) bytes\(s.filmSeen ? "" : ", no film seen"))")
                break
            }
            if let w = waiting, Date().timeIntervalSince(w) >= StripMode.stripWaitSeconds {
                out("  [sm] no new strip within \(Int(StripMode.stripWaitSeconds)) s -> end of roll")
                break
            }

            var got = 0
            var readErr: Error? = nil
            do {
                got = try buf.withUnsafeMutableBytes { raw in
                    try activeLink.recvImage(into: raw, timeoutMs: Calib.imgTimeoutMs)
                }
            } catch {
                readErr = error
            }

            if got > 0 {
                let (whiteChunk, filmChunk) = buf.withUnsafeBytes { raw in
                    classifyChunk(
                        UnsafeRawBufferPointer(start: raw.baseAddress, count: got),
                        whiteThresh: white.0,
                        whiteFracPct: white.1
                    )
                }
                let chunk = Data(buf[0..<got])
                s.bytes += UInt64(got)
                s.reads += 1
                idle = 0

                if whiteChunk {
                    nonWhiteRun = 0
                    pendingDark.removeAll(keepingCapacity: true)
                } else {
                    if nonWhiteRun == 0 {
                        nonWhiteRow = rowsWritten()
                    }
                    nonWhiteRun += 1
                }

                let sustained = nonWhiteRun >= sustainedNonWhite && !inStrip && (strips != nil || !s.filmSeen)
                let arrived = waiting != nil ? (filmChunk || sustained) : !whiteChunk

                if holding && arrived {
                    holding = false
                    let nextStrip = waiting != nil
                    waiting = nil
                    if nextStrip {
                        stripStart = rowsWritten()
                    }
                    do {
                        try lead.flush(to: writeChunk, stats: &s, tap: tap)
                    } catch {
                        out("  [sm] image write error: \(error.localizedDescription)")
                        ioErr = error
                        break
                    }
                    if nextStrip {
                        nonWhiteRow = rowsWritten()
                    }
                    if !pendingDark.isEmpty {
                        do {
                            try writeChunk(pendingDark)
                        } catch {
                            s.errors += 1
                            out("  [sm] image write error: \(error.localizedDescription)")
                            ioErr = error
                            break
                        }
                        s.written += UInt64(pendingDark.count)
                        tap.push(pendingDark)
                        pendingDark.removeAll(keepingCapacity: true)
                    }
                    if nextStrip {
                        SessionOps.panel(activeLink, st: st, word: PakonConstants.panelScanning, timeoutMs: timeoutMs, out: out)
                    }
                }

                let pre = rowsWritten()
                if holding {
                    if waiting != nil && !whiteChunk {
                        pendingDark.append(chunk)
                    } else {
                        lead.push(chunk)
                    }
                } else {
                    do {
                        try writeChunk(chunk)
                    } catch {
                        s.errors += 1
                        out("  [sm] image write error: \(error.localizedDescription)")
                        ioErr = error
                        break
                    }
                    s.written += UInt64(got)
                    tap.push(chunk)
                }

                s.cmds += 1
                var optRoll: DxRoll? = roll
                do {
                    let ev = try ScanCommand.serviceEvents(activeLink, low: st.low, scn: st.scn, timeoutMs: timeoutMs, roll: &optRoll)
                    if let updated = optRoll { roll = updated }
                    s.events += ev.serviced
                    if (ev.hostFlags & PakonConstants.hostFlagOverflow) != 0 {
                        s.overflows += 1
                    }
                } catch ScanError.noDevice {
                    if let updated = optRoll { roll = updated }
                    s.errors += 1
                    out("  [sm] scanner disconnected -> aborting")
                    break
                } catch {
                    if let updated = optRoll { roll = updated }
                    s.errors += 1
                }

                if whiteChunk {
                    if inStrip || (strips == nil && s.filmSeen) {
                        trailWhite += 1
                        if trailWhite >= Self.trailWhite {
                            guard let m = strips else {
                                out("  [sm] end-of-roll: \(trailWhite) open-gate chunks after film -> film fully scanned (\(s.bytes) bytes)")
                                break
                            }
                            let end = rowsWritten()
                            let n = s.strips.count + 1
                            let dxCodes = newCodes(from: codeMark)
                            codeMark = roll.code.count
                            out("  [sm] strip \(n) done: rows \(stripStart)-\(end), \(dxCodes.count) DX codes")
                            s.strips.append(StripRec(start: stripStart, film: filmRow, end: end, dx: dxCodes))
                            inStrip = false
                            trailWhite = 0
                            scanningTelemetrySent = false
                            telemetry?(ScanTelemetry(phase: .stripComplete, bytesWritten: s.written, rowsApprox: end, stripIndex: n - 1, dxFilm: roll.film))
                            if n >= StripMode.maxStrips {
                                out("  [sm] \(StripMode.maxStrips) strips -> end of roll")
                                break
                            }
                            var seq = FrameSeq()
                            Setup.dxStart(&seq, state: st, trigger: m.trigger)
                            if (try? ScanCommand.runSeq(activeLink, seq: seq, timeoutMs: timeoutMs)) == nil {
                                s.errors += 1
                                out("  [sm] DX start (0x91) for the next strip failed")
                            }
                            SessionOps.panel(activeLink, st: st, word: PakonConstants.panelNextStrip, timeoutMs: timeoutMs, out: out)
                            out("  [sm] feed strip \(n + 1)")
                            waiting = Date()
                            holding = true
                            telemetry?(ScanTelemetry(phase: .waitingForFilm, bytesWritten: s.written, rowsApprox: end, stripIndex: s.strips.count, dxFilm: roll.film))
                        }
                    }
                } else {
                    if inStrip || s.filmSeen {
                        trailWhite = 0
                    }
                    if filmChunk || sustained {
                        let entered = !inStrip || !s.filmSeen
                        if !inStrip && strips != nil {
                            filmRow = filmChunk ? pre : nonWhiteRow
                            warnedLong = false
                            out("  [sm] film detected · strip \(s.strips.count + 1) at \(s.bytes) bytes")
                        } else if !s.filmSeen {
                            out("  [sm] film detected at \(s.bytes) bytes")
                        }
                        s.filmSeen = true
                        inStrip = true
                        trailWhite = 0
                        if entered {
                            SessionOps.panel(activeLink, st: st, word: PakonConstants.panelScanning, timeoutMs: timeoutMs, out: out)
                        }
                    }
                }

                if s.filmSeen && !holding && inStrip {
                    let curDx = roll.film
                    let dxChanged: Bool = {
                        switch (lastTelemetryDx, curDx) {
                        case (.none, .none): return false
                        case (.some(let a), .some(let b)): return a.0 != b.0 || a.1 != b.1
                        default: return true
                        }
                    }()
                    let nowNs = DispatchTime.now().uptimeNanoseconds
                    if !scanningTelemetrySent || dxChanged || (nowNs &- lastTelemetryNs) >= telemetryIntervalNs {
                        lastTelemetryNs = nowNs
                        lastTelemetryDx = curDx
                        scanningTelemetrySent = true
                        telemetry?(ScanTelemetry(phase: .scanning, bytesWritten: s.written, rowsApprox: rowsWritten(), stripIndex: s.strips.count, dxFilm: curDx))
                    }
                }

                if let m = strips, inStrip {
                    let len = max(0, rowsWritten() - filmRow)
                    if !warnedLong && len > m.maxRows {
                        warnedLong = true
                        out("  [sm] warning: strip \(s.strips.count + 1) is longer than \(StripMode.maxStripFrames) frames (two strips with no gap?)")
                    }
                }

                if maxBytes > 0 && s.written >= maxBytes {
                    out("  [sm] hit safety cap \(maxBytes >> 20) MB -> stopping")
                    break
                }
                if !s.filmSeen && Date().timeIntervalSince(started) >= feedWaitSeconds {
                    out("  [sm] no film fed within \(Int(feedWaitSeconds)) s -> aborting")
                    break
                }
                continue
            }

            if let err = readErr {
                switch err {
                case ScanError.timeout:
                    break
                case ScanError.noDevice:
                    s.errors += 1
                    out("  [sm] scanner disconnected -> aborting")
                    // Break outer loop
                    readErr = ScanError.noDevice
                default:
                    s.errors += 1
                }
                if case ScanError.noDevice = err { break }
            }

            var hf: UInt8 = 0
            var eventPending = false
            s.cmds += 1
            var optRoll: DxRoll? = roll
            do {
                let ev = try ScanCommand.serviceEvents(activeLink, low: st.low, scn: st.scn, timeoutMs: timeoutMs, roll: &optRoll)
                if let updated = optRoll { roll = updated }
                hf = ev.hostFlags
                s.events += ev.serviced
                eventPending = (hf & PakonConstants.hostFlagEvent) != 0
            } catch ScanError.noDevice {
                if let updated = optRoll { roll = updated }
                s.errors += 1
                out("  [sm] scanner disconnected -> aborting")
                break
            } catch {
                if let updated = optRoll { roll = updated }
                s.errors += 1
            }

            if !s.filmSeen && Date().timeIntervalSince(started) >= feedWaitSeconds {
                out("  [sm] no film fed within \(Int(feedWaitSeconds)) s -> aborting")
                break
            }
            if eventPending {
                continue
            }
            idle += 1
            if !s.filmSeen {
                if idle >= loadWait {
                    out("  [sm] no film fed within ~\(UInt64(idle) * UInt64(Calib.imgTimeoutMs / 1000)) s -> aborting")
                    break
                }
                out(String(format: "  [sm] waiting for film... (%u/%u, HOST st=0x%02x)", idle, loadWait, hf))
                continue
            }
            if waiting != nil {
                continue
            }
            out(String(format: "  [sm] empty read after film, HOST st=0x%02x (idle %u/%u)", hf, idle, maxEmpty))
            if idle >= maxEmpty {
                out("  [sm] stream ended (no data for \(idle) windows) -> end of roll")
                break
            }
        }

        if !s.filmSeen && ioErr == nil {
            do {
                try lead.flush(to: writeChunk, stats: &s, tap: nil)
            } catch {
                ioErr = error
            }
        }
        if strips != nil && inStrip {
            let end = rowsWritten()
            let dxCodes = newCodes(from: codeMark)
            out("  [sm] strip \(s.strips.count + 1) ended early: rows \(stripStart)-\(end)")
            s.strips.append(StripRec(start: stripStart, film: filmRow, end: end, dx: dxCodes))
            telemetry?(ScanTelemetry(phase: .stripComplete, bytesWritten: s.written, rowsApprox: end, stripIndex: s.strips.count - 1, dxFilm: roll.film))
        }
        do {
            try flush()
        } catch {
            s.errors += 1
            if ioErr == nil { ioErr = error }
        }
        out("  [sm] event service: \(s.events) events acknowledged, \(s.overflows) FIFO-overflow flags")
        out("  [sm] dx: \(roll)")
        stream.stop()
        if let e = ioErr {
            throw ScanError.usb("image write: \(e.localizedDescription)")
        }
        return s
    }

    public static func stripsJSON(rowSamples: Int, strips: [StripRec]) -> String {
        var j = "{\n  \"version\": 1,\n  \"row_samples\": \(rowSamples),\n  \"strips\": [\n"
        for (i, st) in strips.enumerated() {
            let dx = st.dx.map(String.init).joined(separator: ", ")
            j += "    {\"start\": \(st.start), \"film\": \(st.film), \"end\": \(st.end), \"dx\": [\(dx)]}\(i + 1 < strips.count ? "," : "")\n"
        }
        j += "  ]\n}\n"
        return j
    }

    public static func dxJSON(roll: DxRoll) -> String? {
        guard let (prod, gen) = roll.film else { return nil }
        return "{\n  \"version\": 1,\n  \"product\": \(prod),\n  \"generation\": \(gen),\n  \"codes\": \(roll.codes),\n  \"rejected\": \(roll.rejected),\n  \"reads\": \(roll.blocks)\n}\n"
    }

    private static func stripsDict(rowSamples: Int, strips: [StripRec]) -> [String: Any] {
        [
            "version": 1,
            "row_samples": rowSamples,
            "strips": strips.map { st -> [String: Any] in
                [
                    "start": st.start,
                    "film": st.film,
                    "end": st.end,
                    "dx": st.dx.map(Int.init),
                ]
            },
        ]
    }

    private static func dxDict(roll: DxRoll) -> [String: Any]? {
        guard let (prod, gen) = roll.film else { return nil }
        return [
            "version": 1,
            "product": Int(prod),
            "generation": Int(gen),
            "codes": roll.codes,
            "rejected": roll.rejected,
            "reads": roll.blocks,
        ]
    }

    private static func recordSidecarValue(_ image: URL, section: SidecarSection, value: Any, out: ScanOut) throws {
        do {
            try Sidecar.set(image, section: section, value: value)
        } catch {
            out("cannot write the \(section.key) section of '\(Sidecar.path(for: image).path)': \(error.localizedDescription)")
            throw error
        }
    }

    public static func scanCodeWithTap(
        _ link: PakonLink,
        eeprom: Eeprom,
        eepromDir: URL,
        image: URL,
        opt: ScanOptions,
        stop: AtomicFlag,
        tap: LiveTap,
        telemetry: ((ScanTelemetry) -> Void)? = nil,
        out: ScanOut
    ) throws -> LoopStats {
        let s = try SessionOps.setupSession(link, eeprom: eeprom, base: opt.base, ir: opt.ir, timeoutMs: opt.timeoutMs, out: out)
        let t = max(opt.timeoutMs, 2000)
        let td = TeardownGuard(link: link, st: s.st, timeoutMs: t)

        var statsResult: Result<LoopStats, Error>
        do {
            let st = try scanBody(link, session: s, eepromDir: eepromDir, image: image, opt: opt, stop: stop, tap: tap, telemetry: telemetry, out: out)
            statsResult = .success(st)
        } catch {
            statsResult = .failure(error)
        }

        let tdOk = (try? td.finish()) != nil
        out("teardown (code-built): \(tdOk ? "OK" : "FAILED")")

        if case .success(let stats) = statsResult, stats.filmSeen, !stop.value {
            telemetry?(ScanTelemetry(phase: .ejecting, bytesWritten: stats.written, stripIndex: stats.strips.count))
            do {
                _ = try Transport.ejectTail(link, st: s.st, eeprom: s.eeprom, timeoutMs: t, stop: stop, out: out)
            } catch {
                out("eject-tail: \(error.localizedDescription)")
            }
        }
        SessionOps.panel(link, st: s.st, word: PakonConstants.panelIdle, timeoutMs: t, out: out)

        let stats = try statsResult.get()
        guard stats.filmSeen else {
            throw ScanError.proto("no film seen")
        }
        return stats
    }

    private static func scanBody(
        _ link: PakonLink,
        session s: ScanSession,
        eepromDir: URL,
        image: URL,
        opt: ScanOptions,
        stop: AtomicFlag,
        tap: LiveTap,
        telemetry: ((ScanTelemetry) -> Void)? = nil,
        out: ScanOut
    ) throws -> LoopStats {
        let t = max(opt.timeoutMs, 2000)
        let period = s.ledPeriod
        let offset = s.offset
        let eb = EepromBase(base: opt.base)!

        let filmDesc: String
        switch opt.film {
        case .bw: filmDesc = "B&W (silver)"
        case .slide: filmDesc = "slide (colour reversal)"
        case .bwc41: filmDesc = "B&W C-41 (chromogenic)"
        case .c41: filmDesc = "colour negative"
        }
        out("film: \(filmDesc)")

        telemetry?(ScanTelemetry(phase: .warmingLamp))
        try Calib.lampWaitWithStop(link, st: s.st, timeoutMs: t, ignoreFault: opt.ignoreLamp, who: "scan-code", stop: stop, out: out)
        telemetry?(ScanTelemetry(phase: .calibrating))
        let res: CalResult
        do {
            res = try Calib.scanCalibrateWithStop(link, session: s, timeoutMs: t, eepromDir: eepromDir, film: opt.film, force: opt.recalibrate, stop: stop, out: out)
        } catch {
            out("scan-code: calibration failed")
            throw error
        }

        let density = opt.film.density
        let scanDuty = (0..<4).map { LightCal.scanDuty(openDuty: res.duty[$0], density: density[$0], period: period) }
        do {
            try recordSidecarValue(image, section: .flat, value: Calib.flatDict(serial: s.eeprom.serial, offset: offset, base: opt.base, film: opt.film, res: res, scanDuty: scanDuty), out: out)
            try recordSidecarValue(image, section: .film, value: opt.film.name, out: out)
        } catch {
            throw ScanError.usb(error.localizedDescription)
        }
        out("flat field -> \(Sidecar.path(for: image).path)")

        let b = s.eeprom.base(eb)
        let a = s.eeprom.adjust(eb)
        let speed = s.mode.ir
            ? Setup.motorSpeed(eepromSpeed: b.motorSpeedIr, adjust: a.ir, model: s.model)
            : Setup.motorSpeed(eepromSpeed: b.motorSpeed, adjust: a.normal, model: s.model)

        out("calibrated: gains \(res.gain[0])/\(res.gain[1])/\(res.gain[2]), offsets \(res.off[0])/\(res.off[1])/\(res.off[2]), currents \(res.cur[0])/\(res.cur[1])/\(res.cur[2])/\(res.cur[3]), scan duties \(scanDuty[0])/\(scanDuty[1])/\(scanDuty[2])/\(scanDuty[3]), motor speed \(speed)")

        FileManager.default.createFile(atPath: image.path, contents: nil)
        let fh: FileHandle
        do {
            fh = try FileHandle(forWritingTo: image)
        } catch {
            out("cannot open image '\(image.path)'")
            throw ScanError.usb(error.localizedDescription)
        }
        defer { try? fh.close() }

        // 4-slot 1 MiB async ring writer so disk I/O never stalls the USB read loop
        let asyncWriter = AsyncChunkWriter(fileHandle: fh, bufferLimit: 1 << 20)
        defer { asyncWriter.drain() }
        func writeChunk(_ d: Data) throws {
            try asyncWriter.write(d)
        }
        func flushChunks() throws {
            try asyncWriter.flush()
        }

        var st = s.st
        var seq = FrameSeq()
        do {
            try Setup.scanStart(&seq, state: &st, pixelStart: offset, duty: scanDuty, period: period, motorSpeed: speed, trigger: s.mode.trigger)
        } catch {
            throw ScanError.param(error.localizedDescription)
        }
        do {
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: t)
        } catch {
            out("scan-code: scan start failed")
            throw error
        }

        SessionOps.panel(link, st: st, word: PakonConstants.panelWaitFilm, timeoutMs: t, out: out)
        out("  [sm] motor start (a0) sent -- feed the film now")
        telemetry?(ScanTelemetry(phase: .waitingForFilm))

        var roll = DxRoll()
        let width = res.linePx - res.px0
        let rowSamples = LightCal.blocks(ir: res.ir) * width
        let stripMode = opt.strips ? StripMode(pitch: pitchRows(base: opt.base), trigger: s.mode.trigger) : nil
        tap.configure(LiveInfo(rowSamples: rowSamples, width: width, ir: res.ir, film: opt.film, cal: res, scanDuty: scanDuty))

        let stats = try scanLoopWithTap(
            link, st: st, writeChunk: writeChunk, flush: flushChunks,
            rowBytes: rowSamples * 2, timeoutMs: opt.timeoutMs, maxBytes: opt.maxBytes,
            white: (whiteThreshCode, whiteFracCodePct), stop: stop, roll: &roll,
            strips: stripMode, tap: tap, telemetry: telemetry, out: out
        )

        if stripMode != nil {
            try? recordSidecarValue(image, section: .strips, value: stripsDict(rowSamples: rowSamples, strips: stats.strips), out: out)
        }
        if let dxd = dxDict(roll: roll) {
            try? recordSidecarValue(image, section: .dx, value: dxd, out: out)
        }

        out("scan-code: \(stats.reads) image reads, \(stats.written) bytes -> \(image.path) (\(stats.errors) errors)\(stats.filmSeen ? "" : " -- no film seen")")
        return stats
    }

    // MARK: - Replay fallback (when no EEPROM archive)

    private static func isMotorStart(_ b: [UInt8]) -> Bool {
        b.count >= 5 && b[0] == 0x04 && b[1] == 0x03 && (b[2] == BusAddress.picM.rawValue || b[2] == BusAddress.picMPlus.rawValue) && b[3] == 0 && b[4] == 0xA0
    }

    private static func isResetFifos(_ b: [UInt8]) -> Bool {
        let low8a = b.count >= 5 && b[0] == PacketType.command.rawValue && b[1] == 0x03 &&
            (b[2] == BusAddress.picL.rawValue || b[2] == BusAddress.picLPlus.rawValue) && b[3] == 0x00 && b[4] == 0x8A
        let host84 = b.count >= 6 && b[0] == PacketType.write.rawValue && b[1] == 0x04 &&
            b[2] == BusAddress.host.rawValue && b[3] == 0x01 && b[4] == 0x84 && b[5] == 0x02
        return low8a || host84
    }

    private static func sendRaw(_ link: PakonLink, _ b: [UInt8], timeoutMs: UInt32) throws -> Data {
        _ = try link.sendCmd(Data(b), timeoutMs: timeoutMs)
        return try link.recvCmd(maxLength: pakonPacketSize, timeoutMs: timeoutMs)
    }

    private static func replayTeardown(_ link: PakonLink, lines: [ScriptLine], timeoutMs: UInt32, st: inout ReplayStats) -> UInt64 {
        guard let last = lines.lastIndex(where: { if case .image = $0 { return true }; return false }) else { return 0 }
        var n: UInt64 = 0
        for l in lines[(last + 1)...] {
            let ok: Bool
            switch l {
            case .out(let b):
                ok = (try? sendRaw(link, b, timeoutMs: timeoutMs)) != nil
            case .control(let c):
                ok = ScriptParser.parseControl(c).map { (try? link.control($0, timeoutMs: timeoutMs)) != nil } ?? false
            case .image:
                continue
            }
            if !ok { st.errors += 1 }
            st.cmds += 1
            n += 1
        }
        return n
    }

    public static func replayScanWithTap(
        _ link: PakonLink,
        lines: [ScriptLine],
        writeChunk: (Data) throws -> Void,
        flush: () throws -> Void,
        timeoutMs: UInt32,
        autostop: Bool,
        drain: Bool,
        stop: AtomicFlag,
        tap: LiveTap,
        out: ScanOut
    ) throws -> ReplayStats {
        do {
            try ScriptParser.checkScript(lines)
        } catch {
            throw ScanError.param(error.localizedDescription)
        }
        var st = ReplayStats()
        var stream: ImageStreamGuard? = nil
        defer { stream?.stop() }

        var buf = [UInt8](repeating: 0, count: replayMaxRead)
        var filmSeen = false, armed = false
        var trailWhite: UInt32 = 0
        var ioErr: Error? = nil

        if autostop {
            out("  [autostop] will arm at motor-start, then stop at end-of-roll white (\(Self.trailWhite) trailing-white chunks after film)")
        }

        for l in lines {
            if stop.value {
                out("  [interrupt] Stop requested: replaying captured teardown...")
                st.stoppedEarly = true
                st.interrupted = true
                break
            }
            switch l {
            case .out(let b):
                if isResetFifos(b) {
                    stream?.stop()
                    stream = nil
                }
                if !armed && isMotorStart(b) {
                    armed = true
                    if autostop {
                        out("  [autostop] motor started at read \(st.reads) -> arming end-of-roll")
                    }
                }
                if (try? sendRaw(link, b, timeoutMs: timeoutMs)) == nil {
                    st.errors += 1
                }
                if isMotorStart(b) && stream == nil {
                    stream = try ImageStreamGuard(link: link, chunk: Calib.chunkBytes, depth: Calib.streamDepth)
                }
                st.cmds += 1
            case .image(let wantRaw):
                let want = max(0, min(wantRaw, replayMaxRead))
                var got = 0
                var readErr: Error? = nil
                do {
                    got = try buf.withUnsafeMutableBytes { raw in
                        let sub = UnsafeMutableRawBufferPointer(start: raw.baseAddress, count: want)
                        return try link.recvImage(into: sub, timeoutMs: Calib.imgTimeoutMs)
                    }
                } catch {
                    readErr = error
                }
                if got > 0 {
                    let chunk = Data(buf[0..<got])
                    do {
                        try writeChunk(chunk)
                    } catch {
                        st.errors += 1
                        ioErr = error
                        st.reads += 1
                        break
                    }
                    st.bytes += UInt64(got)
                    if armed { tap.push(chunk) }
                }
                if let err = readErr, case ScanError.timeout = err {
                    // ignore timeout
                } else if readErr != nil {
                    st.errors += 1
                }
                st.reads += 1
                if st.reads % 1000 == 0 {
                    out("  ... \(st.reads) image reads, \(st.bytes) bytes")
                }
                if autostop && armed && got > 0 {
                    let (isWhite, hasFilm) = buf.withUnsafeBytes { raw in
                        classifyChunk(
                            UnsafeRawBufferPointer(start: raw.baseAddress, count: got),
                            whiteThresh: whiteThresh,
                            whiteFracPct: whiteFracPct
                        )
                    }
                    if isWhite {
                        if filmSeen {
                            trailWhite += 1
                            if trailWhite >= Self.trailWhite {
                                out("  [autostop] end-of-roll white (\(trailWhite) chunks) after \(st.reads) reads / \(st.bytes) bytes -> stopping early")
                                st.stoppedEarly = true
                            }
                        }
                    } else if hasFilm {
                        if !filmSeen { out("  [autostop] film detected at read \(st.reads)") }
                        filmSeen = true
                        trailWhite = 0
                    }
                }
                if st.stoppedEarly || ioErr != nil { break }
            case .control(let c):
                if let x = ScriptParser.parseControl(c), (try? link.control(x, timeoutMs: timeoutMs)) == nil {
                    st.errors += 1
                }
            }
            if st.stoppedEarly || ioErr != nil { break }
        }

        if st.stoppedEarly || ioErr != nil {
            stream?.stop(); stream = nil
            out("  [teardown] replaying captured teardown (stop + engine reset)...")
            let n = replayTeardown(link, lines: lines, timeoutMs: timeoutMs, st: &st)
            out("  [teardown] \(n) commands replayed")
            st.teardownSent = true
        } else if drain {
            out("  [drain] script exhausted, draining 0x86 until scanner signals done...")
            if stream == nil {
                stream = try ImageStreamGuard(link: link, chunk: Calib.chunkBytes, depth: Calib.streamDepth)
            }
            let poll = try! Frame(type: .readStatus, data: [BusAddress.host.rawValue])
            var chunk = [UInt8](repeating: 0, count: 20480)
            while !stop.value {
                if (try? ScanCommand.cmd(link, frame: poll, reply: true, timeoutMs: timeoutMs)) == nil {
                    st.errors += 1
                }
                st.cmds += 1
                let got = (try? chunk.withUnsafeMutableBytes { try link.recvImage(into: $0, timeoutMs: Calib.imgTimeoutMs) }) ?? 0
                if got > 0 {
                    let d = Data(chunk[0..<got])
                    do {
                        try writeChunk(d)
                    } catch {
                        st.errors += 1
                        ioErr = error
                        st.reads += 1
                        break
                    }
                    st.bytes += UInt64(got)
                    tap.push(d)
                }
                st.reads += 1
                if got == 0 { break }
            }
            stream?.stop(); stream = nil
            if stop.value || ioErr != nil {
                if stop.value {
                    out("  [interrupt] Stop during drain: replaying captured teardown...")
                    st.interrupted = true
                } else {
                    out("  [teardown] write error during drain: replaying captured teardown...")
                }
                let n = replayTeardown(link, lines: lines, timeoutMs: timeoutMs, st: &st)
                out("  [teardown] \(n) commands replayed")
                st.teardownSent = true
            }
        } else {
            stream?.stop(); stream = nil
        }

        do {
            try flush()
        } catch {
            st.errors += 1
            if ioErr == nil { ioErr = error }
        }
        if let e = ioErr {
            throw ScanError.usb("image write: \(e.localizedDescription)")
        }
        if st.interrupted {
            throw ScanError.proto("interrupted: the raw is truncated")
        }
        return st
    }
}
