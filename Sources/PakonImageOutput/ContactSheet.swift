import Foundation
import CoreGraphics
import CoreText
import ImageIO
import Synchronization
import PakonImageCore

extension Output {
    package static func thumbnail(_ img: ImageU8) -> ImageU8 {
        let h = img.rows, w = img.cols, c = img.channels
        let step = max(h / 600, w / 600, 1)
        let ny = stride(from: 0, to: h, by: step).map { $0 }
        let nx = stride(from: 0, to: w, by: step).map { $0 }
        var out = ImageU8(rows: ny.count, cols: nx.count, channels: c)
        for (dy, sy) in ny.enumerated() {
            for (dx, sx) in nx.enumerated() {
                let sOff = (sy * w + sx) * c
                let dOff = (dy * nx.count + dx) * c
                for k in 0..<c { out.data[dOff + k] = img.data[sOff + k] }
            }
        }
        return out
    }

    package static func previewStrip(_ img: ImageU8) -> ImageU8 {
        // np.rot90(k=1): (h, w, c) -> (w, h, c)
        ImageTransform.rot90U8(img, k: 1)
    }

    /// Shrinks an RGB8 or Gray8 image in-memory to a compact `CGImage` suitable for contact sheet rendering
    /// (preserving aspect ratio with long side >= `maxPx` when the input is larger than `maxPx`).
    package static func contactThumbnailCGImage(fromRGB8 img: ImageU8, maxPx: Int = 480) -> CGImage? {
        let h = img.rows, w = img.cols, ch = img.channels
        guard h > 0, w > 0, (ch == 1 || ch == 3) else { return nil }
        let longSide = max(h, w)
        let target = max(1, maxPx)
        let f = max(1, longSide / target)
        if f <= 1 {
            return cgImage(fromRGB8: img)
        }
        let oh = max(1, h / f)
        let ow = max(1, w / f)
        let fy = min(f, h)
        let fx = min(f, w)
        let area = UInt32(fy * fx)
        let half = area >> 1
        var small = ImageU8(uninitializedRows: oh, cols: ow, channels: ch)
        let rowStride = w * ch
        img.data.withUnsafeBufferPointer { srcBuf in
            small.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                if ch == 3 {
                    var acc = [UInt32](repeating: 0, count: ow * 3)
                    acc.withUnsafeMutableBufferPointer { accBuf in
                        guard let aPtr = accBuf.baseAddress else { return }
                        for oy in 0..<oh {
                            memset(aPtr, 0, ow * 3 * MemoryLayout<UInt32>.stride)
                            let sy0 = oy * f
                            for dy in 0..<fy {
                                let rPtr = src.advanced(by: (sy0 + dy) * rowStride)
                                for ox in 0..<ow {
                                    let sx0 = ox * f * 3
                                    var s0: UInt32 = 0, s1: UInt32 = 0, s2: UInt32 = 0
                                    for dx in 0..<fx {
                                        let sp = sx0 + dx * 3
                                        s0 &+= UInt32(rPtr[sp])
                                        s1 &+= UInt32(rPtr[sp + 1])
                                        s2 &+= UInt32(rPtr[sp + 2])
                                    }
                                    let ap = ox * 3
                                    aPtr[ap] &+= s0
                                    aPtr[ap + 1] &+= s1
                                    aPtr[ap + 2] &+= s2
                                }
                            }
                            let dRow = dst.advanced(by: oy * ow * 3)
                            for j in 0..<(ow * 3) {
                                dRow[j] = UInt8(truncatingIfNeeded: (aPtr[j] &+ half) / area)
                            }
                        }
                    }
                } else {
                    var acc = [UInt32](repeating: 0, count: ow)
                    acc.withUnsafeMutableBufferPointer { accBuf in
                        guard let aPtr = accBuf.baseAddress else { return }
                        for oy in 0..<oh {
                            memset(aPtr, 0, ow * MemoryLayout<UInt32>.stride)
                            let sy0 = oy * f
                            for dy in 0..<fy {
                                let rPtr = src.advanced(by: (sy0 + dy) * rowStride)
                                for ox in 0..<ow {
                                    let sx0 = ox * f
                                    var s0: UInt32 = 0
                                    for dx in 0..<fx {
                                        s0 &+= UInt32(rPtr[sx0 + dx])
                                    }
                                    aPtr[ox] &+= s0
                                }
                            }
                            let dRow = dst.advanced(by: oy * ow)
                            for j in 0..<ow {
                                dRow[j] = UInt8(truncatingIfNeeded: (aPtr[j] &+ half) / area)
                            }
                        }
                    }
                }
            }
        }
        return cgImage(fromRGB8: small)
    }

    static let contactSheetLongSide = 480

    static func decodeContactThumbnails(
        frames: [(index: Int, url: URL, turnDeg: Int)]
    ) throws -> [(index: Int, image: CGImage, turnDeg: Int)] {
        let items = frames.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        if items.isEmpty { return [] }

        struct DecodeState: @unchecked Sendable {
            var decoded: [(index: Int, image: CGImage, turnDeg: Int)?]
            var firstError: Error?
        }
        let state = Mutex(DecodeState(
            decoded: [(index: Int, image: CGImage, turnDeg: Int)?](repeating: nil, count: items.count),
            firstError: nil
        ))

        DispatchQueue.concurrentPerform(iterations: items.count) { k in
            let item = items[k]
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: contactSheetLongSide,
                kCGImageSourceCreateThumbnailWithTransform: false,
            ]
            guard let src = CGImageSourceCreateWithURL(item.url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else {
                state.withLock { s in
                    if s.firstError == nil {
                        s.firstError = PakonImageError.message("\(item.url.path): unable to decode JPEG thumbnail")
                    }
                }
                return
            }
            state.withLock { s in
                s.decoded[k] = (index: item.index, image: cg, turnDeg: item.turnDeg)
            }
        }
        let finalState = state.withLock { $0 }
        if let err = finalState.firstError { throw err }
        return finalState.decoded.compactMap { $0 }
    }

    static func renderContactSheetContext(
        thumbnails items: [(index: Int, image: CGImage, turnDeg: Int)],
        header: ContactSheetHeader? = nil
    ) throws -> (ctx: CGContext, width: Int, height: Int)? {
        if items.isEmpty { return nil }
        let colsLimit = 6, longSide = contactSheetLongSide, pad = 10, labelH = 26
        let headerH = header != nil ? 84 : 0

        func quarter(_ turn: Int) -> Bool {
            posMod(turn, 180) == 90
        }

        let sizes: [(Int, Int)] = items.map { item in
            let pw = item.image.width
            let ph = item.image.height
            return quarter(item.turnDeg) ? (ph, pw) : (pw, ph)
        }

        let aspects = sizes.map { Double($0.0) / Double(max($0.1, 1)) }.sorted()
        let medAspect = aspects[aspects.count / 2]
        let (cellW, cellH): (Int, Int) = medAspect >= 1.0
            ? (longSide, max(1, Int((Double(longSide) / medAspect).rounded())))
            : (max(1, Int((Double(longSide) * medAspect).rounded())), longSide)

        let cols = min(colsLimit, items.count)
        let rows = (items.count + cols - 1) / cols
        let sw = cols * cellW + (cols + 1) * pad
        let sh = headerH + rows * (cellH + labelH) + (rows + 1) * pad

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: sw,
            height: sh,
            bitsPerComponent: 8,
            bytesPerRow: sw * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw PakonImageError.message("failed to create contact sheet CGContext")
        }

        // Fill #161616
        ctx.setFillColor(red: 22.0 / 255.0, green: 22.0 / 255.0, blue: 22.0 / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: sw, height: sh))

        let font = CTFontCreateWithName("Helvetica" as CFString, 15.0, nil)
        let fgColor = CGColor(colorSpace: colorSpace, components: [226.0 / 255.0, 226.0 / 255.0, 226.0 / 255.0, 1.0])!

        if let hdr = header {
            let titleFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 26.0, nil)
            let metaFont = CTFontCreateWithName("Menlo" as CFString, 14.0, nil)
            let dimColor = CGColor(colorSpace: colorSpace, components: [168.0 / 255.0, 168.0 / 255.0, 168.0 / 255.0, 1.0])!
            let accentColor = CGColor(colorSpace: colorSpace, components: [232.0 / 255.0, 93.0 / 255.0, 4.0 / 255.0, 1.0])!

            // Header divider rule
            ctx.setFillColor(red: 60.0 / 255.0, green: 60.0 / 255.0, blue: 60.0 / 255.0, alpha: 1.0)
            ctx.fill(CGRect(x: pad, y: sh - headerH + 6, width: sw - 2 * pad, height: 2))
            ctx.setFillColor(accentColor)
            ctx.fill(CGRect(x: pad, y: sh - 46, width: 6, height: 28))

            let titleText = hdr.orderName.isEmpty ? "OPENPAKON ROLL" : hdr.orderName.uppercased()
            let titleAttr = NSAttributedString(string: titleText, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: titleFont,
                kCTForegroundColorAttributeName as NSAttributedString.Key: fgColor,
            ])
            let titleLine = CTLineCreateWithAttributedString(titleAttr)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: CGFloat(pad + 16), y: CGFloat(sh - 41))
            CTLineDraw(titleLine, ctx)

            let noun = hdr.frameCount == 1 ? "FRAME" : "FRAMES"
            let metaParts = [hdr.filmLine, "\(hdr.frameCount) \(noun)", hdr.dateString].filter { !$0.isEmpty }
            let metaAttr = NSAttributedString(string: metaParts.joined(separator: "  •  "), attributes: [
                kCTFontAttributeName as NSAttributedString.Key: metaFont,
                kCTForegroundColorAttributeName as NSAttributedString.Key: dimColor,
            ])
            let metaLine = CTLineCreateWithAttributedString(metaAttr)
            ctx.textPosition = CGPoint(x: CGFloat(pad + 16), y: CGFloat(sh - 66))
            CTLineDraw(metaLine, ctx)
        }

        for (k, item) in items.enumerated() {
            let cg = item.image
            let r = k / cols, c = k % cols
            let cellX = pad + c * (cellW + pad)
            let cellTopY = headerH + pad + r * (cellH + labelH + pad)

            let tw = quarter(item.turnDeg) ? cg.height : cg.width
            let th = quarter(item.turnDeg) ? cg.width : cg.height
            let s = min(Double(cellW) / Double(max(tw, 1)), Double(cellH) / Double(max(th, 1)))
            let fw = min(max(Int((Double(tw) * s).rounded()), 1), cellW)
            let fh = min(max(Int((Double(th) * s).rounded()), 1), cellH)

            let dx = (cellW - fw) / 2
            let dy = (cellH - fh) / 2
            let drawX = cellX + dx
            let drawBottomY = sh - (cellTopY + dy + fh)

            ctx.saveGState()
            let cx = CGFloat(drawX) + CGFloat(fw) * 0.5
            let cy = CGFloat(drawBottomY) + CGFloat(fh) * 0.5
            ctx.translateBy(x: cx, y: cy)
            let normTurn = posMod(item.turnDeg, 360)
            ctx.rotate(by: -CGFloat(normTurn) * (.pi / 180.0))
            let (rw, rh) = quarter(normTurn) ? (CGFloat(fh), CGFloat(fw)) : (CGFloat(fw), CGFloat(fh))
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: -rw * 0.5, y: -rh * 0.5, width: rw, height: rh))
            ctx.restoreGState()

            let label = String(format: "Frame %02d", item.index)
            let attr = NSAttributedString(string: label, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: font,
                kCTForegroundColorAttributeName as NSAttributedString.Key: fgColor,
            ])
            let line = CTLineCreateWithAttributedString(attr)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: CGFloat(cellX + 2), y: CGFloat(sh - (cellTopY + cellH + 19)))
            CTLineDraw(line, ctx)
        }

        return (ctx, sw, sh)
    }

    package static func contactSheet(frames: [(index: Int, url: URL, turnDeg: Int)], header: ContactSheetHeader? = nil) throws -> ImageU8? {
        let thumbs = try decodeContactThumbnails(frames: frames)
        guard let (ctx, sw, sh) = try renderContactSheetContext(thumbnails: thumbs, header: header) else { return nil }
        guard let rgbaData = ctx.data else {
            throw PakonImageError.message("missing contact sheet pixel buffer")
        }
        let rgbaPtr = rgbaData.bindMemory(to: UInt8.self, capacity: sw * sh * 4)
        var rgbOut = ImageU8(uninitializedRows: sh, cols: sw, channels: 3)
        rgbOut.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dst = dstBuf.baseAddress else { return }
            let n = sw * sh
            for i in 0..<n {
                let sp = 4 * i
                let dp = 3 * i
                dst[dp]     = rgbaPtr[sp]
                dst[dp + 1] = rgbaPtr[sp + 1]
                dst[dp + 2] = rgbaPtr[sp + 2]
            }
        }
        return rgbOut
    }

    package static func writeContactSheet(
        url: URL,
        thumbnails: [(index: Int, image: CGImage, turnDeg: Int)],
        header: ContactSheetHeader? = nil
    ) throws -> Bool {
        guard let (ctx, _, _) = try renderContactSheetContext(thumbnails: thumbnails, header: header) else { return false }
        guard let cg = ctx.makeImage() else {
            throw PakonImageError.message("failed to snapshot contact sheet CGImage")
        }
        let data = try encodeJpeg(cgImage: cg, quality: 90, isColour: true, film: nil)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return true
    }

    package static func writeContactSheet(
        url: URL,
        frames: [(index: Int, url: URL, turnDeg: Int)],
        header: ContactSheetHeader? = nil
    ) throws -> Bool {
        let thumbs = try decodeContactThumbnails(frames: frames)
        return try writeContactSheet(url: url, thumbnails: thumbs, header: header)
    }

}
