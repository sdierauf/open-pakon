import Foundation
#if canImport(OSLog)
import OSLog
#endif
import PakonImage
import PakonSidecar

public struct WorkDirSnapshot: Sendable {
    public let workDirExists: Bool
    public let recentRaws: [RecentFileItem]
    public let recentOrders: [RecentFileItem]
    public let calCacheBytes: Int64

    public init(
        workDirExists: Bool,
        recentRaws: [RecentFileItem],
        recentOrders: [RecentFileItem],
        calCacheBytes: Int64
    ) {
        self.workDirExists = workDirExists
        self.recentRaws = recentRaws
        self.recentOrders = recentOrders
        self.calCacheBytes = calCacheBytes
    }
}

/// Pure filesystem scanner for work/export directories and calibration cache.
/// Reads `.raw.json` sidecars through `SidecarStore.readSnapshot(for:)` so directory
/// scans never race against concurrent `Sidecar.consolidate` or debounced edits writes.
public enum WorkDirIndexStore {
    #if canImport(OSLog)
    @available(macOS 12.0, *)
    private static let signposter = OSSignposter(subsystem: "com.openpakon.app", category: "workdir")
    #endif

    private static let planarRawExts: Set<String> = [
        "raw", "tif", "tiff", "dng", "nef", "nrw", "arw", "srf", "sr2",
        "cr2", "cr3", "crw", "raf", "orf", "rw2", "pef", "srw", "3fr",
        "iiq", "erf", "kdc", "mef", "mos"
    ]

