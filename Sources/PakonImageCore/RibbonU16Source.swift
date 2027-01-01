import Foundation

/// Read-only abstraction over a contiguous 3D little-endian `UInt16` image ribbon
/// `(rows × cols × channels)`, unifying in-memory `ImageU16` and memory-mapped `NpyArray`.
package protocol RibbonU16Source {
    var rows: Int { get }
    var cols: Int { get }
    var channels: Int { get }

    /// Invokes `body` with a raw buffer pointer covering the validated contiguous little-endian
    /// `UInt16` payload of `rows * cols * channels * 2` bytes (or an empty buffer if any dimension is 0).
    func withU16PayloadBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R

    /// Returns an `ImageU16` containing the full ribbon payload (zero-copy when already `ImageU16`).
    func materializeU16() -> ImageU16
}

package extension RibbonU16Source {
    @inline(__always)
    var rowStrideBytes: Int {
        cols * channels * MemoryLayout<UInt16>.stride
    }

    func materializeU16() -> ImageU16 {
        let h = max(rows, 0)
        let w = max(cols, 0)
        let ch = max(channels, 0)
        guard h > 0, w > 0, ch > 0 else {
            return ImageU16(rows: 0, cols: 0, channels: ch, data: [])
        }
        let (rowElems, ovRow) = w.multipliedReportingOverflow(by: ch)
        let (strideBytes, ovStride) = rowElems.multipliedReportingOverflow(by: MemoryLayout<UInt16>.stride)
        let (needBytes, ovNeed) = h.multipliedReportingOverflow(by: strideBytes)
        guard !ovRow, !ovStride, !ovNeed else {
            return ImageU16(rows: 0, cols: 0, channels: ch, data: [])
        }
        return withU16PayloadBytes { raw in
            guard let srcBase = raw.baseAddress, raw.count >= needBytes else {
                return ImageU16(rows: 0, cols: 0, channels: ch, data: [])
            }
            var out = ImageU16(uninitializedRows: h, cols: w, channels: ch)
            out.data.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return }
                memcpy(dstBase, srcBase, needBytes)
            }
            return out
        }
    }

    /// Parallel box-averaging downsample over each `step × step` block, preserving exact integer
    /// half-up rounding `(sum + area / 2) / area`.
    func downsampleBoxAvg(step: Int) -> ImageU16 {
        if step <= 1 {
            return materializeU16()
        }
        let h = rows
        let w = cols
        let ch = channels
        guard h > 0, w > 0, ch > 0 else {
            return ImageU16(rows: 0, cols: 0, channels: max(ch, 0), data: [])
        }
        let effStep = min(step, max(h, w))
        let oh = max(1, h / effStep)
        let ow = max(1, w / effStep)
        let fy = min(effStep, h)
        let fx = min(effStep, w)

        let (pxBytes, ovPx) = ch.multipliedReportingOverflow(by: MemoryLayout<UInt16>.stride)
        let (strideBytes, ovStride) = w.multipliedReportingOverflow(by: pxBytes)
        let (needBytes, ovNeed) = h.multipliedReportingOverflow(by: strideBytes)
        let (accCount, ovAcc) = ow.multipliedReportingOverflow(by: ch)
        let (_, ovOutElems) = oh.multipliedReportingOverflow(by: accCount)
        let blkStrideBytes: Int
        if ow > 1 {
            let (b, ovBlk) = effStep.multipliedReportingOverflow(by: pxBytes)
            guard !ovBlk else {
                return ImageU16(rows: 0, cols: 0, channels: ch, data: [])
            }
            blkStrideBytes = b
        } else {
            blkStrideBytes = 0
        }
        guard !ovPx, !ovStride, !ovNeed, !ovAcc, !ovOutElems else {
            return ImageU16(rows: 0, cols: 0, channels: ch, data: [])
        }
        // Safe from overflow: h * w * ch * 2 <= Int.max implies fy * fx <= h * w < 2^62.
        let area = UInt64(fy) * UInt64(fx)
        let halfArea = area / 2

        return withU16PayloadBytes { raw in
            guard let srcBase = raw.baseAddress, raw.count >= needBytes else {
                return ImageU16(rows: 0, cols: 0, channels: ch, data: [])
            }
            var out = ImageU16(uninitializedRows: oh, cols: ow, channels: ch)
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let dst = dstBuf.baseAddress else { return }
                parallelRowRanges(oh) { oyRange in
                    var acc = [UInt64](repeating: 0, count: accCount)
                    acc.withUnsafeMutableBufferPointer { accBuf in
                        guard let accPtr = accBuf.baseAddress else { return }
                        for oy in oyRange {
                            memset(accPtr, 0, accCount * MemoryLayout<UInt64>.stride)
                            let sy0 = oy * effStep
                            if ch == 3 {
                                for dy in 0..<fy {
                                    let rowPtr = srcBase.advanced(by: (sy0 + dy) * strideBytes)
                                    for ox in 0..<ow {
                                        let blkPtr = rowPtr.advanced(by: ox * blkStrideBytes)
                                        var s0: UInt64 = 0
                                        var s1: UInt64 = 0
                                        var s2: UInt64 = 0
                                        var byteOff = 0
                                        for _ in 0..<fx {
                                            s0 &+= UInt64(UInt16(littleEndian: blkPtr.loadUnaligned(fromByteOffset: byteOff, as: UInt16.self)))
                                            s1 &+= UInt64(UInt16(littleEndian: blkPtr.loadUnaligned(fromByteOffset: byteOff &+ 2, as: UInt16.self)))
                                            s2 &+= UInt64(UInt16(littleEndian: blkPtr.loadUnaligned(fromByteOffset: byteOff &+ 4, as: UInt16.self)))
                                            byteOff &+= 6
                                        }
                                        let ap = ox * 3
                                        accPtr[ap] &+= s0
                                        accPtr[ap + 1] &+= s1
                                        accPtr[ap + 2] &+= s2
                                    }
                                }
                            } else {
                                for dy in 0..<fy {
                                    let rowPtr = srcBase.advanced(by: (sy0 + dy) * strideBytes)
                                    for ox in 0..<ow {
                                        let blkPtr = rowPtr.advanced(by: ox * blkStrideBytes)
                                        let ap = ox * ch
                                        for dx in 0..<fx {
                                            let pBytes = dx * pxBytes
                                            for c in 0..<ch {
                                                accPtr[ap + c] &+= UInt64(UInt16(littleEndian: blkPtr.loadUnaligned(fromByteOffset: pBytes &+ c &* 2, as: UInt16.self)))
                                            }
                                        }
                                    }
                                }
                            }
                            let dRow = dst.advanced(by: oy * accCount)
                            for j in 0..<accCount {
                                dRow[j] = UInt16((accPtr[j] &+ halfArea) / area)
                            }
                        }
                    }
                }
            }
            return out
        }
    }

    /// Box-averages the ribbon so its longest dimension is at most `maxPx`.
    func shrinkBoxAvg(maxPx: Int) -> ImageU16 {
        guard rows > 0, cols > 0, channels > 0 else {
            return materializeU16()
        }
        let longSide = max(rows, cols)
        let targetMax = max(1, maxPx)
        let step = targetMax >= longSide ? 1 : ((longSide - 1) / targetMax + 1)
        return downsampleBoxAvg(step: step)
    }
}

