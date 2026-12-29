import Foundation
import Testing
@testable import PakonImage
@testable import PakonImageAutoGrade
@testable import PakonImageColour
@testable import PakonImageContracts
@testable import PakonImageCore

@Suite("AutoGrade Foundation: Orient.applyF32 & ActiveFrameROI")
struct AutoGradeFoundationTests {
    // MARK: - Orient.applyF32 vs Orient.applyU8

    @Test("Orient.applyF32 matches Orient.applyU8 across all 8 D4 orientations and multiple baseK values")
    func orientApplyF32MatchesU8() {
        let rows = 12
        let cols = 17
        var u8Data = [UInt8](repeating: 0, count: rows * cols * 3)
        var f32Data = [Float](repeating: 0, count: rows * cols * 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                let r = UInt8((y * 19 + x * 7) % 256)
                let g = UInt8((y * 11 + x * 13 + 40) % 256)
                let b = UInt8((y * 3 + x * 29 + 90) % 256)
                u8Data[off] = r
                u8Data[off + 1] = g
                u8Data[off + 2] = b
                f32Data[off] = Float(r)
                f32Data[off + 1] = Float(g)
                f32Data[off + 2] = Float(b)
            }
        }
        let imgU8 = ImageU8(rows: rows, cols: cols, channels: 3, data: u8Data)
        let imgF32 = ImageF32(rows: rows, cols: cols, channels: 3, data: f32Data)

        let rotates: [Int32] = [0, 90, 180, 270]
        let flips: [(Bool, Bool)] = [(false, false), (true, false), (false, true), (true, true)]
        let baseKs = [0, 1, 2, 3]

