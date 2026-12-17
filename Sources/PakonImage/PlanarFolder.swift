import Foundation
import PakonProto

public enum PlanarFolder {
    private static let rawExts: Set<String> = [
        "raw", "tif", "tiff", "dng", "nef", "nrw", "arw", "srf", "sr2",
        "cr2", "cr3", "crw", "raf", "orf", "rw2", "pef", "srw", "3fr",
        "iiq", "erf", "kdc", "mef", "mos"
    ]

    public static func isPlanar(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        guard let hdr = try? fh.read(upToCount: 16), hdr.count == 16 else { return false }
        func u32(_ i: Int) -> Int {
            Int(UInt32(hdr[i]) | (UInt32(hdr[i + 1]) << 8) | (UInt32(hdr[i + 2]) << 16) | (UInt32(hdr[i + 3]) << 24))
        }
        let headerLen = u32(0), w = u32(4), h = u32(8), bpp = u32(12)
        guard headerLen == 16, bpp == 48, w > 0, h > 0 else { return false }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return size == Int64(16 + w * h * 6)
    }

    public static func rawFiles(in dir: URL) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return items.filter { u in
            let isFile = (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            let ext = u.pathExtension.lowercased()
            let stemUpper = u.deletingPathExtension().lastPathComponent.uppercased()
            return isFile && rawExts.contains(ext) && !stemUpper.hasSuffix("_IR")
        }.sorted {
            $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased()
        }
    }

    public static func planarFiles(in dir: URL) -> [URL] {
        rawFiles(in: dir).filter(isPlanar)
    }

    public static func decodePlanar(_ url: URL) throws -> ImageU16 {
        let data = try Data(contentsOf: url)
        guard data.count >= 16 else {
            throw PakonImageError.message("\(url.path): truncated planar raw")
        }
        func u32(_ i: Int) -> Int {
            Int(UInt32(data[i]) | (UInt32(data[i + 1]) << 8) | (UInt32(data[i + 2]) << 16) | (UInt32(data[i + 3]) << 24))
        }
        let headerLen = u32(0), w = u32(4), h = u32(8), bpp = u32(12)
        guard headerLen == 16, bpp == 48, data.count == 16 + w * h * 6 else {
            throw PakonImageError.message("\(url.path): invalid planar raw header")
        }
        var out = ImageU16(rows: h, cols: w, channels: 3)
        let planeBytes = w * h * 2
        data.withUnsafeBytes { raw in
            for c in 0..<3 {
                let pOff = 16 + c * planeBytes
                for i in 0..<(w * h) {
                    let lo = UInt16(raw[pOff + 2 * i])
                    let hi = UInt16(raw[pOff + 2 * i + 1])
                    let v14 = UInt32(lo | (hi << 8))
                    out.data[3 * i + c] = UInt16(min(4 * v14 + 300, 65535))
                }
            }
        }
        return out
    }

    public static func assemblePlanarRoll(
        env: RollEnv,
        dir: URL,
        film: FilmKind,
        progress: ((String, Double) -> Void)? = nil
    ) throws -> RollMeta {
        let files = planarFiles(in: dir)
        guard !files.isEmpty else {
            throw PakonImageError.message("no planar RAWs in \(dir.path)")
        }
        progress?("Decoding planar RAWs", 0.05)

        var decoded: [ImageU16] = []
        decoded.reserveCapacity(files.count)
        for (i, u) in files.enumerated() {
            decoded.append(try decodePlanar(u))
            progress?("Decoded \(i + 1)/\(files.count)", 0.05 + 0.45 * Double(i + 1) / Double(files.count))
        }

        let targetWidth = decoded.map(\.cols).max() ?? 2000
        let totalRows = decoded.reduce(0) { $0 + $1.rows }
        var ribbon = ImageU16(rows: totalRows, cols: targetWidth, channels: 3)
        var boxes: [[Int]] = []
        var cursorRow = 0

        for img in decoded {
            let y0 = cursorRow
            let y1 = cursorRow + img.rows
            boxes.append([y0, 0, y1, targetWidth])
            let copyCols = min(img.cols, targetWidth)
            for y in 0..<img.rows {
                for x in 0..<copyCols {
                    for c in 0..<3 {
                        ribbon[y0 + y, x, c] = img[y, x, c]
                    }
                }
            }
            cursorRow = y1
        }

        try FileManager.default.createDirectory(at: env.tempDir, withIntermediateDirectories: true)
        let ribbonURL = env.tempDir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribbonURL, ribbon)

        let dmin = BalanceEngine.dmin(rgb: ribbon)
        progress?("Building preview", 0.70)

        let previewFile = env.tempDir.appendingPathComponent("preview.jpg")
        let previewScale = max(ribbon.rows / 3000, ribbon.cols / 400, 1)
        let small = RollEngine.downsample(ribbon, step: previewScale)
        let previewRGB: ImageU8
        if film.isGrey {
            let greyLut = Colour.cachedC41Lut
            let m = Colour.psi24NegMatrixDefault()
            let t = try Table3D.fromU8(n: 52, bytes: PakonImageResources.loadData("rpd.srgb52.u8"))
            let pos = Colour.renderOem(rgb: small, matrix: m, lut: greyLut, table: t, grey: true)
            previewRGB = Output.toU8(.rgb(pos))
        } else if film == .slide {
            previewRGB = Output.toU8(.rgb(small))
        } else {
            let inv = Fallback.invertC41(rgb: small, base: dmin, lut: Colour.cachedC41Lut)
            let rpd = try Table3D.fromU8(n: 52, bytes: PakonImageResources.loadData("rpd.srgb52.u8"))
            previewRGB = Fallback.renderJpeg(rgb: inv, rpdTable: rpd)
        }
        try Output.writeJpeg(url: previewFile, img: Output.previewStrip(previewRGB), quality: 85, film: nil)

        progress?("Done", 1.0)
        return RollMeta(
            ribbon: ribbonURL,
            irRibbon: nil,
            irNoise: nil,
            ir: false,
            rows: ribbon.rows,
            cols: ribbon.cols,
            previewScale: previewScale,
            previewRows: previewRGB.rows,
            previewCols: previewRGB.cols,
            dmin: dmin.map(Double.init),
            strips: [],
            boxes: boxes,
            moved: nil,
            oem: false,
            oemNote: nil,
            dx: nil,
            engines: RollEngine.engines(env: env, film: film),
            baseK: 0,
            preview: previewFile
        )
    }
}
