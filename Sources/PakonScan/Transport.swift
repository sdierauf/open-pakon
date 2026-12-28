import Foundation
import PakonProto

public enum TransportEnd: Equatable, Sendable {
    case timeLimit
    case stripOut
    case stalled
    case noFilm
    case stopped

    public var text: String {
        switch self {
        case .timeLimit: return "time limit reached"
        case .stripOut: return "strip is out"
        case .stalled: return "strip stalled at the exit: pull it out by hand"
        case .noFilm: return "no film in the transport"
        case .stopped: return "stopped"
        }
    }
}

private final class MotorStopGuard {
    let link: PakonLink
    let st: SetupState
    let timeoutMs: UInt32
    var armed = true

    init(link: PakonLink, st: SetupState, timeoutMs: UInt32) {
        self.link = link
        self.st = st
        self.timeoutMs = timeoutMs
    }

    func finish() throws {
        armed = false
        try stopMotor()
    }

    func disarm() {
        armed = false
    }

    private func stopMotor() throws {
        if st.model == .f135Plus {
            try SessionOps.teardown(link, st: st, timeoutMs: timeoutMs)
            return
        }
        var seq = FrameSeq()
        Setup.motorStop(&seq, state: st)
        do {
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: timeoutMs)
        } catch ScanError.noDevice {
            throw ScanError.noDevice
        } catch {
            ScanLogger.log(0, "motor stop failed: \(error.localizedDescription); retrying once after 20 ms")
            Thread.sleep(forTimeInterval: 0.02)
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: timeoutMs)
        }
    }

    deinit {
        if armed {
            armed = false
            try? stopMotor()
        }
    }
}

public enum Transport {
    private static let filmPolls: UInt32 = 3

    public static func advanceSpeed(eeprom: Eeprom, model: ScannerModel) -> UInt16 {
        switch model {
        case .f135: return PakonConstants.advanceSpeedF135
        case .f135Plus: return Setup.motorSpeed(eepromSpeed: eeprom.base(.b4).motorSpeed, adjust: 1000, model: model)
        }
    }

    private static func readLevels(_ link: PakonLink, st: SetupState, timeoutMs: UInt32) throws -> [UInt8]? {
        let r: Frame?
        do {
            r = try ScanCommand.cmd(link, frame: Setup.senseReadFrame(low: st.low), reply: true, timeoutMs: timeoutMs)
        } catch ScanError.noDevice {
            throw ScanError.noDevice
        } catch {
            return nil
        }
        guard let r else { return nil }
        let d = r.data
        guard r.rawType == PacketType.read.rawValue, d.count == 6, d[0] == st.low else { return nil }
        return [d[2], d[3], d[4], d[5]]
    }

    public static func transport(
        _ link: PakonLink,
        eeprom: Eeprom,
        eject: Bool,
        limitSeconds: TimeInterval,
        timeoutMs: UInt32,
        stop: AtomicFlag,
        out: ScanOut
    ) throws -> TransportEnd {
        let s = try SessionOps.setupSession(link, eeprom: eeprom, base: 16, ir: true, timeoutMs: timeoutMs, out: out)
        let t = max(timeoutMs, 2000)
        let plus = s.model == .f135Plus
        let speed = advanceSpeed(eeprom: s.eeprom, model: s.model)
        let guardStop = MotorStopGuard(link: link, st: s.st, timeoutMs: t)

        var seq = FrameSeq()
        do {
            try Setup.motorRun(&seq, state: s.st, speed: speed)
        } catch {
            throw ScanError.param(error.localizedDescription)
        }
        if plus {
            Setup.acquire(&seq, state: s.st, on: true)
        }
        do {
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: t)
        } catch {
            out("transport: motor start failed")
            throw error
        }
        out("motor running at \(speed) (\(eject ? "eject" : "advance"), at most \(Int(limitSeconds)) s)")

        let t0 = Date()
        let replaying = link.isReplaying
        let maxIters = max(1, UInt32(ceil(max(limitSeconds, 0.1) / 0.1)))
        var filmSeen = false, exitSeen = false
        var exitClear: UInt32 = 0, flat: UInt32 = 0, nothing: UInt32 = 0
        var inFilm: UInt32 = 0, outFilm: UInt32 = 0
        var prev: [UInt8] = [0, 0, 0, 0]
        var end = TransportEnd.timeLimit
        var iter: UInt32 = 0
        var polls: UInt32 = 0
        var lastState: (Bool, Bool)? = nil

