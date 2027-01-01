import Foundation
import CoreGraphics
import PakonProto
import PakonSidecar



public final class RollPreviewer: RollPreviewing, @unchecked Sendable {
    public static let smallPreviewMaxPx = 640
    public static let previewMaxPx = 16384

    public var hasIR: Bool { irRibbonURL != nil }

    private let meta: RollMeta
    private let film: FilmKind
    private let ribbonURL: URL
    private let mappedRibbon: NpyArray?
    private let irRibbonURL: URL?
    private let irNoise: [Float]
    private let baseK: Int
    private let dpi: UInt32
    private let renderer: RollRenderer
    private struct BigCacheKey: Hashable {
        let index: Int
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
        let colourLocked: Bool
    }

    private struct IceCacheKey: Hashable {
        let index: Int
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
    }

    private struct PostNraKey: Hashable {
        let index: Int
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
        let useNra: Bool
        let isBig: Bool
        let useICE: Bool
    }

    private struct PostPfdKey: Hashable {
        let index: Int
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
        let useNra: Bool
        let isBig: Bool
        let useICE: Bool
        let colourLocked: Bool
    }

    private struct Psi24FieldKey: Hashable {
        let index: Int
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
        let isBig: Bool
        let useICE: Bool
        let colourLocked: Bool
    }

    private struct UnorientedCacheKey: Hashable {
        let index: Int
        let size: String
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
        let orient: Orient?
        let adj: Adjust?
        let colourLocked: Bool
        let icePreview: Bool
        let filmISO: UInt32?
        let printLut: PrintLutKind
        let frontierSettings: FrontierRollSettings?
    }

    private let lock = NSLock()
    private let bigCache = ByteLruCache<BigCacheKey, (ImageU16, [Float]?)>(maxBytes: 128 * 1024 * 1024)
    private let postNraCache = ByteLruCache<PostNraKey, (base: [UInt16], rows: Int, cols: Int)>(maxBytes: 128 * 1024 * 1024)
    private let postPfdCache = ByteLruCache<PostPfdKey, (rpd: [Float], rows: Int, cols: Int)>(maxBytes: 192 * 1024 * 1024)
    private let psi24FieldCache = ByteLruCache<Psi24FieldKey, [Float]>(maxBytes: 96 * 1024 * 1024)
    private let unorientedCache = ByteLruCache<UnorientedCacheKey, ImageU8>(maxBytes: 96 * 1024 * 1024)
    private let iceCropCache = ByteLruCache<IceCacheKey, ImageU16>(maxBytes: 128 * 1024 * 1024)
    private var mappedIrRibbon: NpyArray?
    private var smallParts: [ImageU16] = []
    private let smallBoxes: [(Int, Int, Int, Int)]

    internal var cachedRenderer: RollRenderer { renderer }

    internal func cachedCleanedCrop(index i: Int, crop: FrameCrop) -> ImageU16? {
        let key = IceCacheKey(
            index: i,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1
        )
        lock.lock()
        defer { lock.unlock() }
        return iceCropCache.get(key)
    }

    init(
        meta: RollMeta,
        film: FilmKind,
        ribbonURL: URL,
        mappedRibbon: NpyArray?,
        irRibbonURL: URL?,
        irNoise: [Float],
        baseK: Int,
        dpi: UInt32,
        renderer: RollRenderer,
        smallParts: [ImageU16],
        smallBoxes: [(Int, Int, Int, Int)]
    ) {
        self.meta = meta
        self.film = film
        self.ribbonURL = ribbonURL
        self.mappedRibbon = mappedRibbon
        self.irRibbonURL = irRibbonURL
        self.irNoise = irNoise
        self.baseK = baseK
        self.dpi = dpi
        self.renderer = renderer
        self.smallParts = smallParts
        self.smallBoxes = smallBoxes
    }

    public func setColourLock(_ on: Bool) {
        renderer.setColourLock(on)
    }

    public func setFilmISO(_ iso: UInt32?) {
        renderer.setFilmISO(iso)
    }

    public func setPrintLut(_ lut: PrintLutKind) {
        renderer.setPrintLut(lut)
    }

    public func setFrontierSettings(_ settings: FrontierRollSettings) {
        renderer.setFrontierSettings(settings)
    }

