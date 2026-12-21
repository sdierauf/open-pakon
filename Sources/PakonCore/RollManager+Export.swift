import Foundation
import CoreGraphics
import ImageIO
import Combine
import PakonProto
@preconcurrency import PakonImage
import PakonImageVision
import PakonImageLabDirector
import PakonScan
import PakonSidecar


@MainActor
extension RollManager {
    public func previewExportDestination(
        baseDir: URL,
        customName: String,
        selectedFormats: Set<ExportFormat> = Set(ExportFormat.allCases)
    ) -> ExportDestinationPreview {
        Self.computeExportDestinationPreview(baseDir: baseDir, customName: customName, selectedFormats: selectedFormats)
    }

    nonisolated public static func computeExportDestinationPreview(
        baseDir: URL,
        customName: String,
        selectedFormats: Set<ExportFormat> = Set(ExportFormat.allCases)
    ) -> ExportDestinationPreview {
        let fm = FileManager.default
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let seq = OrderManager.nextSequentialOrderURL(in: baseDir, fileManager: fm)
            return ExportDestinationPreview(
                directory: seq,
                directoryExists: false,
                existingFormats: [],
                overwrittenFormats: [],
                label: "New folder: \(seq.lastPathComponent)"
            )
        }
        let baseName: String
        if let valid = try? OrderManager.validateCustomName(trimmed) {
            baseName = valid
        } else {
            let fallback = Self.sanitizeOrderSlug(trimmed)
            baseName = fallback.isEmpty
                ? OrderManager.nextSequentialOrderURL(in: baseDir, fileManager: fm).lastPathComponent
                : fallback
        }
        let direct = baseDir.appendingPathComponent(baseName)
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: direct.path, isDirectory: &isDir)
        if !exists {
            return ExportDestinationPreview(
                directory: direct,
                directoryExists: false,
                existingFormats: [],
                overwrittenFormats: [],
                label: "New folder: \(direct.lastPathComponent)"
            )
        }
        let existing = isDir.boolValue ? OrderManager.existingExportFormats(in: direct, fileManager: fm) : []
        let overwritten = existing.intersection(selectedFormats)
        let label: String
        if !overwritten.isEmpty {
            label = "Existing \(OrderManager.formatListDescription(overwritten)) in \(direct.lastPathComponent) will be overwritten."
        } else if !existing.isEmpty {
            label = "\(direct.lastPathComponent) already contains \(OrderManager.formatListDescription(existing)) — new exports will be added alongside them."
        } else {
            label = "Exporting into existing folder: \(direct.lastPathComponent)"
        }
        return ExportDestinationPreview(
            directory: direct,
            directoryExists: true,
            existingFormats: existing,
            overwrittenFormats: overwritten,
            label: label
        )
    }


    func makeFrameCrop(at index: Int) -> FrameCrop {
        let b = boxes[index]
        let edit = index < frameEdits.count ? frameEdits[index] : FrameEdit()
        return FrameCrop(r0: b.r0, c0: b.c0, r1: b.r1, c1: b.c1, orient: edit.orient, adj: edit.adjust.cleaned)
    }

    public func makeFrameCrops(forAll: Bool = false) -> [FrameCrop] {
        var out: [FrameCrop] = []
        out.reserveCapacity(boxes.count)
        for (i, b) in boxes.enumerated() {
            let edit = i < frameEdits.count ? frameEdits[i] : FrameEdit()
            if !forAll && edit.skip { continue }
            out.append(FrameCrop(r0: b.r0, c0: b.c0, r1: b.r1, c1: b.c1, orient: edit.orient, adj: edit.adjust.cleaned))
        }
        return out
    }

    func parsedDxOverride(meta m: RollMeta) -> FilmInfo? {
        let trimmedName = dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIso = dxIsoOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let isoVal = UInt32(trimmedIso)
        if !trimmedName.isEmpty {
            return FilmInfo(
                name: trimmedName,
                iso: isoVal ?? m.dx?.iso ?? 0,
                product: m.dx?.product ?? 0,
                generation: m.dx?.generation ?? 0
            )
        }
        if let isoVal {
            return FilmInfo(
                name: m.dx?.name,
                iso: isoVal,
                product: m.dx?.product ?? 0,
                generation: m.dx?.generation ?? 0
            )
        }
        return nil
    }

    func buildContactSheetHeader(outDir: URL, meta m: RollMeta, dxOverride: FilmInfo?, frameCount: Int) -> ContactSheetHeader {
        let filmLine: String = {
            if let name = dxOverride?.name, !name.isEmpty {
                return dxOverride!.iso > 0 ? "\(name) (\(dxOverride!.iso))" : name
            }
            if let dx = m.dx, let name = dx.name, !name.isEmpty {
                return dx.iso > 0 ? "\(name) (\(dx.iso))" : name
            }
            switch film {
            case .c41: return "C-41"
            case .bw, .bwc41: return "B&W"
            case .slide: return "Slide"
            }
        }()
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return ContactSheetHeader(
            orderName: outDir.lastPathComponent,
            filmLine: filmLine,
            frameCount: frameCount,
            dateString: df.string(from: Date())
        )
    }

    public func cancelExport() {
        exportCancelFlag?.value = true
        if export.isExporting {
            export.exportProgressStep = "Cancelling..."
        }
    }

    public func runExport(
        requestedOrderName: String?,
        formats: Set<ExportFormat>,
        destinationRoot: URL? = nil,
        overwriteExisting: Bool = true
    ) {
        guard let m = meta, !export.isExporting, !isBusy else { return }
        flushPendingSidecarSave()
        let sessionGen = rollSessionGen
        export.clearExportError()
        let outDir: URL
        do {
            let destRoot = destinationRoot ?? settingsController.settings.resolvedExportDir
            outDir = try OrderManager.resolveOrderDirectory(
                in: destRoot,
                requestedName: requestedOrderName,
                overwriteExisting: overwriteExisting
            )
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            if overwriteExisting {
                OrderManager.cleanupStaleFrames(in: outDir, formats: formats)
            }
        } catch {
            export.lastExportError = error.localizedDescription
            return
        }

        let cancelFlag = AtomicFlag(false)
        exportCancelFlag = cancelFlag
        let tempDir = paths.tempDir
        export.isExporting = true
        export.exportProgressStep = "Exporting..."
        export.exportProgressFraction = 0.0
        export.contactSheetImage = nil
        let crops = makeFrameCrops(forAll: false)
        let env = buildEnv()
        let t0 = Date()
        let dxOverride = parsedDxOverride(meta: m)
        let exportSig = currentExportSignature()
        let header = buildContactSheetHeader(outDir: outDir, meta: m, dxOverride: dxOverride, frameCount: crops.count)
        let quality = min(max(export.jpegQuality, 1), 100)
        let matchedPreviewer = activePreviewerIfMatching
        let fmtNames = formats.map(\.rawValue).sorted().joined(separator: ",")
        AppLogger.shared.info("export start outDir=\(outDir.path) frames=\(crops.count) formats=[\(fmtNames)] quality=\(quality)", category: "image")
        let req = ExportRequest(
            ribbonURL: m.ribbon,
            irRibbonURL: m.irRibbon,
            irNoiseURL: m.irNoise,
            outDir: outDir,
            film: film,
            engine: engine,
            frames: crops,
            dmin: m.dmin,
            formats: formats,
            useICE: useICE && m.ir,
            blackPoint: blackPoint,
            rawBorders: export.rawBorders,
            lockRollColour: colourLock,
            rawURL: openedURL,
            baseK: m.baseK,
            jpegQuality: quality,
            dxFilmOverride: dxOverride,
            contactHeader: header
        )

        let scStore = sidecarStore
        rollJobQueue.async { [weak self] in
            scStore.drain()
            AppPaths.clearTempDir(tempDir, full: false)
            do {
                let files = try RollEngine.exportFrames(
                    env: env,
                    req: req,
                    previewer: matchedPreviewer as? RollPreviewer,
                    cancel: cancelFlag
                ) { step, frac in
                    Task { @MainActor [weak self] in
                        guard let self, self.rollSessionGen == sessionGen else { return }
                        self.export.exportProgressStep = step
                        self.export.exportProgressFraction = frac
                    }
                }
                let cs = formats.contains(.contact) ? outDir.appendingPathComponent("contact_sheet.jpg") : nil
                let csCG = cs.flatMap { Self.loadCGImageUncached(from: $0) }
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(String(format: "export finished in %.2fs frames=%d dir=%@", dt, files.count, outDir.lastPathComponent), category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.exportCancelFlag = nil
                    self.export.exportedFrames = files
                    self.export.exportedOrderDir = outDir
                    self.export.contactSheetURL = cs
                    self.export.contactSheetImage = csCG
                    self.export.exportedRollSignature = exportSig
                    self.export.isExporting = false
                    self.export.exportProgressStep = "Export complete"
                    self.export.exportProgressFraction = 1.0
                    self.recordTasteFeedbackForAutoGradedRoll()
                    self.onExportComplete?()
                }
            } catch PakonImageError.cancelled {
                AppLogger.shared.info("export cancelled", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.exportCancelFlag = nil
                    self.export.isExporting = false
                    self.export.exportProgressStep = "Cancelled"
                    self.export.exportProgressFraction = 0.0
                    self.export.clearExportError()
                }
            } catch {
                AppLogger.shared.error("export failed: \(error.localizedDescription)", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.exportCancelFlag = nil
                    self.export.isExporting = false
                    self.export.lastExportError = error.localizedDescription
                }
            }
        }
    }


}
