import Foundation
import Combine
import PakonCoreBase

/// Single source of truth for global persistent application defaults.
/// Per-roll sidecar overrides (active roll's film/format/engine/colourLock/blackPoint/useICE/DX overrides)
/// live strictly on RollManager / RollSessionStore / GradeEditStore and NEVER mutate this controller.
@MainActor
public final class SettingsController: ObservableObject {
    public let store: SettingsStore
    @Published public private(set) var settings: AppSettings
    @Published public private(set) var activeTheme: AppTheme

    public var onSettingsSaved: ((AppSettings) -> Void)?

    public init(store: SettingsStore) {
        self.store = store
        let loaded = store.loadSettings()
        self.settings = loaded
        self.activeTheme = loaded.appTheme
    }

    /// Replaces the entire settings snapshot and optionally persists to disk.
    public func replace(_ next: AppSettings, persist: Bool = true) {
        settings = next
        if activeTheme != next.appTheme {
            activeTheme = next.appTheme
        }
        if persist {
            persistCurrent()
        }
    }

    /// Atomically mutates one or more global settings fields and optionally persists to disk.
    public func update(persist: Bool = true, _ mutate: (inout AppSettings) -> Void) {
        var next = settings
        mutate(&next)
        replace(next, persist: persist)
    }

    /// Persists the current in-memory settings snapshot to disk.
    public func persistCurrent() {
        do {
            try store.saveSettings(settings)
        } catch {
            AppLogger.shared.error("failed to save settings: \(error.localizedDescription)", category: "app")
        }
        onSettingsSaved?(settings)
    }

    /// Thread-safe append of a firmware load record directly through `SettingsStore`.
    nonisolated public func appendFirmwareLoad(_ record: FirmwareLoadRecord) {
        try? store.appendFirmwareLoad(record)
    }
}
