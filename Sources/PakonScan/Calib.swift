import Foundation
import PakonProto
import PakonUSB

public struct CalResult: Equatable, Sendable {
    public var gain: [Int32] = [0, 0, 0]
    public var off: [Int32] = [0, 0, 0]
    public var cur: [UInt32] = [0, 0, 0, 0]
    public var duty: [UInt16] = [0, 0, 0, 0]
    public var linePx: Int = 0
    public var px0: Int = 0
    public var blackPx: Int = 0
    public var ir: Bool = false
    public var linesDark: Int = 0
    public var linesBright: Int = 0
    public var dark: [Double] = []
    public var bright: [Double] = []

    public init() {}

    init(record r: CalRecord) {
        self.gain = r.gain
        self.off = r.off
        self.cur = r.cur
        self.duty = r.duty
        self.linePx = r.linePx
        self.linesDark = r.linesDark
        self.linesBright = r.linesBright
        self.dark = r.dark
        self.bright = r.bright
    }

    static func tableMean(_ t: [Double], linePx: Int, c: Int, p0: Int, p1: Int) -> Double {
        guard p1 > p0 else { return 0.0 }
        let start = c * linePx + p0
        let end = c * linePx + p1
        var s = 0.0
        for i in start..<end { s += t[i] }
        return s / Double(p1 - p0)
    }
}

public enum Calib {
    public static let chunkBytes = 20480
    public static let streamDepth = PakonUSBIDs.defaultRingDepth
    public static let imgTimeoutMs: UInt32 = 5000
    public static let lampWaitSeconds: TimeInterval = 300.0

    private static let probeChunks = 40
    private static let probeSkipLines = 4
    private static let minContrast: Double = 3000.0
    private static let afeSettleMs: UInt64 = 300
    private static let tableLines = 128

    private static func checkStop(_ stop: AtomicFlag) throws {
        if stop.value { throw ScanError.proto("stopped") }
    }

    private static func sleepStop(ms: UInt64, stop: AtomicFlag) throws {
        var left = ms
        while left > 0 {
            try checkStop(stop)
            let step = min(left, 50)
            Thread.sleep(forTimeInterval: Double(step) / 1000.0)
            left -= step
        }
        try checkStop(stop)
    }

    private static func leds(_ cur: [UInt32]) -> LedValues {
        LedValues(r: UInt8(cur[0]), g: UInt8(cur[1]), b: UInt8(cur[2]), ir: UInt8(cur[3]))
    }

    private static func rearm(_ link: PakonLink, st: SetupState, t: UInt32) throws {
        var seq = FrameSeq()
        seq.push(.write, [BusAddress.host.rawValue, 0x01, 0x84, 0x02])
        seq.push(.command, [st.low, 0x00, 0x8A])
        seq.push(.readStatus, [st.low])
        try ScanCommand.runSeq(link, seq: seq, timeoutMs: t)
    }

    public static func probeRead(_ link: PakonLink, st: SetupState, timeoutMs: UInt32, stop: AtomicFlag, out: ScanOut) throws -> [UInt16] {
        let stream = try ImageStreamGuard(link: link, chunk: chunkBytes, depth: streamDepth)
        var buf = [UInt8](repeating: 0, count: chunkBytes)
        let maxWords = probeChunks * (chunkBytes / 2)
        var s = [UInt16](repeating: 0, count: maxWords)
        var totalWords = 0
        var carry: UInt8? = nil

        for i in 0..<probeChunks {
            try checkStop(stop)
            let got: Int
            do {
                let n = try buf.withUnsafeMutableBytes { raw in
                    try stream.link.recvImage(into: raw, timeoutMs: imgTimeoutMs)
                }
                guard n > 0 else {
                    out("probe: image read \(i): 0 bytes")
                    throw ScanError.timeout
                }
                got = n
            } catch let e {
                out("probe: image read \(i): \(e.localizedDescription)")
                throw e
            }

            var none: DxRoll? = nil
            if (try? ScanCommand.serviceEvents(stream.link, low: st.low, scn: st.scn, timeoutMs: timeoutMs, roll: &none)) == nil {
                out("probe: event service failed at read \(i)")
            }

            var srcOff = 0
            var rem = got
            let hasCarry = carry != nil
            let nWords = (hasCarry ? (got - 1) : got) / 2
            let needed = totalWords + (hasCarry ? 1 : 0) + nWords
            if needed > s.count {
                s.append(contentsOf: repeatElement(UInt16(0), count: needed - s.count))
            }
            if let prev = carry {
                s[totalWords] = UInt16(prev) | (UInt16(buf[0]) << 8)
                totalWords += 1
                srcOff = 1
                rem = got - 1
                carry = nil
            }
            if nWords > 0 {
                #if _endian(little)
                buf.withUnsafeBytes { src in
                    s.withUnsafeMutableBytes { dst in
                        if let srcBase = src.baseAddress, let dstBase = dst.baseAddress {
                            memcpy(dstBase.advanced(by: totalWords * 2), srcBase.advanced(by: srcOff), nWords * 2)
                        }
                    }
                }
                #else
                for w in 0..<nWords {
                    let lo = UInt16(buf[srcOff + 2 * w])
                    let hi = UInt16(buf[srcOff + 2 * w + 1])
                    s[totalWords + w] = lo | (hi << 8)
                }
                #endif
                totalWords += nWords
            }
            if (rem & 1) != 0 {
                carry = buf[got - 1]
            }
        }
        stream.stop()
        if totalWords < s.count {
            s.removeLast(s.count - totalWords)
        }
        return s
    }