        while iter < maxIters {
            if stop.value {
                end = .stopped
                break
            }
            var none: DxRoll? = nil
            do {
                _ = try ScanCommand.serviceEvents(link, low: s.st.low, scn: s.st.scn, timeoutMs: t, roll: &none)
            } catch ScanError.noDevice {
                guardStop.disarm()
                out("transport: scanner disconnected")
                throw ScanError.noDevice
            } catch {
            }
            if eject {
                let levels: [UInt8]?
                do {
                    levels = try readLevels(link, st: s.st, timeoutMs: t)
                } catch ScanError.noDevice {
                    guardStop.disarm()
                    out("transport: scanner disconnected")
                    throw ScanError.noDevice
                }
                if let v = levels {
                    let inClear = Setup.senseClear(v, sensor: .entry)
                    let outClear = Setup.senseClear(v, sensor: .exit)
                    if polls % 10 == 0 || lastState == nil || lastState! != (inClear, outClear) {
                        let elapsed = replaying ? Double(iter) * 0.1 : Date().timeIntervalSince(t0)
                        out(String(format: "  sensors %4.1f s: entry %3u %3u (%@), exit %3u %3u (%@)",
                                   elapsed, v[0], v[1], inClear ? "clear" : "film",
                                   v[2], v[3], outClear ? "clear" : "film"))
                    }
                    lastState = (inClear, outClear)
                    polls += 1
                    inFilm = inClear ? 0 : inFilm + 1
                    outFilm = outClear ? 0 : outFilm + 1
                    filmSeen = filmSeen || inFilm >= filmPolls || outFilm >= filmPolls
                    exitSeen = exitSeen || outFilm >= filmPolls
                    exitClear = (exitSeen && inClear && outClear) ? exitClear + 1 : 0
                    nothing = (inClear && outClear && !filmSeen) ? nothing + 1 : 0
                    let still = abs(Int(v[2]) - Int(prev[2])) <= 4 && abs(Int(v[3]) - Int(prev[3])) <= 4
                    flat = (inClear && !outClear && still) ? flat + 1 : 0
                    prev = v
                    if exitClear >= 5 { end = .stripOut; break }
                    if flat >= 15 { end = .stalled; break }
                    if nothing >= 150 { end = .noFilm; break }
                }
            }
            iter += 1
            if !replaying {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }

        do {
            try guardStop.finish()
            out("motor stop: OK")
            out("\(eject ? "eject" : "advance"): \(eject ? end.text : "done")")
            return end
        } catch {
            out("motor stop: FAILED")
            out("\(eject ? "eject" : "advance"): \(eject ? end.text : "done")")
            throw error
        }
    }

    public static func ejectTail(
        _ link: PakonLink,
        st: SetupState,
        eeprom: Eeprom,
        timeoutMs: UInt32,
        stop: AtomicFlag,
        out: ScanOut
    ) throws -> TransportEnd {
        try ejectTailWith(
            link, st: st, eeprom: eeprom, timeoutMs: timeoutMs,
            minRun: 1.2, maxRun: 6.0, pollInterval: 0.1, stop: stop, out: out
        )
    }

    public static func ejectTailWith(
        _ link: PakonLink,
        st: SetupState,
        eeprom: Eeprom,
        timeoutMs: UInt32,
        minRun: TimeInterval,
        maxRun: TimeInterval,
        pollInterval: TimeInterval,
        stop: AtomicFlag,
        out: ScanOut
    ) throws -> TransportEnd {
        let t = max(timeoutMs, 2000)
        let plus = st.model == .f135Plus
        let speed = advanceSpeed(eeprom: eeprom, model: st.model)
        SessionOps.panel(link, st: st, word: PakonConstants.panelEjecting, timeoutMs: t, out: out)
        let guardStop = MotorStopGuard(link: link, st: st, timeoutMs: t)

        var seq = FrameSeq()
        do {
            try Setup.motorRun(&seq, state: st, speed: speed)
        } catch {
            throw ScanError.param(error.localizedDescription)
        }
        if plus {
            Setup.acquire(&seq, state: st, on: true)
        }
        do {
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: t)
        } catch {
            out("eject-tail: motor start failed")
            throw error
        }
        out("ejecting film tail at speed \(speed)...")

        let t0 = Date()
        let replaying = link.isReplaying
        let usePollCounts = pollInterval > 0
        let minPolls: UInt32 = (usePollCounts && minRun > 0) ? UInt32(ceil(minRun / pollInterval)) : 0
        let maxPolls: UInt32 = !usePollCounts ? UInt32.max : (maxRun > 0 ? max(1, UInt32(ceil(maxRun / pollInterval))) : 0)
        var polls: UInt32 = 0
        var exitClear: UInt32 = 0, flat: UInt32 = 0
        var prev: [UInt8] = [0, 0, 0, 0]
        var end = TransportEnd.timeLimit

