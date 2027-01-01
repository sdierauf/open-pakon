import Foundation
import CoreGraphics
import Synchronization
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

    private let previewTask = Mutex<Task<Void, Never>?>(nil)
    private var previewGen: UInt64 = 0

    public init(settings: AppSettings) {
        self.jpegQuality = settings.jpegQuality
    }

    deinit {
        previewTask.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    public func clearExportError() {
        lastExportError = nil
    }

    public func cancelDestinationPreviewRefresh() {
        previewGen &+= 1
        previewTask.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    public func resetForNewRoll(defaultOrderName: String) {
        cancelDestinationPreviewRefresh()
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
        let newTask = Task { @MainActor [weak self] in
            if debounceSeconds > 0 {
                try? await Task.sleep(for: .seconds(max(0, debounceSeconds)))
            }
            guard !Task.isCancelled, let self, self.previewGen == gen else { return }
            let preview = await Task.detached(priority: .utility) {
                compute(baseDir, customName, selectedFormats)
            }.value
            guard !Task.isCancelled, self.previewGen == gen else { return }
            self.destinationPreview = preview
            self.previewTask.withLock { $0 = nil }
        }
        previewTask.withLock { task in
            task?.cancel()
            task = newTask
        }
    }
}
