import Foundation
import PakonFoundation
import PakonImageCore
import PakonImageContracts
import PakonCoreBase

/// Thread-safe JSON-backed Personal Lab Tech store persisted at `AppPaths.appSupportDir/taste_profile.json`.
///
/// Learns per-stock and global user tweak priors via outlier-clipped exponential moving average (EMA)
/// across all 16 Auto Grade controls, including `whites` and `blacks`.
public final class TasteProfileStore: @unchecked Sendable {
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

        public static let zero = TasteVector()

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
            shadowBlue: Double = 0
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
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.red = try c.decodeIfPresent(Double.self, forKey: .red) ?? 0
            self.green = try c.decodeIfPresent(Double.self, forKey: .green) ?? 0
            self.blue = try c.decodeIfPresent(Double.self, forKey: .blue) ?? 0
            self.brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 0
            self.contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
            self.saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
            self.lights = try c.decodeIfPresent(Double.self, forKey: .lights) ?? 0
            self.darks = try c.decodeIfPresent(Double.self, forKey: .darks) ?? 0
            self.whites = try c.decodeIfPresent(Double.self, forKey: .whites) ?? 0
            self.blacks = try c.decodeIfPresent(Double.self, forKey: .blacks) ?? 0
            self.highlightRed = try c.decodeIfPresent(Double.self, forKey: .highlightRed) ?? 0
            self.highlightGreen = try c.decodeIfPresent(Double.self, forKey: .highlightGreen) ?? 0
            self.highlightBlue = try c.decodeIfPresent(Double.self, forKey: .highlightBlue) ?? 0
            self.shadowRed = try c.decodeIfPresent(Double.self, forKey: .shadowRed) ?? 0
            self.shadowGreen = try c.decodeIfPresent(Double.self, forKey: .shadowGreen) ?? 0
            self.shadowBlue = try c.decodeIfPresent(Double.self, forKey: .shadowBlue) ?? 0
        }

        static func clippedDelta(autoGrade: AutoGrade.Result, finalAdjust: Adjust) -> TasteVector {
            TasteVector(
                red: clip(Double(finalAdjust.red - autoGrade.red), maxAbs: FeedbackLimits.rgb),
                green: clip(Double(finalAdjust.green - autoGrade.green), maxAbs: FeedbackLimits.rgb),
                blue: clip(Double(finalAdjust.blue - autoGrade.blue), maxAbs: FeedbackLimits.rgb),
                brightness: clip(Double(finalAdjust.brightness - autoGrade.brightness), maxAbs: FeedbackLimits.brightness),
                contrast: clip(Double(finalAdjust.contrast - autoGrade.contrast), maxAbs: FeedbackLimits.contrast),
                saturation: clip(Double(finalAdjust.saturation - autoGrade.saturation), maxAbs: FeedbackLimits.saturation),
                lights: clip(Double(finalAdjust.lights - autoGrade.lights), maxAbs: FeedbackLimits.zoneTone),
                darks: clip(Double(finalAdjust.darks - autoGrade.darks), maxAbs: FeedbackLimits.zoneTone),
                whites: clip(Double(finalAdjust.whites - autoGrade.whites), maxAbs: FeedbackLimits.zoneTone),
                blacks: clip(Double(finalAdjust.blacks - autoGrade.blacks), maxAbs: FeedbackLimits.zoneTone),
                highlightRed: clip(Double(finalAdjust.highlightRed - autoGrade.highlightRed), maxAbs: FeedbackLimits.crossoverRGB),
                highlightGreen: clip(Double(finalAdjust.highlightGreen - autoGrade.highlightGreen), maxAbs: FeedbackLimits.crossoverRGB),
                highlightBlue: clip(Double(finalAdjust.highlightBlue - autoGrade.highlightBlue), maxAbs: FeedbackLimits.crossoverRGB),
                shadowRed: clip(Double(finalAdjust.shadowRed - autoGrade.shadowRed), maxAbs: FeedbackLimits.crossoverRGB),
                shadowGreen: clip(Double(finalAdjust.shadowGreen - autoGrade.shadowGreen), maxAbs: FeedbackLimits.crossoverRGB),
                shadowBlue: clip(Double(finalAdjust.shadowBlue - autoGrade.shadowBlue), maxAbs: FeedbackLimits.crossoverRGB)
            )
        }

        func updatingEMA(with sample: TasteVector, alpha: Double) -> TasteVector {
            let a = min(max(alpha, 0.0), 1.0)
            let inv = 1.0 - a
            return TasteVector(
                red: inv * red + a * sample.red,
                green: inv * green + a * sample.green,
                blue: inv * blue + a * sample.blue,
                brightness: inv * brightness + a * sample.brightness,
                contrast: inv * contrast + a * sample.contrast,
                saturation: inv * saturation + a * sample.saturation,
                lights: inv * lights + a * sample.lights,
                darks: inv * darks + a * sample.darks,
                whites: inv * whites + a * sample.whites,
                blacks: inv * blacks + a * sample.blacks,
                highlightRed: inv * highlightRed + a * sample.highlightRed,
                highlightGreen: inv * highlightGreen + a * sample.highlightGreen,
                highlightBlue: inv * highlightBlue + a * sample.highlightBlue,
                shadowRed: inv * shadowRed + a * sample.shadowRed,
                shadowGreen: inv * shadowGreen + a * sample.shadowGreen,
                shadowBlue: inv * shadowBlue + a * sample.shadowBlue
            )
        }

        func blended(with other: TasteVector, selfWeight: Double, scale: Double) -> TasteVector {
            let w = min(max(selfWeight, 0.0), 1.0)
            let ow = 1.0 - w
            return TasteVector(
                red: (w * red + ow * other.red) * scale,
                green: (w * green + ow * other.green) * scale,
                blue: (w * blue + ow * other.blue) * scale,
                brightness: (w * brightness + ow * other.brightness) * scale,
                contrast: (w * contrast + ow * other.contrast) * scale,
                saturation: (w * saturation + ow * other.saturation) * scale,
                lights: (w * lights + ow * other.lights) * scale,
                darks: (w * darks + ow * other.darks) * scale,
                whites: (w * whites + ow * other.whites) * scale,
                blacks: (w * blacks + ow * other.blacks) * scale,
                highlightRed: (w * highlightRed + ow * other.highlightRed) * scale,
                highlightGreen: (w * highlightGreen + ow * other.highlightGreen) * scale,
                highlightBlue: (w * highlightBlue + ow * other.highlightBlue) * scale,
                shadowRed: (w * shadowRed + ow * other.shadowRed) * scale,
                shadowGreen: (w * shadowGreen + ow * other.shadowGreen) * scale,
                shadowBlue: (w * shadowBlue + ow * other.shadowBlue) * scale
            )
        }

        func scaled(by scale: Double) -> TasteVector {
            TasteVector(
                red: red * scale,
                green: green * scale,
                blue: blue * scale,
                brightness: brightness * scale,
                contrast: contrast * scale,
                saturation: saturation * scale,
                lights: lights * scale,
                darks: darks * scale,
                whites: whites * scale,
                blacks: blacks * scale,
                highlightRed: highlightRed * scale,
                highlightGreen: highlightGreen * scale,
                highlightBlue: highlightBlue * scale,
                shadowRed: shadowRed * scale,
                shadowGreen: shadowGreen * scale,
                shadowBlue: shadowBlue * scale
            )
        }

        func toCappedTasteBias() -> AutoGrade.TasteBias {
            AutoGrade.TasteBias(
                redOffset: Self.clip(red, maxAbs: BiasCaps.rgb),
                greenOffset: Self.clip(green, maxAbs: BiasCaps.rgb),
                blueOffset: Self.clip(blue, maxAbs: BiasCaps.rgb),
                brightnessOffset: Self.clip(brightness, maxAbs: BiasCaps.brightness),
                contrastOffset: Self.clip(contrast, maxAbs: BiasCaps.contrast),
                saturationOffset: Self.clip(saturation, maxAbs: BiasCaps.saturation),
                lightsOffset: Self.clip(lights, maxAbs: BiasCaps.zoneTone),
                darksOffset: Self.clip(darks, maxAbs: BiasCaps.zoneTone),
                whitesOffset: Self.clip(whites, maxAbs: BiasCaps.zoneTone),
                blacksOffset: Self.clip(blacks, maxAbs: BiasCaps.zoneTone),
                highlightRedOffset: Self.clip(highlightRed, maxAbs: BiasCaps.crossoverRGB),
                highlightGreenOffset: Self.clip(highlightGreen, maxAbs: BiasCaps.crossoverRGB),
                highlightBlueOffset: Self.clip(highlightBlue, maxAbs: BiasCaps.crossoverRGB),
                shadowRedOffset: Self.clip(shadowRed, maxAbs: BiasCaps.crossoverRGB),
                shadowGreenOffset: Self.clip(shadowGreen, maxAbs: BiasCaps.crossoverRGB),
                shadowBlueOffset: Self.clip(shadowBlue, maxAbs: BiasCaps.crossoverRGB)
            )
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
    }

    private enum BiasCaps {
        static let rgb: Double = 60.0
        static let brightness: Double = 60.0
        static let contrast: Double = 60.0
        static let saturation: Double = 1.0
        static let zoneTone: Double = 60.0
        static let crossoverRGB: Double = 40.0
    }

    public static let defaultEMAAlpha: Double = 0.22
    public static let filename = "taste_profile.json"

    public let fileURL: URL
    private let emaAlpha: Double
    private let fm: FileManager
    private let lock = NSLock()
    private var document: ProfileDocument
    private var hasLoaded: Bool = false

    public convenience init(paths: AppPaths = .live(), fileManager: FileManager = .default) {
        self.init(
            fileURL: paths.appSupportDir.appendingPathComponent(Self.filename),
            emaAlpha: Self.defaultEMAAlpha,
            fileManager: fileManager
        )
    }

    public init(fileURL: URL, emaAlpha: Double = defaultEMAAlpha, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.emaAlpha = min(max(emaAlpha, 0.05), 1.0)
        self.fm = fileManager
        self.document = ProfileDocument()
        loadAsync()
    }

    /// Asynchronously warms the profile from disk on the internal serial I/O queue.
    public func loadAsync() {
        lock.lock()
        let alreadyLoaded = hasLoaded
        lock.unlock()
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
        lock.lock()
        document = loaded
        hasLoaded = true
        lock.unlock()
    }

    /// Records a user's adjustment relative to the Auto Grade baseline for both global and stock-specific EMA priors.
    public func recordFeedback(
        stockKey: String,
        displayName: String,
        autoGrade: AutoGrade.Result,
        finalAdjust: Adjust
    ) {
        ensureLoaded()
        let normKey = Self.normalizeStockKey(stockKey)
        let effectiveKey = normKey.isEmpty ? "unknown" : normKey
        let trimmedDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveDisplay = trimmedDisplay.isEmpty ? effectiveKey : trimmedDisplay
        let sample = TasteVector.clippedDelta(autoGrade: autoGrade, finalAdjust: finalAdjust)
        let now = Date()

        lock.lock()
        let nextGlobalCount = document.globalSampleCount + 1
        let globalRate = adaptiveAlpha(sampleCount: nextGlobalCount)
        document.global = document.global.updatingEMA(with: sample, alpha: globalRate)
        document.globalSampleCount = nextGlobalCount

        var stockRecord = document.stocks[effectiveKey] ?? StockTasteRecord(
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
        document.stocks[effectiveKey] = stockRecord
        document.updatedAt = now
        let snapshot = document
        lock.unlock()

        schedulePersist(snapshot)
    }

    /// Records a batch of user feedback entries with a single lock acquisition and single async disk write.
    public func recordFeedbackBatch(_ entries: [(stockKey: String, displayName: String, autoGrade: AutoGrade.Result, finalAdjust: Adjust)]) {
        guard !entries.isEmpty else { return }
        ensureLoaded()
        let now = Date()
        lock.lock()
        for entry in entries {
            let normKey = Self.normalizeStockKey(entry.stockKey)
            let effectiveKey = normKey.isEmpty ? "unknown" : normKey
            let trimmedDisplay = entry.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveDisplay = trimmedDisplay.isEmpty ? effectiveKey : trimmedDisplay
            let sample = TasteVector.clippedDelta(autoGrade: entry.autoGrade, finalAdjust: entry.finalAdjust)

            let nextGlobalCount = document.globalSampleCount + 1
            let globalRate = adaptiveAlpha(sampleCount: nextGlobalCount)
            document.global = document.global.updatingEMA(with: sample, alpha: globalRate)
            document.globalSampleCount = nextGlobalCount

            var stockRecord = document.stocks[effectiveKey] ?? StockTasteRecord(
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
            document.stocks[effectiveKey] = stockRecord
        }
        document.updatedAt = now
        let snapshot = document
        lock.unlock()

        schedulePersist(snapshot)
    }

    /// Drains any pending asynchronous disk persistence (useful for tests and quit).
    public func flushPersistence() {
        ioQueue.sync {}
    }

    /// Returns a safely capped `TasteBias` blending global and stock-specific priors scaled by sample confidence.
    public func tasteBias(for stockKey: String?) -> AutoGrade.TasteBias {
        ensureLoaded()
        lock.lock()
        defer { lock.unlock() }

        guard document.globalSampleCount > 0 else { return .zero }

        let globalConf = min(1.0, Double(document.globalSampleCount) / 8.0)
        let normKey = Self.normalizeStockKey(stockKey)
        if !normKey.isEmpty, let stock = document.stocks[normKey], stock.sampleCount > 0 {
            let stockConf = min(1.0, Double(stock.sampleCount) / 5.0)
            let stockWeight = min(0.85, Double(stock.sampleCount) / (Double(stock.sampleCount) + 2.0))
            let confidence = max(stockConf, globalConf * 0.65)
            return stock.vector
                .blended(with: document.global, selfWeight: stockWeight, scale: confidence)
                .toCappedTasteBias()
        }

        return document.global.scaled(by: globalConf).toCappedTasteBias()
    }

    public func summary() -> AutoGrade.TasteProfileSummary {
        ensureLoaded()
        lock.lock()
        defer { lock.unlock() }

        guard document.globalSampleCount > 0 else {
            return .empty
        }

        let stockSummaries = document.stocks.values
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
            totalSamples: document.globalSampleCount,
            stockCount: stockSummaries.count,
            globalBiasSummary: Self.formatGlobalSummary(document.global, sampleCount: document.globalSampleCount),
            stocks: stockSummaries
        )
    }

    public func reset() {
        lock.lock()
        document = ProfileDocument()
        hasLoaded = true
        let url = fileURL
        lock.unlock()
        ioQueue.async { [fm] in
            try? fm.removeItem(at: url)
        }
    }

    private func ensureLoaded() {
        lock.lock()
        let loaded = hasLoaded
        lock.unlock()
        guard !loaded else { return }
        ioQueue.sync {
            loadIfNeededOnQueue()
        }
    }

    private func loadIfNeededOnQueue() {
        lock.lock()
        let alreadyLoaded = hasLoaded
        lock.unlock()
        guard !alreadyLoaded else { return }
        let loaded = Self.loadFromDisk(url: fileURL)
        lock.lock()
        if !hasLoaded {
            document = loaded
            hasLoaded = true
        }
        lock.unlock()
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
        let fm = self.fm
        ioQueue.async {
            Self.writeSnapshot(snapshot, to: url, fm: fm)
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
