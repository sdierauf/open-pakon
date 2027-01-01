import Foundation
import Synchronization
import PakonProto
import PakonUSB

public struct LinkSessionAction: Codable, Equatable, Sendable {
    public var kind: String
    public var film: String?
    public var base: UInt32?
    public var ir: Bool?
    public var strips: Bool?
    public var recalibrate: Bool?
    public var ignoreLamp: Bool?
    public var maxBytes: UInt64?
    public var succeeded: Bool?
    public var expectedRawBytes: UInt64?
    public var expectedRawSha256: String?

    public init(
        kind: String,
        film: String? = nil,
        base: UInt32? = nil,
        ir: Bool? = nil,
        strips: Bool? = nil,
        recalibrate: Bool? = nil,
        ignoreLamp: Bool? = nil,
        maxBytes: UInt64? = nil,
        succeeded: Bool? = nil,
        expectedRawBytes: UInt64? = nil,
        expectedRawSha256: String? = nil
    ) {
        self.kind = kind
        self.film = film
        self.base = base
        self.ir = ir
        self.strips = strips
        self.recalibrate = recalibrate
        self.ignoreLamp = ignoreLamp
        self.maxBytes = maxBytes
        self.succeeded = succeeded
        self.expectedRawBytes = expectedRawBytes
        self.expectedRawSha256 = expectedRawSha256
    }
}

public struct LinkSessionManifest: Codable, Equatable, Sendable {
    public var version: Int
    public var recordedAt: String
    public var scannerModel: String?
    public var serial: UInt32?
    public var coldDetected: Bool
    public var firmwareLoaded: Bool
    public var firmwareSource: String?
    public var eepromArchived: Bool?
    public var imageTruncated: Bool?
    public var actions: [LinkSessionAction]?
    public var notes: String?

    public init(
        version: Int = 2,
        recordedAt: String = LinkTraceRecorder.isoTimestamp(),
        scannerModel: String? = nil,
        serial: UInt32? = nil,
        coldDetected: Bool = false,
        firmwareLoaded: Bool = false,
        firmwareSource: String? = nil,
        eepromArchived: Bool? = nil,
        imageTruncated: Bool? = nil,
        actions: [LinkSessionAction]? = nil,
        notes: String? = nil
    ) {
        self.version = version
        self.recordedAt = recordedAt
        self.scannerModel = scannerModel
        self.serial = serial
        self.coldDetected = coldDetected
        self.firmwareLoaded = firmwareLoaded
        self.firmwareSource = firmwareSource
        self.eepromArchived = eepromArchived
        self.imageTruncated = imageTruncated
        self.actions = actions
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
    public var truncated: Bool?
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
        truncated: Bool? = nil,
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
        self.truncated = truncated
        self.err = err
    }
}

enum LinkTraceEncoding {
    static func bytesToHex(_ bytes: [UInt8]) -> String {
        HexCodec.encode(bytes)
    }

    static func dataToHex(_ data: Data) -> String {
        HexCodec.encode(data)
    }

    static func hexToData(_ hex: String) -> Data? {
        HexCodec.decodeData(hex)
    }

