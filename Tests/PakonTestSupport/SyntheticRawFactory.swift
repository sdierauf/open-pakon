import Foundation
import PakonProto

/// Fast synthetic Base-16+IR raw generator using prebuilt template rows + `memcpy`
/// so full-resolution E2E scans run in milliseconds even in Debug builds.
public enum SyntheticRawFactory {
    public static func makeBase16IRRaw(frames: Int = 2) -> Data {
        let rowSamples = 8000
        let width = 2000
        let frameRows = 2800
        let gapRows = 400
        let totalRows = gapRows + frames * (frameRows + gapRows)
        let rowBytes = rowSamples * MemoryLayout<UInt16>.stride

        // Prebuild a gap row (unexposed orange film base)
        var gapRow = [UInt16](repeating: 0, count: rowSamples)
        for x in 0..<width {
            let off = 3 * x
            gapRow[off] = (x == 0) ? (42000 | 1) : (42000 & ~1)
            gapRow[off + 1] = 31000 & ~1
            gapRow[off + 2] = 20000 & ~1
            gapRow[3 * width + x] = 52000 & ~1
        }

        // Prebuild 16 distinct banded rows per frame style so framing/auto-grade see real variation
        let bands = 16
        var frameTemplates: [[[UInt16]]] = []
        for style in 0..<2 {
            var styleRows: [[UInt16]] = []
            styleRows.reserveCapacity(bands)
            for bIdx in 0..<bands {
                let fy = Double(bIdx) / Double(bands - 1)
                var row = [UInt16](repeating: 0, count: rowSamples)
                for x in 0..<width {
                    let fx = Double(x) / Double(width - 1)
                    let r: UInt16
                    let g: UInt16
                    let b: UInt16
                    if style == 0 {
                        if fy < 0.40 {
                            let wave = sin(fx * Double.pi * 4.0) * 0.5 + 0.5
                            r = UInt16(1500 + fy * 3500 + wave * 1200)
                            g = UInt16(2200 + fy * 4000 + wave * 1400)
                            b = UInt16(2800 + (0.40 - fy) * 5000)
                        } else if fy < 0.72 {
                            r = UInt16(3000 + fx * 11000)
                            g = UInt16(4200 + (1.0 - fx) * 9000)
                            b = UInt16(3200 + (fy - 0.40) * 26000)
                        } else {
                            r = UInt16(10000 + (1.0 - fx) * 12000)
                            g = UInt16(9000 + fx * 11000)
                            b = UInt16(7500 + (fy - 0.72) * 28000)
                        }
                    } else {
                        let d = (fx + fy) * 0.5
                        r = UInt16(1500 + d * 18000)
                        g = UInt16(2200 + (1.0 - fx) * 16000)
                        b = UInt16(2200 + (1.0 - fy) * 15000)
                    }
                    let off = 3 * x
                    row[off] = (x == 0) ? (r | 1) : (r & ~1)
                    row[off + 1] = g & ~1
                    row[off + 2] = b & ~1
                    row[3 * width + x] = 52000 & ~1
                }
                styleRows.append(row)
            }
            frameTemplates.append(styleRows)
        }

        var data = Data(count: totalRows * rowBytes)
        data.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress else { return }
            gapRow.withUnsafeBytes { gapRaw in
                let gapPtr = gapRaw.baseAddress!
                for y in 0..<totalRows {
                    let rel = y - gapRows
                    let inFrame = rel >= 0 && (rel % (frameRows + gapRows)) < frameRows
                    let dst = dstBase.advanced(by: y * rowBytes)
                    if inFrame {
                        let frameIdx = max(0, rel / (frameRows + gapRows))
                        let style = frameIdx % 2
                        let yInFrame = rel % (frameRows + gapRows)
                        let bandIdx = min(bands - 1, (yInFrame * bands) / frameRows)
                        _ = frameTemplates[style][bandIdx].withUnsafeBytes { rowRaw in
                            memcpy(dst, rowRaw.baseAddress!, rowBytes)
                        }
                    } else {
                        memcpy(dst, gapPtr, rowBytes)
                    }
                }
            }
        }
        return data
    }

    public static func makeBase16CalRecord(eeprom: Eeprom, film: FilmKind = .c41, ir: Bool = true) throws -> CalRecord {
        let model: ScannerModel = (eeprom.scannerType == EepromLayout.typeF135) ? .f135 : .f135Plus
        let offset = eeprom.base(.b16).offset
        let mode = try Setup.scanMode(model: model, base: 16, ir: ir, eepromOffset: offset)
        let linePx = mode.low89 != 0 ? 0 : Int(mode.pixelEnd - mode.pixelStart)
        let now = Int64(Date().timeIntervalSince1970)
        let nt = LightCal.nch * linePx
        let px0 = max(0, linePx - 2000)
        var dark = [Double](repeating: 400.0, count: nt)
        var bright = [Double](repeating: 400.0, count: nt)
        for ch in 0..<3 {
            let baseIdx = ch * linePx
            for x in px0..<linePx {
                bright[baseIdx + x] = 58000.0
            }
        }
        if LightCal.nch >= 4 {
            let baseIdx = 3 * linePx
            for x in px0..<linePx {
                bright[baseIdx + x] = 36000.0
                dark[baseIdx + x] = 4800.0
            }
        }
        return CalRecord(
            serial: eeprom.serial,
            offset: UInt32(offset),
            film: film,
            when: now,
            whenFull: now,
            gain: [13, 13, 13],
            off: [-8, -8, -8],
            cur: [4, 21, 14, 4],
            duty: [381, 235, 79, 523],
            linePx: linePx,
            linesDark: 20,
            linesBright: 20,
            dark: dark,
            bright: bright
        )
    }
}
