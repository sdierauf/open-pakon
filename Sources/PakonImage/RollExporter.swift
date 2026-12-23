import Foundation
import CoreGraphics
import PakonProto
import PakonSidecar



public enum RollEngine {
    public static func engines(env: RollEnv, film: FilmKind) -> [EngineInfo] {
        let hasEeprom = env.eepromDir != nil
        return ColorEngineKind.allCases.map { kind in
            let avail: Bool
            let reason: String?
            if film == .slide {
                avail = true; reason = nil
            } else if kind == .psi24 {
                avail = true; reason = nil
            } else {
                avail = hasEeprom
                reason = hasEeprom ? nil : "Needs scanner calibration (EEPROM archive)"
            }
            return EngineInfo(id: kind.rawValue, name: kind.displayName, about: kind.about, available: avail, reason: reason)
        }
    }

    public static func downsample(_ img: ImageU16, step: Int) -> ImageU16 {
        if step <= 1 { return img }
        let ny = stride(from: 0, to: img.rows, by: step).map { $0 }
        let nx = stride(from: 0, to: img.cols, by: step).map { $0 }
        var out = ImageU16(rows: ny.count, cols: nx.count, channels: img.channels)
        for (dy, sy) in ny.enumerated() {
            for (dx, sx) in nx.enumerated() {
                for c in 0..<img.channels {
                    out[dy, dx, c] = img[sy, sx, c]
                }
            }
        }
        return out
    }

