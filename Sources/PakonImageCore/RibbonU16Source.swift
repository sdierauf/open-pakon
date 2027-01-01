import Foundation

/// Read-only abstraction over a contiguous 3D little-endian `UInt16` image ribbon
/// `(rows × cols × channels)`, unifying in-memory `ImageU16` and memory-mapped `NpyArray`.
public protocol RibbonU16Source {
    var rows: Int { get }
    var cols: Int { get }
    var channels: Int { get }

    /// Invokes `body` with a raw buffer pointer covering the validated contiguous little-endian
    /// `UInt16` payload of `rows * cols * channels * 2` bytes (or an empty buffer if any dimension is 0).
    func withU16PayloadBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R

    /// Returns an `ImageU16` containing the full ribbon payload (zero-copy when already `ImageU16`).
    func materializeU16() -> ImageU16
}

public extension RibbonU16Source {
    @inline(__always)
    var rowStrideBytes: Int {
        cols * channels * MemoryLayout<UInt16>.stride
    }

    func materializeU16() -> ImageU16 {
        let h = max(rows, 0)
        let w = max(cols, 0)
        let ch = max(channels, 0)
        guard h > 0, w > 0, ch > 0 else {
            return ImageU16(rows: h, cols: w, channels: ch)
        }
        let needBytes = h * w * ch * MemoryLayout<UInt16>.stride
        var out = ImageU16(uninitializedRows: h, cols: w, channels: ch)
        withU16PayloadBytes { raw in
            guard let srcBase = raw.baseAddress, raw.count >= needBytes else { return }
            out.data.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return }
                memcpy(dstBase, srcBase, needBytes)
            }
        }
        return out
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
            return ImageU16(rows: 0, cols: 0, channels: max(ch, 0))
        }
        let oh = max(1, h / step)
        let ow = max(1, w / step)
        let fy = min(step, h)
        let fx = min(step, w)
        let area = UInt64(fy) * UInt64(fx)
        let halfArea = area / 2
        let strideBytes = w * ch * 2
        let accCount = ow * ch
        var out = ImageU16(uninitializedRows: oh, cols: ow, channels: ch)

        withU16PayloadBytes { raw in
            guard let srcBase = raw.baseAddress, raw.count >= h * strideBytes else { return }
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let dst = dstBuf.baseAddress else { return }
                parallelRowRanges(oh) { oyRange in
                    var acc = [UInt64](repeating: 0, count: accCount)
                    acc.withUnsafeMutableBufferPointer { accBuf in
                        guard let accPtr = accBuf.baseAddress else { return }
                        for oy in oyRange {
                            memset(accPtr, 0, accCount * MemoryLayout<UInt64>.stride)
                            let sy0 = oy * step
                            if ch == 3 {
                                let blkStrideBytes = step * 6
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
                                let pxBytes = ch * 2
                                let blkStrideBytes = step * pxBytes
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
        }
        return out
    }

    /// Box-averages the ribbon so its longest dimension is at most `maxPx`.
    func shrinkBoxAvg(maxPx: Int) -> ImageU16 {
        guard rows > 0, cols > 0, channels > 0 else {
            return materializeU16()
        }
        let targetMax = max(1, maxPx)
        let step = max(1, (max(rows, cols) + targetMax - 1) / targetMax)
        return downsampleBoxAvg(step: step)
    }
}

extension ImageU16: RibbonU16Source {
    public func materializeU16() -> ImageU16 {
        self
    }

    public func withU16PayloadBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try data.withUnsafeBytes { raw in
            try body(raw)
        }
    }
}

/// Validated wrapper over a memory-mapped 3D `<u2`/`|u2` `NpyArray`.
/// Validates dtype, 3D shape, integer overflow, and payload bounds once at initialization.
public struct MappedRibbonU16: RibbonU16Source {
    public let array: NpyArray
    public let rows: Int
    public let cols: Int
    public let channels: Int
    public let byteCount: Int

    public init(_ mapped: NpyArray) throws {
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

    public func withU16PayloadBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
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