    private static func origin(_ s: [UInt16], linePx: Int, blackPx: Int, ir: Bool, out: ScanOut) -> Int? {
        if let m = LightCal.markerOrigin(s, lineLen: LightCal.blocks(ir: ir) * linePx) {
            return m
        }
        guard ir, let o = LightCal.findOrigin(s, linePx: linePx, blackPx: blackPx, minContrast: minContrast) else {
            return nil
        }
        out("light-cal: no line marker in this read; aligned on the IR block")
        return o
    }

    private static func stats(_ s: [UInt16], g: CalResult, out: ScanOut) throws -> (CalStats, CalStats) {
        guard let o = origin(s, linePx: g.linePx, blackPx: g.blackPx, ir: g.ir, out: out) else {
            out(g.ir ? "light-cal: no light to align lines on" : "light-cal: no line marker to align on")
            throw ScanError.proto("no line alignment")
        }
        let orig = o + probeSkipLines * LightCal.blocks(ir: g.ir) * g.linePx
        let act0 = g.px0 > 0 ? g.px0 + 3 : g.blackPx + 20
        guard let black = LightCal.statsRange(s, linePx: g.linePx, ir: g.ir, origin: orig, px0: 0, px1: g.blackPx),
              let active = LightCal.statsRange(s, linePx: g.linePx, ir: g.ir, origin: orig, px0: act0, px1: g.linePx - 10) else {
            throw ScanError.proto("not enough data")
        }
        return (black, active)
    }

    private static func measure(_ link: PakonLink, st: SetupState, t: UInt32, g: CalResult, stop: AtomicFlag, out: ScanOut) throws -> (CalStats, CalStats) {
        try checkStop(stop)
        try rearm(link, st: st, t: t)
        let s = try probeRead(link, st: st, timeoutMs: t, stop: stop, out: out)
        return try stats(s, g: g, out: out)
    }

    static func geometrySet(st: SetupState, ir: Bool, offset: UInt16, lp: Int, res: inout CalResult, out: ScanOut) throws {
        let win = Int(st.reg5) - Int(st.reg4)
        let scanWin = Int(st.reg5) - Int(offset)
        guard lp > 0, offset < st.reg5, offset >= st.reg4 else {
            out("light-cal: could not measure the line width")
            throw ScanError.proto("line width")
        }
        let scanPx = (scanWin * lp + win / 2) / win
        res.ir = ir
        res.linePx = lp
        res.px0 = max(0, lp - scanPx)
        res.blackPx = (LightCal.blackPx * scanPx + 1000) / 2000
        let irMsg = ir ? "" : "; IR off, no IR block"
        out("calibration line: \(lp) px (register window \(win) px); scan \(scanPx) px from pixel \(res.px0), \(res.blackPx) black\(irMsg)")
    }

    private static func geometry(st: SetupState, ir: Bool, offset: UInt16, s: [UInt16], res: inout CalResult, out: ScanOut) throws {
        let win = Int(st.reg5) - Int(st.reg4)
        let lp: Int
        if st.low89 != 0 && ir {
            lp = LightCal.findLinePx(s, lo: win * 5 / 8, hi: win + 8, ir: true) ?? 0
        } else if st.low89 != 0 {
            lp = LightCal.markerLineLen(s).map { $0 / LightCal.blocks(ir: false) } ?? 0
        } else {
            lp = win
        }
        try geometrySet(st: st, ir: ir, offset: offset, lp: lp, res: &res, out: out)
    }

