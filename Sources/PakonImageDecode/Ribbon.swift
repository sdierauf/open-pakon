import Foundation
import PakonProto
import PakonImageCore

public final class RawFile {
    public let data: Data

    public init(url: URL) throws {
        self.data = try Data(contentsOf: url, options: .mappedIfSafe)
        self.data.withUnsafeBytes { raw in
            if let base = raw.baseAddress, raw.count > 0 {
                _ = madvise(UnsafeMutableRawPointer(mutating: base), raw.count, MADV_SEQUENTIAL)
            }
        }
    }

    public var sampleCount: Int {
        data.count / 2
    }

    public func withSamples<R>(_ body: (UnsafeBufferPointer<UInt16>) throws -> R) rethrows -> R {
        try data.withUnsafeBytes { raw in
            let count = raw.count / 2
            if let base = raw.baseAddress, UInt(bitPattern: base) % 2 == 0 {
                let bound = raw.bindMemory(to: UInt16.self)
                return try body(UnsafeBufferPointer(start: bound.baseAddress, count: count))
            } else {
                var aligned = [UInt16](repeating: 0, count: count)
                aligned.withUnsafeMutableBytes { dst in
                    if let src = raw.baseAddress {
                        memcpy(dst.baseAddress!, src, count * 2)
                    }
                }
                return try aligned.withUnsafeBufferPointer(body)
            }
        }
    }

    public func withBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try data.withUnsafeBytes(body)
    }
}

public struct RibbonInfo: Equatable {
    public let layout: RowLayout
    public let marker: Int?
    public let leads: Leads
    public let leadsMeasured: Bool
    public let flat: URL?
}

public struct Ribbon {
    public var rgb: ImageU16
    public var ir: PlaneU16?
    public var flat: FlatJson?
    public var info: RibbonInfo
}

public struct StreamedRibbon: Equatable {
    public let rows: Int
    public let cols: Int
    public let hasIR: Bool
    public let flat: FlatJson?
    public let info: RibbonInfo
}

public struct RibbonOptions {
    public var layout: RowLayout?
    public var eepromDir: URL?
    public var noFlat: Bool

    public init(layout: RowLayout? = nil, eepromDir: URL? = nil, noFlat: Bool = false) {
        self.layout = layout
        self.eepromDir = eepromDir
        self.noFlat = noFlat
    }
}

public enum RibbonBuilder {
    private struct PreparedRibbon {
        let raw: RawFile
        let layout: RowLayout
        let lines: Int
        let marker: Int?
        let m: Int
        let resyncOffsets: [Int]?
        let leads: Leads
        let leadsMeasured: Bool
        let appliedURL: URL?
        let flatJson: FlatJson?
        let flatField: FlatField?
        let irGain: [Float]?
        let irBias: [Float]?
        let outRows: Int
    }

