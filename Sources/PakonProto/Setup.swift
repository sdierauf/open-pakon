import Foundation

public enum PakonConstants {
    public static let bankCCD: UInt8 = 0x82
    public static let bankAFE: UInt8 = 0x84

    public static let ledPeriodF135: UInt16 = 0x0997
    public static let ledPeriodF135Plus: UInt16 = 0x03D6

    public static let panelIdle: UInt16 = 0x0017
    public static let panelCalibrating: UInt16 = 0x00D4
    public static let panelFeed: UInt16 = 0x0015
    public static let panelWaitFilm: UInt16 = panelFeed | 0x0280
    public static let panelScanning: UInt16 = panelFeed | 0x0200
    public static let panelEjecting: UInt16 = panelIdle | 0x0200
    public static let panelNextStrip: UInt16 = panelWaitFilm

    public static let advanceSpeedF135: UInt16 = 0x251C
    public static let senseClearLevel: UInt8 = 170

    public static let hostFlagEvent: UInt8 = 0x80
    public static let hostFlagOverflow: UInt8 = 0x02

    public static let lampStable: UInt8 = 0x02
    public static let lampWarning: UInt8 = 0x20
    public static let lampFault: UInt8 = 0x40
}

public enum ScannerModel: String, Equatable, Hashable, Sendable {
    case f135
    case f135Plus

    public var name: String {
        switch self {
        case .f135: return "F-135"
        case .f135Plus: return "F-135+"
        }
    }
}

public enum SetupError: Error, LocalizedError, Equatable, Sendable {
    case unknownMode(base: UInt32)
    case integration(UInt16)
    case ledCurrent
    case duty
    case enable(UInt8)
    case afe
    case motorSpeed(UInt16)
    case pixelWindow(start: UInt16, end: UInt16, dualTap: Bool)
    case unsafe(Int)

    public var errorDescription: String? {
        switch self {
        case .unknownMode(let base): return "no scan mode for base \(base)"
        case .integration(let v): return String(format: "integration 0x%x above 0xffd", v)
        case .ledCurrent: return "LED current above the board ceiling"
        case .duty: return "LED duty above period - 2"
        case .enable(let e): return String(format: "LED enable 0x%x has unknown bits", e)
        case .afe: return "A/D gain or offset out of range"
        case .motorSpeed(let s): return "motor speed \(s) outside the board range"
        case .pixelWindow(let start, let end, let dualTap):
            return "CCD pixel window \(start)..\(end) out of range (dualTap: \(dualTap))"
        case .unsafe(let i): return "frame \(i) is unsafe to send"
        }
    }
}

public struct FrameSeq: Equatable, Sendable {
    public private(set) var frames: [Frame] = []
    public private(set) var delaysMs: [UInt16] = []
    private var pendingDelay: UInt16 = 0

    public init() {}

    public var count: Int { frames.count }
    public var isEmpty: Bool { frames.isEmpty }

    public func delayMs(at index: Int) -> UInt16 {
        delaysMs[index]
    }

    public func checkSafe() throws {
        for (i, f) in frames.enumerated() {
            if !f.isSafeOutbound(allowBootloaderProbe: false) {
                throw SetupError.unsafe(i)
            }
        }
    }

    public mutating func push(_ type: PacketType, _ data: [UInt8]) {
        let f = try! Frame(type: type, data: data)
        frames.append(f)
        delaysMs.append(pendingDelay)
        pendingDelay = 0
    }

    public mutating func delayNext(_ ms: UInt16) {
        pendingDelay = ms
    }

    public mutating func busyPoll(_ addr: UInt8) {
        push(.readStatus, [addr])
    }

    public mutating func writeReg(_ addr: UInt8, _ reg: UInt8, _ val: [UInt8]) {
        var d = [addr, UInt8(val.count), reg]
        d.append(contentsOf: val)
        push(.write, d)
        busyPoll(addr)
    }

    public mutating func writeU8(_ addr: UInt8, _ reg: UInt8, _ v: UInt8) {
        writeReg(addr, reg, [v])
    }

    public mutating func writeFpga(_ scn: UInt8, _ bank: UInt8, _ reg: UInt8, _ v: UInt16) {
        writeReg(scn, bank, [reg, UInt8(v & 0xFF), UInt8(v >> 8)])
    }

    public mutating func command(_ addr: UInt8, _ cmd: UInt8) {
        push(.command, [addr, 0x00, cmd])
        busyPoll(addr)
    }

