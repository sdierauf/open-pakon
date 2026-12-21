import Foundation
import PakonProto
import PakonSidecar
import PakonImageCore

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