    public func releaseKept() {
        renderer.releaseKept()
    }

    public func frameSbaColorDeltaRPD(index: Int) -> SIMD3<Float>? {
        renderer.sbaColorDelta(frameIndex: index)
    }

    public func frameJpeg(index i: Int, size: String, crop: FrameCrop, original: Bool = false, icePreview: Bool = false) throws -> Data {
        let imgU8 = try frameImageU8(index: i, size: size, crop: crop, original: original, icePreview: icePreview)
        return try Output.jpegBytes(img: imgU8, quality: 88, film: nil)
    }

    public func frameCGImage(index i: Int, size: String, crop: FrameCrop, original: Bool = false, icePreview: Bool = false) throws -> CGImage? {
        let imgU8 = try frameImageU8(index: i, size: size, crop: crop, original: original, icePreview: icePreview)
        return Output.cgImage(fromRGB8: imgU8)
    }

    private static func frontierPartHash(isBig: Bool, effectiveICE: Bool, crop: FrameCrop) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        @inline(__always) func mix(_ v: UInt64) {
            var x = v
            for _ in 0..<8 {
                h ^= (x & 0xff)
                h &*= 1099511628211
                x >>= 8
            }
        }
        mix(isBig ? 1 : 0)
        mix(effectiveICE ? 1 : 0)
        mix(UInt64(bitPattern: Int64(crop.r0)))
        mix(UInt64(bitPattern: Int64(crop.c0)))
        mix(UInt64(bitPattern: Int64(crop.c1)))
        mix(UInt64(bitPattern: Int64(crop.r1)))
        mix(UInt64(bitPattern: Int64(crop.orient.rotate)))
        mix(crop.orient.flipH ? 1 : 0)
        mix(crop.orient.flipV ? 1 : 0)
        return h
    }

    public func frameImageU8(index i: Int, size: String, crop: FrameCrop, original: Bool = false, icePreview: Bool = false) throws -> ImageU8 {
        let isBig = (size == "big" || size == "full")
        let effectiveICE = icePreview && meta.ir && irRibbonURL != nil && film != .bw
        let preOriented = renderer.usesPreOrientedInput
        let colourLocked = renderer.isColourLocked()
        let filmISO = preOriented ? nil : renderer.currentFilmISO()
        let printLut: PrintLutKind = preOriented ? .kodak : renderer.currentPrintLut()
        let frontierSettings: FrontierRollSettings? = preOriented ? renderer.currentFrontierSettings() : nil
        let cleanedAdj = original ? nil : crop.adj?.cleaned
        let rollIdx = preOriented ? (crop.rollFrameIndex ?? i) : i
        let u8Key = UnorientedCacheKey(
            index: rollIdx,
            size: isBig ? "big" : size,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            orient: preOriented ? crop.orient : nil,
            adj: cleanedAdj,
            colourLocked: colourLocked,
            icePreview: effectiveICE,
            filmISO: cleanedAdj == nil ? nil : filmISO,
            printLut: printLut,
            frontierSettings: frontierSettings
        )
        lock.lock()
        if let cached = unorientedCache.get(u8Key) {
            lock.unlock()
            return preOriented ? cached : crop.orient.applyU8(cached, baseK: baseK)
        }
        lock.unlock()

        let unoriented: ImageU8
        if preOriented {
            let part: ImageU16
            if effectiveICE {
                let fullCleaned = try loadCleanedFullCrop(index: i, crop: crop)
                part = isBig ? fullCleaned : Self.shrinkImageU16(fullCleaned, maxPx: Self.smallPreviewMaxPx)
            } else if isBig {
                part = try loadBigPart(index: i, crop: crop).0
            } else {
                part = try loadSmallPart(index: i, crop: crop)
            }
            let orientedPart = crop.orient.apply(part, baseK: baseK)
            let partHash = Self.frontierPartHash(isBig: isBig, effectiveICE: effectiveICE, crop: crop)
            let (_, rendered) = try renderer.renderFrontier(
                rollFrameIndex: rollIdx,
                orientedPart: orientedPart,
                adj: cleanedAdj,
                needU8: true,
                isPreview: true,
                partHash: partHash,
                frontierSettings: frontierSettings
            )
            unoriented = rendered
        } else if renderer.usesPostPfdFastPath {
            let pfdEntry = try loadPostPfdEntry(
                index: i,
                crop: crop,
                isBig: isBig,
                effectiveICE: effectiveICE,
                colourLocked: colourLocked
            )
            let (_, rendered) = try renderer.renderFromPostPfdBase(
                postPfd: pfdEntry.rpd,
                rows: pfdEntry.rows,
                cols: pfdEntry.cols,
                adj: cleanedAdj,
                film: film,
                filmISO: .explicit(filmISO),
                printLut: .explicit(printLut)
            )
            unoriented = rendered
        } else if effectiveICE {
            let fullCleaned = try loadCleanedFullCrop(index: i, crop: crop)
            let part = isBig ? fullCleaned : Self.shrinkImageU16(fullCleaned, maxPx: Self.smallPreviewMaxPx)
            let decisions: HqParams?
            if isBig, renderer.engine == .psi24 && !renderer.grey {
                let fieldKey = Psi24FieldKey(
                    index: i,
                    r0: crop.r0,
                    c0: crop.c0,
                    r1: crop.r1,
                    c1: crop.c1,
                    isBig: isBig,
                    useICE: true,
                    colourLocked: colourLocked
                )
                lock.lock()
                let cachedField = psi24FieldCache.get(fieldKey)
                lock.unlock()
                let bf: [Float]?
                if let hit = cachedField {
                    bf = hit
                } else {
                    let computed = renderer.field(frameIndex: i, part: part, adj: nil)
                    if let computed {
                        lock.lock()
                        psi24FieldCache.put(fieldKey, computed, cost: computed.count * MemoryLayout<Float>.stride)
                        lock.unlock()
                    }
                    bf = computed
                }
                decisions = bf.flatMap { renderer.decisionsFrom(baseField: $0, width: part.cols, height: part.rows, adj: cleanedAdj) }
            } else {
                decisions = nil
            }
            let (_, rendered) = try renderer.render(frameIndex: i, part: part, adj: cleanedAdj, decisions: decisions, film: film, filmISO: .explicit(filmISO), printLut: .explicit(printLut))
            unoriented = rendered
        } else if isBig {
            let (fullPart, origBase) = try loadBigPart(index: i, crop: crop)
            let decisions: HqParams?
            if let bf = origBase, renderer.engine == .psi24 && !renderer.grey {
                decisions = renderer.decisionsFrom(baseField: bf, width: fullPart.cols, height: fullPart.rows, adj: cleanedAdj)
            } else {
                decisions = nil
            }
            let (_, rendered) = try renderer.render(frameIndex: i, part: fullPart, adj: cleanedAdj, decisions: decisions, film: film, filmISO: .explicit(filmISO), printLut: .explicit(printLut))
            unoriented = rendered
        } else {
            let part = try loadSmallPart(index: i, crop: crop)
            let (_, rendered) = try renderer.render(frameIndex: i, part: part, adj: cleanedAdj, decisions: nil, film: film, filmISO: .explicit(filmISO), printLut: .explicit(printLut))
            unoriented = rendered
        }

        lock.lock()
        unorientedCache.put(u8Key, unoriented, cost: unoriented.data.count)
        lock.unlock()
        return preOriented ? unoriented : crop.orient.applyU8(unoriented, baseK: baseK)
    }

    public func renderFullResForLoupe(index i: Int, crop: FrameCrop, icePreview: Bool = false) throws -> ImageU8 {
        try frameImageU8(index: i, size: "big", crop: crop, original: false, icePreview: icePreview)
    }

    private func loadPostPfdEntry(
        index i: Int,
        crop: FrameCrop,
        isBig: Bool,
        effectiveICE: Bool,
        colourLocked: Bool
    ) throws -> (rpd: [Float], rows: Int, cols: Int) {
        let pfdKey = PostPfdKey(
            index: i,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            useNra: renderer.nra != nil,
            isBig: isBig,
            useICE: effectiveICE,
            colourLocked: colourLocked
        )
        lock.lock()
        let cachedPfd = postPfdCache.get(pfdKey)
        lock.unlock()
        if let hit = cachedPfd {
            return hit
        }

        let pfdEntry: (rpd: [Float], rows: Int, cols: Int)
        if renderer.nra != nil {
            let postKey = PostNraKey(
                index: i,
                r0: crop.r0,
                c0: crop.c0,
                r1: crop.r1,
                c1: crop.c1,
                useNra: true,
                isBig: isBig,
                useICE: effectiveICE
            )
            lock.lock()
            let cachedBase = postNraCache.get(postKey)
            lock.unlock()

            let entry: (base: [UInt16], rows: Int, cols: Int)
            if let hit = cachedBase {
                entry = hit
            } else {
                let part: ImageU16
                if effectiveICE {
                    let fullCleaned = try loadCleanedFullCrop(index: i, crop: crop)
                    part = isBig ? fullCleaned : Self.shrinkImageU16(fullCleaned, maxPx: Self.smallPreviewMaxPx)
                } else {
                    part = isBig ? try loadBigPart(index: i, crop: crop).0 : try loadSmallPart(index: i, crop: crop)
                }
                let oem = renderer.oem!
                let base = Colour.computePostNraBase(
                    rgb: part,
                    matrix: oem.negMatrix,
                    lut: oem.lut,
                    nra: renderer.nra,
                    preferGPU: renderer.preferGPU
                )
                entry = (base: base, rows: part.rows, cols: part.cols)
                let cost = entry.base.count * MemoryLayout<UInt16>.stride
                lock.lock()
                postNraCache.put(postKey, entry, cost: cost)
                lock.unlock()
            }
            let rpd = renderer.computePostPfdBase(
                frameIndex: i,
                base: entry.base,
                rows: entry.rows,
                cols: entry.cols
            )
            pfdEntry = (rpd: rpd, rows: entry.rows, cols: entry.cols)
        } else {
            let part: ImageU16
            if effectiveICE {
                let fullCleaned = try loadCleanedFullCrop(index: i, crop: crop)
                part = isBig ? fullCleaned : Self.shrinkImageU16(fullCleaned, maxPx: Self.smallPreviewMaxPx)
            } else {
                part = isBig ? try loadBigPart(index: i, crop: crop).0 : try loadSmallPart(index: i, crop: crop)
            }
            let rpd = renderer.computePostPfdBase(frameIndex: i, rgb: part)
            pfdEntry = (rpd: rpd, rows: part.rows, cols: part.cols)
        }
        let pfdCost = pfdEntry.rpd.count * MemoryLayout<Float>.stride
        lock.lock()
        postPfdCache.put(pfdKey, pfdEntry, cost: pfdCost)
        lock.unlock()
        return pfdEntry
    }

    public func framePostPfdRpd(index i: Int, size: String, crop: FrameCrop, icePreview: Bool) -> ImageF32? {
        guard renderer.usesPostPfdFastPath else {
            return nil
        }
        let isBig = (size == "big" || size == "full")
        let effectiveICE = icePreview && meta.ir && irRibbonURL != nil && film != .bw
        let colourLocked = renderer.isColourLocked()
        let entry = try? loadPostPfdEntry(
            index: i,
            crop: crop,
            isBig: isBig,
            effectiveICE: effectiveICE,
            colourLocked: colourLocked
        )
        guard let pfdEntry = entry,
              pfdEntry.rows > 0,
              pfdEntry.cols > 0,
              pfdEntry.rpd.count == pfdEntry.rows * pfdEntry.cols * 3 else {
            return nil
        }
        let f32 = ImageF32(rows: pfdEntry.rows, cols: pfdEntry.cols, channels: 3, data: pfdEntry.rpd)
        return crop.orient.applyF32(f32, baseK: baseK)
    }

    private func getIrRibbon() throws -> NpyArray? {
        guard let url = irRibbonURL else { return nil }
        lock.lock()
        if let cached = mappedIrRibbon {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let mapped = try Npy.mapRead(url)
        lock.lock()
        if mappedIrRibbon == nil { mappedIrRibbon = mapped }
        let res = mappedIrRibbon
        lock.unlock()
        return res
    }

    private func loadCleanedFullCrop(index i: Int, crop: FrameCrop) throws -> ImageU16 {
        let key = IceCacheKey(
            index: i,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1
        )
        lock.lock()
        if let cached = iceCropCache.get(key) {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let rib = try mappedRibbon ?? Npy.mapRead(ribbonURL)
        let irArr = try getIrRibbon()
        let part = try rib.readCropU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1)
        let cleaned: ImageU16
        if let irArr = irArr {
            let irPart = try irArr.readCropPlaneU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1)
            let xc0 = max(0, crop.c0)
            let nLo = min(xc0, irNoise.count)
            let nHi = min(irNoise.count, xc0 + irPart.cols)
            let noiseSlice = Array(irNoise[nLo..<nHi])
            cleaned = ICE.cleanFrame(
                raw: part,
                ir: irPart,
                irNoise: noiseSlice,
                dpi: dpi,
                preferGPU: renderer.preferGPU,
                needMask: false,
                isSlide: film == .slide
            ).0
        } else {
            cleaned = part
        }
        let iceCost = cleaned.data.count * MemoryLayout<UInt16>.stride
        lock.lock()
        iceCropCache.put(key, cleaned, cost: iceCost)
        lock.unlock()
        return cleaned
    }

    private static func shrinkImageU16(_ img: ImageU16, maxPx: Int) -> ImageU16 {
        let chH = img.rows, chW = img.cols, ch = img.channels
        guard chH > 0, chW > 0, ch > 0 else { return img }
        let targetMax = max(1, maxPx)
        let f = max(1, (max(chH, chW) + targetMax - 1) / targetMax)
        if f <= 1 { return img }
        let oh = max(1, chH / f)
        let ow = max(1, chW / f)
        let fy = min(f, chH)
        let fx = min(f, chW)
        let area = UInt64(fy) * UInt64(fx)
        let halfArea = area / 2
        var out = ImageU16(uninitializedRows: oh, cols: ow, channels: ch)
        let accCount = ow * ch
        var acc = [UInt64](repeating: 0, count: accCount)
        let rowStride = chW * ch
        img.data.withUnsafeBufferPointer { srcBuf in
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                acc.withUnsafeMutableBufferPointer { accBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress, let accPtr = accBuf.baseAddress else { return }
                    for oy in 0..<oh {
                        memset(accPtr, 0, accCount * MemoryLayout<UInt64>.stride)
                        let sy0 = oy * f
                        for dy in 0..<fy {
                            let rowPtr = src.advanced(by: (sy0 + dy) * rowStride)
                            for ox in 0..<ow {
                                let blkPtr = rowPtr.advanced(by: ox * f * ch)
                                let ap = ox * ch
                                for dx in 0..<fx {
                                    let sp = dx * ch
                                    for k in 0..<ch {
                                        accPtr[ap + k] &+= UInt64(blkPtr[sp + k])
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

    private func loadSmallPart(index i: Int, crop: FrameCrop) throws -> ImageU16 {
        let sameBox = smallBoxes[safe: i].map {
            $0.0 == crop.r0 && $0.1 == crop.c0 && $0.2 == crop.r1 && $0.3 == crop.c1
        } ?? false
        if sameBox, i < smallParts.count {
            return smallParts[i]
        }
        let rib = try mappedRibbon ?? Npy.mapRead(ribbonURL)
        return try rib.shrinkCropU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1, maxPx: Self.smallPreviewMaxPx)
    }

    private func loadBigPart(index i: Int, crop: FrameCrop) throws -> (ImageU16, [Float]?) {
        let key = BigCacheKey(
            index: i,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            colourLocked: renderer.isColourLocked()
        )
        lock.lock()
        if let cached = bigCache.get(key) {
            lock.unlock()
            return (cached.0, cached.1)
        }
        lock.unlock()

        // Interactive previews skip dust removal (ICE runs at full resolution during export).
        let rib = try mappedRibbon ?? Npy.mapRead(ribbonURL)
        let resized = try rib.readCropU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1)
        let baseF = (renderer.engine == .psi24 && !renderer.grey) ? renderer.field(frameIndex: i, part: resized, adj: nil) : nil
        let bigCost = resized.data.count * MemoryLayout<UInt16>.stride + (baseF?.count ?? 0) * MemoryLayout<Float>.stride
        lock.lock()
        bigCache.put(key, (resized, baseF), cost: bigCost)
        lock.unlock()
        return (resized, baseF)
    }
}

