import Foundation
import CoreGraphics
import Combine
import PakonProto
import PakonUSB
import PakonScan
import PakonImageCore
import PakonImageLive
import PakonCoreBase

extension ScannerManager {
    private struct AutoCheckOutcome: Sendable {
        var markCheckedKey = false
        var nextPresence: ScannerPresence? = nil
        var shouldReloadArchives = false
        var shouldRefreshCalStatus = false
        var finalStatus: String? = nil
        var finalLogs: [String] = []
    }

    private struct ReadEepromOutcome: Sendable {
        var archivedIdentity: (model: ScannerModel, serial: UInt32)? = nil
        var shouldReloadArchives = false
        var finalStatus: String? = nil
        var finalLogs: [String] = []
    }

    private enum FirmwareOutcome: Sendable {
        case succeeded
        case failed(String)
    }

    nonisolated static func stageAndCommitArchive(
        sections: EepromSections,
        decoded: Eeprom,
        eepromRoot: URL
    ) throws -> URL {
        guard sections.isComplete, decoded.decodable, let model = decoded.scannerModel else {
            let reason = sections.error ?? decoded.warnings.joined(separator: "; ")
            throw NSError(
                domain: "PakonEEPROM",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Incomplete or undecodable EEPROM data: \(reason)"]
            )
        }
        let fm = FileManager.default
        try fm.createDirectory(at: eepromRoot, withIntermediateDirectories: true)

        let tag = model.profile.archiveTag
        let staging = eepromRoot.appendingPathComponent(".staging-\(tag)-\(decoded.serial)-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        var moved = false
        defer {
            if !moved {
                try? fm.removeItem(at: staging)
            }
        }

        for (name, bytes) in sections.data {
            try AtomicFileWriter.write(
                Data(bytes),
                to: staging.appendingPathComponent(EEPROMReader.filename(for: name)),
                createParentDirectory: false,
                sync: true
            )
        }

        let stamp = Self.makeStampFormatter().string(from: Date())
        let baseName = "\(tag)-\(decoded.serial)-\(stamp)"
        var finalDir = eepromRoot.appendingPathComponent(baseName)
        var counter = 1
        while fm.fileExists(atPath: finalDir.path) {
            finalDir = eepromRoot.appendingPathComponent("\(baseName)-\(counter)")
            counter += 1
        }
        try fm.moveItem(at: staging, to: finalDir)
        moved = true
        return finalDir
    }

    func autoCheckAndArchiveWarmDevice(bus: String, address: UInt8) {
        guard operation == .idle else { return }
        let key = "\(bus):\(address)"
        let eepromRoot = paths.eepromDir
        AppLogger.shared.info("warm probe + EEPROM check for \(key)", category: "usb")

        runHardwareOperation(
            HardwareOperationSpec(kind: .readingEeprom),
            work: { context -> (AutoCheckOutcome, Bool) in
                var outcome = AutoCheckOutcome()
                let dev: ScannerLinkHandle
                do {
                    dev = try context.transport.openWarm()
                } catch {
                    let sawNoDevice = ScanError.isNoDevice(error)
                    AppLogger.shared.error("autoCheck openWarm failed: \(error.localizedDescription)", category: "usb")
                    outcome.finalLogs.append("Warm probe failed: \(error.localizedDescription)")
                    outcome.finalStatus = "USB open failed: \(error.localizedDescription)"
                    return (outcome, sawNoDevice)
                }
                defer { dev.close() }
                let link = dev.link
                let report = SessionOps.openCheck(link, timeoutMs: 2000) { msg in
                    outcome.finalLogs.append(msg)
                }
                outcome.markCheckedKey = true
                AppLogger.shared.info("openCheck model=\(report.model?.name ?? "nil") failures=\(report.failures)", category: "usb")
                let foreign = report.failures > 0 && report.model == nil
                let foreignStatus = "Unexpected firmware — reload firmware"
                let healthyOrWarningStatus: String = {
                    if foreign { return foreignStatus }
                    return report.failures == 0 ? "Ready" : "Scanner ready (handshake warning — see log)"
                }()

                // Preserve probed model and foreignFirmware even if EEPROM read/archive fails below.
                outcome.nextPresence = .warm(
                    bus: bus,
                    address: address,
                    model: report.model,
                    serial: nil,
                    foreignFirmware: foreign
                )

                let probed: (serial: UInt32, scannerType: UInt16)?
                do {
                    probed = try EEPROMReader.readSerialAndType(link, timeoutMs: 2000)
                } catch ScanError.noDevice {
                    outcome.nextPresence = nil
                    AppLogger.shared.error("autoCheck readSerialAndType failed: no scanner", category: "usb")
                    outcome.finalLogs.append("ERROR: \(ScanError.noDevice.localizedDescription)")
                    outcome.finalStatus = "No scanner connected"
                    return (outcome, true)
                } catch {
                    probed = nil
                }

                if let probed,
                   let matched = RollEnv.findEepromDir(eepromRoot: eepromRoot, connectedSerial: UInt64(probed.serial)),
                   let eep = SessionOps.loadEepromArchive(matched),
                   eep.decodable {
                    let model = report.model ?? eep.scannerModel
                    context.transport.recordScannerIdentity(model: model, serial: eep.serial, eepromArchived: false)
                    outcome.nextPresence = .warm(
                        bus: bus,
                        address: address,
                        model: model,
                        serial: eep.serial,
                        foreignFirmware: foreign
                    )
                    outcome.finalStatus = healthyOrWarningStatus
                    outcome.shouldRefreshCalStatus = true
                    return (outcome, false)
                }

                // Archive EEPROM on first sight using standard eeprom_0x52_<section>.bin filenames
                let sections = EEPROMReader.readSections(link, timeoutMs: 2000)
                let sawNoDevice = sections.sawNoDevice
                if sawNoDevice {
                    outcome.nextPresence = nil
                }
                if let err = sections.error {
                    AppLogger.shared.warn("EEPROM read partial/error: \(err)", category: "usb")
                    outcome.finalLogs.append("EEPROM read warning: \(err)")
                }
                guard sections.isComplete else {
                    AppLogger.shared.warn("EEPROM read incomplete; skipping archive", category: "usb")
                    outcome.finalLogs.append("ERROR: EEPROM read incomplete; archive not written")
                    if sawNoDevice {
                        outcome.finalStatus = "No scanner connected"
                    } else if foreign {
                        outcome.finalStatus = foreignStatus
                    }
                    return (outcome, sawNoDevice)
                }
                let decoded = EepromLayout.decode(sections.data.map { Optional($0.1) })
                if decoded.decodable, let model = decoded.scannerModel {
                    let tag = model.profile.archiveTag
                    do {
                        let dir = try Self.stageAndCommitArchive(sections: sections, decoded: decoded, eepromRoot: eepromRoot)
                        context.transport.recordScannerIdentity(model: model, serial: decoded.serial, eepromArchived: true)
                        AppLogger.shared.info("archived EEPROM \(tag) serial=\(decoded.serial) -> \(dir.lastPathComponent)", category: "usb")
                        outcome.finalLogs.append("Archived EEPROM to \(dir.lastPathComponent)")
                        outcome.nextPresence = .warm(
                            bus: bus,
                            address: address,
                            model: model,
                            serial: decoded.serial,
                            foreignFirmware: foreign
                        )
                        outcome.finalStatus = healthyOrWarningStatus
                        outcome.shouldReloadArchives = true
                    } catch {
                        AppLogger.shared.error("failed to archive EEPROM: \(error.localizedDescription)", category: "usb")
                        outcome.finalLogs.append("ERROR: failed to archive EEPROM: \(error.localizedDescription)")
                        if foreign {
                            outcome.finalStatus = foreignStatus
                        }
                    }
                } else {
                    AppLogger.shared.warn("EEPROM not decodable: \(decoded.warnings.joined(separator: "; "))", category: "usb")
                    outcome.finalLogs.append("ERROR: EEPROM not decodable")
                    outcome.finalStatus = foreign ? foreignStatus : "EEPROM not decodable"
                }
                return (outcome, sawNoDevice)
            },
            onFinish: { manager, outcome, sawNoDevice in
                if outcome.markCheckedKey {
                    manager.checkedWarmKeys.insert(key)
                }
                for line in outcome.finalLogs {
                    manager.appendLog(line)
                }
                manager.flushPendingLogs()
                if let updatedPresence = outcome.nextPresence {
                    manager.presence = updatedPresence
                }
                if outcome.shouldReloadArchives {
                    manager.reloadArchives()
                } else if outcome.shouldRefreshCalStatus || outcome.nextPresence != nil {
                    manager.refreshCalibrationStatus()
                }
                if let statusToSet = outcome.finalStatus {
                    manager.setStatusText(statusToSet)
                }
                manager.operation = .idle
                manager.finishOperationAndRefreshIfNeeded(forceRefresh: sawNoDevice)
            }
        )
    }

    public func readEEPROM() {
        guard operation == .idle else { return }
        let eepromRoot = paths.eepromDir
        AppLogger.shared.info("manual readEEPROM started", category: "usb")

        runHardwareOperation(
            HardwareOperationSpec(
                kind: .readingEeprom,
                initialStatus: "Reading scanner EEPROM..."
            ),
            work: { context -> (ReadEepromOutcome, Bool) in
                var outcome = ReadEepromOutcome()
                var sawNoDevice = false
                var recordedAction = false
                do {
                    let dev = try context.transport.openWarm()
                    defer { dev.close() }
                    let link = dev.link
                    context.transport.recordActionStarted(LinkSessionAction(kind: "readEeprom"))
                    recordedAction = true
                    let sections = EEPROMReader.readSections(link, timeoutMs: 2000)
                    if sections.sawNoDevice {
                        sawNoDevice = true
                    }
                    if let err = sections.error {
                        AppLogger.shared.warn("readEEPROM section warning: \(err)", category: "usb")
                        outcome.finalLogs.append("EEPROM read warning: \(err)")
                    }
                    guard sections.isComplete else {
                        let msg = sections.error ?? "incomplete EEPROM sections (\(sections.data.count)/\(EEPROMReader.sections.count))"
                        context.transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                        AppLogger.shared.error("readEEPROM incomplete: \(msg)", category: "usb")
                        outcome.finalLogs.append("ERROR: EEPROM read incomplete (\(msg)); archive not written")
                        outcome.finalStatus = "EEPROM read incomplete"
                        return (outcome, sawNoDevice)
                    }
                    let decoded = EepromLayout.decode(sections.data.map { Optional($0.1) })
                    guard decoded.decodable, let model = decoded.scannerModel else {
                        let msg = decoded.warnings.joined(separator: "; ")
                        context.transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                        AppLogger.shared.error("readEEPROM undecodable: \(msg)", category: "usb")
                        outcome.finalLogs.append("ERROR: EEPROM undecodable (\(msg))")
                        outcome.finalStatus = "EEPROM undecodable"
                        return (outcome, sawNoDevice)
                    }
                    let tag = model.profile.archiveTag
                    let dir = try Self.stageAndCommitArchive(sections: sections, decoded: decoded, eepromRoot: eepromRoot)
                    context.transport.recordScannerIdentity(model: model, serial: decoded.serial, eepromArchived: true)
                    context.transport.recordActionCompleted(succeeded: true, bytesWritten: nil, rawSha256: nil)
                    AppLogger.shared.info("readEEPROM archived \(tag) serial=\(decoded.serial) -> \(dir.lastPathComponent)", category: "usb")
                    outcome.archivedIdentity = (model: model, serial: decoded.serial)
                    outcome.shouldReloadArchives = true
                    outcome.finalLogs.append("Read & archived EEPROM \(tag) #\(decoded.serial) -> \(dir.lastPathComponent)")
                    outcome.finalStatus = "EEPROM archived (\(tag) #\(decoded.serial))"
                    return (outcome, sawNoDevice)
                } catch {
                    if recordedAction {
                        context.transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                    }
                    if ScanError.isNoDevice(error) { sawNoDevice = true }
                    AppLogger.shared.error("readEEPROM failed: \(error.localizedDescription)", category: "usb")
                    outcome.finalLogs.append("ERROR: \(error.localizedDescription)")
                    outcome.finalStatus = "EEPROM read failed: \(error.localizedDescription)"
                    return (outcome, sawNoDevice)
                }
            },
            onFinish: { manager, outcome, sawNoDevice in
                if let identity = outcome.archivedIdentity, case .warm(let bus, let addr, _, _, let foreign) = manager.presence {
                    manager.presence = .warm(
                        bus: bus,
                        address: addr,
                        model: identity.model,
                        serial: identity.serial,
                        foreignFirmware: foreign
                    )
                }
                if outcome.shouldReloadArchives {
                    manager.reloadArchives()
                }
                for line in outcome.finalLogs {
                    manager.appendLog(line)
                }
                manager.flushPendingLogs()
                if let statusToSet = outcome.finalStatus {
                    manager.setStatusText(statusToSet)
                }
                manager.operation = .idle
                manager.finishOperationAndRefreshIfNeeded(forceRefresh: sawNoDevice)
            }
        )
    }

    public func loadDefaultFirmware(pakfwURL: URL? = nil, hexPair: (URL, URL)? = nil) {
        guard operation == .idle else { return }
        let recordFirmware = onFirmwareLoadRecorded
        let usePakfw = pakfwURL
        let useHex = hexPair ?? (
            paths.firmwareURL("PknLdr.hex"),
            paths.firmwareURL("Pakon7.hex")
        )
        let t0 = Date()
        AppLogger.shared.info(
            usePakfw != nil ? "firmware load start pakfw=\(usePakfw!.path)" : "firmware load start hex=(\(useHex.0.lastPathComponent), \(useHex.1.lastPathComponent))",
            category: "usb"
        )

        runHardwareOperation(
            HardwareOperationSpec(
                kind: .firmware,
                initialStatus: "Loading firmware...",
                clearCheckedWarmKeys: true
            ),
            work: { context -> (FirmwareOutcome, Bool) in
                do {
                    if let fw = usePakfw {
                        try context.transport.loadFirmwarePakfwFile(fw) { line in
                            context.appendLog(line)
                        }
                        let sha = (try? Data(contentsOf: fw)).map(EEPROMReader.sha256Hex) ?? ""
                        recordFirmware?(FirmwareLoadRecord(source: fw.lastPathComponent, kind: "pakfw", sha256: sha))
                    } else {
                        try context.transport.loadFirmwareHexFiles(stage1URL: useHex.0, mainURL: useHex.1) { line in
                            context.appendLog(line)
                        }
                        let sha = (try? Data(contentsOf: useHex.1)).map(EEPROMReader.sha256Hex) ?? ""
                        recordFirmware?(FirmwareLoadRecord(source: "\(useHex.0.lastPathComponent)+\(useHex.1.lastPathComponent)", kind: "hex", sha256: sha))
                    }
                    let dt = Date().timeIntervalSince(t0)
                    AppLogger.shared.info(String(format: "firmware load succeeded in %.2fs", dt), category: "usb")
                    return (.succeeded, false)
                } catch {
                    AppLogger.shared.error("firmware load failed: \(error.localizedDescription)", category: "usb")
                    return (.failed(error.localizedDescription), false)
                }
            },
            onFinish: { manager, outcome, _ in
                switch outcome {
                case .succeeded:
                    manager.flushPendingLogs()
                    manager.setStatusText("Firmware loaded — scanner ready")
                case .failed(let message):
                    manager.reportHardwareFailure(prefix: "Firmware load failed", errorDescription: message)
                }
                manager.operation = .idle
                manager.checkedWarmKeys.removeAll()
                manager.pendingDeviceRefresh = false
                manager.refreshDevices(verbose: true)
            }
        )
    }
}
