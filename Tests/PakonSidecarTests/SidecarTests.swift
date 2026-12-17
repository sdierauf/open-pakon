import Foundation
import Testing
@testable import PakonSidecar

@Suite("Sidecar")
struct SidecarTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-sidecar-\(ProcessInfo.processInfo.processIdentifier)-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func files(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    @Test func sectionsGoInOneVersionedFile() throws {
        let d = try makeTempDir("set")
        defer { try? FileManager.default.removeItem(at: d) }
        let raw = d.appendingPathComponent("scan.raw")
        #expect(Sidecar.get(raw, section: .film) == nil)

        try Sidecar.set(raw, section: .flat, value: ["line_px": 30, "dark": [[1.5, 2.0]]])
        try Sidecar.set(raw, section: .film, value: "slide")
        try Sidecar.set(raw, section: .film, value: "bw")

        #expect(Sidecar.getString(raw, section: .film) == "bw")
        let flat = Sidecar.getDict(raw, section: .flat)
        #expect(flat?["line_px"] as? Int == 30)
        #expect(try files(in: d) == ["scan.raw.json"])

        let text = try String(contentsOf: Sidecar.path(for: raw), encoding: .utf8)
        #expect(text.hasPrefix("{\n  \"version\": 1,\n  \"film\": \"bw\",\n  \"flat\": {"))
    }

    @Test func oldFolderIsConsolidated() throws {
        let d = try makeTempDir("old")
        defer { try? FileManager.default.removeItem(at: d) }
        let raw = d.appendingPathComponent("scan.raw")
        try Data().write(to: raw)
        try "slide\n".write(to: d.appendingPathComponent("scan.raw.film"), atomically: true, encoding: .utf8)
        try "pano\n".write(to: d.appendingPathComponent("scan.raw.format"), atomically: true, encoding: .utf8)
        try #"{"version": 1, "line_px": 30}"#.write(to: d.appendingPathComponent("scan.raw.flat.json"), atomically: true, encoding: .utf8)
        try #"{"version": 1, "product": 105, "generation": 3}"#.write(to: d.appendingPathComponent("scan.raw.dx.json"), atomically: true, encoding: .utf8)
        try #"{"version": 1, "row_samples": 9, "strips": []}"#.write(to: d.appendingPathComponent("scan.raw.strips.json"), atomically: true, encoding: .utf8)
        try #"{"rows": 100, "centres": [10], "widths": [40]}"#.write(to: d.appendingPathComponent("scan.raw.crops.json"), atomically: true, encoding: .utf8)

        #expect(Sidecar.getString(raw, section: .format) == "pano")
        #expect(try Sidecar.consolidate(raw) == 6)
        #expect(try files(in: d) == ["scan.raw", "scan.raw.json"])
        #expect(Sidecar.getString(raw, section: .film) == "slide")
        #expect(Sidecar.getDict(raw, section: .dx)?["product"] as? Int == 105)
        #expect(Sidecar.getDict(raw, section: .crops)?["centres"] as? [Int] == [10])
        #expect(try Sidecar.consolidate(raw) == 0)
    }

    @Test func sidecarWinsAndBrokenOldFileStays() throws {
        let d = try makeTempDir("wins")
        defer { try? FileManager.default.removeItem(at: d) }
        let raw = d.appendingPathComponent("scan.raw")
        try Sidecar.set(raw, section: .film, value: "bw")
        try "slide\n".write(to: d.appendingPathComponent("scan.raw.film"), atomically: true, encoding: .utf8)
        try "{not json".write(to: d.appendingPathComponent("scan.raw.crops.json"), atomically: true, encoding: .utf8)

        #expect(Sidecar.getString(raw, section: .film) == "bw")
        #expect(try Sidecar.consolidate(raw) == 1)
        #expect(try files(in: d) == ["scan.raw.crops.json", "scan.raw.json"])
        #expect(Sidecar.getString(raw, section: .film) == "bw")
    }

    @Test func newerSidecarIsReadButNeverWritten() throws {
        let d = try makeTempDir("newer")
        defer { try? FileManager.default.removeItem(at: d) }
        let raw = d.appendingPathComponent("scan.raw")
        let newer = "{\"version\": \(Sidecar.version + 1), \"film\": \"bw\", \"lens\": 50}"
        try newer.write(to: Sidecar.path(for: raw), atomically: true, encoding: .utf8)
        try "half\n".write(to: d.appendingPathComponent("scan.raw.format"), atomically: true, encoding: .utf8)

        #expect(Sidecar.getString(raw, section: .film) == "bw")
        #expect(throws: SidecarError.self) { try Sidecar.set(raw, section: .film, value: "c41") }
        #expect(throws: SidecarError.self) { try Sidecar.consolidate(raw) }
        #expect(try String(contentsOf: Sidecar.path(for: raw), encoding: .utf8) == newer)
    }

    @Test func unknownKeysAreKept() throws {
        let d = try makeTempDir("keys")
        defer { try? FileManager.default.removeItem(at: d) }
        let raw = d.appendingPathComponent("scan.raw")
        try #"{"version": 1, "note": "keep"}"#.write(to: Sidecar.path(for: raw), atomically: true, encoding: .utf8)
        try Sidecar.set(raw, section: .format, value: "full")

        let data = try Data(contentsOf: Sidecar.path(for: raw))
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(obj?["version"] as? Int == 1)
        #expect(obj?["format"] as? String == "full")
        #expect(obj?["note"] as? String == "keep")
    }
}
