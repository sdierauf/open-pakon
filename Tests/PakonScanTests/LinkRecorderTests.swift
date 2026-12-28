import Foundation
import Testing
import PakonProto
import PakonUSB
import PakonScan
import PakonTestFixtures

private final class StubRecordableLink: PakonLink, @unchecked Sendable {
    let reply: Data
    let imageData: Data
    var controlReply: Data = Data([0x12, 0x34])
    var sendError: Error? = nil
    private var offset = 0
    private let lock = NSLock()
    var blockRecvImageSem: DispatchSemaphore? = nil
    var recvImageEnteredSem: DispatchSemaphore? = nil

    init(reply: Data, imageData: Data) {
        self.reply = reply
        self.imageData = imageData
    }

    func sendCmd(_ cmd: Data, timeoutMs: UInt32) throws -> Int {
        if let err = sendError { throw err }
        return cmd.count
    }

    func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data { reply }
    func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data { controlReply }
    func startImageStream(chunk: Int, depth: Int) throws {}
    func stopImageStream() {
        blockRecvImageSem?.signal()
    }

    func recvImage(into dst: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int {
        if let entered = recvImageEnteredSem, let blocker = blockRecvImageSem {
            entered.signal()
            blocker.wait()
            throw USBError.cancelled
        }
        lock.lock()
        defer { lock.unlock() }
        guard offset < imageData.count else { throw ScanError.timeout }
        let n = min(dst.count, imageData.count - offset)
        _ = imageData.withUnsafeBytes { raw in
            memcpy(dst.baseAddress!, raw.baseAddress!.advanced(by: offset), n)
        }
        offset += n
        return n
    }
}

@Suite("CalCache Corrupt Inputs & LinkRecorder")
struct LinkRecorderTests {
    @Test("CalCache.load rejects truncated/corrupt magic headers cleanly")
    func calCacheRejectsCorruptHeaders() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-cal-corrupt")
        defer { try? FileManager.default.removeItem(at: dir) }
        let badURL = dir.appendingPathComponent("calibration-c.bin")
        try Data(repeating: 0xAB, count: 64).write(to: badURL)
        #expect(CalCache.load(from: badURL, serial: 1, offset: 0, film: .c41, linePx: 2000) == nil)
        try Data(repeating: 0, count: 4).write(to: badURL)
        #expect(CalCache.load(from: badURL, serial: 1, offset: 0, film: .c41, linePx: 2000) == nil)
    }

    @Test("RecordingPakonLink and ReplayingPakonLink round-trip commands and 64 KB image bytes verbatim and reject mismatches")
    func linkRecorderRoundTrip() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-trace")
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = try LinkTraceRecorder(directory: dir)
        recorder.updateManifest { $0.scannerModel = "F135+" }

        let cmdTx = Data([0x04, 0x03, 0x10, 0x00, 0x85])
        let cmdRx = Data([0x07, 0x02, 0x10, 0x00])
        let payload = Data((0..<65536).map { UInt8(($0 * 13 + 7) & 0xFF) })
        let stub = StubRecordableLink(reply: cmdRx, imageData: payload)
        let recording = RecordingPakonLink(inner: stub, recorder: recorder)

        _ = try recording.sendCmd(cmdTx, timeoutMs: 1000)
        #expect(try recording.recvCmd(maxLength: 64, timeoutMs: 1000) == cmdRx)
        let ctrlXfer = ControlXfer(requestType: 0xC0, request: 0xA9, value: 0x0000, index: 0x1234, length: 2, data: [])
        #expect(try recording.control(ctrlXfer, timeoutMs: 1000) == Data([0x12, 0x34]))
        try recording.startImageStream(chunk: 16384, depth: 2)
        var chunk = [UInt8](repeating: 0, count: 16384)
        var recordedBytes = Data()
        for _ in 0..<4 {
            let n = try chunk.withUnsafeMutableBytes { try recording.recvImage(into: $0, timeoutMs: 1000) }
            #expect(n == 16384)
            recordedBytes.append(contentsOf: chunk.prefix(n))
        }
        recording.stopImageStream()
        // Second stopImageStream is idempotent and must not append a duplicate event.
        recording.stopImageStream()
        #expect(recordedBytes == payload)
        recorder.flush()

