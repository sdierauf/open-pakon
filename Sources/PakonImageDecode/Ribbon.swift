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
    public static func build(rawURL: URL, options: RibbonOptions, cancel: AtomicFlag? = nil, progress: (String, Double) -> Void) throws -> Ribbon {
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

        if cancel?.value == true { throw PakonImageError.cancelled }
        let rgb: ImageU16
        let irPlane: PlaneU16?
        if let offsets = resyncOffsets {
            (rgb, irPlane) = raw.withBytes {
                Decode.registerOffsetsFused(
                    rawBytes: $0,
                    offsets: offsets,
                    width: width,
                    leads: leads,
                    flat: flatField,
                    irGain: irGain,
                    irBias: irBias
                )
            }
        } else {
            (rgb, irPlane) = raw.withSamples {
                Decode.registerFused(
                    samples: $0,
                    lines: lines,
                    rowSamples: lw,
                    width: width,
                    marker: m,
                    leads: leads,
                    flat: flatField,
                    irGain: irGain,
                    irBias: irBias
                )
            }
        }

        if cancel?.value == true { throw PakonImageError.cancelled }
        if let url = appliedURL {
            progress("Flat field: \(url.lastPathComponent)", 0.55)
        }

        let info = RibbonInfo(layout: layout, marker: marker, leads: leads, leadsMeasured: leadsMeasured, flat: appliedURL)
        return Ribbon(rgb: rgb, ir: irPlane, flat: flatJson, info: info)
    }
}
