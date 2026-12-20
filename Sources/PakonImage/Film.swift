import Foundation
import PakonProto
import PakonSidecar

public struct FilmInfo: Codable, Equatable, Sendable {
    public var name: String?
    public var iso: UInt32
    public var product: Int32
    public var generation: Int32

    public init(name: String?, iso: UInt32, product: Int32, generation: Int32) {
        self.name = name
        self.iso = iso
        self.product = product
        self.generation = generation
    }
}

public struct ProdTable {
    private var entries: [Int32: (String, [UInt32])]

    public init(entries: [Int32: (String, [UInt32])] = [:]) {
        self.entries = entries
    }

    public static func path(repoRoot: URL) -> URL {
        repoRoot.appendingPathComponent("oem/ansel/common/common-ProdCodeTable.dpi")
    }

    public static func read(url: URL) -> ProdTable {
        guard let data = try? Data(contentsOf: url) else { return ProdTable() }
        let latin = String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        return parse(latin)
    }

    private static let labelFixes: [(String, String)] = [
        ("Illford", "Ilford"),
        ("Fujicolohr", "Fujicolor"),
        ("Kodakcolgold", "Kodacolor Gold"),
    ]

    private static func pythonTitle(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        var prevCased = false
        for ch in s {
            if ch.isLetter {
                out.append(contentsOf: prevCased ? ch.lowercased() : ch.uppercased())
                prevCased = true
            } else {
                out.append(ch)
                prevCased = false
            }
        }
        return out
    }

    public static func parse(_ text: String) -> ProdTable {
        var out: [Int32: (String, [UInt32])] = [:]
        var product: Int32?
        var label = ""
        @inline(__always) func isDigits(_ s: Substring) -> Bool {
            !s.isEmpty && s.allSatisfy(\.isASCII) && s.allSatisfy { $0 >= "0" && $0 <= "9" }
        }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("#") {
                var words = s.dropFirst().split(whereSeparator: { $0.isWhitespace })
                if words.first == "ProdCode" { words.removeFirst() }
                if let w = words.first, isDigits(w) {
                    product = Int32(w)
                    label = words.dropFirst().joined(separator: " ")
                }
                continue
            }
            let speeds = s.split(whereSeparator: { $0.isWhitespace })
            if let p = product, speeds.count == 16, speeds.allSatisfy(isDigits) {
                let vals = speeds.map { UInt32($0) ?? 0 }
                out[p] = (label, vals)
                product = nil
            }
        }
        return ProdTable(entries: out)
    }

    public func lookup(product: Int32, generation: Int32) -> FilmInfo? {
        guard let (label, speeds) = entries[product],
              generation >= 0 && generation < 16 else { return nil }
        let iso = speeds[Int(generation)]
        guard iso != 0 else { return nil }
        var name: String? = label.isEmpty ? nil : Self.pythonTitle(label)
        if var n = name {
            for (wrong, right) in Self.labelFixes {
                n = n.replacingOccurrences(of: wrong, with: right)
            }
            let isoStr = String(iso)
            if !n.split(whereSeparator: { $0.isWhitespace }).contains(where: { $0 == isoStr }) {
                n = "\(n) \(iso)"
            }
            name = n
        }
        return FilmInfo(name: name, iso: iso, product: product, generation: generation)
    }
}

