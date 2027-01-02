import Foundation
import CoreGraphics
import PakonTestFixtures
import PakonProto
import PakonUSB
import PakonScan
import PakonImage
import PakonImageContracts
import PakonImageVision
import PakonImageLabDirector
import PakonCoreBase
import PakonCoreScanner
import PakonCore

public func makeTempPaths(prefix: String = "pakon-test") throws -> (URL, AppPaths) {
    let root = try TestFixtures.makeTempDir(prefix: prefix)
    let paths = AppPaths(
        appSupportDir: root.appendingPathComponent("support"),
        logFileURL: root.appendingPathComponent("logs/pakon.log"),
        defaultWorkDir: root.appendingPathComponent("work"),
        tempDir: root.appendingPathComponent("tmp"),
        resourceRoot: TestFixtures.repoRoot
    )
    paths.ensureDirectories()
    return (root, paths)
}

/// Deterministic headless `RollPreviewing` double with optional async suspension gate.
public final class FakeRollPreviewer: RollPreviewing, @unchecked Sendable {
    public let imagesByIndex: [Int: ImageU8]
    public var gate: (@Sendable (Int) -> Void)?
    public var hasIR: Bool
    public var resolvedFrontierChannel: FrontierFilmChannel?
    private let stateLock = NSLock()
    private var _recordedFilmISOs: [UInt32?] = []
    private var _recordedPrintLuts: [PrintLutKind] = []
    private var _setFrontierSettingsCalls: [FrontierRollSettings] = []
    private var _releaseKeptCallCount: Int = 0
    public var recordedFilmISOs: [UInt32?] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _recordedFilmISOs
    }
    public var recordedPrintLuts: [PrintLutKind] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _recordedPrintLuts
    }
    public var setFrontierSettingsCalls: [FrontierRollSettings] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _setFrontierSettingsCalls
    }
    public var releaseKeptCallCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _releaseKeptCallCount
    }

    public init(
        imagesByIndex: [Int: ImageU8] = [:],
        hasIR: Bool = false,
        resolvedFrontierChannel: FrontierFilmChannel? = nil,
        gate: (@Sendable (Int) -> Void)? = nil
    ) {
        self.imagesByIndex = imagesByIndex
        self.hasIR = hasIR
        self.resolvedFrontierChannel = resolvedFrontierChannel
        self.gate = gate
    }

    public func setFilmISO(_ iso: UInt32?) {
        stateLock.lock()
        _recordedFilmISOs.append(iso)
        stateLock.unlock()
    }

    public func setPrintLut(_ lut: PrintLutKind) {
        stateLock.lock()
        _recordedPrintLuts.append(lut)
        stateLock.unlock()
    }

    public func setFrontierSettings(_ settings: FrontierRollSettings) {
        stateLock.lock()
        _setFrontierSettingsCalls.append(settings)
        stateLock.unlock()
    }

    public func releaseKept() {
        stateLock.lock()
        _releaseKeptCallCount += 1
        stateLock.unlock()
    }

    public func frameImageU8(
        index: Int,
        size: String,
        crop: FrameCrop,
        original: Bool,
        icePreview: Bool
    ) throws -> ImageU8 {
        gate?(index)
        if let img = imagesByIndex[index] {
            return img
        }
        return Self.solidImage(width: 64, height: 48, r: 120, g: 130, b: 145)
    }

    public func frameCGImage(
        index: Int,
        size: String,
        crop: FrameCrop,
        original: Bool,
        icePreview: Bool
    ) throws -> CGImage? {
        let u8 = try frameImageU8(index: index, size: size, crop: crop, original: original, icePreview: icePreview)
        return Output.cgImage(fromRGB8: u8)
    }

    public static func solidImage(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) -> ImageU8 {
        var img = ImageU8(rows: height, cols: width, channels: 3)
        let n = width * height
        for i in 0..<n {
            img.data[3 * i] = r
            img.data[3 * i + 1] = g
            img.data[3 * i + 2] = b
        }
        return img
    }
}

public final class MockAudioCuePlayer: AudioCuePlaying, @unchecked Sendable {
    private let lock = NSLock()
    private var _played: [String] = []
    public var played: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _played
    }

    public init() {}

    public func playCue(named name: String) {
        lock.lock()
        _played.append(name)
        lock.unlock()
    }
}

public struct MockVisionSemanticsProvider: VisionSemanticsProviding {
    public let result: AutoGrade.VisionHints
    public let delayNs: UInt64

    public init(result: AutoGrade.VisionHints = AutoGrade.VisionHints(), delayNs: UInt64 = 0) {
        self.result = result
        self.delayNs = delayNs
    }

