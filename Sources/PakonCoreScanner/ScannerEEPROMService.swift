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
    nonisolated static func stageAndCommitArchive(
        sections: EepromSections,
        decoded: Eeprom,
        eepromRoot: URL
    ) throws -> URL {
        guard sections.isComplete, decoded.decodable else {
            let reason = sections.error ?? decoded.warnings.joined(separator: "; ")
            throw NSError(
                domain: "PakonEEPROM",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Incomplete or undecodable EEPROM data: \(reason)"]
            )
        }
        let fm = FileManager.default
        try fm.createDirectory(at: eepromRoot, withIntermediateDirectories: true)

        let tag = decoded.scannerType == EepromLayout.typeF135 ? "F135" : "F135plus"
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
        operation = .readingEeprom
        let tracker = opTracker
        tracker.enter()
        let key = "\(bus):\(address)"
        let eepromRoot = paths.eepromDir
        let transport = self.transport
        AppLogger.shared.info("warm probe + EEPROM check for \(key)", category: "usb")

        usbQueue.async { [weak self, tracker] in
            var sawNoDevice = false
            var markCheckedKey = false
            var nextPresence: ScannerPresence? = nil
            var shouldReloadArchives = false
            var shouldRefreshCalStatus = false
            var finalStatus: String? = nil
            var finalLogs: [String] = []

            defer {
                let forceRefresh = sawNoDevice
                let markKey = markCheckedKey
                let updatedPresence = nextPresence
                let reloadArch = shouldReloadArchives
                let refreshCal = shouldRefreshCalStatus
                let statusToSet = finalStatus
                let logsToAppend = finalLogs
                tracker.leave()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if markKey {
                        self.checkedWarmKeys.insert(key)
                    }
                    for line in logsToAppend {
                        self.appendLog(line)
                    }
                    self.flushPendingLogs()
                    if let updatedPresence {
                        self.presence = updatedPresence
                    }
                    if reloadArch {
                        self.reloadArchives()
                    } else if refreshCal || updatedPresence != nil {
                        self.refreshCalibrationStatus()
                    }
                    if let statusToSet {
                        self.setStatusText(statusToSet)
                    }
                    self.operation = .idle
                    self.finishOperationAndRefreshIfNeeded(forceRefresh: forceRefresh)
                }
            }
            let dev: ScannerLinkHandle
            do {
                dev = try transport.openWarm()
            } catch {
                if case USBError.noDevice = error { sawNoDevice = true }
                if case ScanError.noDevice = error { sawNoDevice = true }
                AppLogger.shared.error("autoCheck openWarm failed: \(error.localizedDescription)", category: "usb")
                finalLogs.append("Warm probe failed: \(error.localizedDescription)")
                finalStatus = "USB open failed: \(error.localizedDescription)"
                return
            }
            defer { dev.close() }
            let link = dev.link
            let report = SessionOps.openCheck(link, timeoutMs: 2000) { msg in
                finalLogs.append(msg)
            }
            markCheckedKey = true
            AppLogger.shared.info("openCheck model=\(report.model?.name ?? "nil") failures=\(report.failures)", category: "usb")
            let foreign = report.failures > 0 && report.model == nil
            let foreignStatus = "Unexpected firmware — reload firmware"
            let healthyOrWarningStatus: String = {
                if foreign { return foreignStatus }
                return report.failures == 0 ? "Ready" : "Scanner ready (handshake warning — see log)"
            }()

            // Preserve probed model and foreignFirmware even if EEPROM read/archive fails below.
            nextPresence = .warm(
                bus: bus,
                address: address,
                model: report.model,
                serial: nil,
                foreignFirmware: foreign
            )

            let probed: (serial: UInt32, scannerType: UInt16)?
            do {
                probed = try EEPROMReader.readSerialAndType(link, timeoutMs: 2000)
            } catch ScanError.noDevice, USBError.noDevice {
                sawNoDevice = true
                nextPresence = nil
                AppLogger.shared.error("autoCheck readSerialAndType failed: no scanner", category: "usb")
                finalLogs.append("ERROR: \(ScanError.noDevice.localizedDescription)")
                finalStatus = "No scanner connected"
                return
            } catch {
                probed = nil
            }

            if let probed,
               let matched = RollEnv.findEepromDir(eepromRoot: eepromRoot, connectedSerial: UInt64(probed.serial)),
               let eep = SessionOps.loadEepromArchive(matched),
               eep.decodable {
                let model = report.model ?? (eep.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus)
                transport.recordScannerIdentity(model: model, serial: eep.serial, eepromArchived: false)
                nextPresence = .warm(
                    bus: bus,
                    address: address,
                    model: model,
                    serial: eep.serial,
                    foreignFirmware: foreign
                )
                finalStatus = healthyOrWarningStatus
                shouldRefreshCalStatus = true
                return
            }

            // Archive EEPROM on first sight using standard eeprom_0x52_<section>.bin filenames
            let sections = EEPROMReader.readSections(link, timeoutMs: 2000)
            if sections.sawNoDevice {
                sawNoDevice = true
                nextPresence = nil
            }
            if let err = sections.error {
                AppLogger.shared.warn("EEPROM read partial/error: \(err)", category: "usb")
                finalLogs.append("EEPROM read warning: \(err)")
            }
            guard sections.isComplete else {
                AppLogger.shared.warn("EEPROM read incomplete; skipping archive", category: "usb")
                finalLogs.append("ERROR: EEPROM read incomplete; archive not written")
                if sections.sawNoDevice {
                    finalStatus = "No scanner connected"
                } else if foreign {
                    finalStatus = foreignStatus
                }
                return
            }
            let decoded = EepromLayout.decode(sections.data.map { Optional($0.1) })
            if decoded.decodable {
                let tag = decoded.scannerType == EepromLayout.typeF135 ? "F135" : "F135plus"
                let model: ScannerModel = decoded.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus
                do {
                    let dir = try Self.stageAndCommitArchive(sections: sections, decoded: decoded, eepromRoot: eepromRoot)
                    transport.recordScannerIdentity(model: model, serial: decoded.serial, eepromArchived: true)
                    AppLogger.shared.info("archived EEPROM \(tag) serial=\(decoded.serial) -> \(dir.lastPathComponent)", category: "usb")
                    finalLogs.append("Archived EEPROM to \(dir.lastPathComponent)")
                    nextPresence = .warm(
                        bus: bus,
                        address: address,
                        model: model,
                        serial: decoded.serial,
                        foreignFirmware: foreign
                    )
                    finalStatus = healthyOrWarningStatus
                    shouldReloadArchives = true
                } catch {
                    AppLogger.shared.error("failed to archive EEPROM: \(error.localizedDescription)", category: "usb")
                    finalLogs.append("ERROR: failed to archive EEPROM: \(error.localizedDescription)")
                    if foreign {
                        finalStatus = foreignStatus
                    }
                }
            } else {
                AppLogger.shared.warn("EEPROM not decodable: \(decoded.warnings.joined(separator: "; "))", category: "usb")
                finalLogs.append("ERROR: EEPROM not decodable")
                finalStatus = foreign ? foreignStatus : "EEPROM not decodable"
            }
        }
    }

    public func readEEPROM() {
        guard operation == .idle else { return }
        operation = .readingEeprom
        setStatusText("Reading scanner EEPROM...")
        let tracker = opTracker
        tracker.enter()
        let eepromRoot = paths.eepromDir
        let transport = self.transport
        AppLogger.shared.info("manual readEEPROM started", category: "usb")

        usbQueue.async { [weak self, tracker] in
            var sawNoDevice = false
            var archivedIdentity: (model: ScannerModel, serial: UInt32)? = nil
            var shouldReloadArchives = false
            var finalStatus: String? = nil
            var finalLogs: [String] = []

            defer {
                let forceRefresh = sawNoDevice
                let identity = archivedIdentity
                let reloadArch = shouldReloadArchives
                let statusToSet = finalStatus
                let logsToAppend = finalLogs
                tracker.leave()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let identity, case .warm(let bus, let addr, _, _, let foreign) = self.presence {
                        self.presence = .warm(
                            bus: bus,
                            address: addr,
                            model: identity.model,
                            serial: identity.serial,
                            foreignFirmware: foreign
                        )
                    }
                    if reloadArch {
                        self.reloadArchives()
                    }
                    for line in logsToAppend {
                        self.appendLog(line)
                    }
                    self.flushPendingLogs()
                    if let statusToSet {
                        self.setStatusText(statusToSet)
                    }
                    self.operation = .idle
                    self.finishOperationAndRefreshIfNeeded(forceRefresh: forceRefresh)
                }
            }
            var recordedAction = false
            do {
                let dev = try transport.openWarm()
                defer { dev.close() }
                let link = dev.link
                transport.recordActionStarted(LinkSessionAction(kind: "readEeprom"))
                recordedAction = true
                let sections = EEPROMReader.readSections(link, timeoutMs: 2000)
                if sections.sawNoDevice {
                    sawNoDevice = true
                }
                if let err = sections.error {
                    AppLogger.shared.warn("readEEPROM section warning: \(err)", category: "usb")
                    finalLogs.append("EEPROM read warning: \(err)")
                }
                guard sections.isComplete else {
                    let msg = sections.error ?? "incomplete EEPROM sections (\(sections.data.count)/\(EEPROMReader.sections.count))"
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                    AppLogger.shared.error("readEEPROM incomplete: \(msg)", category: "usb")
                    finalLogs.append("ERROR: EEPROM read incomplete (\(msg)); archive not written")
                    finalStatus = "EEPROM read incomplete"
                    return
                }
                let decoded = EepromLayout.decode(sections.data.map { Optional($0.1) })
                guard decoded.decodable else {
                    let msg = decoded.warnings.joined(separator: "; ")
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                    AppLogger.shared.error("readEEPROM undecodable: \(msg)", category: "usb")
                    finalLogs.append("ERROR: EEPROM undecodable (\(msg))")
                    finalStatus = "EEPROM undecodable"
                    return
                }
                let tag = decoded.scannerType == EepromLayout.typeF135 ? "F135" : "F135plus"
                let model: ScannerModel = decoded.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus
                let dir = try Self.stageAndCommitArchive(sections: sections, decoded: decoded, eepromRoot: eepromRoot)
                transport.recordScannerIdentity(model: model, serial: decoded.serial, eepromArchived: true)
                transport.recordActionCompleted(succeeded: true, bytesWritten: nil, rawSha256: nil)
                AppLogger.shared.info("readEEPROM archived \(tag) serial=\(decoded.serial) -> \(dir.lastPathComponent)", category: "usb")
                archivedIdentity = (model: model, serial: decoded.serial)
                shouldReloadArchives = true
                finalLogs.append("Read & archived EEPROM \(tag) #\(decoded.serial) -> \(dir.lastPathComponent)")
                finalStatus = "EEPROM archived (\(tag) #\(decoded.serial))"
            } catch {
                if recordedAction {
                    transport.recordActionCompleted(succeeded: false, bytesWritten: nil, rawSha256: nil)
                }
                if case USBError.noDevice = error { sawNoDevice = true }
                if case ScanError.noDevice = error { sawNoDevice = true }
                AppLogger.shared.error("readEEPROM failed: \(error.localizedDescription)", category: "usb")
                finalLogs.append("ERROR: \(error.localizedDescription)")
                finalStatus = "EEPROM read failed: \(error.localizedDescription)"
            }
        }
    }

    public func loadDefaultFirmware(pakfwURL: URL? = nil, hexPair: (URL, URL)? = nil) {
        guard operation == .idle else { return }
        operation = .firmware
        setStatusText("Loading firmware...")
        checkedWarmKeys.removeAll()
        let tracker = opTracker
        tracker.enter()

        let recordFirmware = onFirmwareLoadRecorded
        let transport = self.transport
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

        usbQueue.async { [weak self, tracker] in
            defer {
                tracker.leave()
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.operation = .idle
                    self?.checkedWarmKeys.removeAll()
                    self?.pendingDeviceRefresh = false
                    self?.refreshDevices(verbose: true)
                }
            }
            do {
                if let fw = usePakfw {
                    try transport.loadFirmwarePakfwFile(fw) { line in
                        self?.appendLog(line)
                    }
                    let sha = (try? Data(contentsOf: fw)).map(EEPROMReader.sha256Hex) ?? ""
                    recordFirmware?(FirmwareLoadRecord(source: fw.lastPathComponent, kind: "pakfw", sha256: sha))
                } else {
                    try transport.loadFirmwareHexFiles(stage1URL: useHex.0, mainURL: useHex.1) { line in
                        self?.appendLog(line)
                    }
                    let sha = (try? Data(contentsOf: useHex.1)).map(EEPROMReader.sha256Hex) ?? ""
                    recordFirmware?(FirmwareLoadRecord(source: "\(useHex.0.lastPathComponent)+\(useHex.1.lastPathComponent)", kind: "hex", sha256: sha))
                }
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(String(format: "firmware load succeeded in %.2fs", dt), category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Firmware loaded — scanner ready")
                }
            } catch {
                AppLogger.shared.error("firmware load failed: \(error.localizedDescription)", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("Firmware load failed: \(error.localizedDescription)")
                    self?.appendLog("ERROR: \(error.localizedDescription)")
                    self?.flushPendingLogs()
                }
            }
        }
    }


}
