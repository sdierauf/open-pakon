import Foundation
import CoreGraphics
import ImageIO
import Testing
import PakonImage
import PakonImageCore
@testable import PakonImageOutput
import PakonTestFixtures

@Suite("Output Metadata, DNG, Grey & ProdTable")
struct OutputTests {
    @Test("JPEG and TIFF16 carry embedded ICC colorspace and EXIF/TIFF tags via CGImageSource")
    func outputEmbeddedIccAndMetadata() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-out-test")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w = 16, h = 12
        var u8 = ImageU8(rows: h, cols: w, channels: 3)
        for i in 0..<(w * h) {
            u8.data[3 * i] = UInt8((i * 17) % 256)
            u8.data[3 * i + 1] = UInt8((i * 29) % 256)
            u8.data[3 * i + 2] = UInt8((i * 43) % 256)
        }
        let film = FilmInfo(name: "Kodak Portra 400", iso: 400, product: 1, generation: 2)
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        let jpgURL = dir.appendingPathComponent("frame.jpg")
        try Output.writeJpeg(url: jpgURL, img: u8, quality: 92, film: film, captureDate: date)
        let jpgSrc = try #require(CGImageSourceCreateWithURL(jpgURL as CFURL, nil))
        let jpgProps = try #require(CGImageSourceCopyPropertiesAtIndex(jpgSrc, 0, nil) as? [String: Any])
        #expect(jpgProps[kCGImagePropertyPixelWidth as String] as? Int == w)
        #expect(jpgProps[kCGImagePropertyPixelHeight as String] as? Int == h)
        #expect((jpgProps[kCGImagePropertyProfileName as String] as? String)?.isEmpty == false)
        let jpgExif = try #require(jpgProps[kCGImagePropertyExifDictionary as String] as? [String: Any])
        let jpgIso = jpgExif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int]
        #expect(jpgIso?.contains(400) == true)
        #expect((jpgExif[kCGImagePropertyExifDateTimeOriginal as String] as? String)?.isEmpty == false)
        // APP1 Exif must immediately follow SOI (FF D8), before JFIF APP0,
        // so Apple ImageIO populates {TIFF} (Software, ImageDescription, DateTime).
        let jpgBytes = try Data(contentsOf: jpgURL)
        #expect(jpgBytes.count >= 10)
        #expect(jpgBytes[0] == 0xFF && jpgBytes[1] == 0xD8)
        #expect(jpgBytes[2] == 0xFF && jpgBytes[3] == 0xE1)
        #expect(Data(jpgBytes[6..<12]) == Data("Exif\0\0".utf8))
        let jpgTiff = try #require(jpgProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        #expect(jpgTiff[kCGImagePropertyTIFFSoftware as String] as? String == "OpenPakon")
        #expect(jpgTiff[kCGImagePropertyTIFFImageDescription as String] as? String == "Kodak Portra 400")
        #expect(jpgTiff[kCGImagePropertyTIFFMake as String] as? String == "Kodak")
        #expect(jpgTiff[kCGImagePropertyTIFFModel as String] as? String == "Pakon F-135+")
        #expect((jpgTiff[kCGImagePropertyTIFFDateTime as String] as? String)?.isEmpty == false)

        var u16 = ImageU16(rows: h, cols: w, channels: 3)
        for i in 0..<u16.data.count { u16.data[i] = UInt16(u8.data[i]) * 257 }
        let tiffURL = dir.appendingPathComponent("frame.tif")
        try Output.writeTiff16(url: tiffURL, pic: .rgb(u16), film: film, captureDate: date)
        let tiffSrc = try #require(CGImageSourceCreateWithURL(tiffURL as CFURL, nil))
        let tiffProps = try #require(CGImageSourceCopyPropertiesAtIndex(tiffSrc, 0, nil) as? [String: Any])
        #expect(tiffProps[kCGImagePropertyPixelWidth as String] as? Int == w)
        #expect(tiffProps[kCGImagePropertyDepth as String] as? Int == 16)
        #expect((tiffProps[kCGImagePropertyProfileName as String] as? String)?.isEmpty == false)
        let tiffDict = try #require(tiffProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        #expect(tiffDict[kCGImagePropertyTIFFImageDescription as String] as? String == "Kodak Portra 400")
        #expect((tiffDict[kCGImagePropertyTIFFDateTime as String] as? String)?.isEmpty == false)
        let tiffExif = try #require(tiffProps[kCGImagePropertyExifDictionary as String] as? [String: Any])
        #expect((tiffExif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.contains(400) == true)
        #expect((tiffExif[kCGImagePropertyExifDateTimeOriginal as String] as? String)?.isEmpty == false)

        // Grey Picture16 export embeds Gray Gamma 2.2 ICC
        var gPlane = PlaneU16(rows: h, cols: w)
        for i in 0..<(w * h) { gPlane.data[i] = UInt16(i * 100) }
        let greyURL = dir.appendingPathComponent("grey.tif")
        try Output.writeTiff16(url: greyURL, pic: .grey(gPlane), film: film, captureDate: date)
        let greySrc = try #require(CGImageSourceCreateWithURL(greyURL as CFURL, nil))
        let greyProps = try #require(CGImageSourceCopyPropertiesAtIndex(greySrc, 0, nil) as? [String: Any])
        #expect(greyProps[kCGImagePropertyPixelWidth as String] as? Int == w)
        #expect(greyProps[kCGImagePropertyColorModel as String] as? String == kCGImagePropertyColorModelGray as String)
        #expect(greyProps[kCGImagePropertyProfileName as String] as? String == "Gray Gamma 2.2")

        // B&W 8-bit JPEG export embeds Gray Gamma 2.2 ICC
        var g8 = ImageU8(rows: h, cols: w, channels: 1)
        for i in 0..<(w * h) { g8.data[i] = UInt8((i * 13) % 256) }
        let greyJpgURL = dir.appendingPathComponent("grey.jpg")
        try Output.writeJpeg(url: greyJpgURL, img: g8, quality: 92, film: nil, captureDate: nil)
        let greyJpgSrc = try #require(CGImageSourceCreateWithURL(greyJpgURL as CFURL, nil))
        let greyJpgProps = try #require(CGImageSourceCopyPropertiesAtIndex(greyJpgSrc, 0, nil) as? [String: Any])
        #expect(greyJpgProps[kCGImagePropertyColorModel as String] as? String == kCGImagePropertyColorModelGray as String)
        #expect(greyJpgProps[kCGImagePropertyProfileName as String] as? String == "Gray Gamma 2.2")
    }

    @Test("nlpNegative(negmat: nil), pakonCameraDngPixels, and writeLinearDng produce valid distinct 16-bit buffers")
    func nlpAndSlideDngFallbacks() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-dng-test")
        defer { try? FileManager.default.removeItem(at: dir) }

        var raw = ImageU16(rows: 8, cols: 8, channels: 3)
        for i in 0..<64 {
            raw.data[3 * i] = UInt16(18000 + i * 20)
            raw.data[3 * i + 1] = UInt16(16000 + i * 15)
            raw.data[3 * i + 2] = UInt16(14000 + i * 10)
        }
        let nlp = Output.nlpNegative(raw: raw, negmat: nil, base: nil)
        #expect(nlp.rows == 8 && nlp.cols == 8 && nlp.channels == 3)
        #expect(nlp.data.contains(where: { $0 > 0 }))

        let dngSlide = Output.pakonCameraDngPixels(raw: raw, base: nil, c41: false, redScale: 1.0)
        let dngC41 = Output.pakonCameraDngPixels(raw: raw, base: nil, c41: true, redScale: 1.0)
        #expect(dngSlide.rows == 8 && dngSlide.cols == 8 && dngSlide.channels == 3)
        #expect(dngSlide.data.contains(where: { $0 > 0 }))
        #expect(dngC41.data.contains(where: { $0 > 0 }))

        let slideURL = dir.appendingPathComponent("slide.dng")
        let c41URL = dir.appendingPathComponent("c41.dng")
        try Output.writeLinearDng(url: slideURL, raw: raw, base: nil, c41: false, redScale: 1.0, film: nil)
        try Output.writeLinearDng(url: c41URL, raw: raw, base: nil, c41: true, redScale: 1.0, film: nil)
        let slideBytes = try Data(contentsOf: slideURL)
        let c41Bytes = try Data(contentsOf: c41URL)
        #expect(slideBytes.count > 128)
        #expect(c41Bytes.count > 128)
        #expect(slideBytes != c41Bytes)
        // Parse TIFF/DNG IFD0 directly (ImageIO omits properties on tiny 8x8 photometric 34892 DNGs).
        func u16LE(_ d: Data, _ i: Int) -> UInt16 {
            UInt16(d[i]) | (UInt16(d[i + 1]) << 8)
        }
        func u32LE(_ d: Data, _ i: Int) -> UInt32 {
            UInt32(d[i]) | (UInt32(d[i + 1]) << 8) | (UInt32(d[i + 2]) << 16) | (UInt32(d[i + 3]) << 24)
        }
        func readTagAscii(_ d: Data, tag target: UInt16) -> String? {
            let ifdOff = Int(u32LE(d, 4))
            let tagCount = Int(u16LE(d, ifdOff))
            for idx in 0..<tagCount {
                let entry = ifdOff + 2 + idx * 12
                if u16LE(d, entry) == target && u16LE(d, entry + 2) == 2 {
                    let len = Int(u32LE(d, entry + 4))
                    let off = len <= 4 ? (entry + 8) : Int(u32LE(d, entry + 8))
                    return String(bytes: d[off..<(off + max(0, len - 1))], encoding: .ascii)
                }
            }
            return nil
        }
        #expect(Array(slideBytes.prefix(4)) == [0x49, 0x49, 0x2A, 0x00])
        #expect(readTagAscii(slideBytes, tag: 305) == "OpenPakon")
        #expect(readTagAscii(c41Bytes, tag: 50708) == "Kodak Pakon F-135+")
        #expect(readTagAscii(slideBytes, tag: 50708) == "Kodak Pakon F-135+ (Linear)")
    }

    @Test("cgImage(fromRGB8:) tags sRGB (3-ch) and Generic Gray Gamma 2.2 (1-ch)")
    func cgImageColorSpaceTagging() throws {
        let rgb = ImageU8(rows: 4, cols: 4, channels: 3)
        let cgRgb = try #require(Output.cgImage(fromRGB8: rgb))
        #expect(cgRgb.colorSpace?.name == CGColorSpace.sRGB)

        let gray = ImageU8(rows: 4, cols: 4, channels: 1)
        let cgGray = try #require(Output.cgImage(fromRGB8: gray))
        #expect(cgGray.colorSpace?.name == CGColorSpace.genericGrayGamma2_2)
    }

    @Test("ICC profiles: Gray Gamma 2.2 monochrome, 1024-pt sRGB curv, and 1024-pt ROMM linear toe")
    func iccProfilesValidAndHighPrecision() throws {
        func u32BE(_ d: Data, _ i: Int) -> UInt32 {
            (UInt32(d[i]) << 24) | (UInt32(d[i + 1]) << 16) | (UInt32(d[i + 2]) << 8) | UInt32(d[i + 3])
        }
        func u16BE(_ d: Data, _ i: Int) -> UInt16 {
            (UInt16(d[i]) << 8) | UInt16(d[i + 1])
        }
        func findTag(_ icc: Data, sig: String) -> (off: Int, size: Int)? {
            let sigBytes = Array(sig.utf8)
            let count = Int(u32BE(icc, 128))
            for i in 0..<count {
                let e = 132 + i * 12
                if Array(icc[e..<(e + 4)]) == sigBytes {
                    return (Int(u32BE(icc, e + 4)), Int(u32BE(icc, e + 8)))
                }
            }
            return nil
        }

        // Gray Gamma 2.2 parses as monochrome
        let grayCS = try #require(CGColorSpace(iccData: Output.grayGamma22IccProfile as CFData))
        #expect(grayCS.model == .monochrome)
        #expect(findTag(Output.grayGamma22IccProfile, sig: "kTRC") != nil)

        // sRGB curv has 1024 entries
        let srgbCS = try #require(CGColorSpace(iccData: Output.srgbIccProfile as CFData))
        #expect(srgbCS.model == .rgb)
        let srgbTrc = try #require(findTag(Output.srgbIccProfile, sig: "rTRC"))
        #expect(Int(u32BE(Output.srgbIccProfile, srgbTrc.off + 8)) == 1024)

        // ProPhoto ROMM curv has 1024 entries and includes the linear toe (s / 16)
        let rommCS = try #require(CGColorSpace(iccData: Output.prophotoIccProfile as CFData))
        #expect(rommCS.model == .rgb)
        let rommTrc = try #require(findTag(Output.prophotoIccProfile, sig: "rTRC"))
        #expect(Int(u32BE(Output.prophotoIccProfile, rommTrc.off + 8)) == 1024)
        // Entry 1: s = 1/1023, linear toe s/16 * 65535 = 4.00 -> 4 (pure gamma 1.8 would give 0)
        let entry1 = u16BE(Output.prophotoIccProfile, rommTrc.off + 12 + 2)
        #expect(entry1 == 4)
        // Entry 32: s = 32/1023 = 0.0312805 (right above meet point 1/32 = 0.03125)
        let s32 = 32.0 / 1023.0
        let expected32 = UInt16((pow(s32, 1.8) * 65535.0).rounded())
        #expect(u16BE(Output.prophotoIccProfile, rommTrc.off + 12 + 32 * 2) == expected32)
    }

    @Test("Baseline TIFF 6.0 tags on tiff16Header are sorted and ExifVersion is emitted with ISO-only")
    func baselineTiffTagsAndExifVersion() throws {
        func u16LE(_ d: Data, _ i: Int) -> UInt16 { UInt16(d[i]) | (UInt16(d[i + 1]) << 8) }
        func u32LE(_ d: Data, _ i: Int) -> UInt32 {
            UInt32(d[i]) | (UInt32(d[i + 1]) << 8) | (UInt32(d[i + 2]) << 16) | (UInt32(d[i + 3]) << 24)
        }
        let pic = Picture16.rgb(ImageU16(rows: 2, cols: 2, channels: 3))
        let filmIsoOnly = FilmInfo(name: "Test Film", iso: 800, product: 1, generation: 1)
        let hdr = Output.tiff16Header(pic: pic, film: filmIsoOnly, icc: Output.srgbIccProfile, captureDate: nil)
        let ifdOff = Int(u32LE(hdr, 4))
        let count = Int(u16LE(hdr, ifdOff))
        var tags: [UInt16] = []
        for i in 0..<count {
            tags.append(u16LE(hdr, ifdOff + 2 + i * 12))
        }
        #expect(tags == tags.sorted())
        for required: UInt16 in [271, 272, 282, 283, 296, 305] {
            #expect(tags.contains(required))
        }
        // ExifVersion (36864) emitted even when iso > 0 && captureDate == nil
        let exifTags = FilmMetadata.exifIfdTags(film: filmIsoOnly, captureDate: nil)
        #expect(exifTags.map(\.tag) == exifTags.map(\.tag).sorted())
        let ver = try #require(exifTags.first(where: { $0.tag == 36864 }))
        #expect(ver.value == Data("0231".utf8))
    }

    @Test("xmlEscape strips XML 1.0 illegal controls and asciiZ strips NUL and non-ASCII")
    func xmlAndAsciiSanitization() {
        let dirty = "A\u{00}B\u{08}C\tD\nE\u{0B}F\u{0C}G\rH\u{1F}I&<>"
        #expect(FilmMetadata.xmlEscape(dirty) == "ABC\tD\nEFG\rHI&amp;&lt;&gt;")

        let asciiDirty = "Kodak\0éPortra\u{00FF}400"
        let encoded = Output.asciiZ(asciiDirty)
        #expect(String(bytes: encoded.dropLast(), encoding: .ascii) == "KodakPortra400")
        #expect(encoded.last == 0)
        #expect(!encoded.dropLast().contains(0))
    }

    @Test("toU8 rounds half-up with clamp and parallel autoBlackPointWithin is deterministic")
    func toU8RoundingAndParallelBlackPoint() {
        var rgb = ImageU16(rows: 1, cols: 2, channels: 3)
        rgb.data = [0, 127, 128, 383, 65407, 65535]
        let u8 = Output.toU8(.rgb(rgb))
        #expect(u8.data == [0, 0, 1, 1, 255, 255])

        // Enough rows to exercise parallelRowRanges chunks (> 16)
        let h = 64, w = 32
        var planeA = PlaneU16(rows: h, cols: w)
        var planeB = PlaneU16(rows: h, cols: w)
        for i in 0..<(h * w) {
            let v = UInt16(4000 + (i * 19) % 50000)
            planeA.data[i] = v
            planeB.data[i] = v
        }
        Output.autoBlackPointWithin(&planeA, inset: 0.05)
        Output.autoBlackPointWithin(&planeB, inset: 0.05)
        #expect(planeA.data == planeB.data)
        #expect(planeA.data.min()! < 4000)
    }

    @Test("ProdTable loads committed DPI fixture and resolves known film ISO entries")
    func prodTableLoads() throws {
        let url = try TestFixtures.prodCodeTable()
        let table = ProdTable.read(url: url)
        #expect(table.lookup(product: 2, generation: 0)?.iso == 100)
        #expect(table.lookup(product: 2, generation: 10)?.iso == 1600)
        #expect(table.lookup(product: 2, generation: 11)?.iso == 3200)
        let fakeRaw = URL(fileURLWithPath: "/nonexistent/pakon_missing.raw")
        #expect(FilmMetadata.codeForRaw(fakeRaw) == nil)
    }
}
