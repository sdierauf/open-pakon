import Foundation
import CoreGraphics
import Observation
import Synchronization
import PakonImage

/// Narrow `@MainActor` `@Observable` store owning export options, progress, and last export artifacts.
/// Owned by `RollManager`.
@MainActor
@Observable
public final class RollExportStore {
    public var exportOrderName: String = ""
    public var exportDestinationRootOverride: URL? = nil
    public var jpegQuality: Int = 95
    public var advancedFormatsExpanded: Bool = false

    public internal(set) var isExporting: Bool = false
    public internal(set) var exportProgressStep: String = ""
    public internal(set) var exportProgressFraction: Double = 0.0
    public internal(set) var exportedFrames: [FrameFiles] = []
    public internal(set) var exportedOrderDir: URL?
    public internal(set) var contactSheetURL: URL?
    public internal(set) var contactSheetImage: CGImage?
    public internal(set) var lastExportError: String?
    public internal(set) var exportedRollSignature: Int?
    public var destinationPreview: ExportDestinationPreview?

    private let previewTask = Mutex<Task<Void, Never>?>(nil)
    @ObservationIgnored private var previewGen: UInt64 = 0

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
