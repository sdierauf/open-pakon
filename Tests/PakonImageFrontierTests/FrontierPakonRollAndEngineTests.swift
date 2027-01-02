import Foundation
import Synchronization
import Testing
import PakonFoundation
@testable import PakonImageFrontier
import PakonImageContracts
import PakonImageCore
import PakonTestFixtures

@Suite("Frontier Pakon Roll, Engine, and Env")
struct FrontierSuiteContainer {

@Suite("Frontier Pakon Roll, Assets, Unit, and Engine", .frontierEnvReader)
struct FrontierPakonRollAndEngineTests {

    // MARK: - assets.rs (5)

    @Test("assets: loads UO assets and selects tbl")
    func assetsLoadsUoAssetsAndSelectsTbl() throws {
        let manifestUoURL = FrontierTestHelpers.fdiaDir.appendingPathComponent("manifest_uo.json")
        guard FrontierTestHelpers.assetsAvailable,
              FileManager.default.fileExists(atPath: manifestUoURL.path) else { return }
        let a = try FrontierAssets.load(dir: FrontierTestHelpers.fdiaDir)
        let uo = try #require(a.uo)
        #expect(uo.detLong == 375)
        #expect(uo.baseLong == 1500)
        #expect(uo.convLut.count == 4096)
        #expect(uo.uoData(rollCount: 12).tbl == uo.clsData.tbl36054)
        #expect(uo.uoData(rollCount: 13).tbl == uo.clsData.tbl)
        #expect(uo.faces().prog != nil)
    }

    @Test("assets: fuji_exposure is the full correction")
    func assetsFujiExposureIsTheFullCorrection() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let a = try FrontierAssets.load(dir: FrontierTestHelpers.fdiaDir)
        let fit = try a.fit(tag: "pconi_base")
        let op0 = try #require(fit.onePassParams())
        #expect(op0.sDark == 1.0 && op0.sBright == 0.6 && op0.beta == 0.0)

        let fuji = fit.fujiExposure()
        let op1 = try #require(fuji.onePassParams())
        #expect(op1.sDark == 1.0 && op1.sBright == 1.0 && op1.beta == 0.0)
        #expect(fuji.tag == "pconi_base_fuji")
        for i in 0..<fit.x.count where i != 9 && i != 20 {
            #expect(fit.x[i] == fuji.x[i])
        }
        #expect(fit.cap == fuji.cap)
    }

    @Test("assets: profile_inputs_missing names the files")
    func assetsProfileInputsMissingNamesTheFiles() throws {
        guard let a = try FrontierTestHelpers.loadAssetsWithout(dropping: "nega_k_old.i64") else { return }
        #expect((try? a.fit(tag: "pconi_base")) != nil)
        #expect(!a.hasProfile(.pakonPcOni))
        #expect(a.profileInputsMissing(.pakonPcOni) == ["nega_k_old.i64"])

        let b = try #require(try FrontierTestHelpers.loadAssetsWithout(dropping: "matrix_pakon_pc.f64"))
        #expect(b.profileInputsMissing(.pakonPcOni) == ["matrix_pakon_pc.f64"])
    }

