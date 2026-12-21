import Foundation
import PakonCoreBase
import PakonCoreScanner

extension ScannerManager {
    /// Ergonomic convenience initializer wired to in-memory `SettingsController` (zero MainActor disk reads).
    public convenience init(
        paths: AppPaths,
        settingsController: SettingsController,
        transport: ScannerTransport = LiveUSBTransport.fromEnvironment(),
        audioCuePlayer: AudioCuePlaying = NoopAudioCuePlayer()
    ) {
        let initial = settingsController.settings
        self.init(
            paths: paths,
            transport: transport,
            initialFilm: initial.filmKind,
            initialIr: initial.lastIce,
            audioCuePlayer: audioCuePlayer,
            audioCuesEnabledProvider: { settingsController.settings.audioCuesEnabled },
            workDirProvider: { settingsController.settings.resolvedWorkDir },
            onFirmwareLoadRecorded: { rec in
                settingsController.appendFirmwareLoad(rec)
            }
        )
    }

    /// Compatibility convenience initializer wired directly to `SettingsStore` (useful in headless tests).
    public convenience init(
        paths: AppPaths,
        settingsStore: SettingsStore,
        transport: ScannerTransport = LiveUSBTransport.fromEnvironment(),
        audioCuePlayer: AudioCuePlaying = NoopAudioCuePlayer()
    ) {
        let initial = settingsStore.loadSettings()
        self.init(
            paths: paths,
            transport: transport,
            initialFilm: initial.filmKind,
            initialIr: initial.lastIce,
            audioCuePlayer: audioCuePlayer,
            audioCuesEnabledProvider: { settingsStore.loadSettings().audioCuesEnabled },
            workDirProvider: { settingsStore.loadSettings().resolvedWorkDir },
            onFirmwareLoadRecorded: { rec in
                try? settingsStore.appendFirmwareLoad(rec)
            }
        )
    }
}
