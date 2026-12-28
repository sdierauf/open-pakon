import Foundation
import PakonProto

public typealias ScanOut = (String) -> Void

public struct OpenReport: Equatable, Sendable {
    public var model: ScannerModel?
    public var failures: UInt32
}

public struct ScanSession: Equatable, Sendable {
    public var eeprom: Eeprom
    public var st: SetupState
    public var mode: ScanMode
    public var base: UInt32

    public var model: ScannerModel { st.model }
    public var offset: UInt16 { eeprom.base(EepromBase(base: base)!).offset }
    public var ir: Bool { (st.reg0 & 0x100) != 0 }
    public var ledPeriod: UInt16 { Setup.ledPeriod(model: st.model, integration: mode.integration) }
}

public final class TeardownGuard {
    public let link: PakonLink
    private let st: SetupState
    private let timeoutMs: UInt32
    private let lock = NSLock()
    private var armed = true

    public init(link: PakonLink, st: SetupState, timeoutMs: UInt32) {
        self.link = link
        self.st = st
        self.timeoutMs = timeoutMs
    }

    private func disarm() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard armed else { return false }
        armed = false
        return true
    }

    public func finish() throws {
        guard disarm() else { return }
        try SessionOps.teardown(link, st: st, timeoutMs: timeoutMs)
    }

    deinit {
        if disarm() {
            try? SessionOps.teardown(link, st: st, timeoutMs: timeoutMs)
        }
    }
}

public enum SessionOps {
    public static func loadEepromArchive(_ dir: URL) -> Eeprom? {
        let copies = EepromLayout.loadDir(dir)
        let e = EepromLayout.decode(copies)
        return e.decodable ? e : nil
    }

    public static func openCheck(_ link: PakonLink, timeoutMs: UInt32, out: ScanOut) -> OpenReport {
        var failures: UInt32 = 0
        let steps: [(String, PacketType, [UInt8])] = [
            ("open", .command, [0x10, 0x00, 0x85]),
            ("open-2", .write, [0x10, 0x01, 0x8F, 0x00]),
        ]
        func hex(_ b: [UInt8]) -> String {
            b.map { String(format: " %02x", $0) }.joined()
        }
        let openTimeoutMs = min(timeoutMs, 200)
        for (label, ty, data) in steps {
            let f = try! Frame(type: ty, data: data)
            do {
                let r = try ScanCommand.cmd(link, frame: f, reply: true, timeoutMs: openTimeoutMs)
                let got = r?.toBytes() ?? []
                if got == [0x07, 0x02, 0x10, 0x00] {
                    out("[\(label.padding(toLength: 20, withPad: " ", startingAt: 0))] send\(hex(f.toBytes()))  recv\(hex(got))  OK")
                } else {
                    out("[\(label.padding(toLength: 20, withPad: " ", startingAt: 0))] send\(hex(f.toBytes()))  recv\(hex(got))  (expected 07 02 10 00)  MISMATCH")
                    failures += 1
                }
            } catch ScanError.timeout {
                ScanCommand.drainPendingReplies(link, timeoutMs: 25, maxPackets: 4)
                out("[\(label.padding(toLength: 20, withPad: " ", startingAt: 0))] send\(hex(f.toBytes()))  -> no reply (normal after first open)")
            } catch {
                out("[\(label.padding(toLength: 20, withPad: " ", startingAt: 0))] send\(hex(f.toBytes()))  -> ERROR \(error.localizedDescription)")
                failures += 1
            }
        }

        let probes: [(String, UInt8)] = [
            ("PICM_PLUS (0x44)", BusAddress.picMPlus.rawValue),
            ("BOOT_PICM_PLUS (0x46)", BusAddress.bootPicMPlus.rawValue),
            ("PICM (0x24)", BusAddress.picM.rawValue),
        ]
        var states: [PicState] = []
        for (label, addr) in probes {
            let s = ScanCommand.probePic(link, addr: addr, timeoutMs: timeoutMs)
            states.append(s)
            let what: String
            switch s {
            case .present: what = "present"
            case .absent: what = "absent"
            case .error(0xFF):
                failures += 1
                what = "ERROR (no/malformed reply)"
            case .error(let code):
                failures += 1
                what = String(format: "ERROR (status 0x%02x)", code)
            }
            out("[probe \(label)] \(what)")
        }

        let model: ScannerModel?
        switch (states[0], states[2]) {
        case (.present, .absent): model = .f135Plus
        case (.absent, .present): model = .f135
        default: model = nil
        }

        if states[1] == .present {
            out("\nERROR: PICM boot PIC (0x46) answered — device in firmware-update state, not driving it")
            failures += 1
        }
        switch model {
        case .f135Plus: out("\nmodel detected: F-135+ (Plus PICs at 0x40/0x44)")
        case .f135: out("\nmodel detected: F-135 (PICs at 0x20/0x24)")
        case nil:
            out("\nmodel detection FAILED")
            failures += 1
        }
        out("open handshake: \(failures > 0 ? "INCOMPLETE" : "reached Idle")")
        return OpenReport(model: model, failures: failures)
    }

