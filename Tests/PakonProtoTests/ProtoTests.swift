import Foundation
import Testing
@testable import PakonProto

@Suite("Proto")
struct ProtoTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func unhex(_ s: String) -> [UInt8] {
        let chars = Array(s.utf8)
        var out = [UInt8]()
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i + 1 < chars.count {
            let b = UInt8(String(decoding: chars[i..<(i + 2)], as: UTF8.self), radix: 16)!
            out.append(b)
            i += 2
        }
        return out
    }

    @Test func frameBasicsAndValidation() throws {
        #expect(pakonPacketSize == 36)
        #expect(pakonDataMax == 34)
        #expect(PacketType(rawValue: 0) == nil)

        let open = try Frame(type: .command, data: [0x10, 0x00, 0x85])
        #expect(open.toBytes() == [0x04, 0x03, 0x10, 0x00, 0x85])
        #expect(open.addr == BusAddress.host.rawValue)

        let reply = try Frame.parse([0x07, 0x02, 0x10, 0x00])
        #expect(reply.packetType == .response)
        #expect(reply.status == .success)

        let shortReply = try Frame.parse([0x07, 0x01, 0x10])
        #expect(shortReply.status == .none)
        #expect(shortReply.status != .success)

        #expect(throws: FrameError.self) { try Frame.parse([0x8E, 0x01, 0x00, 0x00, 0x66]) }
        #expect(throws: FrameError.self) { try Frame.parse([0x07]) }
        #expect(throws: FrameError.self) { try Frame(type: .write, data: [UInt8](repeating: 0, count: 35)) }
        _ = try Frame(type: .write, data: [UInt8](repeating: 0, count: 34))
    }

    private func leftOut(_ b: [UInt8], low: UInt8, scn: UInt8) -> Bool {
        if b.count == 3 && b[0] == 3 && b[2] == BusAddress.host.rawValue { return true }
        guard b.count == 5 && b[0] == 1 && (b[2] == low || b[2] == scn) else { return false }
        switch (b[3], b[4]) {
        case (1, 0x02), (0x1E, 0x90), (1, 0x83), (2, 0x84), (4, 0x88): return true
        default: return false
        }
    }

    private func leftOutWrite(_ b: [UInt8], scn: UInt8) -> Bool {
        if b.count == 7 && b[0] == 2 && b[3] == 2 && b[4] == 0x06 { return true }
        return b.count == 8 && b[0] == 2 && b[2] == scn && b[4] == 0x82 && b[5] == 0x09 && b[6] == 0x13 && b[7] == 0x03
    }

    private func loadWindow(_ lines: [ScriptLine], low: UInt8, scn: UInt8) -> [[UInt8]] {
        var out = [[UInt8]]()
        var started = false
        var afterAck = false
        for l in lines {
            if case .image = l, started { break }
            guard case .out(let b) = l else { continue }
            if !started {
                if b.count == 6 && b[0] == 2 && b[2] == scn && b[4] == 0x97 {
                    started = true
                } else {
                    continue
                }
            }
            if b.count == 8 && b[0] == 2 && b[2] == scn && b[4] == 0x82 && b[5] == 0x00 && (b[6] & 1) != 0 {
                break
            }
            if leftOutWrite(b, scn: scn) {
                afterAck = true
                continue
            }
            if afterAck && b.count == 3 && b[0] == 3 {
                afterAck = false
                continue
            }
            afterAck = false
            if !leftOut(b, low: low, scn: scn) {
                out.append(b)
            }
        }
        return out
    }

    private func loadTeardown(_ lines: [ScriptLine], low: UInt8, scn: UInt8) -> [[UInt8]] {
        var out = [[UInt8]]()
        var started = false
        var skipPoll = false
        var done = false
        for l in lines {
            if case .image = l {
                out.removeAll()
                started = false
                done = false
                continue
            }
            guard case .out(let b) = l, !done else { continue }
            let fpga = b.count == 8 && b[0] == 2 && b[2] == scn && b[4] == 0x82
            if !started {
                if fpga && b[5] == 0x00 && (b[6] & 1) == 0 {
                    started = true
                } else {
                    continue
                }
            }
            if leftOutWrite(b, scn: scn) || (fpga && b[5] == 0x09) {
                skipPoll = true
                continue
            }
            if skipPoll && b.count == 3 && b[0] == 3 {
                skipPoll = false
                continue
            }
            skipPoll = false
            if leftOut(b, low: low, scn: scn) { continue }
            out.append(b)
            if b.count == 3 && b[0] == 3 && b[2] == scn && out.count >= 2 {
                let p = out[out.count - 2]
                if p.count == 5 && p[0] == 4 && p[4] == 0xA2 {
                    done = true
                }
            }
        }
        return done ? out : []
    }

    private func checkCapture(_ file: String, low: UInt8, scn: UInt8, period: UInt16, mode: ScanMode, hasSetup: Bool) throws {
        let lines = try ScriptParser.parseFile(repoRoot.appendingPathComponent("resources/\(file)"))
        try ScriptParser.checkScript(lines)

        var seq = FrameSeq()
        var st = Setup.buildInit(&seq, low: low, scn: scn, ledPeriod: period)
        try Setup.configure(&seq, state: &st, mode: mode)
        try seq.checkSafe()
        if hasSetup {
            let cap = loadWindow(lines, low: low, scn: scn)
            #expect(!cap.isEmpty)
            #expect(seq.frames.map { $0.toBytes() } == cap)
        }

        var td = FrameSeq()
        Setup.teardown(&td, state: st)
        #expect(td.delayMs(at: td.count - 2) == 20)
        let tdCap = loadTeardown(lines, low: low, scn: scn)
        #expect(!tdCap.isEmpty)
        #expect(td.frames.map { $0.toBytes() } == tdCap)
    }

    @Test func setupCapturesAndSafety() throws {
        let low = BusAddress.picL.rawValue
        let scn = BusAddress.picM.rawValue
        let lowP = BusAddress.picLPlus.rawValue
        let scnP = BusAddress.picMPlus.rawValue

        let m135 = try Setup.scanMode(model: .f135, base: 16, ir: true, eepromOffset: 43)
        #expect(m135.trigger == 0x0010)
        #expect(m135.integration == 0x0C1A)
        try checkCapture("scan.pakscan", low: low, scn: scn, period: PakonConstants.ledPeriodF135, mode: m135, hasSetup: true)
        try checkCapture("scan_fullroll.pakscan", low: low, scn: scn, period: PakonConstants.ledPeriodF135, mode: m135, hasSetup: false)
        try checkCapture("36frames.pakscan", low: low, scn: scn, period: PakonConstants.ledPeriodF135, mode: m135, hasSetup: true)

        for (file, base, ir, off): (String, UInt32, Bool, UInt16) in [
            ("f135plus/base16.pakscan", 16, false, 60),
            ("f135plus/base8.pakscan", 8, false, 58),
            ("f135plus/base4.pakscan", 4, false, 30),
            ("f135plus/base4_ir.pakscan", 4, true, 30),
        ] {
            let mp = try Setup.scanMode(model: .f135Plus, base: base, ir: ir, eepromOffset: off)
            try checkCapture(file, low: lowP, scn: scnP, period: PakonConstants.ledPeriodF135Plus, mode: mp, hasSetup: true)
        }

        for model in [ScannerModel.f135, .f135Plus] {
            for base: UInt32 in [16, 8, 4] {
                for ir in [false, true] {
                    let m = try Setup.scanMode(model: model, base: base, ir: ir, eepromOffset: 40)
                    let clk = 833333.3 * (model == .f135Plus ? 2.5 : 1.0)
                    let v = 23700.0 * clk * (ir ? 0.005 : 0.01) / (Double(m.integration) * Double(Setup.scanPx(base: base)))
                    #expect(m.trigger == UInt16(v + 0.5))
                }
            }
        }

        var acks = 0
        var matched = 0
        for file in [
            "scan.pakscan", "scan_fullroll.pakscan", "36frames.pakscan",
            "f135plus/base16.pakscan", "f135plus/base8.pakscan", "f135plus/base4.pakscan", "f135plus/base4_ir.pakscan",
        ] {
            let fr = try ScriptParser.parseFile(repoRoot.appendingPathComponent("resources/\(file)")).compactMap { l -> [UInt8]? in
                guard case .out(let b) = l else { return nil }
                if b.count == 3 && b[0] == 3 && b[2] == BusAddress.host.rawValue { return nil }
                return b
            }
            for i in 0..<fr.count {
                let b = fr[i]
                guard b.count == 7 && b[0] == 2 && b[1] == 5 && b[3] == 2 && b[4] == 0x06 else { continue }
                let a = b[2]
                var seq = FrameSeq()
                Setup.eventFollowup(&seq, addr: a, status: b[6], isLow: a == low || a == lowP)
                let gen = seq.frames.map { $0.toBytes() }
                let k = zip(gen, fr[i...]).prefix(while: { $0 == $1 }).count
                let extra = (i + k < fr.count) && fr[i + k].count == 5 && fr[i + k][0] == 1 && fr[i + k][2] == a && fr[i + k][4] != 0x02
                acks += 1
                if k == gen.count && !extra { matched += 1 }
            }
        }
        #expect(matched == 91)
        #expect(acks == 95)

        var badSeq = FrameSeq()
        badSeq.push(.command, [BusAddress.bootPicL.rawValue, 0x00, 0x0C])
        #expect(throws: SetupError.self) { try badSeq.checkSafe() }
        var emptySeq = FrameSeq()
        emptySeq.push(.write, [])
        #expect(throws: SetupError.self) { try emptySeq.checkSafe() }

        #expect(!ScriptParser.isFrameSafe([0x00, 0x03, 0x20, 0x00, 0x8A]))
        #expect(!ScriptParser.isFrameSafe([0x04, 0x03, 0x22, 0x00, 0x0C]))
        #expect(ScriptParser.isFrameSafe([0x04, 0x03, 0x22, 0x00, 0x00]))
        #expect(!ScriptParser.isControlSafe(ControlXfer(requestType: 0x40, request: 0xA2, value: 0, index: 0, length: 0, data: [])))
        #expect(!ScriptParser.isControlSafe(ControlXfer(requestType: 0x60, request: 0xA0, value: 0, index: 0, length: 0, data: [])))
    }

    @Test func eepromFixtures() {
        #expect(EepromLayout.crc32(Array("123456789".utf8)) == 0xCBF4_3926)

        let dir2233 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let u2233 = EepromLayout.loadDir(dir2233)
        #expect(u2233.allSatisfy { $0 != nil })
        let e1 = EepromLayout.decode(u2233)
        #expect(e1.decodable)
        #expect(e1.valid == [true, true, true, true])
        #expect(e1.copiesEqual == [true, true])
        #expect(e1.selected == [.aPrimary, .bPrimary])
        #expect(e1.warnings.isEmpty)
        #expect(e1.serial == 2233)
        #expect(e1.scannerType == EepromLayout.typeF135)
        #expect(e1.modelName == "F-135")
        #expect(e1.base(.b4) == EepromBaseValues(offset: 27, motorSpeed: 8162, motorSpeedIr: 6119))
        #expect(e1.base(.b16) == EepromBaseValues(offset: 54, motorSpeed: 2325, motorSpeedIr: 1530))
        #expect(e1.adjust(.b4).ir == 1008)
        #expect(e1.posMatrix[0][0] == 0.25)
        #expect(abs(Double(e1.negMatrix[0][0]) - 0.27680) < 1e-4)

        let dir16402 = repoRoot.appendingPathComponent("test/fixtures/eeprom/F135plus-16402")
        let u16402 = EepromLayout.loadDir(dir16402)
        let e2 = EepromLayout.decode(u16402)
        #expect(e2.decodable)
        #expect(e2.valid == [false, true, true, true])
        #expect(e2.selected[0] == .aBackup)
        #expect(e2.copiesEqual[0] == false)
        #expect(e2.serial == 16402)
        #expect(e2.modelName == "F-135+")
        #expect(e2.base(.b16).motorSpeed == 5900)
        #expect(e2.base(.b8).motorSpeed == 11434)
        #expect(e2.base(.b4).motorSpeed == 25726)
        #expect(e2.base(.b4).motorSpeedIr == 19278)
    }

    @Test func dxFixtures() throws {
        let b = try #require(DX.parse(unhex("73a9053301045418050153dbcc030108541805016031cc03010d54180000")))
        #expect(b.position == 0x73a9)
        #expect(b.entries.count == 5)
        let c0 = try #require(b.entries[0].code)
        #expect(c0.frameRaw == 1)
        #expect(c0.product == 97)
        #expect(c0.generation == 10)
        #expect(c0.valid)

        let dxDir = repoRoot.appendingPathComponent("test/fixtures/dx")
        let cases: [(String, Int, UInt32, UInt8, UInt8, UInt8, UInt8)] = [
            ("36frames", 38, 69, 97, 10, 1, 73),
            ("pakon_fullroll", 25, 45, 96, 12, 1, 49),
            ("pakon_scan", 9, 5, 82, 3, 12, 8),
        ]
        for (name, reads, codes, prod, gen, first, last) in cases {
            let text = try String(contentsOf: dxDir.appendingPathComponent("\(name).hex"), encoding: .utf8)
            var r = DxRoll()
            var n = 0
            for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") where !line.isEmpty && !line.hasPrefix("#") {
                r.add(try #require(DX.parse(unhex(String(line.prefix(60))))))
                n += 1
            }
            #expect(n == reads)
            #expect(r.codes == codes)
            #expect(r.rejected == 0)
            #expect(r.film?.0 == prod)
            #expect(r.film?.1 == gen)
            #expect(r.code.first?.frameRaw == first)
            #expect(r.code.last?.frameRaw == last)
        }

        #expect(DX.stripOrder([[10, 12, 14], [2, 4, 6], [18, 20]]).0 == [1, 0, 2])
    }

    @Test func calCacheCCompat() throws {
        let now: Int64 = 1_800_000_000
        #expect(CalCache.needed(now: now, when: 0, whenFull: 0) == .full)
        #expect(CalCache.needed(now: now, when: now - 3600, whenFull: now - 3600) == .reuse)
        #expect(CalCache.needed(now: now, when: now - 3601, whenFull: now - 3601) == .refresh)
        #expect(CalCache.needed(now: now, when: now - 600, whenFull: now - 72001) == .full)

        let fixture = repoRoot.appendingPathComponent("rust/crates/pakon-proto/tests/fixtures/calibration-c.bin")
        let rec = try #require(CalCache.load(from: fixture, serial: 3054, offset: 43, film: .slide, linePx: 5))
        #expect(rec.when == 1_800_000_000)
        #expect(rec.whenFull == 1_799_990_000)
        #expect(rec.gain == [13, 14, 15])
        #expect(rec.off == [-38, -31, -30])
        #expect(rec.cur == [2, 3, 3, 2])
        #expect(rec.duty == [896, 708, 278, 1353])
        #expect(rec.linesDark == 128)
        #expect(rec.linesBright == 130)
        #expect(rec.dark[19] == 319.5)
        #expect(rec.bright[0] == 64000.25)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-calcache-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try CalCache.save(rec, to: tmp)
        #expect(try Data(contentsOf: tmp) == Data(contentsOf: fixture))
    }

    @Test func firmwareMatchesCapture() throws {
        let s1 = try String(contentsOf: repoRoot.appendingPathComponent("firmware/PknLdr.hex"), encoding: .utf8)
        let main = try String(contentsOf: repoRoot.appendingPathComponent("firmware/Pakon7.hex"), encoding: .utf8)
        let cap = try String(contentsOf: repoRoot.appendingPathComponent("resources/f135.pakfw"), encoding: .utf8)

        let seq = try FirmwareBuilder.build(stage1: s1, mainImage: main)
        #expect(seq.xfers[seq.personalityAt].request == 0xA9)
        let want = FirmwareBuilder.parsePakfw(cap)
        #expect(want.count == 1104)
        #expect(seq.xfers == want)
        #expect(FirmwareBuilder.personalityIsF135([0xC0, 0x05, 0x0F, 0x35, 0xF2, 0x07, 0xAA, 0x04]))
        #expect(!FirmwareBuilder.personalityIsF135([0xC0, 0x05, 0x0F, 0x35, 0xF2, 0x08, 0xAA, 0x01]))
    }

    @Test func lightCalMath() {
        #expect(LightCal.darkOk(300.0))
        #expect(!LightCal.darkOk(267.0))
        var run: UInt32 = 0
        #expect(LightCal.darkNext(offset: 10, blackMean: 0.0, run: &run) == 18)
        #expect(run == 1)
        #expect(LightCal.darkNext(offset: 18, blackMean: 0.0, run: &run) == 34)
        #expect(run == 2)
        #expect(LightCal.dutyNext(ch: LightCal.chR, duty: 1000, peak: 65500, period: 1858) == 500)
        #expect(LightCal.dutySettled(ch: LightCal.chR, duty: 800, peak: 63968, period: 1858))
        #expect(!LightCal.dutySettled(ch: LightCal.chR, duty: 800, peak: 65100, period: 1858))
    }
}
