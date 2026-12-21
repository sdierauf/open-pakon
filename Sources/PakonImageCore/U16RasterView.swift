import Foundation

/// Read-only view unifying `ImageU16` and memory-mapped `NpyArray` (`<u2`) so framing,
/// strip extraction, and dmin/density measurement share a single implementation.
public struct U16RasterView {
    public let rows: Int
    public let cols: Int
    public let channels: Int
    private let image: ImageU16?
    private let npy: NpyArray?

    public init(_ image: ImageU16) {
        self.rows = image.rows
        self.cols = image.cols
        self.channels = image.channels
        self.image = image
        self.npy = nil
    }

    public init?(_ npy: NpyArray) {
        guard npy.descr == "<u2" || npy.descr == "|u2", npy.shape.count == 3 else { return nil }
        self.rows = npy.shape[0]
        self.cols = npy.shape[1]
        self.channels = npy.shape[2]
        self.image = nil
        self.npy = npy
    }

    @inline(__always)
    public func pixel(row y: Int, col x: Int, channel c: Int) -> UInt16 {
        if let image { return image[y, x, c] }
        let npy = self.npy!
        let byteOff = npy.payloadOffset + ((y * cols + x) * channels + c) * 2
        return npy.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, byteOff + 2 <= raw.count else { return 0 }
            var v: UInt16 = 0
            memcpy(&v, base.advanced(by: byteOff), 2)
            return UInt16(littleEndian: v)
        }
    }

    /// Block-average downsample of a row/col slice into an `ImageU16` with exact integer rounding.
    public func downsampleRegion(r0: Int, c0: Int, r1: Int, c1: Int, step: Int) -> ImageU16 {
        let s = max(1, step)
        let cr0 = max(0, min(r0, rows))
        let cr1 = max(cr0, min(r1, rows))
        let cc0 = max(0, min(c0, cols))
        let cc1 = max(cc0, min(c1, cols))
        let outH = max(1, (cr1 - cr0) / s)
        let outW = max(1, (cc1 - cc0) / s)
        guard cr1 > cr0, cc1 > cc0, channels > 0 else {
            return ImageU16(rows: 0, cols: 0, channels: channels)
        }
        var out = ImageU16(rows: outH, cols: outW, channels: channels)
        let area = UInt64(s * s)
        let half = area / 2
        for oy in 0..<outH {
            let yBase = cr0 + oy * s
            for ox in 0..<outW {
                let xBase = cc0 + ox * s
                for c in 0..<channels {
                    var sum: UInt64 = 0
                    for dy in 0..<s {
                        for dx in 0..<s {
                            sum += UInt64(pixel(row: yBase + dy, col: xBase + dx, channel: c))
                        }
                    }
                    out[oy, ox, c] = UInt16(min(UInt64(UInt16.max), (sum + half) / area))
                }
            }
        }
        return out
    }
}