extension ImageU16: RibbonU16Source {
    package func materializeU16() -> ImageU16 {
        self
    }

    package func withU16PayloadBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try data.withUnsafeBytes { raw in
            try body(raw)
        }
    }
}

/// Validated wrapper over a memory-mapped 3D `<u2`/`|u2` `NpyArray`.
/// Validates dtype, 3D shape, integer overflow, and payload bounds once at initialization.
package struct MappedRibbonU16: RibbonU16Source {
    package let array: NpyArray
    package let rows: Int
    package let cols: Int
    package let channels: Int
    package let byteCount: Int

    package init(_ mapped: NpyArray) throws {
        guard mapped.descr == "<u2" || mapped.descr == "|u2" else {
            throw PakonImageError.message("npy: expected <u2, got \(mapped.descr)")
        }
        guard mapped.shape.count == 3 else {
            throw PakonImageError.message("npy: expected 3D shape, got \(mapped.shape)")
        }
        let h = mapped.shape[0]
        let w = mapped.shape[1]
        let ch = mapped.shape[2]
        guard h >= 0, w >= 0, ch >= 0 else {
            throw PakonImageError.message("npy: invalid shape \(mapped.shape)")
        }
        let (rowElems, ovRow) = w.multipliedReportingOverflow(by: ch)
        let (strideBytes, ovStride) = rowElems.multipliedReportingOverflow(by: 2)
        let (needBytes, ovTotal) = h.multipliedReportingOverflow(by: strideBytes)
        guard !ovRow && !ovStride && !ovTotal,
              mapped.payloadOffset >= 0,
              mapped.payloadOffset <= mapped.data.count,
              needBytes <= mapped.data.count - mapped.payloadOffset else {
            throw PakonImageError.message("npy: truncated payload")
        }
        self.array = mapped
        self.rows = h
        self.cols = w
        self.channels = ch
        self.byteCount = needBytes
    }

    package func withU16PayloadBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try array.data.withUnsafeBytes { raw in
            guard byteCount > 0, let rawBase = raw.baseAddress else {
                return try body(UnsafeRawBufferPointer(start: nil, count: 0))
            }
            let slice = UnsafeRawBufferPointer(
                start: rawBase.advanced(by: array.payloadOffset),
                count: byteCount
            )
            return try body(slice)
        }
    }
}
