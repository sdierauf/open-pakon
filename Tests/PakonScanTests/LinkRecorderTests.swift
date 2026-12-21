import Foundation
import Testing
import PakonProto
import PakonUSB
import PakonScan
import PakonTestFixtures

private final class StubRecordableLink: PakonLink, @unchecked Sendable {
    let reply: Data
    let imageData: Data
    private var offset = 0

    init(reply: Data, imageData: Data) {
        self.reply = reply
        self.imageData = imageData
    }

    func sendCmd(_ cmd: Data, timeoutMs: UInt32) throws -> Int { cmd.count }
    func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data { reply }
    func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data { Data() }
    func startImageStream(chunk: Int, depth: Int) throws {}
    func stopImageStream() {}

    func recvImage(into dst: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int {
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
        try recording.startImageStream(chunk: 16384, depth: 2)
        var chunk = [UInt8](repeating: 0, count: 16384)
        var recordedBytes = Data()
        for _ in 0..<4 {
            let n = try chunk.withUnsafeMutableBytes { try recording.recvImage(into: $0, timeoutMs: 1000) }
            #expect(n == 16384)
            recordedBytes.append(contentsOf: chunk.prefix(n))
        }
        recording.stopImageStream()
        #expect(recordedBytes == payload)
        recorder.flush()

        // Replay strictly verifying exact command match & exact 64 KB payload
        let replayer = try LinkTraceReplayer(directory: dir)
        #expect(replayer.manifest.scannerModel == "F135+")
        let replaying = ReplayingPakonLink(replayer: replayer, strictCommandMatch: true)
        _ = try replaying.sendCmd(cmdTx, timeoutMs: 1000)
        #expect(try replaying.recvCmd(maxLength: 64, timeoutMs: 1000) == cmdRx)
        try replaying.startImageStream(chunk: 16384, depth: 2)
        var replayedBytes = Data()
        for _ in 0..<4 {
            let n = try chunk.withUnsafeMutableBytes { try replaying.recvImage(into: $0, timeoutMs: 1000) }
            #expect(n == 16384)
            replayedBytes.append(contentsOf: chunk.prefix(n))
        }
        replaying.stopImageStream()
        #expect(replayedBytes == payload)

        // Strict command mismatch must throw ScanError
        let mismatchReplayer = try LinkTraceReplayer(directory: dir)
        let mismatchLink = ReplayingPakonLink(replayer: mismatchReplayer, strictCommandMatch: true)
        #expect(throws: ScanError.self) {
            _ = try mismatchLink.sendCmd(Data([0x99, 0x99]), timeoutMs: 1000)
        }
    }
}
