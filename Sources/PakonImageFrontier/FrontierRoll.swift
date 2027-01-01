import Foundation
import Metal
import PakonImageContracts
import PakonImageCore
import PakonImageMetal

public enum FrontierHtMode: String, Sendable, Equatable, Hashable {
    case flags
    case auto
    case off
}

public struct FrontierControls: Sendable, Equatable, Hashable {
    public var ht: FrontierHtMode
    public var mhtH: Int64
    public var mhtS: Int64
    public var d: Double
    public var c: Double
    public var m: Double
    public var y: Double
    public var ck: Double
    public var sat: Int64
    /// Optional continuous chroma multiplier override (`1.0` = identity, `0.0` = mono).
    /// When `nil`, `FrontierUnits.chromaMatrix(sat)` is used directly.
    public var satGain: Double?
    public var sharp: Int64
    public var ps: Double
    public var pm: Double
    public var ph: Double
    public var bs: [Double]
    public var bh: [Double]
    public var facesOn: Bool
    public var uo: UInt8
    public var uoUnder: UInt8?
    public var uoOver: UInt8?

    public init(
        ht: FrontierHtMode = .flags,
        mhtH: Int64 = 0,
        mhtS: Int64 = 0,
        d: Double = 0.0,
        c: Double = 0.0,
        m: Double = 0.0,
        y: Double = 0.0,
        ck: Double = 0.0,
        sat: Int64 = 0,
        satGain: Double? = nil,
        sharp: Int64 = 0,
        ps: Double = 0.0,
        pm: Double = 0.0,
        ph: Double = 0.0,
        bs: [Double] = [0.0, 0.0, 0.0],
        bh: [Double] = [0.0, 0.0, 0.0],
        facesOn: Bool = true,
        uo: UInt8 = 0,
        uoUnder: UInt8? = nil,
        uoOver: UInt8? = nil
    ) {
        self.ht = ht
        self.mhtH = mhtH
        self.mhtS = mhtS
        self.d = d
        self.c = c
        self.m = m
        self.y = y
        self.ck = ck
        self.sat = sat
        self.satGain = satGain
        self.sharp = sharp
        self.ps = ps
        self.pm = pm
        self.ph = ph
        self.bs = bs.count == 3 ? bs : [0.0, 0.0, 0.0]
        self.bh = bh.count == 3 ? bh : [0.0, 0.0, 0.0]
        self.facesOn = facesOn
        self.uo = uo
        self.uoUnder = uoUnder
        self.uoOver = uoOver
    }

    private struct LookRecipe {
        var d: Double = 0.0
        var mhtH: Int64 = 0
        var mhtS: Int64 = 0
        var satBoost: Double = 0.0
        var ps: Double = 0.0
        var pm: Double = 0.0
        var ph: Double = 0.0
        var bs: [Double] = [0.0, 0.0, 0.0]
        var bh: [Double] = [0.0, 0.0, 0.0]
    }

    private static func recipe(for look: FrontierLook) -> LookRecipe {
        switch look {
        case .standard:
            return LookRecipe()
        case .soft:
            return LookRecipe(ps: -2.0, pm: -2.0, ph: -2.5)
        case .hard:
            return LookRecipe(ps: 2.5, pm: 2.5, ph: 2.0)
        case .portrait:
            return LookRecipe(mhtH: -8, mhtS: -4, ps: -0.5, pm: -1.5, ph: -3.0, bh: [-0.8, 0.0, 0.6])
        case .vivid:
            return LookRecipe(satBoost: 0.28, ps: 2.0, pm: 2.0, ph: 1.0)
        case .highKey:
            return LookRecipe(d: -0.55, mhtS: -16, ps: -2.0, pm: -1.0, ph: -2.5)
        case .lowKey:
            return LookRecipe(d: 0.55, mhtS: 16, ps: 2.5, pm: 1.5, ph: -1.5)
        }
    }

    public init(adjust: Adjust?, settings: FrontierRollSettings) {
        let a = adjust ?? Adjust()
        let look = Self.recipe(for: settings.look)
        self.ht = .auto
        // In Fuji's manual Hyper-Tone curve (`mht.i64`), `mhtH > 0` brightens highlights while
        // `mhtS > 0` hardens (darkens) shadows. Negate `frontierShadows` so `+` lifts/brightens
        // shadows and `-` deepens/darkens shadows, matching Pakon's `DARKS` control.
        let userHtH = Int64(min(max(a.frontierHighlights, -50), 50))
        let userHtS = -Int64(min(max(a.frontierShadows, -50), 50))
        self.mhtH = min(max(userHtH + look.mhtH, -50), 50)
        self.mhtS = min(max(userHtS + look.mhtS, -50), 50)
        self.d = -(Double(a.brightness) / 25.0) * (0.0256 / 0.0682) + look.d
        self.c = -(Double(a.red) / 25.0) * (0.0256 / 0.0364)
        self.m = -(Double(a.green) / 25.0) * (0.0256 / 0.0364)
        self.y = -(Double(a.blue) / 25.0) * (0.0256 / 0.0364)
        self.ck = Double(a.contrast) / 20.0
        let clampedSat = Int64(min(max(a.saturation, Adjust.frontierSaturationRange.lowerBound), Adjust.frontierSaturationRange.upperBound))
        self.sat = clampedSat
        if clampedSat == 0 && look.satBoost == 0.0 {
            self.satGain = nil
        } else if clampedSat >= 0 {
            // +14% chroma per step: +5 -> 1.70x (punchy Frontier pop), +10 -> 2.40x.
            self.satGain = 1.0 + 0.14 * Double(clampedSat) + look.satBoost
        } else {
            // Smooth desaturation from 0.90x at -1 down to exact monochrome (0.0x) at -10.
            let baseScale = max(0.0, 1.0 + 0.10 * Double(clampedSat))
            self.satGain = baseScale * (1.0 + look.satBoost)
        }
        self.sharp = Int64(min(max((max(0, Int(a.sharpness)) + 33) / 67, 0), 5))
        // Fuji Pro-DI re-gamma slopes (`ps`, `pm`, `ph`) clamped to [-10, 10], and colour balance
        // (`bs`, `bh`) clamped against the active zone slope so effective STDTONE slope stays
        // strictly monotonic in [0.15, 2.20]. Negate highlight/shadow RGB into `bh`/`bs` so
        // +Red/+Green/+Blue adds that colour in the zone.
        func clampSlope(_ v: Double) -> Double { min(max(v, -10.0), 10.0) }
        func clampBs(_ raw: Double, ps: Double) -> Double {
            let base = 1.0 + 0.05 * ps
            let lo = (0.15 - base) / 0.02
            let hi = (2.20 - base) / 0.02
            return min(max(raw, lo), hi)
        }
        func clampBh(_ raw: Double, ph: Double) -> Double {
            let base = 1.0 + 0.05 * ph
            // c = base - 0.02 * bh => bh in [(base - 2.20)/0.02, (base - 0.15)/0.02]
            let lo = (base - 2.20) / 0.02
            let hi = (base - 0.15) / 0.02
            return min(max(raw, lo), hi)
        }
        let psVal = clampSlope(look.ps + Double(a.frontierShadowSlope) / 10.0)
        let pmVal = clampSlope(look.pm + Double(a.frontierMidtoneSlope) / 10.0)
        let phVal = clampSlope(look.ph + Double(a.frontierHighlightSlope) / 10.0)
        self.ps = psVal
        self.pm = pmVal
        self.ph = phVal
        self.bs = [
            clampBs(look.bs[0] - Double(a.shadowRed) / 14.0, ps: psVal),
            clampBs(look.bs[1] - Double(a.shadowGreen) / 14.0, ps: psVal),
            clampBs(look.bs[2] - Double(a.shadowBlue) / 14.0, ps: psVal),
        ]
        self.bh = [
            clampBh(look.bh[0] - Double(a.highlightRed) / 20.0, ph: phVal),
            clampBh(look.bh[1] - Double(a.highlightGreen) / 20.0, ph: phVal),
            clampBh(look.bh[2] - Double(a.highlightBlue) / 20.0, ph: phVal),
        ]
        self.facesOn = settings.faceDetector
        self.uo = settings.underOver.level
        self.uoUnder = nil
        self.uoOver = nil
    }

    public func uoLevels() -> (UInt8, UInt8) {
        (min(uoUnder ?? uo, 3), min(uoOver ?? uo, 3))
    }
}

public final class FrontierRoll: @unchecked Sendable {
    public static let previewLong: Int = 800
    public static let rawBlack: Double = 300.0
    public static let gateLin: Double = 16000.0 * 4.0 / 65535.0
    public static let gateCut: Double = 0.9 * gateLin
    public static let leaderMinLin: Double = 1e-4
    public static let leaderMinRatio: Double = 0.72
    private static let maxOpenConcurrency: Int = 3
    private static let postCacheCap: Int = 3

    public enum Recipe: String, Sendable, Equatable {
        case lib
        case old

        public static func fromEnv() -> Recipe {
            if let v = ProcessInfo.processInfo.environment["PAKON_FDIA_RECIPE"],
               v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "old" {
                return .old
            }
            return .lib
        }
    }

