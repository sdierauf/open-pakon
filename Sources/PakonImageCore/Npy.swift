import Foundation
import Synchronization

package struct NpyArray: Sendable {
    package let descr: String
    package let shape: [Int]
    package let data: Data
    package let payloadOffset: Int

    package init(descr: String, shape: [Int], data: Data, payloadOffset: Int) {
        self.descr = descr
        self.shape = shape
        self.data = data
        self.payloadOffset = payloadOffset
    }

    package var payloadCountBytes: Int {
        data.count - payloadOffset
    }

    /// Directly copies a `(r0..<r1, c0..<c1)` crop from a mapped 3D `<u2` array without allocating
    /// the full ribbon or zero-filling before copy. Uses a single `memcpy` when full-width.
    package func readCropU16(r0: Int, c0: Int, r1: Int, c1: Int) throws -> ImageU16 {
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
        let outH = y1 - y0
        let outW = x1 - x0
        guard outH > 0, outW > 0, ch > 0 else {
            return ImageU16(rows: outH, cols: outW, channels: max(ch, 0))
        }
        let rowStrideBytes = w * ch * 2
        let needBytes = payloadOffset + y1 * rowStrideBytes
        guard data.count >= needBytes else {
            throw PakonImageError.message("npy: truncated payload")
        }
        var out = ImageU16(uninitializedRows: outH, cols: outW, channels: ch)
        data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            let srcBase = rawBase.advanced(by: payloadOffset)
            out.data.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return }
                if x0 == 0 && outW == w {
                    memcpy(dstBase, srcBase.advanced(by: y0 * rowStrideBytes), outH * rowStrideBytes)
                } else {
                    let copyBytes = outW * ch * 2
                    let colByteOff = x0 * ch * 2
                    for y in 0..<outH {
                        memcpy(
                            dstBase.advanced(by: y * copyBytes),
                            srcBase.advanced(by: (y0 + y) * rowStrideBytes + colByteOff),
                            copyBytes
                        )
                    }
                }
            }
        }
        return out
    }

    /// Directly copies a `(r0..<r1, c0..<c1)` crop from a mapped 2D `<u2` array without allocating
    /// the full plane or zero-filling before copy. Uses a single `memcpy` when full-width.
    package func readCropPlaneU16(r0: Int, c0: Int, r1: Int, c1: Int) throws -> PlaneU16 {
        guard descr == "<u2" || descr == "|u2" else {
            throw PakonImageError.message("npy: expected <u2, got \(descr)")
        }
        guard shape.count == 2 else {
            throw PakonImageError.message("npy: expected 2D shape, got \(shape)")
        }
        let (h, w) = (shape[0], shape[1])
        let y0 = max(0, min(r0, h))
        let y1 = max(y0, min(r1, h))
        let x0 = max(0, min(c0, w))
        let x1 = max(x0, min(c1, w))
        let outH = y1 - y0
        let outW = x1 - x0
        guard outH > 0, outW > 0 else {
            return PlaneU16(rows: outH, cols: outW)
        }
        let rowStrideBytes = w * 2
        let needBytes = payloadOffset + y1 * rowStrideBytes
        guard data.count >= needBytes else {
            throw PakonImageError.message("npy: truncated payload")
        }
        var out = PlaneU16(uninitializedRows: outH, cols: outW)
        data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            let srcBase = rawBase.advanced(by: payloadOffset)
            out.data.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return }
                if x0 == 0 && outW == w {
                    memcpy(dstBase, srcBase.advanced(by: y0 * rowStrideBytes), outH * rowStrideBytes)
                } else {
                    let copyBytes = outW * 2
                    let colByteOff = x0 * 2
                    for y in 0..<outH {
                        memcpy(
                            dstBase.advanced(by: y * copyBytes),
                            srcBase.advanced(by: (y0 + y) * rowStrideBytes + colByteOff),
                            copyBytes
                        )
                    }
                }
            }
        }
        return out
    }

    /// Reads and block-averages a `(r0..<r1, c0..<c1)` crop directly from a mapped 3D `<u2` array
    /// so the long side is at most `maxPx`, without allocating a full-resolution intermediate buffer.
    package func shrinkCropU16(r0: Int, c0: Int, r1: Int, c1: Int, maxPx: Int) throws -> ImageU16 {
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
            return try readCropU16(r0: y0, c0: x0, r1: y1, c1: x1)
        }

        let oh = max(1, chH / f)
        let ow = max(1, chW / f)
        let fy = min(f, chH)
        let fx = min(f, chW)
        let area = UInt64(fy) * UInt64(fx)
        let halfArea = area / 2
        var out = ImageU16(uninitializedRows: oh, cols: ow, channels: ch)
        let accCount = ow * ch
        var acc = [UInt64](repeating: 0, count: accCount)
        let rowStrideBytes = rowStride * 2
        let colStartBytes = x0 * ch * 2
        data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            let srcBase = rawBase.advanced(by: payloadOffset)
            out.data.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                acc.withUnsafeMutableBufferPointer { accBuf in
                    guard let accPtr = accBuf.baseAddress else { return }
                    if ch == 3 {
                        let blockStrideBytes = f * 6
                        for oy in 0..<oh {
                            memset(accPtr, 0, accCount * MemoryLayout<UInt64>.stride)
                            let sy0 = y0 + oy * f
                            for dy in 0..<fy {
                                let rowPtr = srcBase.advanced(by: (sy0 + dy) * rowStrideBytes + colStartBytes)
                                for ox in 0..<ow {
                                    let blkPtr = rowPtr.advanced(by: ox * blockStrideBytes)
                                    var s0: UInt64 = 0
                                    var s1: UInt64 = 0
                                    var s2: UInt64 = 0
                                    var byteOff = 0
                                    for _ in 0..<fx {
                                        s0 &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: byteOff, as: UInt16.self))
                                        s1 &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: byteOff &+ 2, as: UInt16.self))
                                        s2 &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: byteOff &+ 4, as: UInt16.self))
                                        byteOff &+= 6
                                    }
                                    let ap = ox * 3
                                    accPtr[ap] &+= s0
                                    accPtr[ap + 1] &+= s1
                                    accPtr[ap + 2] &+= s2
                                }
                            }
                            let dRow = dstBase.advanced(by: oy * accCount)
                            for j in 0..<accCount {
                                dRow[j] = UInt16((accPtr[j] &+ halfArea) / area)
                            }
                        }
                    } else {
                        let pxBytes = ch * 2
                        let blockStrideBytes = f * pxBytes
                        for oy in 0..<oh {
                            memset(accPtr, 0, accCount * MemoryLayout<UInt64>.stride)
                            let sy0 = y0 + oy * f
                            for dy in 0..<fy {
                                let rowPtr = srcBase.advanced(by: (sy0 + dy) * rowStrideBytes + colStartBytes)
                                for ox in 0..<ow {
                                    let blkPtr = rowPtr.advanced(by: ox * blockStrideBytes)
                                    let ap = ox * ch
                                    for dx in 0..<fx {
                                        let pBytes = dx * pxBytes
                                        for k in 0..<ch {
                                            accPtr[ap + k] &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: pBytes &+ k &* 2, as: UInt16.self))
                                        }
                                    }
                                }
                            }
                            let dRow = dstBase.advanced(by: oy * accCount)
                            for j in 0..<accCount {
                                dRow[j] = UInt16((accPtr[j] &+ halfArea) / area)
                            }
                        }
                    }
                }
            }
        }
        return out
    }
}

