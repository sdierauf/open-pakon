import Foundation

public enum FrontierUnderOverLevel: String, Codable, CaseIterable, Sendable, Hashable {
    case off
    case weak
    case normal
    case strong

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .weak: return "Weak"
        case .normal: return "Normal"
        case .strong: return "Strong"
        }
    }

    public var level: UInt8 {
        switch self {
        case .off: return 0
        case .weak: return 1
        case .normal: return 2
        case .strong: return 3
        }
    }
}

public enum FrontierLook: String, Codable, CaseIterable, Sendable, Hashable {
    case standard
    case soft
    case hard
    case portrait
    case vivid
    case highKey
    case lowKey

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .soft: return "Soft"
        case .hard: return "Hard"
        case .portrait: return "Portrait"
        case .vivid: return "Vivid"
        case .highKey: return "High-Key"
        case .lowKey: return "Low-Key"
        }
    }

    public var about: String {
        switch self {
        case .standard: return "Default Fuji Frontier C-41 rendering."
        case .soft: return "Gentler shadow, midtone, and highlight slopes via Fuji Pro-DI gradation."
        case .hard: return "Steeper Pro-DI S-curve contrast across shadows, midtones, and highlights."
        case .portrait: return "Softer highlights, smooth skin-friendly midtone slope, and gentle highlight protection."
        case .vivid: return "Punchy Frontier pop with richer chroma, deeper shadows, and crisp midtones."
        case .highKey: return "Open lifted shadows, bright airy midtones, and gentle highlight roll-off."
        case .lowKey: return "Deeper shadows, richer blacks, and restrained highlights."
        }
    }

    /// Baked Fuji Pro-DI gradation slopes `(ps, pm, ph)` in Frontier slope units (`-10...10`,
    /// where `1.0` corresponds to `10` internal `Adjust` units). Single source of truth shared
    /// by `FrontierControls` rendering and `FrontierAutoGradeEngine` headroom clamping.
    public var proDISlopes: (shadow: Double, midtone: Double, highlight: Double) {
        switch self {
        case .standard: return (0.0, 0.0, 0.0)
        case .soft:     return (-2.0, -2.0, -2.5)
        case .hard:     return (2.5, 2.5, 2.0)
        case .portrait: return (-0.5, -1.5, -3.0)
        case .vivid:    return (2.0, 2.0, 1.0)
        case .highKey:  return (-2.0, -1.0, -2.5)
        case .lowKey:   return (2.5, 1.5, -1.5)
        }
    }
}

public enum FrontierFilmChannel: String, Codable, CaseIterable, Sendable, Hashable {
    case auto
    case standard
    case opticolorNC200
    case ektar100
    case lomo800
    case cinestill800T

    public var isConcrete: Bool {
        self != .auto
    }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .standard: return "Standard C-41"
        case .opticolorNC200: return "Opticolor / Wolfen NC200"
        case .ektar100: return "Kodak Ektar 100"
        case .lomo800: return "Kodak / Lomo 800"
        case .cinestill800T: return "CineStill 800T"
        }
    }

    public var shortName: String {
        switch self {
        case .auto: return "Auto"
        case .standard: return "Standard C-41"
        case .opticolorNC200: return "Opticolor NC200"
        case .ektar100: return "Ektar 100"
        case .lomo800: return "Lomo 800"
        case .cinestill800T: return "CineStill 800T"
        }
    }

    public var about: String {
        switch self {
        case .auto:
            return "Automatically selects the film channel from DX barcode, film leader base density, and roll density span."
        case .standard:
            return "Default Fuji Frontier calibration for standard Kodak and Fuji C-41 emulsions (UltraMax, Gold, Portra, Superia)."
        case .opticolorNC200:
            return "Restores cyan-dye red contrast and corrects rusty reds and warm-brown shadow lift on ORWO / InovisCoat Wolfen NC200."
        case .ektar100:
            return "Balances Kodak Ektar 100's thinner pink mask and vivid dye couplers for cleaner neutrals and shadows."
        case .lomo800:
            return "Refines Kodak 800 / Lomography Color Negative 800 red contrast and shadow balance."
        case .cinestill800T:
            return "Balances CineStill 800T / Vision3 500T tungsten dye response for cleaner neutrals and darks."
        }
    }
}

public struct FrontierRollSettings: Codable, Equatable, Hashable, Sendable {
    public var faceDetector: Bool
    public var underExposure: FrontierUnderOverLevel
    public var overExposure: FrontierUnderOverLevel
    public var look: FrontierLook
    public var filmChannel: FrontierFilmChannel