    public struct BaseOpts: Equatable, Sendable {
        public var profile: FrontierProfile
        public var baseMode: Bool
        public var fit: String?
        public var baseDensity: [Double]?
        public var filmBaseDensity: [Double]?

        public init(
            profile: FrontierProfile = .pakonPcOni,
            baseMode: Bool = false,
            fit: String? = nil,
            baseDensity: [Double]? = nil,
            filmBaseDensity: [Double]? = nil
        ) {
            self.profile = profile
            self.baseMode = baseMode
            self.fit = fit
            self.baseDensity = baseDensity
            self.filmBaseDensity = filmBaseDensity
        }

        public static func fromEnv(_ assets: FrontierAssets) -> BaseOpts {
            let profile = FrontierProfile.pakonPcOni
            _ = assets.hasProfile(profile)
            let baseMode = FrontierRoll.baseModeEnv() ?? profile.defaultBaseMode()
            return BaseOpts(profile: profile, baseMode: baseMode, fit: nil, baseDensity: nil, filmBaseDensity: nil)
        }
    }

    public struct Scan: Sendable {
        public var lin: [Double]
        public var h: Int
        public var w: Int

        public init(lin: [Double], h: Int, w: Int) {
            self.lin = lin
            self.h = h
            self.w = w
        }
    }

    public static func classStageOn() -> Bool {
        if let v = ProcessInfo.processInfo.environment["PAKON_FDIA_CLASS"] {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if t == "0" || t == "false" || t == "no" || t == "off" {
                return false
            }
        }
        return true
    }

    public static func baseModeEnv() -> Bool? {
        guard let v = ProcessInfo.processInfo.environment["PAKON_FDIA_BASE_MODE"] else { return nil }
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["1", "true", "yes", "on"].contains(t) { return true }
        if ["0", "false", "no", "off"].contains(t) { return false }
        return nil
    }

    public static func leaderOn() -> Bool {
        guard let v = ProcessInfo.processInfo.environment["PAKON_FDIA_LEADER"] else { return true }
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !(t == "0" || t == "false" || t == "off")
    }

    public static func openGateOn() -> Bool {
        guard let v = ProcessInfo.processInfo.environment["PAKON_FDIA_OPEN_GATE"] else { return false }
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t == "1" || t == "true" || t == "yes" || t == "on"
    }

    public static func leaderBaseLevel(_ leader: [Double]?, enabled: Bool = leaderOn()) -> [Double]? {
        guard enabled, let b = leader, b.count == 3 else {
            return nil
        }
        guard b.allSatisfy({ $0.isFinite && $0 > rawBlack && $0 <= 65535.0 }) else {
            return nil
        }
        return b.map { v in
            let r = v.rounded(.toNearestOrAwayFromZero)
            let clamped = UInt16(min(max(r, 0.0), 65535.0))
            return linFromRibbon(clamped)
        }
    }

    @inline(__always)
    public static func linFromRibbon(_ v: UInt16) -> Double {
        let x14 = min(max((Double(v) - rawBlack) / 4.0, 1.0), 16383.0)
        return max(x14 * 4.0 / 65535.0, 1e-6)
    }

    public static let linFromRibbonLut: [Double] = {
        var t = [Double](repeating: 0.0, count: 65536)
        for v in 0...65535 {
            t[v] = linFromRibbon(UInt16(v))
        }
        return t
    }()

    @inline(__always)
    public static func linFromTlx(_ v: UInt16) -> Double {
        max(Double(min(UInt32(v) * 4, 65535)) / 65535.0, 1e-6)
    }

    public static func validateBaseLevel(_ baseLevel: [Double], bases: [[Double]]) throws -> [Double] {
        guard baseLevel.count == 3 else {
            throw FrontierError.invalidDimensions("leader must have 3 channels")
        }
        if baseLevel.contains(where: { !$0.isFinite || $0 <= leaderMinLin }) {
            throw FrontierError.invalidData("non-finite or dark/zero leader")
        }
        if baseLevel.contains(where: { $0 >= gateCut }) {
            throw FrontierError.invalidData(String(format: "open-gate pixel in leader (>= GATE_CUT %.4f)", gateCut))
        }
        if !bases.isEmpty {
            var frameMax = [0.0, 0.0, 0.0]
            for b in bases where b.count == 3 {
                for c in 0..<3 {
                    if b[c].isFinite && b[c] < gateCut && b[c] > frameMax[c] {
                        frameMax[c] = b[c]
                    }
                }
            }
            for c in 0..<3 {
                if frameMax[c] > leaderMinLin && baseLevel[c] < leaderMinRatio * frameMax[c] {
                    let ch = ["R", "G", "B"][c]
                    throw FrontierError.invalidData(String(
                        format: "leader %@=%.5f is denser than %.0f%% of brightest frame base %.5f (light-struck/fogged)",
                        ch, baseLevel[c], leaderMinRatio * 100.0, frameMax[c]
                    ))
                }
            }
        }
        return baseLevel
    }

