import Foundation
import Testing
import PakonFoundation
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

    @Test func nonFiniteAndInvalidValuesThrowWithoutCrashing() throws {
        let d = try makeTempDir("nonfinite")
        defer { try? FileManager.default.removeItem(at: d) }
        let raw = d.appendingPathComponent("scan.raw")

        // Top-level non-finite numbers
        let topLevelBad: [Any] = [Double.nan, Double.infinity, -Double.infinity, Float.nan, Float.infinity]
        for bad in topLevelBad {
            #expect(throws: SidecarError.self) {
                try Sidecar.set(raw, section: .flat, value: bad)
            }
        }

        // Nested inside arrays and dictionaries
        let nestedBad: [Any] = [
            [1.0, Double.nan],
            [Double.infinity],
            [-Double.infinity],
            ["gain": Double.nan],
            ["gain": Double.infinity],
            ["nested": ["arr": [1.0, -Double.infinity]]],
            URL(fileURLWithPath: "/tmp/not-json"),
            ["url": URL(fileURLWithPath: "/tmp/not-json")],
        ]
        for bad in nestedBad {
            #expect(throws: SidecarError.self) {
                try Sidecar.set(raw, section: .flat, value: bad)
            }
        }

        // Nothing should have been written
        #expect(try files(in: d).isEmpty)

        // Existing valid sidecar remains intact when a bad write throws
        try Sidecar.set(raw, section: .film, value: "c41")
        let before = try String(contentsOf: Sidecar.path(for: raw), encoding: .utf8)
        #expect(throws: SidecarError.self) {
            try Sidecar.set(raw, section: .flat, value: ["bad": Double.nan])
        }
        #expect(try String(contentsOf: Sidecar.path(for: raw), encoding: .utf8) == before)
    }

    @Test func concurrentGetAndSetStayConsistent() throws {
        let d = try makeTempDir("concurrent")
        defer { try? FileManager.default.removeItem(at: d) }
        let raw = d.appendingPathComponent("scan.raw")
        try "slide\n".write(to: Sidecar.legacyPath(for: raw, section: .film), atomically: true, encoding: .utf8)

        let errorLock = NSLock()
        nonisolated(unsafe) var errors: [String] = []
        let iterations = 100

        DispatchQueue.concurrentPerform(iterations: iterations) { i in
            do {
                if i % 3 == 0 {
                    _ = Sidecar.getString(raw, section: .film)
                    if let val = Sidecar.getString(raw, section: .film), val != "slide" && val != "bw" {
                        errorLock.lock()
                        errors.append("unexpected film value: \(val)")
                        errorLock.unlock()
                    }
                } else if i % 3 == 1 {
                    try Sidecar.set(raw, section: .flat, value: ["iter": i, "ok": true])
                } else if i == 5 {
                    try Sidecar.consolidate(raw)
                } else {
                    try Sidecar.set(raw, section: .film, value: i.isMultiple(of: 2) ? "bw" : "slide")
                }
            } catch {
                errorLock.lock()
                errors.append("iter \(i): \(error.localizedDescription)")
                errorLock.unlock()
            }
        }

        #expect(errors.isEmpty, "Concurrent errors: \(errors)")
        let remaining = try files(in: d)
        #expect(remaining == ["scan.raw.json"])

        let data = try Data(contentsOf: Sidecar.path(for: raw))
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(obj?["version"] as? Int == Int(Sidecar.version))
        let film = obj?["film"] as? String
        #expect(film == "bw" || film == "slide")
        let flat = obj?["flat"] as? [String: Any]
        #expect(flat?["ok"] as? Bool == true)
    }

    @Test func editsSectionRoundTripAndPreservesKeyOrder() throws {
        let d = try makeTempDir("edits")
        defer { try? FileManager.default.removeItem(at: d) }
        let raw = d.appendingPathComponent("scan.raw")

        let rollEdits: [String: Any] = [
            "preset": "warm",
            "frames": [
                ["index": 0, "exposure": 0.25, "contrast": 1.1],
                ["index": 1, "exposure": -0.5, "rotation": 90]
            ]
        ]

        try Sidecar.set(raw, section: .edits, value: rollEdits)
        try Sidecar.set(raw, section: .crops, value: ["rows": 100, "centres": [10], "widths": [40]])
        try Sidecar.set(raw, section: .flat, value: ["line_px": 30])
        try Sidecar.set(raw, section: .film, value: "c41")

        let loaded = Sidecar.getDict(raw, section: .edits)
        #expect(loaded?["preset"] as? String == "warm")
        let frames = loaded?["frames"] as? [[String: Any]]
        #expect(frames?.count == 2)
        #expect(frames?[0]["index"] as? Int == 0)
        #expect(frames?[0]["exposure"] as? Double == 0.25)
        #expect(frames?[1]["rotation"] as? Int == 90)

        let data = try Data(contentsOf: Sidecar.path(for: raw))
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(obj?["version"] as? Int == 1)

        let text = try String(contentsOf: Sidecar.path(for: raw), encoding: .utf8)
        #expect(text.hasPrefix("{\n  \"version\": 1,\n  \"film\": \"c41\",\n  \"flat\": {"))
        let cropsRange = try #require(text.range(of: "\n  \"crops\": "))
        let editsRange = try #require(text.range(of: "\n  \"edits\": "))
        #expect(cropsRange.upperBound < editsRange.lowerBound)

        let legacyRaw = d.appendingPathComponent("legacy.raw")
        try Data().write(to: legacyRaw)
        try #"{"preset": "cool", "frames": [{"index": 2, "exposure": 0.5}]}"#
            .write(to: d.appendingPathComponent("legacy.raw.edits.json"), atomically: true, encoding: .utf8)

        #expect(Sidecar.getDict(legacyRaw, section: .edits)?["preset"] as? String == "cool")
        #expect(try Sidecar.consolidate(legacyRaw) == 1)
        #expect(try files(in: d).contains("legacy.raw.edits.json") == false)
        #expect(try files(in: d).contains("legacy.raw.json"))
        let consolidated = Sidecar.getDict(legacyRaw, section: .edits)
        #expect(consolidated?["preset"] as? String == "cool")
        let consolidatedFrames = consolidated?["frames"] as? [[String: Any]]
        #expect(consolidatedFrames?.count == 1)
        #expect(consolidatedFrames?[0]["index"] as? Int == 2)
        #expect(consolidatedFrames?[0]["exposure"] as? Double == 0.5)
    }

    @Test func atomicFileWriterSyncLeavesNoTempFiles() throws {
        let d = try makeTempDir("atomic-sync")
        defer { try? FileManager.default.removeItem(at: d) }
        let dest = d.appendingPathComponent("payload.json")

        let first = Data("{\"a\":1}\n".utf8)
        try AtomicFileWriter.write(first, to: dest, createParentDirectory: false, sync: true)
        #expect(try Data(contentsOf: dest) == first)
        #expect(try files(in: d) == ["payload.json"])

        let second = Data("{\"a\":2,\"b\":true}\n".utf8)
        try AtomicFileWriter.write(second, to: dest, createParentDirectory: false, sync: true)
        #expect(try Data(contentsOf: dest) == second)
        #expect(try files(in: d) == ["payload.json"])
    }

    @Test func atomicFlagAndCounterLockFreeConcurrency() {
        let flag = AtomicFlag()
        #expect(!flag.value)
        flag.value = true
        #expect(flag.value)
        flag.value = false
        #expect(!flag.value)

        let counter = AtomicCounter()
        #expect(counter.current == 0)
        #expect(counter.next() == 1)
        #expect(counter.current == 1)
        counter.reset(to: 10)
        #expect(counter.current == 10)
        counter.reset()
        #expect(counter.current == 0)

        let iterations = 1000
        let seenLock = NSLock()
        nonisolated(unsafe) var seen = Set<UInt64>()
        DispatchQueue.concurrentPerform(iterations: iterations) { _ in
            let v = counter.next()
            seenLock.lock()
            seen.insert(v)
            seenLock.unlock()
        }
        #expect(counter.current == UInt64(iterations))
        #expect(seen.count == iterations)
        #expect(seen.min() == 1)
        #expect(seen.max() == UInt64(iterations))
    }

    @Test func jsonValueCodableAndTypedSidecarThrows() throws {
        let sample: JSONValue = .object([
            "null": .null,
            "bool": .bool(true),
            "int": .integer(-42),
            "uint": .unsigned(UInt64.max),
            "double": .double(3.5),
            "str": .string("kodak/portra"),
            "arr": .array([.integer(1), .bool(false), .string("ok")]),
        ])
        let encoded = try JSONEncoder().encode(sample)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: encoded)
        #expect(decoded == sample)

        // Verify typed throws(SidecarError) binds `error` directly as `SidecarError` (which is `Sendable`).
        func assertSendable<T: Sendable>(_ value: T) -> T { value }
        do {
            _ = try Sidecar.encodeJSONValueThrowing(Double.nan)
            Issue.record("Expected SidecarError.invalidFormat for NaN")
        } catch {
            let typed: SidecarError = assertSendable(error)
            guard case .invalidFormat = typed else {
                Issue.record("Expected invalidFormat, got \(typed)")
                return
            }
        }
    }
}