    public init(
        faceDetector: Bool = true,
        underExposure: FrontierUnderOverLevel = .normal,
        overExposure: FrontierUnderOverLevel = .normal,
        look: FrontierLook = .standard,
        filmChannel: FrontierFilmChannel = .auto
    ) {
        self.faceDetector = faceDetector
        self.underExposure = underExposure
        self.overExposure = overExposure
        self.look = look
        self.filmChannel = filmChannel
    }

    /// Returns `true` when transitioning from `self` to `other` alters front-end roll
    /// analysis state (`matrix`, `fit`, `posts`, `lats`, `faceRoll`, `uoComp`) and requires
    /// rebuilding the `FrontierRoll` instance.
    public func requiresRollRebuild(comparedTo other: FrontierRollSettings) -> Bool {
        filmChannel != other.filmChannel
    }

    /// Convenience initializer applying one shared recovery level to both under- and over-exposure.
    public init(
        faceDetector: Bool = true,
        underOver: FrontierUnderOverLevel,
        look: FrontierLook = .standard,
        filmChannel: FrontierFilmChannel = .auto
    ) {
        self.init(
            faceDetector: faceDetector,
            underExposure: underOver,
            overExposure: underOver,
            look: look,
            filmChannel: filmChannel
        )
    }

    private enum CodingKeys: String, CodingKey {
        case faceDetector
        case underExposure
        case overExposure
        case underOver
        case look
        case filmChannel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.faceDetector = (try? c.decodeIfPresent(Bool.self, forKey: .faceDetector)) ?? true
        let legacy = (try? c.decodeIfPresent(String.self, forKey: .underOver)).flatMap(FrontierUnderOverLevel.init(rawValue:))
        self.underExposure = (try? c.decodeIfPresent(String.self, forKey: .underExposure)).flatMap(FrontierUnderOverLevel.init(rawValue:)) ?? legacy ?? .normal
        self.overExposure = (try? c.decodeIfPresent(String.self, forKey: .overExposure)).flatMap(FrontierUnderOverLevel.init(rawValue:)) ?? legacy ?? .normal
        self.look = (try? c.decodeIfPresent(String.self, forKey: .look)).flatMap(FrontierLook.init(rawValue:)) ?? .standard
        self.filmChannel = (try? c.decodeIfPresent(String.self, forKey: .filmChannel)).flatMap(FrontierFilmChannel.init(rawValue:)) ?? .auto
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(faceDetector, forKey: .faceDetector)
        try c.encode(underExposure, forKey: .underExposure)
        try c.encode(overExposure, forKey: .overExposure)
        try c.encode(look, forKey: .look)
        try c.encode(filmChannel, forKey: .filmChannel)
    }
}

public enum Tone: String, Codable, Hashable, Sendable, CaseIterable {
    case none
    case warm
    case cold
    case sepia

    public var profileFilename: String? {
        switch self {
        case .none: return nil
        case .warm: return "warm_bw_ld0_1_4-5.pf"
        case .cold: return "cold_bw.pf"
        case .sepia: return "sepia_ld0_9_22.pf"
        }
    }
}

public struct ZoneAdjust: Equatable, Sendable {
    public var lights: Float
    public var darks: Float
    public var whites: Float
    public var blacks: Float
    public var hi0: Float
    public var hi1: Float
    public var hi2: Float
    public var sh0: Float
    public var sh1: Float
    public var sh2: Float

    public static let zero = ZoneAdjust()

    public init(
        lights: Float = 0,
        darks: Float = 0,
        whites: Float = 0,
        blacks: Float = 0,
        hi0: Float = 0,
        hi1: Float = 0,
        hi2: Float = 0,
        sh0: Float = 0,
        sh1: Float = 0,
        sh2: Float = 0
    ) {
        self.lights = lights
        self.darks = darks
        self.whites = whites
        self.blacks = blacks
        self.hi0 = hi0
        self.hi1 = hi1
        self.hi2 = hi2
        self.sh0 = sh0
        self.sh1 = sh1
        self.sh2 = sh2
    }

    public var hasColor: Bool {
        hi0 != 0 || hi1 != 0 || hi2 != 0 || sh0 != 0 || sh1 != 0 || sh2 != 0
    }

    public var isActive: Bool {
        lights != 0 || darks != 0 || whites != 0 || blacks != 0 || hasColor
    }
}

public struct Adjust: Codable, Hashable, Sendable {
    public static let saturationRange: ClosedRange<Int32> = -10...10
    public static let frontierSaturationRange: ClosedRange<Int32> = -10...10
    public static let frontierHyperToneRange: ClosedRange<Int32> = -50...50
    public static let frontierSlopeRange: ClosedRange<Int32> = -100...100