    private static func captureColumns(
        _ link: PakonLink,
        st: SetupState,
        ir: Bool,
        t: UInt32,
        linePx: Int,
        blackPx: Int,
        stop: AtomicFlag,
        out: ScanOut
    ) throws -> ([Double], Int) {
        var mean = [Double](repeating: 0.0, count: LightCal.nch * linePx)
        var lines = 0
        for read in 0..<8 {
            if lines >= tableLines { break }
            try checkStop(stop)
            try rearm(link, st: st, t: t)
            let s = try probeRead(link, st: st, timeoutMs: t, stop: stop, out: out)
            guard let o = origin(s, linePx: linePx, blackPx: blackPx, ir: ir, out: out) else {
                let mx = s.max() ?? 0
                let avg = s.isEmpty ? 0.0 : s.reduce(0.0) { $0 + Double($1) } / Double(s.count)
                out(String(format: "light-cal: could not align lines (table read %d: %d samples, mean %.0f, max %u)", read, s.count, avg, mx))
                throw ScanError.proto("table alignment")
            }
            LightCal.columnAccum(s, linePx: linePx, ir: ir, origin: o + probeSkipLines * LightCal.blocks(ir: ir) * linePx, sum: &mean, lines: &lines)
        }
        guard lines >= tableLines else {
            throw ScanError.proto("too few table lines")
        }
        let dLines = Double(lines)
        for i in 0..<mean.count { mean[i] /= dLines }
        return (mean, lines)
    }

    public static func lampWaitWithStop(
        _ link: PakonLink,
        st: SetupState,
        timeoutMs: UInt32,
        ignoreFault: Bool,
        who: String,
        stop: AtomicFlag,
        out: ScanOut
    ) throws {
        do {
            try ScanCommand.waitLampWithStop(link, low: st.low, scn: st.scn, timeoutMs: timeoutMs, limitSeconds: lampWaitSeconds, ignoreFault: ignoreFault, stop: stop) { lamp, ms in
                if ms < 1000 || (ms / 1000) % 5 == 0 {
                    out(String(format: "lamp: warming up, %.1f C (%llu s)", lamp, ms / 1000))
                }
            }
            if let (lamp, _) = try? ScanCommand.lampTemps(link, low: st.low, timeoutMs: timeoutMs) {
                out(String(format: "lamp: stable, %.1f C", lamp))
            } else {
                out("lamp: stable")
            }
        } catch ScanError.lamp(nil) {
            out("\(who): the lamp did not settle in \(Int(lampWaitSeconds)) s; switch the scanner off and on and try again")
            throw ScanError.lamp(nil)
        } catch ScanError.lamp(let s) {
            out("\(who): the scanner reports a lamp fault")
            throw ScanError.lamp(s)
        } catch {
            out("\(who): lamp check failed (\(error.localizedDescription))")
            throw error
        }
    }

    public static func lightCalRunWithStop(
        _ link: PakonLink,
        session s: ScanSession,
        timeoutMs: UInt32,
        film: FilmKind,
        withTables: Bool,
        prior: CalResult?,
        stop: AtomicFlag,
        out: ScanOut
    ) throws -> CalResult {
        defer { SessionOps.panel(link, st: s.st, word: PakonConstants.panelIdle, timeoutMs: timeoutMs, out: out) }
        return try lightCalInner(link, session: s, t: timeoutMs, film: film, withTables: withTables, prior: prior, stop: stop, out: out)
    }

