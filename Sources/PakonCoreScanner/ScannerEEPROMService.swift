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
            defer {
                let forceRefresh = sawNoDevice
                tracker.leave()
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.operation = .idle
                    self?.finishOperationAndRefreshIfNeeded(forceRefresh: forceRefresh)
                }
            }
            let dev: ScannerLinkHandle
            do {
                dev = try transport.openWarm()
            } catch {
                if case USBError.noDevice = error { sawNoDevice = true }
                if case ScanError.noDevice = error { sawNoDevice = true }
                AppLogger.shared.error("autoCheck openWarm failed: \(error.localizedDescription)", category: "usb")
                Task { @MainActor [weak self] in
                    self?.appendLog("Warm probe failed: \(error.localizedDescription)")
                    self?.flushPendingLogs()
                    self?.setStatusText("USB open failed: \(error.localizedDescription)")
                }
                return
            }
            defer { dev.close() }
            let link = dev.link
            let report = SessionOps.openCheck(link, timeoutMs: 2000) { msg in
                Task { @MainActor [weak self] in self?.appendLog(msg) }
            }
            Task { @MainActor [weak self] in
                self?.checkedWarmKeys.insert(key)
            }
            AppLogger.shared.info("openCheck model=\(report.model?.name ?? "nil") failures=\(report.failures)", category: "usb")
            let foreign = report.failures > 0 && report.model == nil

            let probed: (serial: UInt32, scannerType: UInt16)?
            do {
                probed = try EEPROMReader.readSerialAndType(link, timeoutMs: 2000)
            } catch ScanError.noDevice, USBError.noDevice {
                sawNoDevice = true
                AppLogger.shared.error("autoCheck readSerialAndType failed: no scanner", category: "usb")
                Task { @MainActor [weak self] in
                    self?.appendLog("ERROR: \(ScanError.noDevice.localizedDescription)")
                    self?.flushPendingLogs()
                    self?.setStatusText("No scanner connected")
                }
                return
            } catch {
                probed = nil
            }

            if let probed,
               let matched = RollEnv.findEepromDir(eepromRoot: eepromRoot, connectedSerial: UInt64(probed.serial)),
               let eep = SessionOps.loadEepromArchive(matched),
               eep.decodable {
                Task { @MainActor [weak self] in
                    self?.presence = .warm(
                        bus: bus,
                        address: address,
                        model: report.model ?? (eep.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus),
                        serial: eep.serial,
                        foreignFirmware: foreign
                    )
                    self?.refreshCalibrationStatus()
                }
                return
            }

            // Archive EEPROM on first sight using standard eeprom_0x52_<section>.bin filenames
            let sections = EEPROMReader.readSections(link, timeoutMs: 2000)
            if sections.sawNoDevice {
                sawNoDevice = true
            }
            if let err = sections.error {
                AppLogger.shared.warn("EEPROM read partial/error: \(err)", category: "usb")
                Task { @MainActor [weak self] in self?.appendLog("EEPROM read warning: \(err)") }
            }
            guard sections.isComplete else {
                AppLogger.shared.warn("EEPROM read incomplete; skipping archive", category: "usb")
                Task { @MainActor [weak self] in
                    self?.appendLog("ERROR: EEPROM read incomplete; archive not written")
                }
                return
            }
            let decoded = EepromLayout.decode(sections.data.map { Optional($0.1) })
            if decoded.decodable {
                let tag = decoded.scannerType == EepromLayout.typeF135 ? "F135" : "F135plus"
                do {
                    let dir = try Self.stageAndCommitArchive(sections: sections, decoded: decoded, eepromRoot: eepromRoot)
                    AppLogger.shared.info("archived EEPROM \(tag) serial=\(decoded.serial) -> \(dir.lastPathComponent)", category: "usb")
                    Task { @MainActor [weak self] in
                        self?.appendLog("Archived EEPROM to \(dir.lastPathComponent)")
                        self?.presence = .warm(
                            bus: bus,
                            address: address,
                            model: decoded.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus,
                            serial: decoded.serial,
                            foreignFirmware: foreign
                        )
                        self?.reloadArchives()
                    }
                } catch {
                    AppLogger.shared.error("failed to archive EEPROM: \(error.localizedDescription)", category: "usb")
                    Task { @MainActor [weak self] in
                        self?.appendLog("ERROR: failed to archive EEPROM: \(error.localizedDescription)")
                    }
                }
            } else {
                AppLogger.shared.warn("EEPROM not decodable: \(decoded.warnings.joined(separator: "; "))", category: "usb")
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
            defer {
                let forceRefresh = sawNoDevice
                tracker.leave()
                Task { @MainActor [weak self] in
                    self?.flushPendingLogs()
                    self?.operation = .idle
                    self?.finishOperationAndRefreshIfNeeded(forceRefresh: forceRefresh)
                }
            }
            do {
                let dev = try transport.openWarm()
                defer { dev.close() }
                let link = dev.link
                let sections = EEPROMReader.readSections(link, timeoutMs: 2000)
                if sections.sawNoDevice {
                    sawNoDevice = true
                }
                if let err = sections.error {
                    AppLogger.shared.warn("readEEPROM section warning: \(err)", category: "usb")
                    self?.appendLog("EEPROM read warning: \(err)")
                }
                guard sections.isComplete else {
                    let msg = sections.error ?? "incomplete EEPROM sections (\(sections.data.count)/\(EEPROMReader.sections.count))"
                    AppLogger.shared.error("readEEPROM incomplete: \(msg)", category: "usb")
                    Task { @MainActor [weak self] in
                        self?.setStatusText("EEPROM read incomplete")
                        self?.appendLog("ERROR: EEPROM read incomplete (\(msg)); archive not written")
                        self?.flushPendingLogs()
                    }
                    return
                }
                let decoded = EepromLayout.decode(sections.data.map { Optional($0.1) })
                guard decoded.decodable else {
                    let msg = decoded.warnings.joined(separator: "; ")
                    AppLogger.shared.error("readEEPROM undecodable: \(msg)", category: "usb")
                    Task { @MainActor [weak self] in
                        self?.setStatusText("EEPROM undecodable")
                        self?.appendLog("ERROR: EEPROM undecodable (\(msg))")
                        self?.flushPendingLogs()
                    }
                    return
                }
                let tag = decoded.scannerType == EepromLayout.typeF135 ? "F135" : "F135plus"
                let dir = try Self.stageAndCommitArchive(sections: sections, decoded: decoded, eepromRoot: eepromRoot)
                AppLogger.shared.info("readEEPROM archived \(tag) serial=\(decoded.serial) -> \(dir.lastPathComponent)", category: "usb")
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .warm(let bus, let addr, _, _, let foreign) = self.presence {
                        self.presence = .warm(
                            bus: bus,
                            address: addr,
                            model: decoded.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus,
                            serial: decoded.serial,
                            foreignFirmware: foreign
                        )
                    }
                    self.reloadArchives()
                    self.appendLog("Read & archived EEPROM \(tag) #\(decoded.serial) -> \(dir.lastPathComponent)")
                    self.flushPendingLogs()
                    self.setStatusText("EEPROM archived (\(tag) #\(decoded.serial))")
                }
            } catch {
                if case USBError.noDevice = error { sawNoDevice = true }
                if case ScanError.noDevice = error { sawNoDevice = true }
                AppLogger.shared.error("readEEPROM failed: \(error.localizedDescription)", category: "usb")
                Task { @MainActor [weak self] in
                    self?.setStatusText("EEPROM read failed: \(error.localizedDescription)")
                    self?.appendLog("ERROR: \(error.localizedDescription)")
                    self?.flushPendingLogs()
                }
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