        // Replay strictly verifying exact command match, control length, stream params, & exact 64 KB payload
        let replayer = try LinkTraceReplayer(directory: dir)
        #expect(replayer.manifest.scannerModel == "F135+")
        let replaying = ReplayingPakonLink(replayer: replayer, strictCommandMatch: true)
        #expect(replaying.isReplaying)
        _ = try replaying.sendCmd(cmdTx, timeoutMs: 1000)
        #expect(try replaying.recvCmd(maxLength: 64, timeoutMs: 1000) == cmdRx)
        #expect(try replaying.control(ctrlXfer, timeoutMs: 1000) == Data([0x12, 0x34]))
        try replaying.startImageStream(chunk: 16384, depth: 2)
        var replayedBytes = Data()
        for _ in 0..<4 {
            let n = try chunk.withUnsafeMutableBytes { try replaying.recvImage(into: $0, timeoutMs: 1000) }
            #expect(n == 16384)
            replayedBytes.append(contentsOf: chunk.prefix(n))
        }
        replaying.stopImageStream()
        #expect(replayedBytes == payload)
        #expect(replayer.isExhausted)
        #expect(replayer.mismatchError == nil)

        // Strict command mismatch must throw ScanError
        let mismatchReplayer = try LinkTraceReplayer(directory: dir)
        let mismatchLink = ReplayingPakonLink(replayer: mismatchReplayer, strictCommandMatch: true)
        #expect(throws: ScanError.self) {
            _ = try mismatchLink.sendCmd(Data([0x99, 0x99]), timeoutMs: 1000)
        }
        #expect(mismatchReplayer.mismatchError != nil)
    }

    @Test("LinkTraceRecorder truncates existing directory files cleanly on re-init instead of appending")
    func recorderTruncatesExistingTraceOnReinit() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-trace-reuse")
        defer { try? FileManager.default.removeItem(at: dir) }

        do {
            let rec1 = try LinkTraceRecorder(directory: dir)
            let stub1 = StubRecordableLink(reply: Data([0x07, 0x02, 0x10, 0x00]), imageData: Data(repeating: 0xAA, count: 4096))
            let link1 = RecordingPakonLink(inner: stub1, recorder: rec1)
            _ = try link1.sendCmd(Data([0x04, 0x03, 0x10, 0x00, 0x01]), timeoutMs: 1000)
            try link1.startImageStream(chunk: 4096, depth: 1)
            var buf = [UInt8](repeating: 0, count: 4096)
            _ = try buf.withUnsafeMutableBytes { try link1.recvImage(into: $0, timeoutMs: 1000) }
            link1.stopImageStream()
            rec1.flush()
        }

        // Re-record into the exact same directory
        do {
            let rec2 = try LinkTraceRecorder(directory: dir)
            let stub2 = StubRecordableLink(reply: Data([0x07, 0x02, 0x20, 0x00]), imageData: Data(repeating: 0x55, count: 1024))
            let link2 = RecordingPakonLink(inner: stub2, recorder: rec2)
            _ = try link2.sendCmd(Data([0x04, 0x03, 0x20, 0x00, 0x02]), timeoutMs: 1000)
            try link2.startImageStream(chunk: 1024, depth: 1)
            var buf = [UInt8](repeating: 0, count: 1024)
            _ = try buf.withUnsafeMutableBytes { try link2.recvImage(into: $0, timeoutMs: 1000) }
            link2.stopImageStream()
            rec2.flush()
        }

        let replayer = try LinkTraceReplayer(directory: dir)
        #expect(replayer.events.count == 4)
        let imageSize = try Data(contentsOf: dir.appendingPathComponent("image.bin")).count
        #expect(imageSize == 1024)

        let link = ReplayingPakonLink(replayer: replayer, strictCommandMatch: true)
        _ = try link.sendCmd(Data([0x04, 0x03, 0x20, 0x00, 0x02]), timeoutMs: 1000)
        try link.startImageStream(chunk: 1024, depth: 1)
        var out = [UInt8](repeating: 0, count: 1024)
        let n = try out.withUnsafeMutableBytes { try link.recvImage(into: $0, timeoutMs: 1000) }
        #expect(n == 1024)
        #expect(out.allSatisfy { $0 == 0x55 })
        link.stopImageStream()
        #expect(replayer.isExhausted)
    }

    @Test("maxImageBytes truncation flags manifest and refuses replay clearly")
    func maxImageBytesMarksTruncatedAndFailsReplay() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-trace-cap")
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = try LinkTraceRecorder(directory: dir, maxImageBytes: 2048)
        let stub = StubRecordableLink(reply: Data(), imageData: Data(repeating: 0x33, count: 4096))
        let link = RecordingPakonLink(inner: stub, recorder: recorder)
        try link.startImageStream(chunk: 4096, depth: 1)
        var buf = [UInt8](repeating: 0, count: 4096)
        _ = try buf.withUnsafeMutableBytes { try link.recvImage(into: $0, timeoutMs: 1000) }
        link.stopImageStream()
        recorder.flush()

        let replayer = try LinkTraceReplayer(directory: dir)
        #expect(replayer.manifest.imageTruncated == true)
        let replayLink = ReplayingPakonLink(replayer: replayer, strictCommandMatch: true)
        try replayLink.startImageStream(chunk: 4096, depth: 1)
        #expect(throws: ScanError.self) {
            _ = try buf.withUnsafeMutableBytes { try replayLink.recvImage(into: $0, timeoutMs: 1000) }
        }
    }

    @Test("ReplayingPakonLink enforces buffer size, maxLength, control length, stream params, and USBError round-trip")
    func replayEnforcesStrictChecksAndUSBErrorRoundTrip() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-trace-strict")
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = try LinkTraceRecorder(directory: dir)
        let stub = StubRecordableLink(reply: Data([0x07, 0x04, 0x10, 0x00, 0xAA, 0xBB]), imageData: Data(repeating: 0x77, count: 4096))
        let link = RecordingPakonLink(inner: stub, recorder: recorder)

        _ = try link.recvCmd(maxLength: 64, timeoutMs: 1000)
        _ = try link.control(ControlXfer(requestType: 0xC0, request: 0xA9, value: 0, index: 0x1234, length: 2, data: []), timeoutMs: 1000)
        try link.startImageStream(chunk: 4096, depth: 4)
        var buf = [UInt8](repeating: 0, count: 4096)
        _ = try buf.withUnsafeMutableBytes { try link.recvImage(into: $0, timeoutMs: 1000) }
        link.stopImageStream()
        stub.sendError = USBError.noDevice
        #expect(throws: USBError.self) {
            _ = try link.sendCmd(Data([0x04, 0x03, 0x10, 0x00, 0x01]), timeoutMs: 1000)
        }
        recorder.flush()

        // 1. recvCmd with too-small maxLength must throw
        do {
            let r = try LinkTraceReplayer(directory: dir)
            let l = ReplayingPakonLink(replayer: r, strictCommandMatch: true)
            #expect(throws: ScanError.self) {
                _ = try l.recvCmd(maxLength: 2, timeoutMs: 1000)
            }
        }

        // 2. control with wrong length must throw
        do {
            let r = try LinkTraceReplayer(directory: dir)
            let l = ReplayingPakonLink(replayer: r, strictCommandMatch: true)
            _ = try l.recvCmd(maxLength: 64, timeoutMs: 1000)
            #expect(throws: ScanError.self) {
                _ = try l.control(ControlXfer(requestType: 0xC0, request: 0xA9, value: 0, index: 0x1234, length: 8, data: []), timeoutMs: 1000)
            }
        }

        // 3. startImageStream with wrong chunk/depth must throw
        do {
            let r = try LinkTraceReplayer(directory: dir)
            let l = ReplayingPakonLink(replayer: r, strictCommandMatch: true)
            _ = try l.recvCmd(maxLength: 64, timeoutMs: 1000)
            _ = try l.control(ControlXfer(requestType: 0xC0, request: 0xA9, value: 0, index: 0x1234, length: 2, data: []), timeoutMs: 1000)
            #expect(throws: ScanError.self) {
                try l.startImageStream(chunk: 2048, depth: 4)
            }
        }

        // 4. recvImage with too-small buffer must throw rather than dropping tail bytes
        do {
            let r = try LinkTraceReplayer(directory: dir)
            let l = ReplayingPakonLink(replayer: r, strictCommandMatch: true)
            _ = try l.recvCmd(maxLength: 64, timeoutMs: 1000)
            _ = try l.control(ControlXfer(requestType: 0xC0, request: 0xA9, value: 0, index: 0x1234, length: 2, data: []), timeoutMs: 1000)
            try l.startImageStream(chunk: 4096, depth: 4)
            var small = [UInt8](repeating: 0, count: 512)
            #expect(throws: ScanError.self) {
                _ = try small.withUnsafeMutableBytes { try l.recvImage(into: $0, timeoutMs: 1000) }
            }
        }

        // 5. USBError.noDevice round-trips as ScanError.noDevice
        do {
            let r = try LinkTraceReplayer(directory: dir)
            let l = ReplayingPakonLink(replayer: r, strictCommandMatch: true)
            _ = try l.recvCmd(maxLength: 64, timeoutMs: 1000)
            _ = try l.control(ControlXfer(requestType: 0xC0, request: 0xA9, value: 0, index: 0x1234, length: 2, data: []), timeoutMs: 1000)
            try l.startImageStream(chunk: 4096, depth: 4)
            var full = [UInt8](repeating: 0, count: 4096)
            _ = try full.withUnsafeMutableBytes { try l.recvImage(into: $0, timeoutMs: 1000) }
            l.stopImageStream()
            #expect(throws: ScanError.noDevice) {
                _ = try l.sendCmd(Data([0x04, 0x03, 0x10, 0x00, 0x01]), timeoutMs: 1000)
            }
            #expect(r.isExhausted)
        }
    }

    @Test("Concurrent abortImageStream while recvImage is blocked wakes read and records single stopImageStream on guard stop")
    func concurrentStopImageStreamOrdersEventsDeterministically() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-trace-concurrent-stop")
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = try LinkTraceRecorder(directory: dir)
        let stub = StubRecordableLink(reply: Data(), imageData: Data())
        let entered = DispatchSemaphore(value: 0)
        let blocker = DispatchSemaphore(value: 0)
        stub.recvImageEnteredSem = entered
        stub.blockRecvImageSem = blocker
        let link = RecordingPakonLink(inner: stub, recorder: recorder)

        try link.startImageStream(chunk: 4096, depth: 2)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var buf = [UInt8](repeating: 0, count: 4096)
            _ = try? buf.withUnsafeMutableBytes { try link.recvImage(into: $0, timeoutMs: 1000) }
            // Simulate ScanCommand.serviceEvents running before ImageStreamGuard.stop()
            _ = try? link.sendCmd(Data([0x06, 0x01, 0x00]), timeoutMs: 1000)
            link.stopImageStream()
            // Second stopImageStream is idempotent
            link.stopImageStream()
            done.signal()
        }
        entered.wait()
        // Simulate MainActor calling abortActiveImageStream() while usbQueue is inside recvImage
        link.abortImageStream()
        done.wait()
        recorder.flush()

        let replayer = try LinkTraceReplayer(directory: dir)
        let ops = replayer.events.map(\.op)
        #expect(ops == ["startImageStream", "recvImage", "sendCmd", "stopImageStream"])
        #expect(replayer.events[1].err == "usb:transfer cancelled")
    }
}
