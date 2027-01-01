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

    private enum EngineCacheVariant: Hashable {
        case preOriented(orient: Orient, frontierSettings: FrontierRollSettings)
        case standard(colourLocked: Bool, filmISO: UInt32?, printLut: PrintLutKind)
    }

    private struct UnorientedCacheKey: Hashable {
        let index: Int
        let size: String
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
        let adj: Adjust?
        let icePreview: Bool
        let variant: EngineCacheVariant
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
        let cleanedAdj = original ? nil : crop.adj?.cleaned
        let preOriented = renderer.usesPreOrientedInput
        let rollIdx = preOriented ? (crop.rollFrameIndex ?? i) : i

        let snap = renderer.snapshotSettings()
        let variant: EngineCacheVariant = if preOriented {
            .preOriented(orient: crop.orient, frontierSettings: snap.frontierSettings)
        } else {
            .standard(
                colourLocked: snap.colourLocked,
                filmISO: cleanedAdj == nil ? nil : snap.filmISO,
                printLut: snap.printLut
            )
        }

        let u8Key = UnorientedCacheKey(
            index: rollIdx,
            size: isBig ? "big" : size,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            adj: cleanedAdj,
            icePreview: effectiveICE,
            variant: variant
        )
        lock.lock()
        if let cached = unorientedCache.get(u8Key) {
            lock.unlock()
            return preOriented ? cached : crop.orient.applyU8(cached, baseK: baseK)
        }
        lock.unlock()

        let unoriented: ImageU8
        switch variant {
        case .preOriented(_, let frontierSettings):
            let part = try loadRawOrCleanedPart(
                index: i,
                crop: crop,
                isBig: isBig,
                effectiveICE: effectiveICE,
                colourLocked: snap.colourLocked
            )
            let orientedPart = crop.orient.apply(part, baseK: baseK)
            let partHash = Self.frontierPartHash(isBig: isBig, effectiveICE: effectiveICE, crop: crop)
            let (_, rendered) = try renderer.render(
                frameIndex: rollIdx,
                part: orientedPart,
                adj: cleanedAdj,
                film: film,
                needU8: true,
                isPreview: true,
                partHash: partHash,
                filmISO: .explicit(snap.filmISO),
                printLut: .explicit(snap.printLut),
                colourLocked: .explicit(snap.colourLocked),
                frontierSettings: frontierSettings
            )
            unoriented = rendered

        case .standard(let colourLocked, let filmISO, let printLut):
            if renderer.usesPostPfdFastPath {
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
                    printLut: .explicit(printLut),
                    colourLocked: .explicit(colourLocked)
                )
                unoriented = rendered
            } else {
                let (part, decisions) = try loadStandardPartAndDecisions(
                    index: i,
                    crop: crop,
                    isBig: isBig,
                    effectiveICE: effectiveICE,
                    colourLocked: colourLocked,
                    cleanedAdj: cleanedAdj
                )
                let (_, rendered) = try renderer.render(
                    frameIndex: i,
                    part: part,
                    adj: cleanedAdj,
                    decisions: decisions,
                    film: film,
                    isPreview: true,
                    filmISO: .explicit(filmISO),
                    printLut: .explicit(printLut),
                    colourLocked: .explicit(colourLocked),
                    frontierSettings: snap.frontierSettings
                )
                unoriented = rendered
            }
        }

        lock.lock()
        unorientedCache.put(u8Key, unoriented, cost: unoriented.data.count)
        lock.unlock()
        return preOriented ? unoriented : crop.orient.applyU8(unoriented, baseK: baseK)
    }

    public func renderFullResForLoupe(index i: Int, crop: FrameCrop, icePreview: Bool = false) throws -> ImageU8 {
        try frameImageU8(index: i, size: "big", crop: crop, original: false, icePreview: icePreview)
    }

    private func loadRawOrCleanedPart(
        index i: Int,
        crop: FrameCrop,
        isBig: Bool,
        effectiveICE: Bool,
        colourLocked: Bool
    ) throws -> ImageU16 {
        if effectiveICE {
            let fullCleaned = try loadCleanedFullCrop(index: i, crop: crop)
            return isBig ? fullCleaned : fullCleaned.shrinkBoxAvg(maxPx: Self.smallPreviewMaxPx)
        }
        return isBig ? try loadBigPart(index: i, crop: crop, colourLocked: colourLocked).0 : try loadSmallPart(index: i, crop: crop)
    }

    private func loadStandardPartAndDecisions(
        index i: Int,
        crop: FrameCrop,
        isBig: Bool,
        effectiveICE: Bool,
        colourLocked: Bool,
        cleanedAdj: Adjust?
    ) throws -> (part: ImageU16, decisions: HqParams?) {
        if effectiveICE {
            let fullCleaned = try loadCleanedFullCrop(index: i, crop: crop)
            let part = isBig ? fullCleaned : fullCleaned.shrinkBoxAvg(maxPx: Self.smallPreviewMaxPx)
            let decisions: HqParams?
            if isBig && renderer.supportsPsi24Decisions {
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
                    let computed = renderer.field(
                        frameIndex: i,
                        part: part,
                        adj: nil,
                        colourLocked: .explicit(colourLocked)
                    )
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
            return (part, decisions)
        }
        if isBig {
            let (fullPart, origBase) = try loadBigPart(index: i, crop: crop, colourLocked: colourLocked)
            let decisions: HqParams? = if let bf = origBase, renderer.supportsPsi24Decisions {
                renderer.decisionsFrom(baseField: bf, width: fullPart.cols, height: fullPart.rows, adj: cleanedAdj)
            } else {
                nil
            }
            return (fullPart, decisions)
        }
        return (try loadSmallPart(index: i, crop: crop), nil)
    }

    private func loadPostPfdEntry(
        index i: Int,
        crop: FrameCrop,
        isBig: Bool,
        effectiveICE: Bool,
        colourLocked: Bool
    ) throws -> (rpd: [Float], rows: Int, cols: Int) {
        let hasNra = renderer.nra != nil
        let pfdKey = PostPfdKey(
            index: i,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            useNra: hasNra,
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
        if hasNra {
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
                let part = try loadRawOrCleanedPart(
                    index: i,
                    crop: crop,
                    isBig: isBig,
                    effectiveICE: effectiveICE,
                    colourLocked: colourLocked
                )
                let base = renderer.computePostNraBase(rgb: part)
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
                cols: entry.cols,
                colourLocked: .explicit(colourLocked)
            )
            pfdEntry = (rpd: rpd, rows: entry.rows, cols: entry.cols)
        } else {
            let part = try loadRawOrCleanedPart(
                index: i,
                crop: crop,
                isBig: isBig,
                effectiveICE: effectiveICE,
                colourLocked: colourLocked
            )
            let rpd = renderer.computePostPfdBase(
                frameIndex: i,
                rgb: part,
                colourLocked: .explicit(colourLocked)
            )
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
        let snap = renderer.snapshotSettings()
        let entry = try? loadPostPfdEntry(
            index: i,
            crop: crop,
            isBig: isBig,
            effectiveICE: effectiveICE,
            colourLocked: snap.colourLocked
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
        let cleaned = try RollEngine.extractCleanedCrop(
            ribbonArr: rib,
            irArr: irArr,
            irNoise: irNoise,
            dpi: dpi,
            crop: crop,
            useICE: irArr != nil,
            preferGPU: renderer.preferGPU,
            isSlide: film == .slide
        )
        let iceCost = cleaned.data.count * MemoryLayout<UInt16>.stride
        lock.lock()
        iceCropCache.put(key, cleaned, cost: iceCost)
        lock.unlock()
        return cleaned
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

    private func loadBigPart(index i: Int, crop: FrameCrop, colourLocked: Bool) throws -> (ImageU16, [Float]?) {
        let key = BigCacheKey(
            index: i,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            colourLocked: colourLocked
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
        let baseF = renderer.supportsPsi24Decisions
            ? renderer.field(frameIndex: i, part: resized, adj: nil, colourLocked: .explicit(colourLocked))
            : nil
        let bigCost = resized.data.count * MemoryLayout<UInt16>.stride + (baseF?.count ?? 0) * MemoryLayout<Float>.stride
        lock.lock()
        bigCache.put(key, (resized, baseF), cost: bigCost)
        lock.unlock()
        return (resized, baseF)
    }
}