    private static func lightCalInner(
        _ link: PakonLink,
        session s: ScanSession,
        t: UInt32,
        film: FilmKind,
        withTables: Bool,
        prior: CalResult?,
        stop: AtomicFlag,
        out: ScanOut
    ) throws -> CalResult {
        try checkStop(stop)
        let st = s.st
        let offset = s.offset
        let period = s.ledPeriod
        let ir = s.ir
        let density = film.density
        let nm = ["R", "G", "B", "IR"]
        var res = CalResult()
        var none: DxRoll? = nil
        _ = try? ScanCommand.serviceEvents(link, low: st.low, scn: st.scn, timeoutMs: t, roll: &none)
        SessionOps.panel(link, st: st, word: PakonConstants.panelCalibrating, timeoutMs: t, out: out)

        var gain = prior?.gain ?? [LightCal.gainStart, LightCal.gainStart, LightCal.gainStart]
        var off = prior?.off ?? [LightCal.offsetStart, LightCal.offsetStart, LightCal.offsetStart]
        let irOnly = LedValues(r: 0, g: 0, b: 0, ir: ir ? 1 : 0)
        let darkDuty: [UInt16] = [0, 0, 0, ir ? (period - 2) / 2 : 0]
        let darkEn: UInt8 = ir ? 0x02 : 0x00

        func runSetup(_ build: (inout FrameSeq) throws -> Void) throws {
            var seq = FrameSeq()
            do { try build(&seq) } catch { throw ScanError.param(error.localizedDescription) }
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: t)
        }

        try runSetup { seq in
            try Setup.leds(&seq, state: st, enable: darkEn, current: irOnly, duty: darkDuty, period: period)
            Setup.acquire(&seq, state: st, on: true)
        }

        var darkOk = false
        var clipped = [UInt32](repeating: 0, count: 3)
        for it in 1...LightCal.darkIters {
            if darkOk { break }
            try checkStop(stop)
            try runSetup { seq in
                try Setup.afe(&seq, state: st, gain: gain, offset: off)
            }
            try sleepStop(ms: afeSettleMs, stop: stop)
            let (black, _): (CalStats, CalStats)
            if it == 1 {
                try rearm(link, st: st, t: t)
                let smp = try probeRead(link, st: st, timeoutMs: t, stop: stop, out: out)
                try geometry(st: st, ir: ir, offset: offset, s: smp, res: &res, out: out)
                (black, _) = try stats(smp, g: res, out: out)
            } else {
                (black, _) = try measure(link, st: st, t: t, g: res, stop: stop, out: out)
            }
            out(String(format: "dark %u: offsets %d/%d/%d -> black means %.0f/%.0f/%.0f",
                       it, off[0], off[1], off[2], black.mean[0], black.mean[1], black.mean[2]))
            darkOk = true
            for c in 0..<3 {
                if !LightCal.darkOk(black.mean[c]) {
                    darkOk = false
                    off[c] = LightCal.darkNext(offset: off[c], blackMean: black.mean[c], run: &clipped[c])
                }
            }
        }
        guard darkOk else {
            out("light-cal: dark offsets did not converge")
            throw ScanError.proto("dark offsets did not converge")
        }

        let nled = ir ? 4 : 3
        let litEn: UInt8 = ir ? 0x03 : 0x01
        var cap = [UInt16](repeating: 0, count: 4)
        var duty = [UInt16](repeating: 0, count: 4)
        var curv: [UInt32] = [1, 1, 1, ir ? 1 : 0]
        var done = [false, false, false, !ir]
        let ceil = Setup.ledCeiling(model: st.model, irOn: ir)
        let ceilv = [UInt32(ceil.r), UInt32(ceil.g), UInt32(ceil.b), UInt32(ceil.ir)]
        for c in 0..<nled {
            cap[c] = LightCal.dutyCap(period: period, density: density[c])
            duty[c] = cap[c]
        }

        if let p = prior {
            for c in 0..<nled {
                curv[c] = min(max(p.cur[c], 1), max(ceilv[c], 1))
                duty[c] = min(max(p.duty[c], 1), period - 2)
            }
            out("current: from the last calibration, R\(curv[0]) G\(curv[1]) B\(curv[2]) IR\(curv[3])")
        } else {
            let passes = ceilv.max() ?? 8
            for pass in 1...passes {
                try checkStop(stop)
                try runSetup { seq in
                    try Setup.leds(&seq, state: st, enable: litEn, current: leds(curv), duty: duty, period: period)
                }
                try sleepStop(ms: 100, stop: stop)
                let (_, active) = try measure(link, st: st, t: t, g: res, stop: stop, out: out)
                out("current \(pass): R\(curv[0]) G\(curv[1]) B\(curv[2]) IR\(curv[3]) -> peaks \(active.peak[0])/\(active.peak[1])/\(active.peak[2])/\(active.peak[3])")
                var all = true
                for c in 0..<nled {
                    if done[c] { continue }
                    if LightCal.peakOverCap(ch: c, peak: UInt32(active.peak[c])) || curv[c] >= ceilv[c] {
                        done[c] = true
                    } else {
                        curv[c] += 1
                    }
                    all = all && done[c]
                }
                if all { break }
            }
            for c in 0..<nled {
                duty[c] = LightCal.dutyStart(cap: cap[c], current: curv[c])
            }
        }