    @Test("assets: loads base only without manifest_uo.json")
    func assetsLoadsBaseOnlyWithoutManifestUo() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let tmp = try FrontierTestHelpers.makeTempDir(prefix: "fdia-base-only")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let manifestURL = FrontierTestHelpers.fdiaDir.appendingPathComponent("manifest.json")
        let manData = try Data(contentsOf: manifestURL)
        try manData.write(to: tmp.appendingPathComponent("manifest.json"))
        let json = try JSONSerialization.jsonObject(with: manData) as! [String: Any]
        let files = json["files"] as! [String: Any]
        for name in files.keys {
            try FileManager.default.copyItem(
                at: FrontierTestHelpers.fdiaDir.appendingPathComponent(name),
                to: tmp.appendingPathComponent(name)
            )
        }
        let a = try FrontierAssets.load(dir: tmp)
        #expect(a.uo == nil)
    }

    @Test("assets: rejects bad UO sha256")
    func assetsRejectsBadUoSha256() throws {
        let manifestUoURL = FrontierTestHelpers.fdiaDir.appendingPathComponent("manifest_uo.json")
        guard FrontierTestHelpers.assetsAvailable,
              FileManager.default.fileExists(atPath: manifestUoURL.path) else { return }

        let tmp = try FrontierTestHelpers.makeTempDir(prefix: "fdia-bad-sha")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let manData = try Data(contentsOf: FrontierTestHelpers.fdiaDir.appendingPathComponent("manifest.json"))
        let manUoData = try Data(contentsOf: manifestUoURL)
        try manData.write(to: tmp.appendingPathComponent("manifest.json"))
        try manUoData.write(to: tmp.appendingPathComponent("manifest_uo.json"))

        let m1 = try JSONSerialization.jsonObject(with: manData) as! [String: Any]
        let m2 = try JSONSerialization.jsonObject(with: manUoData) as! [String: Any]
        let f1 = (m1["files"] as! [String: Any]).keys
        let f2 = (m2["files"] as! [String: Any]).keys
        for name in Set(f1).union(f2) {
            let dst = tmp.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.copyItem(
                    at: FrontierTestHelpers.fdiaDir.appendingPathComponent(name),
                    to: dst
                )
            }
        }
        let lutURL = tmp.appendingPathComponent("conv_lut.bin")
        var lutBytes = [UInt8](try Data(contentsOf: lutURL))
        lutBytes[0] ^= 0xFF
        try Data(lutBytes).write(to: lutURL)

        do {
            _ = try FrontierAssets.load(dir: tmp)
            Issue.record("Expected sha256 mismatch error")
        } catch {
            #expect(error.localizedDescription.lowercased().contains("sha256"))
        }
    }

    // MARK: - unit.rs (5)

    private static let pakonBase: [Double] = [0.65, 0.0, 0.0, 0.0, 0.69, 0.0, 0.0, 0.0, 0.79]

    private static func expectClose(_ a: [Double], _ b: [[Double]], tol: Double) {
        #expect(a.count == 9)
        for i in 0..<9 {
            #expect(abs(a[i] - b[i / 3][i % 3]) <= tol)
        }
    }

    @Test("unit: reference Jacobian at D_MID")
    func unitReferenceJacobianAtMid() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let jr = try FrontierTestHelpers.loadRefJacobian().map { 3.5 * $0 }
        Self.expectClose(jr, [[0.941, 0.032, -0.024], [0.009, 1.111, -0.083], [0.006, -0.199, 1.172]], tol: 6e-4)
    }

    @Test("unit: reference unit is base")
    func unitReferenceUnitIsBase() throws {
        let m = try FrontierUnitMatrix.negMatrixSectionA(
            try FrontierTestHelpers.loadEepromFixture("F135-2233/eeprom_0x52_sectionA_primary.bin")
        )
        let j = FrontierUnitMatrix.jacobian(m, at: FrontierUnitMatrix.dMid)
        #expect(try FrontierUnitMatrix.unitMatrix(mUnit: m, base: Self.pakonBase, jRef: j) == Self.pakonBase)
    }

    @Test("unit: F135plus-16402 corrupt primary falls back to backup")
    func unit16402() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let primary = try FrontierTestHelpers.loadEepromFixture("F135plus-16402/eeprom_0x52_sectionA_primary.bin")
        #expect(throws: Error.self) { _ = try FrontierUnitMatrix.negMatrixSectionA(primary) }
        let m = try FrontierUnitMatrix.negMatrixSectionA(
            try FrontierTestHelpers.loadEepromFixture("F135plus-16402/eeprom_0x52_sectionA_backup.bin")
        )
        let got = try FrontierUnitMatrix.unitMatrix(mUnit: m, base: Self.pakonBase, jRef: try FrontierTestHelpers.loadRefJacobian())
        Self.expectClose(got, [[0.656, -0.009, 0.006], [-0.002, 0.677, 0.008], [0.000, 0.021, 0.767]], tol: 6e-4)
    }

    @Test("unit: F135-2233 matrix")
    func unit2233() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let m = try FrontierUnitMatrix.negMatrixSectionA(
            try FrontierTestHelpers.loadEepromFixture("F135-2233/eeprom_0x52_sectionA_primary.bin")
        )
        let got = try FrontierUnitMatrix.unitMatrix(mUnit: m, base: Self.pakonBase, jRef: try FrontierTestHelpers.loadRefJacobian())
        Self.expectClose(got, [[0.658, -0.007, 0.009], [-0.021, 0.631, 0.057], [-0.019, 0.151, 0.624]], tol: 6e-4)
    }

    @Test("unit: bad CRC and fallback")
    func unitBadCrcAndFallback() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        var b = try FrontierTestHelpers.loadEepromFixture("F135-2233/eeprom_0x52_sectionA_primary.bin")
        b[0x30] ^= 0xFF
        #expect(throws: Error.self) { _ = try FrontierUnitMatrix.negMatrixSectionA(b) }
        #expect(FrontierUnitMatrix.inputMatrix(neg: nil, base: Self.pakonBase, jRef: try FrontierTestHelpers.loadRefJacobian()) == Self.pakonBase)
    }

    // MARK: - roll.rs (10)

    @Test("roll: no gate is bit identical")
    func rollNoGateIsBitIdentical() throws {
        let f = FrontierTestHelpers.syntheticLinearFrame(pixelCount: 5000, seed: 1)
        #expect(try FrontierRoll.guardedBaseLevel(f, pct: 99.9) == FrontierLight.filmBaseLevel(lin: f, pct: 99.9))
    }

    @Test("roll: gate pixels are left out")
    func rollGatePixelsAreLeftOut() throws {
        let clean = FrontierTestHelpers.syntheticLinearFrame(pixelCount: 5000, seed: 2)
        var withGate = clean
        for i in 0..<150 {
            withGate[i * 3 + 1] = FrontierRoll.gateLin
        }
        for i in 4850..<5000 {
            withGate[i * 3 + 0] = FrontierRoll.gateLin
            withGate[i * 3 + 1] = FrontierRoll.gateLin
            withGate[i * 3 + 2] = FrontierRoll.gateLin
        }
        let kept = Array(clean[(150 * 3)..<(4850 * 3)])
        #expect(try FrontierRoll.guardedBaseLevel(withGate, pct: 99.9) == FrontierLight.filmBaseLevel(lin: kept, pct: 99.9))
        #expect(try FrontierLight.filmBaseLevel(lin: withGate, pct: 99.9)[1] > 0.9 * FrontierRoll.gateLin)
    }

    @Test("roll: all gate keeps plain level")
    func rollAllGateKeepsPlainLevel() throws {
        let g = [Double](repeating: FrontierRoll.gateLin, count: 300)
        #expect(try FrontierRoll.guardedBaseLevel(g, pct: 99.9) == FrontierLight.filmBaseLevel(lin: g, pct: 99.9))
    }

    @Test("roll: gate cut matches the ribbon")
    func rollGateCutMatchesTheRibbon() {
        #expect(abs(FrontierRoll.linFromRibbon(64300) - FrontierRoll.gateLin) < 1e-12)
        #expect(abs(FrontierRoll.linFromTlx(16000) - FrontierRoll.gateLin) < 1e-12)
    }

    @Test("roll: validate_base_level guardrails")
    func rollValidateBaseLevelGuardrails() throws {
        let frames = [[0.46, 0.37, 0.36], [0.42, 0.35, 0.33]]
        let good = [0.44, 0.385, 0.368]
        #expect(try FrontierRoll.validateBaseLevel(good, bases: frames) == good)

        let pinholeFrames = [[0.56, 0.37, 0.36], [0.42, 0.35, 0.33]]
        #expect(try FrontierRoll.validateBaseLevel(good, bases: pinholeFrames) == good)

        let overexpFrames = [[0.15, 0.12, 0.10]]
        #expect(try FrontierRoll.validateBaseLevel(good, bases: overexpFrames) == good)

        #expect(throws: Error.self) { _ = try FrontierRoll.validateBaseLevel([FrontierRoll.gateCut, 0.38, 0.36], bases: frames) }
        #expect(throws: Error.self) { _ = try FrontierRoll.validateBaseLevel([0.45, FrontierRoll.gateLin, 0.36], bases: frames) }
        #expect(throws: Error.self) { _ = try FrontierRoll.validateBaseLevel([0.30, 0.37, 0.36], bases: frames) }
        #expect(throws: Error.self) { _ = try FrontierRoll.validateBaseLevel([0.45, 0.20, 0.36], bases: frames) }
        #expect(throws: Error.self) { _ = try FrontierRoll.validateBaseLevel([0.0, 0.37, 0.36], bases: frames) }
        #expect(throws: Error.self) { _ = try FrontierRoll.validateBaseLevel([FrontierRoll.linFromRibbon(300), 0.37, 0.36], bases: frames) }
        #expect(throws: Error.self) { _ = try FrontierRoll.validateBaseLevel([.nan, 0.37, 0.36], bases: frames) }
        #expect(throws: Error.self) { _ = try FrontierRoll.validateBaseLevel([.infinity, 0.37, 0.36], bases: frames) }
    }

    @Test("roll: profile without its inputs refuses the roll")
    func rollProfileWithoutItsInputsRefusesTheRoll() throws {
        guard let a = try FrontierTestHelpers.loadAssetsWithout(dropping: "nega_k_old.i64") else { return }
        let frame = FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 77)
        let base = FrontierRoll.BaseOpts(profile: .pakonPcOni, baseMode: false)
        let m = a.profileMatrix(base.profile)
        do {
            _ = try FrontierRoll(assets: a, frames: [frame], matrix: m, baseLevel: nil, recipe: .lib, classStage: false, base: base)
            Issue.record("Roll must fail when nega_k_old.i64 is missing")
        } catch {
            #expect(error.localizedDescription.contains("nega_k_old.i64"))
        }
    }

    @Test("roll: bad leader falls back to frame base")
    func rollBadLeaderFallsBackToFrameBase() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frame = FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 77)
        let m = assets.profileMatrix(FrontierRoll.BaseOpts.fromEnv(assets).profile)
        let refRoll = try FrontierRoll(assets: assets, frames: [frame], matrix: m, baseLevel: nil, recipe: .lib, classStage: false)

        let goodLeader = refRoll.light.level.map { $0 * 1.15 }
        let goodRoll = try FrontierRoll(assets: assets, frames: [frame], matrix: m, baseLevel: goodLeader, recipe: .lib, classStage: false)
        #expect(goodRoll.light.level == goodLeader)

        for bad in [[FrontierRoll.gateLin, 0.45, 0.45], [0.10, 0.10, 0.10], [0.0, 0.0, 0.0]] {
            let fallback = try FrontierRoll(assets: assets, frames: [frame], matrix: m, baseLevel: bad, recipe: .lib, classStage: false)
            #expect(fallback.light == refRoll.light)
        }
    }

    @Test("roll: concurrent warm and lazy cache callers agree without duplicate work")
    func rollConcurrentLazyCacheCallersAgree() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frame = FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 42)
        let m = assets.profileMatrix(FrontierRoll.BaseOpts.fromEnv(assets).profile)
        let roll = try FrontierRoll(assets: assets, frames: [frame], matrix: m, baseLevel: nil, recipe: .lib, classStage: true)

        let barrier = DispatchGroup()
        for _ in 0..<4 { barrier.enter() }
        let group = DispatchGroup()
        let offs = Mutex<[Double]>([])
        for _ in 0..<4 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                barrier.leave()
                barrier.wait()
                let _ = try? roll.faceRoll()
                if let ff = try? roll.ffFor(facesOn: true) {
                    offs.withLock { $0.append(ff[0].off) }
                }
            }
        }
        group.wait()
        let recordedOffs = offs.withLock { $0 }
        #expect(recordedOffs.count == 4)
        #expect(recordedOffs.allSatisfy { $0 == recordedOffs[0] })
    }

    @Test("roll: class_stage off disables UO and concurrent access is safe")
    func rollClassStageOffDisablesUoAndConcurrentAccessIsSafe() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frame = FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 42)
        let m = assets.profileMatrix(FrontierRoll.BaseOpts.fromEnv(assets).profile)

        let rollOff = try FrontierRoll(assets: assets, frames: [frame], matrix: m, baseLevel: nil, recipe: .lib, classStage: false)
        #expect(!rollOff.classStage)
        #expect(try rollOff.clsOff() == nil)
        #expect(try rollOff.faceRoll() == nil)
        #expect(try rollOff.uoCompFor(under: 2, over: 2, facesOn: true) == nil)
        #expect(try rollOff.uoCompFor(under: 3, over: 0, facesOn: false) == nil)

        let rollOn = try FrontierRoll(assets: assets, frames: [frame], matrix: m, baseLevel: nil, recipe: .lib, classStage: true)
        let group = DispatchGroup()
        let offs = Mutex<[Double]>([])
        for _ in 0..<4 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                _ = try? rollOn.uoCompFor(under: 2, over: 2, facesOn: false)
                if let ff = try? rollOn.ffFor(facesOn: false) {
                    offs.withLock { $0.append(ff[0].off) }
                }
            }
        }
        group.wait()
        let recordedOffs = offs.withLock { $0 }
        #expect(recordedOffs.count == 4)
        #expect(recordedOffs.allSatisfy { $0 == recordedOffs[0] })

        // Verify htTable (Flags + UO) matches Ht.comp statImageUo
        let cUo = FrontierControls(ht: .flags, facesOn: false, uo: 2)
        let gotTa = try rollOn.htTable(frameIndex: 0, controls: cUo)
        if let uoFrames = try rollOn.uoCompFor(under: 2, over: 2, facesOn: false), let uf = uoFrames[0] {
            let (res, _, fe, postM) = try FrontierFit.renderFit(rollOn.fit.x)
            let tab = try FrontierHtFlags.splitTab(uf.tab1)
            let uoTab = uf.t.isEmpty ? nil : try FrontierHtFlags.splitTab(uf.t)
            let gb = uf.gb.map { Double($0) }
            // Rebuild preview post to match internal preview
            let smallLin = FrontierTestHelpers.scanOf(frame)
            let dc = try FrontierInputCodes.densityCodes(
                lin: smallLin.lin, w: smallLin.w, white: rollOn.light.white,
                codesPerD: assets.codesPerD, matrix: m, base: rollOn.light.baseD
            )
            let pv = try FrontierPostInput.postInput(x: dc, k: rollOn.negaK, gain: assets.negaGain)
            let img = try FrontierHtFlags.statImageUo(
                post: pv, tab: tab, off: uf.comp.off, coff: uf.comp.coff, g: uf.comp.g,
                blsl: nil, gb: gb, uo: uoTab, res: res, fe: fe, m: postM
            )
            let pHt = FrontierHtBlock.pOf(FrontierUnits.dcmyOffsets(d: 0.0, c: 0.0, m: 0.0, y: 0.0))
            let made = try FrontierHtBlock.make(img, tbl: assets.htTbl, p: pHt, par6: 0.0, par8: 0.0, force: false)
            let wantTa = (made?.active == true) ? made?.ta : nil
            #expect(gotTa == wantTa)
        }
    }

    @Test("roll: open_gate_base_density math and guardrails")
    func rollOpenGateBaseDensityMathAndGuardrails() throws {
        let dutyRatio = [527.0 / 378.0, 590.0 / 235.0, 420.0 / 81.0]
        let level = [0.44 * FrontierRoll.gateLin, 0.40 * FrontierRoll.gateLin, 0.40 * FrontierRoll.gateLin]
        let mPakon = [0.65, 0.0, 0.0, 0.0, 0.69, 0.0, 0.0, 0.0, 0.79]

        let dSp = try FrontierRoll.openGateBaseDensity(level: level, dutyRatio: dutyRatio, matrix: mPakon, codesPerD: FrontierLight.codesPerD)
        let wantDOpen = [
            -log10(0.44) + log10(dutyRatio[0]),
            -log10(0.40) + log10(dutyRatio[1]),
            -log10(0.40) + log10(dutyRatio[2]),
        ]
        for c in 0..<3 {
            let want = mPakon[c * 3 + c] * wantDOpen[c]
            #expect(abs(dSp[c] - want) < 1e-12)
        }

        let lt = try FrontierLight.rollLight(bases: [level], white: nil, baseDensity: dSp, baseLevel: level, picture: nil)
        #expect(lt.filmBase != nil)
        let px = [0.15 * FrontierRoll.gateLin, 0.12 * FrontierRoll.gateLin, 0.08 * FrontierRoll.gateLin]
        let gotCodes = try FrontierInputCodes.densityCodesExact(
            lin: px, w: 1, white: lt.white, codesPerD: FrontierLight.codesPerD, matrix: mPakon, base: lt.baseD
        )
        for c in 0..<3 {
            let dOpenPx = -log10(px[c] / FrontierRoll.gateLin) + log10(dutyRatio[c])
            let wantCode = Float(mPakon[c * 3 + c] * dOpenPx * FrontierLight.codesPerD)
            #expect(abs(gotCodes[c] - wantCode) < 1e-3)
        }

        #expect(throws: Error.self) {
            _ = try FrontierRoll.openGateBaseDensity(level: [0.0, 0.4, 0.4], dutyRatio: dutyRatio, matrix: mPakon, codesPerD: FrontierLight.codesPerD)
        }
        #expect(throws: Error.self) {
            _ = try FrontierRoll.openGateBaseDensity(level: [FrontierRoll.gateCut, 0.4, 0.4], dutyRatio: dutyRatio, matrix: mPakon, codesPerD: FrontierLight.codesPerD)
        }
        #expect(throws: Error.self) {
            _ = try FrontierRoll.openGateBaseDensity(level: level, dutyRatio: [0.0, 2.0, 5.0], matrix: mPakon, codesPerD: FrontierLight.codesPerD)
        }
        #expect(throws: Error.self) {
            _ = try FrontierRoll.openGateBaseDensity(level: level, dutyRatio: [.nan, 2.0, 5.0], matrix: mPakon, codesPerD: FrontierLight.codesPerD)
        }
        #expect(throws: Error.self) {
            _ = try FrontierRoll.openGateBaseDensity(level: [0.005, 0.005, 0.005], dutyRatio: dutyRatio, matrix: mPakon, codesPerD: FrontierLight.codesPerD)
        }
    }

    // MARK: - engine.rs (non-env tests)

    @Test("engine: slider mapping")
    func engineSliderMapping() {
        let def = FrontierControls(adjust: nil, settings: FrontierRollSettings())
        #expect(def == FrontierControls(ht: .auto, facesOn: true, uo: 2))

        let h = FrontierControls(
            adjust: Adjust(frontierHighlights: 20, frontierShadows: -10),
            settings: FrontierRollSettings()
        )
        // frontierShadows is negated into Fuji's mhtS so + brightens shadows and - darkens shadows.
        #expect(h.ht == .auto && h.mhtH == 20 && h.mhtS == 10)

        let c = FrontierControls(
            adjust: Adjust(red: 25, green: 25, blue: -25, brightness: 25, contrast: 25, sharpness: 133, saturation: 2),
            settings: FrontierRollSettings()
        )
        #expect(c.c < 0.0 && abs(c.c + 0.7033) < 1e-3)
        #expect(c.d < 0.0 && abs(c.d + 0.3754) < 1e-3)
        #expect(abs(c.m - c.c) < 1e-12 && abs(c.y + c.c) < 1e-12 && c.ck == 1.25 && c.sat == 2 && c.sharp == 2)
        #expect(abs((c.satGain ?? 0.0) - 1.28) < 1e-9)

        #expect([0, 67, 133, 200].map {
            FrontierControls(adjust: Adjust(sharpness: $0), settings: FrontierRollSettings()).sharp
        } == [0, 1, 2, 3])
        // Clamping beyond [-10, 10] sat, [-50, 50] HT, and negative sharpness -> 0
        let clamped = FrontierControls(
            adjust: Adjust(sharpness: -50, saturation: 18, frontierHighlights: 99, frontierShadows: -99),
            settings: FrontierRollSettings()
        )
        #expect(clamped.sharp == 0 && clamped.sat == 10 && clamped.mhtH == 50 && clamped.mhtS == 50)
        #expect(abs((clamped.satGain ?? 0.0) - 2.40) < 1e-9)

        let mono = FrontierControls(adjust: Adjust(saturation: -15), settings: FrontierRollSettings())
        #expect(mono.sat == -10 && mono.satGain == 0.0)
        #expect(def.sat == 0 && def.satGain == nil)
    }

    @Test("engine: faces and UO controls")
    func engineFacesAndUoControls() throws {
        let def = FrontierControls(adjust: nil, settings: FrontierRollSettings())
        #expect(def.facesOn)
        #expect(def.uoUnder == 2 && def.uoOver == 2)
        #expect(def.uoLevels() == (2, 2))

        for (lvl, expected): (FrontierUnderOverLevel, UInt8) in [(.off, 0), (.weak, 1), (.normal, 2), (.strong, 3)] {
            let c = FrontierControls(adjust: nil, settings: FrontierRollSettings(faceDetector: false, underOver: lvl))
            #expect(!c.facesOn)
            #expect(c.uoUnder == expected && c.uoOver == expected)
            #expect(c.uoLevels() == (expected, expected))
            #expect(c == FrontierControls(ht: .auto, facesOn: false, uo: expected))
        }

        // Independent under- and over-exposure levels map directly to (uoUnder, uoOver)
        let split = FrontierControls(
            adjust: nil,
            settings: FrontierRollSettings(faceDetector: true, underExposure: .weak, overExposure: .strong)
        )
        #expect(split.uoUnder == 1 && split.uoOver == 3)
        #expect(split.uoLevels() == (1, 3))

        // Backwards-compatible FrontierRollSettings decoding defaults, legacy underOver migration, and partial coexistence
        let decoded = try JSONDecoder().decode(FrontierRollSettings.self, from: Data("{}".utf8))
        #expect(decoded == FrontierRollSettings(faceDetector: true, underExposure: .normal, overExposure: .normal))

        let legacyDecoded = try JSONDecoder().decode(
            FrontierRollSettings.self,
            from: Data(#"{"faceDetector":false,"underOver":"strong","look":"vivid"}"#.utf8)
        )
        #expect(legacyDecoded == FrontierRollSettings(faceDetector: false, underExposure: .strong, overExposure: .strong, look: .vivid))

        let partialDecoded = try JSONDecoder().decode(
            FrontierRollSettings.self,
            from: Data(#"{"underOver":"strong","underExposure":"weak"}"#.utf8)
        )
        #expect(partialDecoded == FrontierRollSettings(faceDetector: true, underExposure: .weak, overExposure: .strong, look: .standard))

        let splitDecoded = try JSONDecoder().decode(
            FrontierRollSettings.self,
            from: Data(#"{"underExposure":"off","overExposure":"weak"}"#.utf8)
        )
        #expect(splitDecoded == FrontierRollSettings(faceDetector: true, underExposure: .off, overExposure: .weak, look: .standard))
    }

    @Test("engine: declared control ranges and Adjust defaults")
    func engineDeclaredControlRanges() {
        #expect(Adjust.frontierSaturationRange == -10...10)
        #expect(Adjust.frontierHyperToneRange == -50...50)
        #expect(FrontierUnderOverLevel.allCases.map(\.displayName) == ["Off", "Weak", "Normal", "Strong"])
    }

    @Test("engine: Metal GPU vs CPU parity, shadow/highlight polarity, and saturation punch")
    func engineMetalParityPolarityAndSaturation() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let a = try FrontierTestHelpers.loadSharedAssets()
        let h = 48, w = 64
        var raw = [UInt16](repeating: 0, count: h * w * 3)
        for r in 0..<h {
            for c in 0..<w {
                let b = (r * w + c) * 3
                let t = Double(c) / Double(w - 1)
                let band = Double(r) / Double(h - 1)
                // Span realistic C-41 negative densities: dense highlights (3500) to thin shadows (54000)
                let ramp = 3500.0 + t * t * 50500.0
                let baseR = ramp + (band - 0.5) * 2500.0
                let baseG = ramp - (band - 0.5) * 1800.0
                let baseB = ramp + sin(t * 6.0) * 2000.0
                raw[b]     = UInt16(min(max(baseR, 500.0), 60000.0))
                raw[b + 1] = UInt16(min(max(baseG, 500.0), 60000.0))
                raw[b + 2] = UInt16(min(max(baseB, 500.0), 60000.0))
            }
        }
        let img = ImageU16(rows: h, cols: w, channels: 3, data: raw)
        let roll = try FrontierRoll(assets: a, frames: [img], matrix: a.profileMatrix(.pakonPcOni))

        // 1. Metal GPU vs CPU parity across multiple slider combinations (HT + Sharp + Saturation + CMY + Density + Contrast)
        let cases: [Adjust?] = [
            nil,
            Adjust(red: 40, green: -20, blue: 15, brightness: -25, contrast: 30, sharpness: 0, saturation: 5, frontierHighlights: 20, frontierShadows: 25),
            Adjust(red: -30, brightness: 15, contrast: -20, sharpness: 133, saturation: 10, frontierHighlights: -25, frontierShadows: -30),
            Adjust(sharpness: 200, saturation: -10),
        ]
        for adj in cases {
            let ctrl = FrontierControls(adjust: adj, settings: FrontierRollSettings(faceDetector: false, underOver: .off))
            let cpuU8 = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 1, controls: ctrl, workers: 1, preferGPU: false)
            let gpuU8 = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 1, controls: ctrl, workers: 1, preferGPU: true)
            #expect(cpuU8.rows == gpuU8.rows)
            #expect(cpuU8.cols == gpuU8.cols)
            #expect(cpuU8.data.count == gpuU8.data.count)
            var maxDiffU8 = 0
            for i in 0..<cpuU8.data.count {
                let d = abs(Int(cpuU8.data[i]) - Int(gpuU8.data[i]))
                if d > maxDiffU8 { maxDiffU8 = d }
            }
            #expect(maxDiffU8 <= 1, "Metal vs CPU U8 maxDiff=\(maxDiffU8) for adj=\(String(describing: adj))")

            let (cpu16, _) = try roll.renderExport(frameIndex: 0, orientedPart: img, controls: ctrl, needU8: false, workers: 1, preferGPU: false)
            let (gpu16, _) = try roll.renderExport(frameIndex: 0, orientedPart: img, controls: ctrl, needU8: false, workers: 1, preferGPU: true)
            var maxDiffU16 = 0
            for i in 0..<cpu16.data.count {
                let d = abs(Int(cpu16.data[i]) - Int(gpu16.data[i]))
                if d > maxDiffU16 { maxDiffU16 = d }
            }
            #expect(maxDiffU16 <= 64, "Metal vs CPU U16 maxDiff=\(maxDiffU16) for adj=\(String(describing: adj))")
        }

        // 2. Shadow & Highlight polarity: +frontierShadows lifts/brightens shadows, -frontierShadows deepens/darkens shadows
        func meanLuma(_ u8: ImageU8, cols: Range<Int>) -> Double {
            var sum = 0.0
            var cnt = 0
            for r in 0..<u8.rows {
                for c in cols {
                    let b = (r * u8.cols + c) * 3
                    let luma = 0.299 * Double(u8.data[b]) + 0.587 * Double(u8.data[b + 1]) + 0.114 * Double(u8.data[b + 2])
                    sum += luma
                    cnt += 1
                }
            }
            return sum / Double(max(cnt, 1))
        }
        let baseImg = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: nil, settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        let shPlus = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: Adjust(frontierShadows: 40), settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        let shMinus = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: Adjust(frontierShadows: -40), settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        var darkCols: [Int] = []
        var brightCols: [Int] = []
        for c in 0..<w {
            let b = ((h / 2) * w + c) * 3
            let s = Int(baseImg.data[b]) + Int(baseImg.data[b + 1]) + Int(baseImg.data[b + 2])
            if s < 300 { darkCols.append(c) }
            if s > 460 { brightCols.append(c) }
        }
        #expect(!darkCols.isEmpty, "Synthetic gradient must contain dark shadow columns")
        #expect(!brightCols.isEmpty, "Synthetic gradient must contain bright highlight columns")
        if let dMin = darkCols.min(), let dMax = darkCols.max() {
            let lBase = meanLuma(baseImg, cols: dMin..<(dMax + 1))
            let lPlus = meanLuma(shPlus, cols: dMin..<(dMax + 1))
            let lMinus = meanLuma(shMinus, cols: dMin..<(dMax + 1))
            #expect(lPlus > lBase + 1.0, "+frontierShadows must brighten shadows (lPlus=\(lPlus) vs lBase=\(lBase))")
            #expect(lMinus < lBase - 1.0, "-frontierShadows must darken shadows (lMinus=\(lMinus) vs lBase=\(lBase))")
        }
        let hiPlus = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: Adjust(frontierHighlights: 40), settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        let hiMinus = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: Adjust(frontierHighlights: -40), settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        if let bMin = brightCols.min(), let bMax = brightCols.max() {
            let lBase = meanLuma(baseImg, cols: bMin..<(bMax + 1))
            let lPlus = meanLuma(hiPlus, cols: bMin..<(bMax + 1))
            let lMinus = meanLuma(hiMinus, cols: bMin..<(bMax + 1))
            #expect(lPlus > lBase + 0.5, "+frontierHighlights must brighten highlights (lPlus=\(lPlus) vs lBase=\(lBase))")
            #expect(lMinus < lBase - 0.5, "-frontierHighlights must darken highlights (lMinus=\(lMinus) vs lBase=\(lBase))")
        }

        // 3. Saturation monotonic punch (+5 and +10 noticeably richer than 0; -10 monochrome)
        func meanChromaSpread(_ u8: ImageU8) -> Double {
            var sum = 0.0
            let n = u8.rows * u8.cols
            for i in 0..<n {
                let r = Double(u8.data[i * 3])
                let g = Double(u8.data[i * 3 + 1])
                let b = Double(u8.data[i * 3 + 2])
                sum += max(r, max(g, b)) - min(r, min(g, b))
            }
            return sum / Double(max(n, 1))
        }
        let sat5 = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: Adjust(saturation: 5), settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        let sat10 = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: Adjust(saturation: 10), settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        let satM10 = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: Adjust(saturation: -10), settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        let c0 = meanChromaSpread(baseImg)
        let c5 = meanChromaSpread(sat5)
        let c10 = meanChromaSpread(sat10)
        let cm10 = meanChromaSpread(satM10)
        #expect(c5 > c0 * 1.25, "saturation +5 should significantly boost chroma (\(c5) vs \(c0))")
        #expect(c10 > c5 * 1.10, "saturation +10 should boost chroma further than +5 (\(c10) vs \(c5))")
        // CHROMA=(1/3) collapses pre-LUT RGB to exact neutral; Fuji's RA-4 paper LUT carries a slight neutral-axis paper tint (~4-5/255).
        let refMono = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(ht: .auto, sat: -9, facesOn: false, uo: 0), preferGPU: true)
        #expect(satM10 == refMono, "saturation -10 must match exact monochrome CHROMA matrix")
        #expect(cm10 < c0 * 0.35 && cm10 < 6.0, "saturation -10 should strongly desaturate toward Fuji paper neutral (\(cm10) vs \(c0))")

        // 4. FrontierLook presets (all 7) + Metal GPU vs CPU parity + directional behavior
        let allLooks = FrontierLook.allCases
        #expect(allLooks == [.standard, .soft, .hard, .portrait, .vivid, .highKey, .lowKey])
        var lookImgs: [FrontierLook: ImageU8] = [:]
        for look in allLooks {
            let s = FrontierRollSettings(faceDetector: false, underOver: .off, look: look)
            let ctrl = FrontierControls(adjust: nil, settings: s)
            let cpuL = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: ctrl, workers: 1, preferGPU: false)
            let gpuL = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: ctrl, workers: 1, preferGPU: true)
            var maxD = 0
            for i in 0..<cpuL.data.count {
                let d = abs(Int(cpuL.data[i]) - Int(gpuL.data[i]))
                if d > maxD { maxD = d }
            }
            #expect(maxD <= 1, "FrontierLook.\(look.rawValue) Metal vs CPU maxD=\(maxD)")
            lookImgs[look] = gpuL
        }
        #expect(lookImgs[.standard] == baseImg, "Standard look must match default Frontier baseline")
        for look in allLooks where look != .standard {
            #expect(lookImgs[look] != baseImg, "FrontierLook.\(look.rawValue) must visually differ from Standard")
        }
        #expect(meanChromaSpread(lookImgs[.vivid]!) > c0 * 1.10, "Vivid look should boost chroma over Standard")
        #expect(meanLuma(lookImgs[.highKey]!, cols: 0..<w) > meanLuma(baseImg, cols: 0..<w) + 3.0, "High-Key look should be brighter than Standard")
        #expect(meanLuma(lookImgs[.lowKey]!, cols: 0..<w) < meanLuma(baseImg, cols: 0..<w) - 3.0, "Low-Key look should be darker than Standard")

        // 5. Pro-DI Highlights & Shadows Color Balance + 3-zone Slopes (GPU parity + exact color direction)
        let proAdj = Adjust(
            highlightRed: 250,
            shadowBlue: 250,
            frontierShadowSlope: 30,
            frontierMidtoneSlope: -20,
            frontierHighlightSlope: 25
        )
        let proCtrl = FrontierControls(adjust: proAdj, settings: FrontierRollSettings(faceDetector: false, underOver: .off, look: .soft))
        let proCpu = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: proCtrl, workers: 1, preferGPU: false)
        let proGpu = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: proCtrl, workers: 1, preferGPU: true)
        var maxProD = 0
        for i in 0..<proCpu.data.count {
            let d = abs(Int(proCpu.data[i]) - Int(proGpu.data[i]))
            if d > maxProD { maxProD = d }
        }
        #expect(maxProD <= 1, "Pro-DI regamma Metal vs CPU maxD=\(maxProD)")

        func meanChannelDiff(_ u8: ImageU8, cols: Range<Int>, chA: Int, chB: Int) -> Double {
            var sum = 0.0
            var cnt = 0
            for r in 0..<u8.rows {
                for c in cols {
                    let b = (r * u8.cols + c) * 3
                    sum += Double(u8.data[b + chA]) - Double(u8.data[b + chB])
                    cnt += 1
                }
            }
            return sum / Double(max(cnt, 1))
        }
        let hiRedImg = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: Adjust(highlightRed: 400), settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        let shRedImg = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: Adjust(shadowRed: 400), settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        let shBlueImg = try roll.renderPreviewU8(frameIndex: 0, orientedPart: img, partHash: 2, controls: FrontierControls(adjust: Adjust(shadowBlue: 400), settings: FrontierRollSettings(faceDetector: false, underOver: .off)), preferGPU: true)
        if let bMin = brightCols.min(), let bMax = brightCols.max() {
            let baseRG = meanChannelDiff(baseImg, cols: bMin..<(bMax + 1), chA: 0, chB: 1)
            let hiRG = meanChannelDiff(hiRedImg, cols: bMin..<(bMax + 1), chA: 0, chB: 1)
            #expect(hiRG > baseRG + 2.0, "+highlightRed must make highlights redder (\(hiRG) vs \(baseRG))")
        }
        // Check shadow Pro-DI color balance across deep-shadow pixels (below STDTONE knot a5=339 -> 8-bit luma ~10..40)
        var baseShR = 0.0, shRedR = 0.0, baseShB = 0.0, shBlueB = 0.0, shCnt = 0
        for i in 0..<(h * w) {
            let r = Int(baseImg.data[i * 3]), g = Int(baseImg.data[i * 3 + 1]), b = Int(baseImg.data[i * 3 + 2])
            let luma = (r + g + b) / 3
            if luma >= 10 && luma <= 40 {
                baseShR += Double(r - g)
                shRedR += Double(Int(shRedImg.data[i * 3]) - Int(shRedImg.data[i * 3 + 1]))
                baseShB += Double(b - g)
                shBlueB += Double(Int(shBlueImg.data[i * 3 + 2]) - Int(shBlueImg.data[i * 3 + 1]))
                shCnt += 1
            }
        }
        #expect(shCnt > 0, "Synthetic ramp must contain deep-shadow pixels")
        #expect(shRedR / Double(shCnt) > baseShR / Double(shCnt) + 1.0, "+shadowRed must make shadows redder")
        #expect(shBlueB / Double(shCnt) > baseShB / Double(shCnt) + 0.3, "+shadowBlue must make shadows bluer")
    }

    @Test("engine: matrix_for falls back to section A backup")
    func engineMatrixForFallsBackToSectionABackup() throws {
        let buf = try FrontierTestHelpers.loadEepromFixture("F135-2233/eeprom_0x52_sectionA_primary.bin")
        let neg = try FrontierUnitMatrix.negMatrixSectionA(buf)
        let jRef = [3.0, 0.0, 0.0, 0.0, 3.0, 0.0, 0.0, 0.0, 3.0]
        let base = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
        let want = FrontierUnitMatrix.inputMatrix(neg: neg, base: base, jRef: jRef)

        let dir = try FrontierTestHelpers.makeTempDir(prefix: "fdia-sec-a")
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("corrupt".utf8).write(to: dir.appendingPathComponent("eeprom_0x52_sectionA_primary.bin"))
        try Data(buf).write(to: dir.appendingPathComponent("eeprom_0x52_sectionA_backup.bin"))

        let got = FrontierUnitMatrix.resolveNegMatrix(sidecarNegMatrix: nil, eepromDir: dir, base: base, jRef: jRef)
        #expect(got == want)
        #expect(got != base)
    }

    @Test("engine: matrix_for prefers scan neg_matrix")
    func engineMatrixForPrefersScanNegMatrix() throws {
        let buf = try FrontierTestHelpers.loadEepromFixture("F135-2233/eeprom_0x52_sectionA_primary.bin")
        let archiveNeg = try FrontierUnitMatrix.negMatrixSectionA(buf)
        var scanNeg = archiveNeg
        scanNeg[0][0] *= 1.1
        let jRef = [3.0, 0.0, 0.0, 0.0, 3.0, 0.0, 0.0, 0.0, 3.0]
        let base = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
        let wantScan = FrontierUnitMatrix.inputMatrix(neg: scanNeg, base: base, jRef: jRef)
        let wantArchive = FrontierUnitMatrix.inputMatrix(neg: archiveNeg, base: base, jRef: jRef)
        #expect(wantScan != wantArchive)

        let dir = try FrontierTestHelpers.makeTempDir(prefix: "fdia-scan-mat")
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(buf).write(to: dir.appendingPathComponent("eeprom_0x52_sectionA_primary.bin"))

        #expect(FrontierUnitMatrix.resolveNegMatrix(sidecarNegMatrix: scanNeg, eepromDir: nil, base: base, jRef: jRef) == wantScan)
        #expect(FrontierUnitMatrix.resolveNegMatrix(sidecarNegMatrix: scanNeg, eepromDir: dir, base: base, jRef: jRef) == wantScan)

        var bad = scanNeg
        bad[0][0] = .nan
        #expect(FrontierUnitMatrix.resolveNegMatrix(sidecarNegMatrix: bad, eepromDir: dir, base: base, jRef: jRef) == wantArchive)
    }

    @Test("engine: cold multiframe open and parallel export do not deadlock")
    func engineColdMultiframeDoesNotDeadlock() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let nFrames = 6
        let frames = (0..<nFrames).map { i in
            FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 98765 &+ UInt64(i))
        }
        let m = assets.profileMatrix(.pakonPcOni)
        let controls = FrontierControls(adjust: nil, settings: FrontierRollSettings())

        // 1. Open under outer parallelism + parallel renderExport with outer parallelism (workers: 1)
        let roll = try ParallelContext.withOuterParallelism {
            try FrontierRoll(assets: assets, frames: frames, matrix: m, recipe: .lib, classStage: true)
        }
        let group = DispatchGroup()
        let rendered = Mutex([Int](repeating: 0, count: nFrames))
        for i in 0..<nFrames {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                let out = try? ParallelContext.withOuterParallelism {
                    try roll.renderExport(frameIndex: i, orientedPart: frames[i], controls: controls, needU8: true, workers: 1)
                }
                if out != nil {
                    rendered.withLock { $0[i] = 1 }
                }
            }
        }
        #expect(group.wait(timeout: .now() + .seconds(30)) == .success)
        #expect(rendered.withLock { $0 } == [Int](repeating: 1, count: nFrames))

        // 2. Concurrent cold roll open + renderExport with inner workers: 2 (without outer parallelism)
        let coldRoll = try FrontierRoll(assets: assets, frames: frames, matrix: m, recipe: .lib, classStage: true)
        let g2 = DispatchGroup()
        let rendered2 = Mutex([Int](repeating: 0, count: nFrames))
        for i in 0..<nFrames {
            g2.enter()
            DispatchQueue.global().async {
                defer { g2.leave() }
                if (try? coldRoll.renderExport(frameIndex: i, orientedPart: frames[i], controls: controls, needU8: true, workers: 2)) != nil {
                    rendered2.withLock { $0[i] = 1 }
                }
            }
        }
        #expect(g2.wait(timeout: .now() + .seconds(30)) == .success)
        #expect(rendered2.withLock { $0 } == [Int](repeating: 1, count: nFrames))
    }

    @Test("engine: subset export reuse parity with full roll")
    func engineSubsetExportReuseParity() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frames = (0..<4).map { i in
            FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 54321 &+ UInt64(i))
        }
        let m = assets.profileMatrix(.pakonPcOni)
        let c = FrontierControls(adjust: nil, settings: FrontierRollSettings())

        // Fresh roll exporting all 4 frames in order
        let fullRoll = try FrontierRoll(assets: assets, frames: frames, matrix: m)
        let fullOutputs = try (0..<4).map { i in
            try fullRoll.renderExport(frameIndex: i, orientedPart: frames[i], controls: c, needU8: true, workers: 1)
        }

        // Reused preview roll: warm + preview frame 0 + releaseKept() + export subset [1, 3]
        let reusedRoll = try FrontierRoll(assets: assets, frames: frames, matrix: m)
        let cLevels = c.uoLevels()
        reusedRoll.warm(under: cLevels.0, over: cLevels.1)
        _ = try reusedRoll.renderPreviewU8(frameIndex: 0, orientedPart: frames[0], partHash: 1, controls: c)
        reusedRoll.releaseKept()
        let sub1 = try reusedRoll.renderExport(frameIndex: 1, orientedPart: frames[1], controls: c, needU8: true, workers: 1)
        let sub3 = try reusedRoll.renderExport(frameIndex: 3, orientedPart: frames[3], controls: c, needU8: true, workers: 1)
        #expect(sub1.0 == fullOutputs[1].0 && sub1.1 == fullOutputs[1].1)
        #expect(sub3.0 == fullOutputs[3].0 && sub3.1 == fullOutputs[3].1)
    }

    @Test("engine: preview post cache is byte-identical across all sliders and invalidates on crop edit")
    func enginePreviewPostCacheAcrossAllSliders() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frame = FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 77777)
        let m = assets.profileMatrix(.pakonPcOni)
        let roll = try FrontierRoll(assets: assets, frames: [frame], matrix: m)

        let sliders: [FrontierControls] = [
            FrontierControls(adjust: nil, settings: FrontierRollSettings()),
            FrontierControls(adjust: Adjust(brightness: 100), settings: FrontierRollSettings()),
            FrontierControls(adjust: Adjust(red: 100, green: -50, blue: 50), settings: FrontierRollSettings()),
            FrontierControls(adjust: Adjust(contrast: 100), settings: FrontierRollSettings()),
            FrontierControls(adjust: Adjust(saturation: 3), settings: FrontierRollSettings()),
            FrontierControls(adjust: Adjust(sharpness: 200), settings: FrontierRollSettings()),
            FrontierControls(adjust: Adjust(frontierHighlights: 25, frontierShadows: -20), settings: FrontierRollSettings()),
            FrontierControls(adjust: nil, settings: FrontierRollSettings(faceDetector: true, underOver: .off)),
            FrontierControls(adjust: nil, settings: FrontierRollSettings(faceDetector: false, underOver: .normal)),
        ]

        for c in sliders {
            let (_, uncachedU8) = try roll.renderExport(frameIndex: 0, orientedPart: frame, controls: c, needU8: true, workers: 1)
            let cachedU8 = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frame, partHash: 42, controls: c, workers: 3)
            #expect(cachedU8 == uncachedU8)
        }

        // Edited crop box with distinct partHash must miss cache and render fresh
        var editedData = frame.data
        for i in 0..<(frame.rows * frame.cols) {
            editedData[i] = min(editedData[i] &+ 3000, 55000)
        }
        let editedFrame = ImageU16(rows: frame.rows, cols: frame.cols, channels: 3, data: editedData)
        let c0 = FrontierControls(adjust: nil, settings: FrontierRollSettings())
        let orig = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frame, partHash: 42, controls: c0, workers: 3)
        let gotEdited = try roll.renderPreviewU8(frameIndex: 0, orientedPart: editedFrame, partHash: 43, controls: c0, workers: 3)
        let (_, wantEdited) = try roll.renderExport(frameIndex: 0, orientedPart: editedFrame, controls: c0, needU8: true, workers: 1)
        #expect(gotEdited == wantEdited)
        #expect(gotEdited != orig)
    }

    @Test("engine: preview workers 4 is byte-identical to workers 1")
    func enginePreviewWorkers4MatchesWorkers1() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frame = FrontierTestHelpers.syntheticU16Frame(rows: 667, cols: 1000, seed: 314159)
        let m = assets.profileMatrix(.pakonPcOni)
        let roll = try FrontierRoll(assets: assets, frames: [frame], matrix: m)

        for sharp in [Int64(0), Int64(3)] {
            let c = FrontierControls(ht: .auto, mhtH: 20, sharp: sharp)
            let p1 = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frame, partHash: UInt64(100 + sharp), controls: c, workers: 1)
            let p4 = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frame, partHash: UInt64(200 + sharp), controls: c, workers: 4)
            #expect(p1 == p4)
        }
    }

    @Test("engine: fused NpyArray open is bit-identical to ImageU16 open (with rotated crop)")
    func engineFusedNpyOpenIsBitIdenticalToImageU16Open() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frame0 = FrontierTestHelpers.syntheticU16Frame(rows: 400, cols: 600, seed: 987654321, lo: 300, span: 40000)
        // Rotated 600x400 frame packed inside a (1000, 600, 3) ribbon alongside 400x600 frame0
        let rotated = FrontierTestHelpers.rotateImageU16(frame0, rotK: 1) // 600x400
        let ribH = 1000
        let ribW = 600
        var ribData = [UInt16](repeating: 0, count: ribH * ribW * 3)
        ribData.replaceSubrange(0..<(400 * 600 * 3), with: frame0.data)
        for r in 0..<600 {
            let srcOff = r * 400 * 3
            let dstOff = (400 + r) * ribW * 3
            ribData.replaceSubrange(dstOff..<(dstOff + 400 * 3), with: rotated.data[srcOff..<(srcOff + 400 * 3)])
        }
        let ribbon = ImageU16(rows: ribH, cols: ribW, channels: 3, data: ribData)
        let npy = FrontierTestHelpers.makeNpyArray(from: ribbon)
        let boxes = [[0, 0, 400, 600], [400, 0, 1000, 400]]
        let m = assets.profileMatrix(.pakonPcOni)
        let c = FrontierControls()

        for recipe in [FrontierRoll.Recipe.lib, FrontierRoll.Recipe.old] {
            let rImg = try FrontierRoll(assets: assets, frames: [frame0, rotated], matrix: m, baseLevel: nil, recipe: recipe, classStage: true)
            let rNpy = try FrontierRoll(assets: assets, mappedRibbon: npy, boxes: boxes, matrix: m, baseLevel: nil, recipe: recipe, classStage: true)
            #expect(rNpy.light.white == rImg.light.white)
            #expect(rNpy.light.baseD == rImg.light.baseD)
            for (i, f) in [frame0, rotated].enumerated() {
                let s = FrontierTestHelpers.scanOf(f)
                let outImg = FrontierRender16.toUInt16(try rImg.renderFloat(frameIndex: i, scan: s, controls: c))
                let outNpy = FrontierRender16.toUInt16(try rNpy.renderFloat(frameIndex: i, scan: s, controls: c))
                #expect(outNpy == outImg)
            }
        }
    }

    @Test("engine: u16 density LUT render is bit-identical to scan renderFloat")
    func engineU16DensityLutRenderMatchesScan() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frame0 = FrontierTestHelpers.syntheticU16Frame(rows: 200, cols: 300, seed: 135792468, lo: 300, span: 45000)
        let frame1 = FrontierTestHelpers.rotateImageU16(frame0, rotK: 1)
        let m = assets.profileMatrix(.pakonPcOni)
        let roll = try FrontierRoll(assets: assets, frames: [frame0, frame1], matrix: m)
        let c = FrontierControls(ht: .auto, sharp: 2, uo: 2)

        for (i, f) in [frame0, frame1].enumerated() {
            let s = FrontierTestHelpers.scanOf(f)
            let ref = FrontierRender16.toUInt16(try roll.renderFloat(frameIndex: i, scan: s, controls: c))
            let u16 = FrontierRender16.toUInt16(try roll.renderFloatU16(frameIndex: i, raw: f.data, h: f.rows, w: f.cols, controls: c))
            #expect(u16 == ref)
        }
    }

    @Test("engine: releaseKept drops preview caches and renders identically")
    func engineReleaseKeptParity() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frame = FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 424242)
        let m = assets.profileMatrix(.pakonPcOni)
        let roll = try FrontierRoll(assets: assets, frames: [frame], matrix: m)
        let c = FrontierControls(adjust: nil, settings: FrontierRollSettings(faceDetector: true, underOver: .normal))

        let before = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frame, partHash: 1, controls: c, workers: 2)
        roll.releaseKept()
        let after = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frame, partHash: 1, controls: c, workers: 2)
        #expect(before == after)
    }

    // MARK: - Swift-specific FrontierRoll checks (baseK rotation, warm, LRU cap 3, preview vs export)

    @Test("FrontierRoll: fused NpyArray downscale (fb>1, fd>1) + all 4 baseK rotations match rotated ImageU16")
    func frontierRollFusedNpyAndAllBaseKRotations() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        // 305x2405 -> long = 2405: fb = round(2405/1500) = 2, fd = round(2405/375) = 6;
        // odd dimensions exercise remainder truncation in both areaMeanFromNpy(fb) and areaMean(fd/fb) across all 4 baseK rotations.
        let f0 = FrontierTestHelpers.syntheticU16Frame(rows: 305, cols: 2405, seed: 11111, lo: 400, span: 35000)
        let npy = FrontierTestHelpers.makeNpyArray(from: f0)
        let boxes = [[0, 0, 305, 2405]]
        let m = assets.profileMatrix(.pakonPcOni)
        let c = FrontierControls(adjust: nil, settings: FrontierRollSettings())

        // Also verify 305x2605 (long = 2605 -> fb = 2, fd = 7, fd % fb != 0, non-divisible dims) on baseK = 1
        let fOdd = FrontierTestHelpers.syntheticU16Frame(rows: 305, cols: 2605, seed: 22222, lo: 400, span: 35000)
        let npyOdd = FrontierTestHelpers.makeNpyArray(from: fOdd)
        let rOddNpy = try FrontierRoll(assets: assets, mappedRibbon: npyOdd, boxes: [[0, 0, 305, 2605]], baseK: 1, matrix: m, classStage: false)
        let rOddImg = try FrontierRoll(assets: assets, frames: [FrontierTestHelpers.rotateImageU16(fOdd, rotK: 1)], baseK: 0, matrix: m, classStage: false)
        #expect(rOddNpy.light.white == rOddImg.light.white)
        #expect(rOddNpy.light.baseD == rOddImg.light.baseD)

        for baseK in 0..<4 {
            let rNpy = try FrontierRoll(assets: assets, mappedRibbon: npy, boxes: boxes, baseK: baseK, matrix: m, classStage: false)
            let rot0 = FrontierTestHelpers.rotateImageU16(f0, rotK: baseK)
            let rImg = try FrontierRoll(assets: assets, frames: [rot0], baseK: 0, matrix: m, classStage: false)
            #expect(rNpy.light.white == rImg.light.white)
            #expect(rNpy.light.baseD == rImg.light.baseD)
            // Render a downscaled preview crop from rot0 to verify render parity after downscaled open
            let crop = ImageU16(rows: 120, cols: 160, channels: 3, data: Array(rot0.data[0..<(120 * 160 * 3)]))
            let outNpy = try rNpy.renderExport(frameIndex: 0, orientedPart: crop, controls: c, needU8: true, workers: 1)
            let outImg = try rImg.renderExport(frameIndex: 0, orientedPart: crop, controls: c, needU8: true, workers: 1)
            #expect(outNpy.0 == outImg.0 && outNpy.1 == outImg.1)
        }
    }

    @Test("FrontierRoll: warm() matches cold renderPreviewU8")
    func frontierRollWarmMatchesCold() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frames = [
            FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 3030),
            FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 4040),
        ]
        let m = assets.profileMatrix(.pakonPcOni)
        let cold = try FrontierRoll(assets: assets, frames: frames, matrix: m)
        let warmed = try FrontierRoll(assets: assets, frames: frames, matrix: m)
        var progressSteps = [String]()
        warmed.warm(under: 2, over: 2) { msg, _ in progressSteps.append(msg) }
        #expect(!progressSteps.isEmpty)

        let c = FrontierControls(adjust: nil, settings: FrontierRollSettings(faceDetector: true, underOver: .normal))
        let coldU8 = try cold.renderPreviewU8(frameIndex: 1, orientedPart: frames[1], partHash: 9, controls: c)
        let warmU8 = try warmed.renderPreviewU8(frameIndex: 1, orientedPart: frames[1], partHash: 9, controls: c)
        #expect(warmU8 == coldU8)
    }

    @Test("FrontierRoll: post16Cache LRU cap 3 evicts least recently used entry")
    func frontierRollPost16CacheLruCap3() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frameA = FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 1001, lo: 5000, span: 15000)
        let frameB = FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 9009, lo: 15000, span: 20000)
        let m = assets.profileMatrix(.pakonPcOni)
        let roll = try FrontierRoll(assets: assets, frames: [frameA], matrix: m)
        let c = FrontierControls(adjust: nil, settings: FrontierRollSettings())

        let expectedA = try roll.renderExport(frameIndex: 0, orientedPart: frameA, controls: c, needU8: true, workers: 1).1
        let expectedB = try roll.renderExport(frameIndex: 0, orientedPart: frameB, controls: c, needU8: true, workers: 1).1
        #expect(expectedA != expectedB)

        // Populate 3 cache slots with hashes 10, 20, 30
        _ = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frameA, partHash: 10, controls: c)
        _ = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frameA, partHash: 20, controls: c)
        _ = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frameA, partHash: 30, controls: c)

        // Touch hash 10 so hash 20 becomes the LRU entry
        _ = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frameB, partHash: 10, controls: c)
        // Insert hash 40 -> should evict hash 20 while keeping hash 10 cached
        _ = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frameA, partHash: 40, controls: c)

        // Query hash 10 with frameB pixels: cache hit returns expectedA (frameA's cached post codes)
        let hit10 = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frameB, partHash: 10, controls: c)
        #expect(hit10 == expectedA)

        // Query hash 20 with frameB pixels: cache miss recomputes from frameB and returns expectedB
        let miss20 = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frameB, partHash: 20, controls: c)
        #expect(miss20 == expectedB)
    }

    @Test("FrontierRoll: renderPreviewU8 matches renderExport U8 across sliders")
    func frontierRollPreviewMatchesExportU8() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let frame = FrontierTestHelpers.syntheticU16Frame(rows: 80, cols: 120, seed: 8080)
        let m = assets.profileMatrix(.pakonPcOni)
        let roll = try FrontierRoll(assets: assets, frames: [frame], matrix: m)

        let cases = [
            FrontierControls(adjust: Adjust(), settings: FrontierRollSettings()),
            FrontierControls(adjust: Adjust(red: 40, brightness: -20, contrast: 30, sharpness: 133, saturation: -3, frontierHighlights: 15, frontierShadows: -25), settings: FrontierRollSettings(faceDetector: false, underOver: .strong)),
        ]
        for (idx, c) in cases.enumerated() {
            let pv = try roll.renderPreviewU8(frameIndex: 0, orientedPart: frame, partHash: UInt64(500 + idx), controls: c)
            let (_, exp) = try roll.renderExport(frameIndex: 0, orientedPart: frame, controls: c, needU8: true)
            #expect(pv == exp)
        }
    }

    // MARK: - parity.rs (1; gated by PAKON_FDIA_PARITY)

    @Test("parity: parity_with_fdia_port (skipped unless PAKON_FDIA_PARITY set)")
    func parityWithFdiaPort() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["PAKON_FDIA_PARITY"], !dirPath.isEmpty else {
            return
        }
        let dir = URL(fileURLWithPath: dirPath)
        let metaData = try Data(contentsOf: dir.appendingPathComponent("meta.json"))
        let meta = try JSONSerialization.jsonObject(with: metaData) as! [String: Any]
        let assets = try FrontierTestHelpers.loadSharedAssets()

        let isExtended = meta["roll_files"] != nil
        let fileArr = (meta["roll_files"] ?? meta["frames"]) as! [[String: Any]]
        var scans = [FrontierRoll.Scan]()
        for f in fileArr {
            let path = f["path"] as! String
            let hdr = f["header"] as? [Int]
            let w = (hdr?.count ?? 0) >= 3 ? hdr![0] : 3000
            let h = (hdr?.count ?? 0) >= 3 ? hdr![1] : 2000
            let off = (hdr?.count ?? 0) >= 3 ? hdr![2] : 16
            let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
            var lin = [Double](repeating: 0.0, count: w * h * 3)
            bytes.withUnsafeBytes { raw in
                let base = raw.baseAddress!.advanced(by: off)
                for c in 0..<3 {
                    for i in 0..<(w * h) {
                        let u = base.loadUnaligned(fromByteOffset: (c * w * h + i) * 2, as: UInt16.self)
                        lin[i * 3 + c] = FrontierRoll.linFromTlx(u)
                    }
                }
            }
            scans.append(FrontierRoll.Scan(lin: lin, h: h, w: w))
        }

        let recipe: FrontierRoll.Recipe = (meta["recipe"] as? String == "lib") ? .lib : .old
        let classStage = (meta["class_stage"] as? Bool) ?? false
        let facesOn = (meta["faces"] as? Bool) ?? false
        let uo = UInt8((meta["uo"] as? Int) ?? 0)
        let uoUnder = (meta["uo_under"] as? Int).map { UInt8($0) }
        let uoOver = (meta["uo_over"] as? Int).map { UInt8($0) }
        let baseMode = (meta["base_mode"] as? Bool) ?? false
        let tag = try #require(meta["tag"] as? String)
        let scannerStr = try #require(meta["scanner"] as? String)
        let profile = try #require(FrontierProfile.parse(scannerStr))
        #expect(assets.hasProfile(profile))
        let baseDensity = meta["base_density"] as? [Double]
        let baseOpts = FrontierRoll.BaseOpts(profile: profile, baseMode: baseMode, fit: tag, baseDensity: baseDensity)

        let frames = scans.map { s in
            ImageU16(rows: s.h, cols: s.w, channels: 3, data: s.lin.map { v in
                UInt16(min(max((v * 65535.0 / 4.0) * 4.0 + 300.0, 0.0), 65535.0))
            })
        }
        let m = assets.profileMatrix(profile)
        let roll = try FrontierRoll(assets: assets, frames: frames, matrix: m, baseLevel: nil, recipe: recipe, classStage: classStage, base: baseOpts)

        if let expectedWhite = meta["white"] as? [Double] {
            for (g, w) in zip(roll.light.white, expectedWhite) { #expect(abs(g - w) < 1e-6) }
        }
        if let expectedBaseD = meta["base_d"] as? [Double] {
            for (g, w) in zip(roll.light.baseD, expectedBaseD) { #expect(abs(g - w) < 1e-6) }
        }

        let u = uoUnder ?? uo
        let o = uoOver ?? uo
        let c0 = FrontierControls(ht: .flags, facesOn: facesOn, uo: u, uoUnder: uoUnder, uoOver: uoOver)

        if classStage && isExtended {
            let clsOff = try #require(try roll.clsOff())
            let fr = try #require(try roll.faceRoll())
            #expect(clsOff.count == scans.count)
            #expect(fr.on.count == scans.count)
        }
        let ff = try roll.ffFor(facesOn: facesOn)
        #expect(ff.count == scans.count)
        let uoFrames = try roll.uoCompFor(under: u, over: o, facesOn: facesOn)

        let info = meta["info"] as! [String: Any]
        for k in info.keys {
            let idx = Int(k)! - 1
            let npy = try Npy.mapRead(dir.appendingPathComponent("r16_\(k).npy"))
            let want = try npy.readCropU16(r0: 0, c0: 0, r1: npy.shape[0], c1: npy.shape[1]).data
            let got = FrontierRender16.toUInt16(try roll.renderFloat(frameIndex: idx, scan: scans[idx], controls: c0))
            #expect(got == want)

            if (u > 0 || o > 0 || baseMode) && isExtended {
                if let uf = uoFrames?[idx], let pf = info[k] as? [String: Any], let wantWords = pf["uo_words"] as? [Int64] {
                    #expect(uf.words == wantWords)
                }
                if let taFlags = try roll.htTable(frameIndex: idx, controls: c0) {
                    #expect(taFlags.count == 1024)
                }
                let cAuto = FrontierControls(ht: .auto, facesOn: facesOn, uo: u, uoUnder: uoUnder, uoOver: uoOver)
                if let taAuto = try roll.htTable(frameIndex: idx, controls: cAuto) {
                    #expect(taAuto.count == 1024)
                }
                let gotAuto = FrontierRender16.toUInt16(try roll.renderFloat(frameIndex: idx, scan: scans[idx], controls: cAuto))
                #expect(gotAuto.count == want.count)
            }
        }
    }
}

