import Foundation

public struct NpyArray {
    public let descr: String
    public let shape: [Int]
    public let data: Data
    public let payloadOffset: Int

    public init(descr: String, shape: [Int], data: Data, payloadOffset: Int) {
        self.descr = descr
        self.shape = shape
        self.data = data
        self.payloadOffset = payloadOffset
    }

    public var payloadCountBytes: Int {
        data.count - payloadOffset
    }

    /// Reads and block-averages a `(r0..<r1, c0..<c1)` crop directly from a mapped 3D `<u2` array
    /// so the long side is at most `maxPx`, without allocating a full-resolution intermediate buffer.
    public func shrinkCropU16(r0: Int, c0: Int, r1: Int, c1: Int, maxPx: Int) throws -> ImageU16 {
        guard descr == "<u2" || descr == "|u2" else {
            throw PakonImageError.message("npy: expected <u2, got \(descr)")
        }
        guard shape.count == 3 else {
            throw PakonImageError.message("npy: expected 3D shape, got \(shape)")
        }
        let (h, w, ch) = (shape[0], shape[1], shape[2])
        let y0 = max(0, min(r0, h))
        let y1 = max(y0, min(r1, h))
        let x0 = max(0, min(c0, w))
        let x1 = max(x0, min(c1, w))
        let chH = y1 - y0
        let chW = x1 - x0
        guard chH > 0, chW > 0, ch > 0 else {
            return ImageU16(rows: 0, cols: 0, channels: max(ch, 3))
        }
        let targetMax = max(1, maxPx)
        let f = max(1, (max(chH, chW) + targetMax - 1) / targetMax)
        let rowStride = w * ch
        let needBytes = payloadOffset + y1 * rowStride * 2
        guard data.count >= needBytes else {
            throw PakonImageError.message("npy: truncated payload")
        }

        if f <= 1 {
            var out = ImageU16(rows: chH, cols: chW, channels: ch)
            data.withUnsafeBytes { raw in
                let srcBase = raw.baseAddress!.advanced(by: payloadOffset).assumingMemoryBound(to: UInt16.self)
                out.data.withUnsafeMutableBufferPointer { dst in
                    guard let dstBase = dst.baseAddress else { return }
                    let copyWords = chW * ch
                    for y in 0..<chH {
                        let sOff = (y0 + y) * rowStride + x0 * ch
                        let dOff = y * copyWords
                        memcpy(dstBase.advanced(by: dOff), srcBase.advanced(by: sOff), copyWords * 2)
                    }
                }
            }
            return out
        }

        let oh = max(1, chH / f)
        let ow = max(1, chW / f)
        let fy = min(f, chH)
        let fx = min(f, chW)
        let area = UInt32(fy * fx)
        let halfArea = area / 2
        var out = ImageU16(rows: oh, cols: ow, channels: ch)
        data.withUnsafeBytes { raw in
            let srcBase = raw.baseAddress!.advanced(by: payloadOffset).assumingMemoryBound(to: UInt16.self)
            out.data.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                if ch == 3 {
                    for oy in 0..<oh {
                        let sy0 = y0 + oy * f
                        let dRow = oy * ow * 3
                        for ox in 0..<ow {
                            let sx0 = x0 + ox * f
                            var s0: UInt32 = 0
                            var s1: UInt32 = 0
                            var s2: UInt32 = 0
                            for dy in 0..<fy {
                                let rowOff = (sy0 + dy) * rowStride + sx0 * 3
                                for dx in 0..<fx {
                                    let p = rowOff + dx * 3
                                    s0 &+= UInt32(srcBase[p])
                                    s1 &+= UInt32(srcBase[p + 1])
                                    s2 &+= UInt32(srcBase[p + 2])
                                }
                            }
                            let dp = dRow + ox * 3
                            dstBase[dp] = UInt16((s0 &+ halfArea) / area)
                            dstBase[dp + 1] = UInt16((s1 &+ halfArea) / area)
                            dstBase[dp + 2] = UInt16((s2 &+ halfArea) / area)
                        }
                    }
                } else {
                    for oy in 0..<oh {
                        let sy0 = y0 + oy * f
                        for ox in 0..<ow {
                            let sx0 = x0 + ox * f
                            for k in 0..<ch {
                                var s: UInt32 = 0
                                for dy in 0..<fy {
                                    let rowOff = (sy0 + dy) * rowStride + sx0 * ch + k
                                    for dx in 0..<fx {
                                        s &+= UInt32(srcBase[rowOff + dx * ch])
                                    }
                                }
                                dstBase[(oy * ow + ox) * ch + k] = UInt16((s &+ halfArea) / area)
                            }
                        }
                    }
                }
            }
        }
        return out
    }
}

