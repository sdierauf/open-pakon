import Foundation
import PakonProto
import PakonImageCore

package final class RawFile {
    package let data: Data

    package init(url: URL) throws {
        self.data = try Data(contentsOf: url, options: .mappedIfSafe)
        self.data.withUnsafeBytes { raw in
            if let base = raw.baseAddress, raw.count > 0 {
                _ = madvise(UnsafeMutableRawPointer(mutating: base), raw.count, MADV_SEQUENTIAL)
            }
        }
    }

    package var sampleCount: Int {
        data.count / 2
    }

    package func withSamples<R>(_ body: (UnsafeBufferPointer<UInt16>) throws -> R) rethrows -> R {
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

    package func withBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try data.withUnsafeBytes(body)
    }
}

package struct RibbonInfo: Equatable {
    package let layout: RowLayout
    package let marker: Int?
    package let leads: Leads
    package let leadsMeasured: Bool
    package let flat: URL?
}

package struct Ribbon {
    package var rgb: ImageU16
    package var ir: PlaneU16?
    package var flat: FlatJson?
    package var info: RibbonInfo
}

package struct StreamedRibbon: Equatable {
    package let rows: Int
    package let cols: Int
    package let hasIR: Bool
    package let flat: FlatJson?
    package let info: RibbonInfo
}

package struct RibbonOptions {
    package var layout: RowLayout?
    package var eepromDir: URL?
    package var noFlat: Bool

    package init(layout: RowLayout? = nil, eepromDir: URL? = nil, noFlat: Bool = false) {
        self.layout = layout
        self.eepromDir = eepromDir
        self.noFlat = noFlat
    }
}

package enum RibbonBuilder {
    private enum RowAddressing {
        case strided(lines: Int, rowSamples: Int, marker: Int)
        case resynced(offsets: [Int])

        var totalLines: Int {
            switch self {
            case .strided(let lines, _, _): return lines
            case .resynced(let offsets): return offsets.count
            }
        }
    }

    private struct PreparedRibbon {
        let raw: RawFile
        let layout: RowLayout
        let marker: Int?
        let addressing: RowAddressing
        let leads: Leads
        let leadsMeasured: Bool
        let appliedURL: URL?
        let flatJson: FlatJson?
        let flatField: FlatField?
        let irGain: [Float]?
        let irBias: [Float]?
        let outRows: Int

        func registerFused() -> (ImageU16, PlaneU16?) {
            switch addressing {
            case .resynced(let offsets):
                return raw.withBytes {
                    Decode.registerOffsetsFused(
                        rawBytes: $0,
                        offsets: offsets,
                        width: layout.width,
                        leads: leads,
                        flat: flatField,
                        irGain: irGain,
                        irBias: irBias
                    )
                }
            case .strided(let lines, let rowSamples, let m):
                return raw.withSamples {
                    Decode.registerFused(
                        samples: $0,
                        lines: lines,
                        rowSamples: rowSamples,
                        width: layout.width,
                        marker: m,
                        leads: leads,
                        flat: flatField,
                        irGain: irGain,
                        irBias: irBias
                    )
                }
            }
        }

        func registerFusedChunk(
            rowRange: Range<Int>,
            rgbDst: UnsafeMutablePointer<UInt16>,
            irDst: UnsafeMutablePointer<UInt16>?
        ) {
            switch addressing {
            case .resynced(let offsets):
                raw.withBytes { rawBytes in
                    Decode.registerOffsetsFusedChunk(
                        rawBytes: rawBytes,
                        offsets: offsets,
                        width: layout.width,
                        leads: leads,
                        flat: flatField,
                        irGain: irGain,
                        irBias: irBias,
                        rowRange: rowRange,
                        rgbDst: rgbDst,
                        irDst: irDst
                    )
                }
            case .strided(let lines, let rowSamples, let m):
                raw.withSamples { samples in
                    Decode.registerFusedChunk(
                        samples: samples,
                        lines: lines,
                        rowSamples: rowSamples,
                        width: layout.width,
                        marker: m,
                        leads: leads,
                        flat: flatField,
                        irGain: irGain,
                        irBias: irBias,
                        rowRange: rowRange,
                        rgbDst: rgbDst,
                        irDst: irDst
                    )
                }
            }
        }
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
        let rowOffsets: RowOffsets? = marker.map { mc in
            raw.withBytes { Decode.buildRowOffsets(rawBytes: $0, rowBytes: lw * 2, initialMarkerCol: mc) }
        }
        let addressing: RowAddressing
        if let ro = rowOffsets, ro.resyncs > 0 {
            fputs("ribbon: recovered \(ro.resyncs) stream slip(s) (\(ro.glitches) isolated glitch(es)) across \(ro.offsets.count) rows\n", stderr)
            addressing = .resynced(offsets: ro.offsets)
        } else {
            addressing = .strided(lines: lines, rowSamples: lw, marker: marker ?? 0)
        }

        if cancel?.value == true { throw PakonImageError.cancelled }
        progress("Registering channels", 0.30)
        let measured: Leads = switch addressing {
        case .resynced(let offsets):
            raw.withBytes { Decode.measureLeadsOffsets(rawBytes: $0, offsets: offsets, width: width) }
        case .strided(let stridedLines, let rowSamples, let m):
            raw.withSamples { Decode.measureLeads(samples: $0, lines: stridedLines, rowSamples: rowSamples, width: width, marker: m) }
        }
        let (leads, leadsMeasured) = Decode.validatedLeads(measured, width: width)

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
                switch addressing {
                case .resynced(let offsets):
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
                case .strided(let stridedLines, let rowSamples, _):
                    guard stridedLines > 0, rowSamples / 4 > 0 else {
                        throw PakonImageError.message("ir_plane: empty image")
                    }
                    let tables = try Flat.irGainAndBias(width: rowSamples / 4, flat: fj, metering: 0.9, caller: "ir_plane")
                    irGain = tables.gain
                    irBias = tables.bias
                }
            } catch {
                fputs("no IR plane for dust removal: \(error.localizedDescription)\n", stderr)
            }
        }

        let gm = max(0, max(leads.g, leads.b))
        let glo = min(0, min(leads.g, leads.b))
        let outRows = max(0, addressing.totalLines - (gm - glo))

        return PreparedRibbon(
            raw: raw,
            layout: layout,
            marker: marker,
            addressing: addressing,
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

    package static func build(rawURL: URL, options: RibbonOptions, cancel: AtomicFlag? = nil, progress: (String, Double) -> Void) throws -> Ribbon {
        let prep = try prepare(rawURL: rawURL, options: options, cancel: cancel, progress: progress)
        if cancel?.value == true { throw PakonImageError.cancelled }

        let (rgb, irPlane) = prep.registerFused()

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
    package static func streamBuild(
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
                                prep.registerFusedChunk(rowRange: r0..<r1, rgbDst: rgbPtr, irDst: irPtr)
                                let rgbBytes = chunkCount * width * 3 * MemoryLayout<UInt16>.stride
                                try ribFH!.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(rgbPtr), count: rgbBytes, deallocator: .none))
                                let irBytes = chunkCount * width * MemoryLayout<UInt16>.stride
                                try irFH!.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(irPtr), count: irBytes, deallocator: .none))
                            }
                        } else {
                            prep.registerFusedChunk(rowRange: r0..<r1, rgbDst: rgbPtr, irDst: nil)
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