        for baseK in baseKs {
            for rot in rotates {
                for (fh, fv) in flips {
                    let orient = Orient(rotate: rot, flipH: fh, flipV: fv)
                    let outU8 = orient.applyU8(imgU8, baseK: baseK)
                    let outF32 = orient.applyF32(imgF32, baseK: baseK)
                    #expect(outF32.rows == outU8.rows)
                    #expect(outF32.cols == outU8.cols)
                    #expect(outF32.channels == outU8.channels)
                    #expect(outF32.data.count == outU8.data.count)
                    for i in 0..<outU8.data.count {
                        #expect(outF32.data[i] == Float(outU8.data[i]))
                    }
                }
            }
        }
    }

    // MARK: - ActiveFrameROI

    private static func makeTexturedImage(rows: Int, cols: Int, base: Int = 128, amp: Int = 40) -> ImageU8 {
        var data = [UInt8](repeating: 0, count: rows * cols * 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let wave = ((x * 7 + y * 13) % max(1, amp * 2)) - amp
                let v = UInt8(min(255, max(0, base + wave)))
                let off = (y * cols + x) * 3
                data[off] = v
                data[off + 1] = UInt8(min(255, max(0, Int(v) + ((x % 5) - 2) * 3)))
                data[off + 2] = UInt8(min(255, max(0, Int(v) + ((y % 5) - 2) * 3)))
            }
        }
        return ImageU8(rows: rows, cols: cols, channels: 3, data: data)
    }

    @Test("detectActiveROI handles borderless, black letterbox, white border, and moody dark night scenes")
    func activeROIDetectionCases() {
        let rows = 200
        let cols = 300
        let defX = Int((Double(cols) * 0.06).rounded())
        let defY = Int((Double(rows) * 0.06).rounded())

        // 1. Borderless textured photo stays at exact 6% inset
        let borderless = Self.makeTexturedImage(rows: rows, cols: cols, base: 128, amp: 50)
        let r1 = AutoGrade.detectActiveROI(image: borderless)
        #expect(r1 == AutoGrade.ActiveROI(x0: defX, x1: cols - defX, y0: defY, y1: rows - defY))

        // 2. Black-letterboxed pano (15% pure black bars top & bottom)
        var letterbox = Self.makeTexturedImage(rows: rows, cols: cols, base: 130, amp: 45)
        let barH = Int((Double(rows) * 0.15).rounded()) // 30 px
        for y in 0..<rows {
            if y < barH || y >= rows - barH {
                for x in 0..<cols {
                    let off = (y * cols + x) * 3
                    letterbox.data[off] = 0
                    letterbox.data[off + 1] = 0
                    letterbox.data[off + 2] = 0
                }
            }
        }
        let r2 = AutoGrade.detectActiveROI(image: letterbox)
        #expect(r2.y0 >= barH + 2 && r2.y0 <= barH + 4)
        #expect(r2.y1 <= rows - barH - 2 && r2.y1 >= rows - barH - 4)
        #expect(r2.x0 == defX && r2.x1 == cols - defX)

        // 3. White-bordered scan (14% white border left & right)
        var whiteBorder = Self.makeTexturedImage(rows: rows, cols: cols, base: 120, amp: 40)
        let barW = Int((Double(cols) * 0.14).rounded()) // 42 px
        for y in 0..<rows {
            for x in 0..<cols {
                if x < barW || x >= cols - barW {
                    let off = (y * cols + x) * 3
                    whiteBorder.data[off] = 252
                    whiteBorder.data[off + 1] = 252
                    whiteBorder.data[off + 2] = 252
                }
            }
        }
        let r3 = AutoGrade.detectActiveROI(image: whiteBorder)
        #expect(r3.x0 >= barW + 2 && r3.x0 <= barW + 4)
        #expect(r3.x1 <= cols - barW - 2 && r3.x1 >= cols - barW - 4)
        #expect(r3.y0 == defY && r3.y1 == rows - defY)

        // 4. Moody dark night scene with real texture (stdDev >= 10) is NOT over-trimmed past 6%
        let moody = Self.makeTexturedImage(rows: rows, cols: cols, base: 18, amp: 18)
        let r4 = AutoGrade.detectActiveROI(image: moody)
        #expect(r4 == AutoGrade.ActiveROI(x0: defX, x1: cols - defX, y0: defY, y1: rows - defY))
    }

    @Test("detectActiveROI handles tiny images, single-channel frames, and negative inset fractions")
    func activeROIEdgeCases() {
        let oneByOne = ImageU8(rows: 1, cols: 1, channels: 3, data: [100, 100, 100])
        let r1 = AutoGrade.detectActiveROI(image: oneByOne)
        #expect(r1 == AutoGrade.ActiveROI(x0: 0, x1: 1, y0: 0, y1: 1))

        let twoByTwo = ImageU8(rows: 2, cols: 2, channels: 1, data: [0, 255, 128, 64])
        let r2 = AutoGrade.detectActiveROI(image: twoByTwo)
        #expect(r2.x0 >= 0 && r2.x1 <= 2 && r2.x1 > r2.x0)
        #expect(r2.y0 >= 0 && r2.y1 <= 2 && r2.y1 > r2.y0)

        let rows = 100
        let cols = 120
        var gray = [UInt8](repeating: 120, count: rows * cols)
        let bar = 16
        for y in 0..<rows {
            for x in 0..<cols {
                if y < bar || y >= rows - bar {
                    gray[y * cols + x] = 0
                } else {
                    gray[y * cols + x] = UInt8(80 + ((x * 17 + y * 11) % 90))
                }
            }
        }
        let grayImg = ImageU8(rows: rows, cols: cols, channels: 1, data: gray)
        let rGray = AutoGrade.detectActiveROI(image: grayImg)
        #expect(rGray.y0 >= bar + 2 && rGray.y0 <= bar + 4)
        #expect(rGray.y1 <= rows - bar - 2 && rGray.y1 >= rows - bar - 4)

        let rNeg = AutoGrade.detectActiveROI(image: grayImg, defaultInsetFraction: -0.5, maxTrimFraction: -0.2)
        #expect(rNeg.x0 >= 0 && rNeg.x1 <= cols && rNeg.x1 > rNeg.x0)
        #expect(rNeg.y0 >= 0 && rNeg.y1 <= rows && rNeg.y1 > rNeg.y0)
    }

    // MARK: - Modern DX Fallback

    @Test("ProdTable modern DX fallback resolves product 95 to Kodak Ektar 100")
    func prodTableModernDXFallback() {
        let info = ProdTable().lookup(product: 95, generation: 11)
        #expect(info == FilmInfo(name: "Kodak Ektar 100", iso: 100, product: 95, generation: 11))
    }

    @Test("ProdTable per-generation modern DX fallback resolves UltraMax 400, Ektar 100, and Kodak 800 (97/10)")
    func prodTablePerGenerationModernDXFallback() {
        let table = ProdTable()
        let ultraMax = table.lookup(product: 95, generation: 7)
        #expect(ultraMax == FilmInfo(name: "Kodak UltraMax 400", iso: 400, product: 95, generation: 7))

        let ektar = table.lookup(product: 95, generation: 11)
        #expect(ektar == FilmInfo(name: "Kodak Ektar 100", iso: 100, product: 95, generation: 11))

        let iso800 = table.lookup(product: 97, generation: 10)
        #expect(iso800 == FilmInfo(name: "Kodak 800", iso: 800, product: 97, generation: 10))
        // Per-generation only: other generations of product 97 must not misresolve to ISO 800.
        #expect(table.lookup(product: 97, generation: 7) == nil)
        #expect(table.lookup(product: 97, generation: 9) == nil)
    }

    @Test("ProdTable zero-speed legacy entry falls through to modern per-generation fallback")
    func prodTableZeroSpeedEntryFallsThroughToModernFallback() {
        let dpi = """
        # 95 KODAK ROYAL GOLD 135
        0 100 400 1000 0 0 0 0 0 0 0 0 0 0 0 0
        # 97
        0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
        """
        let table = ProdTable.parse(dpi)
        #expect(table.lookup(product: 95, generation: 7) == FilmInfo(name: "Kodak UltraMax 400", iso: 400, product: 95, generation: 7))
        #expect(table.lookup(product: 95, generation: 11) == FilmInfo(name: "Kodak Ektar 100", iso: 100, product: 95, generation: 11))
        #expect(table.lookup(product: 95, generation: 2) == FilmInfo(name: "Kodak Royal Gold 135 400", iso: 400, product: 95, generation: 2))
        #expect(table.lookup(product: 97, generation: 10) == FilmInfo(name: "Kodak 800", iso: 800, product: 97, generation: 10))
    }

    @Test("RollEnv defaults useFalloff to false")
    func rollEnvDefaultsUseFalloffFalse() {
        let env = RollEnv(
            repoRoot: URL(fileURLWithPath: "/tmp"),
            tempDir: URL(fileURLWithPath: "/tmp")
        )
        #expect(env.useFalloff == false)
    }
}
