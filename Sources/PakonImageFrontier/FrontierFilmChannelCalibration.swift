import Foundation
import PakonImageContracts

/// Data-driven front-end calibration descriptor for a concrete Fuji Frontier (FDIA) C-41 film channel.
///
/// Only the front-end differential density matrix (`channelMatrix`, left-multiplied onto the unit
/// calibration matrix `M_unit` so clear film base stays pinned at `c41Base`) and `FrontierFitData`
/// residual color parameters (`resA`, `resB`, and the 6 off-diagonal entries of `postMatrix` whose
/// rows sum to `1.0` via `FrontierFit.rowsOne`) vary per stock. Every downstream FDIA stage
/// (`FILM_END`, `NegaAwb`, `ClassStage`, `Faces`, `Under/Over`, `Hyper-Tone`, `STDTONE`, `c3d_f`,
/// `out_f`, Pro-DI slopes, and Frontier Looks) remains identical.
package struct FrontierChannelCalibration: Equatable, Sendable {
    package struct RB: Equatable, Sendable {
        package let r: Double
        package let b: Double

        package init(r: Double, b: Double) {
            self.r = r
            self.b = b
        }
    }

    package let channel: FrontierFilmChannel
    /// Row-major 3×3 differential density correction matrix applied after `M_unit` and before `FrontierPostInput`.
    package let channelMatrix: [Double]
    /// Optional replacement `(resA_R, resA_B)` offsets (`fit.x[10]`, `fit.x[12]`); `nil` keeps `pconi_base`.
    package let resA: RB?
    /// Optional replacement `(resB_R, resB_B)` slopes (`fit.x[11]`, `fit.x[13]`); `nil` keeps `pconi_base`.
    package let resB: RB?
    /// Optional 6 off-diagonal `postMatrix` parameters (`fit.x[14...19]`); `nil` keeps `pconi_base`.
    package let postMatrixOffDiagonals: [Double]?

    package init(
        channel: FrontierFilmChannel,
        channelMatrix: [Double],
        resA: RB?,
        resB: RB?,
        postMatrixOffDiagonals: [Double]?
    ) {
        precondition(channel.isConcrete, "FrontierChannelCalibration requires a concrete film channel")
        precondition(channelMatrix.count == 9 && channelMatrix.allSatisfy(\.isFinite), "channelMatrix must be 9 finite doubles")
        if let off = postMatrixOffDiagonals {
            precondition(off.count == 6 && off.allSatisfy(\.isFinite), "postMatrixOffDiagonals must be 6 finite doubles")
        }
        self.channel = channel
        self.channelMatrix = channelMatrix
        self.resA = resA
        self.resB = resB
        self.postMatrixOffDiagonals = postMatrixOffDiagonals
    }

    package static let standard = FrontierChannelCalibration(
        channel: .standard,
        channelMatrix: FrontierFit.eye,
        resA: nil,
        resB: nil,
        postMatrixOffDiagonals: nil
    )

    /// ORWO / InovisCoat Wolfen NC200 (Opticolor 200):
    /// Compensates ~45% compressed red (cyan-dye) negative density gamma (`R/G ≈ 0.51–0.59`)
    /// and Wolfen dye crosstalk so crimson reds, clean dark flash shadows, and neutral highlights
    /// render cleanly across both indoor flash and outdoor daylight rolls.
    package static let opticolorNC200 = FrontierChannelCalibration(
        channel: .opticolorNC200,
        channelMatrix: [
            1.43,  0.08, 0.00,
            0.06,  1.00, 0.00,
            0.00, -0.06, 0.88,
        ],
        resA: RB(r: -25.6879, b: -6.1913),
        resB: nil,
        postMatrixOffDiagonals: [-0.14057, 0.07450, 0.03478, 0.07001, 0.08112, -0.10205]
    )

    /// Kodak Ektar 100:
    /// Compensates Ektar's thinner pink/reddish base mask and vivid dye couplers for cleaner
    /// neutral highlights and balanced shadow floor.
    package static let ektar100 = FrontierChannelCalibration(
        channel: .ektar100,
        channelMatrix: [
            1.00, -0.03,  0.02,
           -0.03,  1.00,  0.00,
            0.03, -0.02,  1.035,
        ],
        resA: RB(r: -12.6879, b: -15.6913),
        resB: RB(r: 0.97812, b: 1.04340),
        postMatrixOffDiagonals: [0.05943, 0.12450, 0.03978, 0.14001, 0.04112, 0.00295]
    )

    /// Kodak 800 / Lomography Color Negative 800:
    /// Gently tempers Kodak 800's slightly elevated red density span (`R/G ≈ 1.13`) and removes
    /// warm-green shadow crossover while keeping punchy reds and clean whites.
    package static let lomo800 = FrontierChannelCalibration(
        channel: .lomo800,
        channelMatrix: [
            0.94,  0.00,  0.02,
           -0.05,  1.00, -0.02,
           -0.03, -0.03,  1.00,
        ],
        resA: RB(r: -0.6879, b: -5.6913),
        resB: nil,
        postMatrixOffDiagonals: [-0.02057, 0.04450, -0.00022, 0.08001, -0.00888, 0.02295]
    )

    /// CineStill 800T / Kodak Vision3 500T (remjet-removed):
    /// Balances tungsten-stock blue/red density response and clears greenish shadow tint.
    package static let cinestill800T = FrontierChannelCalibration(
        channel: .cinestill800T,
        channelMatrix: [
            0.94, -0.05, 0.00,
            0.02,  1.00, 0.00,
           -0.03,  0.00, 0.94,
        ],
        resA: RB(r: -12.6879, b: -5.6913),
        resB: nil,
        postMatrixOffDiagonals: [-0.00057, 0.11450, 0.13978, 0.04001, -0.05888, 0.02295]
    )

    package static func forChannel(_ channel: FrontierFilmChannel) -> FrontierChannelCalibration {
        switch channel {
        case .auto, .standard:
            return .standard
        case .opticolorNC200:
            return .opticolorNC200
        case .ektar100:
            return .ektar100
        case .lomo800:
            return .lomo800
        case .cinestill800T:
            return .cinestill800T
        }
    }

    package func effectiveMatrix(unitMatrix: [Double]) -> [Double] {
        guard channel != .standard, unitMatrix.count == 9 else {
            return unitMatrix
        }
        return FrontierUnitMatrix.mul3x3(channelMatrix, unitMatrix)
    }

    package func apply(to baseFit: FrontierFitData) -> FrontierFitData {
        guard channel != .standard else { return baseFit }
        var out = baseFit
        out.tag = "\(baseFit.tag)_\(channel.rawValue)"
        guard out.x.count >= FrontierFit.nx else { return out }
        if let resA {
            out.x[10] = resA.r
            out.x[12] = resA.b
        }
        if let resB {
            out.x[11] = resB.r
            out.x[13] = resB.b
        }
        if let off = postMatrixOffDiagonals {
            for i in 0..<6 {
                out.x[14 + i] = off[i]
            }
        }
        return out
    }
}

