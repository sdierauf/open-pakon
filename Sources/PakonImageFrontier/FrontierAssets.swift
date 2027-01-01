import CryptoKit
import Foundation
import Synchronization

public enum FrontierProfile: String, Sendable, Equatable, CaseIterable {
    case pakonPcOni = "pakon-pc-oni"

    public static func parse(_ s: String) -> FrontierProfile? {
        FrontierProfile(rawValue: s.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public var name: String { rawValue }

    public func defaultBaseMode() -> Bool { true }

    public func fitTag(baseMode: Bool) -> String {
        switch self {
        case .pakonPcOni: return "pconi_base"
        }
    }
}

public struct FrontierFitData: Sendable {
    public var tag: String
    public var x: [Double]
    public var cap: Double?
    public var onePass: Bool
    public var sDark: Double?

    public init(tag: String, x: [Double], cap: Double? = nil, onePass: Bool = false, sDark: Double? = nil) {
        self.tag = tag
        self.x = x
        self.cap = cap
        self.onePass = onePass
        self.sDark = sDark
    }

    public func onePassParams() -> FrontierOnePass? {
        guard onePass else { return nil }
        return FrontierOnePass(sBright: x[9], sDark: sDark ?? x[9], beta: x[20], densBias: 0.0)
    }

    public func fujiExposure() -> FrontierFitData {
        var f = self
        f.x[9] = 1.0
        f.x[20] = 0.0
        f.sDark = 1.0
        f.tag = "\(tag)_fuji"
        return f
    }
}

private struct ManifestFileEntry: Decodable {
    let size: Int
    let sha256: String
}

private struct CubeScalarEntry: Decodable {
    let n1: Int64
    let outmax: Double
}

private struct ManifestScalars: Decodable {
    let c3d_f: CubeScalarEntry
    let out_f: CubeScalarEntry
    let prescan_long: Int
    let base_pct: Double
    let codes_per_d: Double
}

private struct ManifestJson: Decodable {
    let format: UInt32
    let fdia_port: String?
    let files: [String: ManifestFileEntry]
    let scalars: ManifestScalars
}

private struct ManifestUoJson: Decodable {
    let format: UInt32
    let fdia_port: String?
    let det_long: Int
    let base_long: Int
    let files: [String: ManifestFileEntry]
}

private struct FitFileJson: Decodable {
    let tag: String
    let x: [Double]
    let cap: Double?
    let mode_a: String?
    let s_dark: Double?
}

public final class FrontierUoAssets: Sendable {
    public let clsData: FrontierClsData
    public let uoShort: FrontierUoData
    public let uoLong: FrontierUoData
    public let cascadeProgram: FrontierCascadeProgram
    public let cascadeImage: [UInt8]
    public let verifyTables: FrontierVerifyTables
    public let poseBox: FrontierPoseBox
    public let convLut: [UInt8]
    public let detLong: Int
    public let baseLong: Int

    private static let uoFiles: Set<String> = [
        "nega_ref_full.bin",
        "nega_awb.bin",
        "tbl_36054.bin",
        "tbl.bin",
        "par.bin",
        "conv_lut.bin",
        "cascade_program.bin",
        "cascade_image.bin",
        "verify_blob.bin",
    ]

    public init(
        clsData: FrontierClsData,
        uoShort: FrontierUoData,
        uoLong: FrontierUoData,
        cascadeProgram: FrontierCascadeProgram,
        cascadeImage: [UInt8],
        verifyTables: FrontierVerifyTables,
        poseBox: FrontierPoseBox,
        convLut: [UInt8],
        detLong: Int,
        baseLong: Int
    ) {
        self.clsData = clsData
        self.uoShort = uoShort
        self.uoLong = uoLong
        self.cascadeProgram = cascadeProgram
        self.cascadeImage = cascadeImage
        self.verifyTables = verifyTables
        self.poseBox = poseBox
        self.convLut = convLut
        self.detLong = detLong
        self.baseLong = baseLong
    }

    public func uoData(rollCount: Int) -> FrontierUoData {
        rollCount >= 13 ? uoLong : uoShort
    }

    public func faces() -> FrontierFaces {
        FrontierFaces(prog: (cascadeProgram, cascadeImage), vt: verifyTables, pb: poseBox)
    }

    public static func load(dir: URL, negaAe: [UInt8]) throws -> FrontierUoAssets {
        let mp = dir.appendingPathComponent("manifest_uo.json")
        let mpData: Data
        do {
            mpData = try Data(contentsOf: mp)
        } catch {
            throw FrontierError.assetLoadFailed("\(mp.path): \(error.localizedDescription)")
        }
        let m: ManifestUoJson
        do {
            m = try JSONDecoder().decode(ManifestUoJson.self, from: mpData)
        } catch {
            throw FrontierError.assetLoadFailed("\(mp.path): \(error.localizedDescription)")
        }
        guard m.format == 1 else {
            throw FrontierError.assetLoadFailed("\(mp.path): format \(m.format) (this build reads 1)")
        }
        let read: (String) throws -> [UInt8] = { name in
            try FrontierAssets.readVerified(dir: dir, files: m.files, name: name)
        }
        let negaRefFull = try read("nega_ref_full.bin")
        let negaAwb = try read("nega_awb.bin")
        let tbl36054 = try read("tbl_36054.bin")
        let tbl = try read("tbl.bin")
        let par = try read("par.bin")
        let convLut = try read("conv_lut.bin")
        guard convLut.count == 4096 else {
            throw FrontierError.assetLoadFailed("conv_lut.bin: \(convLut.count) bytes, expected 4096")
        }
        let cascadeProgramBytes = try read("cascade_program.bin")
        let cascadeImage = try read("cascade_image.bin")
        let verifyBlob = try read("verify_blob.bin")
        for name in m.files.keys.sorted() where !uoFiles.contains(name) {
            _ = try read(name)
        }
        let clsData = try FrontierClsData(
            negaRefFull: negaRefFull,
            negaAe: negaAe,
            tbl36054: tbl36054,
            par: par,
            tbl: tbl
        )
        let uoShort = try FrontierUoData(
            negaRefFull: negaRefFull,
            negaAe: negaAe,
            negaAwb: negaAwb,
            tbl: tbl36054,
            par: par
        )
        let uoLong = try FrontierUoData(
            negaRefFull: negaRefFull,
            negaAe: negaAe,
            negaAwb: negaAwb,
            tbl: tbl,
            par: par
        )
        let cascadeProgram = try FrontierCascadeProgram.decode(cascadeProgramBytes)
        let verifyTables = try FrontierVerifyTables.decode(verifyBlob)
        let poseBox = try FrontierSearch.poseBox(cascadeImage)
        return FrontierUoAssets(
            clsData: clsData,
            uoShort: uoShort,
            uoLong: uoLong,
            cascadeProgram: cascadeProgram,
            cascadeImage: cascadeImage,
            verifyTables: verifyTables,
            poseBox: poseBox,
            convLut: convLut,
            detLong: m.det_long,
            baseLong: m.base_long
        )
    }
}

public final class FrontierAssets: Sendable {
    public let dir: URL
    public let fdiaPort: String
    public let fuji: FrontierFuji
    public let htTbl: [UInt8]
    public let mht: [Int64]
    public let stdtone: [[Int64]]
    public let negaK: [Int64]
    public let negaKOld: [Int64]?
    public let negaGain: [Double]
    public let matrixPakon: [Double]
    public let matrixPakonPc: [Double]?
    public let c41Base: [Double]
    public let unitRefJacobian: [Double]
    public let c3dF: FrontierFloatCube
    public let outF: FrontierFloatCube
    public let sharpStatic: [UInt8]
    public let pconiBase: FrontierFitData?
    public let prescanLong: Int
    public let basePct: Double
    public let codesPerD: Double
    public let uo: FrontierUoAssets?

    private final class LoadInFlight: @unchecked Sendable {
        private let cond = NSCondition()
        private var keys = Set<String>()

        func withClaim<T>(_ key: String, _ body: () throws -> T) rethrows -> T {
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

    private static let cache = Mutex<[String: FrontierAssets]>([:])
    private static let inFlight = LoadInFlight()

    public init(
        dir: URL,
        fdiaPort: String,
        fuji: FrontierFuji,
        htTbl: [UInt8],
        mht: [Int64],
        stdtone: [[Int64]],
        negaK: [Int64],
        negaKOld: [Int64]?,
        negaGain: [Double],
        matrixPakon: [Double],
        matrixPakonPc: [Double]?,
        c41Base: [Double],
        unitRefJacobian: [Double],
        c3dF: FrontierFloatCube,
        outF: FrontierFloatCube,
        sharpStatic: [UInt8],
        pconiBase: FrontierFitData?,
        prescanLong: Int,
        basePct: Double,
        codesPerD: Double,
        uo: FrontierUoAssets?
    ) {
        self.dir = dir
        self.fdiaPort = fdiaPort
        self.fuji = fuji
        self.htTbl = htTbl
        self.mht = mht
        self.stdtone = stdtone
        self.negaK = negaK
        self.negaKOld = negaKOld
        self.negaGain = negaGain
        self.matrixPakon = matrixPakon
        self.matrixPakonPc = matrixPakonPc
        self.c41Base = c41Base
        self.unitRefJacobian = unitRefJacobian
        self.c3dF = c3dF
        self.outF = outF
        self.sharpStatic = sharpStatic
        self.pconiBase = pconiBase
        self.prescanLong = prescanLong
        self.basePct = basePct
        self.codesPerD = codesPerD
        self.uo = uo
    }

    public func hasProfile(_ p: FrontierProfile) -> Bool {
        switch p {
        case .pakonPcOni:
            return matrixPakonPc != nil && pconiBase != nil && negaKOld != nil
        }
    }

    public func profileInputsMissing(_ p: FrontierProfile) -> [String] {
        var missing = [String]()
        if matrixPakonPc == nil { missing.append("matrix_pakon_pc.f64") }
        if p == .pakonPcOni && negaKOld == nil { missing.append("nega_k_old.i64") }
        return missing
    }

    public func profileNegaK(_ p: FrontierProfile) -> [Int64] {
        switch p {
        case .pakonPcOni:
            return negaKOld ?? negaK
        }
    }

    public func profileMatrix(_ p: FrontierProfile) -> [Double] {
        matrixPakonPc ?? matrixPakon
    }

    public func fit(tag: String) throws -> FrontierFitData {
        switch tag {
        case "pconi_base":
            guard let pconiBase else {
                throw FrontierError.assetLoadFailed("FDIA: fit \(tag) requested but the bundle has no fit_pconi_base.json")
            }
            return pconiBase
        default:
            throw FrontierError.assetLoadFailed("FDIA: unknown fit \"\(tag)\" (expected pconi_base)")
        }
    }

    public static func defaultDir(repoRoot: URL) -> URL {
        if let env = ProcessInfo.processInfo.environment["PAKON_FDIA_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        return repoRoot.appendingPathComponent("oem/fdia")
    }

    public static func isAvailable(repoRoot: URL) -> Bool {
        (try? shared(repoRoot: repoRoot)) != nil
    }

    public static func shared(repoRoot: URL) throws -> FrontierAssets {
        let dir = defaultDir(repoRoot: repoRoot)
        let key = dir.standardizedFileURL.path
        if let existing = cache.withLock({ $0[key] }) {
            return existing
        }
        return try inFlight.withClaim(key) {
            if let existing = cache.withLock({ $0[key] }) {
                return existing
            }
            let loaded = try load(dir: dir)
            cache.withLock { $0[key] = loaded }
            return loaded
        }
    }

    fileprivate static func readVerified(dir: URL, files: [String: ManifestFileEntry], name: String) throws -> [UInt8] {
        guard let entry = files[name] else {
            throw FrontierError.assetLoadFailed("bundle \(dir.path): no \(name) in the manifest")
        }
        let url = dir.appendingPathComponent(name)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw FrontierError.assetLoadFailed("\(url.path): \(error.localizedDescription)")
        }
        let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if data.count != entry.size || hex != entry.sha256 {
            throw FrontierError.assetLoadFailed("\(url.path): size or sha256 differs from the manifest")
        }
        return [UInt8](data)
    }

    private static func decodeInt64LE(_ bytes: [UInt8], name: String) throws -> [Int64] {
        guard bytes.count % 8 == 0 else {
            throw FrontierError.invalidData("\(name): \(bytes.count) bytes is not a multiple of 8")
        }
        var out = [Int64]()
        out.reserveCapacity(bytes.count / 8)
        for i in stride(from: 0, to: bytes.count, by: 8) {
            var v: UInt64 = 0
            for b in 0..<8 {
                v |= UInt64(bytes[i + b]) << (b * 8)
            }
            out.append(Int64(bitPattern: v))
        }
        return out
    }

    private static func decodeDoubleLE(_ bytes: [UInt8], name: String) throws -> [Double] {
        guard bytes.count % 8 == 0 else {
            throw FrontierError.invalidData("\(name): \(bytes.count) bytes is not a multiple of 8")
        }
        var out = [Double]()
        out.reserveCapacity(bytes.count / 8)
        for i in stride(from: 0, to: bytes.count, by: 8) {
            var v: UInt64 = 0
            for b in 0..<8 {
                v |= UInt64(bytes[i + b]) << (b * 8)
            }
            out.append(Double(bitPattern: v))
        }
        return out
    }

    private static func checkCount<T>(_ arr: [T], expected: Int, name: String) throws -> [T] {
        guard arr.count == expected else {
            throw FrontierError.invalidData("\(name): \(arr.count) values, expected \(expected)")
        }
        return arr
    }

    public static func load(dir: URL) throws -> FrontierAssets {
        let mp = dir.appendingPathComponent("manifest.json")
        let mpData: Data
        do {
            mpData = try Data(contentsOf: mp)
        } catch {
            throw FrontierError.assetLoadFailed("\(mp.path): \(error.localizedDescription)")
        }
        let m: ManifestJson
        do {
            m = try JSONDecoder().decode(ManifestJson.self, from: mpData)
        } catch {
            throw FrontierError.assetLoadFailed("\(mp.path): \(error.localizedDescription)")
        }
        guard m.format == 1 else {
            throw FrontierError.assetLoadFailed("\(mp.path): format \(m.format) (this build reads 1)")
        }

        let read: (String) throws -> [UInt8] = { name in
            try readVerified(dir: dir, files: m.files, name: name)
        }
        let i64s: (String) throws -> [Int64] = { name in
            try decodeInt64LE(try read(name), name: name)
        }
        let f64s: (String) throws -> [Double] = { name in
            try decodeDoubleLE(try read(name), name: name)
        }
        let fcube: (String, CubeScalarEntry) throws -> FrontierFloatCube = { name, s in
            try FrontierFloatCube.fromBytes(
                k: Data(try read("\(name).k")),
                idx: Data(try read("\(name).idx")),
                base: Data(try read("\(name).base")),
                inv: Data(try read("\(name).inv")),
                n1: Int(s.n1),
                outmax: Float(s.outmax)
            )
        }

        let st = try i64s("stdtone.i64")
        guard st.count == 3 * 1024 else {
            throw FrontierError.invalidData("stdtone.i64: expected 3 x 1024")
        }
        let stdtone = [
            Array(st[0..<1024]),
            Array(st[1024..<2048]),
            Array(st[2048..<3072]),
        ]

        let loadFit: (String) throws -> FrontierFitData = { name in
            let bytes = try read(name)
            let f: FitFileJson
            do {
                f = try JSONDecoder().decode(FitFileJson.self, from: Data(bytes))
            } catch {
                throw FrontierError.assetLoadFailed("\(name): \(error.localizedDescription)")
            }
            guard f.x.count == FrontierFit.nx else {
                throw FrontierError.invalidData("\(name): \(f.x.count) values, expected \(FrontierFit.nx)")
            }
            let onePass: Bool
            switch f.mode_a {
            case nil, "two_pass":
                onePass = false
            case "one_pass":
                onePass = true
            case let other?:
                throw FrontierError.invalidData("\(name): mode_a \"\(other)\" (expected one_pass or two_pass)")
            }
            return FrontierFitData(tag: f.tag, x: f.x, cap: f.cap, onePass: onePass, sDark: f.s_dark)
        }

        let pconiBase: FrontierFitData? = m.files["fit_pconi_base.json"] != nil ? try loadFit("fit_pconi_base.json") : nil
        let negaKOld: [Int64]? = m.files["nega_k_old.i64"] != nil
            ? try checkCount(try i64s("nega_k_old.i64"), expected: 9, name: "nega_k_old.i64")
            : nil
        let matrixPakonPc: [Double]? = m.files["matrix_pakon_pc.f64"] != nil
            ? try checkCount(try f64s("matrix_pakon_pc.f64"), expected: 9, name: "matrix_pakon_pc.f64")
            : nil

        let negaAe = try read("nega_ae.bin")
        let uoManifestPath = dir.appendingPathComponent("manifest_uo.json")
        let uo: FrontierUoAssets?
        if FileManager.default.fileExists(atPath: uoManifestPath.path) {
            uo = try FrontierUoAssets.load(dir: dir, negaAe: negaAe)
        } else {
            uo = nil
        }

        let fuji = try FrontierFuji(negaRef: try read("nega_ref.bin"), negaAe: negaAe)
        let htTbl = try read("ht_tbl.bin")
        let mht = try i64s("mht.i64")
        let negaK = try checkCount(try i64s("nega_k.i64"), expected: 9, name: "nega_k.i64")
        let negaGain = try checkCount(try f64s("nega_gain.f64"), expected: 3, name: "nega_gain.f64")
        let matrixPakon = try checkCount(try f64s("matrix_pakon.f64"), expected: 9, name: "matrix_pakon.f64")
        let c41Base = try checkCount(try f64s("c41_base.f64"), expected: 3, name: "c41_base.f64")
        let unitRefJacobian = try checkCount(try f64s("unit_ref_jacobian.f64"), expected: 9, name: "unit_ref_jacobian.f64")
        let c3dF = try fcube("c3d_f", m.scalars.c3d_f)
        let outF = try fcube("out_f", m.scalars.out_f)
        let sharpStatic = try read("sharp_static.bin")

        return FrontierAssets(
            dir: dir,
            fdiaPort: m.fdia_port ?? "",
            fuji: fuji,
            htTbl: htTbl,
            mht: mht,
            stdtone: stdtone,
            negaK: negaK,
            negaKOld: negaKOld,
            negaGain: negaGain,
            matrixPakon: matrixPakon,
            matrixPakonPc: matrixPakonPc,
            c41Base: c41Base,
            unitRefJacobian: unitRefJacobian,
            c3dF: c3dF,
            outF: outF,
            sharpStatic: sharpStatic,
            pconiBase: pconiBase,
            prescanLong: m.scalars.prescan_long,
            basePct: m.scalars.base_pct,
            codesPerD: m.scalars.codes_per_d,
            uo: uo
        )
    }
}
