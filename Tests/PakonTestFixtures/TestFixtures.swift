import Foundation

public enum TestFixtureError: Error, LocalizedError {
    case missingFixture(URL)

    public var errorDescription: String? {
        switch self {
        case .missingFixture(let url):
            return "Missing required tracked test fixture at \(url.path)"
        }
    }
}

/// Depth-independent accessors for committed repository fixtures.
/// Zero `import Testing` and zero `@testable import` so release builds work cleanly.
public enum TestFixtures {
    public static let repoRoot: URL = {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fm = FileManager.default
        for _ in 0..<8 {
            if fm.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
                return dir
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        preconditionFailure("Could not locate Package.swift walking upward from \(#filePath)")
    }()

    public static func requireExists(_ url: URL) throws -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw TestFixtureError.missingFixture(url)
        }
        return url
    }

    public static func eepromDir(_ name: String = "F135plus-16402") throws -> URL {
        try requireExists(repoRoot.appendingPathComponent("test/fixtures/eeprom/\(name)"))
    }

    public static func dxHex(_ name: String = "pakon_scan.hex") throws -> URL {
        try requireExists(repoRoot.appendingPathComponent("test/fixtures/dx/\(name)"))
    }

    public static func profile(_ name: String) throws -> URL {
        try requireExists(repoRoot.appendingPathComponent("profiles/\(name)"))
    }

    public static func firmware(_ name: String) throws -> URL {
        try requireExists(repoRoot.appendingPathComponent("firmware/\(name)"))
    }

    public static func calibrationBin() throws -> URL {
        try requireExists(repoRoot.appendingPathComponent("test/fixtures/calibration-c.bin"))
    }

    public static func oemNoiseTable() throws -> URL {
        try requireExists(repoRoot.appendingPathComponent("oem/ansel/noiseTable/negative35-0100.tbl"))
    }

    public static func prodCodeTable() throws -> URL {
        try requireExists(repoRoot.appendingPathComponent("oem/ansel/common/common-ProdCodeTable.dpi"))
    }

    public static func makeTempDir(prefix: String = "pakon-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
