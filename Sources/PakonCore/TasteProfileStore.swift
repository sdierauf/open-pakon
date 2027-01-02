import Foundation
import Synchronization
import PakonFoundation
import PakonImageCore
import PakonImageContracts
import PakonCoreBase

/// Thread-safe JSON-backed Personal Lab Tech store persisted at `AppPaths.appSupportDir/taste_profile.json`.
///
/// Learns per-stock and global user tweak priors via outlier-clipped exponential moving average (EMA)
/// across all 19 Auto Grade controls, including `whites`, `blacks`, and Frontier Pro-DI slopes.
public final class TasteProfileStore: Sendable {
    public struct TasteVector: Codable, Equatable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double
        public var brightness: Double
        public var contrast: Double
        public var saturation: Double
        public var lights: Double
        public var darks: Double
        public var whites: Double
        public var blacks: Double
        public var highlightRed: Double
        public var highlightGreen: Double
        public var highlightBlue: Double
        public var shadowRed: Double
        public var shadowGreen: Double
        public var shadowBlue: Double
        public var frontierShadowSlope: Double
        public var frontierMidtoneSlope: Double
        public var frontierHighlightSlope: Double

        public static let zero = TasteVector()

        struct TasteAxis: Sendable {
            let vectorKeyPath: WritableKeyPath<TasteVector, Double> & Sendable
            let codingKey: CodingKeys
            let autoGradeKeyPath: WritableKeyPath<AutoGrade.Result, Int32> & Sendable
            let adjustKeyPath: WritableKeyPath<Adjust, Int32> & Sendable
            let biasKeyPath: WritableKeyPath<AutoGrade.TasteBias, Double> & Sendable
            let feedbackLimit: Double
            let biasCap: Double
        }

        enum CodingKeys: String, CodingKey, Sendable {
            case red, green, blue
            case brightness, contrast, saturation
            case lights, darks, whites, blacks
            case highlightRed, highlightGreen, highlightBlue
            case shadowRed, shadowGreen, shadowBlue
            case frontierShadowSlope, frontierMidtoneSlope, frontierHighlightSlope
        }