    private static func prepare(rawURL: URL, options: RibbonOptions, cancel: AtomicFlag?, progress: (String, Double) -> Void) throws -> PreparedRibbon {
        if cancel?.value == true { throw PakonImageError.cancelled }
        progress("Loading", 0.0)
        let raw = try RawFile(url: rawURL)

        if cancel?.value == true { throw PakonImageError.cancelled }
        progress("Detecting row layout", 0.05)
        // Parse sidecar flat-field JSON at most once per RibbonBuilder.build
        let sidecarFlat: Result<FlatJson, Error>? = (options.layout == nil || !options.noFlat)
            ? Flat.ownFlat(rawURL)
            : nil
        let sidecarLayout: RowLayout? = {
            guard case .some(.success(let f)) = sidecarFlat, let rs = f.row_samples else {
                return nil
            }
            return RowLayout(rowSamples: rs, irLane: f.ir_lane ?? true)
        }()
        let detectedLayout: RowLayout? = options.layout
            ?? sidecarLayout
            ?? raw.withSamples { Decode.detectRowLayout($0) }

        guard let layout = detectedLayout, layout.rowSamples > 0, layout.width > 0 else {
            throw PakonImageError.message("could not detect the row layout of this raw (no known stride matched); set PAKON_LINEWIDTH (+ PAKON_IR_LANE=0/1) to force")
        }

        let width = layout.width
        let lw = layout.rowSamples
        progress("Layout: \(lw) samples/row, \(width) px (\(layout.irLane ? "RGB+IR" : "RGB"))", 0.08)

        if cancel?.value == true { throw PakonImageError.cancelled }
        let lines = raw.sampleCount / lw
        progress("Aligning rows", 0.10)

        let marker: Int? = raw.withSamples { samples in
            Decode.markerColumn(samples: samples, lines: min(lines, 500), rowSamples: lw, minFrac: 0.6, sampleRows: 500)
                ?? Decode.markerColumn(samples: samples, lines: lines, rowSamples: lw, minFrac: 0.6, sampleRows: 3000)
        }
        let m = marker ?? 0
        let rowOffsets: RowOffsets? = marker.map { mc in
            raw.withBytes { Decode.buildRowOffsets(rawBytes: $0, rowBytes: lw * 2, initialMarkerCol: mc) }
        }
        let resyncOffsets: [Int]? = (rowOffsets?.resyncs ?? 0) > 0 ? rowOffsets?.offsets : nil
        if let ro = rowOffsets, ro.resyncs > 0 {
            fputs("ribbon: recovered \(ro.resyncs) stream slip(s) (\(ro.glitches) isolated glitch(es)) across \(ro.offsets.count) rows\n", stderr)
        }

        if cancel?.value == true { throw PakonImageError.cancelled }
        progress("Registering channels", 0.30)
        let (leads, leadsMeasured): (Leads, Bool)
        if let offsets = resyncOffsets {
            let measured = raw.withBytes { Decode.measureLeadsOffsets(rawBytes: $0, offsets: offsets, width: width) }
            (leads, leadsMeasured) = Decode.validatedLeads(measured, width: width)
        } else {
            let measured = raw.withSamples { Decode.measureLeads(samples: $0, lines: lines, rowSamples: lw, width: width, marker: m) }
            (leads, leadsMeasured) = Decode.validatedLeads(measured, width: width)
        }

        // Load flat field & IR calibration tables before streaming so RGB register + flatField + U16 IR fuse into one pass.
        let found = options.noFlat ? nil : Flat.findFlatField(raw: rawURL, sidecarFlat: sidecarFlat, eepromDir: options.eepromDir, width: width)
        var appliedURL: URL?
        var flatJson: FlatJson?
        var flatField: FlatField?
        if let (url, fj) = found {
            do {
                flatField = try Flat.loadFlatField(fj, width: width)
                appliedURL = url
                flatJson = fj
            } catch {
                fputs("flat field not applied: \(error.localizedDescription)\n", stderr)
            }
        }

        var irGain: [Float]?
        var irBias: [Float]?
        if layout.irLane, let fj = flatJson {
            do {
                if let offsets = resyncOffsets {
                    guard !offsets.isEmpty, width > 0 else {
                        throw PakonImageError.message("ir_plane_offsets: empty image")
                    }
                    let rowBytes = width * 8
                    let rawCount = raw.data.count
                    for (idx, off) in offsets.enumerated() {
                        guard off >= 0, off + rowBytes <= rawCount else {
                            throw PakonImageError.message("ir_plane_offsets: row \(idx) out of bounds")
                        }
                    }
                    let tables = try Flat.irGainAndBias(width: width, flat: fj, metering: 0.9, caller: "ir_plane_offsets")
                    irGain = tables.gain
                    irBias = tables.bias
                } else {
                    guard lines > 0, lw / 4 > 0 else {
                        throw PakonImageError.message("ir_plane: empty image")
                    }
                    let tables = try Flat.irGainAndBias(width: lw / 4, flat: fj, metering: 0.9, caller: "ir_plane")
                    irGain = tables.gain
                    irBias = tables.bias
                }
            } catch {
                fputs("no IR plane for dust removal: \(error.localizedDescription)\n", stderr)
            }
        }

        let gm = max(0, max(leads.g, leads.b))
        let glo = min(0, min(leads.g, leads.b))
        let totalLines = resyncOffsets?.count ?? lines
        let outRows = max(0, totalLines - (gm - glo))

        return PreparedRibbon(
            raw: raw,
            layout: layout,
            lines: lines,
            marker: marker,
            m: m,
            resyncOffsets: resyncOffsets,
            leads: leads,
            leadsMeasured: leadsMeasured,
            appliedURL: appliedURL,
            flatJson: flatJson,
            flatField: flatField,
            irGain: irGain,
            irBias: irBias,
            outRows: outRows
        )
    }

