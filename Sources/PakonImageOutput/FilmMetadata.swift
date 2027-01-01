import Foundation
import PakonSidecar
import PakonImageCore

package enum FilmMetadata {
    package static func codeForRaw(_ raw: URL) -> (Int32, Int32)? {
        guard let dict = Sidecar.getDict(raw, section: .dx) else { return nil }
        func intVal(_ k: String) -> Int32? {
            if let n = dict[k] as? NSNumber { return n.int32Value }
            if let s = dict[k] as? String, let v = Int32(s) { return v }
            return nil
        }
        guard let p = intVal("product"), let g = intVal("generation") else { return nil }
        return (p, g)
    }

    static func xmlEscape(_ s: String) -> String {
        var out = String()
        out.reserveCapacity(s.count)
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D {
                continue
            }
            switch scalar {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func asciiZ(_ s: String) -> Data {
        Output.asciiZ(s)
    }

    private static func gregorianComponents(_ date: Date, timeZone: TimeZone) -> DateComponents {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }

    package static func exifDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let c = gregorianComponents(date, timeZone: timeZone)
        return String(
            format: "%04d:%02d:%02d %02d:%02d:%02d",
            c.year ?? 1970, c.month ?? 1, c.day ?? 1,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    package static func exifOffset(_ date: Date, timeZone: TimeZone = .current) -> String {
        let secs = timeZone.secondsFromGMT(for: date)
        let sign = secs >= 0 ? "+" : "-"
        let absMins = abs(secs) / 60
        return String(format: "%@%02d:%02d", sign, absMins / 60, absMins % 60)
    }

    package static func xmpIsoDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let c = gregorianComponents(date, timeZone: timeZone)
        let offset = exifOffset(date, timeZone: timeZone)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d%@",
            c.year ?? 1970, c.month ?? 1, c.day ?? 1,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0,
            offset
        )
    }

    package static func exifIfdTags(film: FilmInfo?, captureDate: Date?, timeZone: TimeZone = .current) -> [TiffTag] {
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
            tags.append((36867, 2, 20, dateBytes))
            tags.append((36868, 2, 20, dateBytes))
            tags.append((36880, 2, 7, offsetBytes))
            tags.append((36881, 2, 7, offsetBytes))
            tags.append((36882, 2, 7, offsetBytes))
        }
        if !tags.isEmpty {
            tags.append((36864, 7, 4, Data("0231".utf8)))
        }
        tags.sort { $0.tag < $1.tag }
        return tags
    }

    package static func xmp(film: FilmInfo) -> Data {
        xmp(film: film, captureDate: nil)!
    }

    package static func xmp(film: FilmInfo?, captureDate: Date? = nil, timeZone: TimeZone = .current) -> Data? {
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

    package static func exif(film: FilmInfo?, captureDate: Date? = nil, timeZone: TimeZone = .current) -> Data? {
        if film == nil && captureDate == nil { return nil }
        var ifd0: [TiffTag] = []
        if let n = film?.name {
            let b = asciiZ(n)
            ifd0.append((270, 2, UInt32(b.count), b))
        }
        let make = asciiZ("Kodak")
        ifd0.append((271, 2, UInt32(make.count), make))
        let model = asciiZ("Pakon F-135+")
        ifd0.append((272, 2, UInt32(model.count), model))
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