    public var red: Int32
    public var green: Int32
    public var blue: Int32
    public var brightness: Int32
    public var contrast: Int32
    public var sharpness: Int32
    public var clahe: Int32
    public var saturation: Int32
    public var tone: Tone
    public var lights: Int32
    public var darks: Int32
    public var whites: Int32
    public var blacks: Int32
    public var highlightRed: Int32
    public var highlightGreen: Int32
    public var highlightBlue: Int32
    public var shadowRed: Int32
    public var shadowGreen: Int32
    public var shadowBlue: Int32
    public var shadowToe: ShadowToe?
    public var frontierHighlights: Int32
    public var frontierShadows: Int32
    public var frontierShadowSlope: Int32
    public var frontierMidtoneSlope: Int32
    public var frontierHighlightSlope: Int32

    public init(
        red: Int32 = 0,
        green: Int32 = 0,
        blue: Int32 = 0,
        brightness: Int32 = 0,
        contrast: Int32 = 0,
        sharpness: Int32 = 0,
        clahe: Int32 = 0,
        saturation: Int32 = 0,
        tone: Tone = .none,
        lights: Int32 = 0,
        darks: Int32 = 0,
        whites: Int32 = 0,
        blacks: Int32 = 0,
        highlightRed: Int32 = 0,
        highlightGreen: Int32 = 0,
        highlightBlue: Int32 = 0,
        shadowRed: Int32 = 0,
        shadowGreen: Int32 = 0,
        shadowBlue: Int32 = 0,
        shadowToe: ShadowToe? = nil,
        frontierHighlights: Int32 = 0,
        frontierShadows: Int32 = 0,
        frontierShadowSlope: Int32 = 0,
        frontierMidtoneSlope: Int32 = 0,
        frontierHighlightSlope: Int32 = 0
    ) {
        self.red = red
        self.green = green
        self.blue = blue
        self.brightness = brightness
        self.contrast = contrast
        self.sharpness = sharpness
        self.clahe = clahe
        self.saturation = saturation
        self.tone = tone
        self.lights = lights
        self.darks = darks
        self.whites = whites
        self.blacks = blacks
        self.highlightRed = highlightRed
        self.highlightGreen = highlightGreen
        self.highlightBlue = highlightBlue
        self.shadowRed = shadowRed
        self.shadowGreen = shadowGreen
        self.shadowBlue = shadowBlue
        self.shadowToe = shadowToe
        self.frontierHighlights = frontierHighlights
        self.frontierShadows = frontierShadows
        self.frontierShadowSlope = frontierShadowSlope
        self.frontierMidtoneSlope = frontierMidtoneSlope
        self.frontierHighlightSlope = frontierHighlightSlope
    }

    private enum CodingKeys: String, CodingKey {
        case red, green, blue, brightness, contrast, sharpness, clahe, saturation, tone
        case lights, darks, whites, blacks
        case highlightRed, highlightGreen, highlightBlue
        case shadowRed, shadowGreen, shadowBlue
        case shadowToe
        case frontierHighlights, frontierShadows
        case frontierShadowSlope, frontierMidtoneSlope, frontierHighlightSlope
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.red = (try? c.decodeIfPresent(Int32.self, forKey: .red)) ?? 0
        self.green = (try? c.decodeIfPresent(Int32.self, forKey: .green)) ?? 0
        self.blue = (try? c.decodeIfPresent(Int32.self, forKey: .blue)) ?? 0
        self.brightness = (try? c.decodeIfPresent(Int32.self, forKey: .brightness)) ?? 0
        self.contrast = (try? c.decodeIfPresent(Int32.self, forKey: .contrast)) ?? 0
        self.sharpness = (try? c.decodeIfPresent(Int32.self, forKey: .sharpness)) ?? 0
        self.clahe = (try? c.decodeIfPresent(Int32.self, forKey: .clahe)) ?? 0
        self.saturation = (try? c.decodeIfPresent(Int32.self, forKey: .saturation)) ?? 0
        self.tone = (try? c.decodeIfPresent(String.self, forKey: .tone)).flatMap(Tone.init(rawValue:)) ?? .none
        self.lights = (try? c.decodeIfPresent(Int32.self, forKey: .lights)) ?? 0
        self.darks = (try? c.decodeIfPresent(Int32.self, forKey: .darks)) ?? 0
        self.whites = (try? c.decodeIfPresent(Int32.self, forKey: .whites)) ?? 0
        self.blacks = (try? c.decodeIfPresent(Int32.self, forKey: .blacks)) ?? 0
        self.highlightRed = (try? c.decodeIfPresent(Int32.self, forKey: .highlightRed)) ?? 0
        self.highlightGreen = (try? c.decodeIfPresent(Int32.self, forKey: .highlightGreen)) ?? 0
        self.highlightBlue = (try? c.decodeIfPresent(Int32.self, forKey: .highlightBlue)) ?? 0
        self.shadowRed = (try? c.decodeIfPresent(Int32.self, forKey: .shadowRed)) ?? 0
        self.shadowGreen = (try? c.decodeIfPresent(Int32.self, forKey: .shadowGreen)) ?? 0
        self.shadowBlue = (try? c.decodeIfPresent(Int32.self, forKey: .shadowBlue)) ?? 0
        self.shadowToe = try? c.decodeIfPresent(ShadowToe.self, forKey: .shadowToe)
        self.frontierHighlights = (try? c.decodeIfPresent(Int32.self, forKey: .frontierHighlights)) ?? 0
        self.frontierShadows = (try? c.decodeIfPresent(Int32.self, forKey: .frontierShadows)) ?? 0
        self.frontierShadowSlope = (try? c.decodeIfPresent(Int32.self, forKey: .frontierShadowSlope)) ?? 0
        self.frontierMidtoneSlope = (try? c.decodeIfPresent(Int32.self, forKey: .frontierMidtoneSlope)) ?? 0
        self.frontierHighlightSlope = (try? c.decodeIfPresent(Int32.self, forKey: .frontierHighlightSlope)) ?? 0
    }

