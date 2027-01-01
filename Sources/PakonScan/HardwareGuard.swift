import Foundation

/// Stack-allocated noncopyable RAII guard that runs its cleanup action on scope exit
/// unless explicitly finished or disarmed.
public struct HardwareGuard: ~Copyable {
    private let cleanup: () throws(ScanError) -> Void
    private var armed = true

    public init(cleanup: @escaping () throws(ScanError) -> Void) {
        self.cleanup = cleanup
    }

    public consuming func finish() throws(ScanError) {
        guard armed else { return }
        armed = false
        try cleanup()
    }

    public consuming func disarm() {
        armed = false
    }

    deinit {
        if armed {
            try? cleanup()
        }
    }
}