        static let axes: [TasteAxis] = [
            TasteAxis(vectorKeyPath: \.red, codingKey: .red, autoGradeKeyPath: \.red, adjustKeyPath: \.red, biasKeyPath: \.redOffset, feedbackLimit: FeedbackLimits.rgb, biasCap: BiasCaps.rgb),
            TasteAxis(vectorKeyPath: \.green, codingKey: .green, autoGradeKeyPath: \.green, adjustKeyPath: \.green, biasKeyPath: \.greenOffset, feedbackLimit: FeedbackLimits.rgb, biasCap: BiasCaps.rgb),
            TasteAxis(vectorKeyPath: \.blue, codingKey: .blue, autoGradeKeyPath: \.blue, adjustKeyPath: \.blue, biasKeyPath: \.blueOffset, feedbackLimit: FeedbackLimits.rgb, biasCap: BiasCaps.rgb),
            TasteAxis(vectorKeyPath: \.brightness, codingKey: .brightness, autoGradeKeyPath: \.brightness, adjustKeyPath: \.brightness, biasKeyPath: \.brightnessOffset, feedbackLimit: FeedbackLimits.brightness, biasCap: BiasCaps.brightness),
            TasteAxis(vectorKeyPath: \.contrast, codingKey: .contrast, autoGradeKeyPath: \.contrast, adjustKeyPath: \.contrast, biasKeyPath: \.contrastOffset, feedbackLimit: FeedbackLimits.contrast, biasCap: BiasCaps.contrast),
            TasteAxis(vectorKeyPath: \.saturation, codingKey: .saturation, autoGradeKeyPath: \.saturation, adjustKeyPath: \.saturation, biasKeyPath: \.saturationOffset, feedbackLimit: FeedbackLimits.saturation, biasCap: BiasCaps.saturation),
            TasteAxis(vectorKeyPath: \.lights, codingKey: .lights, autoGradeKeyPath: \.lights, adjustKeyPath: \.lights, biasKeyPath: \.lightsOffset, feedbackLimit: FeedbackLimits.zoneTone, biasCap: BiasCaps.zoneTone),
            TasteAxis(vectorKeyPath: \.darks, codingKey: .darks, autoGradeKeyPath: \.darks, adjustKeyPath: \.darks, biasKeyPath: \.darksOffset, feedbackLimit: FeedbackLimits.zoneTone, biasCap: BiasCaps.zoneTone),
            TasteAxis(vectorKeyPath: \.whites, codingKey: .whites, autoGradeKeyPath: \.whites, adjustKeyPath: \.whites, biasKeyPath: \.whitesOffset, feedbackLimit: FeedbackLimits.zoneTone, biasCap: BiasCaps.zoneTone),
            TasteAxis(vectorKeyPath: \.blacks, codingKey: .blacks, autoGradeKeyPath: \.blacks, adjustKeyPath: \.blacks, biasKeyPath: \.blacksOffset, feedbackLimit: FeedbackLimits.zoneTone, biasCap: BiasCaps.zoneTone),
            TasteAxis(vectorKeyPath: \.highlightRed, codingKey: .highlightRed, autoGradeKeyPath: \.highlightRed, adjustKeyPath: \.highlightRed, biasKeyPath: \.highlightRedOffset, feedbackLimit: FeedbackLimits.crossoverRGB, biasCap: BiasCaps.crossoverRGB),
            TasteAxis(vectorKeyPath: \.highlightGreen, codingKey: .highlightGreen, autoGradeKeyPath: \.highlightGreen, adjustKeyPath: \.highlightGreen, biasKeyPath: \.highlightGreenOffset, feedbackLimit: FeedbackLimits.crossoverRGB, biasCap: BiasCaps.crossoverRGB),
            TasteAxis(vectorKeyPath: \.highlightBlue, codingKey: .highlightBlue, autoGradeKeyPath: \.highlightBlue, adjustKeyPath: \.highlightBlue, biasKeyPath: \.highlightBlueOffset, feedbackLimit: FeedbackLimits.crossoverRGB, biasCap: BiasCaps.crossoverRGB),
            TasteAxis(vectorKeyPath: \.shadowRed, codingKey: .shadowRed, autoGradeKeyPath: \.shadowRed, adjustKeyPath: \.shadowRed, biasKeyPath: \.shadowRedOffset, feedbackLimit: FeedbackLimits.crossoverRGB, biasCap: BiasCaps.crossoverRGB),
            TasteAxis(vectorKeyPath: \.shadowGreen, codingKey: .shadowGreen, autoGradeKeyPath: \.shadowGreen, adjustKeyPath: \.shadowGreen, biasKeyPath: \.shadowGreenOffset, feedbackLimit: FeedbackLimits.crossoverRGB, biasCap: BiasCaps.crossoverRGB),
            TasteAxis(vectorKeyPath: \.shadowBlue, codingKey: .shadowBlue, autoGradeKeyPath: \.shadowBlue, adjustKeyPath: \.shadowBlue, biasKeyPath: \.shadowBlueOffset, feedbackLimit: FeedbackLimits.crossoverRGB, biasCap: BiasCaps.crossoverRGB),
            TasteAxis(vectorKeyPath: \.frontierShadowSlope, codingKey: .frontierShadowSlope, autoGradeKeyPath: \.frontierShadowSlope, adjustKeyPath: \.frontierShadowSlope, biasKeyPath: \.frontierShadowSlopeOffset, feedbackLimit: FeedbackLimits.frontierSlope, biasCap: BiasCaps.frontierSlope),
            TasteAxis(vectorKeyPath: \.frontierMidtoneSlope, codingKey: .frontierMidtoneSlope, autoGradeKeyPath: \.frontierMidtoneSlope, adjustKeyPath: \.frontierMidtoneSlope, biasKeyPath: \.frontierMidtoneSlopeOffset, feedbackLimit: FeedbackLimits.frontierSlope, biasCap: BiasCaps.frontierSlope),
            TasteAxis(vectorKeyPath: \.frontierHighlightSlope, codingKey: .frontierHighlightSlope, autoGradeKeyPath: \.frontierHighlightSlope, adjustKeyPath: \.frontierHighlightSlope, biasKeyPath: \.frontierHighlightSlopeOffset, feedbackLimit: FeedbackLimits.frontierSlope, biasCap: BiasCaps.frontierSlope),
        ]

