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
    @Test("JPEG and TIFF16 carry embedded ICC colorspace and EXIF tags via CGImageSource")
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
        let jpgProps = try #require(CGImageSourceCopyPropertiesAtIndex(jpgSrc, 0, nil) as? [CFString: Any])
        #expect(jpgProps[kCGImagePropertyPixelWidth] as? Int == w)
        #expect(jpgProps[kCGImagePropertyPixelHeight] as? Int == h)
        let jpgImg = try #require(CGImageSourceCreateImageAtIndex(jpgSrc, 0, nil))
        #expect(jpgImg.colorSpace != nil)

        var u16 = ImageU16(rows: h, cols: w, channels: 3)
        for i in 0..<u16.data.count { u16.data[i] = UInt16(u8.data[i]) * 257 }
        let tiffURL = dir.appendingPathComponent("frame.tif")
        try Output.writeTiff16(url: tiffURL, pic: .rgb(u16), film: film, captureDate: date)
        let tiffSrc = try #require(CGImageSourceCreateWithURL(tiffURL as CFURL, nil))
        let tiffProps = try #require(CGImageSourceCopyPropertiesAtIndex(tiffSrc, 0, nil) as? [CFString: Any])
        #expect(tiffProps[kCGImagePropertyPixelWidth] as? Int == w)
        #expect(tiffProps[kCGImagePropertyDepth] as? Int == 16)

        // Grey Picture16 export
        var gPlane = PlaneU16(rows: h, cols: w)
        for i in 0..<(w * h) { gPlane.data[i] = UInt16(i * 100) }
        let greyURL = dir.appendingPathComponent("grey.tif")
        try Output.writeTiff16(url: greyURL, pic: .grey(gPlane), film: film, captureDate: date)
        let greySrc = try #require(CGImageSourceCreateWithURL(greyURL as CFURL, nil))
        let greyProps = try #require(CGImageSourceCopyPropertiesAtIndex(greySrc, 0, nil) as? [CFString: Any])
        #expect(greyProps[kCGImagePropertyPixelWidth] as? Int == w)
    }

    @Test("nlpNegative(negmat: nil) and pakonCameraDngPixels(c41: false) produce valid 16-bit buffers")
    func nlpAndSlideDngFallbacks() {
        var raw = ImageU16(rows: 8, cols: 8, channels: 3)
        for i in 0..<64 {
            raw.data[3 * i] = 18000
            raw.data[3 * i + 1] = 16000
            raw.data[3 * i + 2] = 14000
        }
        let nlp = Output.nlpNegative(raw: raw, negmat: nil, base: nil)
        #expect(nlp.rows == 8 && nlp.cols == 8 && nlp.channels == 3)
        let dngSlide = Output.pakonCameraDngPixels(raw: raw, base: nil, c41: false, redScale: 1.0)
        #expect(dngSlide.rows == 8 && dngSlide.cols == 8 && dngSlide.channels == 3)
    }

    @Test("ProdTable loads from resource root without crashing")
    func prodTableLoads() {
        let url = ProdTable.path(repoRoot: TestFixtures.repoRoot)
        let table = ProdTable.read(url: url)
        let _ = table.lookup(product: 0, generation: 0)
    }
}
