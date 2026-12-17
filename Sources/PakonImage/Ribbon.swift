import Foundation

public final class RawFile {
    public let data: Data

    public init(url: URL) throws {
        self.data = try Data(contentsOf: url, options: .mappedIfSafe)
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
    public static func build(rawURL: URL, options: RibbonOptions, progress: (String, Double) -> Void) throws -> Ribbon {
        progress("Loading", 0.0)
        let raw = try RawFile(url: rawURL)

        progress("Detecting row layout", 0.05)
        let detectedLayout: RowLayout? = options.layout
            ?? Flat.flatRowLayout(rawURL).map { RowLayout(rowSamples: $0.0, irLane: $0.1) }
            ?? raw.withSamples { Decode.detectRowLayout($0) }

        guard let layout = detectedLayout else {
            throw PakonImageError.message("could not detect the row layout of this raw (no known stride matched); set PAKON_LINEWIDTH (+ PAKON_IR_LANE=0/1) to force")
        }

        let width = layout.width
        let lw = layout.rowSamples
        progress("Layout: \(lw) samples/row, \(width) px (\(layout.irLane ? "RGB+IR" : "RGB"))", 0.08)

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

        progress("Registering channels", 0.30)
        let (leads, leadsMeasured): (Leads, Bool)
        var rgb: ImageU16
        if let offsets = resyncOffsets {
            let measured = raw.withBytes { Decode.measureLeadsOffsets(rawBytes: $0, offsets: offsets, width: width) }
            (leads, leadsMeasured) = Decode.validatedLeads(measured, width: width)
            rgb = raw.withBytes { Decode.registerOffsets(rawBytes: $0, offsets: offsets, width: width, leads: leads) }
        } else {
            let measured = raw.withSamples { Decode.measureLeads(samples: $0, lines: lines, rowSamples: lw, width: width, marker: m) }
            (leads, leadsMeasured) = Decode.validatedLeads(measured, width: width)
            rgb = raw.withSamples { Decode.register(samples: $0, lines: lines, rowSamples: lw, width: width, marker: m, leads: leads) }
        }

        let found = options.noFlat ? nil : Flat.findFlatField(raw: rawURL, eepromDir: options.eepromDir, width: width)
        var appliedURL: URL?
        var flatJson: FlatJson?
        if let (url, fj) = found {
            do {
                let ff = try Flat.loadFlatField(fj, width: width)
                Flat.applyFlatField(&rgb, flat: ff)
                progress("Flat field: \(url.lastPathComponent)", 0.55)
                appliedURL = url
                flatJson = fj
            } catch {
                fputs("flat field not applied: \(error.localizedDescription)\n", stderr)
            }
        }

        var irPlane: PlaneU16?
        if layout.irLane, let fj = flatJson {
            do {
                let irFloat: PlaneF32
                if let offsets = resyncOffsets {
                    irFloat = try raw.withBytes {
                        try ICE.irPlaneOffsets(rawBytes: $0, offsets: offsets, width: width, flat: fj, rows: rgb.rows, metering: 0.9)
                    }
                } else {
                    irFloat = try raw.withSamples {
                        try ICE.irPlane(samples: $0, lines: lines, rowSamples: lw, marker: m, flat: fj, rows: rgb.rows, metering: 0.9)
                    }
                }
                irPlane = ICE.irToU16(irFloat)
            } catch {
                fputs("no IR plane for dust removal: \(error.localizedDescription)\n", stderr)
            }
        }

        let info = RibbonInfo(layout: layout, marker: marker, leads: leads, leadsMeasured: leadsMeasured, flat: appliedURL)
        return Ribbon(rgb: rgb, ir: irPlane, flat: flatJson, info: info)
    }
}