        public init(
            red: Double = 0,
            green: Double = 0,
            blue: Double = 0,
            brightness: Double = 0,
            contrast: Double = 0,
            saturation: Double = 0,
            lights: Double = 0,
            darks: Double = 0,
            whites: Double = 0,
            blacks: Double = 0,
            highlightRed: Double = 0,
            highlightGreen: Double = 0,
            highlightBlue: Double = 0,
            shadowRed: Double = 0,
            shadowGreen: Double = 0,
            shadowBlue: Double = 0,
            frontierShadowSlope: Double = 0,
            frontierMidtoneSlope: Double = 0,
            frontierHighlightSlope: Double = 0
        ) {
            self.red = red
            self.green = green
            self.blue = blue
            self.brightness = brightness
            self.contrast = contrast
            self.saturation = saturation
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
            self.frontierShadowSlope = frontierShadowSlope
            self.frontierMidtoneSlope = frontierMidtoneSlope
            self.frontierHighlightSlope = frontierHighlightSlope
        }

        public init(from decoder: Decoder) throws {
            self = .zero
            let c = try decoder.container(keyedBy: CodingKeys.self)
            for axis in Self.axes {
                self[keyPath: axis.vectorKeyPath] = try c.decodeIfPresent(Double.self, forKey: axis.codingKey) ?? 0
            }
        }

        static func clippedDelta(autoGrade: AutoGrade.Result, finalAdjust: Adjust) -> TasteVector {
            var out = TasteVector.zero
            for axis in axes {
                let delta = Double(finalAdjust[keyPath: axis.adjustKeyPath] - autoGrade[keyPath: axis.autoGradeKeyPath])
                out[keyPath: axis.vectorKeyPath] = clip(delta, maxAbs: axis.feedbackLimit)
            }
            return out
        }

        func updatingEMA(with sample: TasteVector, alpha: Double) -> TasteVector {
            let a = min(max(alpha, 0.0), 1.0)
            let inv = 1.0 - a
            var out = TasteVector.zero
            for axis in Self.axes {
                let kp = axis.vectorKeyPath
                out[keyPath: kp] = inv * self[keyPath: kp] + a * sample[keyPath: kp]
            }
            return out
        }

        func blended(with other: TasteVector, selfWeight: Double, scale: Double) -> TasteVector {
            let w = min(max(selfWeight, 0.0), 1.0)
            let ow = 1.0 - w
            var out = TasteVector.zero
            for axis in Self.axes {
                let kp = axis.vectorKeyPath
                out[keyPath: kp] = (w * self[keyPath: kp] + ow * other[keyPath: kp]) * scale
            }
            return out
        }

        func scaled(by scale: Double) -> TasteVector {
            var out = TasteVector.zero
            for axis in Self.axes {
                let kp = axis.vectorKeyPath
                out[keyPath: kp] = self[keyPath: kp] * scale
            }
            return out
        }

        func toCappedTasteBias() -> AutoGrade.TasteBias {
            var bias = AutoGrade.TasteBias.zero
            for axis in Self.axes {
                bias[keyPath: axis.biasKeyPath] = Self.clip(self[keyPath: axis.vectorKeyPath], maxAbs: axis.biasCap)
            }
            return bias
        }