        var converged = 0
        for it in 1...LightCal.refineIters {
            if converged >= 2 { break }
            try checkStop(stop)
            try runSetup { seq in
                try Setup.leds(&seq, state: st, enable: litEn, current: leds(curv), duty: duty, period: period)
            }
            try sleepStop(ms: converged > 0 ? 200 : 100, stop: stop)
            let (_, active) = try measure(link, st: st, t: t, g: res, stop: stop, out: out)
            out("refine \(it): duties \(duty[0])/\(duty[1])/\(duty[2])/\(duty[3]) -> peaks \(active.peak[0])/\(active.peak[1])/\(active.peak[2])/\(active.peak[3])")
            var ok = true
            for c in 0..<nled {
                let peak = UInt32(active.peak[c])
                if LightCal.dutySettled(ch: c, duty: duty[c], peak: peak, period: period) { continue }
                ok = false
                let next = LightCal.dutyNext(ch: c, duty: duty[c], peak: peak, period: period)
                if next == duty[c] && next == period - 2 {
                    if curv[c] < ceilv[c] {
                        curv[c] += 1
                    } else if c < 3 && gain[c] < LightCal.gainMax {
                        gain[c] += 1
                        try runSetup { seq in try Setup.afe(&seq, state: st, gain: gain, offset: off) }
                    } else {
                        out("light-cal: insufficient light on \(nm[c])")
                        throw ScanError.proto("insufficient light")
                    }
                }
                duty[c] = next
            }
            converged = ok ? converged + 1 : 0
        }
        guard converged >= 2 else {
            out("light-cal: duties did not converge")
            throw ScanError.proto("duties did not converge")
        }

