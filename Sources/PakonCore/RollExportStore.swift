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
    @Published public var rawBorders: Bool = false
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

    private let previewQueue = DispatchQueue(label: "pakon.export.dest-preview", qos: .utility)
    private var previewDebounceItem: DispatchWorkItem?
    private var previewGen: UInt64 = 0

    public init(settings: AppSettings) {
        self.rawBorders = settings.rawBorders
        self.jpegQuality = settings.jpegQuality
    }

    public func clearExportError() {
        lastExportError = nil
    }

    public func resetForNewRoll(defaultOrderName: String) {
        previewGen &+= 1
        previewDebounceItem?.cancel()
        previewDebounceItem = nil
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
        previewDebounceItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            let preview = compute(baseDir, customName, selectedFormats)
            Task { @MainActor [weak self] in
                guard let self, self.previewGen == gen else { return }
                self.destinationPreview = preview
            }
        }
        previewDebounceItem = item
        if debounceSeconds > 0 {
            previewQueue.asyncAfter(deadline: .now() + debounceSeconds, execute: item)
        } else {
            previewQueue.async(execute: item)
        }
    }
}
