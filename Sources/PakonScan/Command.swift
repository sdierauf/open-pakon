import Foundation
import PakonProto

public enum PicState: Equatable, Sendable {
    case present
    case absent
    case error(UInt8)
}

public struct ScanEvents: Equatable, Sendable {
    public var hostFlags: UInt8 = 0
    public var serviced: UInt32 = 0
    public var lowStatus: UInt8 = 0
}

public enum ScanCommand {
    public static let hostAddr: UInt8 = BusAddress.host.rawValue
    public static let busyPollTries = 44
    public static let replyTries = 3

    private static let psSuccess: UInt8 = 0
    private static let psNotAcked: UInt8 = 1
    private static let psBadChecksum: UInt8 = 3
    private static let psUsb6: UInt8 = 6
    private static let psSuccess8: UInt8 = 8
    private static let psBusError: UInt8 = 9

    public static let lampIgnoreMax: Double = 42.0
    public static let lampSteadyReads = 10
    public static let lampSteadySpan: Double = 0.25

    @discardableResult
    public static func cmd(_ link: PakonLink, frame f: Frame, reply: Bool, timeoutMs: UInt32) throws(ScanError) -> Frame? {
        guard f.isSafeOutbound(allowBootloaderProbe: true) else {
            if f.rawType == 0 {
                throw .param("frame type 0")
            }
            if f.count == 0 {
                throw .param("empty frame")
            }
            throw .param(String(format: "refused frame type 0x%02x to address 0x%02x", f.rawType, f.addr))
        }
        let wire = f.toData()
        let sent: Int
        do {
            sent = try link.sendCmd(wire, timeoutMs: timeoutMs)
        } catch {
            throw ScanError.normalize(error)
        }
        if sent != wire.count {
            throw .usb("sent \(sent) of \(wire.count) bytes")
        }
        guard reply else { return nil }
        let raw: Data
        do {
            raw = try link.recvCmd(maxLength: pakonPacketSize, timeoutMs: timeoutMs)
        } catch {
            throw ScanError.normalize(error)
        }
        do {
            return try Frame.parse(raw)
        } catch {
            throw .proto(error.localizedDescription)
        }
    }

    public static func cmdReply(_ link: PakonLink, frame f: Frame, timeoutMs: UInt32) throws(ScanError) -> Frame {
        try cmd(link, frame: f, reply: true, timeoutMs: timeoutMs)!
    }

    public static func drainPendingReplies(_ link: PakonLink, timeoutMs: UInt32 = 25, maxPackets: Int = 8) {
        var discarded = 0
        for _ in 0..<maxPackets {
            do {
                let raw = try link.recvCmd(maxLength: pakonPacketSize, timeoutMs: timeoutMs)
                discarded += 1
                let hex = raw.map { String(format: "%02x", $0) }.joined(separator: " ")
                ScanLogger.log(1, "drain: discarded stale reply (\(raw.count) B): \(hex)")
            } catch {
                break
            }
        }
        if discarded > 0 {
            ScanLogger.log(1, "drain: discarded \(discarded) stale reply packet(s)")
        }
    }

    public static func bridgeOpen(_ link: PakonLink, timeoutMs: UInt32) {
        let t = min(timeoutMs, 200)
        for frame in [
            try! Frame(type: .command, data: [hostAddr, 0x00, 0x85]),
            try! Frame(type: .write, data: [hostAddr, 0x01, 0x8F, 0x00]),
        ] {
            do {
                _ = try cmd(link, frame: frame, reply: true, timeoutMs: t)
            } catch .timeout {
                drainPendingReplies(link, timeoutMs: 25, maxPackets: 4)
            } catch {
            }
        }
    }

    public static func probePic(_ link: PakonLink, addr: UInt8, timeoutMs: UInt32) -> PicState {
        guard let status = try? link.send(PicProbeCommand(address: addr), timeoutMs: timeoutMs) else {
            return .error(0xFF)
        }
        switch status {
        case psSuccess: return .present
        case psNotAcked: return .absent
        case let s: return .error(s)
        }
    }

    private static func flagsError(addr: UInt8, flags: UInt8) -> Bool {
        (flags & 0x20) != 0 || (addr != hostAddr && (flags & 0x04) != 0)
    }

