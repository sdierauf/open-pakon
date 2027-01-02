import Foundation
import Testing
@testable import PakonImageFrontier
import PakonImageCore
import PakonTestFixtures

enum FrontierTestHelpers {
    static let fdiaDir: URL = TestFixtures.repoRoot.appendingPathComponent("oem/fdia")

    static var assetsAvailable: Bool {
        FrontierAssets.isAvailable(repoRoot: TestFixtures.repoRoot)
    }

    static func loadSharedAssets() throws -> FrontierAssets {
        try FrontierAssets.shared(repoRoot: TestFixtures.repoRoot)
    }

    static func loadEepromFixture(_ relPath: String) throws -> [UInt8] {
        let url = TestFixtures.repoRoot.appendingPathComponent("test/fixtures/eeprom/\(relPath)")
        return [UInt8](try Data(contentsOf: url))
    }

    static func loadRefJacobian() throws -> [Double] {
        let url = fdiaDir.appendingPathComponent("unit_ref_jacobian.f64")
        let data = try Data(contentsOf: url)
        return (0..<9).map { i in
            var v: UInt64 = 0
            for b in 0..<8 {
                v |= UInt64(data[i * 8 + b]) << (b * 8)
            }
            return Double(bitPattern: v)
        }
    }

    static func makeTempDir(prefix: String = "pakon-frontier-test") throws -> URL {
        try TestFixtures.makeTempDir(prefix: prefix)
    }

