import Foundation
import CoreGraphics
import CoreVideo
import Vision
import PakonImageCore
import PakonImageContracts
import PakonImageAutoGrade

// MARK: - Shared Internal Vision & Color Utilities

enum VisionPixelUtils {
    @inline(__always)
    static func clamp01(_ v: Double) -> Double {
        guard v.isFinite else { return 0.0 }
        return min(max(v, 0.0), 1.0)
    }

    @inline(__always)
    static func clamp01(_ v: Float) -> Float {
        guard v.isFinite else { return 0.0 }
        return min(max(v, 0.0), 1.0)
    }

    @inline(__always)
    static func srgbToLinear(_ c: Float) -> Float {
        let v = clamp01(c)
        return v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    static func srgbToLinear(_ c: Double) -> Double {
        let v = clamp01(c)
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    static func luma(r: Double, g: Double, b: Double) -> Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    @inline(__always)
    static func unpackRGBNormalized(
        _ ptr: UnsafePointer<UInt8>,
        offset: Int,
        channels: Int,
        isGrey: Bool = false
    ) -> (r: Double, g: Double, b: Double) {
        let inv255 = 1.0 / 255.0
        if channels >= 3 && !isGrey {
            return (
                Double(ptr[offset]) * inv255,
                Double(ptr[offset + 1]) * inv255,
                Double(ptr[offset + 2]) * inv255
            )
        }
        let v = Double(ptr[offset]) * inv255
        return (v, v, v)
    }

    @inline(__always)
    static func unpackRGBNormalized(
        _ data: [UInt8],
        offset: Int,
        channels: Int,
        isGrey: Bool = false
    ) -> (r: Double, g: Double, b: Double) {
        let inv255 = 1.0 / 255.0
        if channels >= 3 && !isGrey {
            return (
                Double(data[offset]) * inv255,
                Double(data[offset + 1]) * inv255,
                Double(data[offset + 2]) * inv255
            )
        }
        let v = Double(data[offset]) * inv255
        return (v, v, v)
    }

    @inline(__always)
    static func unpackRGBNormalizedF(
        _ data: [UInt8],
        offset: Int,
        channels: Int,
        isGrey: Bool = false
    ) -> (r: Float, g: Float, b: Float) {
        let inv255: Float = 1.0 / 255.0
        if channels >= 3 && !isGrey {
            return (
                Float(data[offset]) * inv255,
                Float(data[offset + 1]) * inv255,
                Float(data[offset + 2]) * inv255
            )
        }
        let v = Float(data[offset]) * inv255
        return (v, v, v)
    }

    /// Blue/cyan sky hue-chroma strength in `[0, 1]` shared by orientation and scene heuristics.
    @inline(__always)
    static func blueSkyStrength(
        r: Double,
        g: Double,
        b: Double,
        requireGreenAboveRed: Bool,
        bias: Double,
        scale: Double
    ) -> Double {
        guard (b - r) > 0.08 && b > 0.28 && (b + 0.04) >= g else { return 0.0 }
        if requireGreenAboveRed && g < (r - 0.03) { return 0.0 }
        return min(1.0, ((b - r) - bias) / scale)
    }

    /// Green-dominant foliage strength in `[0, 1]` shared by orientation and scene heuristics.
    @inline(__always)
    static func foliageStrength(
        r: Double,
        g: Double,
        b: Double,
        luma: Double,
        minBlueGap: Double,
        minLuma: Double,
        maxLuma: Double,
        exclusiveMaxLuma: Bool = false,
        scale: Double
    ) -> Double {
        let lumaOk = luma >= minLuma && (exclusiveMaxLuma ? (luma < maxLuma) : (luma <= maxLuma))
        guard lumaOk && (g - r) > 0.04 && (g - b) > minBlueGap else { return 0.0 }
        return min(1.0, min((g - r) / scale, (g - b) / scale))
    }

    /// Iterates destination pixels and their corresponding source box windows `(yRange, xRange)`.
    @inline(__always)
    static func forEachBoxWindow(
        srcW: Int,
        srcH: Int,
        dstW: Int,
        dstH: Int,
        _ body: (_ dstIdx: Int, _ yRange: Range<Int>, _ xRange: Range<Int>) -> Void
    ) {
        let sx = Double(srcW) / Double(dstW)
        let sy = Double(srcH) / Double(dstH)
        for dy in 0..<dstH {
            let y0 = min(srcH - 1, Int(floor(Double(dy) * sy)))
            let y1 = max(y0 + 1, min(srcH, Int(ceil(Double(dy + 1) * sy))))
            let dstRow = dy * dstW
            for dx in 0..<dstW {
                let x0 = min(srcW - 1, Int(floor(Double(dx) * sx)))
                let x1 = max(x0 + 1, min(srcW, Int(ceil(Double(dx + 1) * sx))))
                body(dstRow + dx, y0..<y1, x0..<x1)
            }
        }
    }

    /// Shared 2D area box-averaging resampler for `[0, 1]` float masks.
    @inline(__always)
    static func boxAverageFloatMask(
        srcW: Int,
        srcH: Int,
        dstW: Int,
        dstH: Int,
        sample: (_ x: Int, _ y: Int) -> Float
    ) -> [Float] {
        var out = [Float](repeating: 0.0, count: dstW * dstH)
        forEachBoxWindow(srcW: srcW, srcH: srcH, dstW: dstW, dstH: dstH) { dstIdx, yRange, xRange in
            var sum: Float = 0.0
            var cnt = 0
            for syIdx in yRange {
                for sxIdx in xRange {
                    sum += sample(sxIdx, syIdx)
                    cnt += 1
                }
            }
            out[dstIdx] = cnt > 0 ? clamp01(sum / Float(cnt)) : 0.0
        }
        return out
    }

    /// Converts sRGB `[0, 1]` to Björn Ottosson's perceptual Oklab `(L, a, b)`.
    @inline(__always)
    static func srgbToOklab(_ r: Float, _ g: Float, _ b: Float) -> (L: Float, a: Float, b: Float) {
        let lr = srgbToLinear(r)
        let lg = srgbToLinear(g)
        let lb = srgbToLinear(b)

        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb

        let l_ = cbrtf(max(l, 0.0))
        let m_ = cbrtf(max(m, 0.0))
        let s_ = cbrtf(max(s, 0.0))

        let L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let A = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let B = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        return (L, A, B)
    }

    /// Converts `ImageU8` (1-ch grey, 2-ch grey+alpha, 3-ch RGB, or 4-ch RGBA)
    /// into an owned sRGB RGBA8888 `CGImage` (`noneSkipLast`, opaque alpha = 255).
    /// Never uses `bytesNoCopy` with escaping closures.
    static func makeOwnedRGBACGImage(from image: ImageU8) -> CGImage? {
        let width = image.cols
        let height = image.rows
        let ch = image.channels
        guard width > 0, height > 0, ch > 0, image.data.count >= width * height * ch else {
            return nil
        }

        let pixelCount = width * height
        var rgba = Data(count: pixelCount * 4)
        image.data.withUnsafeBufferPointer { srcBuf in
            rgba.withUnsafeMutableBytes { dstRaw in
                guard let src = srcBuf.baseAddress,
                      let dst = dstRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return
                }
                switch ch {
                case 1:
                    for i in 0..<pixelCount {
                        let v = src[i]
                        let d = i * 4
                        dst[d] = v
                        dst[d + 1] = v
                        dst[d + 2] = v
                        dst[d + 3] = 255
                    }
                case 2:
                    for i in 0..<pixelCount {
                        let v = src[i * 2]
                        let d = i * 4
                        dst[d] = v
                        dst[d + 1] = v
                        dst[d + 2] = v
                        dst[d + 3] = 255
                    }
                case 3:
                    for i in 0..<pixelCount {
                        let s = i * 3
                        let d = i * 4
                        dst[d] = src[s]
                        dst[d + 1] = src[s + 1]
                        dst[d + 2] = src[s + 2]
                        dst[d + 3] = 255
                    }
                default:
                    for i in 0..<pixelCount {
                        let s = i * ch
                        let d = i * 4
                        dst[d] = src[s]
                        dst[d + 1] = src[s + 1]
                        dst[d + 2] = src[s + 2]
                        dst[d + 3] = 255
                    }
                }
            }
        }

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: rgba as CFData) else {
            return nil
        }

        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Downsamples an `ImageU8` using area box-averaging so max side <= `maxDimension`.
    static func downsample(_ image: ImageU8, maxDimension: Int) -> ImageU8 {
        guard image.rows > 0, image.cols > 0, image.channels > 0,
              image.data.count >= image.rows * image.cols * image.channels else {
            return image
        }
        let maxSide = max(image.rows, image.cols)
        guard maxDimension > 0, maxSide > maxDimension else {
            return image
        }
        let scale = Double(maxDimension) / Double(maxSide)
        let outW = max(1, Int((Double(image.cols) * scale).rounded()))
        let outH = max(1, Int((Double(image.rows) * scale).rounded()))
        return resizeRGB(image, outWidth: outW, outHeight: outH)
    }

    /// Box-averages an `ImageU8` to exact `(outWidth, outHeight)`, keeping `channels` (1 or 3).
    static func resizeRGB(_ image: ImageU8, outWidth: Int, outHeight: Int) -> ImageU8 {
        let inW = image.cols
        let inH = image.rows
        let ch = image.channels
        let outCh = ch >= 3 ? 3 : 1
        guard inW > 0, inH > 0, outWidth > 0, outHeight > 0, ch > 0,
              image.data.count >= inW * inH * ch else {
            return ImageU8(rows: max(0, outHeight), cols: max(0, outWidth), channels: outCh)
        }
        var out = ImageU8(uninitializedRows: outHeight, cols: outWidth, channels: outCh)

        image.data.withUnsafeBufferPointer { srcBuf in
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                forEachBoxWindow(srcW: inW, srcH: inH, dstW: outWidth, dstH: outHeight) { dstIdx, yRange, xRange in
                    var c0 = 0
                    var c1 = 0
                    var c2 = 0
                    var count = 0
                    for syIdx in yRange {
                        let rowOff = syIdx * inW * ch
                        for sxIdx in xRange {
                            let off = rowOff + sxIdx * ch
                            if outCh == 3 {
                                c0 += Int(src[off])
                                c1 += Int(src[off + 1])
                                c2 += Int(src[off + 2])
                            } else {
                                c0 += Int(src[off])
                            }
                            count += 1
                        }
                    }
                    let dOff = dstIdx * outCh
                    if count > 0 {
                        if outCh == 3 {
                            dst[dOff] = UInt8(min(255, max(0, (c0 + count / 2) / count)))
                            dst[dOff + 1] = UInt8(min(255, max(0, (c1 + count / 2) / count)))
                            dst[dOff + 2] = UInt8(min(255, max(0, (c2 + count / 2) / count)))
                        } else {
                            dst[dOff] = UInt8(min(255, max(0, (c0 + count / 2) / count)))
                        }
                    } else {
                        for k in 0..<outCh { dst[dOff + k] = 0 }
                    }
                }
            }
        }
        return out
    }

