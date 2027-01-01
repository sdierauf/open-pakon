import Foundation
import Testing
@testable import PakonSidecar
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

    @Test("Hostile sidecar version values are rejected without truncating or overwriting")
    func hostileVersionValuesRejected() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-sidecar-version")
        defer { try? FileManager.default.removeItem(at: dir) }
        let rawURL = dir.appendingPathComponent("scan.raw")
        try Data([1, 2, 3]).write(to: rawURL)
        let sidecarURL = Sidecar.path(for: rawURL)

        let invalidFormats = [
            #"{"version": 1.5, "film": "bw"}"#,
            #"{"version": 1.9, "film": "bw"}"#,
            #"{"version": -1, "film": "bw"}"#,
            #"{"version": true, "film": "bw"}"#,
            #"{"version": false, "film": "bw"}"#,
            #"{"version": "1", "film": "bw"}"#,
            #"{"version": "2", "film": "bw"}"#,
            #"{"version": null, "film": "bw"}"#,
            #"{"version": [1], "film": "bw"}"#,
            #"{"version": {"v": 1}, "film": "bw"}"#,
        ]
        for json in invalidFormats {
            try json.data(using: .utf8)!.write(to: sidecarURL)
            do {
                try Sidecar.set(rawURL, section: .film, value: "c41")
                Issue.record("Expected SidecarError.invalidFormat for \(json)")
            } catch {
                guard case .invalidFormat = error else {
                    Issue.record("Expected invalidFormat for \(json), got \(error)")
                    continue
                }
            }
            #expect(try String(contentsOf: sidecarURL, encoding: .utf8) == json)
        }

        let hugeVersions = [
            #"{"version": 99999999999999999999, "film": "bw"}"#,
            #"{"version": 18446744073709551615, "film": "bw"}"#,
            #"{"version": 9223372036854775808, "film": "bw"}"#,
        ]
        for json in hugeVersions {
            try json.data(using: .utf8)!.write(to: sidecarURL)
            do {
                try Sidecar.set(rawURL, section: .film, value: "c41")
                Issue.record("Expected SidecarError.newerVersion for \(json)")
            } catch {
                guard case .newerVersion(_, let fileVersion, let supported) = error else {
                    Issue.record("Expected newerVersion for \(json), got \(error)")
                    continue
                }
                #expect(fileVersion > supported)
            }
            #expect(try String(contentsOf: sidecarURL, encoding: .utf8) == json)
        }

        // Unversioned (absent "version" key) remains writable and is upgraded to current version.
        try #"{"film": "bw"}"#.data(using: .utf8)!.write(to: sidecarURL)
        try Sidecar.set(rawURL, section: .format, value: "full")
        #expect(Sidecar.getString(rawURL, section: .film) == "bw")
        #expect(Sidecar.getString(rawURL, section: .format) == "full")
        let upgraded = try JSONSerialization.jsonObject(with: Data(contentsOf: sidecarURL)) as? [String: Any]
        #expect(upgraded?["version"] as? Int == Int(Sidecar.version))
    }

    @Test("JSONValue preserves Int64 boundary classification and encodes arrays/objects recursively with sorted keys")
    func jsonValueInt64BoundaryAndRecursiveEncoding() throws {
        // Values in [2^63 - 512, 2^63 - 1] round to 2^63 in Double and must stay .integer, never .unsigned.
        for v: Int64 in [Int64.min, -1, 0, Int64.max - 512, Int64.max - 1, Int64.max] {
            let parsed = try JSONValue(any: NSNumber(value: v))
            #expect(parsed == .integer(v))
            #expect(try parsed.encodeJSONString() == String(v))
        }
        // Values >= 2^63 must become .unsigned.
        for u: UInt64 in [UInt64(Int64.max) + 1, UInt64.max] {
            let parsed = try JSONValue(any: NSNumber(value: u))
            #expect(parsed == .unsigned(u))
            #expect(try parsed.encodeJSONString() == String(u))
        }

        // Direct recursive compact JSON encoding with sorted keys and escaped key/value strings.
        let nested: JSONValue = .object([
            "z/key": .array([.integer(1), .bool(false), .null, .string("a/b\"c")]),
            "a": .object(["b": .integer(Int64.max), "a": .unsigned(UInt64.max)]),
        ])
        let encoded = try nested.encodeJSONString()
        #expect(encoded == #"{"a":{"a":18446744073709551615,"b":9223372036854775807},"z/key":[1,false,null,"a/b\"c"]}"#)
    }
}