package enum Npy {
    private static let tmpSeq = Atomic<UInt64>(0)
    private static let descrRegex = try! NSRegularExpression(pattern: #"'descr'\s*:\s*'([^']+)'"#)
    private static let shapeRegex = try! NSRegularExpression(pattern: #"'shape'\s*:\s*\(([^\)]*)\)"#)

    package static func header(descr: String, shape: [Int]) -> Data {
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
        let seq = tmpSeq.wrappingAdd(1, ordering: .relaxed).newValue
        let name = ".\(target.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).\(seq).tmp"
        return target.deletingLastPathComponent().appendingPathComponent(name)
    }

    package static func parseHeader(_ data: Data) throws -> (descr: String, fortranOrder: Bool, shape: [Int], payloadOffset: Int) {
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
            let b0 = UInt32(data[8])
            let b1 = UInt32(data[9]) << 8
            let b2 = UInt32(data[10]) << 16
            let b3 = UInt32(data[11]) << 24
            headerLen = Int(b0 | b1 | b2 | b3)
            hdrStart = 12
        } else {
            throw PakonImageError.message("npy: unsupported version \(major).\(minor)")
        }
        let payloadOffset = hdrStart + headerLen
        guard data.count >= payloadOffset,
              let hdrStr = String(data: data[hdrStart..<payloadOffset], encoding: .ascii) ?? String(data: data[hdrStart..<payloadOffset], encoding: .utf8) else {
            throw PakonImageError.message("npy: bad header")
        }

        guard let descr = matchField(hdrStr, regex: descrRegex) else {
            throw PakonImageError.message("npy: missing descr")
        }
        let fortran = hdrStr.contains("'fortran_order': True")
        guard let shapeRaw = matchField(hdrStr, regex: shapeRegex) else {
            throw PakonImageError.message("npy: missing shape")
        }
        var shape: [Int] = []
        for part in shapeRaw.split(separator: ",") {
            let s = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { continue }
            guard let dim = Int(s), dim >= 0 else {
                throw PakonImageError.message("npy: invalid shape")
            }
            shape.append(dim)
        }
        return (descr, fortran, shape, payloadOffset)
    }

    private static func matchField(_ text: String, regex: NSRegularExpression) -> String? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let m = regex.firstMatch(in: text, range: range), m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }

    package static func mapRead(_ url: URL) throws -> NpyArray {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let parsed = try parseHeader(data)
        if parsed.fortranOrder {
            throw PakonImageError.message("\(url.path): fortran_order is not supported")
        }
        return NpyArray(descr: parsed.descr, shape: parsed.shape, data: data, payloadOffset: parsed.payloadOffset)
    }

    package static func readImageU16(_ url: URL) throws -> ImageU16 {
        let arr = try mapRead(url)
        guard arr.descr == "<u2" || arr.descr == "|u2" else {
            throw PakonImageError.message("\(url.path): expected <u2, got \(arr.descr)")
        }
        guard arr.shape.count == 3 else {
            throw PakonImageError.message("\(url.path): expected 3D shape, got \(arr.shape)")
        }
        let (h, w, c) = (arr.shape[0], arr.shape[1], arr.shape[2])
        guard h >= 0, w >= 0, c >= 0 else {
            throw PakonImageError.message("npy: invalid shape")
        }
        let (hw, ov1) = h.multipliedReportingOverflow(by: w)
        let (count, ov2) = hw.multipliedReportingOverflow(by: c)
        let (byteCount, ov3) = count.multipliedReportingOverflow(by: 2)
        guard !ov1, !ov2, !ov3 else {
            throw PakonImageError.message("npy: invalid shape")
        }
        guard arr.payloadCountBytes >= byteCount else {
            throw PakonImageError.message("\(url.path): truncated payload")
        }
        let out = [UInt16](unsafeUninitializedCapacity: count) { dst, initializedCount in
            if count > 0, let dstBase = dst.baseAddress {
                arr.data.withUnsafeBytes { raw in
                    let src = raw.baseAddress!.advanced(by: arr.payloadOffset)
                    memcpy(dstBase, src, byteCount)
                }
            }
            initializedCount = count
        }
        return ImageU16(rows: h, cols: w, channels: c, data: out)
    }

    package static func readPlaneU16(_ url: URL) throws -> PlaneU16 {
        let arr = try mapRead(url)
        guard arr.descr == "<u2" || arr.descr == "|u2" else {
            throw PakonImageError.message("\(url.path): expected <u2, got \(arr.descr)")
        }
        guard arr.shape.count == 2 else {
            throw PakonImageError.message("\(url.path): expected 2D shape, got \(arr.shape)")
        }
        let (h, w) = (arr.shape[0], arr.shape[1])
        guard h >= 0, w >= 0 else {
            throw PakonImageError.message("npy: invalid shape")
        }
        let (count, ov1) = h.multipliedReportingOverflow(by: w)
        let (byteCount, ov2) = count.multipliedReportingOverflow(by: 2)
        guard !ov1, !ov2 else {
            throw PakonImageError.message("npy: invalid shape")
        }
        guard arr.payloadCountBytes >= byteCount else {
            throw PakonImageError.message("\(url.path): truncated payload")
        }
        let out = [UInt16](unsafeUninitializedCapacity: count) { dst, initializedCount in
            if count > 0, let dstBase = dst.baseAddress {
                arr.data.withUnsafeBytes { raw in
                    let src = raw.baseAddress!.advanced(by: arr.payloadOffset)
                    memcpy(dstBase, src, byteCount)
                }
            }
            initializedCount = count
        }
        return PlaneU16(rows: h, cols: w, data: out)
    }

    package static func readF32(_ url: URL) throws -> [Float] {
        let arr = try mapRead(url)
        guard arr.descr == "<f4" else {
            throw PakonImageError.message("\(url.path): expected <f4, got \(arr.descr)")
        }
        var count = 1
        for dim in arr.shape {
            guard dim >= 0 else {
                throw PakonImageError.message("npy: invalid shape")
            }
            let (next, ov) = count.multipliedReportingOverflow(by: dim)
            guard !ov else {
                throw PakonImageError.message("npy: invalid shape")
            }
            count = next
        }
        let (byteCount, ovBytes) = count.multipliedReportingOverflow(by: 4)
        guard !ovBytes else {
            throw PakonImageError.message("npy: invalid shape")
        }
        guard arr.payloadCountBytes >= byteCount else {
            throw PakonImageError.message("\(url.path): truncated payload")
        }
        return [Float](unsafeUninitializedCapacity: count) { dst, initializedCount in
            if count > 0, let dstBase = dst.baseAddress {
                arr.data.withUnsafeBytes { raw in
                    let src = raw.baseAddress!.advanced(by: arr.payloadOffset)
                    memcpy(dstBase, src, byteCount)
                }
            }
            initializedCount = count
        }
    }

    /// Reads only rows `[rowRange]` directly from a mapped 3D `<u2` file without reading the whole ribbon into memory.
    package static func readImageU16Rows(_ url: URL, rows rowRange: Range<Int>) throws -> ImageU16 {
        let arr = try mapRead(url)
        guard arr.descr == "<u2" || arr.descr == "|u2" else {
            throw PakonImageError.message("\(url.path): expected <u2, got \(arr.descr)")
        }
        guard arr.shape.count == 3 else {
            throw PakonImageError.message("\(url.path): expected 3D shape")
        }
        let (h, w, c) = (arr.shape[0], arr.shape[1], arr.shape[2])
        let y0 = max(0, min(rowRange.lowerBound, h))
        let y1 = max(y0, min(rowRange.upperBound, h))
        let outH = y1 - y0
        let count = outH * w * c
        if outH == 0 {
            return ImageU16(rows: 0, cols: w, channels: c)
        }
        let rowStrideBytes = w * c * 2
        let byteStart = arr.payloadOffset + y0 * rowStrideBytes
        guard arr.data.count >= byteStart + count * 2 else {
            throw PakonImageError.message("\(url.path): truncated slice")
        }
        let out = [UInt16](unsafeUninitializedCapacity: count) { dst, initializedCount in
            if count > 0, let dstBase = dst.baseAddress {
                arr.data.withUnsafeBytes { raw in
                    let src = raw.baseAddress!.advanced(by: byteStart)
                    memcpy(dstBase, src, count * 2)
                }
            }
            initializedCount = count
        }
        return ImageU16(rows: outH, cols: w, channels: c, data: out)
    }

    /// Reads only rows `[rowRange]` directly from a mapped 2D `<u2` file.
    package static func readPlaneU16Rows(_ url: URL, rows rowRange: Range<Int>) throws -> PlaneU16 {
        let arr = try mapRead(url)
        guard arr.descr == "<u2" || arr.descr == "|u2" else {
            throw PakonImageError.message("\(url.path): expected <u2, got \(arr.descr)")
        }
        guard arr.shape.count == 2 else {
            throw PakonImageError.message("\(url.path): expected 2D shape")
        }
        let (h, w) = (arr.shape[0], arr.shape[1])
        let y0 = max(0, min(rowRange.lowerBound, h))
        let y1 = max(y0, min(rowRange.upperBound, h))
        let outH = y1 - y0
        if outH == 0 {
            return PlaneU16(rows: 0, cols: w)
        }
        let count = outH * w
        let byteStart = arr.payloadOffset + y0 * w * 2
        guard arr.data.count >= byteStart + count * 2 else {
            throw PakonImageError.message("\(url.path): truncated slice")
        }
        let out = [UInt16](unsafeUninitializedCapacity: count) { dst, initializedCount in
            if count > 0, let dstBase = dst.baseAddress {
                arr.data.withUnsafeBytes { raw in
                    let src = raw.baseAddress!.advanced(by: byteStart)
                    memcpy(dstBase, src, count * 2)
                }
            }
            initializedCount = count
        }
        return PlaneU16(rows: outH, cols: w, data: out)
    }

    package static func writeAtomic(_ url: URL, header: Data, bodyWriter: (FileHandle) throws -> Void) throws {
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

    package static func writeImageU16(_ url: URL, _ img: ImageU16) throws {
        let hdr = header(descr: "<u2", shape: [img.rows, img.cols, img.channels])
        try writeAtomic(url, header: hdr) { fh in
            try img.data.withUnsafeBytes { raw in
                if !raw.isEmpty {
                    try fh.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none))
                }
            }
        }
    }

    package static func writePlaneU16(_ url: URL, _ plane: PlaneU16) throws {
        let hdr = header(descr: "<u2", shape: [plane.rows, plane.cols])
        try writeAtomic(url, header: hdr) { fh in
            try plane.data.withUnsafeBytes { raw in
                if !raw.isEmpty {
                    try fh.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none))
                }
            }
        }
    }

    package static func writeF32(_ url: URL, _ values: [Float]) throws {
        let hdr = header(descr: "<f4", shape: [values.count])
        try writeAtomic(url, header: hdr) { fh in
            try values.withUnsafeBytes { raw in
                if !raw.isEmpty {
                    try fh.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none))
                }
            }
        }
    }

    package static func writeRows3(_ url: URL, _ img: ImageU16, ranges: [Range<Int>]) throws {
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

    package static func writeRows2(_ url: URL, _ plane: PlaneU16, ranges: [Range<Int>]) throws {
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