    /// Renders a `CGImage` into an owned `[UInt8]` RGB buffer of `(outWidth, outHeight)`.
    static func extractRGBGrid(from cgImage: CGImage, outWidth: Int, outHeight: Int) -> ImageU8? {
        guard outWidth > 0, outHeight > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let bpr = outWidth * 4
        var rgba = [UInt8](repeating: 0, count: outHeight * bpr)
        let ok = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let ptr = raw.baseAddress,
                  let ctx = CGContext(
                      data: ptr,
                      width: outWidth,
                      height: outHeight,
                      bitsPerComponent: 8,
                      bytesPerRow: bpr,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
            return true
        }
        guard ok else { return nil }

        var rgb = ImageU8(uninitializedRows: outHeight, cols: outWidth, channels: 3)
        let count = outWidth * outHeight
        rgba.withUnsafeBufferPointer { srcBuf in
            rgb.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                for i in 0..<count {
                    dst[i * 3] = src[i * 4]
                    dst[i * 3 + 1] = src[i * 4 + 1]
                    dst[i * 3 + 2] = src[i * 4 + 2]
                }
            }
        }
        return rgb
    }

    /// Synchronously extracts a downsampled float mask `[0, 1]` (row-major, top-left origin)
    /// from a `CVPixelBuffer`. Never escapes `CVPixelBuffer` across async boundaries.
    static func extractFloatMask(from pixelBuffer: CVPixelBuffer, outWidth: Int, outHeight: Int) -> [Float]? {
        guard outWidth > 0, outHeight > 0 else { return nil }
        let lockStatus = CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        guard lockStatus == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        @inline(__always)
        func sampleNormalized(x: Int, y: Int) -> Float {
            let rowPtr = base.advanced(by: y * bpr)
            switch format {
            case kCVPixelFormatType_OneComponent32Float:
                let v = rowPtr.loadUnaligned(fromByteOffset: x * MemoryLayout<Float>.size, as: Float.self)
                return clamp01(v)
            case kCVPixelFormatType_OneComponent16Half:
                let bits = rowPtr.loadUnaligned(fromByteOffset: x * MemoryLayout<UInt16>.size, as: UInt16.self)
                return clamp01(Float(Float16(bitPattern: bits)))
            case kCVPixelFormatType_OneComponent16:
                let v = rowPtr.loadUnaligned(fromByteOffset: x * MemoryLayout<UInt16>.size, as: UInt16.self)
                return clamp01(Float(v) / 65535.0)
            case kCVPixelFormatType_OneComponent8:
                let v = rowPtr.loadUnaligned(fromByteOffset: x, as: UInt8.self)
                return clamp01(Float(v) / 255.0)
            default:
                return 0.0
            }
        }

        return boxAverageFloatMask(srcW: width, srcH: height, dstW: outWidth, dstH: outHeight) { x, y in
            sampleNormalized(x: x, y: y)
        }
    }

    /// Synchronously extracts a float mask from a macOS 27 `CVReadOnlyPixelBuffer`.
    static func extractFloatMask(from readOnlyBuffer: CVReadOnlyPixelBuffer, outWidth: Int, outHeight: Int) -> [Float]? {
        readOnlyBuffer.withUnsafeBuffer { pb in
            extractFloatMask(from: pb, outWidth: outWidth, outHeight: outHeight)
        }
    }

    /// Synchronously reads the integer instance ID at top-left normalized point `(x, y)`
    /// from an `InstanceMaskObservation.allInstancesMask` pixel buffer.
    static func readInstanceID(from pixelBuffer: CVPixelBuffer, normalizedX x: Double, normalizedY y: Double) -> Int {
        let lockStatus = CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        guard lockStatus == kCVReturnSuccess else { return 0 }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return 0
        }

        let px = min(width - 1, max(0, Int((clamp01(x) * Double(width - 1)).rounded())))
        let py = min(height - 1, max(0, Int((clamp01(y) * Double(height - 1)).rounded())))
        let rowPtr = base.advanced(by: py * bpr)

        switch format {
        case kCVPixelFormatType_OneComponent8:
            return Int(rowPtr.loadUnaligned(fromByteOffset: px, as: UInt8.self))
        case kCVPixelFormatType_OneComponent16:
            return Int(rowPtr.loadUnaligned(fromByteOffset: px * MemoryLayout<UInt16>.size, as: UInt16.self))
        case kCVPixelFormatType_OneComponent32Float:
            let v = rowPtr.loadUnaligned(fromByteOffset: px * MemoryLayout<Float>.size, as: Float.self)
            return v.isFinite ? max(0, Int(v.rounded())) : 0
        default:
            return 0
        }
    }

    /// Extracts an instance mask synchronously from an `InstanceMaskObservation` without
    /// letting any `CVPixelBuffer` cross an `await`.
    static func extractAllInstancesMask(
        from observation: InstanceMaskObservation,
        outWidth: Int,
        outHeight: Int
    ) -> [Float]? {
        guard !observation.allInstances.isEmpty,
              let pb = try? observation.generateMask(for: observation.allInstances) else {
            return nil
        }
        return extractFloatMask(from: pb, outWidth: outWidth, outHeight: outHeight)
    }

    /// Checks `allInstancesMask` at top-left normalized point `(x, y)` and generates the
    /// `[0, 1]` mask strictly for that single instance ID.
    static func extractSingleInstanceMask(
        from observation: InstanceMaskObservation,
        atNormalizedX x: Double,
        y: Double,
        outWidth: Int,
        outHeight: Int
    ) -> [Float]? {
        guard !observation.allInstances.isEmpty else { return nil }
        let instanceID = observation.allInstancesMask.pixelBuffer.withUnsafeBuffer { pb in
            readInstanceID(from: pb, normalizedX: x, normalizedY: y)
        }
        guard instanceID > 0, observation.allInstances.contains(instanceID) else {
            return nil
        }
        guard let pb = try? observation.generateMask(for: IndexSet(integer: instanceID)) else {
            return nil
        }
        return extractFloatMask(from: pb, outWidth: outWidth, outHeight: outHeight)
    }

    static func mean(_ values: [Float]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        var sum = 0.0
        for v in values where v.isFinite {
            sum += Double(v)
        }
        return clamp01(sum / Double(values.count))
    }

    /// Zero-centered, sum-preserving WB offset snap matching `AutoGrade.swift` convention.
    static func snapZeroCenteredRGB(
        _ r: Double,
        _ g: Double,
        _ b: Double,
        limit: Int32 = 400,
        deadzone: Double = 3.0,
        stepSize: Int32 = 5
    ) -> (Int32, Int32, Int32) {
        let mean = (r + g + b) / 3.0
        let cr = min(max(r - mean, Double(-limit)), Double(limit))
        let cg = min(max(g - mean, Double(-limit)), Double(limit))
        let cb = min(max(b - mean, Double(-limit)), Double(limit))

        let mean2 = (cr + cg + cb) / 3.0
        let zr = cr - mean2
        let zg = cg - mean2
        let zb = cb - mean2

        if max(abs(zr), max(abs(zg), abs(zb))) < deadzone {
            return (0, 0, 0)
        }

        let raw = [zr, zg, zb]
        let stepD = Double(stepSize)
        var snapped: [Int32] = raw.map { v in
            let s = Int32((v / stepD).rounded()) * stepSize
            return min(max(s, -limit), limit)
        }

        var sum = snapped[0] + snapped[1] + snapped[2]
        var guardCount = 0
        while sum != 0 && guardCount < 32 {
            guardCount += 1
            let step: Int32 = sum > 0 ? -stepSize : stepSize
            var bestIdx = -1
            var bestScore = -Double.infinity
            for i in 0..<3 {
                let candidate = snapped[i] + step
                if candidate < -limit || candidate > limit { continue }
                let residual = Double(snapped[i]) - raw[i]
                let score = (step < 0) ? residual : -residual
                if score > bestScore {
                    bestScore = score
                    bestIdx = i
                }
            }
            guard bestIdx >= 0 else { break }
            snapped[bestIdx] += step
            sum += step
        }

        return (snapped[0], snapped[1], snapped[2])
    }

    static func pointInPolygon(_ x: Double, _ y: Double, polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let xi = Double(polygon[i].x)
            let yi = Double(polygon[i].y)
            let xj = Double(polygon[j].x)
            let yj = Double(polygon[j].y)
            if ((yi > y) != (yj > y)) {
                let intersectX = (xj - xi) * (y - yi) / (yj - yi) + xi
                if x < intersectX {
                    inside.toggle()
                }
            }
            j = i
        }
        return inside
    }

    static func resampleMask(_ mask: [Float], srcW: Int, srcH: Int, dstW: Int, dstH: Int) -> [Float] {
        guard srcW > 0, srcH > 0, dstW > 0, dstH > 0, mask.count == srcW * srcH else {
            return [Float](repeating: 0.0, count: max(0, dstW * dstH))
        }
        if srcW == dstW && srcH == dstH {
            return mask
        }
        return boxAverageFloatMask(srcW: srcW, srcH: srcH, dstW: dstW, dstH: dstH) { x, y in
            mask[y * srcW + x]
        }
    }
}