public enum FilmMetadata {
    public static func codeForRaw(_ raw: URL) -> (Int32, Int32)? {
        guard let dict = Sidecar.getDict(raw, section: .dx) else { return nil }
        func intVal(_ k: String) -> Int32? {
            if let n = dict[k] as? NSNumber { return n.int32Value }
            if let s = dict[k] as? String, let v = Int32(s) { return v }
            return nil
        }
        guard let p = intVal("product"), let g = intVal("generation") else { return nil }
        return (p, g)
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func asciiZ(_ s: String) -> Data {
        var d = Data(s.utf8)
        d.append(0)
        return d
    }

    private static func gregorianComponents(_ date: Date, timeZone: TimeZone) -> DateComponents {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }

    public static func exifDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let c = gregorianComponents(date, timeZone: timeZone)
        return String(
            format: "%04d:%02d:%02d %02d:%02d:%02d",
            c.year ?? 1970, c.month ?? 1, c.day ?? 1,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    public static func exifOffset(_ date: Date, timeZone: TimeZone = .current) -> String {
        let secs = timeZone.secondsFromGMT(for: date)
        let sign = secs >= 0 ? "+" : "-"
        let absMins = abs(secs) / 60
        return String(format: "%@%02d:%02d", sign, absMins / 60, absMins % 60)
    }

    public static func xmpIsoDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let c = gregorianComponents(date, timeZone: timeZone)
        let offset = exifOffset(date, timeZone: timeZone)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d%@",
            c.year ?? 1970, c.month ?? 1, c.day ?? 1,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0,
            offset
        )
    }

    public static func exifIfdTags(film: FilmInfo?, captureDate: Date?, timeZone: TimeZone = .current) -> [TiffTag] {
        var tags: [TiffTag] = []
        if let f = film, f.iso > 0 {
            let isoVal = UInt16(min(f.iso, 65535)).littleEndian
            var isoBytes = Data()
            withUnsafeBytes(of: isoVal) { isoBytes.append(contentsOf: $0) }
            tags.append((34855, 3, 1, isoBytes))
        }
        if let d = captureDate {
            let dateBytes = asciiZ(exifDate(d, timeZone: timeZone))
            let offsetBytes = asciiZ(exifOffset(d, timeZone: timeZone))
            tags.append((36864, 7, 4, Data("0231".utf8)))
            tags.append((36867, 2, 20, dateBytes))
            tags.append((36868, 2, 20, dateBytes))
            tags.append((36880, 2, 7, offsetBytes))
            tags.append((36881, 2, 7, offsetBytes))
            tags.append((36882, 2, 7, offsetBytes))
        }
        tags.sort { $0.tag < $1.tag }
        return tags
    }

    public static func xmp(film: FilmInfo) -> Data {
        xmp(film: film, captureDate: nil)!
    }