    static func encodeError(_ error: Error) -> String {
        let se: ScanError
        if let scanErr = error as? ScanError {
            se = scanErr
        } else if let usbErr = error as? USBError {
            se = ScanError.from(usbErr)
        } else {
            return "usb:\(error.localizedDescription)"
        }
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

public final class LinkTraceRecorder: Sendable {
    public let directory: URL
    public let manifestURL: URL
    public let wireURL: URL
    public let imageURL: URL
    public let maxImageBytes: UInt64?

    private struct State: @unchecked Sendable {
        let encoder: JSONEncoder
        let prettyEncoder: JSONEncoder
        let wireHandle: FileHandle
        let imageHandle: FileHandle
        var imageOffset: UInt64 = 0
        var manifest: LinkSessionManifest
        var lastWriteError: String?
    }

    private let startUptime: TimeInterval
    private let state: Mutex<State>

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

        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // Always start a fresh trace so re-using a capture directory never concatenates stale events/bytes.
        guard fm.createFile(atPath: wireURL.path, contents: Data()),
              fm.createFile(atPath: imageURL.path, contents: Data()) else {
            throw ScanError.usb("failed to initialize trace files in \(directory.path)")
        }
        let wireHandle = try FileHandle(forWritingTo: wireURL)
        let imageHandle = try FileHandle(forWritingTo: imageURL)
        let prettyEncoder = JSONEncoder()
        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let initialState = State(
            encoder: JSONEncoder(),
            prettyEncoder: prettyEncoder,
            wireHandle: wireHandle,
            imageHandle: imageHandle,
            imageOffset: 0,
            manifest: initialManifest,
            lastWriteError: nil
        )
        self.state = Mutex(initialState)
        try state.withLock { st in
            try Self.writeManifestLocked(st, to: manifestURL)
        }
    }

    deinit {
        flush()
        state.withLock { st in
            try? st.wireHandle.close()
            try? st.imageHandle.close()
        }
    }

    public func currentTime() -> Double {
        max(0, ProcessInfo.processInfo.systemUptime - startUptime)
    }

    public func currentManifest() -> LinkSessionManifest {
        state.withLock { $0.manifest }
    }

    public var writeError: String? {
        state.withLock { $0.lastWriteError }
    }

    public func updateManifest(_ body: (inout LinkSessionManifest) -> Void) {
        let logMsg: String? = state.withLock { st in
            body(&st.manifest)
            do {
                try Self.writeManifestLocked(st, to: manifestURL)
                return nil
            } catch {
                let msg = "manifest write failed: \(error.localizedDescription)"
                st.lastWriteError = msg
                return msg
            }
        }
        if let logMsg {
            ScanLogger.log(0, "trace recorder: \(logMsg)")
        }
    }

    private static func writeManifestLocked(_ st: State, to url: URL) throws {
        let data = try st.prettyEncoder.encode(st.manifest)
        try data.write(to: url, options: .atomic)
    }

    public func recordEvent(_ event: LinkTraceEvent) {
        let logMsg: String? = state.withLock { st in
            guard var data = try? st.encoder.encode(event) else { return nil }
            data.append(0x0A)
            do {
                try st.wireHandle.write(contentsOf: data)
                return nil
            } catch {
                let msg = "wire.jsonl write failed: \(error.localizedDescription)"
                st.lastWriteError = msg
                return msg
            }
        }
        if let logMsg {
            ScanLogger.log(0, "trace recorder: \(logMsg)")
        }
    }

    public struct ImageChunkWriteResult: Sendable {
        public let offset: UInt64
        public let written: Int
        public let truncated: Bool
        public let error: String?
    }

    public func recordImageChunk(_ data: Data) -> ImageChunkWriteResult {
        let (result, logMsg): (ImageChunkWriteResult, String?) = state.withLock { st in
            let off = st.imageOffset
            guard !data.isEmpty else {
                return (ImageChunkWriteResult(offset: off, written: 0, truncated: false, error: nil), nil)
            }

            let slice: Data
            let truncated: Bool
            if let cap = maxImageBytes {
                if st.imageOffset >= cap {
                    if st.manifest.imageTruncated != true {
                        st.manifest.imageTruncated = true
                        try? Self.writeManifestLocked(st, to: manifestURL)
                    }
                    return (ImageChunkWriteResult(offset: off, written: 0, truncated: true, error: nil), nil)
                }
                let remaining = Int(min(UInt64(data.count), cap - st.imageOffset))
                if remaining < data.count {
                    slice = data.prefix(remaining)
                    truncated = true
                } else {
                    slice = data
                    truncated = false
                }
            } else {
                slice = data
                truncated = false
            }

            do {
                try st.imageHandle.write(contentsOf: slice)
                st.imageOffset &+= UInt64(slice.count)
                if truncated && st.manifest.imageTruncated != true {
                    st.manifest.imageTruncated = true
                    try? Self.writeManifestLocked(st, to: manifestURL)
                }
                return (ImageChunkWriteResult(offset: off, written: slice.count, truncated: truncated, error: nil), nil)
            } catch {
                let msg = "image.bin write failed: \(error.localizedDescription)"
                st.lastWriteError = msg
                if st.manifest.imageTruncated != true {
                    st.manifest.imageTruncated = true
                    try? Self.writeManifestLocked(st, to: manifestURL)
                }
                return (ImageChunkWriteResult(offset: off, written: 0, truncated: true, error: msg), msg)
            }
        }
        if let logMsg {
            ScanLogger.log(0, "trace recorder: \(logMsg)")
        }
        return result
    }

    public func flush() {
        state.withLock { st in
            try? Self.writeManifestLocked(st, to: manifestURL)
            try? st.wireHandle.synchronize()
            try? st.imageHandle.synchronize()
        }
    }
}

public final class RecordingPakonLink: PakonLink, @unchecked Sendable {
    public let inner: PakonLink
    public let recorder: LinkTraceRecorder
    private let streamState = Mutex<Bool>(false)

