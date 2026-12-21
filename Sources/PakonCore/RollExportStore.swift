import Foundation
import CoreGraphics
import PakonImage

/// Narrow `@MainActor` store owning export options, progress, and last export artifacts.
/// Owned by `RollManager` with NO `objectWillChange` relay.
@MainActor
public final class RollExportStore: ObservableObject {
    @Published public var exportOrderName: String = ""
    @Published public var jpegQuality: Int = 95
    @Published public var rawBorders: Bool = false
    @Published public var advancedFormatsExpanded: Bool = false

    @Published public internal(set) var isExporting: Bool = false
    @Published public internal(set) var exportProgressStep: String = ""
    @Published public internal(set) var exportProgressFraction: Double = 0.0
    @Published public internal(set) var exportedFrames: [FrameFiles] = []
    @Published public internal(set) var exportedOrderDir: URL?
    @Published public internal(set) var contactSheetURL: URL?
    @Published public internal(set) var contactSheetImage: CGImage?

    public init(settings: AppSettings) {
        self.rawBorders = settings.rawBorders
        self.jpegQuality = settings.jpegQuality
    }

    public func resetForNewRoll(defaultOrderName: String) {
        exportOrderName = defaultOrderName
        exportedFrames = []
        exportedOrderDir = nil
        contactSheetURL = nil
        contactSheetImage = nil
    }
}