/// Automatically identifies the concrete `FrontierFilmChannel` from roll-level signals:
/// 1. Validated open-gate leader optical base density `(D_R, D_G, D_B)` & mask ratios `(G-R, B-G)`
/// 2. Multi-frame relative density span ratios `(spanR/spanG, spanB/spanG)`
/// 3. DX barcode / user film override name (`dxName`)
package enum FrontierChannelAutoDetector {
    package struct RollDensitySummary: Equatable, Sendable {
        package let validFrameCount: Int
        package let medianSpanR: Double
        package let medianSpanG: Double
        package let medianSpanB: Double

        package var rgRatio: Double { medianSpanR / max(medianSpanG, 1e-6) }
        package var bgRatio: Double { medianSpanB / max(medianSpanG, 1e-6) }
        package var rRefRatio: Double { medianSpanR / max(0.5 * (medianSpanG + medianSpanB), 1e-6) }

        package static let empty = RollDensitySummary(validFrameCount: 0, medianSpanR: 0, medianSpanG: 0, medianSpanB: 0)
    }

    package struct OpenGateBaseSignature: Equatable, Sendable {
        package let dOpen: [Double]
        package var gMinusR: Double { dOpen[1] - dOpen[0] }
        package var bMinusG: Double { dOpen[2] - dOpen[1] }

        package init?(validatedLeaderLevel: [Double]?, dutyRatio: [Double]?) {
            guard let level = validatedLeaderLevel,
                  let ratio = dutyRatio,
                  let d = try? FrontierRoll.openGateOpticalDensity(level: level, dutyRatio: ratio) else {
                return nil
            }
            self.dOpen = d
        }
    }

    /// Computes per-roll median 2%–98% relative log10 density spans directly from already-downsampled
    /// `FrontierRoll` prescan frames (`small.img`, linear `[0, 1]`), avoiding any extra ribbon I/O.
    package static func measureDensitySummary(
        smallFrames: [(img: [Double], h: Int, w: Int)]
    ) -> RollDensitySummary {
        let minRefSpan = 0.15
        let minRedSpan = 0.05
        var spansR: [Double] = []
        var spansG: [Double] = []
        var spansB: [Double] = []
        spansR.reserveCapacity(smallFrames.count)
        spansG.reserveCapacity(smallFrames.count)
        spansB.reserveCapacity(smallFrames.count)

        for frame in smallFrames {
            let h = frame.h, w = frame.w
            guard h >= 10, w >= 10, frame.img.count == h * w * 3 else { continue }
            let r0 = h / 10, r1 = max(r0 + 1, h - r0)
            let c0 = w / 10, c1 = max(c0 + 1, w - c0)
            let stepR = max((r1 - r0) / 48, 1)
            let stepC = max((c1 - c0) / 48, 1)

            var ch0: [Double] = [], ch1: [Double] = [], ch2: [Double] = []
            ch0.reserveCapacity(2500); ch1.reserveCapacity(2500); ch2.reserveCapacity(2500)

            frame.img.withUnsafeBufferPointer { buf in
                guard let p = buf.baseAddress else { return }
                var y = r0
                while y < r1 {
                    var x = c0
                    while x < c1 {
                        let o = (y * w + x) * 3
                        let v0 = p[o], v1 = p[o + 1], v2 = p[o + 2]
                        if v0 < FrontierRoll.gateCut && v1 < FrontierRoll.gateCut && v2 < FrontierRoll.gateCut {
                            ch0.append(max(v0, 1e-6))
                            ch1.append(max(v1, 1e-6))
                            ch2.append(max(v2, 1e-6))
                        }
                        x += stepC
                    }
                    y += stepR
                }
            }
            guard ch0.count >= 24 else { continue }
            guard let lo0 = try? FrontierLight.percentile(&ch0, pct: 2.0),
                  let hi0 = try? FrontierLight.percentile(&ch0, pct: 98.0),
                  let lo1 = try? FrontierLight.percentile(&ch1, pct: 2.0),
                  let hi1 = try? FrontierLight.percentile(&ch1, pct: 98.0),
                  let lo2 = try? FrontierLight.percentile(&ch2, pct: 2.0),
                  let hi2 = try? FrontierLight.percentile(&ch2, pct: 98.0) else {
                continue
            }
            let s0 = max(0.0, log10(hi0 / lo0))
            let s1 = max(0.0, log10(hi1 / lo1))
            let s2 = max(0.0, log10(hi2 / lo2))
            let refSpan = 0.5 * (s1 + s2)
            if refSpan >= minRefSpan && s0 >= minRedSpan {
                spansR.append(s0)
                spansG.append(s1)
                spansB.append(s2)
            }
        }
        guard !spansR.isEmpty else { return .empty }
        return RollDensitySummary(
            validFrameCount: spansR.count,
            medianSpanR: FrontierFloatTables.median(spansR),
            medianSpanG: FrontierFloatTables.median(spansG),
            medianSpanB: FrontierFloatTables.median(spansB)
        )
    }

    /// Maps a DX film name or user override string to a concrete channel when unambiguously recognized.
    package static func channelFromDXName(_ dxName: String?) -> FrontierFilmChannel? {
        guard let raw = dxName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let s = raw.lowercased()
        // Only match Wolfen NC200 / Opticolor 200 (never bare ORWO/Wolfen NC400/NC500 or vintage Orwo).
        if s.contains("opticolor") || s.contains("nc200") || s.contains("nc 200") {
            return .opticolorNC200
        }
        if s.contains("ektar") {
            return .ektar100
        }
        // Only match tungsten CineStill 800T / Vision3 500T/200T (never daylight 50D / 250D / 400D).
        if s.contains("800t")
            || s.contains("500t")
            || (s.contains("cinestill") && s.contains("800"))
            || (s.contains("vision3") && s.contains("200t")) {
            return .cinestill800T
        }
        // Match Lomography 800, Kodak 800, Kodak Max/Supra 800, GT 800, FunSaver (exclude Portra 800).
        if (s.contains("lomo") && s.contains("800"))
            || (s.contains("kodak") && (s.contains("max") || s.contains("supra")) && s.contains("800"))
            || s.contains("kodak 800")
            || s.contains("gt 800")
            || s.contains("funsaver") {
            return .lomo800
        }
        return nil
    }

    /// Resolves `.auto` into a concrete `FrontierFilmChannel`.
    package static func detect(
        dxName: String?,
        openGateBase: OpenGateBaseSignature?,
        density: RollDensitySummary
    ) -> FrontierFilmChannel {
        let dxMatch = channelFromDXName(dxName)
        let hasAnyDX = !(dxName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        // 1. Explicit Wolfen NC200 / Opticolor 200 DX or validated Wolfen optical base signature
        //    (G-R in 0.36..0.48, B-G in 0.17..0.265 — distinct from Ektar's G-R ≈ 0.32 and
        //    standard Kodak's B-G ≈ 0.33..0.36).
        if dxMatch == .opticolorNC200 {
            return .opticolorNC200
        }
        if let base = openGateBase {
            let matchesWolfenBase = (0.36...0.48).contains(base.gMinusR)
                && (0.17...0.265).contains(base.bMinusG)
                && (0.24...0.39).contains(base.dOpen[0])
            if matchesWolfenBase {
                if density.validFrameCount >= 3 {
                    if density.rgRatio < 0.78 {
                        return .opticolorNC200
                    }
                } else if !hasAnyDX {
                    return .opticolorNC200
                }
            }
        }

        // 2. Explicit non-standard DX barcode / user override match (handles Ektar 100,
        //    Lomo/Kodak 800, CineStill 800T reliably even when the roll leader is light-struck).
        if let dxMatch {
            return dxMatch
        }

        // 3. Multi-frame compressed cyan-dye fallback for Wolfen NC200 when leader is missing/fogged
        //    (or film was bulk-loaded into a standard Kodak cassette), guarded against overriding
        //    a validated non-Wolfen orange mask (`bMinusG > 0.29`).
        let leaderContradictsWolfen = openGateBase.map { $0.bMinusG > 0.29 } ?? false
        if !leaderContradictsWolfen && density.validFrameCount >= 3 && density.rRefRatio < 0.70 {
            return .opticolorNC200
        }

        // 4. Optical leader base + span heuristics when DX barcode is absent or unrecognized.
        if !hasAnyDX, let base = openGateBase {
            // Kodak Ektar 100: distinctly higher red base density and thinner pink/yellow mask
            // (measured clean leader: D_R ≈ 0.383, G-R ≈ 0.320, B-G ≈ 0.204). Closed intervals
            // prevent base-fogged/expired or clear-mask stocks from falsely matching Ektar.
            let matchesEktarBase = (0.345...0.45).contains(base.dOpen[0])
                && (0.25...0.355).contains(base.gMinusR)
                && (0.14...0.255).contains(base.bMinusG)
            if matchesEktarBase && (density.validFrameCount < 3 || density.rgRatio >= 0.85) {
                return .ektar100
            }

            // CineStill 800T / Vision3 500T (no DX code): standard orange mask with reduced
            // blue-layer density span under daylight/mixed illumination (measured: B/G ≈ 0.88).
            let matchesVisionMask = (0.37...0.47).contains(base.gMinusR)
                && (0.31...0.41).contains(base.bMinusG)
            if matchesVisionMask && density.validFrameCount >= 5 && density.bgRatio < 0.92 && density.rgRatio >= 0.85 {
                return .cinestill800T
            }
        }

        return .standard
    }
}