    public static func xmp(film: FilmInfo?, captureDate: Date? = nil, timeZone: TimeZone = .current) -> Data? {
        if film == nil && captureDate == nil { return nil }
        var props: [String] = []
        if let d = captureDate {
            let iso = xmpIsoDate(d, timeZone: timeZone)
            props.append("<exif:DateTimeOriginal>\(iso)</exif:DateTimeOriginal>")
            props.append("<xmp:CreateDate>\(iso)</xmp:CreateDate>")
            props.append("<xmp:ModifyDate>\(iso)</xmp:ModifyDate>")
            props.append("<photoshop:DateCreated>\(iso)</photoshop:DateCreated>")
        }
        if let f = film {
            if let n = f.name {
                let esc = xmlEscape(n)
                props.append("<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">\(esc)</rdf:li></rdf:Alt></dc:description>")
                props.append("<dc:subject><rdf:Bag><rdf:li>\(esc)</rdf:li></rdf:Bag></dc:subject>")
            }
            if f.iso > 0 {
                props.append("<exif:ISOSpeedRatings><rdf:Seq><rdf:li>\(f.iso)</rdf:li></rdf:Seq></exif:ISOSpeedRatings>")
            }
        }
        let pkt = """
        <?xpacket begin="\u{feff}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:dc="http://purl.org/dc/elements/1.1/"
            xmlns:exif="http://ns.adobe.com/exif/1.0/"
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/">
            \(props.joined(separator: "\n    "))
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
        return Data(pkt.utf8)
    }

    public static func exif(film: FilmInfo?, captureDate: Date? = nil, timeZone: TimeZone = .current) -> Data? {
        if film == nil && captureDate == nil { return nil }
        var ifd0: [TiffTag] = []
        if let n = film?.name {
            let b = asciiZ(n)
            ifd0.append((270, 2, UInt32(b.count), b))
        }
        let sw = asciiZ("OpenPakon")
        ifd0.append((305, 2, UInt32(sw.count), sw))
        if let d = captureDate {
            let b = asciiZ(exifDate(d, timeZone: timeZone))
            ifd0.append((306, 2, 20, b))
        }
        let exifTags = exifIfdTags(film: film, captureDate: captureDate, timeZone: timeZone)
        if !exifTags.isEmpty {
            ifd0.append((34665, 4, 1, Data([0, 0, 0, 0])))
        }
        ifd0.sort { $0.tag < $1.tag }

        var t = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
        let ifd0End = 8 + Output.ifdLen(ifd0.count)
        var (entries, data0) = Output.ifdEntries(ifd0, dataAt: ifd0End)

        var exifBlock = Data()
        if !exifTags.isEmpty {
            let exifAt = ifd0End + data0.count
            if let k = ifd0.firstIndex(where: { $0.tag == 34665 }) {
                let exifAtLE = UInt32(exifAt).littleEndian
                withUnsafeBytes(of: exifAtLE) { raw in
                    entries[k].replaceSubrange(8..<12, with: raw)
                }
            }
            let exifDataAt = exifAt + Output.ifdLen(exifTags.count)
            let (exifEntries, exifExtra) = Output.ifdEntries(exifTags, dataAt: exifDataAt)
            Output.pushIfd(&exifBlock, entries: exifEntries)
            exifBlock.append(exifExtra)
        }

        Output.pushIfd(&t, entries: entries)
        t.append(data0)
        t.append(exifBlock)

        var out = Data("Exif\0\0".utf8)
        out.append(t)
        return out
    }
}

public enum FilmClassifier {
    private static func sampleRowIndices(_ total: Int) -> [Int] {
        let maxRows = 128
        if total <= maxRows { return Array(0..<total) }
        let start = Int(0.10 * Double(total))
        let end = Int(0.90 * Double(total))
        let span = max(0, end - start)
        if span == 0 {
            return (0..<maxRows).map { $0 * total / maxRows }
        }
        if span <= maxRows {
            return Array(start..<end)
        }
        return (0..<maxRows).map { start + $0 * span / maxRows }
    }

    private static func irAbsorbs(_ ir: PlaneU16?, rows: [Int], cols: [Int]) -> Bool {
        guard let ir = ir else { return false }
        var vals: [Float] = []
        vals.reserveCapacity(rows.count * cols.count)
        for y in rows where y < ir.rows {
            for x in cols where x < ir.cols {
                vals.append(Float(ir[y, x]))
            }
        }
        if vals.isEmpty { return false }
        var vCopy = vals
        let p10 = Stats.percentile(&vCopy, 10.0)
        let p90 = Stats.percentile(&vals, 90.0)
        return (p90 - p10) > 0.25 * max(p90, 1.0)
    }

    public static func inferFilmKind(rgb: ImageU16, irLane: Bool, ir: PlaneU16?) -> FilmKind {
        let rows = rgb.rows, cols = rgb.cols, ch = rgb.channels
        guard rows > 0, cols > 0, ch >= 3 else { return .c41 }

        let rowIndices = sampleRowIndices(rows)
        let c0 = cols / 8, c1 = (7 * cols) / 8
        let colIndices = c1 > c0 ? stride(from: c0, to: c1, by: 4).map { $0 } : stride(from: 0, to: cols, by: 4).map { $0 }
        guard !colIndices.isEmpty else { return .c41 }

        var validRows: [Int] = []
        var validRowMeans: [Float] = []
        var litPixels: [(Float, Float, Float)] = []
        var lums: [Float] = []

        for y in rowIndices {
            var rowSum: Float = 0
            var rowCount = 0
            var rowLit: [(Float, Float, Float)] = []
            var rowLums: [Float] = []

            for x in colIndices {
                let r = rgb[y, x, 0], g = rgb[y, x, 1], b = rgb[y, x, 2]
                let mx = max(r, max(g, b))
                if mx < 63_500 {
                    let lum = Float(Int(r) + Int(g) + Int(b)) / 3.0
                    rowSum += lum
                    rowCount += 1
                    if lum > 1500.0 && mx < 63_000 {
                        let rf = max(Float(r) - rawBlack, 1.0)
                        let gf = max(Float(g) - rawBlack, 1.0)
                        let bf = max(Float(b) - rawBlack, 1.0)
                        rowLit.append((rf, gf, bf))
                        rowLums.append((rf + gf + bf) / 3.0)
                    }
                }
            }
            if rowCount == 0 { continue }
            let rowMean = rowSum / Float(rowCount)
            if rowMean >= 60_000.0 { continue }
            validRows.append(y)
            validRowMeans.append(rowMean)
            litPixels.append(contentsOf: rowLit)
            lums.append(contentsOf: rowLums)
        }

        if litPixels.isEmpty { return .c41 }

        @inline(__always) func chromaOf(_ p: (Float, Float, Float)) -> Float {
            let hi = max(p.0, max(p.1, p.2))
            let lo = min(p.0, min(p.1, p.2))
            return (hi - lo) / hi
        }

        var chromas = litPixels.map(chromaOf)
        var cCopy = chromas
        let medChroma = Stats.percentile(&cCopy, 50.0)
        let q90Chroma = Stats.percentile(&chromas, 90.0)

        var lumCopy = lums
        let lumQ75 = Stats.percentile(&lumCopy, 75.0)
        var top0: [Float] = [], top1: [Float] = [], top2: [Float] = []
        var all0: [Float] = [], all1: [Float] = [], all2: [Float] = []
        all0.reserveCapacity(litPixels.count); all1.reserveCapacity(litPixels.count); all2.reserveCapacity(litPixels.count)
        for (p, lum) in zip(litPixels, lums) {
            all0.append(p.0); all1.append(p.1); all2.append(p.2)
            if lum >= lumQ75 {
                top0.append(p.0); top1.append(p.1); top2.append(p.2)
            }
        }
        let rMed = Stats.median(&all0), gMed = Stats.median(&all1), bMed = Stats.median(&all2)
        let rHi = top0.isEmpty ? rMed : Stats.median(&top0)
        let gHi = top1.isEmpty ? gMed : Stats.median(&top1)
        let bHi = top2.isEmpty ? bMed : Stats.median(&top2)

        let orangeMask = (rHi > gHi * 1.22 && gHi > bHi * 1.15) || (rMed > gMed * 1.22 && gMed > bMed * 1.15)
        if orangeMask {
            let inv = (1.0 / max(rHi, 1.0), 1.0 / max(gHi, 1.0), 1.0 / max(bHi, 1.0))
            var normC = litPixels.map { chromaOf(($0.0 * inv.0, $0.1 * inv.1, $0.2 * inv.2)) }
            var normCopy = normC
            let normP50 = Stats.percentile(&normCopy, 50.0)
            let normP90 = Stats.percentile(&normC, 90.0)
            if irLane && normP90 < 0.07 && normP50 < 0.035 && !irAbsorbs(ir, rows: validRows, cols: colIndices) {
                return .bwc41
            }
            return .c41
        }

        if medChroma < 0.07 && q90Chroma < 0.14 {
            if !irLane || irAbsorbs(ir, rows: validRows, cols: colIndices) {
                return .bw
            }
            return .bwc41
        }

        let darkCount = validRowMeans.filter { $0 < 2200.0 }.count
        let darkFrac = Float(darkCount) / Float(validRowMeans.count)
        var meanCopy = validRowMeans
        let gapP05 = Stats.percentile(&meanCopy, 5.0)
        let gapP95 = Stats.percentile(&validRowMeans, 95.0)
        if darkFrac >= 0.03 && gapP05 < 2200.0 && gapP95 > 8000.0 {
            return .slide
        }
        return .c41
    }

    public static func inferFilmKindFromRaw(_ rawURL: URL) -> FilmKind? {
        guard let raw = try? RawFile(url: rawURL), raw.sampleCount > 0 else { return nil }
        let layout: RowLayout? = Flat.flatRowLayout(rawURL).map { RowLayout(rowSamples: $0.0, irLane: $0.1) }
            ?? raw.withSamples { Decode.detectRowLayout($0) }
        guard let layout = layout else { return nil }
        let lw = layout.rowSamples, width = layout.width
        let lines = raw.sampleCount / lw
        guard lines > 0, width > 0 else { return nil }

        let marker = raw.withSamples { samples in
            Decode.markerColumn(samples: samples, lines: min(lines, 500), rowSamples: lw, minFrac: 0.6, sampleRows: min(lines, 500))
                ?? Decode.markerColumn(samples: samples, lines: lines, rowSamples: lw, minFrac: 0.6, sampleRows: 3000)
        }

        let resynced: [Int]? = marker.flatMap { m in
            raw.withBytes { bytes in
                let ro = Decode.buildRowOffsets(rawBytes: bytes, rowBytes: lw * 2, initialMarkerCol: m)
                return (ro.resyncs > 0 && !ro.offsets.isEmpty) ? ro.offsets : nil
            }
        }

        var ch: [PlaneU16]
        var pickedOffsets: [Int]?
        var sampledRows: [UInt16]?
        let mVal = marker ?? 0

        if let offsets = resynced {
            let idxs = sampleRowIndices(offsets.count)
            let picked = idxs.map { offsets[$0] }
            pickedOffsets = picked
            ch = raw.withBytes { Decode.deinterleaveOffsets(rawBytes: $0, offsets: picked[...], width: width) }
        } else {
            let idxs = sampleRowIndices(lines)
            let nS = idxs.count
            var sImg = [UInt16](repeating: 0, count: nS * lw)
            raw.withSamples { samples in
                for (dstY, srcY) in idxs.enumerated() {
                    let sOff = srcY * lw
                    let dOff = dstY * lw
                    for k in 0..<lw { sImg[dOff + k] = samples[sOff + k] }
                }
            }
            sampledRows = sImg
            ch = sImg.withUnsafeBufferPointer { buf in
                Decode.deinterleave(samples: buf, rowRange: 0..<nS, rowSamples: lw, width: width, marker: mVal)
            }
        }

        let nSampled = ch[0].rows
        guard nSampled > 0 else { return nil }
        var rgb = ImageU16(rows: nSampled, cols: width, channels: 3)
        for y in 0..<nSampled {
            for x in 0..<width {
                for c in 0..<3 {
                    rgb[y, x, c] = ch[c][y, x]
                }
            }
        }

        var flatJson: FlatJson?
        if let (_, fj) = Flat.findFlatField(raw: rawURL, eepromDir: nil, width: width),
           let ff = try? Flat.loadFlatField(fj, width: width) {
            Flat.applyFlatField(&rgb, flat: ff)
            flatJson = fj
        }

        var irPlane: PlaneU16?
        if layout.irLane {
            if let picked = pickedOffsets {
                if let fj = flatJson,
                   let p = raw.withBytes({ try? ICE.irPlaneOffsets(rawBytes: $0, offsets: picked, width: width, flat: fj, rows: nSampled, metering: 0.9) }) {
                    irPlane = ICE.irToU16(p)
                } else {
                    var p = PlaneU16(rows: nSampled, cols: width)
                    raw.withBytes { bytes in
                        for y in 0..<nSampled {
                            for x in 0..<width {
                                p[y, x] = Decode.readU16LE(bytes, picked[y] + 2 * (3 * width + x))
                            }
                        }
                    }
                    irPlane = p
                }
            } else if let sImg = sampledRows {
                if let fj = flatJson,
                   let p = sImg.withUnsafeBufferPointer({ try? ICE.irPlane(samples: $0, lines: nSampled, rowSamples: lw, marker: mVal, flat: fj, rows: nSampled, metering: 0.9) }) {
                    irPlane = ICE.irToU16(p)
                } else {
                    var p = PlaneU16(rows: nSampled, cols: width)
                    for y in 0..<nSampled {
                        for x in 0..<width {
                            p[y, x] = sImg[y * lw + ((3 * width + x + mVal) % lw)]
                        }
                    }
                    irPlane = p
                }
            }
        }

        return inferFilmKind(rgb: rgb, irLane: layout.irLane, ir: irPlane)
    }
}