    /// Parallel box-averaging downsample over each `step × step` block.
    public static func downsampleBoxAvg(_ img: ImageU16, step: Int) -> ImageU16 {
        if step <= 1 { return img }
        let h = img.rows, w = img.cols, ch = img.channels
        guard h > 0, w > 0, ch > 0 else {
            return ImageU16(rows: 0, cols: 0, channels: ch)
        }
        let oh = max(1, h / step)
        let ow = max(1, w / step)
        let fy = min(step, h)
        let fx = min(step, w)
        let area = UInt64(fy) * UInt64(fx)
        let halfArea = area / 2
        let rowStride = w * ch
        let accCount = ow * ch
        var out = ImageU16(uninitializedRows: oh, cols: ow, channels: ch)

        img.data.withUnsafeBufferPointer { srcBuf in
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                parallelRowRanges(oh) { oyRange in
                    var acc = [UInt64](repeating: 0, count: accCount)
                    acc.withUnsafeMutableBufferPointer { accBuf in
                        guard let accPtr = accBuf.baseAddress else { return }
                        for oy in oyRange {
                            memset(accPtr, 0, accCount * MemoryLayout<UInt64>.stride)
                            let sy0 = oy * step
                            if ch == 3 {
                                let blkStride = step * 3
                                for dy in 0..<fy {
                                    let rowPtr = src.advanced(by: (sy0 + dy) * rowStride)
                                    for ox in 0..<ow {
                                        let blkPtr = rowPtr.advanced(by: ox * blkStride)
                                        var s0: UInt64 = 0
                                        var s1: UInt64 = 0
                                        var s2: UInt64 = 0
                                        var idx = 0
                                        for _ in 0..<fx {
                                            s0 &+= UInt64(blkPtr[idx])
                                            s1 &+= UInt64(blkPtr[idx + 1])
                                            s2 &+= UInt64(blkPtr[idx + 2])
                                            idx &+= 3
                                        }
                                        let ap = ox * 3
                                        accPtr[ap] &+= s0
                                        accPtr[ap + 1] &+= s1
                                        accPtr[ap + 2] &+= s2
                                    }
                                }
                            } else {
                                let blkStride = step * ch
                                for dy in 0..<fy {
                                    let rowPtr = src.advanced(by: (sy0 + dy) * rowStride)
                                    for ox in 0..<ow {
                                        let blkPtr = rowPtr.advanced(by: ox * blkStride)
                                        let ap = ox * ch
                                        for dx in 0..<fx {
                                            let p = dx * ch
                                            for c in 0..<ch {
                                                accPtr[ap + c] &+= UInt64(blkPtr[p + c])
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

    /// Parallel box-averaging downsample directly over a memory-mapped 3D `<u2` ribbon.
    public static func downsampleBoxAvg(mapped: NpyArray, step: Int) throws -> ImageU16 {
        guard mapped.descr == "<u2" || mapped.descr == "|u2" else {
            throw PakonImageError.message("npy: expected <u2, got \(mapped.descr)")
        }
        guard mapped.shape.count == 3 else {
            throw PakonImageError.message("npy: expected 3D shape, got \(mapped.shape)")
        }
        let h = mapped.shape[0], w = mapped.shape[1], ch = mapped.shape[2]
        guard h > 0, w > 0, ch > 0 else {
            return ImageU16(rows: 0, cols: 0, channels: max(ch, 0))
        }
        let (rc, ov1) = h.multipliedReportingOverflow(by: w)
        let (elems, ov2) = rc.multipliedReportingOverflow(by: ch)
        let (needBytes, ov3) = elems.multipliedReportingOverflow(by: 2)
        guard !ov1 && !ov2 && !ov3, mapped.payloadOffset >= 0, needBytes <= mapped.data.count - mapped.payloadOffset else {
            throw PakonImageError.message("npy: truncated payload")
        }
        if step <= 1 {
            return try mapped.readCropU16(r0: 0, c0: 0, r1: h, c1: w)
        }
        let oh = max(1, h / step)
        let ow = max(1, w / step)
        let fy = min(step, h)
        let fx = min(step, w)
        let area = UInt64(fy) * UInt64(fx)
        let halfArea = area / 2
        let rowStrideBytes = w * ch * 2
        let accCount = ow * ch
        var out = ImageU16(uninitializedRows: oh, cols: ow, channels: ch)

        mapped.data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            let srcBase = rawBase.advanced(by: mapped.payloadOffset)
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
                                    let rowPtr = srcBase.advanced(by: (sy0 + dy) * rowStrideBytes)
                                    for ox in 0..<ow {
                                        let blkPtr = rowPtr.advanced(by: ox * blkStrideBytes)
                                        var s0: UInt64 = 0
                                        var s1: UInt64 = 0
                                        var s2: UInt64 = 0
                                        var byteOff = 0
                                        for _ in 0..<fx {
                                            s0 &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: byteOff, as: UInt16.self).littleEndian)
                                            s1 &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: byteOff &+ 2, as: UInt16.self).littleEndian)
                                            s2 &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: byteOff &+ 4, as: UInt16.self).littleEndian)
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
                                    let rowPtr = srcBase.advanced(by: (sy0 + dy) * rowStrideBytes)
                                    for ox in 0..<ow {
                                        let blkPtr = rowPtr.advanced(by: ox * blkStrideBytes)
                                        let ap = ox * ch
                                        for dx in 0..<fx {
                                            let pBytes = dx * pxBytes
                                            for c in 0..<ch {
                                                accPtr[ap + c] &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: pBytes &+ c &* 2, as: UInt16.self).littleEndian)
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

    internal static func transformD4(_ a: ImageU16, code: Int) -> ImageU16 {
        ImageTransform.transformD4(a, code: code)
    }

    internal static func transformD4U8(_ a: ImageU8, code: Int) -> ImageU8 {
        ImageTransform.transformD4U8(a, code: code)
    }

    internal static func transformD4Plane(_ a: PlaneU16, code: Int) -> PlaneU16 {
        ImageTransform.transformD4Plane(a, code: code)
    }

    public static func rot90(_ a: ImageU16, k: Int) -> ImageU16 {
        ImageTransform.rot90(a, k: k)
    }

    public static func rot90U8(_ a: ImageU8, k: Int) -> ImageU8 {
        ImageTransform.rot90U8(a, k: k)
    }

    public static func flipHorizontal(_ a: ImageU16) -> ImageU16 {
        ImageTransform.flipHorizontal(a)
    }

    public static func flipVertical(_ a: ImageU16) -> ImageU16 {
        ImageTransform.flipVertical(a)
    }

    public static func flipHorizontalU8(_ a: ImageU8) -> ImageU8 {
        ImageTransform.flipHorizontalU8(a)
    }

    public static func flipVerticalU8(_ a: ImageU8) -> ImageU8 {
        ImageTransform.flipVerticalU8(a)
    }

    private static func histogramPercentile(_ hist: UnsafePointer<UInt32>, limit: Int, count: Int, pct: Double) -> Float {
        guard count > 0, limit > 0 else { return .nan }
        let vi = Double(count - 1) * (pct / 100.0)
        let idx = Int(floor(vi))
        let g = vi - Double(idx)
        let needHi = idx + 1 < count

        var loVal = 0
        var hiVal = 0

        if idx >= count / 2 {
            let targetHi = needHi ? (count - (idx + 1)) : 0
            let targetLo = count - idx
            var acc = 0
            var gotHi = !needHi
            var v = limit - 1
            while v >= 0 {
                let c = Int(hist[v])
                if c > 0 {
                    acc += c
                    if !gotHi && acc >= targetHi {
                        hiVal = v
                        gotHi = true
                    }
                    if acc >= targetLo {
                        loVal = v
                        if !needHi { hiVal = v }
                        break
                    }
                }
                v -= 1
            }
        } else {
            let targetLo = idx + 1
            let targetHi = needHi ? (idx + 2) : targetLo
            var acc = 0
            var gotLo = false
            var v = 0
            while v < limit {
                let c = Int(hist[v])
                if c > 0 {
                    acc += c
                    if !gotLo && acc >= targetLo {
                        loVal = v
                        gotLo = true
                        if !needHi {
                            hiVal = v
                            break
                        }
                    }
                    if gotLo && acc >= targetHi {
                        hiVal = v
                        break
                    }
                }
                v += 1
            }
        }

        let lo = Float(loVal)
        let hi = Float(hiVal)
        let d = hi - lo
        return g >= 0.5 ? hi - d * Float(1.0 - g) : lo + d * Float(g)
    }

    internal static func dmin(mapped: NpyArray) -> [Float] {
        guard mapped.descr == "<u2" || mapped.descr == "|u2", mapped.shape.count == 3 else {
            return [1, 1, 1]
        }
        let n = mapped.shape[0], w = mapped.shape[1], chs = mapped.shape[2]
        guard n > 0, w > 0, chs == 3 else { return [1, 1, 1] }
        let (rc, ov1) = n.multipliedReportingOverflow(by: w)
        let (elems, ov2) = rc.multipliedReportingOverflow(by: 3)
        let (bytes, ov3) = elems.multipliedReportingOverflow(by: 2)
        guard !ov1 && !ov2 && !ov3, mapped.payloadOffset >= 0, bytes <= mapped.data.count - mapped.payloadOffset else {
            return [1, 1, 1]
        }
        let nwin = 12
        let winRows = 1500
        let satCut = 63000
        let pct = 99.5
        let rowStrideBytes = w * 6

        var bands = [Float](repeating: 0, count: nwin * 3)
        mapped.data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            let srcBase = rawBase.advanced(by: mapped.payloadOffset)
            bands.withUnsafeMutableBufferPointer { bandBuf in
                guard let outBands = bandBuf.baseAddress else { return }
                parallelRows(nwin, minChunk: 1) { bw in
                    let r0 = min(n - 1, Int((Double(bw) + 0.5) / Double(nwin) * Double(n)))
                    let r1 = min(n, r0 + winRows)
                    let total = (r1 - r0) * w
                    var h0 = [UInt32](repeating: 0, count: 65536)
                    var h1 = [UInt32](repeating: 0, count: 65536)
                    var h2 = [UInt32](repeating: 0, count: 65536)
                    h0.withUnsafeMutableBufferPointer { b0 in
                        h1.withUnsafeMutableBufferPointer { b1 in
                            h2.withUnsafeMutableBufferPointer { b2 in
                                let p0 = b0.baseAddress!
                                let p1 = b1.baseAddress!
                                let p2 = b2.baseAddress!
                                for y in r0..<r1 {
                                    let rowPtr = srcBase.advanced(by: y * rowStrideBytes)
                                    var byteOff = 0
                                    for _ in 0..<w {
                                        let v0 = Int(rowPtr.loadUnaligned(fromByteOffset: byteOff, as: UInt16.self).littleEndian)
                                        let v1 = Int(rowPtr.loadUnaligned(fromByteOffset: byteOff &+ 2, as: UInt16.self).littleEndian)
                                        let v2 = Int(rowPtr.loadUnaligned(fromByteOffset: byteOff &+ 4, as: UInt16.self).littleEndian)
                                        p0[v0] &+= 1
                                        p1[v1] &+= 1
                                        p2[v2] &+= 1
                                        byteOff &+= 6
                                    }
                                }
                                let ptrs = (p0, p1, p2)
                                for c in 0..<3 {
                                    let hp = c == 0 ? ptrs.0 : (c == 1 ? ptrs.1 : ptrs.2)
                                    var above = 0
                                    var v = satCut
                                    while v < 65536 {
                                        above += Int(hp[v])
                                        v += 1
                                    }
                                    let belowCount = total - above
                                    if belowCount > 0 {
                                        outBands[bw * 3 + c] = histogramPercentile(hp, limit: satCut, count: belowCount, pct: pct)
                                    } else {
                                        outBands[bw * 3 + c] = histogramPercentile(hp, limit: 65536, count: total, pct: pct)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return (0..<3).map { c in
            var col = [Float](unsafeUninitializedCapacity: nwin) { buf, initializedCount in
                for bw in 0..<nwin { buf[bw] = bands[bw * 3 + c] }
                initializedCount = nwin
            }
            return max(Stats.median(&col), 1.0)
        }
    }

    private static func renderSlidePreviewFallback(_ small: ImageU16) -> ImageU8 {
        let count = small.rows * small.cols * 3
        var out = [UInt8](repeating: 0, count: count)
        let denom = max(65535.0 - rawBlack, 1.0)
        let invGamma: Float = 1.0 / 2.2
        for i in 0..<count {
            let lin = max(0.0, min(1.0, (Float(small.data[i]) - rawBlack) / denom))
            let g = powf(lin, invGamma)
            out[i] = UInt8(max(0.0, min(255.0, g * 255.0 + 0.5)))
        }
        return ImageU8(rows: small.rows, cols: small.cols, channels: 3, data: out)
    }

    internal static func renderPreviewStripImage(
        env: RollEnv,
        small: ImageU16,
        dmin: [Float],
        film: FilmKind,
        redDensityScale: Double = 1.0
    ) throws -> ImageU8 {
        let rpdTable = (env.rpdOutputCurve == .linearDensity)
            ? RpdLinearTable.shared
            : try ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)
        if film.isNegative {
            let eepromNegMatrix: Matrix3x10? = env.eepromDir.flatMap { dir in
                let dec = EepromLayout.decode(EepromLayout.loadDir(dir))
                return dec.decodable ? dec.negMatrix : nil
            }
            if let rawNegMat = eepromNegMatrix {
                let negMat = (film == .c41 && redDensityScale > 1.0)
                    ? scaleNegMatrixRed(rawNegMat, scale: redDensityScale)
                    : rawNegMat
                let lut = Colour.cachedC41Lut
                let sb = BalanceEngine.nativeSceneBalance(crops: [small], matrix: negMat, lut: lut, premium: false)
                let bal = sb.shifts?.first.map { Balance(gain: [1, 1, 1], offset: $0) } ?? Balance()
                let rendered = Colour.renderOemScp(
                    rgb: small,
                    matrix: negMat,
                    lut: lut,
                    table: rpdTable,
                    scpU: sb.scpLuts,
                    bal: bal,
                    grey: film.isGrey,
                    preferGPU: env.preferGPU
                )
                return Output.toU8(.rgb(rendered))
            }
            let inv = Fallback.invertC41(rgb: small, base: dmin, lut: Colour.cachedC41Lut)
            let j = Fallback.renderJpeg(rgb: inv, rpdTable: rpdTable)
            if film.isGrey {
                var gData = [UInt8](repeating: 0, count: j.rows * j.cols * 3)
                for i in 0..<(j.rows * j.cols) {
                    let yVal = UInt8(min(max(0.2126 * Float(j.data[3 * i]) + 0.7152 * Float(j.data[3 * i + 1]) + 0.0722 * Float(j.data[3 * i + 2]), 0), 255))
                    gData[3 * i] = yVal; gData[3 * i + 1] = yVal; gData[3 * i + 2] = yVal
                }
                return ImageU8(rows: j.rows, cols: j.cols, channels: 3, data: gData)
            }
            return j
        }
        if film == .slide {
            let eepromPosMatrix: Matrix3x10? = env.eepromDir.flatMap { dir in
                let dec = EepromLayout.decode(EepromLayout.loadDir(dir))
                return dec.decodable ? dec.posMatrix : nil
            }
            if let posMat = eepromPosMatrix,
               let slidePath = try? SlidePath.load(posMatrix: posMat, profilesDir: env.profilesDir) {
                let rendered = Slide.renderSlide(rgb: small, slidePath: slidePath, flare: nil, preferGPU: env.preferGPU)
                return Output.toU8(.rgb(rendered))
            }
            return renderSlidePreviewFallback(small)
        }
        return Output.toU8(.rgb(small))
    }

    private static func streamRepackedRibbon(
        rgb: ImageU16,
        ir: PlaneU16?,
        flat: FlatJson?,
        ranges: [Range<Int>],
        ribbonFile: URL,
        irFile: URL?,
        irNoiseFile: URL?
    ) throws {
        let cols = rgb.cols
        let writeGroup = DispatchGroup()
        let writeQueue = DispatchQueue.global(qos: .userInitiated)
        let writeLock = NSLock()
        var writeError: Error?
        func recordWriteError(_ err: Error) {
            writeLock.lock()
            if writeError == nil { writeError = err }
            writeLock.unlock()
        }

        writeGroup.enter()
        writeQueue.async {
            defer { writeGroup.leave() }
            do {
                try Npy.writeRows3(ribbonFile, rgb, ranges: ranges)
            } catch {
                recordWriteError(error)
            }
        }

        if let ir = ir, let fj = flat, let irF = irFile, let noiseF = irNoiseFile {
            writeGroup.enter()
            writeQueue.async {
                defer { writeGroup.leave() }
                do {
                    try Npy.writeRows2(irF, ir, ranges: ranges)
                    try Npy.writeF32(noiseF, ICE.irNoiseFactor(flat: fj, width: cols))
                } catch {
                    recordWriteError(error)
                }
            }
        }

        writeGroup.wait()
        if let err = writeError { throw err }
    }

    public static func rerenderPreviewStrip(env: RollEnv, meta: RollMeta, film: FilmKind) throws -> URL {
        let mapped = try Npy.mapRead(meta.ribbon)
        guard mapped.shape.count == 3 else {
            throw PakonImageError.message("\(meta.ribbon.path): expected 3D shape, got \(mapped.shape)")
        }
        let rows = mapped.shape[0]
        let cols = mapped.shape[1]
        let previewScale = max(rows / 16000, cols / 400, 1)
        let small = try downsampleBoxAvg(mapped: mapped, step: previewScale)
        let dminVals: [Float] = meta.dmin.count == 3 ? meta.dmin.map(Float.init) : dmin(mapped: mapped)
        let rowPairs = meta.boxes.compactMap { $0.count >= 3 ? ($0[0], $0[2]) : nil }
        let redScale = (film == .c41) ? measureRollRedDensityScale(mapped: mapped, frameRows: rowPairs) : 1.0
        let previewRGB = try renderPreviewStripImage(env: env, small: small, dmin: dminVals, film: film, redDensityScale: redScale)
        try Output.writeJpeg(url: meta.preview, img: Output.previewStrip(previewRGB), quality: 85, film: nil)
        return meta.preview
    }

    public static func prescan(
        env: RollEnv,
        rawURL: URL,
        film: FilmKind,
        format: FrameFormat,
        cancel: AtomicFlag? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws -> RollMeta {
        let emit: (String, Double) -> Void = { step, pct in
            progress?(step, roundTiesEven(pct * 1000.0) / 1000.0)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: env.tempDir, withIntermediateDirectories: true)
        let ribbonFile = env.tempDir.appendingPathComponent("ribbon.npy")
        let previewURL = env.tempDir.appendingPathComponent("preview.jpg")
        let irCandidate = env.tempDir.appendingPathComponent("ir_ribbon.npy")
        let irNoiseCandidate = env.tempDir.appendingPathComponent("ir_noise.npy")
        let allowIR = (film != .bw)
        if !allowIR {
            try? fm.removeItem(at: irCandidate)
            try? fm.removeItem(at: irNoiseCandidate)
        }

        let ribOpts = RibbonOptions(layout: env.rowLayout, eepromDir: env.eepromDir, noFlat: env.noFlat)
        let hasStripsSidecar = Sidecar.get(rawURL, section: .strips) != nil

        let rows: Int
        let cols: Int
        let hasIr: Bool
        var irFile: URL?
        var irNoiseFile: URL?
        let strips: [StripInfo]
        let boxes: [[Int]]
        let dminVals: [Float]
        let previewScale: Int
        let previewRGB: ImageU8
        let moved: Bool

        if !hasStripsSidecar {
            let streamed = try RibbonBuilder.streamBuild(
                rawURL: rawURL,
                options: ribOpts,
                ribbonFile: ribbonFile,
                irFile: allowIR ? irCandidate : nil,
                irNoiseFile: allowIR ? irNoiseCandidate : nil,
                chunkRows: 4096,
                cancel: cancel
            ) { step, frac in
                emit(step, 0.55 * frac)
            }
            if cancel?.value == true { throw PakonImageError.cancelled }

            rows = streamed.rows
            cols = streamed.cols
            hasIr = allowIR && streamed.hasIR
            if hasIr {
                irFile = irCandidate
                irNoiseFile = irNoiseCandidate
            } else {
                try? fm.removeItem(at: irCandidate)
                try? fm.removeItem(at: irNoiseCandidate)
            }
            strips = []
            moved = false

            let mapped = try Npy.mapRead(ribbonFile)
            emit("Framing", 0.65)
            let (starts, length, _) = Strips.frameStrips(mapped: mapped, strips: strips, positive: !film.isNegative, format: format)
            boxes = starts.map { [$0, 0, min($0 + length, rows), cols] }
            dminVals = dmin(mapped: mapped)

            if cancel?.value == true { throw PakonImageError.cancelled }
            emit("Rendering preview strip", 0.85)
            previewScale = max(rows / 16000, cols / 400, 1)
            let small = try downsampleBoxAvg(mapped: mapped, step: previewScale)
            let rowPairs = boxes.map { ($0[0], $0[2]) }
            let redScale = (film == .c41) ? measureRollRedDensityScale(mapped: mapped, frameRows: rowPairs) : 1.0
            previewRGB = try renderPreviewStripImage(env: env, small: small, dmin: dminVals, film: film, redDensityScale: redScale)
            try Output.writeJpeg(url: previewURL, img: Output.previewStrip(previewRGB), quality: 85, film: nil)
        } else {
            var rib = try RibbonBuilder.build(rawURL: rawURL, options: ribOpts, cancel: cancel) { step, frac in
                emit(step, 0.55 * frac)
            }
            if cancel?.value == true { throw PakonImageError.cancelled }

            let plan = Strips.planForRaw(rawURL, rows: rib.rgb.rows, rowSamples: rib.info.layout.rowSamples)
            cols = rib.rgb.cols
            hasIr = allowIR && (rib.ir != nil && rib.flat != nil)
            moved = plan?.moved != nil
            if hasIr {
                irFile = irCandidate
                irNoiseFile = irNoiseCandidate
            } else {
                rib.ir = nil
                try? fm.removeItem(at: irCandidate)
                try? fm.removeItem(at: irNoiseCandidate)
            }

            if let pl = plan, pl.repacked {
                strips = pl.strips
                rows = pl.ranges.reduce(0) { $0 + max(0, min($1.upperBound, rib.rgb.rows) - max($1.lowerBound, 0)) }
                try streamRepackedRibbon(
                    rgb: rib.rgb,
                    ir: hasIr ? rib.ir : nil,
                    flat: rib.flat,
                    ranges: pl.ranges,
                    ribbonFile: ribbonFile,
                    irFile: irFile,
                    irNoiseFile: irNoiseFile
                )
                // Free full raw buffers before memory-mapping the packed ribbon.
                rib.rgb = ImageU16(rows: 0, cols: 0, channels: 3)
                rib.ir = nil

                let mapped = try Npy.mapRead(ribbonFile)
                emit("Framing", 0.65)
                let (starts, length, _) = Strips.frameStrips(mapped: mapped, strips: strips, positive: !film.isNegative, format: format)
                boxes = starts.map { [$0, 0, min($0 + length, rows), cols] }
                dminVals = dmin(mapped: mapped)

                if cancel?.value == true { throw PakonImageError.cancelled }
                emit("Rendering preview strip", 0.85)
                previewScale = max(rows / 16000, cols / 400, 1)
                let small = try downsampleBoxAvg(mapped: mapped, step: previewScale)
                let rowPairs = boxes.map { ($0[0], $0[2]) }
                let redScale = (film == .c41) ? measureRollRedDensityScale(mapped: mapped, frameRows: rowPairs) : 1.0
                previewRGB = try renderPreviewStripImage(env: env, small: small, dmin: dminVals, film: film, redDensityScale: redScale)
                try Output.writeJpeg(url: previewURL, img: Output.previewStrip(previewRGB), quality: 85, film: nil)
            } else {
                strips = plan?.strips ?? []
                rows = rib.rgb.rows
                let rgbSnapshot = rib.rgb
                let irSnapshot = hasIr ? rib.ir : nil
                let flatSnapshot = rib.flat

                // Write ribbon.npy and ir_ribbon.npy concurrently in the background while framing, dmin, and preview.jpg run.
                let writeGroup = DispatchGroup()
                let writeQueue = DispatchQueue.global(qos: .userInitiated)
                let writeLock = NSLock()
                var writeError: Error?
                func recordWriteError(_ err: Error) {
                    writeLock.lock()
                    if writeError == nil { writeError = err }
                    writeLock.unlock()
                }

                writeGroup.enter()
                writeQueue.async {
                    defer { writeGroup.leave() }
                    do {
                        try Npy.writeImageU16(ribbonFile, rgbSnapshot)
                    } catch {
                        recordWriteError(error)
                    }
                }

                if let ir = irSnapshot, let fj = flatSnapshot, let irF = irFile, let noiseF = irNoiseFile {
                    writeGroup.enter()
                    writeQueue.async {
                        defer { writeGroup.leave() }
                        do {
                            try Npy.writePlaneU16(irF, ir)
                            try Npy.writeF32(noiseF, ICE.irNoiseFactor(flat: fj, width: cols))
                        } catch {
                            recordWriteError(error)
                        }
                    }
                }
                var waitedWrite = false
                defer { if !waitedWrite { writeGroup.wait() } }

                emit("Framing", 0.65)
                let (starts, length, _) = Strips.frameStrips(rgb: rgbSnapshot, strips: strips, positive: !film.isNegative, format: format)
                boxes = starts.map { [$0, 0, min($0 + length, rows), cols] }
                dminVals = BalanceEngine.dmin(rgb: rgbSnapshot)

                if cancel?.value == true { throw PakonImageError.cancelled }
                emit("Rendering preview strip", 0.85)
                previewScale = max(rows / 16000, cols / 400, 1)
                let small = downsampleBoxAvg(rgbSnapshot, step: previewScale)
                let rowPairs = boxes.map { ($0[0], $0[2]) }
                let redScale = (film == .c41) ? measureRollRedDensityScale(rgb: rgbSnapshot, frameRows: rowPairs) : 1.0
                previewRGB = try renderPreviewStripImage(env: env, small: small, dmin: dminVals, film: film, redDensityScale: redScale)
                try Output.writeJpeg(url: previewURL, img: Output.previewStrip(previewRGB), quality: 85, film: nil)

                emit("Saving ribbon", 0.95)
                writeGroup.wait()
                waitedWrite = true
                if let err = writeError { throw err }
            }
        }

        let prodTable = ProdTable.read(url: ProdTable.path(repoRoot: env.repoRoot))
        let dxFilm: FilmInfo? = FilmMetadata.codeForRaw(rawURL).flatMap { prodTable.lookup(product: $0.0, generation: $0.1) }

        emit("Done", 1.0)
        return RollMeta(
            ribbon: ribbonFile,
            irRibbon: irFile,
            irNoise: irNoiseFile,
            ir: hasIr,
            rows: rows,
            cols: cols,
            previewScale: previewScale,
            previewRows: previewRGB.rows,
            previewCols: previewRGB.cols,
            dmin: dminVals.map(Double.init),
            strips: strips,
            boxes: boxes,
            moved: moved,
            oem: env.eepromDir != nil,
            oemNote: env.eepromDir == nil ? "No EEPROM archive found" : nil,
            dx: dxFilm,
            engines: engines(env: env, film: film),
            baseK: 1,
            preview: previewURL
        )
    }

    public static func autoframe(ribbonURL: URL, film: FilmKind, format: FrameFormat, strips: [StripInfo]) throws -> AutoframeResult {
        let mapped = try Npy.mapRead(ribbonURL)
        guard mapped.shape.count == 3 else {
            throw PakonImageError.message("\(ribbonURL.path): expected 3D shape, got \(mapped.shape)")
        }
        let rows = mapped.shape[0]
        let cols = mapped.shape[1]
        let (starts, length, pitch) = Strips.frameStrips(mapped: mapped, strips: strips, positive: !film.isNegative, format: format)
        let boxes = starts.map { [$0, 0, min($0 + length, rows), cols] }
        return AutoframeResult(boxes: boxes, length: length, pitch: pitch)
    }

    public static func measureInterframeDmin(rgb: ImageU16, frameRows: [(Int, Int)]) -> [Double]? {
        let rows = rgb.rows, cols = rgb.cols
        guard frameRows.count >= 2, cols >= 10 else { return nil }
        let sorted = frameRows.sorted { $0.0 < $1.0 }
        let c0 = cols / 5
        let c1 = max(c0 + 1, cols - c0)
        var perGap: [[Float]] = [[], [], []]
        for idx in 0..<(sorted.count - 1) {
            let gapStart = sorted[idx].1
            let gapEnd = sorted[idx + 1].0
            if gapEnd < gapStart + 6 { continue }
            let trim = max((gapEnd - gapStart) / 5, 1)
            let r0 = max(0, gapStart + trim)
            let r1 = min(rows, gapEnd - trim)
            if r1 <= r0 { continue }
            var ch: [[Float]] = [[], [], []]
            for r in r0..<r1 {
                var x = c0
                while x < c1 {
                    for c in 0..<3 {
                        let v = Float(rgb[r, x, c])
                        if v > 4000.0 && v < 63000.0 { ch[c].append(v) }
                    }
                    x += 4
                }
            }
            if ch.allSatisfy({ !$0.isEmpty }) {
                for c in 0..<3 { perGap[c].append(Stats.median(&ch[c])) }
            }
        }
        if perGap[0].isEmpty { return nil }
        return (0..<3).map { Double(Stats.median(&perGap[$0])) }
    }

    private static func resolveRedDensityScale(medR: Double, medRef: Double) -> Double {
        let triggerRedSpanRatio = 0.72
        let targetRedSpanRatio = 0.90
        let maxRedDensityScale = 1.65
        guard medRef > 0.0, medR > 0.0 else { return 1.0 }
        let ratio = medR / medRef
        // Only boost red density when severe compression is detected so normal
        // blue-heavy or lower-cyan-gamma rolls aren't quadratically distorted.
        guard ratio < triggerRedSpanRatio else { return 1.0 }
        return min(max(targetRedSpanRatio / ratio, 1.0), maxRedDensityScale)
    }

    public static func measureRollRedDensityScale(rgb: ImageU16, frameRows: [(Int, Int)]) -> Double {
        let minRefSpan = 0.15
        let minRedSpan = 0.05
        let rows = rgb.rows, cols = rgb.cols
        if frameRows.isEmpty || cols < 10 { return 1.0 }
        let c0 = cols / 10, c1 = max(c0 + 1, cols - c0)
        let stepC = max((c1 - c0) / 64, 1)
        var spansR: [Float] = []
        var spansRef: [Float] = []

        for (rawA, rawB) in frameRows {
            let a = max(0, min(rawA, rows)), b = max(a, min(rawB, rows))
            if b <= a + 10 { continue }
            let h = b - a
            let r0 = a + h / 10, r1 = max(r0 + 1, b - h / 10)
            let stepR = max((r1 - r0) / 64, 1)
            var ch: [[Float]] = [[], [], []]
            var r = r0
            while r < r1 {
                var x = c0
                while x < c1 {
                    let p0 = rgb[r, x, 0], p1 = rgb[r, x, 1], p2 = rgb[r, x, 2]
                    if p0 < 63000 && p1 < 63000 && p2 < 63000 {
                        ch[0].append(max(Float(p0) - rawBlack, 1.0))
                        ch[1].append(max(Float(p1) - rawBlack, 1.0))
                        ch[2].append(max(Float(p2) - rawBlack, 1.0))
                    }
                    x += stepC
                }
                r += stepR
            }
            let n = ch[0].count
            if n < 16 { continue }
            let loIdx = (n * 2) / 100
            let hiIdx = ((n - 1) * 98) / 100
            var span = [0.0, 0.0, 0.0]
            for c in 0..<3 {
                let lo = Double(Stats.kth(&ch[c], loIdx))
                let hi = Double(Stats.kth(&ch[c], hiIdx))
                span[c] = max(0.0, log10(max(hi, 1.0) / max(lo, 1.0)))
            }
            let refSpan = 0.5 * (span[1] + span[2])
            if refSpan >= minRefSpan && span[0] >= minRedSpan {
                spansR.append(Float(span[0]))
                spansRef.append(Float(refSpan))
            }
        }
        if spansR.isEmpty { return 1.0 }
        let medR = Double(Stats.median(&spansR))
        let medRef = Double(Stats.median(&spansRef))
        return resolveRedDensityScale(medR: medR, medRef: medRef)
    }

    internal static func scaleNegMatrixRed(_ matrix: Matrix3x10, scale rs: Double) -> Matrix3x10 {
        if rs == 1.0 { return matrix }
        let rs2 = rs * rs
        return matrix.map { row in
            guard row.count >= 8 else { return row }
            var r = row
            r[0] = Float(Double(r[0]) * rs)
            r[3] = Float(Double(r[3]) * rs2)
            r[6] = Float(Double(r[6]) * rs)
            r[7] = Float(Double(r[7]) * rs)
            return r
        }
    }

    public static func extractCleanedCrop(
        ribbonArr: NpyArray,
        irArr: NpyArray?,
        irNoise: [Float],
        dpi: UInt32,
        crop: FrameCrop,
        useICE: Bool,
        preferGPU: Bool = true
    ) throws -> ImageU16 {
        let part = try ribbonArr.readCropU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1)
        if useICE, let irArr = irArr {
            let irPart = try irArr.readCropPlaneU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1)
            let xc0 = max(0, crop.c0)
            let nLo = min(xc0, irNoise.count)
            let nHi = min(irNoise.count, xc0 + irPart.cols)
            let noiseSlice = Array(irNoise[nLo..<nHi])
            let (cleaned, _) = ICE.cleanFrame(raw: part, ir: irPart, irNoise: noiseSlice, dpi: dpi, preferGPU: preferGPU, needMask: false)
            return cleaned
        }
        return part
    }

    public static func extractCleanedCrop(
        ribbonURL: URL,
        irURL: URL?,
        irNoise: [Float],
        dpi: UInt32,
        crop: FrameCrop,
        useICE: Bool,
        preferGPU: Bool = true
    ) throws -> ImageU16 {
        let ribbonArr = try Npy.mapRead(ribbonURL)
        let irArr: NpyArray? = useICE ? try irURL.map { try Npy.mapRead($0) } : nil
        return try extractCleanedCrop(
            ribbonArr: ribbonArr,
            irArr: irArr,
            irNoise: irNoise,
            dpi: dpi,
            crop: crop,
            useICE: useICE,
            preferGPU: preferGPU
        )
    }

    public static func measureInterframeDmin(mapped: NpyArray, frameRows: [(Int, Int)]) -> [Double]? {
        guard mapped.shape.count == 3, mapped.descr == "<u2" || mapped.descr == "|u2" else { return nil }
        let rows = mapped.shape[0], cols = mapped.shape[1], chs = mapped.shape[2]
        guard rows > 0, cols >= 10, chs == 3, frameRows.count >= 2 else { return nil }
        let (rc, ov1) = rows.multipliedReportingOverflow(by: cols)
        let (elems, ov2) = rc.multipliedReportingOverflow(by: 3)
        let (bytes, ov3) = elems.multipliedReportingOverflow(by: 2)
        guard !ov1 && !ov2 && !ov3, mapped.payloadOffset >= 0, bytes <= mapped.data.count - mapped.payloadOffset else { return nil }
        let sorted = frameRows.sorted { $0.0 < $1.0 }
        let c0 = cols / 5
        let c1 = max(c0 + 1, cols - c0)
        var perGap: [[Float]] = [[], [], []]
        mapped.data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: mapped.payloadOffset).assumingMemoryBound(to: UInt16.self)
            for idx in 0..<(sorted.count - 1) {
                let gapStart = sorted[idx].1
                let gapEnd = sorted[idx + 1].0
                if gapEnd < gapStart + 6 { continue }
                let trim = max((gapEnd - gapStart) / 5, 1)
                let r0 = max(0, gapStart + trim)
                let r1 = min(rows, gapEnd - trim)
                if r1 <= r0 { continue }
                var ch: [[Float]] = [[], [], []]
                for r in r0..<r1 {
                    let rowOff = r * cols * 3
                    var x = c0
                    while x < c1 {
                        let p = rowOff + x * 3
                        for c in 0..<3 {
                            let v = Float(src[p + c])
                            if v > 4000.0 && v < 63000.0 { ch[c].append(v) }
                        }
                        x += 4
                    }
                }
                if ch.allSatisfy({ !$0.isEmpty }) {
                    for c in 0..<3 { perGap[c].append(Stats.median(&ch[c])) }
                }
            }
        }
        if perGap[0].isEmpty { return nil }
        return (0..<3).map { Double(Stats.median(&perGap[$0])) }
    }

    public static func measureRollRedDensityScale(mapped: NpyArray, frameRows: [(Int, Int)]) -> Double {
        guard mapped.shape.count == 3, mapped.descr == "<u2" || mapped.descr == "|u2" else { return 1.0 }
        let rows = mapped.shape[0], cols = mapped.shape[1], chs = mapped.shape[2]
        guard rows > 0, cols >= 10, chs == 3, !frameRows.isEmpty else { return 1.0 }
        let (rc, ov1) = rows.multipliedReportingOverflow(by: cols)
        let (elems, ov2) = rc.multipliedReportingOverflow(by: 3)
        let (bytes, ov3) = elems.multipliedReportingOverflow(by: 2)
        guard !ov1 && !ov2 && !ov3, mapped.payloadOffset >= 0, bytes <= mapped.data.count - mapped.payloadOffset else { return 1.0 }
        let minRefSpan = 0.15
        let minRedSpan = 0.05
        let c0 = cols / 10, c1 = max(c0 + 1, cols - c0)
        let stepC = max((c1 - c0) / 64, 1)
        var spansR: [Float] = []
        var spansRef: [Float] = []

        mapped.data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: mapped.payloadOffset).assumingMemoryBound(to: UInt16.self)
            for (rawA, rawB) in frameRows {
                let a = max(0, min(rawA, rows)), b = max(a, min(rawB, rows))
                if b <= a + 10 { continue }
                let h = b - a
                let r0 = a + h / 10, r1 = max(r0 + 1, b - h / 10)
                let stepR = max((r1 - r0) / 64, 1)
                var ch: [[Float]] = [[], [], []]
                var r = r0
                while r < r1 {
                    let rowOff = r * cols * 3
                    var x = c0
                    while x < c1 {
                        let p = rowOff + x * 3
                        let p0 = src[p], p1 = src[p + 1], p2 = src[p + 2]
                        if p0 < 63000 && p1 < 63000 && p2 < 63000 {
                            ch[0].append(max(Float(p0) - rawBlack, 1.0))
                            ch[1].append(max(Float(p1) - rawBlack, 1.0))
                            ch[2].append(max(Float(p2) - rawBlack, 1.0))
                        }
                        x += stepC
                    }
                    r += stepR
                }
                let n = ch[0].count
                if n < 16 { continue }
                let loIdx = (n * 2) / 100
                let hiIdx = ((n - 1) * 98) / 100
                var span = [0.0, 0.0, 0.0]
                for c in 0..<3 {
                    let lo = Double(Stats.kth(&ch[c], loIdx))
                    let hi = Double(Stats.kth(&ch[c], hiIdx))
                    span[c] = max(0.0, log10(max(hi, 1.0) / max(lo, 1.0)))
                }
                let refSpan = 0.5 * (span[1] + span[2])
                if refSpan >= minRefSpan && span[0] >= minRedSpan {
                    spansR.append(Float(span[0]))
                    spansRef.append(Float(refSpan))
                }
            }
        }
        if spansR.isEmpty { return 1.0 }
        let medR = Double(Stats.median(&spansR))
        let medRef = Double(Stats.median(&spansRef))
        return resolveRedDensityScale(medR: medR, medRef: medRef)
    }

    private static func shrinkFramesParallel(
        mapped: NpyArray,
        frames: [FrameCrop],
        maxPx: Int,
        cancel: AtomicFlag? = nil,
        progress: ((Int, Int) -> Void)? = nil
    ) throws -> [ImageU16] {
        guard !frames.isEmpty else { return [] }
        if cancel?.value == true { throw PakonImageError.cancelled }
        let count = frames.count
        if count == 1 {
            let f = frames[0]
            let shrunk = try mapped.shrinkCropU16(r0: f.r0, c0: f.c0, r1: f.r1, c1: f.c1, maxPx: maxPx)
            if cancel?.value == true { throw PakonImageError.cancelled }
            progress?(1, 1)
            return [shrunk]
        }
        var out = [ImageU16?](repeating: nil, count: count)
        let lock = NSLock()
        var firstError: Error?
        var done = 0
        DispatchQueue.concurrentPerform(iterations: count) { i in
            ParallelContext.withOuterParallelism {
                if cancel?.value == true {
                    lock.lock()
                    if firstError == nil { firstError = PakonImageError.cancelled }
                    lock.unlock()
                    return
                }
                let f = frames[i]
                do {
                    let shrunk = try mapped.shrinkCropU16(r0: f.r0, c0: f.c0, r1: f.r1, c1: f.c1, maxPx: maxPx)
                    if cancel?.value == true { throw PakonImageError.cancelled }
                    lock.lock()
                    out[i] = shrunk
                    done += 1
                    let cur = done
                    lock.unlock()
                    progress?(cur, count)
                } catch {
                    lock.lock()
                    if firstError == nil { firstError = error }
                    lock.unlock()
                }
            }
        }
        if let err = firstError { throw err }
        if cancel?.value == true { throw PakonImageError.cancelled }
        return out.map { $0 ?? ImageU16(rows: 0, cols: 0, channels: 3) }
    }

    public static func previewer(
        env: RollEnv,
        req: ExportRequest,
        meta: RollMeta,
        cancel: AtomicFlag? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws -> RollPreviewer {
        if cancel?.value == true { throw PakonImageError.cancelled }
        progress?("Preparing previews", 0.0)
        let irNoise: [Float]
        if let u = req.irNoiseURL {
            irNoise = (try? Npy.readF32(u)) ?? []
        } else {
            irNoise = []
        }

        let ribArr = try Npy.mapRead(req.ribbonURL)
        let ribbonCols = ribArr.shape.count >= 2 ? ribArr.shape[1] : meta.cols
        let dpi = ICE.pakonDpi(width: ribbonCols)

        // Interactive previews skip dust removal (ICE runs at full resolution during export)
        // and block-average directly from the memory-mapped ribbon in parallel.
        let smallParts = try shrinkFramesParallel(
            mapped: ribArr,
            frames: req.frames,
            maxPx: RollPreviewer.smallPreviewMaxPx,
            cancel: cancel
        ) { done, total in
            progress?("Prepared \(done)/\(total)", 0.5 * Double(done) / Double(max(1, total)))
        }

        if cancel?.value == true { throw PakonImageError.cancelled }
        progress?("Balancing roll", 0.6)
        let slideFlare = (req.film == .slide) ? RollRenderer.computeSlideFlare(mapped: ribArr) : nil
        if cancel?.value == true { throw PakonImageError.cancelled }
        let redScale = (req.film == .c41)
            ? measureRollRedDensityScale(mapped: ribArr, frameRows: req.frames.map { ($0.r0, $0.r1) })
            : 1.0
        if cancel?.value == true { throw PakonImageError.cancelled }
        let renderer = try RollRenderer(
            env: env,
            req: req,
            crops: smallParts,
            rollFrames: smallParts,
            slideFlare: slideFlare,
            redDensityScale: redScale
        )
        let smallBoxes = req.frames.map { ($0.r0, $0.c0, $0.r1, $0.c1) }
        progress?("Ready", 1.0)
        return RollPreviewer(
            meta: meta,
            film: req.film,
            ribbonURL: req.ribbonURL,
            mappedRibbon: ribArr,
            irRibbonURL: req.irRibbonURL,
            irNoise: irNoise,
            baseK: req.baseK,
            dpi: dpi,
            renderer: renderer,
            smallParts: smallParts,
            smallBoxes: smallBoxes
        )
    }

    /// Clamps DNG border padding around `frames[i]` to half the inter-frame gap and within `0...ribbonRows`.
    public static func clampedBorderRows(
        forIndex i: Int,
        in frames: [FrameCrop],
        ribbonRows: Int,
        maxPad: Int = 24
    ) -> (r0: Int, r1: Int) {
        guard frames.indices.contains(i), ribbonRows > 0 else {
            return (0, 0)
        }
        let pad = max(0, maxPad)
        let crop = frames[i]
        let sorted = frames.enumerated().sorted {
            if $0.element.r0 != $1.element.r0 { return $0.element.r0 < $1.element.r0 }
            if $0.element.r1 != $1.element.r1 { return $0.element.r1 < $1.element.r1 }
            return $0.offset < $1.offset
        }
        guard let pos = sorted.firstIndex(where: { $0.offset == i }) else {
            let r0 = max(0, min(ribbonRows, crop.r0 - pad))
            let r1 = max(r0, min(ribbonRows, crop.r1 + pad))
            return (r0, r1)
        }
        let leftPad: Int
        if pos > 0 {
            let prevGap = crop.r0 - sorted[pos - 1].element.r1
            leftPad = min(pad, max(0, prevGap) / 2)
        } else {
            leftPad = pad
        }
        let rightPad: Int
        if pos + 1 < sorted.count {
            let nextGap = sorted[pos + 1].element.r0 - crop.r1
            rightPad = min(pad, max(0, nextGap) / 2)
        } else {
            rightPad = pad
        }
        let r0 = max(0, min(ribbonRows, crop.r0 - leftPad))
        let r1 = max(r0, min(ribbonRows, crop.r1 + rightPad))
        return (r0, r1)
    }

    /// Clamps DNG border padding across the ribbon width around `crop` to `0...ribbonCols`.
    public static func clampedBorderCols(
        for crop: FrameCrop,
        ribbonCols: Int,
        maxPad: Int = 24
    ) -> (c0: Int, c1: Int) {
        guard ribbonCols > 0 else { return (0, 0) }
        let pad = max(0, maxPad)
        let c0 = max(0, min(ribbonCols, crop.c0 - pad))
        let c1 = max(c0, min(ribbonCols, crop.c1 + pad))
        return (c0, c1)
    }

    /// Synthesizes textured film-base border padding on the `c0` and `c1` ribbon-width
    /// edges with a subtle organic (non-straight) feathered seam.
    public static func padBorderColsWithTexture(
        _ img: ImageU16,
        padC0: Int,
        padC1: Int,
        realPadR0: Int = 0,
        realPadR1: Int = 0,
        filmBase: [Double]? = nil,
        seed: UInt64 = 0
    ) -> ImageU16 {
        let p0 = max(0, padC0)
        let p1 = max(0, padC1)
        let rows = img.rows
        let cols = img.cols
        let ch = img.channels
        guard rows > 0, cols > 0, ch > 0, (p0 > 0 || p1 > 0) else {
            return img
        }

        @inline(__always)
        func splitMix64(_ x: UInt64) -> UInt64 {
            var z = x &+ 0x9E3779B97F4A7C15
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }

        @inline(__always)
        func gaussianLike(_ h: UInt64) -> Double {
            let a = Double(h & 0xFFFF) / 32767.5 - 1.0
            let b = Double((h >> 16) & 0xFFFF) / 32767.5 - 1.0
            let c = Double((h >> 32) & 0xFFFF) / 32767.5 - 1.0
            return (a + b + c) * 0.5773502691896258
        }

        @inline(__always)
        func phase(_ s: UInt64) -> Double {
            Double(splitMix64(s) & 0xFFFFFF) / Double(0x1000000) * (2.0 * Double.pi)
        }

        func medianAndSigma(_ samples: inout [Float]) -> (base: Double, sigma: Double) {
            let med = Double(Stats.median(&samples))
            var devs = samples.map { abs(Float(Double($0) - med)) }
            let mad = Double(Stats.median(&devs))
            let minSig = max(120.0, med * 0.008)
            let maxSig = max(400.0, med * 0.06)
            let sig = max(minSig, min(maxSig, mad * 1.4826))
            return (med, sig)
        }

        // 1. Estimate film-base color and grain variance.
        // Prefer real inter-frame gap rows already captured inside `img`.
        var base = [Double](repeating: 0.0, count: ch)
        var sigma = [Double](repeating: 200.0, count: ch)
        var sampledFromGap = false

        let gapR0 = min(max(0, realPadR0), rows)
        let gapR1Start = max(gapR0, rows - max(0, realPadR1))
        let totalGapRows = gapR0 + (rows - gapR1Start)
        if totalGapRows > 0 {
            let cStart = cols >= 10 ? cols / 5 : 0
            let cEnd = cols >= 10 ? max(cStart + 1, cols - cStart) : cols
            let stepC = max(1, (cEnd - cStart) / 64)
            let stepR = max(1, totalGapRows / 12)
            var chSamples = Array(repeating: [Float](), count: ch)
            func collectRow(_ r: Int) {
                var c = cStart
                while c < cEnd {
                    for k in 0..<ch {
                        chSamples[k].append(Float(img[r, c, k]))
                    }
                    c += stepC
                }
            }
            if gapR0 > 0 {
                var r = 0
                while r < gapR0 { collectRow(r); r += stepR }
            }
            if gapR1Start < rows {
                var r = gapR1Start
                while r < rows { collectRow(r); r += stepR }
            }
            if chSamples.allSatisfy({ $0.count >= 16 }) {
                for k in 0..<ch {
                    let est = medianAndSigma(&chSamples[k])
                    base[k] = est.base
                    sigma[k] = est.sigma
                }
                sampledFromGap = true
            }
        }

        if !sampledFromGap {
            if let fb = filmBase, fb.count >= ch {
                for k in 0..<ch {
                    let b = max(0.0, min(65535.0, fb[k]))
                    base[k] = b
                    sigma[k] = max(120.0, min(2000.0, b * 0.02))
                }
            } else {
                let stepR = max(1, rows / 128)
                var chSamples = Array(repeating: [Float](), count: ch)
                var r = 0
                while r < rows {
                    if p0 > 0 {
                        for k in 0..<ch { chSamples[k].append(Float(img[r, 0, k])) }
                    }
                    if p1 > 0 {
                        for k in 0..<ch { chSamples[k].append(Float(img[r, cols - 1, k])) }
                    }
                    r += stepR
                }
                for k in 0..<ch {
                    let med = chSamples[k].isEmpty ? 0.0 : Double(Stats.median(&chSamples[k]))
                    base[k] = med
                    sigma[k] = max(120.0, min(2000.0, med * 0.02))
                }
            }
        }

        let newCols = cols + p0 + p1
        var out = ImageU16(uninitializedRows: rows, cols: newCols, channels: ch)
        let srcStride = cols * ch
        let dstStride = newCols * ch
        let copyBytes = srcStride * MemoryLayout<UInt16>.stride

        let seed0 = splitMix64(seed ^ 0xA1B2C3D4E5F60718)
        let seed1 = splitMix64(seed ^ 0x1807F6E5D4C3B2A1)
        let ph0_1 = phase(seed0 ^ 1), ph0_2 = phase(seed0 ^ 2), ph0_3 = phase(seed0 ^ 3)
        let ph0_m1 = phase(seed0 ^ 4), ph0_m2 = phase(seed0 ^ 5)
        let ph1_1 = phase(seed1 ^ 1), ph1_2 = phase(seed1 ^ 2), ph1_3 = phase(seed1 ^ 3)
        let ph1_m1 = phase(seed1 ^ 4), ph1_m2 = phase(seed1 ^ 5)

        img.data.withUnsafeBufferPointer { srcBuf in
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                for r in 0..<rows {
                    let sRow = src.advanced(by: r * srcStride)
                    let dRow = dst.advanced(by: r * dstStride)
                    // Copy real frame row unchanged into the center
                    memcpy(dRow.advanced(by: p0 * ch), sRow, copyBytes)

                    let rf = Double(r)
                    if p0 > 0 {
                        let w = (sin(rf * 0.011 + ph0_1) + 0.55 * sin(rf * 0.037 + ph0_2) + 0.25 * sin(rf * 0.113 + ph0_3)) / 1.8
                        let micro = gaussianLike(splitMix64(seed0 ^ (UInt64(r) &* 0x9E3779B9))) * 0.25
                        let maxEdge = min(3.2, max(1.0, Double(p0) * 0.22))
                        let edgeOffset = max(0.0, min(maxEdge, maxEdge * (0.45 + 0.42 * w) + micro))
                        let mottle = 1.0 + 0.008 * sin(rf * 0.007 + ph0_m1) + 0.004 * sin(rf * 0.023 + ph0_m2)
                        let feather = 1.8
                        for x in 0..<p0 {
                            let d = p0 - 1 - x
                            let t = max(0.0, min(1.0, (Double(d) + 0.5 - edgeOffset + feather * 0.5) / feather))
                            let alpha = t * t * (3.0 - 2.0 * t)
                            let pxH = splitMix64(seed0 ^ (UInt64(r) &* 0xBF58476D1CE4E5B9) ^ (UInt64(d) &* 0x94D049BB133111EB))
                            let lumaG = gaussianLike(pxH)
                            let dstOff = x * ch
                            for k in 0..<ch {
                                let chG = gaussianLike(splitMix64(pxH ^ (UInt64(k) &+ 1) &* 0x517CC1B727220A95))
                                let bVal = base[k] * mottle + (0.58 * lumaG + 0.42 * chG) * sigma[k]
                                let eVal = Double(sRow[k])
                                let v = eVal + (bVal - eVal) * alpha
                                dRow[dstOff + k] = UInt16(max(0.0, min(65535.0, v)).rounded())
                            }
                        }
                    }

                    if p1 > 0 {
                        let w = (sin(rf * 0.011 + ph1_1) + 0.55 * sin(rf * 0.037 + ph1_2) + 0.25 * sin(rf * 0.113 + ph1_3)) / 1.8
                        let micro = gaussianLike(splitMix64(seed1 ^ (UInt64(r) &* 0x9E3779B9))) * 0.25
                        let maxEdge = min(3.2, max(1.0, Double(p1) * 0.22))
                        let edgeOffset = max(0.0, min(maxEdge, maxEdge * (0.45 + 0.42 * w) + micro))
                        let mottle = 1.0 + 0.008 * sin(rf * 0.007 + ph1_m1) + 0.004 * sin(rf * 0.023 + ph1_m2)
                        let feather = 1.8
                        let edgeSrcOff = (cols - 1) * ch
                        let outStart = p0 + cols
                        for d in 0..<p1 {
                            let t = max(0.0, min(1.0, (Double(d) + 0.5 - edgeOffset + feather * 0.5) / feather))
                            let alpha = t * t * (3.0 - 2.0 * t)
                            let pxH = splitMix64(seed1 ^ (UInt64(r) &* 0xBF58476D1CE4E5B9) ^ (UInt64(d) &* 0x94D049BB133111EB))
                            let lumaG = gaussianLike(pxH)
                            let dstOff = (outStart + d) * ch
                            for k in 0..<ch {
                                let chG = gaussianLike(splitMix64(pxH ^ (UInt64(k) &+ 1) &* 0x517CC1B727220A95))
                                let bVal = base[k] * mottle + (0.58 * lumaG + 0.42 * chG) * sigma[k]
                                let eVal = Double(sRow[edgeSrcOff + k])
                                let v = eVal + (bVal - eVal) * alpha
                                dRow[dstOff + k] = UInt16(max(0.0, min(65535.0, v)).rounded())
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// Computes the maximum concurrent frame export worker count given CPU count,
    /// thermal state, ICE usage, and memory budget.
    public static func exportWorkerLimit(
        processorCount: Int,
        thermalState: ProcessInfo.ThermalState,
        useICE: Bool,
        physicalMemory: Int64 = Int64(ProcessInfo.processInfo.physicalMemory),
        framePx: Int64 = Int64(2250 * 1500)
    ) -> Int {
        let clampedPx = max(Int64(1), framePx)
        let memBudget: Int64 = useICE
            ? max(400 * 1024 * 1024, clampedPx * 220)
            : max(200 * 1024 * 1024, clampedPx * 90)
        let byMem = Int(max(1, (physicalMemory / 2) / memBudget))
        let cpuCap = useICE
            ? min(3, max(1, processorCount))
            : min(6, max(1, processorCount / 2))
        var limit = max(1, min(cpuCap, byMem))
        switch thermalState {
        case .critical:
            limit = 1
        case .serious:
            limit = min(limit, 2)
        case .nominal, .fair:
            break
        @unknown default:
            break
        }
        return limit
    }

    public static func exportFrames(
        env: RollEnv,
        req: ExportRequest,
        previewer: RollPreviewer? = nil,
        cancel: AtomicFlag? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws -> [FrameFiles] {
        try exportFrames(
            env: env,
            req: req,
            existingRenderer: previewer?.cachedRenderer,
            previewer: previewer,
            cancel: cancel,
            progress: progress
        )
    }

    internal static func exportFrames(
        env: RollEnv,
        req: ExportRequest,
        existingRenderer: RollRenderer?,
        previewer: RollPreviewer? = nil,
        cancel: AtomicFlag? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws -> [FrameFiles] {
        defer { MetalEngine.shared?.purgeScratchPool() }
        try FileManager.default.createDirectory(at: req.outDir, withIntermediateDirectories: true)
        let effectiveUseICE = req.useICE && req.film != .bw
        let irNoise: [Float] = effectiveUseICE ? (req.irNoiseURL.flatMap { try? Npy.readF32($0) } ?? []) : []
        let ribArr = try Npy.mapRead(req.ribbonURL)
        let irArr: NpyArray? = effectiveUseICE ? try req.irRibbonURL.map { try Npy.mapRead($0) } : nil
        let ribbonRows = ribArr.shape.first ?? 0
        let ribbonCols = ribArr.shape.count >= 2 ? ribArr.shape[1] : 2000
        let dpi = ICE.pakonDpi(width: ribbonCols)

        let needsRendered = !req.formats.isDisjoint(with: [.jpeg, .tiff, .contact])
        let needsU8 = req.formats.contains(.jpeg) || req.formats.contains(.contact)
        let needsTiff = req.formats.contains(.tiff)
        let needsRaw = req.formats.contains(.raw)
        let needsNlp = req.formats.contains(.nlp)
        let needsRawTiff = req.formats.contains(.rawTiff)
        let needsPlanar = req.formats.contains(.planar)
        let useBorderedDng = needsRaw && req.rawBorders && ribbonRows > 0
        let needsFullCrop = needsRendered || needsNlp || needsRawTiff || needsPlanar || (needsRaw && !useBorderedDng)
        let needsTurnedRaw = needsNlp || needsRawTiff || needsPlanar || (needsRaw && !useBorderedDng)

        let rowPairs = req.frames.map { ($0.r0, $0.r1) }
        let needsRedScale = req.film == .c41 && (
            needsRaw ||
            (needsRendered && existingRenderer == nil) ||
            (!needsRendered && needsNlp && existingRenderer?.oem?.negMatrix == nil)
        )
        let redScale = needsRedScale ? measureRollRedDensityScale(mapped: ribArr, frameRows: rowPairs) : 1.0

        let renderer: RollRenderer?
        let nlpNegMatrix: Matrix3x10?
        if needsRendered {
            if let existing = existingRenderer {
                renderer = existing
                nlpNegMatrix = existing.oem?.negMatrix
            } else {
                progress?("Balancing roll", 0.05)
                let cropsForBalance = try shrinkFramesParallel(mapped: ribArr, frames: req.frames, maxPx: 600, cancel: cancel)
                let slideFlare = (req.film == .slide) ? RollRenderer.computeSlideFlare(mapped: ribArr) : nil
                let r = try RollRenderer(
                    env: env,
                    req: req,
                    crops: cropsForBalance,
                    rollFrames: cropsForBalance,
                    slideFlare: slideFlare,
                    redDensityScale: redScale
                )
                renderer = r
                nlpNegMatrix = r.oem?.negMatrix
            }
        } else {
            renderer = nil
            if needsNlp && req.film != .slide {
                if let existing = existingRenderer, let negMat = existing.oem?.negMatrix {
                    nlpNegMatrix = negMat
                } else {
                    var eepromDecoded: Eeprom?
                    if let dir = env.eepromDir {
                        let bins = EepromLayout.loadDir(dir)
                        let dec = EepromLayout.decode(bins)
                        if dec.decodable { eepromDecoded = dec }
                    }
                    let rawNegMat: Matrix3x10?
                    if let negMat = eepromDecoded?.negMatrix {
                        rawNegMat = negMat
                    } else if req.engine == .psi24 {
                        rawNegMat = Colour.psi24NegMatrixDefault()
                    } else {
                        rawNegMat = nil
                    }
                    if let negMat = rawNegMat {
                        nlpNegMatrix = (req.film == .c41 && redScale > 1.0)
                            ? scaleNegMatrixRed(negMat, scale: redScale)
                            : negMat
                    } else {
                        nlpNegMatrix = nil
                    }
                }
            } else {
                nlpNegMatrix = nil
            }
        }
        let dxFilm: FilmInfo? = req.dxFilmOverride ?? {
            let prodTable = ProdTable.read(url: ProdTable.path(repoRoot: env.repoRoot))
            return req.rawURL.flatMap { FilmMetadata.codeForRaw($0).flatMap { prodTable.lookup(product: $0.0, generation: $0.1) } }
        }()

        // Optional interframe Dmin for linear DNG / NLP (zero-copy over mapped ribbon)
        var interframeDmin: [Double]? = (req.film == .slide) ? nil : req.dmin
        if req.formats.contains(.raw) || req.formats.contains(.nlp) {
            if req.film != .slide, let ifd = measureInterframeDmin(mapped: ribArr, frameRows: rowPairs) {
                interframeDmin = ifd
            }
        }

        let fmtDirs: [ExportFormat: String] = [
            .jpeg: "jpeg", .tiff: "tiff", .raw: "raw", .nlp: "nlp", .rawTiff: "raw_tiff", .planar: "planar"
        ]
        for (fmt, sub) in fmtDirs where req.formats.contains(fmt) {
            try FileManager.default.createDirectory(at: req.outDir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        if req.formats.contains(.raw) && req.film == .c41 {
            let dcpURL = req.outDir.appendingPathComponent("raw/Pakon_F135_NegativeLabPro.dcp")
            try Output.writePakonF135Dcp(url: dcpURL)
        }

        let total = req.frames.count
        let baseSeconds = req.baseCaptureDate.map { floor($0.timeIntervalSince1970) }
            ?? (floor(Date().timeIntervalSince1970) - Double(max(0, total - 1)))
        let baseDate = Date(timeIntervalSince1970: baseSeconds)
        let padWidth = max(2, String(total).count)
        var results = [FrameFiles?](repeating: nil, count: total)
        let wantContact = req.formats.contains(.contact)
        var contactThumbs = [(index: Int, image: CGImage, turnDeg: Int)?](repeating: nil, count: wantContact ? total : 0)
        let maxFramePx = req.frames.lazy
            .map { Int64(max(0, $0.r1 - $0.r0)) * Int64(max(0, $0.c1 - $0.c0)) }
            .max() ?? Int64(2250 * 1500)
        let thermalState = ProcessInfo.processInfo.thermalState
        let maxWorkers = exportWorkerLimit(
            processorCount: ProcessInfo.processInfo.activeProcessorCount,
            thermalState: thermalState,
            useICE: effectiveUseICE,
            physicalMemory: Int64(ProcessInfo.processInfo.physicalMemory),
            framePx: maxFramePx
        )
        let suppressNestedParallel = min(total, maxWorkers) > 1
        let sem = DispatchSemaphore(value: maxWorkers)
        let queueQoS: DispatchQoS = (thermalState == .serious || thermalState == .critical) ? .utility : .userInitiated
        let queue = DispatchQueue(label: "pakon.export", qos: queueQoS, attributes: .concurrent)
        let group = DispatchGroup()
        let lock = NSLock()
        var firstError: Error?
        var finished = 0

        for (i, crop) in req.frames.enumerated() {
            if cancel?.value == true {
                lock.lock()
                if firstError == nil { firstError = PakonImageError.cancelled }
                lock.unlock()
                break
            }
            sem.wait()
            group.enter()
            queue.async {
                defer {
                    sem.signal()
                    group.leave()
                }
                let runFrame: () throws -> Void = {
                    if cancel?.value == true { throw PakonImageError.cancelled }
                    let numStr = String(format: "frame_%0*d", padWidth, i + 1)
                    let frameDate = baseDate.addingTimeInterval(Double(i))

                    let expandedForDng: ImageU16?
                    let fullOpt: ImageU16?
                    if useBorderedDng {
                        let maxBorderPad = 24
                        let (br0, br1) = Self.clampedBorderRows(forIndex: i, in: req.frames, ribbonRows: ribbonRows, maxPad: maxBorderPad)
                        let (bc0, bc1) = Self.clampedBorderCols(for: crop, ribbonCols: ribbonCols, maxPad: maxBorderPad)
                        let borderCrop = FrameCrop(
                            r0: br0,
                            c0: bc0,
                            r1: br1,
                            c1: bc1,
                            orient: crop.orient,
                            adj: crop.adj
                        )
                        let expanded = try extractCleanedCrop(
                            ribbonArr: ribArr,
                            irArr: irArr,
                            irNoise: irNoise,
                            dpi: dpi,
                            crop: borderCrop,
                            useICE: effectiveUseICE,
                            preferGPU: env.preferGPU
                        )
                        if needsFullCrop {
                            let rowStart = max(0, crop.r0 - borderCrop.r0)
                            let rowEnd = min(expanded.rows, crop.r1 - borderCrop.r0)
                            let colStart = max(0, crop.c0 - borderCrop.c0)
                            let colEnd = min(expanded.cols, crop.c1 - borderCrop.c0)
                            fullOpt = expanded.slice(yRange: rowStart..<rowEnd, xRange: colStart..<colEnd)
                        } else {
                            fullOpt = nil
                        }
                        let realPadR0 = max(0, crop.r0 - br0)
                        let realPadR1 = max(0, br1 - crop.r1)
                        let realPadC0 = max(0, crop.c0 - bc0)
                        let realPadC1 = max(0, bc1 - crop.c1)
                        let fakePadC0 = max(0, maxBorderPad - realPadC0)
                        let fakePadC1 = max(0, maxBorderPad - realPadC1)
                        if fakePadC0 > 0 || fakePadC1 > 0 {
                            let seed = UInt64(i &+ 1) &* 0x9E3779B97F4A7C15 ^ UInt64(crop.r0 &* 31 &+ crop.c0)
                            expandedForDng = Self.padBorderColsWithTexture(
                                expanded,
                                padC0: fakePadC0,
                                padC1: fakePadC1,
                                realPadR0: realPadR0,
                                realPadR1: realPadR1,
                                filmBase: interframeDmin,
                                seed: seed
                            )
                        } else {
                            expandedForDng = expanded
                        }
                    } else {
                        expandedForDng = nil
                        if needsFullCrop {
                            if effectiveUseICE, let cached = previewer?.cachedCleanedCrop(index: i, crop: crop) {
                                fullOpt = cached
                            } else {
                                fullOpt = try extractCleanedCrop(
                                    ribbonArr: ribArr,
                                    irArr: irArr,
                                    irNoise: irNoise,
                                    dpi: dpi,
                                    crop: crop,
                                    useICE: effectiveUseICE,
                                    preferGPU: env.preferGPU
                                )
                            }
                        } else {
                            fullOpt = nil
                        }
                    }

                    var jpegURL: URL?
                    var tiffURL: URL?
                    var contactThumb: CGImage?
                    if needsRendered, let r = renderer, let full = fullOpt {
                        let (pos16, u8) = try r.render(frameIndex: i, part: full, adj: crop.adj, film: req.film, needU8: needsU8)

                        if needsU8 {
                            let turnedU8 = crop.orient.applyU8(u8, baseK: req.baseK)
                            if req.formats.contains(.jpeg) {
                                let url = req.outDir.appendingPathComponent("jpeg/\(numStr).jpg")
                                try Output.writeJpeg(url: url, img: turnedU8, quality: req.jpegQuality, film: dxFilm, captureDate: frameDate)
                                jpegURL = url
                            }
                            if wantContact {
                                contactThumb = Output.contactThumbnailCGImage(fromRGB8: turnedU8, maxPx: 480)
                            }
                        }

                        if needsTiff {
                            let turned16: Picture16
                            switch pos16 {
                            case .rgb(let im): turned16 = .rgb(crop.orient.apply(im, baseK: req.baseK))
                            case .grey(let p): turned16 = .grey(crop.orient.applyPlane(p, baseK: req.baseK))
                            }
                            let url = req.outDir.appendingPathComponent("tiff/\(numStr).tif")
                            try Output.writeTiff16(url: url, pic: turned16, film: dxFilm, captureDate: frameDate)
                            tiffURL = url
                        }
                    }

                    let rawSharp = req.sharpenRawExports ? (crop.adj?.sharpAmount ?? 0) : 0
                    let turnedRawOpt: ImageU16? = (needsTurnedRaw ? fullOpt.map {
                        let oriented = crop.orient.apply($0, baseK: req.baseK)
                        return rawSharp > 0 ? Colour.unsharpRawLinear(oriented, amount: rawSharp) : oriented
                    } : nil)

                    var rawOutURL: URL?
                    if needsRaw {
                        let dngSource: ImageU16
                        if let expanded = expandedForDng {
                            let oriented = crop.orient.apply(expanded, baseK: req.baseK)
                            dngSource = rawSharp > 0 ? Colour.unsharpRawLinear(oriented, amount: rawSharp) : oriented
                        } else if let turnedRaw = turnedRawOpt {
                            dngSource = turnedRaw
                        } else {
                            let fallbackRaw: ImageU16
                            if effectiveUseICE, let cached = previewer?.cachedCleanedCrop(index: i, crop: crop) {
                                fallbackRaw = cached
                            } else {
                                fallbackRaw = try extractCleanedCrop(ribbonArr: ribArr, irArr: irArr, irNoise: irNoise, dpi: dpi, crop: crop, useICE: effectiveUseICE, preferGPU: env.preferGPU)
                            }
                            let oriented = crop.orient.apply(fallbackRaw, baseK: req.baseK)
                            dngSource = rawSharp > 0 ? Colour.unsharpRawLinear(oriented, amount: rawSharp) : oriented
                        }
                        let url = req.outDir.appendingPathComponent("raw/\(numStr).dng")
                        try Output.writeLinearDng(url: url, raw: dngSource, base: interframeDmin, c41: req.film == .c41, redScale: redScale, film: dxFilm, captureDate: frameDate)
                        rawOutURL = url
                    }

                    var nlpURL: URL?
                    if needsNlp, let turnedRaw = turnedRawOpt {
                        let url = req.outDir.appendingPathComponent("nlp/\(numStr).tif")
                        try Output.writeNlpTiff16(url: url, raw: turnedRaw, negmat: nlpNegMatrix, base: interframeDmin, film: dxFilm, captureDate: frameDate)
                        nlpURL = url
                    }

                    var rawTiffURL: URL?
                    if needsRawTiff, let turnedRaw = turnedRawOpt {
                        let url = req.outDir.appendingPathComponent("raw_tiff/\(numStr).tif")
                        try Output.writeTiff16Raw(url: url, pic: .rgb(turnedRaw), film: dxFilm, captureDate: frameDate)
                        rawTiffURL = url
                    }

                    var planarURL: URL?
                    if needsPlanar, let turnedRaw = turnedRawOpt {
                        let url = req.outDir.appendingPathComponent("planar/\(numStr).raw")
                        try Output.writePlanarRaw(url: url, rgb: turnedRaw, captureDate: frameDate)
                        planarURL = url
                    }

                    let ff = FrameFiles(
                        index: i + 1,
                        jpegURL: jpegURL,
                        previewURL: nil,
                        thumbURL: nil,
                        tiffURL: tiffURL,
                        rawURL: rawOutURL,
                        nlpURL: nlpURL,
                        rawTiffURL: rawTiffURL,
                        planarURL: planarURL,
                        turnDeg: Int(crop.orient.sheetTurn)
                    )
                    lock.lock()
                    results[i] = ff
                    if wantContact, let thumb = contactThumb {
                        contactThumbs[i] = (index: i + 1, image: thumb, turnDeg: Int(crop.orient.sheetTurn))
                    }
                    finished += 1
                    let doneCount = finished
                    let frac = 0.1 + 0.85 * Double(doneCount) / Double(max(1, total))
                    lock.unlock()
                    progress?("Exported \(doneCount)/\(total)", frac)
                }
                do {
                    try autoreleasepool {
                        if suppressNestedParallel {
                            try ParallelContext.withOuterParallelism(runFrame)
                        } else {
                            try runFrame()
                        }
                    }
                } catch {
                    lock.lock()
                    if firstError == nil { firstError = error }
                    lock.unlock()
                }
            }
        }

        group.wait()
        if let err = firstError { throw err }

        let outFrames = results.compactMap { $0 }
        if wantContact {
            if cancel?.value == true { throw PakonImageError.cancelled }
            let csURL = req.outDir.appendingPathComponent("contact_sheet.jpg")
            let thumbs = contactThumbs.compactMap { $0 }
            _ = try Output.writeContactSheet(url: csURL, thumbnails: thumbs, header: req.contactHeader)
        }
        progress?("Done", 1.0)
        return outFrames
    }
}

extension Array {
    subscript(safe idx: Int) -> Element? {
        indices.contains(idx) ? self[idx] : nil
    }
}
