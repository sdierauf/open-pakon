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

public extension ScannerHardwareProfile {
    func appendTransportStart(to seq: inout FrameSeq, state st: SetupState, speed: UInt16) throws(SetupError) {
        try Setup.motorRun(&seq, state: st, speed: speed)
        if enablesAcquireDuringTransport {
            Setup.acquire(&seq, state: st, on: true)
        }
    }

    func stopTransport(_ link: PakonLink, state st: SetupState, timeoutMs: UInt32) throws(ScanError) {
        if usesFullTeardownOnTransportStop {
            try SessionOps.teardown(link, st: st, timeoutMs: timeoutMs)
            return
        }
        var seq = FrameSeq()
        Setup.motorStop(&seq, state: st)
        do {
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: timeoutMs)
        } catch .noDevice {
            throw .noDevice
        } catch {
            ScanLogger.log(0, "motor stop failed: \(error.localizedDescription); retrying once after 20 ms")
            link.clock.sleep(seconds: 0.02)
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: timeoutMs)
        }
    }
}

public enum Transport {
    private static let filmPolls: UInt32 = 3

    private enum SensorPolicy {
        case none
        case fullEject
        case tailEject(minPolls: UInt32, minRun: TimeInterval, usePollCounts: Bool)

        var readsSensors: Bool {
            if case .none = self { return false }
            return true
        }
    }

    private struct SensorTracker {
        var filmSeen = false
        var exitSeen = false
        var exitClear: UInt32 = 0
        var flat: UInt32 = 0
        var nothing: UInt32 = 0
        var inFilm: UInt32 = 0
        var outFilm: UInt32 = 0
        var prev: [UInt8] = [0, 0, 0, 0]
        var polls: UInt32 = 0
        var lastState: (Bool, Bool)? = nil

        mutating func observe(
            levels: [UInt8]?,
            policy: SensorPolicy,
            elapsed: TimeInterval,
            out: ScanOut
        ) -> TransportEnd? {
            switch policy {
            case .none:
                return nil

            case .fullEject:
                guard let v = levels else { return nil }
                let inClear = Setup.senseClear(v, sensor: .entry)
                let outClear = Setup.senseClear(v, sensor: .exit)
                if polls % 10 == 0 || lastState == nil || lastState! != (inClear, outClear) {
                    out(String(format: "  sensors %4.1f s: entry %3u %3u (%@), exit %3u %3u (%@)",
                               elapsed, v[0], v[1], inClear ? "clear" : "film",
                               v[2], v[3], outClear ? "clear" : "film"))
                }
                lastState = (inClear, outClear)
                polls += 1
                inFilm = inClear ? 0 : inFilm + 1
                outFilm = outClear ? 0 : outFilm + 1
                filmSeen = filmSeen || inFilm >= Transport.filmPolls || outFilm >= Transport.filmPolls
                exitSeen = exitSeen || outFilm >= Transport.filmPolls
                exitClear = (exitSeen && inClear && outClear) ? exitClear + 1 : 0
                nothing = (inClear && outClear && !filmSeen) ? nothing + 1 : 0
                let still = abs(Int(v[2]) - Int(prev[2])) <= 4 && abs(Int(v[3]) - Int(prev[3])) <= 4
                flat = (inClear && !outClear && still) ? flat + 1 : 0
                prev = v
                if exitClear >= 5 { return .stripOut }
                if flat >= 15 { return .stalled }
                if nothing >= 150 { return .noFilm }
                return nil

            case .tailEject(let minPolls, let minRun, let usePollCounts):
                polls += 1
                let pastMin = usePollCounts ? (polls >= minPolls) : (elapsed >= minRun)
                if let v = levels {
                    let inClear = Setup.senseClear(v, sensor: .entry)
                    let outClear = Setup.senseClear(v, sensor: .exit)
                    exitClear = (inClear && outClear) ? exitClear + 1 : 0
                    let still = abs(Int(v[2]) - Int(prev[2])) <= 4 && abs(Int(v[3]) - Int(prev[3])) <= 4
                    flat = (inClear && !outClear && still) ? flat + 1 : 0
                    prev = v
                    if pastMin {
                        if exitClear >= 5 { return .stripOut }
                        if flat >= 15 { return .stalled }
                    }
                    return nil
                }
                return pastMin ? .stripOut : nil
            }
        }
    }

    public static func advanceSpeed(eeprom: Eeprom, model: ScannerModel) -> UInt16 {
        model.profile.advanceSpeed(eeprom: eeprom)
    }

    private static func readLevels(_ link: PakonLink, st: SetupState, timeoutMs: UInt32) throws(ScanError) -> [UInt8]? {
        do {
            return try link.trySend(SenseReadCommand(low: st.low), timeoutMs: timeoutMs)
        } catch .noDevice {
            throw .noDevice
        } catch {
            return nil
        }
    }

