import Foundation
import CoreGraphics
import ImageIO
import Testing
import PakonImage
import PakonImageCore
import PakonImageOutput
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
        // ImageIO omits {TIFF} on JPEG when JFIF APP0 precedes APP1 (matching ImageTests),
        // so verify Software/ImageDescription directly in the raw APP1 payload.
        let jpgBytes = try Data(contentsOf: jpgURL)
        #expect(jpgBytes.range(of: Data("OpenPakon".utf8)) != nil)
        #expect(jpgBytes.range(of: Data("Kodak Portra 400".utf8)) != nil)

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

        // Grey Picture16 export
        var gPlane = PlaneU16(rows: h, cols: w)
        for i in 0..<(w * h) { gPlane.data[i] = UInt16(i * 100) }
        let greyURL = dir.appendingPathComponent("grey.tif")
        try Output.writeTiff16(url: greyURL, pic: .grey(gPlane), film: film, captureDate: date)
        let greySrc = try #require(CGImageSourceCreateWithURL(greyURL as CFURL, nil))
        let greyProps = try #require(CGImageSourceCopyPropertiesAtIndex(greySrc, 0, nil) as? [String: Any])
        #expect(greyProps[kCGImagePropertyPixelWidth as String] as? Int == w)
        #expect(greyProps[kCGImagePropertyColorModel as String] as? String == kCGImagePropertyColorModelGray as String)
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
        #expect(Array(slideBytes.prefix(4)) == [0x49, 0x49, 0x2A, 0x00])
        let ifdOff = Int(u32LE(slideBytes, 4))
        let tagCount = Int(u16LE(slideBytes, ifdOff))
        var softwareTag: String?
        for idx in 0..<tagCount {
            let entry = ifdOff + 2 + idx * 12
            if u16LE(slideBytes, entry) == 305 && u16LE(slideBytes, entry + 2) == 2 {
                let len = Int(u32LE(slideBytes, entry + 4))
                let off = len <= 4 ? (entry + 8) : Int(u32LE(slideBytes, entry + 8))
                softwareTag = String(bytes: slideBytes[off..<(off + max(0, len - 1))], encoding: .ascii)
            }
        }
        #expect(softwareTag == "OpenPakon")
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