    public mutating func readReg(_ addr: UInt8, _ n: UInt8, _ reg: UInt8) {
        push(.read, [addr, n, reg])
    }

    public mutating func resetFifos(_ low: UInt8) {
        push(.write, [BusAddress.host.rawValue, 0x01, 0x84, 0x02])
        command(low, 0x8A)
    }
}

public struct SetupState: Equatable, Sendable {
    public var low: UInt8
    public var scn: UInt8
    public var reg0: UInt16
    public var reg4: UInt16
    public var reg5: UInt16
    public var reg6: UInt16
    public var low89: UInt8

    public var model: ScannerModel {
        low == BusAddress.picL.rawValue ? .f135 : .f135Plus
    }

    public var irOn: Bool {
        (reg0 & 0x100) != 0
    }
}

public struct ScanMode: Equatable, Sendable {
    public var trigger: UInt16
    public var ir: Bool
    public var dualTap: Bool
    public var integration: UInt16
    public var pixelStart: UInt16
    public var pixelEnd: UInt16
    public var low89: UInt8

    public init(trigger: UInt16 = 0, ir: Bool = false, dualTap: Bool = false, integration: UInt16 = 0, pixelStart: UInt16 = 0, pixelEnd: UInt16 = 0, low89: UInt8 = 0) {
        self.trigger = trigger
        self.ir = ir
        self.dualTap = dualTap
        self.integration = integration
        self.pixelStart = pixelStart
        self.pixelEnd = pixelEnd
        self.low89 = low89
    }
}

public struct LedValues: Equatable, Sendable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8
    public var ir: UInt8

    public init(r: UInt8 = 0, g: UInt8 = 0, b: UInt8 = 0, ir: UInt8 = 0) {
        self.r = r; self.g = g; self.b = b; self.ir = ir
    }
}

public enum SensorKind: Equatable, Sendable {
    case entry
    case exit
}

public enum Setup {
    public static let ledCeilingF135: [LedValues] = [
        LedValues(r: 6, g: 8, b: 8, ir: 0),
        LedValues(r: 8, g: 8, b: 8, ir: 8),
    ]
    public static let ledCeilingF135Plus: [LedValues] = [
        LedValues(r: 4, g: 20, b: 20, ir: 0),
        LedValues(r: 8, g: 24, b: 24, ir: 8),
    ]

    public static func ledCeiling(model: ScannerModel, irOn: Bool) -> LedValues {
        let idx = irOn ? 1 : 0
        return model == .f135 ? ledCeilingF135[idx] : ledCeilingF135Plus[idx]
    }

    public static func pixelWindow(eepromOffset: UInt16, dualTap: Bool) -> (UInt16, UInt16) {
        let start: UInt16 = dualTap ? 3 : 6
        let height: UInt32 = dualTap ? 1000 : 2000
        let sum = UInt32(eepromOffset) + height
        let end = UInt16(min(sum, UInt32(UInt16.max)))
        return (start, end)
    }

    public static func scanMode(model: ScannerModel, base: UInt32, ir: Bool, eepromOffset: UInt16) throws -> ScanMode {
        let trigger: UInt16
        let integration: UInt16
        switch (model, base) {
        case (.f135Plus, 16): (trigger, integration) = ir ? (0x0031, 0x09C2) : (0x003C, 0x0FFD)
        case (.f135Plus, 8):  (trigger, integration) = ir ? (0x004D, 0x0850) : (0x0075, 0x0AFD)
        case (.f135Plus, 4):  (trigger, integration) = ir ? (0x00C5, 0x04E2) : (0x0107, 0x0753)
        case (.f135, 16):     (trigger, integration) = ir ? (0x0010, 0x0C1A) : (24, 0x0FF0)
        case (.f135, 8):      (trigger, integration) = ir ? (28, 0x0913) : (38, 0x0D9D)
        case (.f135, 4):      (trigger, integration) = ir ? (64, 0x060D) : (85, 0x0913)
        default: throw SetupError.unknownMode(base: base)
        }
        let dualTap = (base == 4)
        let minStart: UInt16 = dualTap ? 3 : 6
        let height: UInt32 = dualTap ? 1000 : 2000
        let maxEnd: UInt32 = dualTap ? 0x0424 : 0x0848
        let end32 = UInt32(eepromOffset) + height
        if eepromOffset < minStart || end32 > maxEnd || end32 <= UInt32(minStart) {
            let clampedEnd = UInt16(min(end32, UInt32(UInt16.max)))
            throw SetupError.pixelWindow(start: eepromOffset, end: clampedEnd, dualTap: dualTap)
        }
        let (ps, pe) = pixelWindow(eepromOffset: eepromOffset, dualTap: dualTap)
        return ScanMode(trigger: trigger, ir: ir, dualTap: dualTap, integration: integration, pixelStart: ps, pixelEnd: pe, low89: base == 8 ? 1 : 0)
    }