        while usePollCounts ? (polls < maxPolls) : (Date().timeIntervalSince(t0) < maxRun) {
            if stop.value {
                end = .stopped
                break
            }
            var none: DxRoll? = nil
            do {
                _ = try ScanCommand.serviceEvents(link, low: st.low, scn: st.scn, timeoutMs: t, roll: &none)
            } catch ScanError.noDevice {
                guardStop.disarm()
                out("eject-tail: scanner disconnected")
                throw ScanError.noDevice
            } catch {
            }
            let levels: [UInt8]?
            do {
                levels = try readLevels(link, st: st, timeoutMs: t)
            } catch ScanError.noDevice {
                guardStop.disarm()
                out("eject-tail: scanner disconnected")
                throw ScanError.noDevice
            }
            polls += 1
            let pastMin = usePollCounts ? (polls >= minPolls) : (Date().timeIntervalSince(t0) >= minRun)
            if let v = levels {
                let inClear = Setup.senseClear(v, sensor: .entry)
                let outClear = Setup.senseClear(v, sensor: .exit)
                exitClear = (inClear && outClear) ? exitClear + 1 : 0
                let still = abs(Int(v[2]) - Int(prev[2])) <= 4 && abs(Int(v[3]) - Int(prev[3])) <= 4
                flat = (inClear && !outClear && still) ? flat + 1 : 0
                prev = v
                if pastMin {
                    if exitClear >= 5 { end = .stripOut; break }
                    if flat >= 15 { end = .stalled; break }
                }
            } else if pastMin {
                end = .stripOut
                break
            }
            if pollInterval > 0 && !replaying {
                Thread.sleep(forTimeInterval: pollInterval)
            }
        }

        do {
            try guardStop.finish()
            out("eject-tail: \(end.text) (motor stop: OK)")
            return end
        } catch {
            out("eject-tail: \(end.text) (motor stop: FAILED)")
            throw error
        }
    }

    public static func timedAdvancePlus(
        _ link: PakonLink,
        seconds: UInt32,
        timeoutMs: UInt32,
        stop: AtomicFlag,
        out: ScanOut
    ) throws {
        ScanCommand.bridgeOpen(link, timeoutMs: timeoutMs)
        let picm = [BusAddress.picMPlus.rawValue, BusAddress.picM.rawValue].first {
            ScanCommand.probePic(link, addr: $0, timeoutMs: timeoutMs) == .present
        }
        guard let m = picm else {
            out("advance: no motor PIC answered (0x44/0x24)")
            throw ScanError.noDevice
        }
        guard m == BusAddress.picMPlus.rawValue else {
            out("advance: F-135 detected. Timed advance replays F-135+ values and is not used on F-135.")
            throw ScanError.param("F-135: use code-built eject")
        }
        out(String(format: "advance: motor PIC at 0x%02x (F-135+), running transport for %us", m, seconds))
        var errs = 0
        func send(_ ty: PacketType, _ d: [UInt8]) {
            guard let f = try? Frame(type: ty, data: d),
                  (try? ScanCommand.cmd(link, frame: f, reply: true, timeoutMs: timeoutMs)) != nil else {
                errs += 1
                return
            }
        }
        send(.write, [m, 0x02, 0xA5, 0x7E, 0x64])
        send(.command, [m, 0x00, 0xA0])
        send(.write, [m, 0x03, 0x82, 0x00, 0x63, 0x00])
        var interrupted = false
        for _ in 0..<seconds {
            if stop.value {
                interrupted = true
                break
            }
            Thread.sleep(forTimeInterval: 1.0)
            if let f = try? Frame(type: .readStatus, data: [m]) {
                _ = try? ScanCommand.cmd(link, frame: f, reply: true, timeoutMs: timeoutMs)
            }
        }
        if interrupted {
            out("advance: interrupted — stopping the motor before exit")
        }
        send(.write, [m, 0x03, 0x82, 0x00, 0x60, 0x00])
        send(.command, [m, 0x00, 0xA2])
        send(.write, [m, 0x03, 0x82, 0x09, 0x17, 0x02])
        send(.write, [m, 0x03, 0x82, 0x09, 0x17, 0x00])
        out("advance: done (\(errs) command errors)")
        if errs > 0 || interrupted {
            throw ScanError.proto("\(errs) command errors")
        }
    }
}