    public var clock: any ScanClock { inner.clock }
    public var isReplaying: Bool { inner.isReplaying }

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
            let writeRes = recorder.recordImageChunk(chunk)
            recorder.recordEvent(LinkTraceEvent(
                t: t,
                op: "recvImage",
                len: writeRes.written,
                offset: writeRes.offset,
                n: n,
                truncated: writeRes.truncated ? true : nil,
                err: writeRes.error.map { "usb:\($0)" }
            ))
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
            streamState.withLock { active in
                active = true
                recorder.recordEvent(LinkTraceEvent(t: t, op: "startImageStream", chunk: chunk, depth: depth))
            }
        } catch {
            recorder.recordEvent(LinkTraceEvent(t: t, op: "startImageStream", chunk: chunk, depth: depth, err: LinkTraceEncoding.encodeError(error)))
            throw error
        }
    }

    public func stopImageStream() {
        let t = recorder.currentTime()
        let wasActive = streamState.withLock { active -> Bool in
            let prev = active
            active = false
            return prev
        }

        inner.stopImageStream()
        if wasActive {
            recorder.recordEvent(LinkTraceEvent(t: t, op: "stopImageStream"))
        }
    }

    public func abortImageStream() {
        // Wake any blocked USB read without recording a protocol stopImageStream event from another thread;
        // ImageStreamGuard.stop() on the scan thread records the deterministic protocol teardown event.
        inner.abortImageStream()
    }
}

public final class LinkTraceReplayer: Sendable {
    public let directory: URL
    public let manifest: LinkSessionManifest
    public let events: [LinkTraceEvent]
    public let hasSessionBoundaries: Bool

    private struct State: @unchecked Sendable {
        let imageHandle: FileHandle?
        let imageSize: UInt64
        var cursor = 0
        var mismatchError: String?
    }

    private let state: Mutex<State>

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
        self.hasSessionBoundaries = parsed.contains { $0.op == "open" || $0.op == "close" }

        let imageHandle: FileHandle?
        let imageSize: UInt64
        if FileManager.default.fileExists(atPath: imageURL.path) {
            let fh = try FileHandle(forReadingFrom: imageURL)
            imageHandle = fh
            imageSize = fh.seekToEndOfFile()
            fh.seek(toFileOffset: 0)
        } else {
            imageHandle = nil
            imageSize = 0
        }
        self.state = Mutex(State(imageHandle: imageHandle, imageSize: imageSize, cursor: 0, mismatchError: nil))
    }

    deinit {
        state.withLock { st in
            try? st.imageHandle?.close()
        }
    }

    public var currentCursor: Int {
        state.withLock { $0.cursor }
    }

    public var mismatchError: String? {
        state.withLock { $0.mismatchError }
    }

    public var isExhausted: Bool {
        state.withLock { st in
            var idx = st.cursor
            while idx < events.count, events[idx].op == "close" {
                idx += 1
            }
            return idx >= events.count
        }
    }

    public func reset() {
        state.withLock { st in
            st.cursor = 0
            st.mismatchError = nil
        }
    }

    func recordMismatch(_ msg: String) {
        state.withLock { st in
            if st.mismatchError == nil {
                st.mismatchError = msg
            }
        }
        ScanLogger.log(0, "trace replayer mismatch: \(msg)")
    }

    public func expectBoundary(op: String) throws(ScanError) {
        try state.withLock { st throws(ScanError) in
            if let err = st.mismatchError {
                throw .proto(err)
            }
            guard hasSessionBoundaries else { return }
            while st.cursor < events.count && events[st.cursor].op == "close" && op != "close" {
                st.cursor += 1
            }
            guard st.cursor < events.count else {
                let msg = "replay exhausted at cursor \(st.cursor), expected boundary \(op)"
                st.mismatchError = msg
                throw .proto(msg)
            }
            guard events[st.cursor].op == op else {
                let msg = "replay boundary mismatch at cursor \(st.cursor): expected \(op), got \(events[st.cursor].op)"
                st.mismatchError = msg
                throw .proto(msg)
            }
            st.cursor += 1
        }
    }

    public func consumeOptionalBoundary(op: String) {
        state.withLock { st in
            if st.cursor < events.count && events[st.cursor].op == op {
                st.cursor += 1
            }
        }
    }

    func nextEvent(expectedOp: String, strictBoundaries: Bool = false) throws(ScanError) -> LinkTraceEvent {
        try state.withLock { st throws(ScanError) in
            if let err = st.mismatchError {
                throw .proto(err)
            }
            if !strictBoundaries {
                // Skip session-level boundary events (open/close/firmware) when advancing wire ops directly.
                while st.cursor < events.count {
                    let op = events[st.cursor].op
                    if op == "open" || op == "close" || op == "firmware" {
                        st.cursor += 1
                        continue
                    }
                    break
                }
            }
            guard st.cursor < events.count else {
                let msg = "replay exhausted at cursor \(st.cursor), expected \(expectedOp)"
                st.mismatchError = msg
                throw .proto(msg)
            }
            let ev = events[st.cursor]
            guard ev.op == expectedOp else {
                let msg = "replay mismatch at cursor \(st.cursor): expected \(expectedOp), got \(ev.op)"
                st.mismatchError = msg
                throw .proto(msg)
            }
            st.cursor += 1
            return ev
        }
    }

    func readImage(offset: UInt64, length: Int) throws(ScanError) -> Data {
        guard length >= 0 else {
            throw .proto("replay invalid negative image length \(length)")
        }
        guard length > 0 else { return Data() }
        return try state.withLock { st throws(ScanError) in
            guard let fh = st.imageHandle else {
                throw .usb("replay image.bin missing")
            }
            let (end, overflow) = offset.addingReportingOverflow(UInt64(length))
            guard !overflow, end <= st.imageSize else {
                if manifest.imageTruncated == true {
                    throw .usb("capture image.bin was truncated by PAKON_RECORD_MAX_IMAGE_MB and cannot be replayed (offset \(offset) len \(length), size \(st.imageSize))")
                }
                throw .usb("replay image.bin truncated at offset \(offset) len \(length) (size \(st.imageSize))")
            }
            let data: Data
            do {
                try fh.seek(toOffset: offset)
                data = try fh.read(upToCount: length) ?? Data()
            } catch {
                throw .usb(error.localizedDescription)
            }
            guard data.count == length else {
                throw .usb("replay short read from image.bin: expected \(length), got \(data.count)")
            }
            return data
        }
    }
}