@Suite("Frontier Environment Variable Behavior", .serialized, .frontierEnvWriter)
struct FrontierEnvironmentTests {

    @Test("engine: base_mode_env and profile")
    func engineBaseModeEnvAndProfile() throws {
        try FrontierTestHelpers.withEnv(["PAKON_FDIA_BASE_MODE": nil]) {
            #expect(FrontierRoll.baseModeEnv() == nil)
            for (v, b) in [("1", true), ("ON", true), ("0", false), ("off", false), ("", nil), ("x", nil)] as [(String, Bool?)] {
                setenv("PAKON_FDIA_BASE_MODE", v, 1)
                #expect(FrontierRoll.baseModeEnv() == b)
            }
            #expect([true, false].map { FrontierProfile.pakonPcOni.fitTag(baseMode: $0) } == ["pconi_base", "pconi_base"])
            #expect(FrontierProfile.pakonPcOni.defaultBaseMode())

            if FrontierTestHelpers.assetsAvailable {
                let a = try FrontierTestHelpers.loadSharedAssets()
                unsetenv("PAKON_FDIA_BASE_MODE")
                let b = FrontierRoll.BaseOpts.fromEnv(a)
                if a.hasProfile(.pakonPcOni) {
                    #expect(b.profile == .pakonPcOni && b.baseMode)
                    #expect(a.profileNegaK(.pakonPcOni) != a.negaK)
                    #expect(try a.fit(tag: "pconi_base").tag == "pconi_base")
                }
                if let n = try FrontierTestHelpers.loadAssetsWithout(dropping: "fit_pconi_base.json") {
                    #expect(!n.hasProfile(.pakonPcOni))
                    let nb = FrontierRoll.BaseOpts.fromEnv(n)
                    #expect(nb.profile == .pakonPcOni)
                    do {
                        _ = try n.fit(tag: nb.profile.fitTag(baseMode: nb.baseMode))
                        Issue.record("Expected missing fit_pconi_base.json error")
                    } catch {
                        #expect(error.localizedDescription.contains("fit_pconi_base.json"))
                    }
                }
            }
        }
    }