    public func analyze(image: ImageU8) async -> AutoGrade.VisionHints {
        if delayNs > 0 { try? await Task.sleep(nanoseconds: delayNs) }
        return result
    }
}

public struct MockTapSegmenter: TapSegmenting {
    public let result: TapSegmentResult

    public init(result: TapSegmentResult) {
        self.result = result
    }

    public func segment(
        image: ImageU8,
        normalizedPoint: CGPoint,
        allowVision: Bool
    ) async -> TapSegmentResult {
        result
    }
}

public struct MockAutoOrienter: AutoOrienting {
    public let suggestion: AutoOrientSuggestion

    public init(suggestion: AutoOrientSuggestion) {
        self.suggestion = suggestion
    }

    public func detect(image: ImageU8) async -> AutoOrientSuggestion {
        suggestion
    }
}

public struct MockLabDirectorClient: LabDirectorSessionClient {
    public let avail: AutoGrade.LabDirectorAvailability
    public let directive: AutoGrade.DirectorRollDirective
    public let delayNs: UInt64
    public let perFrameHandler: (@Sendable (String, AutoGrade.FrameDirectorContext) async -> AutoGrade.DirectorRollDirective)?

    public init(
        avail: AutoGrade.LabDirectorAvailability = .available,
        directive: AutoGrade.DirectorRollDirective = AutoGrade.DirectorRollDirective(summary: "Mock directive", usedAppleIntelligence: true, confidence: 0.9),
        delayNs: UInt64 = 0,
        perFrameHandler: (@Sendable (String, AutoGrade.FrameDirectorContext) async -> AutoGrade.DirectorRollDirective)? = nil
    ) {
        self.avail = avail
        self.directive = directive
        self.delayNs = delayNs
        self.perFrameHandler = perFrameHandler
    }

    public func availability() -> AutoGrade.LabDirectorAvailability { avail }

    public func parseDeterministicDirective(
        prompt: String,
        context: AutoGrade.RollContextPacket
    ) -> AutoGrade.DirectorRollDirective {
        directive
    }

    public func direct(
        prompt: String,
        context: AutoGrade.RollContextPacket,
        contactSheetImage: CGImage?,
        enableAppleIntelligence: Bool
    ) async -> AutoGrade.DirectorRollDirective {
        if delayNs > 0 { try? await Task.sleep(nanoseconds: delayNs) }
        return directive
    }

    public func directFrame(
        prompt: String,
        frameContext: AutoGrade.FrameDirectorContext,
        frameImage: CGImage?,
        enableAppleIntelligence: Bool
    ) async -> AutoGrade.DirectorFrameResult {
        if delayNs > 0 { try? await Task.sleep(nanoseconds: delayNs) }
        let applied: AutoGrade.DirectorRollDirective
        if let perFrameHandler {
            applied = await perFrameHandler(prompt, frameContext)
        } else {
            applied = directive
        }
        let updated = LabDirector.applyDirective(
            applied,
            to: frameContext.currentAdjust,
            isGrey: frameContext.rollContext.isGrey
        )
        return AutoGrade.DirectorFrameResult(
            frameIndex: frameContext.frameIndex,
            updatedAdjust: updated,
            appliedDelta: applied,
            summary: applied.summary,
            usedAppleIntelligence: applied.usedAppleIntelligence,
            confidence: applied.confidence
        )
    }
}

/// Async suspension gate for deterministic cross-roll cancellation tests.
public final class AsyncGate: @unchecked Sendable {
    private let sem = DispatchSemaphore(value: 0)
    private let enteredSem = DispatchSemaphore(value: 0)
    private let exitedSem = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var entered = false

    public init() {}

    public func wait() {
        lock.lock()
        let first = !entered
        entered = true
        lock.unlock()
        if first { enteredSem.signal() }
        sem.wait()
        exitedSem.signal()
    }

    public func waitUntilEntered(timeout: TimeInterval = 5.0) -> Bool {
        enteredSem.wait(timeout: .now() + timeout) == .success
    }

    public func waitUntilExited(timeout: TimeInterval = 5.0) -> Bool {
        exitedSem.wait(timeout: .now() + timeout) == .success
    }

    /// Non-blocking async variant that waits on a GCD worker thread instead of
    /// pinning a Swift Concurrency cooperative thread (prevents pool starvation
    /// under parallel test execution).
    public func waitUntilEnteredAsync(timeout: TimeInterval = 10.0) async -> Bool {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: self.waitUntilEntered(timeout: timeout))
            }
        }
    }

    public func waitUntilExitedAsync(timeout: TimeInterval = 10.0) async -> Bool {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: self.waitUntilExited(timeout: timeout))
            }
        }
    }

    public func release() {
        sem.signal()
    }
}
