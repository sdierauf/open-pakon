import Foundation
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
    private var lastWriteError: String?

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
        // Always start a fresh trace so re-using a capture directory never concatenates stale events/bytes.
        guard fm.createFile(atPath: wireURL.path, contents: Data()),
              fm.createFile(atPath: imageURL.path, contents: Data()) else {
            throw ScanError.usb("failed to initialize trace files in \(directory.path)")
        }
        self.wireHandle = try FileHandle(forWritingTo: wireURL)
        self.imageHandle = try FileHandle(forWritingTo: imageURL)
        self.imageOffset = 0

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

    public var writeError: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastWriteError
    }

    public func updateManifest(_ body: (inout LinkSessionManifest) -> Void) {
        lock.lock()
        body(&manifest)
        do {
            try writeManifestLocked()
        } catch {
            lastWriteError = "manifest write failed: \(error.localizedDescription)"
            ScanLogger.log(0, "trace recorder: \(lastWriteError!)")
        }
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
        do {
            try wireHandle.write(contentsOf: data)
        } catch {
            lastWriteError = "wire.jsonl write failed: \(error.localizedDescription)"
            ScanLogger.log(0, "trace recorder: \(lastWriteError!)")
        }
    }

    public struct ImageChunkWriteResult: Sendable {
        public let offset: UInt64
        public let written: Int
        public let truncated: Bool
        public let error: String?
    }

    public func recordImageChunk(_ data: Data) -> ImageChunkWriteResult {
        lock.lock()
        defer { lock.unlock() }
        let off = imageOffset
        guard !data.isEmpty else {
            return ImageChunkWriteResult(offset: off, written: 0, truncated: false, error: nil)
        }

        let slice: Data
        let truncated: Bool
        if let cap = maxImageBytes {
            if imageOffset >= cap {
                if manifest.imageTruncated != true {
                    manifest.imageTruncated = true
                    try? writeManifestLocked()
                }
                return ImageChunkWriteResult(offset: off, written: 0, truncated: true, error: nil)
            }
            let remaining = Int(min(UInt64(data.count), cap - imageOffset))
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
            try imageHandle.write(contentsOf: slice)
            imageOffset &+= UInt64(slice.count)
            if truncated && manifest.imageTruncated != true {
                manifest.imageTruncated = true
                try? writeManifestLocked()
            }
            return ImageChunkWriteResult(offset: off, written: slice.count, truncated: truncated, error: nil)
        } catch {
            let msg = "image.bin write failed: \(error.localizedDescription)"
            lastWriteError = msg
            ScanLogger.log(0, "trace recorder: \(msg)")
            if manifest.imageTruncated != true {
                manifest.imageTruncated = true
                try? writeManifestLocked()
            }
            return ImageChunkWriteResult(offset: off, written: 0, truncated: true, error: msg)
        }
    }

    public func flush() {
        lock.lock()
        defer { lock.unlock() }
        try? writeManifestLocked()
        try? wireHandle.synchronize()
        try? imageHandle.synchronize()
    }
}