public enum Npy {
    private static let lock = NSLock()
    private static var tmpSeq: UInt64 = 0

    public static func header(descr: String, shape: [Int]) -> Data {
        let shapeStr: String
        if shape.count == 1 {
            shapeStr = "(\(shape[0]),)"
        } else {
            shapeStr = "(" + shape.map(String.init).joined(separator: ", ") + ")"
        }
        var dict = "{'descr': '\(descr)', 'fortran_order': False, 'shape': \(shapeStr), }"
        let total = ((10 + dict.utf8.count + 1 + 63) / 64) * 64
        let pad = max(0, total - 10 - dict.utf8.count - 1)
        dict += String(repeating: " ", count: pad)
        dict.append("\n")

        var out = Data([0x93, 0x4E, 0x55, 0x4D, 0x50, 0x59, 0x01, 0x00]) // \x93NUMPY v1.0
        var hdrLen = UInt16(dict.utf8.count).littleEndian
        withUnsafeBytes(of: &hdrLen) { out.append(contentsOf: $0) }
        out.append(contentsOf: dict.utf8)
        return out
    }

    private static func nextTmpURL(for target: URL) -> URL {
        lock.lock()
        tmpSeq += 1
        let seq = tmpSeq
        lock.unlock()
        let name = ".\(target.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).\(seq).tmp"
        return target.deletingLastPathComponent().appendingPathComponent(name)
    }

    public static func parseHeader(_ data: Data) throws -> (descr: String, fortranOrder: Bool, shape: [Int], payloadOffset: Int) {
        guard data.count >= 10 else {
            throw PakonImageError.message("npy: file truncated")
        }
        let magic: [UInt8] = [0x93, 0x4E, 0x55, 0x4D, 0x50, 0x59]
        if Array(data[0..<6]) != magic {
            throw PakonImageError.message("npy: invalid magic")
        }
        let major = data[6]
        let minor = data[7]
        let headerLen: Int
        let hdrStart: Int
        if major == 1 && minor == 0 {
            headerLen = Int(UInt16(data[8]) | (UInt16(data[9]) << 8))
            hdrStart = 10
        } else if major == 2 && minor == 0 {
            guard data.count >= 12 else {
                throw PakonImageError.message("npy: truncated v2 header")
            }
            headerLen = Int(UInt32(data[8]) | (UInt32(data[9]) << 8) | (UInt32(data[10]) << 16) | (UInt32(data[11]) << 24))
            hdrStart = 12
        } else {
            throw PakonImageError.message("npy: unsupported version \(major).\(minor)")
        }
        let payloadOffset = hdrStart + headerLen
        guard data.count >= payloadOffset,
              let hdrStr = String(data: data[hdrStart..<payloadOffset], encoding: .ascii) ?? String(data: data[hdrStart..<payloadOffset], encoding: .utf8) else {
            throw PakonImageError.message("npy: bad header")
        }

        guard let descr = matchField(hdrStr, pattern: #"'descr'\s*:\s*'([^']+)'"#) else {
            throw PakonImageError.message("npy: missing descr")
        }
        let fortran = hdrStr.contains("'fortran_order': True")
        guard let shapeRaw = matchField(hdrStr, pattern: #"'shape'\s*:\s*\(([^\)]*)\)"#) else {
            throw PakonImageError.message("npy: missing shape")
        }
        let shape = shapeRaw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .compactMap(Int.init)
        return (descr, fortran, shape, payloadOffset)
    }

    private static func matchField(_ text: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let m = re.firstMatch(in: text, range: range), m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }

    public static func mapRead(_ url: URL) throws -> NpyArray {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let parsed = try parseHeader(data)
        if parsed.fortranOrder {
            throw PakonImageError.message("\(url.path): fortran_order is not supported")
        }
        return NpyArray(descr: parsed.descr, shape: parsed.shape, data: data, payloadOffset: parsed.payloadOffset)
    }