    public static func guardedBaseLevel(_ lin: [Double], pct: Double) throws -> [Double] {
        guard lin.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("guardedBaseLevel: lin must be n*3")
        }
        let n = lin.count / 3
        var hasGate = false
        lin.withUnsafeBufferPointer { buf in
            guard let p = buf.baseAddress else { return }
            for i in 0..<n {
                let b = i * 3
                if !(p[b] < gateCut) || !(p[b + 1] < gateCut) || !(p[b + 2] < gateCut) {
                    if p[b] >= gateCut || p[b + 1] >= gateCut || p[b + 2] >= gateCut {
                        hasGate = true
                        break
                    }
                }
            }
        }
        if !hasGate {
            return try FrontierLight.filmBaseLevel(lin: lin, pct: pct)
        }
        var kept = [Double]()
        kept.reserveCapacity(lin.count)
        lin.withUnsafeBufferPointer { buf in
            guard let p = buf.baseAddress else { return }
            for i in 0..<n {
                let b = i * 3
                let r = p[b], g = p[b + 1], bl = p[b + 2]
                if !(r >= gateCut || g >= gateCut || bl >= gateCut) {
                    kept.append(r)
                    kept.append(g)
                    kept.append(bl)
                }
            }
        }
        if kept.isEmpty {
            return try FrontierLight.filmBaseLevel(lin: lin, pct: pct)
        }
        return try FrontierLight.filmBaseLevel(lin: kept, pct: pct)
    }

    public static func openGateBaseDensity(
        level: [Double],
        dutyRatio: [Double],
        matrix: [Double],
        codesPerD: Double
    ) throws -> [Double] {
        guard level.count == 3, dutyRatio.count == 3, matrix.count == 9 else {
            throw FrontierError.invalidDimensions("openGateBaseDensity: bad dimensions")
        }
        if level.contains(where: { !$0.isFinite || $0 <= leaderMinLin || $0 >= gateCut }) {
            throw FrontierError.invalidData("film-base level \(level) out of range (\(leaderMinLin)..\(gateCut))")
        }
        if dutyRatio.contains(where: { !$0.isFinite || $0 <= 0.1 || $0 >= 100.0 }) {
            throw FrontierError.invalidData("duty_ratio \(dutyRatio) out of range (0.1..100)")
        }
        let dOpen = [
            -log10(level[0] / gateLin) + log10(dutyRatio[0]),
            -log10(level[1] / gateLin) + log10(dutyRatio[1]),
            -log10(level[2] / gateLin) + log10(dutyRatio[2]),
        ]
        var dSp = [0.0, 0.0, 0.0]
        for i in 0..<3 {
            dSp[i] = matrix[i * 3] * dOpen[0] + matrix[i * 3 + 1] * dOpen[1] + matrix[i * 3 + 2] * dOpen[2]
        }
        if dSp.contains(where: { !$0.isFinite }) {
            throw FrontierError.invalidData("non-finite open-gate base \(dSp)")
        }
        for (c, (lo, hi)) in FrontierLight.baseWindows.enumerated() {
            let d = dSp[c]
            let scaled = (d * codesPerD).rounded(.toNearestOrEven)
            guard scaled.isFinite, scaled >= Double(Int64.min), scaled < 9223372036854775808.0 else {
                let ch = ["R", "G", "B"][c]
                throw FrontierError.invalidData("open-gate base \(ch)=\(d) D outside BASE_WINDOWS [\(lo), \(hi)]")
            }
            let code = Int64(scaled)
            if code < lo || code > hi {
                let ch = ["R", "G", "B"][c]
                throw FrontierError.invalidData("open-gate base \(ch)=\(d) D (\(code) codes) outside BASE_WINDOWS [\(lo), \(hi)]")
            }
        }
        return dSp
    }

    // MARK: - Internal caches & InFlight lock order: Uo -> FfAndHt -> FaceRoll / ClsOff

    private enum CacheKey: Hashable {
        case clsOff
        case faceRoll
        case ffAndHt(Bool)
        case uo(UInt8, UInt8, Bool)
    }

    private final class InFlight: @unchecked Sendable {
        private let cond = NSCondition()
        private var keys = Set<CacheKey>()

        func withClaim<T>(_ key: CacheKey, _ body: () throws -> T) rethrows -> T {
            cond.lock()
            while keys.contains(key) {
                cond.wait()
            }
            keys.insert(key)
            cond.unlock()
            defer {
                cond.lock()
                keys.remove(key)
                cond.broadcast()
                cond.unlock()
            }
            return try body()
        }
    }

    private typealias FfAndHt = (ff: [FrontierFrameFinal], htInfos: [FrontierHtBlock.Info?])

    private struct HtStatKey: Hashable {
        let frame: Int
        let facesOn: Bool
        let u: UInt8
        let o: UInt8
        let isAuto: Bool
    }

    private struct HtTableKey: Hashable {
        let frame: Int
        let facesOn: Bool
        let u: UInt8
        let o: UInt8
        let isAuto: Bool
        let pHtBits: UInt64
    }

    private struct UoKey: Hashable {
        let u: UInt8
        let o: UInt8
        let facesOn: Bool
    }

    private struct PostCacheKey: Hashable {
        let frame: Int
        let h: Int
        let w: Int
        let partHash: UInt64
    }

    private struct FrameTables {
        let tab: [[Int64]]
        let off: Double
        let coff: Double
        let g: Double
        let uoTab: [[Int64]]?
        let gb: [Double]?
        let hasUo: Bool
    }

    private struct CachedPostEntry {
        let key: PostCacheKey
        let post: [Float]
        let metalBuf: MTLBuffer?
        let mid: [Double]?
    }

    private struct RollCache {
        var clsOff: [Double]?
        var faceRoll: FrontierFaceRoll?
        var ffByFaces: [Bool: FfAndHt] = [:]
        var uoByKey: [UoKey: [FrontierUoFrame?]] = [:]
        var htStatImg: [HtStatKey: [Int32]] = [:]
        var htTables: [HtTableKey: [Int64]?] = [:]
        var post16Cache: [CachedPostEntry] = []
    }

    // MARK: - Stored roll state

    public let assets: FrontierAssets
    public let light: FrontierRollLight
    public let matrix: [Double]
    public let recipe: Recipe
    public let classStage: Bool
    public let baseMode: Bool
    public let profile: FrontierProfile
    public let negaK: [Int64]
    public let fit: FrontierFitData
    public let setBaseDensity: [Double]?
    public let ff: [FrontierFrameFinal]

    private let lats: [[FrontierPx]]
    private let dims: [(Int64, Int64)]
    private let posts: [(img: [UInt16], h: Int, w: Int)]
    private let previews: [(img: [UInt16], h: Int, w: Int)]
    private let anFit: FrontierAnalysisResult
    private let an0: FrontierAnalysisResult

    private let cacheLock = NSLock()
    private var cache = RollCache()
    private let inFlight = InFlight()
    private let densityLutLock = NSLock()
    private var cachedDensityLut: [[Double]]?

    public var workers: Int = 1
    public var analysisWorkers: Int = 3

    public var count: Int { ff.count }
    public var isEmpty: Bool { ff.isEmpty }

    // MARK: - Initializers

    public convenience init(
        assets: FrontierAssets,
        mappedRibbon: NpyArray,
        boxes: [[Int]],
        baseK: Int = 0,
        matrix: [Double],
        leader: [Double]? = nil,
        dutyRatio: [Double]? = nil,
        recipe: Recipe = .fromEnv(),
        classStage: Bool = FrontierRoll.classStageOn(),
        base: BaseOpts? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws {
        try self.init(
            assets: assets,
            mappedRibbon: mappedRibbon,
            boxes: boxes,
            baseK: baseK,
            matrix: matrix,
            baseLevel: Self.leaderBaseLevel(leader, enabled: Self.leaderOn()),
            dutyRatio: Self.openGateOn() ? dutyRatio : nil,
            recipe: recipe,
            classStage: classStage,
            base: base,
            progress: progress
        )
    }

    public convenience init(
        assets: FrontierAssets,
        mappedRibbon: NpyArray,
        boxes: [[Int]],
        baseK: Int = 0,
        matrix: [Double],
        baseLevel: [Double]?,
        dutyRatio: [Double]? = nil,
        recipe: Recipe = .fromEnv(),
        classStage: Bool = FrontierRoll.classStageOn(),
        base: BaseOpts? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws {
        guard !boxes.isEmpty else {
            throw FrontierError.invalidData("FDIA: empty roll")
        }
        guard mappedRibbon.descr == "<u2" || mappedRibbon.descr == "|u2" else {
            throw FrontierError.invalidData("FDIA: mappedRibbon must be <u2, got \(mappedRibbon.descr)")
        }
        guard mappedRibbon.shape.count == 3, mappedRibbon.shape[2] == 3 else {
            throw FrontierError.invalidDimensions("FDIA: mappedRibbon must have shape (H, W, 3)")
        }
        let ribH = mappedRibbon.shape[0]
        let ribW = mappedRibbon.shape[1]
        guard mappedRibbon.payloadOffset >= 0, ribH > 0, ribW > 0 else {
            throw FrontierError.invalidDimensions("FDIA: invalid mappedRibbon dimensions or payloadOffset")
        }
        let (hw, o1) = ribH.multipliedReportingOverflow(by: ribW)
        let (samples, o2) = hw.multipliedReportingOverflow(by: 6)
        let (needBytes, o3) = mappedRibbon.payloadOffset.addingReportingOverflow(samples)
        guard !o1, !o2, !o3, mappedRibbon.data.count >= needBytes else {
            throw FrontierError.invalidData("FDIA: mappedRibbon payload truncated")
        }

        let resolvedBase = base ?? BaseOpts.fromEnv(assets)
        let detLong = assets.uo?.detLong ?? 375
        let baseLong = assets.uo?.baseLong ?? 1500
        let k = posMod(baseK, 4)
        let progLock = NSLock()
        var progDone = 0

        let p1: [P1] = try Self.runBounded(count: boxes.count, maxConcurrent: Self.maxOpenConcurrency) { i in
            let box = boxes[i]
            guard box.count == 4 else {
                throw FrontierError.invalidDimensions("FDIA: box \(i) must have 4 coordinates")
            }
            let y0 = max(0, min(box[0], ribH))
            let x0 = max(0, min(box[1], ribW))
            let y1 = max(y0, min(box[2], ribH))
            let x1 = max(x0, min(box[3], ribW))
            let chH = y1 - y0
            let chW = x1 - x0
            guard chH > 0, chW > 0 else {
                throw FrontierError.invalidDimensions("FDIA: box \(i) is empty")
            }
            let item: P1
            switch recipe {
            case .old:
                let (lin, h, w) = Self.areaMeanFromNpy(
                    mapped: mappedRibbon, y0: y0, x0: x0, chH: chH, chW: chW, rotK: k, factor: 1
                )
                let baseLvl = try Self.guardedBaseLevel(lin, pct: assets.basePct)
                let (sm, sh, sw) = try FrontierInputCodes.prescan(img: lin, h: h, w: w, longSide: assets.prescanLong)
                let smallBase = try Self.guardedBaseLevel(sm, pct: assets.basePct)
                let pv = try Self.previewOfBuf(lin, h: h, w: w)
                item = P1(base: baseLvl, smallBase: smallBase, small: (Self.toF32AndBack(sm), sh, sw), preview: pv)

            case .lib:
                let oh = (k & 1 == 1) ? chW : chH
                let ow = (k & 1 == 1) ? chH : chW
                let long = max(oh, ow)
                let fb = Self.areaFactor(longSide: long, target: baseLong)
                let fd = Self.areaFactor(longSide: long, target: detLong)
                let (bImg, bh, bw) = Self.areaMeanFromNpy(
                    mapped: mappedRibbon, y0: y0, x0: x0, chH: chH, chW: chW, rotK: k, factor: fb
                )
                let baseLvl = try Self.guardedBaseLevel(bImg, pct: assets.basePct)
                let (sm, sh, sw): ([Double], Int, Int)
                if fd % fb == 0 {
                    (sm, sh, sw) = Self.areaMean(bImg, h: bh, w: bw, factor: fd / fb)
                } else {
                    (sm, sh, sw) = Self.areaMeanFromNpy(
                        mapped: mappedRibbon, y0: y0, x0: x0, chH: chH, chW: chW, rotK: k, factor: fd
                    )
                }
                let smallBase = try Self.guardedBaseLevel(sm, pct: assets.basePct)
                let pv = try Self.previewOfBuf(bImg, h: bh, w: bw)
                item = P1(base: baseLvl, smallBase: smallBase, small: (Self.toF32AndBack(sm), sh, sw), preview: pv)
            }
            if let progress {
                progLock.lock()
                progDone += 1
                let d = progDone
                progLock.unlock()
                progress("Analysing frame \(d)/\(boxes.count)", Double(d) / Double(max(1, boxes.count)) * 0.5)
            }
            return item
        }

        try self.init(
            assets: assets,
            matrix: matrix,
            baseLevel: baseLevel,
            dutyRatio: dutyRatio,
            recipe: recipe,
            classStage: classStage,
            base: resolvedBase,
            p1: p1,
            progress: progress
        )
    }

    public convenience init(
        assets: FrontierAssets,
        frames: [ImageU16],
        baseK: Int = 0,
        matrix: [Double],
        leader: [Double]? = nil,
        dutyRatio: [Double]? = nil,
        recipe: Recipe = .fromEnv(),
        classStage: Bool = FrontierRoll.classStageOn(),
        base: BaseOpts? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws {
        try self.init(
            assets: assets,
            frames: frames,
            baseK: baseK,
            matrix: matrix,
            baseLevel: Self.leaderBaseLevel(leader, enabled: Self.leaderOn()),
            dutyRatio: Self.openGateOn() ? dutyRatio : nil,
            recipe: recipe,
            classStage: classStage,
            base: base,
            progress: progress
        )
    }

    public convenience init(
        assets: FrontierAssets,
        frames: [ImageU16],
        baseK: Int = 0,
        matrix: [Double],
        baseLevel: [Double]?,
        dutyRatio: [Double]? = nil,
        recipe: Recipe = .fromEnv(),
        classStage: Bool = FrontierRoll.classStageOn(),
        base: BaseOpts? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws {
        guard !frames.isEmpty else {
            throw FrontierError.invalidData("FDIA: empty roll")
        }
        let resolvedBase = base ?? BaseOpts.fromEnv(assets)
        let detLong = assets.uo?.detLong ?? 375
        let baseLong = assets.uo?.baseLong ?? 1500
        let k = posMod(baseK, 4)
        let progLock = NSLock()
        var progDone = 0

        let p1: [P1] = try Self.runBounded(count: frames.count, maxConcurrent: Self.maxOpenConcurrency) { i in
            let frame = frames[i]
            guard frame.channels == 3 else {
                throw FrontierError.invalidDimensions("FDIA: frame has \(frame.channels) channels, expected 3")
            }
            guard frame.rows > 0, frame.cols > 0 else {
                throw FrontierError.invalidDimensions("FDIA: frame \(i) is empty")
            }
            let item: P1
            switch recipe {
            case .old:
                let (lin, h, w) = Self.areaMeanFromU16(frame, rotK: k, factor: 1)
                let baseLvl = try Self.guardedBaseLevel(lin, pct: assets.basePct)
                let (sm, sh, sw) = try FrontierInputCodes.prescan(img: lin, h: h, w: w, longSide: assets.prescanLong)
                let smallBase = try Self.guardedBaseLevel(sm, pct: assets.basePct)
                let pv = try Self.previewOfBuf(lin, h: h, w: w)
                item = P1(base: baseLvl, smallBase: smallBase, small: (Self.toF32AndBack(sm), sh, sw), preview: pv)

            case .lib:
                let oh = (k & 1 == 1) ? frame.cols : frame.rows
                let ow = (k & 1 == 1) ? frame.rows : frame.cols
                let long = max(oh, ow)
                let fb = Self.areaFactor(longSide: long, target: baseLong)
                let fd = Self.areaFactor(longSide: long, target: detLong)
                let (bImg, bh, bw) = Self.areaMeanFromU16(frame, rotK: k, factor: fb)
                let baseLvl = try Self.guardedBaseLevel(bImg, pct: assets.basePct)
                let (sm, sh, sw): ([Double], Int, Int)
                if fd % fb == 0 {
                    (sm, sh, sw) = Self.areaMean(bImg, h: bh, w: bw, factor: fd / fb)
                } else {
                    (sm, sh, sw) = Self.areaMeanFromU16(frame, rotK: k, factor: fd)
                }
                let smallBase = try Self.guardedBaseLevel(sm, pct: assets.basePct)
                let pv = try Self.previewOfBuf(bImg, h: bh, w: bw)
                item = P1(base: baseLvl, smallBase: smallBase, small: (Self.toF32AndBack(sm), sh, sw), preview: pv)
            }
            if let progress {
                progLock.lock()
                progDone += 1
                let d = progDone
                progLock.unlock()
                progress("Analysing frame \(d)/\(frames.count)", Double(d) / Double(max(1, frames.count)) * 0.5)
            }
            return item
        }

        try self.init(
            assets: assets,
            matrix: matrix,
            baseLevel: baseLevel,
            dutyRatio: dutyRatio,
            recipe: recipe,
            classStage: classStage,
            base: resolvedBase,
            p1: p1,
            progress: progress
        )
    }

    private struct P1 {
        let base: [Double]
        let smallBase: [Double]
        let small: (img: [Double], h: Int, w: Int)
        let preview: (img: [Double], h: Int, w: Int)
    }

    private struct P2 {
        let lat: [FrontierPx]
        let dims: (Int64, Int64)
        let post: (img: [UInt16], h: Int, w: Int)
        let preview: (img: [UInt16], h: Int, w: Int)
    }

    private init(
        assets: FrontierAssets,
        matrix: [Double],
        baseLevel: [Double]?,
        dutyRatio: [Double]?,
        recipe: Recipe,
        classStage requestedClassStage: Bool,
        base: BaseOpts,
        p1: [P1],
        progress: ((String, Double) -> Void)?
    ) throws {
        guard matrix.count == 9 else {
            throw FrontierError.invalidDimensions("FDIA: matrix must have 9 entries")
        }
        let missing = assets.profileInputsMissing(base.profile)
        if !missing.isEmpty {
            throw FrontierError.missingInput("FDIA: profile \(base.profile.name) needs \(missing.joined(separator: " and ")), which the bundle does not have")
        }
        let negaK = assets.profileNegaK(base.profile)
        let bases = p1.map(\.base)
        let smalls = p1.map(\.smallBase)

        let effLeader: [Double]? = baseLevel.flatMap { try? Self.validateBaseLevel($0, bases: bases) }

        let baseDensity: [Double]
        if let supplied = base.filmBaseDensity {
            baseDensity = supplied
        } else if let ratio = dutyRatio {
            let effLevel: [Double]
            if let b = effLeader {
                effLevel = b
            } else {
                var m = bases[0]
                for r in bases.dropFirst() {
                    for c in 0..<3 {
                        if r[c] > m[c] || r[c].isNaN {
                            m[c] = r[c]
                        }
                    }
                }
                effLevel = m
            }
            baseDensity = (try? Self.openGateBaseDensity(level: effLevel, dutyRatio: ratio, matrix: matrix, codesPerD: assets.codesPerD)) ?? assets.c41Base
        } else {
            baseDensity = assets.c41Base
        }

        let lt = try FrontierLight.rollLight(
            bases: bases,
            white: nil,
            baseDensity: baseDensity,
            baseLevel: effLeader,
            picture: smalls
        )

        let p2: [P2] = try Self.runBounded(count: p1.count, maxConcurrent: Self.maxOpenConcurrency) { i in
            let item = p1[i]
            func postOf(_ img: [Double], _ w: Int) throws -> [UInt16] {
                let dc = try FrontierInputCodes.densityCodes(
                    lin: img, w: w, white: lt.white, codesPerD: assets.codesPerD, matrix: matrix, base: lt.baseD
                )
                return try FrontierPostInput.postInput(x: dc, k: negaK, gain: assets.negaGain)
            }
            let post = try postOf(item.small.img, item.small.w)
            let l = try FrontierUnits.lattice(h: Int64(item.small.h), w: Int64(item.small.w), pct: 5)
            var lat = [FrontierPx]()
            lat.reserveCapacity(l.ys.count)
            for idx in 0..<l.ys.count {
                let y = Int(l.ys[idx])
                let x = Int(l.xs[idx])
                let o = (y * item.small.w + x) * 3
                lat.append(FrontierPx(Int64(post[o]), Int64(post[o + 1]), Int64(post[o + 2])))
            }
            let pvPost = try postOf(item.preview.img, item.preview.w)
            return P2(
                lat: lat,
                dims: (l.shape.1, l.shape.0),
                post: (post, item.small.h, item.small.w),
                preview: (pvPost, item.preview.h, item.preview.w)
            )
        }

        progress?("Computing roll balance", 0.7)

        let lats = p2.map(\.lat)
        let dims = p2.map(\.dims)
        let posts = p2.map(\.post)
        let previews = p2.map(\.preview)

        let clsOk = requestedClassStage && assets.uo != nil
        func fitTag(_ on: Bool) -> String {
            base.fit ?? base.profile.fitTag(baseMode: on)
        }
        var baseMode = base.baseMode
        var fit = try assets.fit(tag: fitTag(baseMode))
        if baseMode {
            let validBase: Bool
            if !clsOk {
                validBase = false
            } else if let _ = try Self.uoBaseOf(
                assets: assets, negaK: negaK, light: lt, setBaseDensity: base.baseDensity, x: fit.x
            ) {
                validBase = true
            } else {
                validBase = false
            }
            if !validBase {
                baseMode = false
                fit = try assets.fit(tag: fitTag(false))
            }
        }

        let anFit = try FrontierAnalysis.analysis(fuji: assets.fuji, lats: lats, dims: dims, x: fit.x)
        let an0 = try FrontierAnalysis.analysis(fuji: assets.fuji, lats: lats, dims: dims, x: FrontierHtFlags.x0)
        let ff = FrontierAnalysis.frameFinalWithEmu(an: anFit, an0: an0, emuOff: nil, x: fit.x, cap: fit.cap)

        self.assets = assets
        self.light = lt
        self.matrix = matrix
        self.recipe = recipe
        self.classStage = clsOk
        self.baseMode = baseMode
        self.profile = base.profile
        self.negaK = negaK
        self.fit = fit
        self.setBaseDensity = base.baseDensity
        self.ff = ff
        self.lats = lats
        self.dims = dims
        self.posts = posts
        self.previews = previews
        self.anFit = anFit
        self.an0 = an0
    }

    // MARK: - Downscale & rotation helpers

    @inline(__always)
    private static func areaFactor(longSide: Int, target: Int) -> Int {
        max(1, Int((Double(longSide) / Double(target)).rounded(.toNearestOrEven)))
    }

    private static func toF32AndBack(_ v: [Double]) -> [Double] {
        v.map { Double(Float($0)) }
    }

    private static func previewOfBuf(_ lin: [Double], h: Int, w: Int) throws -> (img: [Double], h: Int, w: Int) {
        if max(h, w) > previewLong {
            let (v, ph, pw) = try FrontierInputCodes.prescan(img: lin, h: h, w: w, longSide: previewLong)
            return (toF32AndBack(v), ph, pw)
        }
        return (toF32AndBack(lin), h, w)
    }

    private static func areaMean(_ lin: [Double], h: Int, w: Int, factor f: Int) -> (img: [Double], h: Int, w: Int) {
        if f <= 1 {
            return (lin, h, w)
        }
        let h2 = h / f
        let w2 = w / f
        var out = [Double](repeating: 0.0, count: h2 * w2 * 3)
        let inv = 1.0 / Double(f * f)
        lin.withUnsafeBufferPointer { sb in
            out.withUnsafeMutableBufferPointer { ob in
                guard let sp = sb.baseAddress, let op = ob.baseAddress else { return }
                for y in 0..<h2 {
                    for x in 0..<w2 {
                        var s0 = 0.0, s1 = 0.0, s2 = 0.0
                        for dy in 0..<f {
                            let row = (y * f + dy) * w + x * f
                            for dx in 0..<f {
                                let o = (row + dx) * 3
                                s0 += sp[o]
                                s1 += sp[o + 1]
                                s2 += sp[o + 2]
                            }
                        }
                        let d = (y * w2 + x) * 3
                        op[d]     = s0 * inv
                        op[d + 1] = s1 * inv
                        op[d + 2] = s2 * inv
                    }
                }
            }
        }
        return (out, h2, w2)
    }

    /// Fused `linFromRibbon` + `rot90(rotK)` + `areaMean(factor: f)` directly from a mapped `NpyArray` ribbon.
    private static func areaMeanFromNpy(
        mapped: NpyArray,
        y0: Int,
        x0: Int,
        chH: Int,
        chW: Int,
        rotK: Int,
        factor f: Int
    ) -> (img: [Double], h: Int, w: Int) {
        let ribW = mapped.shape[1]
        let rowStrideBytes = ribW * 3 * 2
        let payloadOffset = mapped.payloadOffset
        let oh = (rotK & 1 == 1) ? chW : chH
        let ow = (rotK & 1 == 1) ? chH : chW
        let h2 = f <= 1 ? oh : (oh / f)
        let w2 = f <= 1 ? ow : (ow / f)
        var out = [Double](repeating: 0.0, count: h2 * w2 * 3)
        let inv = f <= 1 ? 1.0 : (1.0 / Double(f * f))
        let ff = max(1, f)

        Self.linFromRibbonLut.withUnsafeBufferPointer { lutBuf in
            mapped.data.withUnsafeBytes { rawBytes in
                out.withUnsafeMutableBufferPointer { outBuf in
                    guard let lut = lutBuf.baseAddress,
                          let rawBase = rawBytes.baseAddress,
                          let dst = outBuf.baseAddress else { return }
                    let srcBase = rawBase.advanced(by: payloadOffset)

                    @inline(__always)
                    func sampleAt(srcR: Int, srcC: Int) -> (Double, Double, Double) {
                        let byteOff = (y0 + srcR) * rowStrideBytes + (x0 + srcC) * 6
                        let r = lut[Int(srcBase.loadUnaligned(fromByteOffset: byteOff, as: UInt16.self))]
                        let g = lut[Int(srcBase.loadUnaligned(fromByteOffset: byteOff + 2, as: UInt16.self))]
                        let b = lut[Int(srcBase.loadUnaligned(fromByteOffset: byteOff + 4, as: UInt16.self))]
                        return (r, g, b)
                    }

                    switch rotK {
                    case 0:
                        if ff == 1 {
                            for oy in 0..<h2 {
                                let rowPtr = srcBase.advanced(by: (y0 + oy) * rowStrideBytes + x0 * 6)
                                for ox in 0..<w2 {
                                    let pOff = ox * 6
                                    let d = (oy * w2 + ox) * 3
                                    dst[d]     = lut[Int(rowPtr.loadUnaligned(fromByteOffset: pOff,     as: UInt16.self))]
                                    dst[d + 1] = lut[Int(rowPtr.loadUnaligned(fromByteOffset: pOff + 2, as: UInt16.self))]
                                    dst[d + 2] = lut[Int(rowPtr.loadUnaligned(fromByteOffset: pOff + 4, as: UInt16.self))]
                                }
                            }
                        } else {
                            for oy in 0..<h2 {
                                for ox in 0..<w2 {
                                    var s0 = 0.0, s1 = 0.0, s2 = 0.0
                                    for dy in 0..<ff {
                                        let rowPtr = srcBase.advanced(by: (y0 + oy * ff + dy) * rowStrideBytes + (x0 + ox * ff) * 6)
                                        for dx in 0..<ff {
                                            let pOff = dx * 6
                                            s0 += lut[Int(rowPtr.loadUnaligned(fromByteOffset: pOff,     as: UInt16.self))]
                                            s1 += lut[Int(rowPtr.loadUnaligned(fromByteOffset: pOff + 2, as: UInt16.self))]
                                            s2 += lut[Int(rowPtr.loadUnaligned(fromByteOffset: pOff + 4, as: UInt16.self))]
                                        }
                                    }
                                    let d = (oy * w2 + ox) * 3
                                    dst[d]     = s0 * inv
                                    dst[d + 1] = s1 * inv
                                    dst[d + 2] = s2 * inv
                                }
                            }
                        }
                    case 1: // 90 CCW: dst(oy, ox) <- src(ox, chW - 1 - oy)
                        for oy in 0..<h2 {
                            for ox in 0..<w2 {
                                var s0 = 0.0, s1 = 0.0, s2 = 0.0
                                for dy in 0..<ff {
                                    let srcC = chW - 1 - (oy * ff + dy)
                                    for dx in 0..<ff {
                                        let srcR = ox * ff + dx
                                        let (r, g, b) = sampleAt(srcR: srcR, srcC: srcC)
                                        s0 += r; s1 += g; s2 += b
                                    }
                                }
                                let d = (oy * w2 + ox) * 3
                                dst[d]     = s0 * inv
                                dst[d + 1] = s1 * inv
                                dst[d + 2] = s2 * inv
                            }
                        }
                    case 2: // 180: dst(oy, ox) <- src(chH - 1 - oy, chW - 1 - ox)
                        for oy in 0..<h2 {
                            for ox in 0..<w2 {
                                var s0 = 0.0, s1 = 0.0, s2 = 0.0
                                for dy in 0..<ff {
                                    let srcR = chH - 1 - (oy * ff + dy)
                                    for dx in 0..<ff {
                                        let srcC = chW - 1 - (ox * ff + dx)
                                        let (r, g, b) = sampleAt(srcR: srcR, srcC: srcC)
                                        s0 += r; s1 += g; s2 += b
                                    }
                                }
                                let d = (oy * w2 + ox) * 3
                                dst[d]     = s0 * inv
                                dst[d + 1] = s1 * inv
                                dst[d + 2] = s2 * inv
                            }
                        }
                    default: // 3 (90 CW): dst(oy, ox) <- src(chH - 1 - ox, oy)
                        for oy in 0..<h2 {
                            for ox in 0..<w2 {
                                var s0 = 0.0, s1 = 0.0, s2 = 0.0
                                for dy in 0..<ff {
                                    let srcC = oy * ff + dy
                                    for dx in 0..<ff {
                                        let srcR = chH - 1 - (ox * ff + dx)
                                        let (r, g, b) = sampleAt(srcR: srcR, srcC: srcC)
                                        s0 += r; s1 += g; s2 += b
                                    }
                                }
                                let d = (oy * w2 + ox) * 3
                                dst[d]     = s0 * inv
                                dst[d + 1] = s1 * inv
                                dst[d + 2] = s2 * inv
                            }
                        }
                    }
                }
            }
        }
        return (out, h2, w2)
    }

    private static func areaMeanFromU16(
        _ frame: ImageU16,
        rotK: Int,
        factor f: Int
    ) -> (img: [Double], h: Int, w: Int) {
        let chH = frame.rows
        let chW = frame.cols
        let oh = (rotK & 1 == 1) ? chW : chH
        let ow = (rotK & 1 == 1) ? chH : chW
        let h2 = f <= 1 ? oh : (oh / f)
        let w2 = f <= 1 ? ow : (ow / f)
        var out = [Double](repeating: 0.0, count: h2 * w2 * 3)
        let inv = f <= 1 ? 1.0 : (1.0 / Double(f * f))
        let ff = max(1, f)

        Self.linFromRibbonLut.withUnsafeBufferPointer { lutBuf in
            frame.data.withUnsafeBufferPointer { srcBuf in
                out.withUnsafeMutableBufferPointer { outBuf in
                    guard let lut = lutBuf.baseAddress,
                          let src = srcBuf.baseAddress,
                          let dst = outBuf.baseAddress else { return }

                    @inline(__always)
                    func sampleAt(srcR: Int, srcC: Int) -> (Double, Double, Double) {
                        let o = (srcR * chW + srcC) * 3
                        return (lut[Int(src[o])], lut[Int(src[o + 1])], lut[Int(src[o + 2])])
                    }

                    for oy in 0..<h2 {
                        for ox in 0..<w2 {
                            var s0 = 0.0, s1 = 0.0, s2 = 0.0
                            for dy in 0..<ff {
                                let oyy = oy * ff + dy
                                for dx in 0..<ff {
                                    let oxx = ox * ff + dx
                                    let (srcR, srcC): (Int, Int)
                                    switch rotK {
                                    case 0: (srcR, srcC) = (oyy, oxx)
                                    case 1: (srcR, srcC) = (oxx, chW - 1 - oyy)
                                    case 2: (srcR, srcC) = (chH - 1 - oyy, chW - 1 - oxx)
                                    default: (srcR, srcC) = (chH - 1 - oxx, oyy)
                                    }
                                    let (r, g, b) = sampleAt(srcR: srcR, srcC: srcC)
                                    s0 += r; s1 += g; s2 += b
                                }
                            }
                            let d = (oy * w2 + ox) * 3
                            dst[d]     = s0 * inv
                            dst[d + 1] = s1 * inv
                            dst[d + 2] = s2 * inv
                        }
                    }
                }
            }
        }
        return (out, h2, w2)
    }

    private static func runBounded<T>(
        count: Int,
        maxConcurrent: Int,
        body: (Int) throws -> T
    ) throws -> [T] {
        if count <= 1 || maxConcurrent <= 1 || ParallelContext.isInOuterParallelism {
            return try (0..<count).map(body)
        }
        let sem = DispatchSemaphore(value: maxConcurrent)
        let lock = NSLock()
        var slots = [Result<T, Error>?](repeating: nil, count: count)
        withoutActuallyEscaping(body) { escapingBody in
            DispatchQueue.concurrentPerform(iterations: count) { i in
                sem.wait()
                defer { sem.signal() }
                let res: Result<T, Error>
                do {
                    res = .success(try ParallelContext.withOuterParallelism {
                        try escapingBody(i)
                    })
                } catch {
                    res = .failure(error)
                }
                lock.lock()
                slots[i] = res
                lock.unlock()
            }
        }
        var out = [T]()
        out.reserveCapacity(count)
        for slot in slots {
            guard let slot else {
                throw FrontierError.runtimeError("runBounded: missing frame result")
            }
            out.append(try slot.get())
        }
        return out
    }

    // MARK: - Roll analysis & lazy caches

    public func releaseKept() {
        cacheLock.lock()
        cache.post16Cache.removeAll()
        cache.htStatImg.removeAll()
        cacheLock.unlock()
    }

    public func warm(under u: UInt8 = 2, over o: UInt8 = 2, progress: ((String, Double) -> Void)? = nil) {
        if !classStage {
            return
        }
        progress?("finding faces", 0.0)
        _ = try? faceRoll()
        progress?("setting exposure", 0.5)
        _ = try? ffAndHt(facesOn: true)
        if u > 0 || o > 0 || baseMode {
            _ = try? uoCompFor(under: u, over: o, facesOn: true)
        }
    }

    private func effectiveAnalysisWorkers() -> Int {
        if ParallelContext.isInOuterParallelism { return 1 }
        return min(max(analysisWorkers, 1), 3)
    }

    /// Face detection & small-post roll analysis operate on tiny ~375px `posts` (~250 KB/frame),
    /// so scaling across all active CPU cores stays well under a few MB/worker while cutting
    /// roll-open face-detection latency dramatically.
    private func effectiveSmallPostWorkers() -> Int {
        if ParallelContext.isInOuterParallelism || analysisWorkers <= 1 { return 1 }
        return max(1, min(posts.count, max(analysisWorkers, ProcessInfo.processInfo.activeProcessorCount)))
    }

    private func postViews() -> [FrontierPostView] {
        posts.map { FrontierPostView(img: $0.img, h: $0.h, w: $0.w) }
    }

    private static func uoBaseOf(
        assets a: FrontierAssets,
        negaK: [Int64],
        light lt: FrontierRollLight,
        setBaseDensity: [Double]?,
        x: [Double]
    ) throws -> [Int64]? {
        let pre: [Int64]?
        if let bd = setBaseDensity {
            pre = FrontierUoPrior.baseCodes(bd: bd, codesPerD: a.codesPerD, windows: FrontierLight.baseWindows)
        } else {
            pre = lt.filmBase ?? FrontierUoPrior.baseCodes(bd: lt.baseD, codesPerD: a.codesPerD, windows: FrontierLight.baseWindows)
        }
        guard let pre else { return nil }
        let pre16 = pre.map { UInt16(min(max($0, 0), 4095)) }
        let post = try FrontierPostInput.postInput(x: pre16, k: negaK, gain: a.negaGain)
        let (fm, fg) = try FrontierFit.feParams(x)
        let lat = FrontierAnalysis.feApply(
            v: [FrontierPx(Int64(post[0]), Int64(post[1]), Int64(post[2]))],
            m: fm,
            g: fg
        )
        return [lat[0][0], lat[0][1], lat[0][2]]
    }

    public func clsOff() throws -> [Double]? {
        guard classStage else { return nil }
        guard let uo = assets.uo else {
            throw FrontierError.missingInput("FDIA: UoAssets not loaded")
        }
        cacheLock.lock()
        if let v = cache.clsOff {
            cacheLock.unlock()
            return v
        }
        if let fr = cache.faceRoll {
            cacheLock.unlock()
            return fr.off
        }
        cacheLock.unlock()

        return try inFlight.withClaim(.clsOff) {
            cacheLock.lock()
            if let v = cache.clsOff {
                cacheLock.unlock()
                return v
            }
            if let fr = cache.faceRoll {
                cacheLock.unlock()
                return fr.off
            }
            cacheLock.unlock()

            let pv = postViews()
            let res = try FrontierFacePath.analyseRoll(
                d: uo.clsData,
                ims: pv,
                faces: nil,
                tabs: nil,
                densS: 1.0,
                densBeta: 0.0,
                win: 3,
                workers: effectiveSmallPostWorkers()
            )
            let off = res.frames.map(\.off)
            cacheLock.lock()
            cache.clsOff = off
            cacheLock.unlock()
            return off
        }
    }

    public func faceRoll() throws -> FrontierFaceRoll? {
        guard classStage else { return nil }
        guard let uo = assets.uo else {
            throw FrontierError.missingInput("FDIA: UoAssets not loaded")
        }
        cacheLock.lock()
        if let fr = cache.faceRoll {
            cacheLock.unlock()
            return fr
        }
        cacheLock.unlock()

        return try inFlight.withClaim(.faceRoll) {
            cacheLock.lock()
            if let fr = cache.faceRoll {
                cacheLock.unlock()
                return fr
            }
            cacheLock.unlock()

            let pv = postViews()
            let faces = uo.faces()
            let fr = try FrontierFaceRoll.detectRoll(
                d: uo.clsData,
                lut: uo.convLut,
                f: faces,
                posts: pv,
                known: nil,
                workers: effectiveSmallPostWorkers()
            )
            cacheLock.lock()
            cache.clsOff = fr.off
            cache.faceRoll = fr
            cacheLock.unlock()
            return fr
        }
    }

    private func ffAndHt(facesOn: Bool) throws -> FfAndHt {
        let key = classStage && facesOn
        cacheLock.lock()
        if let v = cache.ffByFaces[key] {
            cacheLock.unlock()
            return v
        }
        cacheLock.unlock()

        return try inFlight.withClaim(.ffAndHt(key)) {
            cacheLock.lock()
            if let v = cache.ffByFaces[key] {
                cacheLock.unlock()
                return v
            }
            cacheLock.unlock()

            let emuOff: [Double]?
            if !classStage {
                emuOff = nil
            } else if facesOn {
                emuOff = try faceRoll()?.on
            } else {
                emuOff = try clsOff()
            }

            let ff = FrontierAnalysis.frameFinalWithEmu(
                an: anFit, an0: an0, emuOff: emuOff, x: fit.x, cap: fit.cap
            )
            let f0 = FrontierAnalysis.frameFinalWithEmu(
                an: an0, an0: an0, emuOff: emuOff, x: FrontierHtFlags.x0, cap: nil
            )
            let n = posts.count
            let aw = effectiveSmallPostWorkers()
            let htBands = (0..<n).map { ($0, $0 + 1) }
            let htInfos = try FrontierBanding.parMap(bands: htBands, workers: aw) { i, _ in
                try FrontierHtFlags.info(post: posts[i].img, f0: f0[i], blsl: nil, tbl: assets.htTbl)
            }
            let val: FfAndHt = (ff, htInfos)
            cacheLock.lock()
            cache.ffByFaces[key] = val
            cacheLock.unlock()
            return val
        }
    }

    public func ffFor(facesOn: Bool) throws -> [FrontierFrameFinal] {
        try ffAndHt(facesOn: facesOn).ff
    }

    public func uoCompFor(under u: UInt8, over o: UInt8, facesOn: Bool) throws -> [FrontierUoFrame?]? {
        if !classStage || (u == 0 && o == 0 && !baseMode) {
            return nil
        }
        guard let uoAssets = assets.uo else { return nil }
        guard let base = try Self.uoBaseOf(
            assets: assets, negaK: negaK, light: light, setBaseDensity: setBaseDensity, x: fit.x
        ) else {
            return nil
        }
        let key = UoKey(u: u, o: o, facesOn: facesOn)
        cacheLock.lock()
        if let v = cache.uoByKey[key] {
            cacheLock.unlock()
            return v
        }
        cacheLock.unlock()

        return try inFlight.withClaim(.uo(u, o, facesOn)) {
            cacheLock.lock()
            if let v = cache.uoByKey[key] {
                cacheLock.unlock()
                return v
            }
            cacheLock.unlock()

            let ffHt = try ffAndHt(facesOn: facesOn)
            let fr = facesOn ? try faceRoll() : nil
            let faceRecs = fr?.records
            let pv = postViews()
            let uoData = uoAssets.uoData(rollCount: count)
            let res: [FrontierUoFrame?]
            if let op = fit.onePassParams() {
                res = try FrontierUoComp.rollBaseCompOne(
                    d: uoData,
                    lats: lats,
                    dims: dims,
                    posts: pv,
                    x: fit.x,
                    base: base,
                    ff: ffHt.ff,
                    u: Int64(u),
                    o: Int64(o),
                    cap: fit.cap,
                    onePass: op,
                    baseMode: baseMode,
                    workers: effectiveAnalysisWorkers(),
                    faces: faceRecs
                )
            } else if baseMode {
                res = try FrontierUoComp.rollBaseComp(
                    d: uoData,
                    lats: lats,
                    dims: dims,
                    posts: pv,
                    x: fit.x,
                    base: base,
                    ff: ffHt.ff,
                    u: Int64(u),
                    o: Int64(o),
                    cap: fit.cap,
                    workers: effectiveAnalysisWorkers(),
                    faces: faceRecs
                )
            } else {
                res = try FrontierUoComp.rollUoComp(
                    d: uoData,
                    lats: lats,
                    dims: dims,
                    posts: pv,
                    x: fit.x,
                    base: base,
                    ff: ffHt.ff,
                    u: Int64(u),
                    o: Int64(o),
                    cap: fit.cap,
                    workers: effectiveAnalysisWorkers(),
                    faces: faceRecs
                )
            }
            cacheLock.lock()
            cache.uoByKey[key] = res
            cacheLock.unlock()
            return res
        }
    }

    private static func x0HtOn(_ ffHt: FfAndHt, _ i: Int, _ pHt: Double) -> Bool {
        guard let info = ffHt.htInfos[i] else { return false }
        return FrontierHtFlags.rule(info, p: pHt)
    }

    private func frameTables(_ i: Int, _ c: FrontierControls) throws -> (FrameTables, FfAndHt) {
        let ffHt = try ffAndHt(facesOn: c.facesOn)
        let (u, o) = c.uoLevels()
        let uoRoll = try uoCompFor(under: u, over: o, facesOn: c.facesOn)
        let uf = uoRoll?[i]
        let ft: FrameTables
        if let uf {
            ft = FrameTables(
                tab: try FrontierHtFlags.splitTab(uf.tab1),
                off: uf.comp.off,
                coff: uf.comp.coff,
                g: uf.comp.g,
                uoTab: uf.t.isEmpty ? nil : try FrontierHtFlags.splitTab(uf.t),
                gb: uf.gb.map { Double($0) },
                hasUo: true
            )
        } else {
            let f = ffHt.ff[i]
            ft = FrameTables(
                tab: try FrontierHtFlags.splitTab(f.tab),
                off: f.off,
                coff: f.coff,
                g: f.g,
                uoTab: nil,
                gb: nil,
                hasUo: false
            )
        }
        return (ft, ffHt)
    }

    private static func htOwn(_ c: FrontierControls) -> Bool {
        c.ht != .flags || c.mhtH != 0 || c.mhtS != 0
    }

    private func htStatImg(_ i: Int, _ ft: FrameTables, _ key: HtStatKey, usePivot: Bool) throws -> [Int32] {
        cacheLock.lock()
        if let img = cache.htStatImg[key] {
            cacheLock.unlock()
            return img
        }
        cacheLock.unlock()

        let (pv, ph, pw) = previews[i]
        let (res, x23, fe, postM) = try FrontierFit.renderFit(fit.x)
        let (ah, bh) = try FrontierTables.tables(FrontierTablesParams(
            tab: ft.tab,
            res: res,
            units: FrontierFloatTables.unitsOf(off: ft.off, coff: ft.coff, g: ft.g, gb: ft.gb, blsl: nil, dcmy: nil, ckey: 0.0),
            uo: ft.uoTab,
            stat: true
        ))
        let mid: ([Double], Double)? = (usePivot && x23 != 1.0) ? (try FrontierPivot.pivot(post: pv, h: ph, w: pw), x23) : nil
        let b32 = bh.map { ch in ch.map { Int32(truncatingIfNeeded: $0) } }
        let ch = FrontierChainParams(a: ah, b: b32, mid: mid, fe: fe, m: postM)
        let pv32 = pv.map { Int32($0) }
        let img = try FrontierChain.chainCodes(pv32, params: ch)

        cacheLock.lock()
        cache.htStatImg[key] = img
        cacheLock.unlock()
        return img
    }

    private func htTableWith(_ i: Int, _ c: FrontierControls, _ ft: FrameTables, _ ffHt: FfAndHt) throws -> [Int64]? {
        let pHt = FrontierHtBlock.pOf(FrontierUnits.dcmyOffsets(d: c.d, c: c.c, m: c.m, y: c.y))
        let (u, o) = c.uoLevels()
        let isAuto = (c.ht == .auto)
        let facesKey = classStage && c.facesOn
        let tabKey = HtTableKey(frame: i, facesOn: facesKey, u: u, o: o, isAuto: isAuto, pHtBits: pHt.bitPattern)

        let ta: [Int64]?
        if c.ht == .off {
            ta = nil
        } else {
            cacheLock.lock()
            let cached = cache.htTables[tabKey]
            cacheLock.unlock()
            if let hit = cached {
                ta = hit
            } else {
                let statKey = HtStatKey(frame: i, facesOn: facesKey, u: u, o: o, isAuto: isAuto)
                let computed: [Int64]?
                switch c.ht {
                case .flags where ft.hasUo:
                    let img = try htStatImg(i, ft, statKey, usePivot: false)
                    let res = try FrontierHtBlock.make(img, tbl: assets.htTbl, p: pHt, par6: 0.0, par8: 0.0, force: false)
                    computed = (res?.active == true) ? res?.ta : nil
                case .flags:
                    if Self.x0HtOn(ffHt, i, pHt) {
                        let pv = previews[i].img
                        computed = try FrontierHtFlags.table(
                            post: pv, tab: ft.tab, off: ft.off, coff: ft.coff, g: ft.g,
                            x: fit.x, blsl: nil, tbl: assets.htTbl, p: pHt
                        )
                    } else {
                        computed = nil
                    }
                case .off:
                    computed = nil
                case .auto:
                    let img = try htStatImg(i, ft, statKey, usePivot: true)
                    let res = try FrontierHtBlock.make(img, tbl: assets.htTbl, p: pHt, par6: 0.0, par8: 0.0, force: false)
                    computed = (res?.active == true) ? res?.ta : nil
                }
                cacheLock.lock()
                cache.htTables[tabKey] = computed
                cacheLock.unlock()
                ta = computed
            }
        }

        guard let m = try FrontierHtBlock.manualTable(curve: assets.mht, a: c.mhtH, b: c.mhtS) else {
            return ta
        }
        let sum: [Int64] = if let t = ta {
            zip(t, m).map(+)
        } else {
            m
        }
        return try FrontierHtBlock.monotonePost(sum)
    }

    public func htTable(frameIndex i: Int, controls c: FrontierControls) throws -> [Int64]? {
        let (ft, ffHt) = try frameTables(i, c)
        return try htTableWith(i, c, ft, ffHt)
    }

    private func ribbonDensityLut() -> [[Double]] {
        densityLutLock.lock()
        defer { densityLutLock.unlock() }
        if let lut = cachedDensityLut {
            return lut
        }
        let lut = FrontierInputCodes.densityLut(white: light.white, toLin: Self.linFromRibbon)
        cachedDensityLut = lut
        return lut
    }

    private func makeRenderParams(
        _ i: Int,
        _ c: FrontierControls,
        _ workers: Int
    ) throws -> FrontierRender16.Params {
        let (ft, ffHt) = try frameTables(i, c)
        let pHt = FrontierHtBlock.pOf(FrontierUnits.dcmyOffsets(d: c.d, c: c.c, m: c.m, y: c.y))
        let pv = previews[i].img
        let ht: FrontierRender16.Ht
        if Self.htOwn(c) {
            if let table = try htTableWith(i, c, ft, ffHt) {
                ht = .table(table)
            } else {
                ht = .off
            }
        } else if ft.hasUo {
            ht = .comp(tbl: assets.htTbl, p: pHt, preview: pv)
        } else if Self.x0HtOn(ffHt, i, pHt) {
            ht = .flags(tbl: assets.htTbl, p: pHt, on: true, preview: pv)
        } else {
            ht = .off
        }

        return FrontierRender16.Params(
            white: light.white,
            base: light.baseD,
            matrix: matrix,
            k: negaK,
            gain: assets.negaGain,
            tab: ft.tab,
            off: ft.off,
            coff: ft.coff,
            g: ft.g,
            fit: fit.x,
            blsl: nil,
            dcmy: [c.d, c.c, c.m, c.y],
            ck: c.ck,
            ht: ht,
            sharp: c.sharp,
            tone: nil,
            sat: c.sat,
            satGain: c.satGain,
            ps: c.ps,
            pm: c.pm,
            ph: c.ph,
            bs: c.bs,
            bh: c.bh,
            ci: 0.0,
            stdtone: assets.stdtone,
            c3d: assets.c3dF,
            out: assets.outF,
            aza: nil,
            sharpTabs: FrontierSharp.Tables(stat: assets.sharpStatic, fuji: nil),
            smooth: true,
            uo: ft.uoTab,
            gb: ft.gb,
            workers: max(1, workers)
        )
    }

    // MARK: - Render entrypoints

    public func renderPreviewU8(
        frameIndex i: Int,
        orientedPart: ImageU16,
        partHash: UInt64,
        controls: FrontierControls,
        workers: Int? = nil,
        preferGPU: Bool = true
    ) throws -> ImageU8 {
        guard i >= 0, i < count else {
            throw FrontierError.invalidDimensions("FDIA: frame index \(i) out of range 0..<\(count)")
        }
        guard orientedPart.channels == 3 else {
            throw FrontierError.invalidDimensions("FDIA: expected 3 channels, got \(orientedPart.channels)")
        }
        let h = orientedPart.rows
        let w = orientedPart.cols
        let effWorkers = ParallelContext.isInOuterParallelism ? 1 : max(1, workers ?? 4)
        let p = try makeRenderParams(i, controls, effWorkers)
        let key = PostCacheKey(frame: i, h: h, w: w, partHash: partHash)

        cacheLock.lock()
        var cachedEntry: CachedPostEntry?
        if let idx = cache.post16Cache.firstIndex(where: { $0.key == key }) {
            let entry = cache.post16Cache.remove(at: idx)
            cache.post16Cache.append(entry)
            cachedEntry = entry
        }
        cacheLock.unlock()

        let entry: CachedPostEntry
        if let cachedEntry {
            if preferGPU && cachedEntry.metalBuf == nil, let metal = MetalEngine.shared,
               let buf = metal.makeFrontierPostBuffer(cachedEntry.post) {
                let upgraded = CachedPostEntry(key: key, post: cachedEntry.post, metalBuf: buf, mid: cachedEntry.mid)
                cacheLock.lock()
                if let idx = cache.post16Cache.firstIndex(where: { $0.key == key }) {
                    cache.post16Cache[idx] = upgraded
                }
                cacheLock.unlock()
                entry = upgraded
            } else {
                entry = cachedEntry
            }
        } else {
            let computed = try FrontierRender16.postCodesFromU16(
                raw: orientedPart.data, h: h, w: w, lut: ribbonDensityLut(), params: p
            )
            let (_, x23, _, _) = try FrontierFit.renderFit(p.fit)
            let midVal: [Double]? = (x23 != 1.0 && h > 0 && w > 0)
                ? try FrontierPivot.pivotF32(post: computed, h: h, w: w)
                : nil
            let metalBuf: MTLBuffer? = preferGPU ? MetalEngine.shared?.makeFrontierPostBuffer(computed) : nil
            let built = CachedPostEntry(key: key, post: computed, metalBuf: metalBuf, mid: midVal)
            cacheLock.lock()
            if let idx = cache.post16Cache.firstIndex(where: { $0.key == key }) {
                cache.post16Cache.remove(at: idx)
            }
            while cache.post16Cache.count >= Self.postCacheCap {
                cache.post16Cache.removeFirst()
            }
            cache.post16Cache.append(built)
            cacheLock.unlock()
            entry = built
        }

        if preferGPU,
           let gpuRes = try FrontierRender16.render16FromPostGPU(
               post: entry.post,
               postBuf: entry.metalBuf,
               cachedMid: entry.mid,
               h: h,
               w: w,
               params: p,
               needU8: true,
               needU16: false
           ),
           let u8 = gpuRes.u8 {
            return ImageU8(rows: h, cols: w, channels: 3, data: u8)
        }

        let (f, _, _) = try FrontierRender16.render16FromPost(post: entry.post, h: h, w: w, params: p)
        return ImageU8(rows: h, cols: w, channels: 3, data: FrontierRender16.toUInt8(f))
    }

    public func renderExport(
        frameIndex i: Int,
        orientedPart: ImageU16,
        controls: FrontierControls,
        needU8: Bool = true,
        workers: Int? = nil,
        preferGPU: Bool = true
    ) throws -> (ImageU16, ImageU8) {
        guard i >= 0, i < count else {
            throw FrontierError.invalidDimensions("FDIA: frame index \(i) out of range 0..<\(count)")
        }
        guard orientedPart.channels == 3 else {
            throw FrontierError.invalidDimensions("FDIA: expected 3 channels, got \(orientedPart.channels)")
        }
        let h = orientedPart.rows
        let w = orientedPart.cols
        let effWorkers = ParallelContext.isInOuterParallelism ? 1 : max(1, workers ?? 4)
        let p = try makeRenderParams(i, controls, effWorkers)
        let post = try FrontierRender16.postCodesFromU16(
            raw: orientedPart.data, h: h, w: w, lut: ribbonDensityLut(), params: p
        )
        if preferGPU,
           let gpuRes = try FrontierRender16.render16FromPostGPU(
               post: post,
               postBuf: nil,
               cachedMid: nil,
               h: h,
               w: w,
               params: p,
               needU8: needU8,
               needU16: true
           ),
           let u16Data = gpuRes.u16,
           (!needU8 || gpuRes.u8 != nil) {
            let u16 = ImageU16(rows: h, cols: w, channels: 3, data: u16Data)
            let u8 = needU8
                ? ImageU8(rows: h, cols: w, channels: 3, data: gpuRes.u8!)
                : ImageU8(rows: 0, cols: 0, channels: 3)
            return (u16, u8)
        }
        let (f, _, _) = try FrontierRender16.render16FromPost(post: post, h: h, w: w, params: p)
        let u16 = ImageU16(rows: h, cols: w, channels: 3, data: FrontierRender16.toUInt16(f))
        let u8 = needU8
            ? ImageU8(rows: h, cols: w, channels: 3, data: FrontierRender16.toUInt8(f))
            : ImageU8(rows: 0, cols: 0, channels: 3)
        return (u16, u8)
    }

    /// Direct float render from a linear `Scan` (`h * w * 3` `Double` on `load_pakon`'s scale), for parity tests.
    public func renderFloat(frameIndex i: Int, scan: Scan, controls: FrontierControls) throws -> [Float] {
        guard i >= 0, i < count else {
            throw FrontierError.invalidDimensions("FDIA: frame index \(i) out of range 0..<\(count)")
        }
        let p = try makeRenderParams(i, controls, max(1, workers))
        return try FrontierRender16.render16(lin: scan.lin, h: scan.h, w: scan.w, params: p).out
    }

    /// Direct float render from raw `UInt16` ribbon samples (`h * w * 3`), for parity tests.
    public func renderFloatU16(frameIndex i: Int, raw: [UInt16], h: Int, w: Int, controls: FrontierControls) throws -> [Float] {
        guard i >= 0, i < count else {
            throw FrontierError.invalidDimensions("FDIA: frame index \(i) out of range 0..<\(count)")
        }
        let p = try makeRenderParams(i, controls, max(1, workers))
        let post = try FrontierRender16.postCodesFromU16(raw: raw, h: h, w: w, lut: ribbonDensityLut(), params: p)
        return try FrontierRender16.render16FromPost(post: post, h: h, w: w, params: p).out
    }
}