        private static func clip(_ v: Double, maxAbs: Double) -> Double {
            guard v.isFinite else { return 0 }
            return min(max(v, -maxAbs), maxAbs)
        }
    }

    public struct StockTasteRecord: Codable, Equatable, Sendable {
        public var stockKey: String
        public var displayName: String
        public var sampleCount: Int
        public var vector: TasteVector
        public var updatedAt: Date

        public init(
            stockKey: String,
            displayName: String,
            sampleCount: Int = 0,
            vector: TasteVector = .zero,
            updatedAt: Date = Date()
        ) {
            self.stockKey = stockKey
            self.displayName = displayName
            self.sampleCount = sampleCount
            self.vector = vector
            self.updatedAt = updatedAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let key = try c.decodeIfPresent(String.self, forKey: .stockKey) ?? "unknown"
            self.stockKey = key
            self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? key
            self.sampleCount = try c.decodeIfPresent(Int.self, forKey: .sampleCount) ?? 0
            self.vector = try c.decodeIfPresent(TasteVector.self, forKey: .vector) ?? .zero
            self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        }
    }

    public struct ProfileDocument: Codable, Equatable, Sendable {
        public var version: Int
        public var globalSampleCount: Int
        public var global: TasteVector
        public var stocks: [String: StockTasteRecord]
        public var updatedAt: Date

        public static let currentVersion = 1

        public init(
            version: Int = ProfileDocument.currentVersion,
            globalSampleCount: Int = 0,
            global: TasteVector = .zero,
            stocks: [String: StockTasteRecord] = [:],
            updatedAt: Date = Date()
        ) {
            self.version = version
            self.globalSampleCount = globalSampleCount
            self.global = global
            self.stocks = stocks
            self.updatedAt = updatedAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
            self.globalSampleCount = try c.decodeIfPresent(Int.self, forKey: .globalSampleCount) ?? 0
            self.global = try c.decodeIfPresent(TasteVector.self, forKey: .global) ?? .zero
            self.stocks = try c.decodeIfPresent([String: StockTasteRecord].self, forKey: .stocks) ?? [:]
            self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        }
    }

    private enum FeedbackLimits {
        static let rgb: Double = 120.0
        static let brightness: Double = 140.0
        static let contrast: Double = 140.0
        static let saturation: Double = 2.0
        static let zoneTone: Double = 160.0
        static let crossoverRGB: Double = 120.0
        static let frontierSlope: Double = 40.0
    }

    private enum BiasCaps {
        static let rgb: Double = 60.0
        static let brightness: Double = 60.0
        static let contrast: Double = 60.0
        static let saturation: Double = 1.0
        static let zoneTone: Double = 60.0
        static let crossoverRGB: Double = 40.0
        static let frontierSlope: Double = 20.0
    }

    private struct StoreState {
        var document = ProfileDocument()
        var hasLoaded = false
    }

    public static let defaultEMAAlpha: Double = 0.22
    public static let filename = "taste_profile.json"

    public let fileURL: URL
    private let emaAlpha: Double
    private let fm: Mutex<FileManager>
    private let state = Mutex(StoreState())

    public convenience init(paths: AppPaths = .live(), fileManager: sending FileManager = FileManager()) {
        self.init(
            fileURL: paths.appSupportDir.appendingPathComponent(Self.filename),
            emaAlpha: Self.defaultEMAAlpha,
            fileManager: fileManager
        )
    }

    public init(fileURL: URL, emaAlpha: Double = defaultEMAAlpha, fileManager: sending FileManager = FileManager()) {
        self.fileURL = fileURL
        self.emaAlpha = min(max(emaAlpha, 0.05), 1.0)
        self.fm = Mutex(fileManager)
        loadAsync()
    }

    /// Asynchronously warms the profile from disk on the internal serial I/O queue.
    public func loadAsync() {
        let alreadyLoaded = state.withLock { $0.hasLoaded }
        guard !alreadyLoaded else { return }
        ioQueue.async { [weak self] in
            self?.loadIfNeededOnQueue()
        }
    }

    /// Canonicalizes DX film names / film kinds into stable storage keys.
    public static func normalizeStockKey(_ raw: String?) -> String {
        guard let raw else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return "" }
        var out = ""
        var prevSep = false
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                prevSep = false
            } else if !prevSep && !out.isEmpty {
                out.append("_")
                prevSep = true
            }
        }
        while out.hasSuffix("_") {
            out.removeLast()
        }
        return out
    }

    /// Resolves a normalized `(key, displayName)` pair preferring a non-empty DX override/name over film kind.
    public static func resolveStockIdentity(dxName: String?, filmKind: String) -> (key: String, displayName: String) {
        let trimmedDX = dxName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedDX.isEmpty {
            let key = normalizeStockKey(trimmedDX)
            if !key.isEmpty {
                return (key: key, displayName: trimmedDX)
            }
        }
        let fallbackName = filmKind.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let fallbackKey = normalizeStockKey(filmKind)
        return (
            key: fallbackKey.isEmpty ? "unknown" : fallbackKey,
            displayName: fallbackName.isEmpty ? "Unknown" : fallbackName
        )
    }

    /// Reloads the profile from disk (useful when another instance or migration updated the file).
    public func reload() {
        let loaded = Self.loadFromDisk(url: fileURL)
        state.withLock { st in
            st.document = loaded
            st.hasLoaded = true
        }
    }

    /// Returns `true` iff `finalAdjust` differs from `autoGrade` on at least one learnable taste axis.
    /// Guarantees exact parity with `TasteVector.axes` so tweaks to unlearned controls (e.g., manual
    /// Hyper-Tone) never record zero-delta samples that decay real priors toward zero.
    public static func hasLearnableDelta(autoGrade: AutoGrade.Result, finalAdjust: Adjust) -> Bool {
        TasteVector.axes.contains { axis in
            finalAdjust[keyPath: axis.adjustKeyPath] != autoGrade[keyPath: axis.autoGradeKeyPath]
        }
    }

    /// Records a user's adjustment relative to the Auto Grade baseline for both global and stock-specific EMA priors.
    public func recordFeedback(
        stockKey: String,
        displayName: String,
        autoGrade: AutoGrade.Result,
        finalAdjust: Adjust
    ) {
        recordFeedbackBatch([(stockKey: stockKey, displayName: displayName, autoGrade: autoGrade, finalAdjust: finalAdjust)])
    }

    /// Records a batch of user feedback entries with a single lock acquisition and single async disk write.
    public func recordFeedbackBatch(_ entries: [(stockKey: String, displayName: String, autoGrade: AutoGrade.Result, finalAdjust: Adjust)]) {
        guard !entries.isEmpty else { return }
        ensureLoaded()
        let now = Date()
        let snapshot: ProfileDocument = state.withLock { st in
            for entry in entries {
                let normKey = Self.normalizeStockKey(entry.stockKey)
                let effectiveKey = normKey.isEmpty ? "unknown" : normKey
                let trimmedDisplay = entry.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveDisplay = trimmedDisplay.isEmpty ? effectiveKey : trimmedDisplay
                let sample = TasteVector.clippedDelta(autoGrade: entry.autoGrade, finalAdjust: entry.finalAdjust)

                let nextGlobalCount = st.document.globalSampleCount + 1
                let globalRate = adaptiveAlpha(sampleCount: nextGlobalCount)
                st.document.global = st.document.global.updatingEMA(with: sample, alpha: globalRate)
                st.document.globalSampleCount = nextGlobalCount

                var stockRecord = st.document.stocks[effectiveKey] ?? StockTasteRecord(
                    stockKey: effectiveKey,
                    displayName: effectiveDisplay,
                    sampleCount: 0,
                    vector: .zero,
                    updatedAt: now
                )
                let nextStockCount = stockRecord.sampleCount + 1
                let stockRate = adaptiveAlpha(sampleCount: nextStockCount)
                stockRecord.vector = stockRecord.vector.updatingEMA(with: sample, alpha: stockRate)
                stockRecord.sampleCount = nextStockCount
                stockRecord.displayName = effectiveDisplay
                stockRecord.updatedAt = now
                st.document.stocks[effectiveKey] = stockRecord
            }
            st.document.updatedAt = now
            return st.document
        }

        schedulePersist(snapshot)
    }

    /// Drains any pending asynchronous disk persistence (useful for tests and quit).
    public func flushPersistence() {
        ioQueue.sync {}
    }

    /// Returns a safely capped `TasteBias` blending global and stock-specific priors scaled by sample confidence.
    public func tasteBias(for stockKey: String?) -> AutoGrade.TasteBias {
        ensureLoaded()
        return state.withLock { st in
            guard st.document.globalSampleCount > 0 else { return .zero }

            let globalConf = min(1.0, Double(st.document.globalSampleCount) / 8.0)
            let normKey = Self.normalizeStockKey(stockKey)
            if !normKey.isEmpty, let stock = st.document.stocks[normKey], stock.sampleCount > 0 {
                let stockConf = min(1.0, Double(stock.sampleCount) / 5.0)
                let stockWeight = min(0.85, Double(stock.sampleCount) / (Double(stock.sampleCount) + 2.0))
                let confidence = max(stockConf, globalConf * 0.65)
                return stock.vector
                    .blended(with: st.document.global, selfWeight: stockWeight, scale: confidence)
                    .toCappedTasteBias()
            }

            return st.document.global.scaled(by: globalConf).toCappedTasteBias()
        }
    }

    public func summary() -> AutoGrade.TasteProfileSummary {
        ensureLoaded()
        return state.withLock { st in
            guard st.document.globalSampleCount > 0 else {
                return .empty
            }

            let stockSummaries = st.document.stocks.values
                .sorted { lhs, rhs in
                    if lhs.sampleCount != rhs.sampleCount {
                        return lhs.sampleCount > rhs.sampleCount
                    }
                    return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
                }
                .map { rec in
                    AutoGrade.LearnedStockTasteSummary(
                        stockKey: rec.stockKey,
                        displayName: rec.displayName,
                        sampleCount: rec.sampleCount,
                        redDelta: rec.vector.red,
                        greenDelta: rec.vector.green,
                        blueDelta: rec.vector.blue,
                        brightnessDelta: rec.vector.brightness,
                        contrastDelta: rec.vector.contrast,
                        saturationDelta: rec.vector.saturation,
                        lightsDelta: rec.vector.lights,
                        darksDelta: rec.vector.darks,
                        whitesDelta: rec.vector.whites,
                        blacksDelta: rec.vector.blacks,
                        highlightRedDelta: rec.vector.highlightRed,
                        highlightGreenDelta: rec.vector.highlightGreen,
                        highlightBlueDelta: rec.vector.highlightBlue,
                        shadowRedDelta: rec.vector.shadowRed,
                        shadowGreenDelta: rec.vector.shadowGreen,
                        shadowBlueDelta: rec.vector.shadowBlue,
                        updatedAt: rec.updatedAt
                    )
                }

            return AutoGrade.TasteProfileSummary(
                totalSamples: st.document.globalSampleCount,
                stockCount: stockSummaries.count,
                globalBiasSummary: Self.formatGlobalSummary(st.document.global, sampleCount: st.document.globalSampleCount),
                stocks: stockSummaries
            )
        }
    }

    public func reset() {
        state.withLock { st in
            st.document = ProfileDocument()
            st.hasLoaded = true
        }
        let url = fileURL
        ioQueue.async {
            self.fm.withLock { fm in
                try? fm.removeItem(at: url)
            }
        }
    }

    private func ensureLoaded() {
        let loaded = state.withLock { $0.hasLoaded }
        guard !loaded else { return }
        ioQueue.sync {
            loadIfNeededOnQueue()
        }
    }

    private func loadIfNeededOnQueue() {
        let alreadyLoaded = state.withLock { $0.hasLoaded }
        guard !alreadyLoaded else { return }
        let loaded = Self.loadFromDisk(url: fileURL)
        state.withLock { st in
            if !st.hasLoaded {
                st.document = loaded
                st.hasLoaded = true
            }
        }
    }

    private func adaptiveAlpha(sampleCount: Int) -> Double {
        guard sampleCount > 0 else { return emaAlpha }
        if sampleCount <= 4 {
            return max(emaAlpha, 1.0 / Double(sampleCount))
        }
        return emaAlpha
    }

    private static func formatGlobalSummary(_ v: TasteVector, sampleCount: Int) -> String {
        var parts: [String] = []
        if abs(v.red) >= 2.0 || abs(v.blue) >= 2.0 {
            let r = Int(v.red.rounded())
            let b = Int(v.blue.rounded())
            parts.append("RGB \(signed(r))R/\(signed(b))B")
        }
        if abs(v.brightness) >= 2.0 {
            parts.append("Density \(signed(Int(v.brightness.rounded())))")
        }
        if abs(v.contrast) >= 2.0 {
            parts.append("Contrast \(signed(Int(v.contrast.rounded())))")
        }
        if abs(v.lights) >= 2.0 {
            parts.append("Lights \(signed(Int(v.lights.rounded())))")
        }
        if abs(v.darks) >= 2.0 {
            parts.append("Darks \(signed(Int(v.darks.rounded())))")
        }
        if abs(v.whites) >= 2.0 {
            parts.append("Whites \(signed(Int(v.whites.rounded())))")
        }
        if abs(v.blacks) >= 2.0 {
            parts.append("Blacks \(signed(Int(v.blacks.rounded())))")
        }
        if abs(v.saturation) >= 0.25 {
            parts.append(String(format: "Sat %+.1f", v.saturation))
        }
        let suffix = sampleCount == 1 ? "1 sample" : "\(sampleCount) samples"
        if parts.isEmpty {
            return "Neutral baseline (\(suffix))"
        }
        return "\(parts.joined(separator: " · ")) (\(suffix))"
    }

    private static func signed(_ n: Int) -> String {
        n >= 0 ? "+\(n)" : "\(n)"
    }

    private static func loadFromDisk(url: URL) -> ProfileDocument {
        guard let data = try? Data(contentsOf: url) else {
            return ProfileDocument()
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(ProfileDocument.self, from: data)) ?? ProfileDocument()
    }

    private let ioQueue = DispatchQueue(label: "pakon.taste.io", qos: .utility)

    private func schedulePersist(_ snapshot: ProfileDocument) {
        let url = fileURL
        ioQueue.async {
            self.fm.withLock { fm in
                Self.writeSnapshot(snapshot, to: url, fm: fm)
            }
        }
    }

    private static func writeSnapshot(_ snapshot: ProfileDocument, to fileURL: URL, fm: FileManager) {
        do {
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(snapshot)
            try AtomicFileWriter.write(data, to: fileURL, createParentDirectory: true, sync: true)
        } catch {
            AppLogger.shared.error("Failed to save taste profile: \(error.localizedDescription)", category: "image")
        }
    }
}
