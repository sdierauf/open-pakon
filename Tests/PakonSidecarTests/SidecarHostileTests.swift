import Foundation
import Testing
import PakonSidecar
import PakonTestFixtures

@Suite("Sidecar Hostile Inputs & readAll")
struct SidecarHostileTests {
    @Test("Corrupt JSON and non-dictionary roots fail gracefully and Sidecar.readAll matches section reads")
    func hostileJsonAndReadAllParity() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-sidecar-hostile")
        defer { try? FileManager.default.removeItem(at: dir) }
        let rawURL = dir.appendingPathComponent("bad.raw")
        try Data([1, 2, 3]).write(to: rawURL)

        let sidecarURL = Sidecar.path(for: rawURL)
        try "{not valid json".data(using: .utf8)!.write(to: sidecarURL)
        #expect(Sidecar.readAll(rawURL).isEmpty)

        try "[1,2,3]".data(using: .utf8)!.write(to: sidecarURL)
        #expect(Sidecar.readAll(rawURL).isEmpty)

        try FileManager.default.removeItem(at: sidecarURL)
        try Sidecar.set(rawURL, section: .film, value: "c41")
        try Sidecar.set(rawURL, section: .edits, value: ["colourLock": true])
        let all = Sidecar.readAll(rawURL)
        #expect(all[.film] as? String == "c41")
        #expect((all[.edits] as? [String: Any])?["colourLock"] as? Bool == true)
    }
}
