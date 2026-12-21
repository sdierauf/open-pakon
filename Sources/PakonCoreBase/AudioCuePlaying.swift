import Foundation

/// Protocol for optional audible scanner cues so `PakonCoreScanner` stays free of `AppKit`.
public protocol AudioCuePlaying: Sendable {
    func playCue(named name: String)
}

public struct NoopAudioCuePlayer: AudioCuePlaying {
    public init() {}
    public func playCue(named name: String) {}
}
