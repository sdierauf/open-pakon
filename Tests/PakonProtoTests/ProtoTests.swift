import Foundation
import Testing
import PakonTestFixtures
@testable import PakonProto

@Suite("Proto")
struct ProtoTests {
    private var repoRoot: URL { TestFixtures.repoRoot }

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

        let fixture = repoRoot.appendingPathComponent("test/fixtures/calibration-c.bin")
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
        let strict = try FirmwareBuilder.parsePakfwStrict(cap)
        #expect(strict.xfers.count == 1104)
        #expect(strict.personalityAt == seq.personalityAt)
        #expect(strict.xfers[strict.personalityAt].requestType == 0xC0)
        #expect(strict.xfers[strict.personalityAt].request == 0xA9)
        #expect(seq.xfers == strict.xfers)
        let want = FirmwareBuilder.parsePakfw(cap)
        #expect(want.count == 1104)
        #expect(seq.xfers == want)
        #expect(FirmwareBuilder.personalityIsF135([0xC0, 0x05, 0x0F, 0x35, 0xF2, 0x07, 0xAA, 0x04]))
        #expect(!FirmwareBuilder.personalityIsF135([0xC0, 0x05, 0x0F, 0x35, 0xF2, 0x08, 0xAA, 0x01]))
    }

    @Test func parsePakfwStrictValidation() throws {
        let validHeader = """
        # comment line
          # indented comment

        40 a4 00a1 0000 0000
        c0 a9 0000 0000 0008
        """
        let ok = try FirmwareBuilder.parsePakfwStrict(validHeader)
        #expect(ok.xfers.count == 2)
        #expect(ok.personalityAt == 1)

        // Empty / comment-only
        #expect(throws: FirmwareError.emptyPakfw) {
            try FirmwareBuilder.parsePakfwStrict("")
        }
        #expect(throws: FirmwareError.emptyPakfw) {
            try FirmwareBuilder.parsePakfwStrict("   \n# just a comment\r\n\t\n")
        }

        // Malformed lines
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("40 a0 7f92 0000\n" + validHeader)
        }
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("40 a0 7f92 0000 0001 01 extra\n" + validHeader)
        }
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("40 zz 7f92 0000 0001 01\n" + validHeader)
        }
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("+0 a0 7f92 0000 0001 01\n" + validHeader)
        }

        // Odd-length hex payload
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("40 a0 7f92 0000 0001 0\n" + validHeader)
        }

        // Invalid hex character in payload
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("40 a0 7f92 0000 0001 0g\n" + validHeader)
        }

        // Payload length mismatch
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("40 a0 7f92 0000 0002 01\n" + validHeader)
        }
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("40 a0 7f92 0000 0001\n" + validHeader)
        }
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("40 a0 7f92 0000 0000 01\n" + validHeader)
        }

        // Device-to-host with payload
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("c0 a9 0000 0000 0008 0011223344556677\n" + validHeader)
        }

        // Reserved request type (0x60)
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("60 a0 7f92 0000 0001 01\n" + validHeader)
        }

        // Vendor 0xA2 (EEPROM write)
        #expect(throws: FirmwareError.self) {
            try FirmwareBuilder.parsePakfwStrict("40 a2 0000 0000 0001 00\n" + validHeader)
        }

        // Missing personality read sequence
        #expect(throws: FirmwareError.missingPersonality) {
            try FirmwareBuilder.parsePakfwStrict("40 a0 7f92 0000 0001 01\n")
        }
        #expect(throws: FirmwareError.missingPersonality) {
            // 0xC0 0xA9 without preceding 0x40 0xA4 0x00A1
            try FirmwareBuilder.parsePakfwStrict("c0 a9 0000 0000 0008\n")
        }
        #expect(throws: FirmwareError.missingPersonality) {
            // 0x40 0xA4 0x00A1 separated from 0xC0 0xA9
            try FirmwareBuilder.parsePakfwStrict("40 a4 00a1 0000 0000\n40 a0 7f92 0000 0001 01\nc0 a9 0000 0000 0008\n")
        }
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

    @Test func frameAllowlistAndSafetyRules() throws {
        // Operational addresses
        for a in [BusAddress.host, .picL, .picM, .picLPlus, .picMPlus] {
            #expect(a.isOperational)
            #expect(!a.isBootloader)
        }
        for a in [BusAddress.bootPicL, .bootPicM, .bootPicLPlus, .bootPicMPlus] {
            #expect(!a.isOperational)
            #expect(a.isBootloader)
        }

        // Outbound packet types
        for t in [PacketType.read, .write, .readStatus, .command] {
            #expect(t.isHostOutbound)
        }
        #expect(!PacketType.response.isHostOutbound)

        // Frame.isSafeOutbound
        let goodWrite = try Frame(type: .write, data: [BusAddress.picL.rawValue, 0x01, 0x80, 0x01])
        #expect(goodWrite.isSafeOutbound(allowBootloaderProbe: false))
        #expect(goodWrite.isSafeOutbound(allowBootloaderProbe: true))

        let bootProbe = try Frame(type: .command, data: [BusAddress.bootPicL.rawValue, 0x00, 0x00])
        #expect(!bootProbe.isSafeOutbound(allowBootloaderProbe: false))
        #expect(bootProbe.isSafeOutbound(allowBootloaderProbe: true))

        let bootCmd = try Frame(type: .command, data: [BusAddress.bootPicL.rawValue, 0x00, 0x0C])
        #expect(!bootCmd.isSafeOutbound(allowBootloaderProbe: false))
        #expect(!bootCmd.isSafeOutbound(allowBootloaderProbe: true))

        for badAddr: UInt8 in [0xA2, 0xA4, 0x55, 0x28] {
            let f = try Frame(type: .write, data: [badAddr, 0x01, 0x00, 0x00])
            #expect(!f.isSafeOutbound(allowBootloaderProbe: false))
            #expect(!f.isSafeOutbound(allowBootloaderProbe: true))
        }

        let resp = try Frame(type: .response, data: [BusAddress.picL.rawValue, 0x00])
        #expect(!resp.isSafeOutbound(allowBootloaderProbe: false))
        #expect(!resp.isSafeOutbound(allowBootloaderProbe: true))

        let type0 = try Frame.parse([0x00, 0x03, 0x20, 0x00, 0x8A])
        #expect(!type0.isSafeOutbound(allowBootloaderProbe: true))
        let type5 = try Frame.parse([0x05, 0x03, 0x20, 0x00, 0x8A])
        #expect(!type5.isSafeOutbound(allowBootloaderProbe: true))

        // FrameSeq.checkSafe
        for bad in [
            try Frame(type: .write, data: [0xA2, 0x01, 0x00, 0x00]),
            try Frame(type: .write, data: [0xA4, 0x01, 0x00, 0x00]),
            try Frame(type: .command, data: [0x55, 0x00, 0x01]),
            resp,
            bootProbe,
        ] {
            var seq = FrameSeq()
            if let pt = bad.packetType {
                seq.push(pt, bad.data)
                #expect(throws: SetupError.self) { try seq.checkSafe() }
            }
        }

        // ScriptParser.isFrameSafe
        #expect(!ScriptParser.isFrameSafe([0x02, 0x04, 0xA2, 0x01, 0x00, 0x00]))
        #expect(!ScriptParser.isFrameSafe([0x02, 0x04, 0xA4, 0x01, 0x00, 0x00]))
        #expect(!ScriptParser.isFrameSafe([0x02, 0x04, 0x55, 0x01, 0x00, 0x00]))
        #expect(!ScriptParser.isFrameSafe([0x00, 0x03, 0x20, 0x00, 0x8A]))
        #expect(!ScriptParser.isFrameSafe([0x05, 0x03, 0x20, 0x00, 0x8A]))
        #expect(!ScriptParser.isFrameSafe([0x07, 0x02, 0x20, 0x00]))
        // Reject service-only DX pot writes (0x94 / 0x96) on LOW
        #expect(!ScriptParser.isFrameSafe([0x02, 0x04, 0x20, 0x01, 0x94, 0x00]))
        #expect(!ScriptParser.isFrameSafe([0x02, 0x04, 0x20, 0x01, 0x96, 0x00]))
        #expect(!ScriptParser.isFrameSafe([0x02, 0x04, 0x40, 0x01, 0x94, 0x00]))
        #expect(!ScriptParser.isFrameSafe([0x02, 0x04, 0x40, 0x01, 0x96, 0x00]))
        // Still allow normal LOW write and bootloader presence probe
        #expect(ScriptParser.isFrameSafe([0x02, 0x04, 0x20, 0x01, 0x80, 0x01]))
        #expect(ScriptParser.isFrameSafe([0x04, 0x03, 0x22, 0x00, 0x00]))
    }

    @Test func setupPixelWindowBounds() throws {
        // Boundary valid offsets
        _ = try Setup.scanMode(model: .f135, base: 4, ir: false, eepromOffset: 3)
        _ = try Setup.scanMode(model: .f135, base: 4, ir: false, eepromOffset: 60)
        _ = try Setup.scanMode(model: .f135, base: 16, ir: false, eepromOffset: 6)
        _ = try Setup.scanMode(model: .f135, base: 16, ir: false, eepromOffset: 120)

        // Out-of-bounds and overflow offsets
        for bad: UInt16 in [0, 2, 61, 1000, UInt16.max] {
            #expect(throws: SetupError.self) {
                try Setup.scanMode(model: .f135, base: 4, ir: false, eepromOffset: bad)
            }
        }
        for bad: UInt16 in [0, 5, 121, 2000, UInt16.max] {
            #expect(throws: SetupError.self) {
                try Setup.scanMode(model: .f135, base: 16, ir: false, eepromOffset: bad)
            }
        }

        // pixelWindow saturates instead of wrapping UInt16
        #expect(Setup.pixelWindow(eepromOffset: UInt16.max, dualTap: false) == (6, UInt16.max))
        #expect(Setup.pixelWindow(eepromOffset: UInt16.max, dualTap: true) == (3, UInt16.max))

        // Setup.configure validates pixelStart / pixelEnd
        var seq = FrameSeq()
        var st = Setup.buildInit(&seq, low: BusAddress.picL.rawValue, scn: BusAddress.picM.rawValue, ledPeriod: PakonConstants.ledPeriodF135)
        let badModes = [
            ScanMode(trigger: 24, ir: false, dualTap: false, integration: 0x0FF0, pixelStart: 5, pixelEnd: 2040, low89: 0),
            ScanMode(trigger: 24, ir: false, dualTap: true, integration: 0x0913, pixelStart: 2, pixelEnd: 1020, low89: 0),
            ScanMode(trigger: 24, ir: false, dualTap: false, integration: 0x0FF0, pixelStart: 10, pixelEnd: 10, low89: 0),
            ScanMode(trigger: 24, ir: false, dualTap: false, integration: 0x0FF0, pixelStart: 6, pixelEnd: 0x0849, low89: 0),
            ScanMode(trigger: 24, ir: false, dualTap: true, integration: 0x0913, pixelStart: 3, pixelEnd: 0x0425, low89: 0),
        ]
        for m in badModes {
            #expect(throws: SetupError.self) {
                try Setup.configure(&seq, state: &st, mode: m)
            }
        }
    }

    @Test func calCacheRejectsCorruptRecords() throws {
        let fixture = repoRoot.appendingPathComponent("test/fixtures/calibration-c.bin")
        let baseData = try Data(contentsOf: fixture)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-calcache-bad-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmp) }

        func loadMutated(_ mutate: (inout Data) -> Void) throws -> CalRecord? {
            var d = baseData
            mutate(&d)
            try d.write(to: tmp)
            return CalCache.load(from: tmp, serial: 3054, offset: 43, film: .slide, linePx: 5)
        }
        func writeI32(_ d: inout Data, at off: Int, _ val: Int32) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { d.replaceSubrange(off..<(off + 4), with: $0) }
        }
        func writeU32(_ d: inout Data, at off: Int, _ val: UInt32) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { d.replaceSubrange(off..<(off + 4), with: $0) }
        }
        func writeI64(_ d: inout Data, at off: Int, _ val: Int64) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { d.replaceSubrange(off..<(off + 8), with: $0) }
        }
        func writeDouble(_ d: inout Data, at off: Int, _ val: Double) {
            var le = val.bitPattern.littleEndian
            withUnsafeBytes(of: &le) { d.replaceSubrange(off..<(off + 8), with: $0) }
        }

        // Field offsets in PKCAL001:
        // 0..8 magic, 8..12 bom, 12..16 serial, 16..20 offset, 20..24 film,
        // 24..32 when, 32..40 whenFull,
        // 40..64 gain/off pairs (3 * 8 bytes),
        // 64..96 cur/duty pairs (4 * 8 bytes),
        // 96..104 linePx, 104..112 linesDark, 112..120 linesBright,
        // 120.. dark (20 * 8 = 160 bytes), 280.. bright (160 bytes)
        #expect(try loadMutated { writeI32(&$0, at: 40, 0x3F) } == nil)          // gain > 0x3E
        #expect(try loadMutated { writeI32(&$0, at: 40, -1) } == nil)            // gain < 0
        #expect(try loadMutated { writeI32(&$0, at: 44, -256) } == nil)          // off < -255
        #expect(try loadMutated { writeI32(&$0, at: 44, 256) } == nil)           // off > 255
        #expect(try loadMutated { writeU32(&$0, at: 64, 256) } == nil)           // cur > 255
        #expect(try loadMutated { writeI32(&$0, at: 68, 0x10000) } == nil)       // duty > 0xFFFF
        #expect(try loadMutated { writeI32(&$0, at: 68, -1) } == nil)            // duty < 0
        #expect(try loadMutated { writeI64(&$0, at: 104, 0) } == nil)            // linesDark == 0
        #expect(try loadMutated { writeI64(&$0, at: 112, 0) } == nil)            // linesBright == 0
        #expect(try loadMutated { writeDouble(&$0, at: 120, .nan) } == nil)      // NaN in dark
        #expect(try loadMutated { writeDouble(&$0, at: 280, .infinity) } == nil) // Inf in bright
        #expect(try loadMutated { $0.append(0x00) } == nil)                      // trailing byte
    }

    @Test func exactReplyLengthParsing() throws {
        let low = BusAddress.picL.rawValue

        // lampFlagsParse requires exact length 3: [low, flags, lampFlags]
        let okFlags = try Frame(type: .read, data: [low, 0x00, PakonConstants.lampStable])
        #expect(Setup.lampFlagsParse(okFlags, low: low) == PakonConstants.lampStable)
        let shortFlags = try Frame(type: .read, data: [low, 0x00])
        #expect(Setup.lampFlagsParse(shortFlags, low: low) == nil)
        let oversizedFlags = try Frame(type: .read, data: [low, 0x00, PakonConstants.lampStable, 0x00])
        #expect(Setup.lampFlagsParse(oversizedFlags, low: low) == nil)
        let tempsAsFlags = try Frame(type: .read, data: [low, 0x00, 0x80, 0x02, 0xCD, 0x01])
        #expect(Setup.lampFlagsParse(tempsAsFlags, low: low) == nil)

        // lampTempsParse requires exact length 6: [low, flags, t0_lo, t0_hi, t1_lo, t1_hi]
        let okTemps = try Frame(type: .read, data: [low, 0x00, 0x80, 0x02, 0x80, 0x01])
        let temps = try #require(Setup.lampTempsParse(okTemps, low: low))
        #expect(temps.0 == 40.0)
        #expect(temps.1 == 24.0)
        let shortTemps = try Frame(type: .read, data: [low, 0x00, 0x80, 0x02, 0x80])
        #expect(Setup.lampTempsParse(shortTemps, low: low) == nil)
        let oversizedTemps = try Frame(type: .read, data: [low, 0x00, 0x80, 0x02, 0x80, 0x01, 0x00])
        #expect(Setup.lampTempsParse(oversizedTemps, low: low) == nil)
        let dxAsTemps = try Frame(type: .read, data: [low, 0x00] + [UInt8](repeating: 0x01, count: DX.replyLen))
        #expect(Setup.lampTempsParse(dxAsTemps, low: low) == nil)

        // eventParse requires exact length 3: [addr, flags (bit 7 set), status]
        let okEvent = try Frame(type: .read, data: [low, 0x80, PakonConstants.lampStable])
        #expect(Setup.eventParse(okEvent, addr: low) == PakonConstants.lampStable)
        let shortEvent = try Frame(type: .read, data: [low, 0x80])
        #expect(Setup.eventParse(shortEvent, addr: low) == nil)
        let fourByteEvent = try Frame(type: .read, data: [low, 0x80, PakonConstants.lampStable, 0x00])
        #expect(Setup.eventParse(fourByteEvent, addr: low) == nil)
        let dxAsEvent = try Frame(type: .read, data: [low, 0x80] + [UInt8](repeating: 0x02, count: DX.replyLen))
        #expect(Setup.eventParse(dxAsEvent, addr: low) == nil)
    }

    @Test func scanBaseAndHardwareProfileContracts() throws {
        #expect(ScanBase.b4.eepromIndex == 0)
        #expect(ScanBase.b4.dualTap)
        #expect(ScanBase.b4.low89 == 0)
        #expect(ScanBase.b4.scanPx == 1000)
        #expect(ScanBase.b4.pitchRows == 1603)
        #expect(ScanBase.b4.cacheSuffix == "-base4")

        #expect(ScanBase.b8.eepromIndex == 1)
        #expect(!ScanBase.b8.dualTap)
        #expect(ScanBase.b8.low89 == 1)
        #expect(ScanBase.b8.scanPx == 1500)
        #expect(ScanBase.b8.pitchRows == 2405)
        #expect(ScanBase.b8.cacheSuffix == "-base8")

        #expect(ScanBase.b16.eepromIndex == 2)
        #expect(!ScanBase.b16.dualTap)
        #expect(ScanBase.b16.low89 == 0)
        #expect(ScanBase.b16.scanPx == 2000)
        #expect(ScanBase.b16.pitchRows == 3206)
        #expect(ScanBase.b16.cacheSuffix == "")

        let dir = URL(fileURLWithPath: "/tmp")
        #expect(CalCache.path(dir: dir, film: .c41, base: .b16, ir: true) == CalCache.path(dir: dir, film: .c41, base: 16, ir: true))
        #expect(CalCache.path(dir: dir, film: .bw, base: .b8, ir: false) == CalCache.path(dir: dir, film: .bw, base: 8, ir: false))
        #expect(CalCache.path(dir: dir, film: .c41, base: 99, ir: true) == nil)

        #expect(ScannerModel(eepromScannerType: EepromLayout.typeF135) == .f135)
        #expect(ScannerModel(eepromScannerType: EepromLayout.typeF135Plus) == .f135Plus)
        #expect(ScannerModel(eepromScannerType: 9999) == nil)
        #expect(ScannerModel(lowAddress: BusAddress.picL.rawValue) == .f135)
        #expect(ScannerModel(lowAddress: BusAddress.picLPlus.rawValue) == .f135Plus)
        #expect(ScannerModel(lowAddress: BusAddress.host.rawValue) == nil)

        let p135 = ScannerModel.f135.profile
        let pPlus = ScannerModel.f135Plus.profile
        #expect(p135.archiveTag == "F135")
        #expect(pPlus.archiveTag == "F135plus")
        #expect(p135.lowAddress == .picL && p135.motorAddress == .picM)
        #expect(pPlus.lowAddress == .picLPlus && pPlus.motorAddress == .picMPlus)
        #expect(!p135.enablesAcquireDuringTransport && pPlus.enablesAcquireDuringTransport)
        #expect(!p135.usesFullTeardownOnTransportStop && pPlus.usesFullTeardownOnTransportStop)
        #expect(p135.ledPeriod(integration: 0x0C1A) == Setup.ledPeriod(model: .f135, integration: 0x0C1A))
        #expect(pPlus.ledPeriod(integration: 0x09C2) == Setup.ledPeriod(model: .f135Plus, integration: 0x09C2))
    }

    @Test func hexCodecAndBinarySpanReader() {
        let bytes: [UInt8] = [0x00, 0x0A, 0x1F, 0xDE, 0xAD, 0xBE, 0xEF]
        let encoded = HexCodec.encode(bytes)
        #expect(encoded == "000a1fdeadbeef")
        #expect(HexCodec.encode(Data(bytes)) == encoded)
        #expect(HexCodec.decode(encoded) == bytes)
        #expect(HexCodec.decode("000A1FDEADBEEF") == bytes)
        #expect(HexCodec.decode("") == [])
        #expect(HexCodec.decode("abc") == nil)
        #expect(HexCodec.decode("zz") == nil)
        #expect(HexCodec.decodePrefix("deadbeef # comment") == [0xDE, 0xAD, 0xBE, 0xEF])
        #expect(HexCodec.isAllHex("0123456789abcdefABCDEF"))
        #expect(!HexCodec.isAllHex(""))
        #expect(!HexCodec.isAllHex("12g4"))

        var raw = Data()
        raw.append(contentsOf: Array("TEST".utf8))
        var u16: UInt16 = UInt16(0x1234).littleEndian
        withUnsafeBytes(of: &u16) { raw.append(contentsOf: $0) }
        var f32: UInt32 = Float(3.5).bitPattern.littleEndian
        withUnsafeBytes(of: &f32) { raw.append(contentsOf: $0) }
        var d64: UInt64 = Double(-12.25).bitPattern.littleEndian
        withUnsafeBytes(of: &d64) { raw.append(contentsOf: $0) }

        BinarySpanReader.withBytes(raw) { reader in
            let magicOk = reader.consumeExact(Array("TEST".utf8))
            #expect(magicOk)
            #expect(reader.readLE(UInt16.self) == 0x1234)
            #expect(reader.readFloatLE() == 3.5)
            #expect(reader.readDoublesLE(count: 1) == [-12.25])
            #expect(reader.isAtEnd)
            #expect(reader.readLE(UInt8.self) == nil)
            #expect(reader.readDoublesLE(count: Int.max) == nil)
            #expect(reader.loadLE(UInt16.self, at: 4) == 0x1234)
            #expect(reader.loadLE(UInt16.self, at: -1) == nil)
            #expect(reader.loadLE(UInt64.self, at: Int.max) == nil)
            #expect(reader.loadLE(UInt64.self, at: Int.max - 3) == nil)
            #expect(reader.loadLE(UInt16.self, at: reader.count) == nil)
            #expect(reader.readDoublesLE(count: Int.max / MemoryLayout<UInt64>.size) == nil)
            #expect(reader.readDoublesLE(count: -1) == nil)
            let extraConsumed = reader.consumeExact([0x00])
            #expect(!extraConsumed)
        }
    }

    @Test func typedPakonCommands() throws {
        let low = BusAddress.picL.rawValue
        let senseCmd = SenseReadCommand(low: low)
        #expect(senseCmd.requestFrame == Setup.senseReadFrame(low: low))
        let senseReply = try Frame(type: .read, data: [low, 0x00, 180, 190, 200, 210])
        #expect(senseCmd.parseReply(senseReply) == [180, 190, 200, 210])
        let wrongAddr = try Frame(type: .read, data: [BusAddress.picLPlus.rawValue, 0x00, 180, 190, 200, 210])
        #expect(senseCmd.parseReply(wrongAddr) == nil)

        let hostCmd = HostStatusCommand()
        let hostReply = try Frame(type: .readStatus, data: [BusAddress.host.rawValue, PakonConstants.hostFlagEvent])
        #expect(hostCmd.parseReply(hostReply) == PakonConstants.hostFlagEvent)

        let probeCmd = PicProbeCommand(address: BusAddress.picM.rawValue)
        let probeReply = try Frame(type: .response, data: [BusAddress.picM.rawValue, 0x00])
        #expect(probeCmd.parseReply(probeReply) == 0x00)
    }
}