public final class ReplayingPakonLink: PakonLink, Sendable {
    public let replayer: LinkTraceReplayer
    public let strictCommandMatch: Bool
    public let strictBoundaries: Bool
    public let clock: any ScanClock = ReplayScanClock()

    public var isReplaying: Bool { true }

    public init(
        replayer: LinkTraceReplayer,
        strictCommandMatch: Bool = true,
        strictBoundaries: Bool = false
    ) {
        self.replayer = replayer
        self.strictCommandMatch = strictCommandMatch
        self.strictBoundaries = strictBoundaries
    }

    public convenience init(
        directory: URL,
        strictCommandMatch: Bool = true,
        strictBoundaries: Bool = false
    ) throws {
        self.init(
            replayer: try LinkTraceReplayer(directory: directory),
            strictCommandMatch: strictCommandMatch,
            strictBoundaries: strictBoundaries
        )
    }

    public func sendCmd(_ wire: Data, timeoutMs: UInt32) throws(ScanError) -> Int {
        let ev = try replayer.nextEvent(expectedOp: "sendCmd", strictBoundaries: strictBoundaries)
        if strictCommandMatch, let recordedTx = ev.tx {
            let actualTx = LinkTraceEncoding.dataToHex(wire)
            if actualTx != recordedTx {
                let msg = "replay mismatch sendCmd: expected \(recordedTx), got \(actualTx)"
                replayer.recordMismatch(msg)
                throw .proto(msg)
            }
        }
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        return ev.n ?? wire.count
    }

    public func recvCmd(maxLength: Int, timeoutMs: UInt32) throws(ScanError) -> Data {
        let ev = try replayer.nextEvent(expectedOp: "recvCmd", strictBoundaries: strictBoundaries)
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        guard let rx = ev.rx, let data = LinkTraceEncoding.hexToData(rx) else {
            let msg = "replay invalid recvCmd rx hex"
            replayer.recordMismatch(msg)
            throw .proto(msg)
        }
        if data.count > maxLength {
            let msg = "replay recvCmd exceeds maxLength \(maxLength): recorded \(data.count) bytes"
            replayer.recordMismatch(msg)
            throw .proto(msg)
        }
        return data
    }