    private static func runOne(_ link: PakonLink, frame f: Frame, timeoutMs: UInt32) throws(ScanError) -> Frame {
        let addr = f.addr
        let clock = link.clock
        if f.rawType == PacketType.readStatus.rawValue {
            for t in 1...busyPollTries {
                let r = try cmdReply(link, frame: f, timeoutMs: timeoutMs)
                guard r.rawType == PacketType.readStatus.rawValue, r.count >= 2, r.addr == addr else {
                    throw .proto(String(format: "busy poll 0x%02x: reply %@", addr, String(describing: r)))
                }
                let flags = r.data[1]
                if flagsError(addr: addr, flags: flags) {
                    throw .status(flags)
                }
                if (flags & 0x01) == 0 {
                    return r
                }
                clock.sleep(seconds: Double(t) / 1000.0)
            }
            ScanLogger.log(0, String(format: "busy poll 0x%02x: still busy after %d tries", addr, busyPollTries))
            throw .timeout
        }

        var last: UInt8 = 0
        for t in 1...replyTries {
            let r: Frame
            do {
                r = try cmdReply(link, frame: f, timeoutMs: timeoutMs)
            } catch .timeout {
                drainPendingReplies(link)
                if t == replyTries {
                    throw .timeout
                }
                ScanLogger.log(1, String(format: "frame to 0x%02x: timeout, retry %d", addr, t))
                clock.sleep(seconds: 0.01)
                continue
            } catch .stall {
                drainPendingReplies(link)
                if t == replyTries {
                    throw .stall
                }
                ScanLogger.log(1, String(format: "frame to 0x%02x: stall, retry %d", addr, t))
                clock.sleep(seconds: 0.01)
                continue
            }
            guard r.count >= 2, r.addr == addr else {
                drainPendingReplies(link)
                throw .proto(String(format: "frame to 0x%02x: reply %@", addr, String(describing: r)))
            }
            let st = r.data[1]
            last = st
            if f.rawType == PacketType.read.rawValue {
                guard r.rawType == PacketType.read.rawValue else {
                    drainPendingReplies(link)
                    throw .proto(String(format: "read 0x%02x: reply %@", addr, String(describing: r)))
                }
                if flagsError(addr: addr, flags: st) {
                    throw .status(st)
                }
                if (st & 0x11) == 0 {
                    if f.data.count >= 2 {
                        let expectedLen = 2 + Int(f.data[1])
                        guard r.data.count == expectedLen else {
                            drainPendingReplies(link)
                            throw .proto(String(format: "read 0x%02x: expected %d bytes, got %d", addr, expectedLen, r.data.count))
                        }
                    }
                    return r
                }
            } else {
                guard r.rawType == PacketType.response.rawValue else {
                    drainPendingReplies(link)
                    throw .proto(String(format: "frame to 0x%02x: reply %@", addr, String(describing: r)))
                }
                if st == psSuccess || st == psSuccess8 {
                    return r
                }
                if st != psBadChecksum && st != psUsb6 && st != psBusError {
                    throw .status(st)
                }
            }
            ScanLogger.log(1, String(format: "frame to 0x%02x: status 0x%02x, retry %d", addr, st, t))
            if t < replyTries {
                clock.sleep(seconds: 0.005)
            }
        }
        throw .status(last)
    }

    private static func isDxRead(_ f: Frame, low: UInt8) -> Bool {
        let d = f.data
        return f.rawType == PacketType.read.rawValue && d.count >= 3 && d[0] == low && Int(d[1]) == DX.replyLen && d[2] == 0x90
    }

    private static func takeDxBlock(_ reply: Frame, roll: inout DxRoll?) {
        let d = reply.data
        if d.count >= 2 + DX.replyLen, let b = DX.parse(Array(d[2...])) {
            ScanLogger.log(2, "dx: \(b)")
            roll?.add(b)
        } else {
            ScanLogger.log(1, "dx: unparsed sensor block \(d)")
        }
    }

    public static func runSeqDx(_ link: PakonLink, seq: FrameSeq, timeoutMs: UInt32, low: UInt8, roll: inout DxRoll?) throws(ScanError) {
        do {
            try seq.checkSafe()
        } catch {
            throw .param(error.localizedDescription)
        }
        if seq.frames.contains(where: { !$0.isSafeOutbound(allowBootloaderProbe: false) }) {
            throw .param("unsafe frame in sequence")
        }
        let clock = link.clock
        for i in 0..<seq.count {
            let delay = seq.delayMs(at: i)
            if delay > 0 {
                clock.sleep(seconds: Double(delay) / 1000.0)
            }
            let f = seq.frames[i]
            do {
                let r = try runOne(link, frame: f, timeoutMs: timeoutMs)
                if low != 0 && isDxRead(f, low: low) {
                    takeDxBlock(r, roll: &roll)
                }
            } catch {
                ScanLogger.log(0, "sequence stopped at frame \(i): \(error.localizedDescription)")
                throw error
            }
        }
    }

    public static func runSeq(_ link: PakonLink, seq: FrameSeq, timeoutMs: UInt32) throws(ScanError) {
        var none: DxRoll? = nil
        try runSeqDx(link, seq: seq, timeoutMs: timeoutMs, low: 0, roll: &none)
    }