    public static func setupSession(
        _ link: PakonLink,
        eeprom: Eeprom,
        base: UInt32,
        ir: Bool,
        timeoutMs: UInt32,
        out: ScanOut
    ) throws -> ScanSession {
        guard eeprom.decodable else {
            throw ScanError.param("EEPROM archive is not decodable")
        }
        guard let eb = EepromBase(base: base) else {
            throw ScanError.param("--base must be 4, 8 or 16")
        }
        out("eeprom: \(eeprom.modelName) serial \(eeprom.serial), Base \(base) Offset \(eeprom.base(eb).offset)")
        ScanCommand.bridgeOpen(link, timeoutMs: timeoutMs)

        if ScanCommand.probePic(link, addr: BusAddress.bootPicMPlus.rawValue, timeoutMs: timeoutMs) == .present
            || ScanCommand.probePic(link, addr: BusAddress.bootPicM.rawValue, timeoutMs: timeoutMs) == .present {
            throw ScanError.proto("PIC bootloader answered — device in firmware-update state, not driving it")
        }

        let plus = ScanCommand.probePic(link, addr: BusAddress.picMPlus.rawValue, timeoutMs: timeoutMs)
        let plain = ScanCommand.probePic(link, addr: BusAddress.picM.rawValue, timeoutMs: timeoutMs)
        let low: UInt8
        let scn: UInt8
        let ledPeriod: UInt16
        switch (plus, plain) {
        case (.present, .absent):
            out("model: F-135+ -> Base \(base)\(ir ? " + IR" : ", IR off")")
            low = BusAddress.picLPlus.rawValue
            scn = BusAddress.picMPlus.rawValue
            ledPeriod = PakonConstants.ledPeriodF135Plus
        case (.absent, .present):
            out("model: F-135 -> Base \(base)\(ir ? " + IR" : ", IR off")")
            low = BusAddress.picL.rawValue
            scn = BusAddress.picM.rawValue
            ledPeriod = PakonConstants.ledPeriodF135
        default:
            throw ScanError.proto("model detection failed (plus=\(plus) base=\(plain))")
        }

        let model: ScannerModel = low == BusAddress.picL.rawValue ? .f135 : .f135Plus
        let matches = (model == .f135 && eeprom.scannerType == EepromLayout.typeF135)
            || (model == .f135Plus && eeprom.scannerType == EepromLayout.typeF135Plus)
        guard matches else {
            throw ScanError.param("EEPROM archive is for a \(eeprom.modelName), scanner is not")
        }

        let mode: ScanMode
        do {
            mode = try Setup.scanMode(model: model, base: base, ir: ir, eepromOffset: eeprom.base(eb).offset)
        } catch {
            throw ScanError.param("no Base \(base)\(ir ? " + IR" : "") mode for this model")
        }

        if model == .f135Plus || base != 16 || !mode.ir {
            let dualStr = mode.dualTap ? ", dual-tap" : ""
            let low89Str = mode.low89 != 0 ? ", LOW 0x89 = 1" : ""
            out(String(format: "mode: trigger %u, integration 0x%03X%@%@, window %u..%u",
                       mode.trigger, mode.integration, dualStr, low89Str, mode.pixelStart, mode.pixelEnd))
        }

        var seq = FrameSeq()
        var st = Setup.buildInit(&seq, low: low, scn: scn, ledPeriod: ledPeriod)
        do {
            try Setup.configure(&seq, state: &st, mode: mode)
        } catch {
            throw ScanError.param("could not build the sequence: \(error.localizedDescription)")
        }
        out("sending \(seq.count) frames...")
        let t = max(timeoutMs, 2000)
        do {
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: t)
            out("setup: OK, configured (not acquiring)")
        } catch {
            out("setup: \(error.localizedDescription)")
            throw error
        }
        return ScanSession(eeprom: eeprom, st: st, mode: mode, base: base)
    }

    public static func teardown(_ link: PakonLink, st: SetupState, timeoutMs: UInt32) throws {
        var s1 = FrameSeq()
        Setup.acquire(&s1, state: st, on: false)
        var s2 = FrameSeq()
        s2.writeU8(st.low, 0x80, 0x00)
        var s3 = FrameSeq()
        s3.resetFifos(st.low)
        var s4 = FrameSeq()
        s4.command(st.low, 0x92)
        var s5 = FrameSeq()
        Setup.motorStop(&s5, state: st)

        let steps: [(label: String, delayBefore: TimeInterval, seq: FrameSeq)] = [
            ("acquire off", 0, s1),
            ("LEDs off", 0, s2),
            ("reset FIFOs", 0, s3),
            ("DX stop", 0, s4),
            ("motor stop", 0.02, s5),
        ]

        var firstError: Error?
        for step in steps {
            if step.delayBefore > 0 {
                Thread.sleep(forTimeInterval: step.delayBefore)
            }
            do {
                try ScanCommand.runSeq(link, seq: step.seq, timeoutMs: timeoutMs)
            } catch ScanError.noDevice {
                ScanLogger.log(0, "teardown step '\(step.label)' failed: scanner disconnected; aborting remaining teardown steps")
                throw ScanError.noDevice
            } catch {
                ScanLogger.log(0, "teardown step '\(step.label)' failed: \(error.localizedDescription); continuing")
                if firstError == nil {
                    firstError = error
                }
            }
        }
        if let err = firstError {
            throw err
        }
    }

    public static func panel(_ link: PakonLink, st: SetupState, word: UInt16, timeoutMs: UInt32, out: ScanOut) {
        var seq = FrameSeq()
        Setup.panel(&seq, state: st, word: word)
        if (try? ScanCommand.runSeq(link, seq: seq, timeoutMs: timeoutMs)) == nil {
            out(String(format: "light-cal: panel LED word 0x%04x not set", word))
        }
    }
}