    public static func scanPx(base: UInt32) -> UInt32 {
        switch base {
        case 16: return 2000
        case 8: return 1500
        case 4: return 1000
        default: return 0
        }
    }

    public static func ledPeriod(model: ScannerModel, integration: UInt16) -> UInt16 {
        switch model {
        case .f135: return UInt16(UInt32(integration) * 6 / 10)
        case .f135Plus: return UInt16(UInt32(integration) * 6 / 25)
        }
    }

    public static func buildInit(_ seq: inout FrameSeq, low: UInt8, scn: UInt8, ledPeriod: UInt16) -> SetupState {
        seq.writeU8(scn, 0x97, 0x01)
        seq.writeU8(low, 0x03, 0x01)
        seq.readReg(low, 0x0C, 0x07)
        seq.writeU8(scn, 0x03, 0x01)
        seq.readReg(scn, 0x0C, 0x07)
        seq.resetFifos(low)

        seq.writeReg(low, 0x8F, [0xE8, 0xFF, 0x18, 0x00])
        seq.writeReg(low, 0x8C, [0xE0, 0xFF, 0x20, 0x00])
        seq.writeReg(low, 0x8B, [0xF0, 0x00, 0x20, 0x03])
        seq.writeReg(low, 0x8D, [0xA0, 0x00, 0x70, 0x03])
        seq.writeU8(low, 0xD0, 0x00)
        seq.writeU8(low, 0xD1, 0x01)
        seq.writeReg(low, 0x87, [0x00, 0x00])

        seq.writeU8(low, 0x80, 0x01)
        var duties = [UInt8](repeating: 0, count: 12)
        duties[10] = UInt8(ledPeriod & 0xFF)
        duties[11] = UInt8(ledPeriod >> 8)
        seq.writeReg(low, 0x82, duties)
        seq.writeU8(low, 0x80, 0x00)
        seq.writeU8(low, 0x89, 0x00)

        let st = SetupState(low: low, scn: scn, reg0: 0x0060, reg4: 0x003E, reg5: 0x080E, reg6: 0x0FFD, low89: 0)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x6, st.reg6)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x0, st.reg0)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0xB, 0x0000)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x4, st.reg4)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x5, st.reg5)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x1, 0x0000)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x2, 0x0000)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x3, 0x0000)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0xA, 0x0400)
        seq.writeFpga(scn, PakonConstants.bankAFE, 0x0, 0x0078)
        seq.writeFpga(scn, PakonConstants.bankAFE, 0x1, 0x0080)

        seq.command(scn, 0xA2)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x9, 0x0014)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x9, 0x0017)
        return st
    }

    public static func configure(_ seq: inout FrameSeq, state st: inout SetupState, mode: ScanMode) throws {
        if mode.integration > 0x0FFD {
            throw SetupError.integration(mode.integration)
        }
        let minStart: UInt16 = mode.dualTap ? 3 : 6
        let maxEnd: UInt16 = mode.dualTap ? 0x0424 : 0x0848
        if mode.pixelStart < minStart || mode.pixelEnd <= mode.pixelStart || mode.pixelEnd > maxEnd {
            throw SetupError.pixelWindow(start: mode.pixelStart, end: mode.pixelEnd, dualTap: mode.dualTap)
        }
        let low = st.low
        let scn = st.scn
        seq.resetFifos(low)
        seq.writeReg(low, 0x91, [UInt8(mode.trigger & 0xFF), UInt8(mode.trigger >> 8), 0x01])

        if mode.ir != ((st.reg0 & 0x100) != 0) {
            st.reg0 = mode.ir ? (st.reg0 | 0x100) : (st.reg0 & ~0x100)
            seq.writeFpga(scn, PakonConstants.bankCCD, 0x0, st.reg0)
        }
        if st.reg6 != mode.integration {
            st.reg6 = mode.integration
            seq.writeFpga(scn, PakonConstants.bankCCD, 0x6, st.reg6)
        }
        if mode.dualTap != ((st.reg0 & 0x002) != 0) {
            st.reg0 = mode.dualTap ? (st.reg0 | 0x002) : (st.reg0 & ~0x002)
            seq.writeFpga(scn, PakonConstants.bankCCD, 0x0, st.reg0)
        }
        if st.reg4 != mode.pixelStart {
            st.reg4 = mode.pixelStart
            seq.writeFpga(scn, PakonConstants.bankCCD, 0x4, st.reg4)
        }
        if st.reg5 != mode.pixelEnd {
            st.reg5 = mode.pixelEnd
            seq.writeFpga(scn, PakonConstants.bankCCD, 0x5, st.reg5)
        }
        if st.low89 != mode.low89 {
            st.low89 = mode.low89
            seq.writeU8(low, 0x89, st.low89)
        }
        seq.resetFifos(low)
    }

    public static func teardown(_ seq: inout FrameSeq, state st: SetupState) {
        seq.writeFpga(st.scn, PakonConstants.bankCCD, 0x0, st.reg0 & ~1)
        seq.writeU8(st.low, 0x80, 0x00)
        seq.resetFifos(st.low)
        seq.command(st.low, 0x92)
        seq.delayNext(20)
        seq.command(st.scn, 0xA2)
    }

    public static func panel(_ seq: inout FrameSeq, state st: SetupState, word: UInt16) {
        seq.writeFpga(st.scn, PakonConstants.bankCCD, 0x9, word)
    }

    public static func acquire(_ seq: inout FrameSeq, state st: SetupState, on: Bool) {
        let v = on ? (st.reg0 | 1) : (st.reg0 & ~1)
        seq.writeFpga(st.scn, PakonConstants.bankCCD, 0x0, v)
    }

    private static func encOffset(_ v: Int32) -> UInt16 {
        UInt16(v.magnitude) | (v < 0 ? 0x100 : 0)
    }

    public static func afe(_ seq: inout FrameSeq, state st: SetupState, gain: [Int32], offset: [Int32]) throws {
        precondition(gain.count == 3 && offset.count == 3)
        if gain.contains(where: { $0 < 0 || $0 > 0x3E }) || offset.contains(where: { $0 < -255 || $0 > 255 }) {
            throw SetupError.afe
        }
        for c in 0..<3 {
            seq.writeFpga(st.scn, PakonConstants.bankAFE, UInt8(2 + c), UInt16(gain[c]))
        }
        for c in 0..<3 {
            seq.writeFpga(st.scn, PakonConstants.bankAFE, UInt8(5 + c), encOffset(offset[c]))
        }
    }

    private static func dutyBytes(_ duty: [UInt16], period: UInt16) throws -> [UInt8] {
        precondition(duty.count == 4)
        if period < 2 || duty.contains(where: { $0 > period - 2 }) {
            throw SetupError.duty
        }
        let words = [duty[2], duty[3], duty[0], 0, duty[1], period]
        var out = [UInt8](repeating: 0, count: 12)
        for (i, w) in words.enumerated() {
            out[2 * i] = UInt8(w & 0xFF)
            out[2 * i + 1] = UInt8(w >> 8)
        }
        return out
    }

    public static func leds(_ seq: inout FrameSeq, state st: SetupState, enable: UInt8, current: LedValues, duty: [UInt16], period: UInt16) throws {
        if (enable & ~0x03) != 0 {
            throw SetupError.enable(enable)
        }
        let c = ledCeiling(model: st.model, irOn: st.irOn)
        if current.r > c.r || current.g > c.g || current.b > c.b || current.ir > c.ir {
            throw SetupError.ledCurrent
        }
        let bytes = try dutyBytes(duty, period: period)
        seq.writeU8(st.low, 0x80, enable)
        seq.writeReg(st.low, 0x81, [current.b, current.ir, current.r, 0, current.g])
        seq.writeReg(st.low, 0x82, bytes)
    }

    private static func speedRange(_ model: ScannerModel) -> ClosedRange<UInt16> {
        switch model {
        case .f135: return 400...9500
        case .f135Plus: return 1000...32766
        }
    }

    public static func motorSpeed(eepromSpeed: UInt16, adjust: UInt16, model: ScannerModel) -> UInt16 {
        let adj = UInt32(min(max(adjust, 900), 1100))
        let v = UInt32(eepromSpeed) * adj / 1000
        let r = speedRange(model)
        return UInt16(min(max(v, UInt32(r.lowerBound)), UInt32(r.upperBound)))
    }

    public static func scanStart(
        _ seq: inout FrameSeq,
        state st: inout SetupState,
        pixelStart: UInt16,
        duty: [UInt16],
        period: UInt16,
        motorSpeed: UInt16,
        trigger: UInt16
    ) throws {
        if !speedRange(st.model).contains(motorSpeed) {
            throw SetupError.motorSpeed(motorSpeed)
        }
        let bytes = try dutyBytes(duty, period: period)
        let low = st.low
        let scn = st.scn

        seq.writeFpga(scn, PakonConstants.bankCCD, 0x0, st.reg0 & ~1)
        seq.resetFifos(low)
        st.reg4 = pixelStart
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x4, pixelStart)
        seq.writeU8(low, 0x80, st.irOn ? 0x03 : 0x01)
        seq.writeReg(low, 0x82, bytes)
        seq.writeReg(scn, 0xA5, [UInt8(motorSpeed & 0xFF), UInt8(motorSpeed >> 8)])
        seq.command(scn, 0xA0)
        seq.writeFpga(scn, PakonConstants.bankCCD, 0x0, st.reg0 | 1)
        dxStart(&seq, state: st, trigger: trigger)
    }

    public static func dxStart(_ seq: inout FrameSeq, state st: SetupState, trigger: UInt16) {
        seq.writeReg(st.low, 0x91, [UInt8(trigger & 0xFF), UInt8(trigger >> 8), 0x01])
    }

    public static func motorRun(_ seq: inout FrameSeq, state st: SetupState, speed: UInt16) throws {
        if !speedRange(st.model).contains(speed) {
            throw SetupError.motorSpeed(speed)
        }
        seq.writeReg(st.scn, 0xA5, [UInt8(speed & 0xFF), UInt8(speed >> 8)])
        seq.command(st.scn, 0xA0)
    }

    public static func motorStop(_ seq: inout FrameSeq, state st: SetupState) {
        seq.command(st.scn, 0xA2)
    }

    private static func readFrame(_ addr: UInt8, _ n: UInt8, _ reg: UInt8) -> Frame {
        try! Frame(type: .read, data: [addr, n, reg])
    }

    public static func senseReadFrame(low: UInt8) -> Frame {
        readFrame(low, 0x04, 0x93)
    }

    public static func senseClear(_ level: [UInt8], sensor: SensorKind) -> Bool {
        precondition(level.count >= 4)
        let slice = sensor == .entry ? level[0..<2] : level[2..<4]
        return slice.allSatisfy { $0 >= PakonConstants.senseClearLevel }
    }

    public static func eventReadFrame(addr: UInt8) -> Frame {
        readFrame(addr, 0x01, 0x02)
    }

    public static func eventParse(_ reply: Frame, addr: UInt8) -> UInt8? {
        let d = reply.data
        guard reply.rawType == PacketType.read.rawValue, d.count >= 3, d[0] == addr, (d[1] & 0x80) != 0 else {
            return nil
        }
        return d[2]
    }

    public static func eventFollowup(_ seq: inout FrameSeq, addr: UInt8, status: UInt8, isLow: Bool) {
        seq.writeReg(addr, 0x06, [0x00, status])
        if isLow {
            seq.readReg(addr, 0x1E, 0x90)
            if (status & 0x5B) != 0 {
                seq.readReg(addr, 0x02, 0x84)
                seq.readReg(addr, 0x04, 0x88)
            }
        }
    }

    public static func lampFlagsFrame(low: UInt8) -> Frame {
        readFrame(low, 0x01, 0x83)
    }

    public static func lampTempsFrame(low: UInt8) -> Frame {
        readFrame(low, 0x04, 0x88)
    }

    public static func lampFlagsParse(_ reply: Frame, low: UInt8) -> UInt8? {
        let d = reply.data
        guard reply.rawType == PacketType.read.rawValue, d.count >= 3, d[0] == low else { return nil }
        return d[2]
    }

    public static func lampTempsParse(_ reply: Frame, low: UInt8) -> (Double, Double)? {
        let d = reply.data
        guard reply.rawType == PacketType.read.rawValue, d.count >= 6, d[0] == low else { return nil }
        func temp(_ i: Int) -> Double {
            let raw = Int16(bitPattern: UInt16(d[i]) | (UInt16(d[i + 1]) << 8))
            return Double(raw) / 16.0
        }
        return (temp(2), temp(4))
    }
}
