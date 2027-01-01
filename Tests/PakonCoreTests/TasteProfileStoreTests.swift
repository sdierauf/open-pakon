import Foundation
import Testing
import PakonTestFixtures
@testable import PakonCore
import PakonImage
import PakonProto

@Suite("TasteProfileStore & AutoGrade V2 Integration Tests", .serialized)
struct TasteProfileStoreTests {
    private func makeTempDir(_ prefix: String = "pakon-taste-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTempPaths(root: URL) -> AppPaths {
        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp_web"),
            resourceRoot: TestFixtures.repoRoot
        )
        paths.ensureDirectories()
        return paths
    }

    @Test("EMA converges across all 16 controls including Whites/Blacks and persists cleanly across reloads")
    func emaConvergenceAndPersistenceRoundTrip() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("support/taste_profile.json")

        let store = TasteProfileStore(fileURL: fileURL)
        #expect(store.tasteBias(for: "portra_400") == .zero)
        #expect(store.summary() == .empty)

        let base = AutoGrade.Result(
            red: 10, green: -5, blue: -5,
            brightness: 20, contrast: 30, saturation: 1,
            lights: -10, darks: 15, whites: 5, blacks: -10,
            highlightRed: 5, highlightGreen: 0, highlightBlue: -5,
            shadowRed: -5, shadowGreen: 5, shadowBlue: 0
        )
        // Consistent user tweak across all 16 sliders:
        let tweaked = Adjust(
            red: 30, green: -10, blue: -20,         // delta: +20, -5, -15
            brightness: 45, contrast: 50,           // delta: +25, +20
            sharpness: 67,
            saturation: 2,                          // delta: +1
            tone: .none,
            lights: -25, darks: 35,                 // delta: -15, +20
            whites: 25, blacks: -30,                // delta: +20, -20
            highlightRed: 15, highlightGreen: -5, highlightBlue: -10, // delta: +10, -5, -5
            shadowRed: -15, shadowGreen: 15, shadowBlue: 0            // delta: -10, +10, 0
        )

        // Feed 10 consistent samples so confidence reaches 1.0 and EMA converges tightly.
        for _ in 0..<10 {
            store.recordFeedback(
                stockKey: "Kodak Portra 400",
                displayName: "Kodak Portra 400",
                autoGrade: base,
                finalAdjust: tweaked
            )
        }
        store.flushPersistence()

        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        let bias = store.tasteBias(for: "kodak_portra_400")
        #expect(abs(bias.redOffset - 20.0) < 0.5)
        #expect(abs(bias.greenOffset - (-5.0)) < 0.5)
        #expect(abs(bias.blueOffset - (-15.0)) < 0.5)
        #expect(abs(bias.brightnessOffset - 25.0) < 0.5)
        #expect(abs(bias.contrastOffset - 20.0) < 0.5)
        #expect(abs(bias.saturationOffset - 1.0) < 0.1)
        #expect(abs(bias.lightsOffset - (-15.0)) < 0.5)
        #expect(abs(bias.darksOffset - 20.0) < 0.5)
        #expect(abs(bias.whitesOffset - 20.0) < 0.5)
        #expect(abs(bias.blacksOffset - (-20.0)) < 0.5)
        #expect(abs(bias.highlightRedOffset - 10.0) < 0.5)
        #expect(abs(bias.highlightGreenOffset - (-5.0)) < 0.5)
        #expect(abs(bias.highlightBlueOffset - (-5.0)) < 0.5)
        #expect(abs(bias.shadowRedOffset - (-10.0)) < 0.5)
        #expect(abs(bias.shadowGreenOffset - 10.0) < 0.5)
        #expect(abs(bias.shadowBlueOffset - 0.0) < 0.5)

        // Fresh store instance reading from disk must match identically.
        let reloaded = TasteProfileStore(fileURL: fileURL)
        #expect(reloaded.tasteBias(for: "Kodak Portra 400") == bias)
        let summary = reloaded.summary()
        #expect(summary.totalSamples == 10)
        #expect(summary.stockCount == 1)
        #expect(summary.stocks.first?.stockKey == "kodak_portra_400")
        #expect(summary.stocks.first?.displayName == "Kodak Portra 400")
        #expect(abs((summary.stocks.first?.whitesDelta ?? 0) - 20.0) < 0.5)
        #expect(abs((summary.stocks.first?.blacksDelta ?? 0) - (-20.0)) < 0.5)
    }

    @Test("Outlier clipping and BiasCaps prevent extreme user edits from destabilizing priors")
    func outlierClippingAndCaps() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("taste_profile.json")
        let store = TasteProfileStore(fileURL: fileURL)

        let base = AutoGrade.Result()
        let extreme = Adjust(
            red: 500, green: -500, blue: 500,
            brightness: 500, contrast: -500,
            saturation: 5,
            lights: 500, darks: -500,
            whites: 500, blacks: -500,
            highlightRed: 500, highlightGreen: -500, highlightBlue: 500,
            shadowRed: -500, shadowGreen: 500, shadowBlue: -500
        )

        for _ in 0..<12 {
            store.recordFeedback(stockKey: "cinestill_800t", displayName: "CineStill 800T", autoGrade: base, finalAdjust: extreme)
        }

        // Stored EMA must be clipped to FeedbackLimits (120 RGB, 140 brightness/contrast, 2 sat, 160 zone/endpoints, 120 crossover).
        let stockSummary = try #require(store.summary().stocks.first)
        #expect(abs(stockSummary.redDelta) <= 120.001)
        #expect(abs(stockSummary.brightnessDelta) <= 140.001)
        #expect(abs(stockSummary.contrastDelta) <= 140.001)
        #expect(abs(stockSummary.saturationDelta) <= 2.001)
        #expect(abs(stockSummary.whitesDelta) <= 160.001)
        #expect(abs(stockSummary.blacksDelta) <= 160.001)
        #expect(abs(stockSummary.highlightRedDelta) <= 120.001)
        #expect(abs(stockSummary.shadowBlueDelta) <= 120.001)

        // Exposed TasteBias must respect tighter BiasCaps (60 RGB/tone/endpoints, 1 sat, 40 crossover).
        let bias = store.tasteBias(for: "cinestill_800t")
        #expect(bias.redOffset == 60.0)
        #expect(bias.greenOffset == -60.0)
        #expect(bias.brightnessOffset == 60.0)
        #expect(bias.contrastOffset == -60.0)
        #expect(bias.saturationOffset == 1.0)
        #expect(bias.lightsOffset == 60.0)
        #expect(bias.darksOffset == -60.0)
        #expect(bias.whitesOffset == 60.0)
        #expect(bias.blacksOffset == -60.0)
        #expect(bias.highlightRedOffset == 40.0)
        #expect(bias.shadowBlueOffset == -40.0)
    }

    @Test("Per-stock vs global blending, stock key normalization, and reset()")
    func perStockVsGlobalBlendingAndReset() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("taste_profile.json")
        let store = TasteProfileStore(fileURL: fileURL)

        #expect(TasteProfileStore.normalizeStockKey("  Kodak Portra-400!! ") == "kodak_portra_400")
        let resolved = TasteProfileStore.resolveStockIdentity(dxName: "  Ilford HP5+ ", filmKind: "bw")
        #expect(resolved.key == "ilford_hp5")
        #expect(resolved.displayName == "Ilford HP5+")
        let fallback = TasteProfileStore.resolveStockIdentity(dxName: "   ", filmKind: "c41")
        #expect(fallback.key == "c41")
        #expect(fallback.displayName == "C41")

        let base = AutoGrade.Result()
        let warmAdj = Adjust(red: 40, blue: -40, whites: 30)
        let coolAdj = Adjust(red: -40, blue: 40, blacks: -30)

        for _ in 0..<8 {
            store.recordFeedback(stockKey: "portra_400", displayName: "Portra 400", autoGrade: base, finalAdjust: warmAdj)
        }
        for _ in 0..<8 {
            store.recordFeedback(stockKey: "ektar_100", displayName: "Ektar 100", autoGrade: base, finalAdjust: coolAdj)
        }

        let portraBias = store.tasteBias(for: "portra_400")
        let ektarBias = store.tasteBias(for: "ektar_100")
        let unknownBias = store.tasteBias(for: "gold_200")

        // Stock-specific priors strongly pull toward each stock's own direction.
        #expect(portraBias.redOffset > 20.0 && portraBias.whitesOffset > 15.0)
        #expect(ektarBias.redOffset < -20.0 && ektarBias.blacksOffset < -15.0)
        // Unknown stock uses the global EMA blend (between Portra and Ektar).
        #expect(unknownBias.redOffset < portraBias.redOffset && unknownBias.redOffset > ektarBias.redOffset)

        // Reset removes file and clears memory.
        store.reset()
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(store.summary() == .empty)
        #expect(store.tasteBias(for: "portra_400") == .zero)
    }

    @Test("decodeIfPresent resilience for partial/legacy TasteProfileStore JSON documents")
    func decodeIfPresentResilience() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("taste_profile.json")

        // Partial legacy JSON missing whites/blacks, crossover fields, version, and timestamps.
        let legacyJSON = """
        {
          "globalSampleCount": 8,
          "global": { "red": 12.5, "brightness": 10.0 },
          "stocks": {
            "portra_400": {
              "stockKey": "portra_400",
              "sampleCount": 5,
              "vector": { "red": 18.0 }
            }
          }
        }
        """
        try Data(legacyJSON.utf8).write(to: fileURL)

        let store = TasteProfileStore(fileURL: fileURL)
        let summary = store.summary()
        #expect(summary.totalSamples == 8)
        #expect(summary.stockCount == 1)
        let rec = try #require(summary.stocks.first)
        #expect(rec.displayName == "portra_400")
        #expect(rec.redDelta == 18.0)
        #expect(rec.whitesDelta == 0.0)
        #expect(rec.blacksDelta == 0.0)

        let bias = store.tasteBias(for: "portra_400")
        #expect(bias.redOffset > 12.0)
        #expect(bias.whitesOffset == 0.0)
        #expect(bias.blacksOffset == 0.0)
    }

    @MainActor
    @Test("RollManager live V2 integration: LabDirector deterministic path, Taste feedback, and Orientation undo")
    func rollManagerLiveV2Integration() throws {
        let root = try makeTempDir("pakon-rm-v2-int")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(root: root)
        let app = AppState(paths: paths, configureSharedLogger: false)
        let roll = app.roll

        roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 100, c1: 150),
            FrameBox(r0: 0, c0: 160, r1: 100, c1: 310),
        ]
        roll.frameEdits = [
            FrameEdit(adjust: Adjust(sharpness: 75, tone: .warm), orient: Orient(rotate: 0)),
            FrameEdit(adjust: Adjust(sharpness: 50, tone: .none), orient: Orient(rotate: 90)),
        ]
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.autoGrade.useLabDirector = false // exercise deterministic LabDirector synchronously

        // Lab Director availability reports explicit state on bar open.
        roll.toggleLabDirectorBar()
        #expect(roll.autoGrade.labDirectorBarVisible)
        #expect(!roll.autoGrade.labDirectorAvailabilityText.isEmpty)

        // Lab Director prompt applies deltas via LabDirector.applyDirective preserving sharpness/tone + 1-step undo.
        roll.submitLabDirectorPrompt("warmer with open shadows and punchier contrast")
        #expect(roll.frameEdits[0].adjust.red > 0)
        #expect(roll.frameEdits[0].adjust.blue < 0)
        #expect(roll.frameEdits[0].adjust.darks > 0)
        #expect(roll.frameEdits[0].adjust.contrast > 0)
        #expect(roll.frameEdits[0].adjust.sharpness == 75)
        #expect(roll.frameEdits[0].adjust.tone == .warm)
        #expect(roll.canUndoAdjust)
        roll.undoAdjust()
        #expect(roll.frameEdits[0].adjust.red == 0)
        #expect(roll.frameEdits[0].adjust.darks == 0)

        // Teaching Personal Lab Tech records delta from lastAutoGradeResults -> TasteProfileStore.
        roll.autoGrade.lastResults = [0: AutoGrade.Result(brightness: 10, whites: 5, blacks: -5)]
        roll.frameEdits[0].adjust.brightness = 30
        roll.frameEdits[0].adjust.whites = 25
        roll.frameEdits[0].adjust.blacks = -20
        roll.recordTasteFeedbackForSelectedFrames()
        #expect(roll.autoGrade.learnedTasteSummary.totalSamples == 1)
        #expect(roll.autoGrade.learnedTasteSummary.stockCount == 1)
        roll.resetLearnedTasteProfile()
        #expect(roll.autoGrade.learnedTasteSummary == .empty)

        // Automatic silent roll-export taste recording honors autoGradePersonalTasteEnabled.
        roll.autoGrade.lastResults = [0: AutoGrade.Result(brightness: 5, contrast: 10)]
        roll.frameEdits[0].adjust.brightness = 25
        roll.frameEdits[0].adjust.contrast = 20
        roll.autoGrade.personalTasteEnabled = false
        roll.recordTasteFeedbackForAutoGradedRoll()
        #expect(roll.autoGrade.learnedTasteSummary.totalSamples == 0)
        roll.autoGrade.personalTasteEnabled = true
        roll.recordTasteFeedbackForAutoGradedRoll()
        #expect(roll.autoGrade.learnedTasteSummary.totalSamples == 1)
        // Re-exporting unchanged adjustments must not double-count.
        roll.recordTasteFeedbackForAutoGradedRoll()
        #expect(roll.autoGrade.learnedTasteSummary.totalSamples == 1)
        // Skipped frames must never be learned from.
        roll.frameEdits[0].skip = true
        roll.frameEdits[0].adjust.brightness = 40
        roll.recordTasteFeedbackForAutoGradedRoll()
        #expect(roll.autoGrade.learnedTasteSummary.totalSamples == 1)
        roll.frameEdits[0].skip = false
        roll.resetLearnedTasteProfile()
        #expect(roll.autoGrade.learnedTasteSummary == .empty)

        // applyOrientations updates orientation cleanly in a single undo step.
        let rotated = roll.applyOrientations([0: Orient(rotate: 90), 1: Orient(rotate: 180)])
        #expect(rotated == 2)
        #expect(roll.frameEdits[0].orient.rotate == 90)
        #expect(roll.frameEdits[1].orient.rotate == 180)
        roll.undoAdjust()
        #expect(roll.frameEdits[0].orient.rotate == 0)
        #expect(roll.frameEdits[1].orient.rotate == 90)
    }

    @Test("TasteVector KeyPath descriptor table covers all 16 axes with exact clipping, EMA, blending, scaling, and bias caps")
    func tasteVectorKeyPathTableParity() throws {
        typealias TV = TasteProfileStore.TasteVector
        #expect(TV.axes.count == 16)

        // Every axis clips independently in clippedDelta and toCappedTasteBias
        for axis in TV.axes {
            var base = AutoGrade.Result()
            base[keyPath: axis.autoGradeKeyPath] = 10
            var adj = Adjust()
            adj[keyPath: axis.adjustKeyPath] = 1000

            let delta = TV.clippedDelta(autoGrade: base, finalAdjust: adj)
            #expect(delta[keyPath: axis.vectorKeyPath] == axis.feedbackLimit)
            for other in TV.axes where other.codingKey != axis.codingKey {
                #expect(delta[keyPath: other.vectorKeyPath] == 0)
            }

            let bias = delta.toCappedTasteBias()
            #expect(bias[keyPath: axis.biasKeyPath] == axis.biasCap)
            for other in TV.axes where other.codingKey != axis.codingKey {
                #expect(bias[keyPath: other.biasKeyPath] == 0)
            }
        }

        // Exact EMA, blend, scale, and non-finite protection across all 16 axes
        var v1 = TV.zero
        var v2 = TV.zero
        for (i, axis) in TV.axes.enumerated() {
            v1[keyPath: axis.vectorKeyPath] = Double(i + 1) * 2.0
            v2[keyPath: axis.vectorKeyPath] = Double(i + 1) * -4.0
        }

        let ema = v1.updatingEMA(with: v2, alpha: 0.25)
        let blended = v1.blended(with: v2, selfWeight: 0.75, scale: 0.5)
        let scaled = v1.scaled(by: 0.5)
        for (i, axis) in TV.axes.enumerated() {
            let a = Double(i + 1) * 2.0
            let b = Double(i + 1) * -4.0
            #expect(ema[keyPath: axis.vectorKeyPath] == 0.75 * a + 0.25 * b)
            #expect(blended[keyPath: axis.vectorKeyPath] == (0.75 * a + 0.25 * b) * 0.5)
            #expect(scaled[keyPath: axis.vectorKeyPath] == a * 0.5)
        }

        var nonFinite = TV.zero
        nonFinite.red = .nan
        nonFinite.blue = .infinity
        let safeBias = nonFinite.toCappedTasteBias()
        #expect(safeBias.redOffset == 0)
        #expect(safeBias.blueOffset == 0)
    }
}