    public static func serviceEvents(_ link: PakonLink, low: UInt8, scn: UInt8, timeoutMs: UInt32, roll: inout DxRoll?) throws(ScanError) -> ScanEvents {
        var ev = ScanEvents()
        ev.hostFlags = try link.send(HostStatusCommand(), timeoutMs: timeoutMs)
        if (ev.hostFlags & PakonConstants.hostFlagOverflow) != 0 {
            ScanLogger.log(1, "event service: host reports FIFO overflow")
        }
        if (ev.hostFlags & PakonConstants.hostFlagEvent) == 0 {
            return ev
        }
        for addr in [low, scn] {
            guard let status = try link.trySend(EventReadCommand(address: addr), timeoutMs: timeoutMs) else {
                continue
            }
            var seq = FrameSeq()
            Setup.eventFollowup(&seq, addr: addr, status: status, isLow: addr == low)
            try runSeqDx(link, seq: seq, timeoutMs: timeoutMs, low: low, roll: &roll)
            ScanLogger.log(2, String(format: "event service: 0x%02x status 0x%02x acknowledged", addr, status))
            ev.serviced += 1
            if addr == low {
                ev.lowStatus |= status
            }
        }
        return ev
    }

    public static func lampTemps(_ link: PakonLink, low: UInt8, timeoutMs: UInt32) throws(ScanError) -> (Double, Double) {
        try link.send(LampTempsCommand(low: low), timeoutMs: timeoutMs)
    }

    public static func waitLampWithStop(
        _ link: PakonLink,
        low: UInt8,
        scn: UInt8,
        timeoutMs: UInt32,
        limitSeconds: TimeInterval,
        ignoreFault: Bool,
        stop: AtomicFlag,
        progress: (Double, UInt64) -> Void
    ) throws(ScanError) {
        let clock = link.clock
        let start = clock.now()
        let maxIters = max(1, UInt64(ceil(max(limitSeconds, 0.2) / 0.2)))
        var iter: UInt64 = 0
        var recent: [Double] = []
        var faultLogged = false

        while true {
            if stop.value {
                throw .proto("stopped")
            }
            var none: DxRoll? = nil
            let ev = try serviceEvents(link, low: low, scn: scn, timeoutMs: timeoutMs, roll: &none)
            if (ev.lowStatus & PakonConstants.lampStable) != 0 {
                ScanLogger.log(1, String(format: "lamp: stable (event status 0x%02x)", ev.lowStatus))
                return
            }
            // Poll lampFlags/lampTemps deterministically every 5 iterations (~1.0 s at 200 ms/iter)
            // so wire traces recorded over real USB replay identically without wall-clock drift.
            let elapsedMs = UInt64(max(0, ((clock.now() - start) * 1000.0).rounded()))
            if iter % 5 == 0 {
                let flags = try link.send(LampFlagsCommand(low: low), timeoutMs: timeoutMs)
                let temps = try? lampTemps(link, low: low, timeoutMs: timeoutMs)
                if let (lamp, board) = temps {
                    ScanLogger.log(1, String(format: "lamp: %.2f degC, board %.2f degC, flags 0x%02x", lamp, board, flags))
                    progress(lamp, elapsedMs)
                }
                if (flags & PakonConstants.lampFault) != 0 {
                    let cold = temps.map { $0.0 < lampIgnoreMax } ?? false
                    if !(ignoreFault && cold) {
                        ScanLogger.log(0, String(format: "lamp: fault (flags 0x%02x)", flags))
                        throw .lamp(flags)
                    }
                    if !faultLogged {
                        faultLogged = true
                        ScanLogger.log(0, String(format: "lamp: fault (flags 0x%02x) ignored; waiting for a steady temperature", flags))
                    }
                } else if (flags & PakonConstants.lampStable) != 0 {
                    ScanLogger.log(1, String(format: "lamp: stable (flags 0x%02x)", flags))
                    return
                }
                if ignoreFault, let (lamp, _) = temps {
                    if lamp >= lampIgnoreMax {
                        ScanLogger.log(0, String(format: "lamp: %.1f degC is too hot to go on", lamp))
                        throw .lamp(flags)
                    }
                    recent.append(lamp)
                    if recent.count > lampSteadyReads {
                        recent.removeFirst()
                    }
                    if recent.count >= lampSteadyReads, let lo = recent.min(), let hi = recent.max(), hi - lo <= lampSteadySpan {
                        ScanLogger.log(0, String(format: "lamp: steady at %.1f degC; going on without the lamp check", lamp))
                        return
                    }
                }
            }
            iter += 1
            if iter >= maxIters {
                if ignoreFault {
                    ScanLogger.log(0, "lamp: time limit; going on without the lamp check")
                    return
                }
                throw .lamp(nil)
            }
            try clock.sleepInterruptible(milliseconds: 200, stop: stop, stepMs: 50)
        }
    }
}
