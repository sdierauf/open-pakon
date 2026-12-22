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

    private struct UnorientedCacheKey: Hashable {
        let index: Int
        let size: String
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
        let adj: Adjust?
        let colourLocked: Bool
        let original: Bool
        let icePreview: Bool
    }

    private let lock = NSLock()
    private let bigCache = LruCache<BigCacheKey, (ImageU16, [Float]?)>(capacity: 4)
    private let postNraCache = LruCache<PostNraKey, (base: [UInt16], rows: Int, cols: Int)>(capacity: 8)
    private let unorientedCache = LruCache<UnorientedCacheKey, ImageU8>(capacity: 6)
    private let iceCropCache = LruCache<IceCacheKey, ImageU16>(capacity: 6)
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

    public func frameJpeg(index i: Int, size: String, crop: FrameCrop, original: Bool = false, icePreview: Bool = false) throws -> Data {
        let imgU8 = try frameImageU8(index: i, size: size, crop: crop, original: original, icePreview: icePreview)
        return try Output.jpegBytes(img: imgU8, quality: 88, film: nil)
    }

    public func frameCGImage(index i: Int, size: String, crop: FrameCrop, original: Bool = false, icePreview: Bool = false) throws -> CGImage? {
        let imgU8 = try frameImageU8(index: i, size: size, crop: crop, original: original, icePreview: icePreview)
        return Output.cgImage(fromRGB8: imgU8)
    }

    public func frameImageU8(index i: Int, size: String, crop: FrameCrop, original: Bool = false, icePreview: Bool = false) throws -> ImageU8 {
        let isBig = (size == "big" || size == "full")
        let effectiveICE = !original && icePreview && meta.ir && irRibbonURL != nil
        let colourLocked = renderer.isColourLocked()
        let cleanedAdj = original ? nil : crop.adj?.cleaned
        let u8Key = UnorientedCacheKey(
            index: i,
            size: isBig ? "big" : size,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            adj: cleanedAdj,
            colourLocked: original ? false : colourLocked,
            original: original,
            icePreview: effectiveICE
        )
        lock.lock()
        if let cached = unorientedCache.get(u8Key) {
            lock.unlock()
            return crop.orient.applyU8(cached, baseK: baseK)
        }
        lock.unlock()

        let unoriented: ImageU8
        if original {
            let part = isBig ? try loadBigPart(index: i, crop: crop).0 : try loadSmallPart(index: i, crop: crop)
            unoriented = Output.toU8(.rgb(part))
        } else if renderer.oem != nil && renderer.engine != .psi24 && film != .slide {
            let postKey = PostNraKey(
                index: i,
                r0: crop.r0,
                c0: crop.c0,
                r1: crop.r1,
                c1: crop.c1,
                useNra: renderer.nra != nil,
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
                lock.lock()
                postNraCache.put(postKey, entry)
                lock.unlock()
            }
            let (_, rendered) = try renderer.renderFromPostNraBase(
                frameIndex: i,
                base: entry.base,
                rows: entry.rows,
                cols: entry.cols,
                adj: cleanedAdj,
                film: film
            )
            unoriented = rendered
        } else if effectiveICE {
            let fullCleaned = try loadCleanedFullCrop(index: i, crop: crop)
            let part = isBig ? fullCleaned : Self.shrinkImageU16(fullCleaned, maxPx: Self.smallPreviewMaxPx)
            let decisions: HqParams?
            if isBig, renderer.engine == .psi24 && !renderer.grey,
               let bf = renderer.field(frameIndex: i, part: part, adj: nil) {
                decisions = renderer.decisionsFrom(baseField: bf, width: part.cols, height: part.rows, adj: cleanedAdj)
            } else {
                decisions = nil
            }
            let (_, rendered) = try renderer.render(frameIndex: i, part: part, adj: cleanedAdj, decisions: decisions, film: film)
            unoriented = rendered
        } else if isBig {
            let (fullPart, origBase) = try loadBigPart(index: i, crop: crop)
            let decisions: HqParams?
            if let bf = origBase, renderer.engine == .psi24 && !renderer.grey {
                decisions = renderer.decisionsFrom(baseField: bf, width: fullPart.cols, height: fullPart.rows, adj: cleanedAdj)
            } else {
                decisions = nil
            }
            let (_, rendered) = try renderer.render(frameIndex: i, part: fullPart, adj: cleanedAdj, decisions: decisions, film: film)
            unoriented = rendered
        } else {
            let part = try loadSmallPart(index: i, crop: crop)
            let (_, rendered) = try renderer.render(frameIndex: i, part: part, adj: cleanedAdj, decisions: nil, film: film)
            unoriented = rendered
        }

        lock.lock()
        unorientedCache.put(u8Key, unoriented)
        lock.unlock()
        return crop.orient.applyU8(unoriented, baseK: baseK)
    }

    public func renderFullResForLoupe(index i: Int, crop: FrameCrop, icePreview: Bool = false) throws -> ImageU8 {
        try frameImageU8(index: i, size: "big", crop: crop, original: false, icePreview: icePreview)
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
        let cleaned = try RollEngine.extractCleanedCrop(
            ribbonArr: rib,
            irArr: irArr,
            irNoise: irNoise,
            dpi: dpi,
            crop: crop,
            useICE: true,
            preferGPU: renderer.preferGPU
        )
        lock.lock()
        iceCropCache.put(key, cleaned)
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
        lock.lock()
        bigCache.put(key, (resized, baseF))
        lock.unlock()
        return (resized, baseF)
    }
}

