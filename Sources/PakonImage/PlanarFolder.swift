import Foundation
import PakonProto
import PakonScan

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
        let (wh, ov1) = w.multipliedReportingOverflow(by: h)
        let (bytes, ov2) = wh.multipliedReportingOverflow(by: 6)
        let (total, ov3) = bytes.addingReportingOverflow(16)
        guard !ov1, !ov2, !ov3 else { return false }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return size == Int64(total)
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

    private static func readHeader(_ url: URL) throws -> (w: Int, h: Int, totalBytes: Int) {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        guard let hdr = try fh.read(upToCount: 16), hdr.count == 16 else {
            throw PakonImageError.message("\(url.path): truncated planar raw")
        }
        func u32(_ i: Int) -> Int {
            Int(UInt32(hdr[i]) | (UInt32(hdr[i + 1]) << 8) | (UInt32(hdr[i + 2]) << 16) | (UInt32(hdr[i + 3]) << 24))
        }
        let headerLen = u32(0), w = u32(4), h = u32(8), bpp = u32(12)
        guard headerLen == 16, bpp == 48, w > 0, h > 0 else {
            throw PakonImageError.message("\(url.path): invalid planar raw header")
        }
        let (wh, ov1) = w.multipliedReportingOverflow(by: h)
        let (bytes, ov2) = wh.multipliedReportingOverflow(by: 6)
        let (total, ov3) = bytes.addingReportingOverflow(16)
        guard !ov1, !ov2, !ov3 else {
            throw PakonImageError.message("\(url.path): invalid planar raw header")
        }
        return (w, h, total)
    }

    private static func decodePlanarData(
        _ data: Data,
        w: Int,
        h: Int,
        dstBase: UnsafeMutablePointer<UInt16>,
        dstCols: Int
    ) {
        let planeBytes = w * h * 2
        let srcRowBytes = w * 2
        let dstRowWords = dstCols * 3
        let copyCols = min(w, dstCols)
        let padWords = (dstCols - copyCols) * 3
        data.withUnsafeBytes { raw in
            guard let srcBase = raw.baseAddress else { return }
            let rPlane = srcBase.advanced(by: 16)
            let gPlane = rPlane.advanced(by: planeBytes)
            let bPlane = gPlane.advanced(by: planeBytes)
            parallelRows(h) { y in
                let srcRowByteOff = y * srcRowBytes
                let dstRow = dstBase.advanced(by: y * dstRowWords)
                let rRow = rPlane.advanced(by: srcRowByteOff)
                let gRow = gPlane.advanced(by: srcRowByteOff)
                let bRow = bPlane.advanced(by: srcRowByteOff)
                for x in 0..<copyCols {
                    let bOff = x &* 2
                    let rv = UInt32(rRow.loadUnaligned(fromByteOffset: bOff, as: UInt16.self))
                    let gv = UInt32(gRow.loadUnaligned(fromByteOffset: bOff, as: UInt16.self))
                    let bv = UInt32(bRow.loadUnaligned(fromByteOffset: bOff, as: UInt16.self))
                    let d = x &* 3
                    dstRow[d] = UInt16(min(4 &* rv &+ 300, 65535))
                    dstRow[d &+ 1] = UInt16(min(4 &* gv &+ 300, 65535))
                    dstRow[d &+ 2] = UInt16(min(4 &* bv &+ 300, 65535))
                }
                if padWords > 0 {
                    memset(dstRow.advanced(by: copyCols * 3), 0, padWords * MemoryLayout<UInt16>.stride)
                }
            }
        }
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
        guard headerLen == 16, bpp == 48, w > 0, h > 0 else {
            throw PakonImageError.message("\(url.path): invalid planar raw header")
        }
        let (wh, ov1) = w.multipliedReportingOverflow(by: h)
        let (bytes, ov2) = wh.multipliedReportingOverflow(by: 6)
        let (total, ov3) = bytes.addingReportingOverflow(16)
        guard !ov1, !ov2, !ov3, data.count == total else {
            throw PakonImageError.message("\(url.path): invalid planar raw header")
        }
        var out = ImageU16(uninitializedRows: h, cols: w, channels: 3)
        out.data.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            decodePlanarData(data, w: w, h: h, dstBase: dstBase, dstCols: w)
        }
        return out
    }

    public static func assemblePlanarRoll(
        env: RollEnv,
        dir: URL,
        film: FilmKind,
        cancel: AtomicFlag? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws -> RollMeta {
        let files = planarFiles(in: dir)
        guard !files.isEmpty else {
            throw PakonImageError.message("no planar RAWs in \(dir.path)")
        }
        progress?("Decoding planar RAWs", 0.05)

        var headers: [(url: URL, w: Int, h: Int, totalBytes: Int)] = []
        headers.reserveCapacity(files.count)
        var targetWidth = 0
        var totalRows = 0
        for u in files {
            if cancel?.value == true { throw PakonImageError.cancelled }
            let hdr = try readHeader(u)
            let (nextRows, ov) = totalRows.addingReportingOverflow(hdr.h)
            guard !ov else {
                throw PakonImageError.message("\(u.path): combined planar height overflow")
            }
            headers.append((u, hdr.w, hdr.h, hdr.totalBytes))
            if hdr.w > targetWidth { targetWidth = hdr.w }
            totalRows = nextRows
        }
        if targetWidth == 0 { targetWidth = 2000 }

        var ribbon = ImageU16(uninitializedRows: totalRows, cols: targetWidth, channels: 3)
        var boxes: [[Int]] = []
        boxes.reserveCapacity(headers.count)
        var cursorRow = 0

        try ribbon.data.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            let rowWords = targetWidth * 3
            for (i, item) in headers.enumerated() {
                if cancel?.value == true { throw PakonImageError.cancelled }
                let data = try Data(contentsOf: item.url, options: .mappedIfSafe)
                guard data.count == item.totalBytes else {
                    throw PakonImageError.message("\(item.url.path): invalid planar raw size")
                }
                let y0 = cursorRow
                let y1 = cursorRow + item.h
                boxes.append([y0, 0, y1, targetWidth])
                decodePlanarData(
                    data,
                    w: item.w,
                    h: item.h,
                    dstBase: dstBase.advanced(by: y0 * rowWords),
                    dstCols: targetWidth
                )
                cursorRow = y1
                progress?("Decoded \(i + 1)/\(headers.count)", 0.05 + 0.45 * Double(i + 1) / Double(headers.count))
            }
        }

        if cancel?.value == true { throw PakonImageError.cancelled }
        try FileManager.default.createDirectory(at: env.tempDir, withIntermediateDirectories: true)
        let ribbonURL = env.tempDir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribbonURL, ribbon)

        if cancel?.value == true { throw PakonImageError.cancelled }
        let dmin = BalanceEngine.dmin(rgb: ribbon)
        progress?("Building preview", 0.70)

        let previewFile = env.tempDir.appendingPathComponent("preview.jpg")
        let previewScale = max(ribbon.rows / 3000, ribbon.cols / 400, 1)
        let small = RollEngine.downsampleBoxAvg(ribbon, step: previewScale)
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
