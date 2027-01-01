import Foundation
import PakonCoreBase
import PakonProto
@preconcurrency import PakonImage

/// Discriminated union representing the active roll backing a `RollManager` session.
/// Replaces parallel `(openedURL: URL?, isPlanarRoll: Bool)` flags with a single
/// value-type source of truth for sidecar eligibility, naming, and roll assembly.
public enum RollSource: Equatable, Hashable, Sendable {
    case rawFile(URL)
    case planarFolder(URL)

    public var url: URL {
        switch self {
        case .rawFile(let url), .planarFolder(let url):
            return url
        }
    }

    public var isPlanar: Bool {
        switch self {
        case .rawFile:
            return false
        case .planarFolder:
            return true
        }
    }

    public var supportsSidecar: Bool {
        !isPlanar
    }

    /// Returns the raw file URL when this source supports `.raw.json` sidecar persistence,
    /// or `nil` for pre-cropped planar folders.
    public var sidecarRawURL: URL? {
        switch self {
        case .rawFile(let url):
            return url
        case .planarFolder:
            return nil
        }
    }

    /// Resolves the canonical directory holding this roll's source files.
    public var rollDirectory: URL {
        switch self {
        case .rawFile(let url):
            return url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        case .planarFolder(let url):
            return url.resolvingSymlinksInPath().standardizedFileURL
        }
    }

    /// Returns the nested roll folder directly inside `workDir`, if this roll lives in one.
    public func containerFolder(in workDir: URL) -> URL? {
        switch self {
        case .rawFile(let url):
            return WorkDirPaths.nestedRollFolder(for: url, in: workDir)
        case .planarFolder(let url):
            return WorkDirPaths.nestedRollFolder(for: url.appendingPathComponent("placeholder.raw"), in: workDir)
        }
    }

    /// Human-readable roll name for top-bar badges and titles relative to `workDir`.
    public func displayName(in workDir: URL) -> String {
        switch self {
        case .planarFolder(let url):
            return url.lastPathComponent
        case .rawFile(let url):
            if let folder = WorkDirPaths.nestedRollFolder(for: url, in: workDir) {
                return folder.lastPathComponent
            }
            return url.lastPathComponent
        }
    }

    /// Computes the validated default export order slug for this roll source.
    public func defaultOrderSlug(workDir: URL? = nil) -> String {
        let rawName: String
        switch self {
        case .planarFolder(let url):
            rawName = url.lastPathComponent
        case .rawFile(let url):
            if let workDir, let folder = WorkDirPaths.nestedRollFolder(for: url, in: workDir) {
                rawName = folder.lastPathComponent
            } else {
                rawName = url.deletingPathExtension().lastPathComponent
            }
        }
        let slug = RollManager.sanitizeOrderSlug(rawName)
        guard !slug.isEmpty, (try? OrderManager.validateCustomName(slug)) != nil else {
            return ""
        }
        return slug
    }

    /// Runs the appropriate roll prescan/assembly pipeline for this source kind.
    public func assembleRoll(
        env: RollEnv,
        film: FilmKind,
        format: FrameFormat,
        cancel: AtomicFlag,
        progress: @escaping @Sendable (String, Double) -> Void
    ) throws -> RollMeta {
        switch self {
        case .planarFolder(let dir):
            return try PlanarFolder.assemblePlanarRoll(
                env: env,
                dir: dir,
                film: film,
                cancel: cancel,
                progress: progress
            )
        case .rawFile(let rawURL):
            return try RollEngine.prescan(
                env: env,
                rawURL: rawURL,
                film: film,
                format: format,
                cancel: cancel,
                progress: progress
            )
        }
    }
}

/// Groups the 6 transient background-work generation counters owned by `RollManager`
/// so session resets, preview rebuilds, and adjust-stage cancellations cannot forget a counter.
public struct RollCancellationTokens: Sendable {
    public let preview = AutoGradeGenCounter()
    public let previewDiscard = AutoGradeGenCounter()
    public let original = AutoGradeGenCounter()
    public let visuals = AutoGradeGenCounter()
    public let loupe = AutoGradeGenCounter()
    public let eyedropper = AutoGradeGenCounter()

    public init() {}

    /// Bumps `preview` and `previewDiscard` (and optionally `original`) to supersede
    /// and discard in-flight preview tile renders.
    public func invalidatePreviews(includeOriginal: Bool = true) {
        _ = preview.next()
        _ = previewDiscard.next()
        if includeOriginal {
            _ = original.next()
        }
    }

    /// Bumps `visuals`, `loupe`, and `eyedropper` to cancel in-flight Adjust-stage overlays and samplers.
    public func invalidateVisuals() {
        _ = visuals.next()
        _ = loupe.next()
        _ = eyedropper.next()
    }

    /// Bumps all 6 transient generation counters across previews and Adjust-stage visuals.
    public func invalidateAll() {
        invalidatePreviews(includeOriginal: true)
        invalidateVisuals()
    }
}