    private static func runMotorLoop(
        _ link: PakonLink,
        st: SetupState,
        eeprom: Eeprom,
        timeoutMs: UInt32,
        maxRun: TimeInterval,
        pollInterval: TimeInterval,
        policy: SensorPolicy,
        label: String,
        startMessage: (UInt16) -> String,
        finishMessage: (TransportEnd, Bool) -> [String],
        stop: AtomicFlag,
        out: ScanOut
    ) throws(ScanError) -> TransportEnd {
        let t = max(timeoutMs, 2000)
        let profile = st.profile
        let speed = profile.advanceSpeed(eeprom: eeprom)
        let guardStop = HardwareGuard { () throws(ScanError) in
            try profile.stopTransport(link, state: st, timeoutMs: t)
        }

        var seq = FrameSeq()
        do {
            try profile.appendTransportStart(to: &seq, state: st, speed: speed)
        } catch {
            throw .param(error.localizedDescription)
        }
        do {
            try ScanCommand.runSeq(link, seq: seq, timeoutMs: t)
        } catch {
            out("\(label): motor start failed")
            throw error
        }
        out(startMessage(speed))

        let clock = link.clock
        let t0 = clock.now()
        let usePollCounts = pollInterval > 0
        let maxIters: UInt32 = !usePollCounts
            ? UInt32.max
            : (maxRun > 0 ? max(1, UInt32(ceil(maxRun / pollInterval))) : 0)
        var tracker = SensorTracker()
        var end = TransportEnd.timeLimit
        var iter: UInt32 = 0

        while usePollCounts ? (iter < maxIters) : ((clock.now() - t0) < maxRun) {
            if stop.value {
                end = .stopped
                break
            }
            var none: DxRoll? = nil
            do {
                _ = try ScanCommand.serviceEvents(link, low: st.low, scn: st.scn, timeoutMs: t, roll: &none)
            } catch .noDevice {
                guardStop.disarm()
                out("\(label): scanner disconnected")
                throw .noDevice
            } catch {
            }
            if policy.readsSensors {
                let levels: [UInt8]?
                do {
                    levels = try readLevels(link, st: st, timeoutMs: t)
                } catch .noDevice {
                    guardStop.disarm()
                    out("\(label): scanner disconnected")
                    throw .noDevice
                }
                if let resolved = tracker.observe(levels: levels, policy: policy, elapsed: clock.now() - t0, out: out) {
                    end = resolved
                    break
                }
            }
            iter += 1
            if pollInterval > 0 {
                clock.sleep(seconds: pollInterval)
            }
        }

        do {
            try guardStop.finish()
            for line in finishMessage(end, true) { out(line) }
            return end
        } catch {
            for line in finishMessage(end, false) { out(line) }
            throw error
        }
    }

    public static func transport(
        _ link: PakonLink,
        eeprom: Eeprom,
        eject: Bool,
        limitSeconds: TimeInterval,
        timeoutMs: UInt32,
        stop: AtomicFlag,
        out: ScanOut
    ) throws(ScanError) -> TransportEnd {
        let s = try SessionOps.setupSession(link, eeprom: eeprom, base: .b16, ir: true, timeoutMs: timeoutMs, out: out)
        return try runMotorLoop(
            link,
            st: s.st,
            eeprom: s.eeprom,
            timeoutMs: timeoutMs,
            maxRun: max(limitSeconds, 0.1),
            pollInterval: 0.1,
            policy: eject ? .fullEject : .none,
            label: "transport",
            startMessage: { speed in
                "motor running at \(speed) (\(eject ? "eject" : "advance"), at most \(Int(limitSeconds)) s)"
            },
            finishMessage: { end, stopOk in
                [
                    "motor stop: \(stopOk ? "OK" : "FAILED")",
                    "\(eject ? "eject" : "advance"): \(eject ? end.text : "done")",
                ]
            },
            stop: stop,
            out: out
        )
    }

    public static func ejectTail(
        _ link: PakonLink,
        st: SetupState,
        eeprom: Eeprom,
        timeoutMs: UInt32,
        stop: AtomicFlag,
        out: ScanOut
    ) throws(ScanError) -> TransportEnd {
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
    ) throws(ScanError) -> TransportEnd {
        let t = max(timeoutMs, 2000)
        SessionOps.panel(link, st: st, word: PakonConstants.panelEjecting, timeoutMs: t, out: out)
        let usePollCounts = pollInterval > 0
        let minPolls: UInt32 = (usePollCounts && minRun > 0) ? UInt32(ceil(minRun / pollInterval)) : 0
        return try runMotorLoop(
            link,
            st: st,
            eeprom: eeprom,
            timeoutMs: timeoutMs,
            maxRun: maxRun,
            pollInterval: pollInterval,
            policy: .tailEject(minPolls: minPolls, minRun: minRun, usePollCounts: usePollCounts),
            label: "eject-tail",
            startMessage: { speed in
                "ejecting film tail at speed \(speed)..."
            },
            finishMessage: { end, stopOk in
                ["eject-tail: \(end.text) (motor stop: \(stopOk ? "OK" : "FAILED"))"]
            },
            stop: stop,
            out: out
        )
    }

    public static func timedAdvancePlus(
        _ link: PakonLink,
        seconds: UInt32,
        timeoutMs: UInt32,
        stop: AtomicFlag,
        out: ScanOut
    ) throws(ScanError) {
        ScanCommand.bridgeOpen(link, timeoutMs: timeoutMs)
        let picm = [BusAddress.picMPlus.rawValue, BusAddress.picM.rawValue].first {
            ScanCommand.probePic(link, addr: $0, timeoutMs: timeoutMs) == .present
        }
        guard let m = picm else {
            out("advance: no motor PIC answered (0x44/0x24)")
            throw .noDevice
        }
        guard m == BusAddress.picMPlus.rawValue else {
            out("advance: F-135 detected. Timed advance replays F-135+ values and is not used on F-135.")
            throw .param("F-135: use code-built eject")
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
        let clock = link.clock
        for _ in 0..<seconds {
            if stop.value {
                interrupted = true
                break
            }
            clock.sleep(seconds: 1.0)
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
            throw .proto("\(errs) command errors")
        }
    }
}
