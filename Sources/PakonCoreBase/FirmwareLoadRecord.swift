import Foundation

/// Thread-safe firmware load record persisted in `firmware-loads.json` (pure Foundation).
public struct FirmwareLoadRecord: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var scannerModel: String?
    public var serial: UInt32?
    public var source: String
    public var kind: String // "hex" or "pakfw"
    public var sha256: String

    public init(timestamp: Date = Date(), scannerModel: String? = nil, serial: UInt32? = nil, source: String, kind: String, sha256: String) {
        self.timestamp = timestamp
        self.scannerModel = scannerModel
        self.serial = serial
        self.source = source
        self.kind = kind
        self.sha256 = sha256
    }
}