    public var cleaned: Adjust? {
        func c(_ v: Int32) -> Int32 { min(max(v, -1000), 1000) }
        func ht(_ v: Int32) -> Int32 { min(max(v, Self.frontierHyperToneRange.lowerBound), Self.frontierHyperToneRange.upperBound) }
        func sl(_ v: Int32) -> Int32 { min(max(v, Self.frontierSlopeRange.lowerBound), Self.frontierSlopeRange.upperBound) }
        let a = Adjust(
            red: c(red),
            green: c(green),
            blue: c(blue),
            brightness: c(brightness),
            contrast: c(contrast),
            sharpness: c(sharpness),
            clahe: min(max(clahe, 0), 100),
            saturation: min(max(saturation, Self.saturationRange.lowerBound), Self.saturationRange.upperBound),
            tone: tone,
            lights: c(lights),
            darks: c(darks),
            whites: c(whites),
            blacks: c(blacks),
            highlightRed: c(highlightRed),
            highlightGreen: c(highlightGreen),
            highlightBlue: c(highlightBlue),
            shadowRed: c(shadowRed),
            shadowGreen: c(shadowGreen),
            shadowBlue: c(shadowBlue),
            shadowToe: shadowToe.flatMap { toe in
                let cleaned = ShadowToe(
                    floor: min(max(toe.floor, 0), 255),
                    ceiling: min(max(toe.ceiling, 0), 255),
                    lift: min(max(toe.lift, 0), 255)
                )
                return cleaned.lift > 0 && cleaned.ceiling > cleaned.floor ? cleaned : nil
            },
            frontierHighlights: ht(frontierHighlights),
            frontierShadows: ht(frontierShadows),
            frontierShadowSlope: sl(frontierShadowSlope),
            frontierMidtoneSlope: sl(frontierMidtoneSlope),
            frontierHighlightSlope: sl(frontierHighlightSlope)
        )
        return a == Adjust() ? nil : a
    }

    public var contrastSlope: Float {
        contrast != 0 ? Float(1000.0 + Double(contrast) / 2.0) : 0.0
    }

    public var offsets: (Float, Float, Float) {
        let k: Float = 4096.0 / 4000.0
        return (
            Float(red + brightness) * k,
            Float(green + brightness) * k,
            Float(blue + brightness) * k
        )
    }

    public var zoneAdjust: ZoneAdjust {
        let kTone: Float = 0.72
        let kCol: Float = 4096.0 / 4000.0
        return ZoneAdjust(
            lights: lights >= 0 ? min(Float(lights) * 0.72, 480.0) : max(Float(lights) * 1.60, -800.0),
            darks: min(max(Float(darks) * kTone, -480.0), 480.0),
            whites: whites >= 0 ? min(Float(whites) * 0.95, 550.0) : max(Float(whites) * 1.40, -850.0),
            blacks: blacks >= 0 ? min(Float(blacks) * 0.65, 360.0) : max(Float(blacks) * 0.90, -520.0),
            hi0: Float(highlightRed) * kCol,
            hi1: Float(highlightGreen) * kCol,
            hi2: Float(highlightBlue) * kCol,
            sh0: Float(shadowRed) * kCol,
            sh1: Float(shadowGreen) * kCol,
            sh2: Float(shadowBlue) * kCol
        )
    }

    public var sharpAmount: Float {
        sharpness != 0 ? Float(Double(sharpness) * 0.01) : 0.0
    }

    public var claheStrength: Float {
        clahe > 0 ? min(max(Float(Double(clahe) * 0.01), 0.0), 1.0) : 0.0
    }

    public func sanitized(for engine: ColorEngineKind) -> Adjust {
        var copy = self
        engine.profile.sanitize(&copy)
        return copy
    }
}