    public func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws(ScanError) -> Int {
        let ev = try replayer.nextEvent(expectedOp: "recvImage", strictBoundaries: strictBoundaries)
        if ev.truncated == true {
            let msg = "capture image.bin was truncated during recording (PAKON_RECORD_MAX_IMAGE_MB or write error) and cannot be replayed"
            replayer.recordMismatch(msg)
            throw .usb(msg)
        }
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        let len = ev.len ?? ev.n ?? 0
        if len < 0 {
            let msg = "replay invalid negative recvImage len \(len)"
            replayer.recordMismatch(msg)
            throw .proto(msg)
        }
        if len == 0 { return 0 }
        guard let offset = ev.offset else {
            let msg = "replay recvImage missing offset"
            replayer.recordMismatch(msg)
            throw .proto(msg)
        }
        if len > buffer.count {
            let msg = "replay recvImage buffer too small: recorded \(len) bytes, buffer \(buffer.count)"
            replayer.recordMismatch(msg)
            throw .proto(msg)
        }
        let data = try replayer.readImage(offset: offset, length: len)
        if !data.isEmpty, let base = buffer.baseAddress {
            _ = data.withUnsafeBytes { memcpy(base, $0.baseAddress!, data.count) }
        }
        return data.count
    }

    public func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws(ScanError) -> Data {
        let ev = try replayer.nextEvent(expectedOp: "control", strictBoundaries: strictBoundaries)
        if strictCommandMatch {
            if let rt = ev.reqType, rt != xfer.requestType {
                let msg = String(format: "replay mismatch control reqType: expected 0x%02x, got 0x%02x", rt, xfer.requestType)
                replayer.recordMismatch(msg)
                throw .proto(msg)
            }
            if let r = ev.req, r != xfer.request {
                let msg = String(format: "replay mismatch control req: expected 0x%02x, got 0x%02x", r, xfer.request)
                replayer.recordMismatch(msg)
                throw .proto(msg)
            }
            if let v = ev.val, v != xfer.value {
                let msg = String(format: "replay mismatch control val: expected 0x%04x, got 0x%04x", v, xfer.value)
                replayer.recordMismatch(msg)
                throw .proto(msg)
            }
            if let i = ev.idx, i != xfer.index {
                let msg = String(format: "replay mismatch control idx: expected 0x%04x, got 0x%04x", i, xfer.index)
                replayer.recordMismatch(msg)
                throw .proto(msg)
            }
            if let recordedLen = ev.len, recordedLen != Int(xfer.length) {
                let msg = "replay mismatch control length: expected \(recordedLen), got \(xfer.length)"
                replayer.recordMismatch(msg)
                throw .proto(msg)
            }
            let actualTx = xfer.data.isEmpty ? nil : LinkTraceEncoding.bytesToHex(xfer.data)
            if ev.tx != actualTx {
                let msg = "replay mismatch control tx: expected \(ev.tx ?? "nil"), got \(actualTx ?? "nil")"
                replayer.recordMismatch(msg)
                throw .proto(msg)
            }
        }
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        guard let rx = ev.rx else {
            return Data()
        }
        guard let data = LinkTraceEncoding.hexToData(rx) else {
            let msg = "replay invalid control rx hex"
            replayer.recordMismatch(msg)
            throw .proto(msg)
        }
        return data
    }

    public func startImageStream(chunk: Int, depth: Int) throws(ScanError) {
        let ev = try replayer.nextEvent(expectedOp: "startImageStream", strictBoundaries: strictBoundaries)
        if strictCommandMatch {
            if let recordedChunk = ev.chunk, recordedChunk != chunk {
                let msg = "replay mismatch startImageStream chunk: expected \(recordedChunk), got \(chunk)"
                replayer.recordMismatch(msg)
                throw .proto(msg)
            }
            if let recordedDepth = ev.depth, recordedDepth != depth {
                let msg = "replay mismatch startImageStream depth: expected \(recordedDepth), got \(depth)"
                replayer.recordMismatch(msg)
                throw .proto(msg)
            }
        }
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
    }

    public func stopImageStream() {
        do {
            _ = try replayer.nextEvent(expectedOp: "stopImageStream", strictBoundaries: strictBoundaries)
        } catch {
            replayer.recordMismatch("stopImageStream mismatch: \(error.localizedDescription)")
        }
    }

    public func abortImageStream() {
        // No-op during replay so UI Stop doesn't consume wire events out of order from MainActor.
    }
}
