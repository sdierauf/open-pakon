import Foundation
import CoreGraphics
import PakonImage

/// Narrow `@MainActor` store owning export options, progress, and last export artifacts.
/// Owned by `RollManager` with NO `objectWillChange` relay.
@MainActor
public final class RollExportStore: ObservableObject {
    @Published public var exportOrderName: String = ""
    @Published public var exportDestinationRootOverride: URL? = nil
    @Published public var jpegQuality: Int = 95
    @Published public var advancedFormatsExpanded: Bool = false

    @Published public internal(set) var isExporting: Bool = false
    @Published public internal(set) var exportProgressStep: String = ""
    @Published public internal(set) var exportProgressFraction: Double = 0.0
    @Published public internal(set) var exportedFrames: [FrameFiles] = []
    @Published public internal(set) var exportedOrderDir: URL?
    @Published public internal(set) var contactSheetURL: URL?
    @Published public internal(set) var contactSheetImage: CGImage?
    @Published public internal(set) var lastExportError: String?
    @Published public internal(set) var exportedRollSignature: Int?
    @Published public var destinationPreview: ExportDestinationPreview?

    private var previewTask: Task<Void, Never>?
    private var previewGen: UInt64 = 0

    public init(settings: AppSettings) {
        self.jpegQuality = settings.jpegQuality
    }

    public func clearExportError() {
        lastExportError = nil
    }

    public func resetForNewRoll(defaultOrderName: String) {
        previewGen &+= 1
        previewTask?.cancel()
        previewTask = nil
        isExporting = false
        exportProgressStep = ""
        exportProgressFraction = 0.0
        exportOrderName = defaultOrderName
        exportDestinationRootOverride = nil
        exportedFrames = []
        exportedOrderDir = nil
        contactSheetURL = nil
        contactSheetImage = nil
        lastExportError = nil
        exportedRollSignature = nil
        destinationPreview = nil
    }

    public func refreshDestinationPreviewAsync(
        baseDir: URL,
        customName: String,
        selectedFormats: Set<ExportFormat>,
        debounceSeconds: TimeInterval = 0.15,
        compute: @escaping @Sendable (URL, String, Set<ExportFormat>) -> ExportDestinationPreview
    ) {
        previewGen &+= 1
        let gen = previewGen
        previewTask?.cancel()
        previewTask = Task { @MainActor [weak self] in
            if debounceSeconds > 0 {
                try? await Task.sleep(for: .seconds(debounceSeconds))
            }
            guard !Task.isCancelled, let self, self.previewGen == gen else { return }
            let preview = await Task.detached(priority: .utility) {
                compute(baseDir, customName, selectedFormats)
            }.value
            guard !Task.isCancelled, self.previewGen == gen else { return }
            self.destinationPreview = preview
        }
    }
}