    public static func readImageU16(_ url: URL) throws -> ImageU16 {
        let arr = try mapRead(url)
        guard arr.descr == "<u2" || arr.descr == "|u2" else {
            throw PakonImageError.message("\(url.path): expected <u2, got \(arr.descr)")
        }
        guard arr.shape.count == 3 else {
            throw PakonImageError.message("\(url.path): expected 3D shape, got \(arr.shape)")
        }
        let (h, w, c) = (arr.shape[0], arr.shape[1], arr.shape[2])
        let count = h * w * c
        guard arr.payloadCountBytes >= count * 2 else {
            throw PakonImageError.message("\(url.path): truncated payload")
        }
        var out = [UInt16](repeating: 0, count: count)
        arr.data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: arr.payloadOffset)
            _ = out.withUnsafeMutableBytes { dst in
                memcpy(dst.baseAddress!, src, count * 2)
            }
        }
        return ImageU16(rows: h, cols: w, channels: c, data: out)
    }

    public static func readPlaneU16(_ url: URL) throws -> PlaneU16 {
        let arr = try mapRead(url)
        guard arr.descr == "<u2" else {
            throw PakonImageError.message("\(url.path): expected <u2, got \(arr.descr)")
        }
        guard arr.shape.count == 2 else {
            throw PakonImageError.message("\(url.path): expected 2D shape, got \(arr.shape)")
        }
        let (h, w) = (arr.shape[0], arr.shape[1])
        let count = h * w
        guard arr.payloadCountBytes >= count * 2 else {
            throw PakonImageError.message("\(url.path): truncated payload")
        }
        var out = [UInt16](repeating: 0, count: count)
        arr.data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: arr.payloadOffset)
            _ = out.withUnsafeMutableBytes { dst in
                memcpy(dst.baseAddress!, src, count * 2)
            }
        }
        return PlaneU16(rows: h, cols: w, data: out)
    }

    public static func readF32(_ url: URL) throws -> [Float] {
        let arr = try mapRead(url)
        guard arr.descr == "<f4" else {
            throw PakonImageError.message("\(url.path): expected <f4, got \(arr.descr)")
        }
        let count = arr.shape.reduce(1, *)
        guard arr.payloadCountBytes >= count * 4 else {
            throw PakonImageError.message("\(url.path): truncated payload")
        }
        var out = [Float](repeating: 0, count: count)
        arr.data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: arr.payloadOffset)
            _ = out.withUnsafeMutableBytes { dst in
                memcpy(dst.baseAddress!, src, count * 4)
            }
        }
        return out
    }

    /// Reads only rows `[rowRange]` directly from a mapped 3D `<u2` file without reading the whole ribbon into memory.
    public static func readImageU16Rows(_ url: URL, rows rowRange: Range<Int>) throws -> ImageU16 {
        let arr = try mapRead(url)
        guard arr.descr == "<u2" else {
            throw PakonImageError.message("\(url.path): expected <u2, got \(arr.descr)")
        }
        guard arr.shape.count == 3 else {
            throw PakonImageError.message("\(url.path): expected 3D shape")
        }
        let (h, w, c) = (arr.shape[0], arr.shape[1], arr.shape[2])
        let clamped = max(0, rowRange.lowerBound)..<min(h, rowRange.upperBound)
        let outH = max(0, clamped.count)
        let count = outH * w * c
        if outH == 0 {
            return ImageU16(rows: 0, cols: w, channels: c)
        }
        let rowStrideBytes = w * c * 2
        let byteStart = arr.payloadOffset + clamped.lowerBound * rowStrideBytes
        guard arr.data.count >= byteStart + count * 2 else {
            throw PakonImageError.message("\(url.path): truncated slice")
        }
        var out = [UInt16](repeating: 0, count: count)
        arr.data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: byteStart)
            _ = out.withUnsafeMutableBytes { dst in
                memcpy(dst.baseAddress!, src, count * 2)
            }
        }
        return ImageU16(rows: outH, cols: w, channels: c, data: out)
    }

    /// Reads only rows `[rowRange]` directly from a mapped 2D `<u2` file.
    public static func readPlaneU16Rows(_ url: URL, rows rowRange: Range<Int>) throws -> PlaneU16 {
        let arr = try mapRead(url)
        guard arr.descr == "<u2" else {
            throw PakonImageError.message("\(url.path): expected <u2, got \(arr.descr)")
        }
        guard arr.shape.count == 2 else {
            throw PakonImageError.message("\(url.path): expected 2D shape")
        }
        let (h, w) = (arr.shape[0], arr.shape[1])
        let clamped = max(0, rowRange.lowerBound)..<min(h, rowRange.upperBound)
        let outH = max(0, clamped.count)
        if outH == 0 {
            return PlaneU16(rows: 0, cols: w)
        }
        let count = outH * w
        let byteStart = arr.payloadOffset + clamped.lowerBound * w * 2
        guard arr.data.count >= byteStart + count * 2 else {
            throw PakonImageError.message("\(url.path): truncated slice")
        }
        var out = [UInt16](repeating: 0, count: count)
        arr.data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: byteStart)
            _ = out.withUnsafeMutableBytes { dst in
                memcpy(dst.baseAddress!, src, count * 2)
            }
        }
        return PlaneU16(rows: outH, cols: w, data: out)
    }

    public static func writeAtomic(_ url: URL, header: Data, bodyWriter: (FileHandle) throws -> Void) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = nextTmpURL(for: url)
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        do {
            let fh = try FileHandle(forWritingTo: tmp)
            do {
                try fh.write(contentsOf: header)
                try bodyWriter(fh)
                try fh.close()
            } catch {
                try? fh.close()
                throw error
            }
            if Darwin.rename(tmp.path, url.path) != 0 {
                let code = errno
                throw PakonImageError.message("rename \(url.path): errno \(code)")
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    public static func writeImageU16(_ url: URL, _ img: ImageU16) throws {
        let hdr = header(descr: "<u2", shape: [img.rows, img.cols, img.channels])
        try writeAtomic(url, header: hdr) { fh in
            try img.data.withUnsafeBytes { raw in
                if !raw.isEmpty {
                    try fh.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none))
                }
            }
        }
    }

    public static func writePlaneU16(_ url: URL, _ plane: PlaneU16) throws {
        let hdr = header(descr: "<u2", shape: [plane.rows, plane.cols])
        try writeAtomic(url, header: hdr) { fh in
            try plane.data.withUnsafeBytes { raw in
                if !raw.isEmpty {
                    try fh.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none))
                }
            }
        }
    }

    public static func writeF32(_ url: URL, _ values: [Float]) throws {
        let hdr = header(descr: "<f4", shape: [values.count])
        try writeAtomic(url, header: hdr) { fh in
            try values.withUnsafeBytes { raw in
                if !raw.isEmpty {
                    try fh.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none))
                }
            }
        }
    }

    public static func writeRows3(_ url: URL, _ img: ImageU16, ranges: [Range<Int>]) throws {
        let totalRows = ranges.reduce(0) { $0 + max(0, min($1.upperBound, img.rows) - max($1.lowerBound, 0)) }
        let hdr = header(descr: "<u2", shape: [totalRows, img.cols, img.channels])
        let stride = img.cols * img.channels
        try writeAtomic(url, header: hdr) { fh in
            try img.data.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for r in ranges {
                    let lo = max(0, r.lowerBound)
                    let hi = min(img.rows, r.upperBound)
                    guard hi > lo else { continue }
                    let byteCount = (hi - lo) * stride * 2
                    let ptr = UnsafeMutableRawPointer(mutating: base.advanced(by: lo * stride))
                    try fh.write(contentsOf: Data(bytesNoCopy: ptr, count: byteCount, deallocator: .none))
                }
            }
        }
    }

    public static func writeRows2(_ url: URL, _ plane: PlaneU16, ranges: [Range<Int>]) throws {
        let totalRows = ranges.reduce(0) { $0 + max(0, min($1.upperBound, plane.rows) - max($1.lowerBound, 0)) }
        let hdr = header(descr: "<u2", shape: [totalRows, plane.cols])
        let stride = plane.cols
        try writeAtomic(url, header: hdr) { fh in
            try plane.data.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for r in ranges {
                    let lo = max(0, r.lowerBound)
                    let hi = min(plane.rows, r.upperBound)
                    guard hi > lo else { continue }
                    let byteCount = (hi - lo) * stride * 2
                    let ptr = UnsafeMutableRawPointer(mutating: base.advanced(by: lo * stride))
                    try fh.write(contentsOf: Data(bytesNoCopy: ptr, count: byteCount, deallocator: .none))
                }
            }
        }
    }
}