public final class RecordingPakonLink: PakonLink {
    public let inner: PakonLink
    public let recorder: LinkTraceRecorder
    private let streamLock = NSLock()
    private var streamActive = false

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
            streamLock.lock()
            streamActive = true
            recorder.recordEvent(LinkTraceEvent(t: t, op: "startImageStream", chunk: chunk, depth: depth))
            streamLock.unlock()
        } catch {
            recorder.recordEvent(LinkTraceEvent(t: t, op: "startImageStream", chunk: chunk, depth: depth, err: LinkTraceEncoding.encodeError(error)))
            throw error
        }
    }

    public func stopImageStream() {
        let t = recorder.currentTime()
        streamLock.lock()
        let wasActive = streamActive
        streamActive = false
        streamLock.unlock()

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

public final class LinkTraceReplayer: @unchecked Sendable {
    public let directory: URL
    public let manifest: LinkSessionManifest
    public let events: [LinkTraceEvent]
    public let hasSessionBoundaries: Bool

    private let lock = NSLock()
    private let imageHandle: FileHandle?
    private let imageSize: UInt64
    private var cursor = 0
    private var _mismatchError: String?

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

    public var mismatchError: String? {
        lock.lock()
        defer { lock.unlock() }
        return _mismatchError
    }

    public var isExhausted: Bool {
        lock.lock()
        defer { lock.unlock() }
        var idx = cursor
        while idx < events.count, events[idx].op == "close" {
            idx += 1
        }
        return idx >= events.count
    }

    public func reset() {
        lock.lock()
        cursor = 0
        _mismatchError = nil
        lock.unlock()
    }

    func recordMismatch(_ msg: String) {
        lock.lock()
        if _mismatchError == nil {
            _mismatchError = msg
        }
        lock.unlock()
        ScanLogger.log(0, "trace replayer mismatch: \(msg)")
    }

    public func expectBoundary(op: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if let err = _mismatchError {
            throw ScanError.proto(err)
        }
        guard hasSessionBoundaries else { return }
        while cursor < events.count && events[cursor].op == "close" && op != "close" {
            cursor += 1
        }
        guard cursor < events.count else {
            let msg = "replay exhausted at cursor \(cursor), expected boundary \(op)"
            _mismatchError = msg
            throw ScanError.proto(msg)
        }
        guard events[cursor].op == op else {
            let msg = "replay boundary mismatch at cursor \(cursor): expected \(op), got \(events[cursor].op)"
            _mismatchError = msg
            throw ScanError.proto(msg)
        }
        cursor += 1
    }

    public func consumeOptionalBoundary(op: String) {
        lock.lock()
        defer { lock.unlock() }
        if cursor < events.count && events[cursor].op == op {
            cursor += 1
        }
    }

    func nextEvent(expectedOp: String, strictBoundaries: Bool = false) throws -> LinkTraceEvent {
        lock.lock()
        defer { lock.unlock() }
        if let err = _mismatchError {
            throw ScanError.proto(err)
        }
        if !strictBoundaries {
            // Skip session-level boundary events (open/close/firmware) when advancing wire ops directly.
            while cursor < events.count {
                let op = events[cursor].op
                if op == "open" || op == "close" || op == "firmware" {
                    cursor += 1
                    continue
                }
                break
            }
        }
        guard cursor < events.count else {
            let msg = "replay exhausted at cursor \(cursor), expected \(expectedOp)"
            _mismatchError = msg
            throw ScanError.proto(msg)
        }
        let ev = events[cursor]
        guard ev.op == expectedOp else {
            let msg = "replay mismatch at cursor \(cursor): expected \(expectedOp), got \(ev.op)"
            _mismatchError = msg
            throw ScanError.proto(msg)
        }
        cursor += 1
        return ev
    }

    func readImage(offset: UInt64, length: Int) throws -> Data {
        guard length >= 0 else {
            throw ScanError.proto("replay invalid negative image length \(length)")
        }
        guard length > 0 else { return Data() }
        lock.lock()
        defer { lock.unlock() }
        guard let fh = imageHandle else {
            throw ScanError.usb("replay image.bin missing")
        }
        let (end, overflow) = offset.addingReportingOverflow(UInt64(length))
        guard !overflow, end <= imageSize else {
            if manifest.imageTruncated == true {
                throw ScanError.usb("capture image.bin was truncated by PAKON_RECORD_MAX_IMAGE_MB and cannot be replayed (offset \(offset) len \(length), size \(imageSize))")
            }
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
    public let strictBoundaries: Bool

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

    public func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
        let ev = try replayer.nextEvent(expectedOp: "sendCmd", strictBoundaries: strictBoundaries)
        if strictCommandMatch, let recordedTx = ev.tx {
            let actualTx = LinkTraceEncoding.dataToHex(wire)
            if actualTx != recordedTx {
                let msg = "replay mismatch sendCmd: expected \(recordedTx), got \(actualTx)"
                replayer.recordMismatch(msg)
                throw ScanError.proto(msg)
            }
        }
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        return ev.n ?? wire.count
    }

    public func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
        let ev = try replayer.nextEvent(expectedOp: "recvCmd", strictBoundaries: strictBoundaries)
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        guard let rx = ev.rx, let data = LinkTraceEncoding.hexToData(rx) else {
            let msg = "replay invalid recvCmd rx hex"
            replayer.recordMismatch(msg)
            throw ScanError.proto(msg)
        }
        if data.count > maxLength {
            let msg = "replay recvCmd exceeds maxLength \(maxLength): recorded \(data.count) bytes"
            replayer.recordMismatch(msg)
            throw ScanError.proto(msg)
        }
        return data
    }

    public func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int {
        let ev = try replayer.nextEvent(expectedOp: "recvImage", strictBoundaries: strictBoundaries)
        if ev.truncated == true {
            let msg = "capture image.bin was truncated during recording (PAKON_RECORD_MAX_IMAGE_MB or write error) and cannot be replayed"
            replayer.recordMismatch(msg)
            throw ScanError.usb(msg)
        }
        if let err = ev.err {
            throw LinkTraceEncoding.decodeError(err)
        }
        let len = ev.len ?? ev.n ?? 0
        if len < 0 {
            let msg = "replay invalid negative recvImage len \(len)"
            replayer.recordMismatch(msg)
            throw ScanError.proto(msg)
        }
        if len == 0 { return 0 }
        guard let offset = ev.offset else {
            let msg = "replay recvImage missing offset"
            replayer.recordMismatch(msg)
            throw ScanError.proto(msg)
        }
        if len > buffer.count {
            let msg = "replay recvImage buffer too small: recorded \(len) bytes, buffer \(buffer.count)"
            replayer.recordMismatch(msg)
            throw ScanError.proto(msg)
        }
        let data = try replayer.readImage(offset: offset, length: len)
        if !data.isEmpty, let base = buffer.baseAddress {
            _ = data.withUnsafeBytes { memcpy(base, $0.baseAddress!, data.count) }
        }
        return data.count
    }

    public func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data {
        let ev = try replayer.nextEvent(expectedOp: "control", strictBoundaries: strictBoundaries)
        if strictCommandMatch {
            if let rt = ev.reqType, rt != xfer.requestType {
                let msg = String(format: "replay mismatch control reqType: expected 0x%02x, got 0x%02x", rt, xfer.requestType)
                replayer.recordMismatch(msg)
                throw ScanError.proto(msg)
            }
            if let r = ev.req, r != xfer.request {
                let msg = String(format: "replay mismatch control req: expected 0x%02x, got 0x%02x", r, xfer.request)
                replayer.recordMismatch(msg)
                throw ScanError.proto(msg)
            }
            if let v = ev.val, v != xfer.value {
                let msg = String(format: "replay mismatch control val: expected 0x%04x, got 0x%04x", v, xfer.value)
                replayer.recordMismatch(msg)
                throw ScanError.proto(msg)
            }
            if let i = ev.idx, i != xfer.index {
                let msg = String(format: "replay mismatch control idx: expected 0x%04x, got 0x%04x", i, xfer.index)
                replayer.recordMismatch(msg)
                throw ScanError.proto(msg)
            }
            if let recordedLen = ev.len, recordedLen != Int(xfer.length) {
                let msg = "replay mismatch control length: expected \(recordedLen), got \(xfer.length)"
                replayer.recordMismatch(msg)
                throw ScanError.proto(msg)
            }
            let actualTx = xfer.data.isEmpty ? nil : LinkTraceEncoding.bytesToHex(xfer.data)
            if ev.tx != actualTx {
                let msg = "replay mismatch control tx: expected \(ev.tx ?? "nil"), got \(actualTx ?? "nil")"
                replayer.recordMismatch(msg)
                throw ScanError.proto(msg)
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
            throw ScanError.proto(msg)
        }
        return data
    }

    public func startImageStream(chunk: Int, depth: Int) throws {
        let ev = try replayer.nextEvent(expectedOp: "startImageStream", strictBoundaries: strictBoundaries)
        if strictCommandMatch {
            if let recordedChunk = ev.chunk, recordedChunk != chunk {
                let msg = "replay mismatch startImageStream chunk: expected \(recordedChunk), got \(chunk)"
                replayer.recordMismatch(msg)
                throw ScanError.proto(msg)
            }
            if let recordedDepth = ev.depth, recordedDepth != depth {
                let msg = "replay mismatch startImageStream depth: expected \(recordedDepth), got \(depth)"
                replayer.recordMismatch(msg)
                throw ScanError.proto(msg)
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