    public static func build(rawURL: URL, options: RibbonOptions, cancel: AtomicFlag? = nil, progress: (String, Double) -> Void) throws -> Ribbon {
        let prep = try prepare(rawURL: rawURL, options: options, cancel: cancel, progress: progress)
        if cancel?.value == true { throw PakonImageError.cancelled }

        let width = prep.layout.width
        let lw = prep.layout.rowSamples
        let rgb: ImageU16
        let irPlane: PlaneU16?
        if let offsets = prep.resyncOffsets {
            (rgb, irPlane) = prep.raw.withBytes {
                Decode.registerOffsetsFused(
                    rawBytes: $0,
                    offsets: offsets,
                    width: width,
                    leads: prep.leads,
                    flat: prep.flatField,
                    irGain: prep.irGain,
                    irBias: prep.irBias
                )
            }
        } else {
            (rgb, irPlane) = prep.raw.withSamples {
                Decode.registerFused(
                    samples: $0,
                    lines: prep.lines,
                    rowSamples: lw,
                    width: width,
                    marker: prep.m,
                    leads: prep.leads,
                    flat: prep.flatField,
                    irGain: prep.irGain,
                    irBias: prep.irBias
                )
            }
        }

        if cancel?.value == true { throw PakonImageError.cancelled }
        if let url = prep.appliedURL {
            progress("Flat field: \(url.lastPathComponent)", 0.55)
        }

        let info = RibbonInfo(layout: prep.layout, marker: prep.marker, leads: prep.leads, leadsMeasured: prep.leadsMeasured, flat: prep.appliedURL)
        return Ribbon(rgb: rgb, ir: irPlane, flat: prep.flatJson, info: info)
    }

    private static func computeIRNoiseFactor(flat: FlatJson, width: Int) -> [Float] {
        guard width > 0, flat.bright.count > 3 else { return [Float](repeating: 1.0, count: width) }
        let bright = flat.bright[3]
        let end = flat.px0 + width
        guard end <= bright.count else { return [Float](repeating: 1.0, count: width) }
        let b = (flat.px0..<end).map { Float(bright[$0]) - rawBlack }
        var copy = b
        let top = Stats.percentile(&copy, 90.0)
        return b.map { v in
            let rel = top > 0 ? max(v / top, 1e-3) : 1.0
            return max(0.9 / rel, 1.0)
        }
    }

    private static func makeTempURL(for target: URL) -> URL {
        let name = ".\(target.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString).tmp"
        return target.deletingLastPathComponent().appendingPathComponent(name)
    }

    private static func atomicRename(from tmp: URL, to target: URL) throws {
        if rename(tmp.path, target.path) != 0 {
            let code = errno
            throw PakonImageError.message("rename \(target.path): errno \(code)")
        }
    }