    /// Creates a temporary copy of `oem/fdia` with `droppedFile` removed from `manifest.json`
    /// and returns a loaded `FrontierAssets`. Caller should delete the temp dir or let it clean up.
    static func loadAssetsWithout(dropping name: String) throws -> FrontierAssets? {
        guard assetsAvailable else { return nil }
        let tmp = try makeTempDir(prefix: "fdia-without")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let manifestURL = fdiaDir.appendingPathComponent("manifest.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as! [String: Any]
        var files = json["files"] as! [String: Any]
        files.removeValue(forKey: name)
        json["files"] = files

        let encoded = try JSONSerialization.data(withJSONObject: json)
        try encoded.write(to: tmp.appendingPathComponent("manifest.json"))
        for fileName in files.keys {
            try FileManager.default.copyItem(
                at: fdiaDir.appendingPathComponent(fileName),
                to: tmp.appendingPathComponent(fileName)
            )
        }
        return try FrontierAssets.load(dir: tmp)
    }

    /// Deterministic LCG matching upstream Rust tests (`6364136223846793005 * x + 1442695040888963407`).
    static func syntheticLinearFrame(pixelCount n: Int, seed: UInt64) -> [Double] {
        var x = seed
        var out = [Double]()
        out.reserveCapacity(n * 3)
        for _ in 0..<(n * 3) {
            x = x &* 6364136223846793005 &+ 1442695040888963407
            let frac = Double(x >> 11) / Double(UInt64(1) << 53)
            out.append(0.05 + 0.4 * frac)
        }
        return out
    }

    static func syntheticU16Frame(rows h: Int, cols w: Int, seed: UInt64, lo: UInt16 = 5000, span: UInt16 = 20000) -> ImageU16 {
        var x = seed
        var raw = [UInt16]()
        raw.reserveCapacity(h * w * 3)
        for _ in 0..<(h * w * 3) {
            x = x &* 6364136223846793005 &+ 1442695040888963407
            raw.append(lo &+ UInt16(truncatingIfNeeded: (x >> 48) % UInt64(span)))
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: raw)
    }

    static func scanOf(_ frame: ImageU16) -> FrontierRoll.Scan {
        let lin = frame.data.map { FrontierRoll.linFromRibbon($0) }
        return FrontierRoll.Scan(lin: lin, h: frame.rows, w: frame.cols)
    }

    static func rotateImageU16(_ img: ImageU16, rotK: Int) -> ImageU16 {
        let k = ((rotK % 4) + 4) % 4
        if k == 0 { return img }
        let chH = img.rows
        let chW = img.cols
        let oh = (k & 1 == 1) ? chW : chH
        let ow = (k & 1 == 1) ? chH : chW
        var dst = [UInt16](repeating: 0, count: oh * ow * 3)
        for oy in 0..<oh {
            for ox in 0..<ow {
                let (sr, sc): (Int, Int)
                switch k {
                case 1: (sr, sc) = (ox, chW - 1 - oy)
                case 2: (sr, sc) = (chH - 1 - oy, chW - 1 - ox)
                default: (sr, sc) = (chH - 1 - ox, oy)
                }
                let s = (sr * chW + sc) * 3
                let d = (oy * ow + ox) * 3
                dst[d] = img.data[s]
                dst[d + 1] = img.data[s + 1]
                dst[d + 2] = img.data[s + 2]
            }
        }
        return ImageU16(rows: oh, cols: ow, channels: 3, data: dst)
    }

    static func makeNpyArray(from ribbon: ImageU16) -> NpyArray {
        let hdr = Npy.header(descr: "<u2", shape: [ribbon.rows, ribbon.cols, ribbon.channels])
        var data = Data(capacity: hdr.count + ribbon.data.count * 2)
        data.append(hdr)
        ribbon.data.withUnsafeBytes { raw in
            data.append(contentsOf: raw)
        }
        return NpyArray(
            descr: "<u2",
            shape: [ribbon.rows, ribbon.cols, ribbon.channels],
            data: data,
            payloadOffset: hdr.count
        )
    }

    static func withEnv(_ updates: [String: String?], body: () throws -> Void) rethrows {
        var saved: [String: String?] = [:]
        for (k, v) in updates {
            if let cur = ProcessInfo.processInfo.environment[k] {
                saved[k] = cur
            } else {
                saved[k] = .some(nil)
            }
            if let v {
                setenv(k, v, 1)
            } else {
                unsetenv(k)
            }
        }
        defer {
            for (k, orig) in saved {
                if let orig {
                    setenv(k, orig, 1)
                } else {
                    unsetenv(k)
                }
            }
        }
        try body()
    }
}

/// Async reader-writer gate allowing pure Frontier test suites to run concurrently
/// across all cores while guaranteeing mutual exclusion against suites that mutate
/// process-wide `PAKON_FDIA_*` environment variables.
///
/// NOTE: Writer-preferring locks are non-reentrant; `FrontierEnvLockTrait` must keep
/// `isRecursive == false` and suites holding `.frontierEnvReader` / `.frontierEnvWriter`
/// must not be nested inside each other.
actor FrontierEnvRWLock {
    enum Mode: Sendable {
        case reader
        case writer
    }

    static let shared = FrontierEnvRWLock()

    private var activeReaders = 0
    private var writerActive = false
    private var readerWaiters: [CheckedContinuation<Void, Never>] = []
    private var writerWaiters: [CheckedContinuation<Void, Never>] = []

    func acquire(_ mode: Mode) async {
        switch mode {
        case .reader:
            if !writerActive && writerWaiters.isEmpty {
                activeReaders += 1
                return
            }
            await withCheckedContinuation { cont in
                readerWaiters.append(cont)
            }
        case .writer:
            if !writerActive && activeReaders == 0 {
                writerActive = true
                return
            }
            await withCheckedContinuation { cont in
                writerWaiters.append(cont)
            }
        }
    }

    func release(_ mode: Mode) {
        switch mode {
        case .reader:
            precondition(activeReaders > 0)
            activeReaders -= 1
            if activeReaders == 0, !writerWaiters.isEmpty {
                writerActive = true
                let nextWriter = writerWaiters.removeFirst()
                nextWriter.resume()
            }
        case .writer:
            precondition(writerActive)
            writerActive = false
            if !writerWaiters.isEmpty {
                writerActive = true
                let nextWriter = writerWaiters.removeFirst()
                nextWriter.resume()
            } else if !readerWaiters.isEmpty {
                let readers = readerWaiters
                readerWaiters.removeAll(keepingCapacity: true)
                activeReaders += readers.count
                for cont in readers {
                    cont.resume()
                }
            }
        }
    }
}

struct FrontierEnvLockTrait: SuiteTrait, TestScoping {
    let mode: FrontierEnvRWLock.Mode

    // Writer-preferring RWLock is non-reentrant; scope once at the suite boundary.
    var isRecursive: Bool { false }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        await FrontierEnvRWLock.shared.acquire(mode)
        do {
            try await function()
        } catch {
            await FrontierEnvRWLock.shared.release(mode)
            throw error
        }
        await FrontierEnvRWLock.shared.release(mode)
    }
}

extension Trait where Self == FrontierEnvLockTrait {
    static var frontierEnvReader: Self { FrontierEnvLockTrait(mode: .reader) }
    static var frontierEnvWriter: Self { FrontierEnvLockTrait(mode: .writer) }
}
