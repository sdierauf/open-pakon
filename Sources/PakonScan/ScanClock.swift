import Foundation
import Synchronization
import PakonProto

/// Clock & sleep strategy injected through `PakonLink` so hardware delays run in real time
/// on live USB links and advance deterministically without wall-clock sleeps during replay.
public protocol ScanClock: Sendable {
    /// Monotonic time in seconds.
    func now() -> TimeInterval
    /// Sleeps for `seconds` (or advances virtual time during replay).
    func sleep(seconds: TimeInterval)
}

public extension ScanClock {
    func sleepInterruptible(
        milliseconds: UInt64,
        stop: AtomicFlag,
        stepMs: UInt64 = 50
    ) throws(ScanError) {
        if stop.value { throw .proto("stopped") }
        var remaining = milliseconds
        while remaining > 0 {
            if stop.value { throw .proto("stopped") }
            let step = min(remaining, stepMs)
            sleep(seconds: Double(step) / 1000.0)
            remaining -= step
        }
        if stop.value { throw .proto("stopped") }
    }
}

/// Real wall-clock / monotonic uptime implementation used by live scanners.
public struct SystemScanClock: ScanClock {
    public init() {}

    public func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    public func sleep(seconds: TimeInterval) {
        guard seconds > 0 else { return }
        Thread.sleep(forTimeInterval: seconds)
    }
}

/// Zero-delay deterministic clock used during wire-trace replay.
public final class ReplayScanClock: ScanClock {
    private static let maxRepresentableNs = Double(UInt64.max).nextDown
    private let elapsedNs = Mutex<UInt64>(0)

    public init() {}

    public func now() -> TimeInterval {
        Double(elapsedNs.withLock { $0 }) / 1_000_000_000.0
    }

    public func sleep(seconds: TimeInterval) {
        guard seconds.isFinite, seconds > 0 else { return }
        let scaled = (seconds * 1_000_000_000.0).rounded()
        let deltaNs: UInt64 = scaled >= Self.maxRepresentableNs
            ? UInt64.max
            : UInt64(max(0, scaled))
        elapsedNs.withLock { ns in
            let (sum, overflow) = ns.addingReportingOverflow(deltaNs)
            ns = overflow ? UInt64.max : sum
        }
    }
}