    /// Streams decoded ribbon rows in chunks directly to `ribbonFile` (and optional `irFile` / `irNoiseFile`)
    /// so full-roll RGB + IR planes are never held simultaneously in RAM.
    /// Produces byte-identical `.npy` output to `RibbonBuilder.build` + `Npy.writeImageU16` / `Npy.writePlaneU16`.
    public static func streamBuild(
        rawURL: URL,
        options: RibbonOptions,
        ribbonFile: URL,
        irFile: URL? = nil,
        irNoiseFile: URL? = nil,
        chunkRows: Int = 4096,
        cancel: AtomicFlag? = nil,
        progress: (String, Double) -> Void
    ) throws -> StreamedRibbon {
        let prep = try prepare(rawURL: rawURL, options: options, cancel: cancel, progress: progress)
        if cancel?.value == true { throw PakonImageError.cancelled }

        let width = prep.layout.width
        let lw = prep.layout.rowSamples
        let outRows = prep.outRows
        let wantIR = irFile != nil && prep.irGain != nil && prep.irBias != nil
        let fm = FileManager.default

        try fm.createDirectory(at: ribbonFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if wantIR, let irURL = irFile {
            try fm.createDirectory(at: irURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        let ribTmp = makeTempURL(for: ribbonFile)
        let irTmp = wantIR ? irFile.map(makeTempURL(for:)) : nil
        var ribFH: FileHandle?
        var irFH: FileHandle?

        do {
            let ribHeader = Npy.header(descr: "<u2", shape: [outRows, width, 3])
            guard fm.createFile(atPath: ribTmp.path, contents: nil) else {
                throw PakonImageError.message("cannot create \(ribTmp.path)")
            }
            ribFH = try FileHandle(forWritingTo: ribTmp)
            try ribFH!.write(contentsOf: ribHeader)

            if let irTmpURL = irTmp {
                let irHeader = Npy.header(descr: "<u2", shape: [outRows, width])
                guard fm.createFile(atPath: irTmpURL.path, contents: nil) else {
                    throw PakonImageError.message("cannot create \(irTmpURL.path)")
                }
                irFH = try FileHandle(forWritingTo: irTmpURL)
                try irFH!.write(contentsOf: irHeader)
            }

            if outRows > 0 && width > 0 {
                let effectiveChunk = max(1, min(chunkRows, outRows))
                var rgbChunk = [UInt16](unsafeUninitializedCapacity: effectiveChunk * width * 3) { _, initializedCount in
                    initializedCount = effectiveChunk * width * 3
                }
                var irChunk: [UInt16]? = wantIR
                    ? [UInt16](unsafeUninitializedCapacity: effectiveChunk * width) { _, initializedCount in
                        initializedCount = effectiveChunk * width
                    }
                    : nil

                var r0 = 0
                while r0 < outRows {
                    if cancel?.value == true { throw PakonImageError.cancelled }
                    let r1 = min(r0 + effectiveChunk, outRows)
                    let chunkCount = r1 - r0

                    try rgbChunk.withUnsafeMutableBufferPointer { rgbBuf in
                        guard let rgbPtr = rgbBuf.baseAddress else { return }
                        if wantIR {
                            try irChunk!.withUnsafeMutableBufferPointer { irBuf in
                                guard let irPtr = irBuf.baseAddress else { return }
                                if let offsets = prep.resyncOffsets {
                                    prep.raw.withBytes { rawBytes in
                                        Decode.registerOffsetsFusedChunk(
                                            rawBytes: rawBytes,
                                            offsets: offsets,
                                            width: width,
                                            leads: prep.leads,
                                            flat: prep.flatField,
                                            irGain: prep.irGain,
                                            irBias: prep.irBias,
                                            rowRange: r0..<r1,
                                            rgbDst: rgbPtr,
                                            irDst: irPtr
                                        )
                                    }
                                } else {
                                    prep.raw.withSamples { samples in
                                        Decode.registerFusedChunk(
                                            samples: samples,
                                            lines: prep.lines,
                                            rowSamples: lw,
                                            width: width,
                                            marker: prep.m,
                                            leads: prep.leads,
                                            flat: prep.flatField,
                                            irGain: prep.irGain,
                                            irBias: prep.irBias,
                                            rowRange: r0..<r1,
                                            rgbDst: rgbPtr,
                                            irDst: irPtr
                                        )
                                    }
                                }
                                let rgbBytes = chunkCount * width * 3 * MemoryLayout<UInt16>.stride
                                try ribFH!.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(rgbPtr), count: rgbBytes, deallocator: .none))
                                let irBytes = chunkCount * width * MemoryLayout<UInt16>.stride
                                try irFH!.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(irPtr), count: irBytes, deallocator: .none))
                            }
                        } else {
                            if let offsets = prep.resyncOffsets {
                                prep.raw.withBytes { rawBytes in
                                    Decode.registerOffsetsFusedChunk(
                                        rawBytes: rawBytes,
                                        offsets: offsets,
                                        width: width,
                                        leads: prep.leads,
                                        flat: prep.flatField,
                                        irGain: prep.irGain,
                                        irBias: prep.irBias,
                                        rowRange: r0..<r1,
                                        rgbDst: rgbPtr,
                                        irDst: nil
                                    )
                                }
                            } else {
                                prep.raw.withSamples { samples in
                                    Decode.registerFusedChunk(
                                        samples: samples,
                                        lines: prep.lines,
                                        rowSamples: lw,
                                        width: width,
                                        marker: prep.m,
                                        leads: prep.leads,
                                        flat: prep.flatField,
                                        irGain: prep.irGain,
                                        irBias: prep.irBias,
                                        rowRange: r0..<r1,
                                        rgbDst: rgbPtr,
                                        irDst: nil
                                    )
                                }
                            }
                            let rgbBytes = chunkCount * width * 3 * MemoryLayout<UInt16>.stride
                            try ribFH!.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(rgbPtr), count: rgbBytes, deallocator: .none))
                        }
                    }

                    r0 = r1
                    let frac = 0.35 + 0.20 * (Double(r0) / Double(outRows))
                    progress("Decoding rows", frac)
                }
            }

            try ribFH?.close()
            ribFH = nil
            try irFH?.close()
            irFH = nil

            try atomicRename(from: ribTmp, to: ribbonFile)
            if let irTmpURL = irTmp, let irURL = irFile {
                try atomicRename(from: irTmpURL, to: irURL)
            }
        } catch {
            try? ribFH?.close()
            try? irFH?.close()
            try? fm.removeItem(at: ribTmp)
            if let irTmpURL = irTmp {
                try? fm.removeItem(at: irTmpURL)
            }
            throw error
        }

        if wantIR, let noiseURL = irNoiseFile, let fj = prep.flatJson {
            let noise = computeIRNoiseFactor(flat: fj, width: width)
            try Npy.writeF32(noiseURL, noise)
        }

        if let url = prep.appliedURL {
            progress("Flat field: \(url.lastPathComponent)", 0.55)
        }

        let info = RibbonInfo(layout: prep.layout, marker: prep.marker, leads: prep.leads, leadsMeasured: prep.leadsMeasured, flat: prep.appliedURL)
        return StreamedRibbon(rows: outRows, cols: width, hasIR: wantIR, flat: prep.flatJson, info: info)
    }
}