// MARK: - Vision Semantics Analyzer

/// Produces `AutoGrade.VisionHints` using macOS 27 Vision APIs in a single
/// `ImageRequestHandler` batch, fused with deterministic spatial pixel heuristics
/// for headless/offline resilience.
///
/// // INTEGRATION_HOOK: `FaceHint.meanSkinRGB` uses normalized `[0, 1]` sRGB `[r, g, b]`.
/// // INTEGRATION_HOOK: All masks (`skinMask`, `subjectMask`, `skyMask`) are row-major
/// // top-left origin `[Float]` arrays in `[0, 1]` of length `maskWidth * maskHeight`
/// // (or `nil`; when all three are `nil`, `maskWidth == 0 && maskHeight == 0`).
package enum VisionSemanticsAnalyzer {
    package static let defaultMaskSize: Int = 64

    /// Converts an `ImageU8` (1-ch grey, 2-ch, 3-ch RGB, or 4-ch RGBA) to an owned
    /// sRGB RGBA8888 `CGImage`. Safe across threads and async boundaries.
    package static func makeCGImage(from image: ImageU8) -> CGImage? {
        VisionPixelUtils.makeOwnedRGBACGImage(from: image)
    }

    // MARK: - Feature Print Encoding & Distance Helpers

    /// Encodes a Vision `FeaturePrintObservation` using `JSONEncoder` (`Codable`).
    package static func encodeFeaturePrint(_ observation: FeaturePrintObservation) -> Data? {
        try? JSONEncoder().encode(observation)
    }

    /// Decodes a `FeaturePrintObservation` previously encoded with `encodeFeaturePrint(_:)`.
    package static func decodeFeaturePrint(_ data: Data) -> FeaturePrintObservation? {
        guard !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(FeaturePrintObservation.self, from: data)
    }

    /// Safely reads raw float elements from a `FeaturePrintObservation`'s byte payload
    /// using unaligned loads so misaligned buffers can never trap.
    package static func featurePrintRawFloats(_ observation: FeaturePrintObservation) -> [Float] {
        let count = observation.elementCount
        guard count > 0 else { return [] }
        switch observation.elementType {
        case .float:
            let elemSize = MemoryLayout<Float>.size
            guard observation.data.count >= count * elemSize else { return [] }
            return observation.data.withUnsafeBytes { raw in
                var out = [Float]()
                out.reserveCapacity(count)
                for i in 0..<count {
                    let v = raw.loadUnaligned(fromByteOffset: i * elemSize, as: Float.self)
                    out.append(v.isFinite ? v : 0.0)
                }
                return out
            }
        case .double:
            let elemSize = MemoryLayout<Double>.size
            guard observation.data.count >= count * elemSize else { return [] }
            return observation.data.withUnsafeBytes { raw in
                var out = [Float]()
                out.reserveCapacity(count)
                for i in 0..<count {
                    let v = raw.loadUnaligned(fromByteOffset: i * elemSize, as: Double.self)
                    out.append(v.isFinite ? Float(v) : 0.0)
                }
                return out
            }
        @unknown default:
            return []
        }
    }

    /// Computes distance between two encoded `FeaturePrintObservation` `Data` blobs.
    /// Returns `nil` if either blob is empty/invalid or incompatible.
    package static func featurePrintDistance(between a: Data, and b: Data) -> Double? {
        guard let fpA = decodeFeaturePrint(a),
              let fpB = decodeFeaturePrint(b),
              fpA.elementCount == fpB.elementCount,
              fpA.elementType == fpB.elementType else {
            return nil
        }
        if let d = try? fpA.distance(to: fpB), d.isFinite {
            return max(0.0, d)
        }
        // Safe unaligned L2 fallback if Vision's distance method errors.
        let vecA = featurePrintRawFloats(fpA)
        let vecB = featurePrintRawFloats(fpB)
        guard !vecA.isEmpty, vecA.count == vecB.count else { return nil }
        var sumSq = 0.0
        for i in 0..<vecA.count {
            let diff = Double(vecA[i] - vecB[i])
            sumSq += diff * diff
        }
        let dist = sqrt(sumSq)
        return dist.isFinite ? dist : nil
    }

    // MARK: - Analysis Entry Points

    /// Analyzes an `ImageU8` into `AutoGrade.VisionHints` using macOS 27 Vision APIs
    /// with deterministic pixel-heuristic fallbacks.
    package static func analyze(image: ImageU8, maskSize: Int = defaultMaskSize) async -> AutoGrade.VisionHints {
        let clampedMaskSize = max(8, min(maskSize, 256))
        guard let cgImage = makeCGImage(from: image) else {
            return AutoGrade.VisionHints()
        }
        return await analyze(cgImage: cgImage, sourceImage: image, maskSize: clampedMaskSize)
    }

    private static let _installFeaturePrintProvider: Void = {
        VisionFeaturePrintProvider.install()
    }()

    /// Analyzes a `CGImage` (optionally reusing `sourceImage` for fast pixel heuristics)
    /// into `AutoGrade.VisionHints`.
    package static func analyze(
        cgImage: CGImage,
        sourceImage: ImageU8? = nil,
        maskSize: Int = defaultMaskSize
    ) async -> AutoGrade.VisionHints {
        _ = Self._installFeaturePrintProvider
        let clampedMaskSize = max(8, min(maskSize, 256))
        guard cgImage.width > 0, cgImage.height > 0 else {
            return AutoGrade.VisionHints()
        }

        let handler = ImageRequestHandler(cgImage)
        let requests: [any VisionRequest] = [
            DetectFaceLandmarksRequest(.revision4),
            GenerateForegroundInstanceMaskRequest(),
            GeneratePersonInstanceMaskRequest(),
            ClassifyImageRequest(),
            DetectHorizonRequest(),
            GenerateImageFeaturePrintRequest(),
            CalculateImageAestheticsScoresRequest(),
            DetectLensSmudgeRequest(),
        ]

        var detectedFaces: [FaceObservation] = []
        var foregroundMask: [Float]?
        var personMask: [Float]?
        var classifications: [String: Double] = [:]
        var horizonAngleDegrees: Double?
        var featurePrintData: Data?
        var aestheticsScore: Double?
        var isUtility = false
        var smudgeConfidence: Double?

        for await result in handler.performAll(requests) {
            switch result {
            case .detectFaceLandmarks(_, let observations):
                detectedFaces = observations

            case .generateForegroundInstanceMask(_, let observation):
                if let obs = observation {
                    foregroundMask = VisionPixelUtils.extractAllInstancesMask(
                        from: obs,
                        outWidth: clampedMaskSize,
                        outHeight: clampedMaskSize
                    )
                }

            case .generatePersonInstanceMask(_, let observation):
                if let obs = observation {
                    personMask = VisionPixelUtils.extractAllInstancesMask(
                        from: obs,
                        outWidth: clampedMaskSize,
                        outHeight: clampedMaskSize
                    )
                }

            case .classifyImage(_, let observations):
                let filtered = observations
                    .filter { $0.confidence.isFinite && $0.confidence >= 0.05 }
                    .sorted { $0.confidence > $1.confidence }
                    .prefix(32)
                for obs in filtered {
                    classifications[obs.identifier] = Double(VisionPixelUtils.clamp01(obs.confidence))
                }

            case .detectHorizon(_, let observation):
                if let obs = observation, obs.confidence >= 0.15 {
                    let deg = obs.angle.converted(to: .degrees).value
                    if deg.isFinite {
                        horizonAngleDegrees = deg
                    }
                }

            case .generateImageFeaturePrint(_, let observation):
                featurePrintData = encodeFeaturePrint(observation)

            case .calculateImageAestheticsScores(_, let observation):
                let score = Double(observation.overallScore)
                if score.isFinite {
                    aestheticsScore = score
                }
                isUtility = observation.isUtility

            case .detectLensSmudge(_, let observation):
                // macOS 26+ SmudgeObservation ONLY exposes `confidence: Float`.
                if observation.confidence.isFinite {
                    smudgeConfidence = Double(VisionPixelUtils.clamp01(observation.confidence))
                }

            case .error:
                // Gracefully degrade offline/headless per individual request.
                break

            default:
                break
            }
        }

        // Second pass for face capture quality only when faces are detected.
        var qualityByUUID: [UUID: Double] = [:]
        if !detectedFaces.isEmpty {
            var qualityReq = DetectFaceCaptureQualityRequest(.revision3)
            qualityReq.inputFaceObservations = detectedFaces
            if let qualityFaces = try? await handler.perform(qualityReq) {
                for qf in qualityFaces {
                    if let score = qf.captureQuality?.score, score.isFinite {
                        qualityByUUID[qf.uuid] = Double(VisionPixelUtils.clamp01(score))
                    }
                }
            }
        }

        // Prepare downsampled RGB grid for deterministic spatial heuristics and skin sampling.
        let isGreySource = (sourceImage?.channels == 1)
        let workRGB: ImageU8?
        if let src = sourceImage {
            workRGB = VisionPixelUtils.resizeRGB(src, outWidth: clampedMaskSize, outHeight: clampedMaskSize)
        } else {
            workRGB = VisionPixelUtils.extractRGBGrid(from: cgImage, outWidth: clampedMaskSize, outHeight: clampedMaskSize)
        }

        // Build foreground / person / combined subject mask.
        let fgFraction = foregroundMask.map { VisionPixelUtils.mean($0) } ?? 0.0
        let personFraction = personMask.map { VisionPixelUtils.mean($0) } ?? 0.0
        let combinedSubjectMask: [Float]? = {
            switch (foregroundMask, personMask) {
            case (let f?, let p?):
                return zip(f, p).map { max($0, $1) }
            case (let f?, nil):
                return f
            case (nil, let p?):
                return p
            case (nil, nil):
                return nil
            }
        }()

        // Build face hints + skin mask in top-left normalized coordinates.
        let imgSize = CGSize(width: cgImage.width, height: cgImage.height)
        var skinMask = [Float](repeating: 0.0, count: clampedMaskSize * clampedMaskSize)
        var hasAnySkin = false
        var faceHints: [AutoGrade.FaceHint] = []
        faceHints.reserveCapacity(detectedFaces.count)

        for obs in detectedFaces {
            let flipped = obs.boundingBox.verticallyFlipped()
            let rx = VisionPixelUtils.clamp01(Double(flipped.origin.x))
            let ry = VisionPixelUtils.clamp01(Double(flipped.origin.y))
            let rw = min(1.0 - rx, max(0.0, Double(flipped.width)))
            let rh = min(1.0 - ry, max(0.0, Double(flipped.height)))
            let box = AutoGrade.NormalizedRect(x: rx, y: ry, width: rw, height: rh)

            let rollDeg = obs.roll.converted(to: .degrees).value
            let yawDeg = obs.yaw.converted(to: .degrees).value
            let pitchDeg = obs.pitch.converted(to: .degrees).value

            let contourPts = obs.landmarks?.faceContour.pointsInImageCoordinates(imgSize, origin: .upperLeft) ?? []
            let allPts = obs.landmarks?.allPoints.pointsInImageCoordinates(imgSize, origin: .upperLeft) ?? []
            let leftEyePts = obs.landmarks?.leftEye.pointsInImageCoordinates(imgSize, origin: .upperLeft) ?? []
            let rightEyePts = obs.landmarks?.rightEye.pointsInImageCoordinates(imgSize, origin: .upperLeft) ?? []
            let outerLipsPts = obs.landmarks?.outerLips.pointsInImageCoordinates(imgSize, origin: .upperLeft) ?? []

            let normContour = contourPts.map {
                CGPoint(
                    x: VisionPixelUtils.clamp01(Double($0.x / max(1.0, imgSize.width))),
                    y: VisionPixelUtils.clamp01(Double($0.y / max(1.0, imgSize.height)))
                )
            }
            let normLeftEye = leftEyePts.map {
                CGPoint(x: Double($0.x / max(1.0, imgSize.width)), y: Double($0.y / max(1.0, imgSize.height)))
            }
            let normRightEye = rightEyePts.map {
                CGPoint(x: Double($0.x / max(1.0, imgSize.width)), y: Double($0.y / max(1.0, imgSize.height)))
            }
            let normLips = outerLipsPts.map {
                CGPoint(x: Double($0.x / max(1.0, imgSize.width)), y: Double($0.y / max(1.0, imgSize.height)))
            }

            let sample = sampleFaceSkin(
                box: box,
                contour: normContour,
                excludePolygons: [normLeftEye, normRightEye, normLips].filter { $0.count >= 3 },
                workRGB: workRGB,
                isGrey: isGreySource,
                gridSize: clampedMaskSize,
                accumulatedSkinMask: &skinMask
            )
            if sample.fraction > 0 {
                hasAnySkin = true
            }

            faceHints.append(
                AutoGrade.FaceHint(
                    boundingBox: box,
                    rollDegrees: rollDeg.isFinite ? rollDeg : 0.0,
                    yawDegrees: yawDeg.isFinite ? yawDeg : 0.0,
                    pitchDegrees: pitchDeg.isFinite ? pitchDeg : 0.0,
                    captureQuality: qualityByUUID[obs.uuid],
                    skinRegionPointsCount: max(contourPts.count, allPts.count),
                    meanSkinRGB: sample.meanRGB,
                    skinMaskFraction: sample.fraction
                )
            )
        }

        // Spatial pixel heuristics fused with Vision classifications.
        let heuristics = computeSemanticHeuristics(
            workRGB: workRGB,
            isGrey: isGreySource,
            gridSize: clampedMaskSize,
            subjectMask: combinedSubjectMask,
            classifications: classifications
        )

        let orient = AutoOrientDetector.fastHeuristic(
            workRGB: workRGB,
            faceRollsDegrees: faceHints.map(\.rollDegrees)
        )

        let finalSkinMask: [Float]? = hasAnySkin ? skinMask : nil
        let finalSkyMask: [Float]? = heuristics.skyFraction > 0.005 ? heuristics.skyMask : nil
        let hasAnyMask = (finalSkinMask != nil || combinedSubjectMask != nil || finalSkyMask != nil)

        return AutoGrade.VisionHints(
            faces: faceHints,
            foregroundFraction: VisionPixelUtils.clamp01(fgFraction),
            personFraction: VisionPixelUtils.clamp01(personFraction),
            skyFraction: VisionPixelUtils.clamp01(heuristics.skyFraction),
            snowOrCloudFraction: VisionPixelUtils.clamp01(heuristics.snowOrCloudFraction),
            foliageFraction: VisionPixelUtils.clamp01(heuristics.foliageFraction),
            classifications: classifications,
            aestheticsOverallScore: aestheticsScore,
            isUtility: isUtility,
            horizonAngleDegrees: horizonAngleDegrees,
            smudgeConfidence: smudgeConfidence,
            featurePrintData: featurePrintData,
            suggestedQuarterTurnsCW: orient.quarterTurnsCW,
            orientConfidence: orient.confidence,
            skinMask: finalSkinMask,
            subjectMask: combinedSubjectMask,
            skyMask: finalSkyMask,
            maskWidth: hasAnyMask ? clampedMaskSize : 0,
            maskHeight: hasAnyMask ? clampedMaskSize : 0
        )
    }

    // MARK: - Private Skin & Semantic Helpers

    private static func sampleFaceSkin(
        box: AutoGrade.NormalizedRect,
        contour: [CGPoint],
        excludePolygons: [[CGPoint]],
        workRGB: ImageU8?,
        isGrey: Bool,
        gridSize: Int,
        accumulatedSkinMask: inout [Float]
    ) -> (meanRGB: [Double]?, fraction: Double) {
        guard !box.isEmpty, gridSize > 0 else { return (nil, 0.0) }

        let xMin = max(0, Int(floor(box.x * Double(gridSize))))
        let xMax = min(gridSize - 1, Int(ceil((box.x + box.width) * Double(gridSize))))
        let yMin = max(0, Int(floor(box.y * Double(gridSize))))
        let yMax = min(gridSize - 1, Int(ceil((box.y + box.height) * Double(gridSize))))

        let cx = box.x + box.width * 0.5
        let cy = box.y + box.height * 0.5
        let rx = max(box.width * 0.44, 1e-4)
        let ry = max(box.height * 0.48, 1e-4)
        let useContour = contour.count >= 5

        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var sumW = 0.0

        let totalCells = Double(gridSize * gridSize)

        for y in yMin...yMax {
            let ny = (Double(y) + 0.5) / Double(gridSize)
            for x in xMin...xMax {
                let nx = (Double(x) + 0.5) / Double(gridSize)

                let insideFace: Bool
                if useContour {
                    insideFace = VisionPixelUtils.pointInPolygon(nx, ny, polygon: contour)
                } else {
                    let dx = (nx - cx) / rx
                    let dy = (ny - cy) / ry
                    insideFace = (dx * dx + dy * dy) <= 1.0
                }
                guard insideFace else { continue }

                var excluded = false
                for poly in excludePolygons {
                    if VisionPixelUtils.pointInPolygon(nx, ny, polygon: poly) {
                        excluded = true
                        break
                    }
                }
                if excluded { continue }

                var weight: Float = 1.0
                var r = 0.0
                var g = 0.0
                var b = 0.0
                if let rgb = workRGB, rgb.rows == gridSize, rgb.cols == gridSize {
                    let off = (y * gridSize + x) * rgb.channels
                    let px = VisionPixelUtils.unpackRGBNormalized(rgb.data, offset: off, channels: rgb.channels, isGrey: isGrey)
                    r = px.r; g = px.g; b = px.b
                    if rgb.channels >= 3 && !isGrey {
                        weight = skinLikelihood(r: r, g: g, b: b)
                    } else {
                        weight = (r > 0.06 && r < 0.96) ? 1.0 : 0.2
                    }
                }
                guard weight > 0.05 else { continue }

                let idx = y * gridSize + x
                accumulatedSkinMask[idx] = max(accumulatedSkinMask[idx], weight)
                sumR += r * Double(weight)
                sumG += g * Double(weight)
                sumB += b * Double(weight)
                sumW += Double(weight)
            }
        }

        let frac = VisionPixelUtils.clamp01(sumW / max(1.0, totalCells))
        guard sumW > 0.0, workRGB != nil else {
            return (nil, frac)
        }
        return (
            [
                VisionPixelUtils.clamp01(sumR / sumW),
                VisionPixelUtils.clamp01(sumG / sumW),
                VisionPixelUtils.clamp01(sumB / sumW),
            ],
            frac
        )
    }

    /// Inclusive YCbCr-based skin likelihood covering light through deep skin tones while
    /// downweighting hair, deep shadows, and blown specular highlights.
    private static func skinLikelihood(r: Double, g: Double, b: Double) -> Float {
        let y = 0.299 * r + 0.587 * g + 0.114 * b
        if y < 0.05 || y > 0.97 { return 0.0 }
        let cb = 0.5 - 0.168736 * r - 0.331264 * g + 0.5 * b
        let cr = 0.5 + 0.5 * r - 0.418688 * g - 0.081312 * b
        // Generous box in Cb/Cr centered around human skin locus across illuminants.
        let inCb = (cb >= 0.26 && cb <= 0.54)
        let inCr = (cr >= 0.50 && cr <= 0.74)
        if inCb && inCr {
            return 1.0
        }
        // Soft falloff for color-cast film negatives before WB correction.
        let dCb = max(0.0, max(0.26 - cb, cb - 0.54))
        let dCr = max(0.0, max(0.50 - cr, cr - 0.74))
        let dist = sqrt(dCb * dCb + dCr * dCr)
        return VisionPixelUtils.clamp01(Float(exp(-dist * dist / (2.0 * 0.09 * 0.09))))
    }

    private struct SemanticHeuristics {
        var skyMask: [Float]
        var skyFraction: Double
        var snowOrCloudFraction: Double
        var foliageFraction: Double
    }

    private static func maxTagConfidence(_ classifications: [String: Double], keywords: [String]) -> Double {
        var best = 0.0
        for (id, conf) in classifications {
            let lower = id.lowercased()
            for kw in keywords {
                if lower.contains(kw) {
                    if conf > best { best = conf }
                    break
                }
            }
        }
        return best
    }

    private static func computeSemanticHeuristics(
        workRGB: ImageU8?,
        isGrey: Bool,
        gridSize: Int,
        subjectMask: [Float]?,
        classifications: [String: Double]
    ) -> SemanticHeuristics {
        let count = gridSize * gridSize
        guard let rgb = workRGB, rgb.rows == gridSize, rgb.cols == gridSize, count > 0 else {
            return SemanticHeuristics(
                skyMask: [Float](repeating: 0, count: count),
                skyFraction: 0,
                snowOrCloudFraction: 0,
                foliageFraction: 0
            )
        }

        let skyTagConf = maxTagConfidence(
            classifications,
            keywords: ["sky", "blue_sky", "clear_sky", "sunset", "sunrise", "horizon", "dawn", "dusk", "overcast", "cloudy"]
        )
        let snowCloudTagConf = maxTagConfidence(
            classifications,
            keywords: ["snow", "winter", "glacier", "ice", "cloud", "cloudy", "overcast", "fog", "mist", "blizzard"]
        )
        let foliageTagConf = maxTagConfidence(
            classifications,
            keywords: ["plant", "tree", "forest", "foliage", "grass", "leaf", "leaves", "vegetation", "garden", "meadow", "woods", "bush", "lawn", "fern", "park"]
        )

        var skyMask = [Float](repeating: 0.0, count: count)
        var snowSum = 0.0
        var foliageSum = 0.0

        for y in 0..<gridSize {
            let ny = (Double(y) + 0.5) / Double(gridSize)
            // Soft spatial prior favoring upper region for sky (still allows wide sky down to ~0.72).
            let skySpatialPrior = ny <= 0.55 ? 1.0 : max(0.0, 1.0 - (ny - 0.55) / 0.25)

            for x in 0..<gridSize {
                let idx = y * gridSize + x
                let subj = subjectMask?[idx] ?? 0.0
                let nonSubj = Double(max(0.0, 1.0 - subj))

                let off = idx * rgb.channels
                let px = VisionPixelUtils.unpackRGBNormalized(rgb.data, offset: off, channels: rgb.channels, isGrey: isGrey)
                if rgb.channels >= 3 && !isGrey {
                    let r = px.r, g = px.g, b = px.b
                    let luma = VisionPixelUtils.luma(r: r, g: g, b: b)
                    let mx = max(r, max(g, b))
                    let mn = min(r, min(g, b))
                    let chroma = mx - mn
                    let relChroma = chroma / max(mx, 0.08)

                    // Sky pixel: blue/cyan sky OR bright low-chroma overcast upper region.
                    let blueSky = VisionPixelUtils.blueSkyStrength(
                        r: r, g: g, b: b,
                        requireGreenAboveRed: true,
                        bias: 0.05,
                        scale: 0.20
                    )
                    let isWarmSky = (r - b) > 0.16 && r > 0.55 && ny < 0.48 && skyTagConf >= 0.35
                    let isOvercastSky = luma > 0.62 && relChroma < 0.14 && ny < 0.48
                    var skyW = 0.0
                    if blueSky > 0.0 {
                        skyW = max(skyW, blueSky * (ny <= 0.65 ? 1.0 : skySpatialPrior))
                    }
                    if isWarmSky {
                        skyW = max(skyW, 0.75 * skySpatialPrior)
                    }
                    if isOvercastSky {
                        let boost = snowCloudTagConf >= 0.30 || skyTagConf >= 0.30 ? 0.85 : 0.45
                        skyW = max(skyW, boost * skySpatialPrior)
                    }
                    skyMask[idx] = VisionPixelUtils.clamp01(Float(skyW * nonSubj))

                    // Snow / cloud pixel: bright, neutral low-chroma region.
                    if luma >= 0.68 && relChroma < 0.12 && abs(r - b) < 0.09 {
                        snowSum += nonSubj
                    }

                    // Foliage pixel: green-dominant mid-tone natural vegetation.
                    let fol = VisionPixelUtils.foliageStrength(
                        r: r, g: g, b: b,
                        luma: luma,
                        minBlueGap: 0.05,
                        minLuma: 0.10,
                        maxLuma: 0.82,
                        scale: 0.14
                    )
                    if fol > 0.0 {
                        foliageSum += fol * nonSubj
                    }
                } else {
                    let v = px.r
                    if v >= 0.70 {
                        snowSum += nonSubj
                        if ny < 0.48 && (skyTagConf >= 0.35 || snowCloudTagConf >= 0.35) {
                            skyMask[idx] = VisionPixelUtils.clamp01(Float(0.65 * skySpatialPrior * nonSubj))
                        }
                    }
                }
            }
        }

        let invCount = 1.0 / Double(count)
        let pixelSkyFrac = VisionPixelUtils.mean(skyMask)
        let pixelSnowFrac = VisionPixelUtils.clamp01(snowSum * invCount)
        let pixelFoliageFrac = VisionPixelUtils.clamp01(foliageSum * invCount)

        // Lightly fuse Vision semantic classifications with grounded spatial pixel fractions.
        let skyFrac = skyTagConf >= 0.35 && pixelSkyFrac > 0.02
            ? min(1.0, 0.80 * pixelSkyFrac + 0.20 * max(pixelSkyFrac, skyTagConf * 0.75))
            : pixelSkyFrac
        let snowFrac = snowCloudTagConf >= 0.35 && pixelSnowFrac > 0.02
            ? min(1.0, 0.80 * pixelSnowFrac + 0.20 * max(pixelSnowFrac, snowCloudTagConf * 0.75))
            : pixelSnowFrac
        let foliageFrac = foliageTagConf >= 0.35 && pixelFoliageFrac > 0.02
            ? min(1.0, 0.80 * pixelFoliageFrac + 0.20 * max(pixelFoliageFrac, foliageTagConf * 0.75))
            : pixelFoliageFrac

        return SemanticHeuristics(
            skyMask: skyMask,
            skyFraction: VisionPixelUtils.clamp01(skyFrac),
            snowOrCloudFraction: VisionPixelUtils.clamp01(snowFrac),
            foliageFraction: VisionPixelUtils.clamp01(foliageFrac)
        )
    }
}
