import Foundation
import Testing
import PakonProto
import PakonScan
import PakonTestFixtures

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

    @Test("LinkTraceRecorder and LinkTraceReplayer round-trip a 64 KB synthetic stream")
    func linkRecorderRoundTrip() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-trace")
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = try LinkTraceRecorder(directory: dir)
        recorder.updateManifest { $0.scannerModel = "F135+" }
        let payload = Data((0..<65536).map { UInt8($0 & 0xFF) })
        recorder.recordEvent(LinkTraceEvent(t: 0.01, op: "open", kind: "unit"))
        let offset = recorder.recordImageChunk(payload)
        #expect(offset == 0)
        recorder.recordEvent(LinkTraceEvent(t: 0.02, op: "close"))
        recorder.flush()

        let replayer = try LinkTraceReplayer(directory: dir)
        #expect(replayer.manifest.scannerModel == "F135+")
        #expect(replayer.events.count >= 2)
    }
}