        if withTables {
            try checkStop(stop)
            let linePx = res.linePx
            try runSetup { seq in
                try Setup.leds(&seq, state: st, enable: darkEn, current: irOnly, duty: darkDuty, period: period)
            }
            try sleepStop(ms: 200, stop: stop)
            let darkRes: ([Double], Int)
            do {
                darkRes = try captureColumns(link, st: st, ir: ir, t: t, linePx: linePx, blackPx: res.blackPx, stop: stop, out: out)
            } catch {
                out("light-cal: dark table capture failed")
                throw error
            }
            try runSetup { seq in
                try Setup.leds(&seq, state: st, enable: litEn, current: leds(curv), duty: duty, period: period)
            }
            try sleepStop(ms: 200, stop: stop)
            let brightRes: ([Double], Int)
            do {
                brightRes = try captureColumns(link, st: st, ir: ir, t: t, linePx: linePx, blackPx: res.blackPx, stop: stop, out: out)
            } catch {
                out("light-cal: bright table capture failed")
                throw error
            }
            let act0 = res.px0 > 0 ? res.px0 : res.blackPx + 20
            for (c, n) in ["R", "G", "B"].enumerated() {
                let bd = CalResult.tableMean(darkRes.0, linePx: linePx, c: c, p0: 0, p1: res.blackPx)
                let ad = CalResult.tableMean(darkRes.0, linePx: linePx, c: c, p0: act0, p1: linePx)
                let ab = CalResult.tableMean(brightRes.0, linePx: linePx, c: c, p0: act0, p1: linePx)
                out(String(format: "tables %@: %d/%d lines, dark black %.0f active %.0f (IR leak %+.0f), bright active %.0f",
                           n, darkRes.1, brightRes.1, bd, ad, ad - bd, ab))
            }
            res.dark = darkRes.0
            res.bright = brightRes.0
            res.linesDark = darkRes.1
            res.linesBright = brightRes.1
        }
        res.cur = curv
        res.duty = duty
        res.gain = gain
        res.off = off
        return res
    }

    public static func scanCalibrateWithStop(
        _ link: PakonLink,
        session s: ScanSession,
        timeoutMs: UInt32,
        eepromDir: URL,
        film: FilmKind,
        force: Bool,
        stop: AtomicFlag,
        out: ScanOut
    ) throws -> CalResult {
        try checkStop(stop)
        let st = s.st
        let offset = s.offset
        let period = s.ledPeriod
        let linePx = st.low89 != 0 ? 0 : Int(st.reg5 - st.reg4)
        let cachePath = CalCache.path(dir: eepromDir, film: film, base: s.base, ir: s.ir)
        let rec = cachePath.flatMap { CalCache.load(from: $0, serial: s.eeprom.serial, offset: UInt32(offset), film: film, linePx: linePx) }
        let now = Int64(Date().timeIntervalSince1970)
        var when = rec?.when ?? 0
        var whenFull = rec?.whenFull ?? 0
        let act: CalAction = force ? .full : CalCache.needed(now: now, when: when, whenFull: whenFull)

        if force {
            out("calibration: full (forced)")
        } else if rec == nil {
            out("calibration: full (none saved for \(film.name), Base \(s.base))")
        } else {
            out("calibration: \(act.name) (last \((now - when) / 60) min ago, last full \((now - whenFull) / 60) min ago)")
        }

        if act == .reuse, let rec = rec {
            var res = CalResult(record: rec)
            var none: DxRoll? = nil
            _ = try? ScanCommand.serviceEvents(link, low: st.low, scn: st.scn, timeoutMs: timeoutMs, roll: &none)
            try geometrySet(st: st, ir: s.ir, offset: offset, lp: res.linePx, res: &res, out: out)
            var seq = FrameSeq()
            do {
                try Setup.afe(&seq, state: st, gain: res.gain, offset: res.off)
                try Setup.leds(&seq, state: st, enable: s.ir ? 0x03 : 0x01, current: leds(res.cur), duty: res.duty, period: period)
            } catch {
                throw ScanError.param(error.localizedDescription)
            }
            do {
                try ScanCommand.runSeq(link, seq: seq, timeoutMs: timeoutMs)
            } catch {
                out("scan-code: applying the saved calibration failed")
                throw error
            }
            try sleepStop(ms: 200, stop: stop)
            return res
        }

        var result: CalResult? = nil
        if act == .refresh, let rec = rec {
            let prior = CalResult(record: rec)
            do {
                result = try lightCalRunWithStop(link, session: s, timeoutMs: timeoutMs, film: film, withTables: true, prior: prior, stop: stop, out: out)
                when = now
            } catch {
                if stop.value { throw error }
                out("calibration: refresh failed, calibrating from scratch")
            }
        }
        let res: CalResult
        if let r = result {
            res = r
        } else {
            res = try lightCalRunWithStop(link, session: s, timeoutMs: timeoutMs, film: film, withTables: true, prior: nil, stop: stop, out: out)
            when = now
            whenFull = now
        }

        let save = CalRecord(
            serial: s.eeprom.serial,
            offset: UInt32(offset),
            film: film,
            when: when,
            whenFull: whenFull,
            gain: res.gain,
            off: res.off,
            cur: res.cur,
            duty: res.duty,
            linePx: res.linePx,
            linesDark: res.linesDark,
            linesBright: res.linesBright,
            dark: res.dark,
            bright: res.bright
        )
        if let p = cachePath, (try? CalCache.save(save, to: p)) == nil {
            out("scan-code: could not save the calibration to \(p.path)")
        }
        return res
    }

    public static func flatJSON(
        serial: UInt32,
        offset: UInt16,
        base: UInt32,
        film: FilmKind,
        res: CalResult,
        scanDuty: [UInt16]?
    ) -> String {
        let lp = res.linePx
        let px0 = res.px0
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        let iso = fmt.string(from: Date())

        var f = "{\n  \"version\": 1,\n  \"source\": \"pakon_replay light-cal\",\n"
        f += "  \"date\": \"\(iso)\",\n  \"serial\": \(serial),\n  \"mode\": \"base\(base)\(res.ir ? "-ir" : "")\",\n"
        f += "  \"film\": \"\(film.name)\",\n"
        f += "  \"base\": \(base),\n  \"row_samples\": \(LightCal.blocks(ir: res.ir) * (lp - px0)),\n  \"ir_lane\": \(res.ir),\n"
        f += "  \"eeprom_offset\": \(offset),\n  \"line_px\": \(lp),\n  \"px0\": \(px0),\n  \"black_px\": \(res.blackPx),\n"
        f += "  \"lines_dark\": \(res.linesDark),\n  \"lines_bright\": \(res.linesBright),\n"
        let c = res.cur, d = res.duty
        f += "  \"currents\": [\(c[0]), \(c[1]), \(c[2]), \(c[3])],\n  \"duties\": [\(d[0]), \(d[1]), \(d[2]), \(d[3])],\n"
        if let sd = scanDuty {
            f += "  \"scan_duties\": [\(sd[0]), \(sd[1]), \(sd[2]), \(sd[3])],\n"
        }
        f += "  \"afe_gains\": [\(res.gain[0]), \(res.gain[1]), \(res.gain[2])],\n"
        f += "  \"afe_offsets\": [\(res.off[0]), \(res.off[1]), \(res.off[2])],\n"
        let smear = (0..<3).map { ch -> String in
            let bd = CalResult.tableMean(res.dark, linePx: lp, c: ch, p0: 0, p1: res.blackPx)
            let bb = CalResult.tableMean(res.bright, linePx: lp, c: ch, p0: 0, p1: res.blackPx)
            let ad = CalResult.tableMean(res.dark, linePx: lp, c: ch, p0: px0, p1: lp)
            let ab = CalResult.tableMean(res.bright, linePx: lp, c: ch, p0: px0, p1: lp)
            return String(LightCal.smear(blackBright: bb, blackDark: bd, activeBright: ab, activeDark: ad))
        }
        f += "  \"smear\": [\(smear.joined(separator: ", "))],\n"
        for (k, (key, tab)) in [("dark", res.dark), ("bright", res.bright)].enumerated() {
            f += "  \"\(key)\": [\n"
            for ch in 0..<LightCal.nch {
                let row = (0..<lp).map { p in String(format: "%.1f", tab[ch * lp + p]) }
                f += "    [\(row.joined(separator: ","))]\(ch + 1 < LightCal.nch ? "," : "")\n"
            }
            f += "  ]\(k == 1 ? "" : ",")\n"
        }
        f += "}\n"
        return f
    }

    public static func flatDict(
        serial: UInt32,
        offset: UInt16,
        base: UInt32,
        film: FilmKind,
        res: CalResult,
        scanDuty: [UInt16]?
    ) -> [String: Any] {
        let lp = res.linePx
        let px0 = res.px0
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        let iso = fmt.string(from: Date())

        let smear: [Int] = (0..<3).map { ch in
            let bd = CalResult.tableMean(res.dark, linePx: lp, c: ch, p0: 0, p1: res.blackPx)
            let bb = CalResult.tableMean(res.bright, linePx: lp, c: ch, p0: 0, p1: res.blackPx)
            let ad = CalResult.tableMean(res.dark, linePx: lp, c: ch, p0: px0, p1: lp)
            let ab = CalResult.tableMean(res.bright, linePx: lp, c: ch, p0: px0, p1: lp)
            return Int(LightCal.smear(blackBright: bb, blackDark: bd, activeBright: ab, activeDark: ad))
        }
        func tableRows(_ tab: [Double]) -> [[Double]] {
            (0..<LightCal.nch).map { ch in
                let baseIdx = ch * lp
                var row = [Double]()
                row.reserveCapacity(lp)
                for p in 0..<lp {
                    let v = tab[baseIdx + p]
                    row.append(v.isFinite ? (v * 10.0).rounded() / 10.0 : 0.0)
                }
                return row
            }
        }

        var dict: [String: Any] = [
            "version": 1,
            "source": "pakon_replay light-cal",
            "date": iso,
            "serial": Int(serial),
            "mode": "base\(base)\(res.ir ? "-ir" : "")",
            "film": film.name,
            "base": Int(base),
            "row_samples": LightCal.blocks(ir: res.ir) * (lp - px0),
            "ir_lane": res.ir,
            "eeprom_offset": Int(offset),
            "line_px": lp,
            "px0": px0,
            "black_px": res.blackPx,
            "lines_dark": res.linesDark,
            "lines_bright": res.linesBright,
            "currents": res.cur.map(Int.init),
            "duties": res.duty.map(Int.init),
            "afe_gains": res.gain.map(Int.init),
            "afe_offsets": res.off.map(Int.init),
            "smear": smear,
            "dark": tableRows(res.dark),
            "bright": tableRows(res.bright),
        ]
        if let sd = scanDuty {
            dict["scan_duties"] = sd.map(Int.init)
        }
        return dict
    }
}