    private static func partitionSubdirRawFiles(in dir: URL) -> (planar: [URL], nonPlanarRaws: [URL]) {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], [])
        }
        var planar: [URL] = []
        var nonPlanarRaws: [URL] = []
        for u in items {
            let isFile = (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile else { continue }
            let ext = u.pathExtension.lowercased()
            guard planarRawExts.contains(ext) else { continue }
            let stemUpper = u.deletingPathExtension().lastPathComponent.uppercased()
            guard !stemUpper.hasSuffix("_IR") else { continue }
            if PlanarFolder.isPlanar(u) {
                planar.append(u)
            } else if ext == "raw" {
                nonPlanarRaws.append(u)
            }
        }
        planar.sort { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
        nonPlanarRaws.sort { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
        return (planar, nonPlanarRaws)
    }

    public static func directNonPlanarRawFiles(in dir: URL) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items.filter { u in
            let isFile = (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile, u.pathExtension.lowercased() == "raw" else { return false }
            let stemUpper = u.deletingPathExtension().lastPathComponent.uppercased()
            guard !stemUpper.hasSuffix("_IR") else { return false }
            return !PlanarFolder.isPlanar(u)
        }.sorted {
            $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased()
        }
    }

    public static func inspectExportOrder(_ url: URL) -> ExportOrderInfo? {
        guard !url.lastPathComponent.hasPrefix(".") else { return nil }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        let csURL = url.appendingPathComponent("contact_sheet.jpg")
        var csIsDir: ObjCBool = false
        let hasContactSheet = fm.fileExists(atPath: csURL.path, isDirectory: &csIsDir) && !csIsDir.boolValue

        var presentSubdirs: [(name: String, url: URL)] = []
        for sub in WorkDirPaths.exportFormatSubdirs {
            let subURL = url.appendingPathComponent(sub)
            var subIsDir: ObjCBool = false
            if fm.fileExists(atPath: subURL.path, isDirectory: &subIsDir), subIsDir.boolValue {
                presentSubdirs.append((sub, subURL))
            }
        }

        guard hasContactSheet || !presentSubdirs.isEmpty else { return nil }

        let frameCount: Int? = presentSubdirs.first.flatMap { _, dirURL in
            guard let contents = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                return nil
            }
            return contents.reduce(into: 0) { count, item in
                let isRegular = (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                if isRegular { count += 1 }
            }
        }

        return ExportOrderInfo(
            contactSheetURL: hasContactSheet ? csURL : nil,
            frameCount: frameCount,
            formats: presentSubdirs.map(\.name)
        )
    }

    public static func isExportOrderDirectory(_ url: URL) -> Bool {
        inspectExportOrder(url) != nil
    }

    private static func formatFilmBadge(_ rawFilm: String?) -> String? {
        guard let raw = rawFilm?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        switch raw.lowercased() {
        case "c41": return "C-41"
        case "bw", "bwc41": return "B&W"
        case "slide": return "Slide"
        default: return raw.uppercased()
        }
    }

    static func dxCode(from snap: SidecarSnapshot) -> (Int32, Int32)? {
        guard let dict = snap.dict(for: .dx) else { return nil }
        func intVal(_ k: String) -> Int32? {
            if let n = dict[k] as? NSNumber { return n.int32Value }
            if let s = dict[k] as? String, let v = Int32(s) { return v }
            return nil
        }
        guard let p = intVal("product"), let g = intVal("generation") else { return nil }
        return (p, g)
    }

    static func inspectRawSidecar(
        _ url: URL,
        prodTable: ProdTable,
        sidecarStore: SidecarStore
    ) -> (filmBadge: String?, subtitle: String?, frameCount: Int?) {
        let snap = sidecarStore.readSnapshot(for: url)
        let rawFilm = snap.string(for: .film)
            ?? (snap.dict(for: .flat)?["film"] as? String)
        let filmBadge = formatFilmBadge(rawFilm)

        let editsOverride = (snap.dict(for: .edits)?["dxFilmOverride"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle: String? = {
            if let editsOverride, !editsOverride.isEmpty {
                return editsOverride
            }
            guard let (prod, gen) = dxCode(from: snap) else { return nil }
            return prodTable.lookup(product: prod, generation: gen)?.name
        }()

        let cropsDict = snap.dict(for: .crops)
        let frameCount: Int? = {
            if let boxes = cropsDict?["boxes"] as? [[Any]], !boxes.isEmpty {
                return boxes.count
            }
            if let centres = cropsDict?["centres"] as? [Any], !centres.isEmpty {
                return centres.count
            }
            return nil
        }()

        return (filmBadge, subtitle, frameCount)
    }

    public static func scan(
        workDir: URL,
        exportDir: URL,
        calCacheDir: URL,
        eepromDir: URL,
        resourceRoot: URL,
        sidecarStore: SidecarStore
    ) -> WorkDirSnapshot {
        #if canImport(OSLog)
        let signpostState: OSSignpostIntervalState?
        if #available(macOS 12.0, *) {
            signpostState = signposter.beginInterval("WorkDirScan")
        } else {
            signpostState = nil
        }
        defer {
            if #available(macOS 12.0, *), let signpostState {
                signposter.endInterval("WorkDirScan", signpostState)
            }
        }
        #endif
        let fm = FileManager.default
        var isWorkDir: ObjCBool = false
        let workDirExists = fm.fileExists(atPath: workDir.path, isDirectory: &isWorkDir) && isWorkDir.boolValue
        let prodTable = ProdTable.read(url: ProdTable.path(repoRoot: resourceRoot))
        var raws: [RecentFileItem] = []
        var orders: [RecentFileItem] = []
        var seenOrderPaths: Set<String> = []
        var rollContainerDirs: Set<String> = []
        var attachedOrders: [String: (url: URL, info: ExportOrderInfo)] = [:]

        if workDirExists,
           let items = try? fm.contentsOfDirectory(
               at: workDir,
               includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
               options: [.skipsHiddenFiles]
           ) {
            for u in items {
                let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
                let isDir = rv?.isDirectory ?? false
                let mod = rv?.contentModificationDate ?? .distantPast
                let sz = Int64(rv?.fileSize ?? 0)
                if !isDir && (rv?.isRegularFile ?? false) && u.pathExtension.lowercased() == "raw" {
                    let stemUpper = u.deletingPathExtension().lastPathComponent.uppercased()
                    guard !stemUpper.hasSuffix("_IR"), !PlanarFolder.isPlanar(u) else { continue }
                    let meta = inspectRawSidecar(u, prodTable: prodTable, sidecarStore: sidecarStore)
                    raws.append(RecentFileItem(
                        id: u.path,
                        url: u,
                        name: u.lastPathComponent,
                        modified: mod,
                        sizeBytes: sz,
                        isPlanarFolder: false,
                        subtitle: meta.subtitle,
                        filmBadge: meta.filmBadge,
                        frameCount: meta.frameCount
                    ))
                } else if isDir, !WorkDirPaths.isSkippableWorkSubdir(u) {
                    let containerKey = u.resolvingSymlinksInPath().standardizedFileURL.path
                    let (planarFiles, nestedRaws) = partitionSubdirRawFiles(in: u)
                    if !planarFiles.isEmpty {
                        rollContainerDirs.insert(containerKey)
                        let orderInfo = inspectExportOrder(u)
                        if let orderInfo {
                            attachedOrders[containerKey] = (u, orderInfo)
                        }
                        raws.append(RecentFileItem(
                            id: u.path,
                            url: u,
                            name: u.lastPathComponent,
                            modified: mod,
                            sizeBytes: sz,
                            isPlanarFolder: true,
                            filmBadge: "Planar",
                            frameCount: planarFiles.count,
                            contactSheetURL: orderInfo?.contactSheetURL,
                            containerURL: u,
                            exportedFormats: orderInfo?.formats ?? [],
                            exportedOrderURL: orderInfo != nil ? u : nil,
                            exportedFrameCount: orderInfo?.frameCount
                        ))
                        continue
                    }

                    guard !nestedRaws.isEmpty else { continue }
                    rollContainerDirs.insert(containerKey)
                    let orderInfo = inspectExportOrder(u)
                    if let orderInfo {
                        attachedOrders[containerKey] = (u, orderInfo)
                    }
                    let isSingle = nestedRaws.count == 1
                    for f in nestedRaws {
                        let frv = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                        let fMod = frv?.contentModificationDate ?? .distantPast
                        let fSz = Int64(frv?.fileSize ?? 0)
                        let meta = inspectRawSidecar(f, prodTable: prodTable, sidecarStore: sidecarStore)
                        let displayName = isSingle
                            ? u.lastPathComponent
                            : "\(u.lastPathComponent) / \(f.lastPathComponent)"
                        let subtitle: String? = isSingle
                            ? (meta.subtitle.map { "\(f.lastPathComponent) · \($0)" } ?? f.lastPathComponent)
                            : meta.subtitle
                        raws.append(RecentFileItem(
                            id: f.path,
                            url: f,
                            name: displayName,
                            modified: fMod,
                            sizeBytes: fSz,
                            isPlanarFolder: false,
                            subtitle: subtitle,
                            filmBadge: meta.filmBadge,
                            frameCount: meta.frameCount,
                            contactSheetURL: orderInfo?.contactSheetURL,
                            containerURL: u,
                            exportedFormats: orderInfo?.formats ?? [],
                            exportedOrderURL: orderInfo != nil ? u : nil,
                            exportedFrameCount: orderInfo?.frameCount
                        ))
                    }
                }
            }
        }

        if let items = try? fm.contentsOfDirectory(
            at: exportDir,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for u in items {
                let name = u.lastPathComponent
                guard !name.hasPrefix("."), name.lowercased() != "calcache", u.pathExtension.lowercased() != "app" else { continue }
                let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
                let isDir = rv?.isDirectory ?? false
                guard isDir, let orderInfo = inspectExportOrder(u) else { continue }
                let key = u.resolvingSymlinksInPath().standardizedFileURL.path
                if rollContainerDirs.contains(key) {
                    if attachedOrders[key] == nil {
                        attachedOrders[key] = (u, orderInfo)
                        for idx in raws.indices where raws[idx].containerURL?.resolvingSymlinksInPath().standardizedFileURL.path == key {
                            raws[idx].exportedFormats = orderInfo.formats
                            raws[idx].exportedOrderURL = u
                            raws[idx].contactSheetURL = orderInfo.contactSheetURL
                            raws[idx].exportedFrameCount = orderInfo.frameCount
                        }
                    }
                    continue
                }
                guard seenOrderPaths.insert(key).inserted else { continue }
                let mod = rv?.contentModificationDate ?? .distantPast
                let sz = Int64(rv?.fileSize ?? 0)
                let subtitle = orderInfo.formats.isEmpty
                    ? nil
                    : orderInfo.formats.map { $0.uppercased().replacingOccurrences(of: "_", with: " ") }.joined(separator: " · ")
                orders.append(RecentFileItem(
                    id: u.path,
                    url: u,
                    name: name,
                    modified: mod,
                    sizeBytes: sz,
                    isPlanarFolder: false,
                    subtitle: subtitle,
                    frameCount: orderInfo.frameCount,
                    contactSheetURL: orderInfo.contactSheetURL,
                    containerURL: u,
                    exportedFormats: orderInfo.formats,
                    exportedOrderURL: u,
                    exportedFrameCount: orderInfo.frameCount
                ))
            }
        }

        var cacheSz: Int64 = 0
        if let calItems = try? fm.contentsOfDirectory(at: calCacheDir, includingPropertiesForKeys: [.fileSizeKey]) {
            for u in calItems {
                let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                cacheSz += Int64(sz)
            }
        }
        for dir in RollEnv.archives(in: eepromDir) {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
                for u in items where u.lastPathComponent.hasPrefix("calibration-") && u.pathExtension == "bin" {
                    let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    cacheSz += Int64(sz)
                }
            }
        }
        return WorkDirSnapshot(
            workDirExists: workDirExists,
            recentRaws: raws.sorted { $0.modified > $1.modified },
            recentOrders: orders.sorted { $0.modified > $1.modified },
            calCacheBytes: cacheSz
        )
    }

    public static func removeCalCacheFiles(calCacheDir: URL, eepromDir: URL) -> Int {
        let fm = FileManager.default
        var removed = 0
        if let items = try? fm.contentsOfDirectory(at: calCacheDir, includingPropertiesForKeys: nil) {
            for u in items {
                if (try? fm.removeItem(at: u)) != nil { removed += 1 }
            }
        }
        for dir in RollEnv.archives(in: eepromDir) {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for u in items where u.lastPathComponent.hasPrefix("calibration-") && u.pathExtension == "bin" {
                    if (try? fm.removeItem(at: u)) != nil { removed += 1 }
                }
            }
        }
        return removed
    }
}