    @Test("engine: leader_env and open behavior")
    func engineLeaderEnvAndOpenBehavior() throws {
        try FrontierTestHelpers.withEnv(["PAKON_FDIA_LEADER": nil]) {
            #expect(FrontierRoll.leaderOn())
            for v in ["1", "true", "TRUE", "yes", "on"] {
                setenv("PAKON_FDIA_LEADER", v, 1)
                #expect(FrontierRoll.leaderOn())
            }
            for v in ["0", "false", "FALSE", "off", " OFF ", " 0 "] {
                setenv("PAKON_FDIA_LEADER", v, 1)
                #expect(!FrontierRoll.leaderOn())
            }

            #expect(FrontierRoll.leaderBaseLevel(nil, enabled: true) == nil)
            #expect(FrontierRoll.leaderBaseLevel([30000.0, 25000.0, 24000.0], enabled: false) == nil)
            #expect(FrontierRoll.leaderBaseLevel([30000.0, 25000.0, 24000.0], enabled: true) != nil)
            #expect(FrontierRoll.leaderBaseLevel([0.0, 25000.0, 24000.0], enabled: true) == nil)
            #expect(FrontierRoll.leaderBaseLevel([300.0, 25000.0, 24000.0], enabled: true) == nil)
            #expect(FrontierRoll.leaderBaseLevel([.nan, 25000.0, 24000.0], enabled: true) == nil)

            if FrontierTestHelpers.assetsAvailable {
                let assets = try FrontierTestHelpers.loadSharedAssets()
                let frame = FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 12345)
                let m = assets.profileMatrix(.pakonPcOni)
                let c = FrontierControls()

                unsetenv("PAKON_FDIA_LEADER")
                let rNone = try FrontierRoll(assets: assets, frames: [frame], matrix: m, leader: nil)
                let outNone = try rNone.renderExport(frameIndex: 0, orientedPart: frame, controls: c, needU8: false).0

                let validLeader = [32000.0, 28000.0, 27000.0]
                let rLdr = try FrontierRoll(assets: assets, frames: [frame], matrix: m, leader: validLeader)
                let outLdr = try rLdr.renderExport(frameIndex: 0, orientedPart: frame, controls: c, needU8: false).0
                #expect(outLdr != outNone)

                setenv("PAKON_FDIA_LEADER", "0", 1)
                let rOptOut = try FrontierRoll(assets: assets, frames: [frame], matrix: m, leader: validLeader)
                let outOptOut = try rOptOut.renderExport(frameIndex: 0, orientedPart: frame, controls: c, needU8: false).0
                #expect(outOptOut == outNone)

                unsetenv("PAKON_FDIA_LEADER")
                for bad in [[64300.0, 25000.0, 24000.0], [4000.0, 4000.0, 4000.0], [0.0, 0.0, 0.0]] {
                    let rBad = try FrontierRoll(assets: assets, frames: [frame], matrix: m, leader: bad)
                    let outBad = try rBad.renderExport(frameIndex: 0, orientedPart: frame, controls: c, needU8: false).0
                    #expect(outBad == outNone)
                }
            }
        }
    }

    @Test("engine: open_gate_env and open behavior")
    func engineOpenGateEnvAndOpenBehavior() throws {
        try FrontierTestHelpers.withEnv(["PAKON_FDIA_OPEN_GATE": nil, "PAKON_FDIA_LEADER": nil]) {
            #expect(!FrontierRoll.openGateOn())
            for v in ["0", "false", "off", "no", ""] {
                setenv("PAKON_FDIA_OPEN_GATE", v, 1)
                #expect(!FrontierRoll.openGateOn())
            }
            for v in ["1", "true", "TRUE", "yes", "on", " ON "] {
                setenv("PAKON_FDIA_OPEN_GATE", v, 1)
                #expect(FrontierRoll.openGateOn())
            }

            if FrontierTestHelpers.assetsAvailable {
                let assets = try FrontierTestHelpers.loadSharedAssets()
                let frame = FrontierTestHelpers.syntheticU16Frame(rows: 64, cols: 96, seed: 24680, lo: 5000, span: 22000)
                let m = assets.profileMatrix(.pakonPcOni)
                let c = FrontierControls()
                let dutyRatio = [527.0 / 378.0, 590.0 / 235.0, 420.0 / 81.0]
                let leader = [28000.0, 26000.0, 26000.0]

                unsetenv("PAKON_FDIA_OPEN_GATE")
                let rNoDuty = try FrontierRoll(assets: assets, frames: [frame], matrix: m, leader: leader, dutyRatio: nil)
                let outNoDuty = try rNoDuty.renderExport(frameIndex: 0, orientedPart: frame, controls: c, needU8: false).0
                let rOff = try FrontierRoll(assets: assets, frames: [frame], matrix: m, leader: leader, dutyRatio: dutyRatio)
                let outOff = try rOff.renderExport(frameIndex: 0, orientedPart: frame, controls: c, needU8: false).0
                #expect(outOff == outNoDuty)

                setenv("PAKON_FDIA_OPEN_GATE", "1", 1)
                let rOn = try FrontierRoll(assets: assets, frames: [frame], matrix: m, leader: leader, dutyRatio: dutyRatio)
                let outOn = try rOn.renderExport(frameIndex: 0, orientedPart: frame, controls: c, needU8: false).0
                #expect(outOn.data.count == frame.data.count)

                let rBad = try FrontierRoll(assets: assets, frames: [frame], matrix: m, leader: leader, dutyRatio: [0.0, 2.0, 5.0])
                let outBad = try rBad.renderExport(frameIndex: 0, orientedPart: frame, controls: c, needU8: false).0
                #expect(outBad == outNoDuty)
            }
        }
    }

    @Test("SingleFlight deduplicates concurrent work and wakes waiters cleanly on thrown errors")
    func singleFlightConcurrentDeduplicationAndErrorWakeup() throws {
        let sf = SingleFlight<String>()
        let cached = Mutex<[String: Int]>([:])
        let computeCount = Atomic<Int>(0)
        let activeCount = Atomic<Int>(0)
        let maxConcurrent = Atomic<Int>(0)

        let workerCount = 8
        let results = Mutex<[Int]>([])
        DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
            let value = sf.withClaim("shared-key") {
                if let hit = cached.withLock({ $0["shared-key"] }) {
                    return hit
                }
                let (_, cur) = activeCount.wrappingAdd(1, ordering: .acquiringAndReleasing)
                while true {
                    let prevMax = maxConcurrent.load(ordering: .relaxed)
                    if cur <= prevMax { break }
                    if maxConcurrent.compareExchange(expected: prevMax, desired: cur, ordering: .relaxed).exchanged {
                        break
                    }
                }
                usleep(10_000)
                _ = computeCount.wrappingAdd(1, ordering: .relaxed)
                cached.withLock { $0["shared-key"] = 777 }
                _ = activeCount.wrappingSubtract(1, ordering: .acquiringAndReleasing)
                return 777
            }
            results.withLock { $0.append(value) }
        }

        #expect(computeCount.load(ordering: .relaxed) == 1)
        #expect(maxConcurrent.load(ordering: .relaxed) == 1)
        #expect(results.withLock { $0 } == [Int](repeating: 777, count: workerCount))

        // Error wakeup & retry: a failing first claimant must release the key so peers wake up and succeed.
        struct TransientError: Error {}
        let attempts = Atomic<Int>(0)
        let successes = Atomic<Int>(0)
        let failures = Atomic<Int>(0)
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            do {
                let v: Int = try sf.withClaim("flaky-key") {
                    let (prev, _) = attempts.wrappingAdd(1, ordering: .acquiringAndReleasing)
                    if prev == 0 {
                        usleep(5_000)
                        throw TransientError()
                    }
                    return 42
                }
                if v == 42 {
                    _ = successes.wrappingAdd(1, ordering: .relaxed)
                }
            } catch is TransientError {
                _ = failures.wrappingAdd(1, ordering: .relaxed)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
        #expect(failures.load(ordering: .relaxed) == 1)
        #expect(successes.load(ordering: .relaxed) == 3)
    }

    @Test("FrontierAssets.shared deduplicates concurrent loads and recovers cleanly on invalid directory")
    func frontierAssetsSharedConcurrentAndErrorRecovery() {
        FrontierTestHelpers.withEnv(["PAKON_FDIA_DIR": nil]) {
            let invalidRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("pakon-fdia-invalid-\(UUID().uuidString)")
            let failCount = Atomic<Int>(0)
            DispatchQueue.concurrentPerform(iterations: 6) { _ in
                do {
                    _ = try FrontierAssets.shared(repoRoot: invalidRoot)
                    Issue.record("Expected FrontierAssets.shared to fail for nonexistent directory")
                } catch {
                    _ = failCount.wrappingAdd(1, ordering: .relaxed)
                }
            }
            #expect(failCount.load(ordering: .relaxed) == 6)

            // Retry after concurrent failures must also fail promptly (no stuck in-flight key)
            #expect(throws: Error.self) {
                _ = try FrontierAssets.shared(repoRoot: invalidRoot)
            }

            // Concurrent valid loads return the exact same cached FrontierAssets instance
            if FrontierTestHelpers.assetsAvailable {
                let loaded = Mutex<[ObjectIdentifier]>([])
                DispatchQueue.concurrentPerform(iterations: 8) { _ in
                    if let assets = try? FrontierAssets.shared(repoRoot: TestFixtures.repoRoot) {
                        loaded.withLock { $0.append(ObjectIdentifier(assets)) }
                    }
                }
                let ids = loaded.withLock { $0 }
                #expect(ids.count == 8)
                #expect(Set(ids).count == 1)
            }
        }
    }
}
}
