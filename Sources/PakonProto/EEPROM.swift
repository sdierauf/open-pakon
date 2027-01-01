import Foundation

public enum EepromCopyId: Int, CaseIterable, Sendable {
    case aPrimary = 0
    case aBackup = 1
    case bPrimary = 2
    case bBackup = 3

    public var offset: UInt16 {
        [0x000, 0x400, 0x800, 0xA00][rawValue]
    }

    public var size: Int {
        switch self {
        case .aPrimary, .aBackup: return EepromLayout.aLen
        case .bPrimary, .bBackup: return EepromLayout.bLen
        }
    }

    public var name: String {
        ["sectionA_primary", "sectionA_backup", "sectionB_primary", "sectionB_backup"][rawValue]
    }
}

public enum EepromBase: Int, CaseIterable, Sendable {
    case b4 = 0
    case b8 = 1
    case b16 = 2

    public init(_ scanBase: ScanBase) {
        self = scanBase.eepromBase
    }

    public init?(base: UInt32) {
        guard let sb = ScanBase(rawValue: base) else { return nil }
        self = sb.eepromBase
    }
}

public struct EepromBaseValues: Equatable, Sendable {
    public var offset: UInt16 = 0
    public var motorSpeed: UInt16 = 0
    public var motorSpeedIr: UInt16 = 0

    public init(offset: UInt16 = 0, motorSpeed: UInt16 = 0, motorSpeedIr: UInt16 = 0) {
        self.offset = offset
        self.motorSpeed = motorSpeed
        self.motorSpeedIr = motorSpeedIr
    }
}

public struct EepromMotorAdjust: Equatable, Sendable {
    public var normal: UInt16 = 0
    public var drag: UInt16 = 0
    public var ir: UInt16 = 0
    public var dragIr: UInt16 = 0

    public init(normal: UInt16 = 0, drag: UInt16 = 0, ir: UInt16 = 0, dragIr: UInt16 = 0) {
        self.normal = normal
        self.drag = drag
        self.ir = ir
        self.dragIr = dragIr
    }
}

public struct Eeprom: Equatable, Sendable {
    public var valid: [Bool] = [false, false, false, false]
    public var copiesEqual: [Bool?] = [nil, nil]
    public var selected: [EepromCopyId?] = [nil, nil]
    public var warnings: [String] = []
    public var decodable: Bool = false

    public var hardwareVersion: UInt32 = 0
    public var scannerType: UInt32 = 0
    public var serial: UInt32 = 0
    public var base: [EepromBaseValues] = [EepromBaseValues(), EepromBaseValues(), EepromBaseValues()]
    public var negMatrix: [[Float]] = Array(repeating: Array(repeating: 0, count: 10), count: 3)
    public var posMatrix: [[Float]] = Array(repeating: Array(repeating: 0, count: 10), count: 3)

    public var adjust: [EepromMotorAdjust] = [EepromMotorAdjust(), EepromMotorAdjust(), EepromMotorAdjust()]
    public var sectionBUnknown: UInt32 = 0

    public init() {}

    public func base(_ b: EepromBase) -> EepromBaseValues { base[b.rawValue] }
    public func adjust(_ b: EepromBase) -> EepromMotorAdjust { adjust[b.rawValue] }
    public func base(for b: ScanBase) -> EepromBaseValues { base[b.eepromIndex] }
    public func adjust(for b: ScanBase) -> EepromMotorAdjust { adjust[b.eepromIndex] }
    public var scannerModel: ScannerModel? { ScannerModel(eepromScannerType: scannerType) }
    public var modelName: String { EepromLayout.modelName(scannerType) }
}

public enum EepromLayout {
    public static let aLen = 398
    public static let bLen = 36
    public static let typeF135: UInt32 = 1350
    public static let typeF135Plus: UInt32 = 1351

    private static let aBaseAt = [0x14, 0x1A, 0x20]
    private static let aNegMatrixAt = 0x26
    private static let aPosMatrixAt = 0x9E
    private static let bAdjustAt = [8, 16, 24]
    private static let bUnknownAt = 32

    public static func modelName(_ scannerType: UInt32) -> String {
        ScannerModel(eepromScannerType: scannerType)?.name ?? "unknown"
    }

    public static func crc32(_ data: ArraySlice<UInt8>) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data {
            crc ^= UInt32(b)
            for _ in 0..<8 {
                let mask: UInt32 = (crc & 1) != 0 ? 0xFFFF_FFFF : 0
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }

    public static func crc32(_ data: [UInt8]) -> UInt32 {
        crc32(data[...])
    }

    public static func copyValid(_ which: EepromCopyId, data: [UInt8]) -> Bool {
        let n = which.size
        guard data.count == n else { return false }
        return BinarySpanReader.withBytes(data) { reader in
            guard let len = reader.readLE(UInt32.self),
                  let expectedCrc = reader.readLE(UInt32.self) else {
                return false
            }
            return Int(len) == n && expectedCrc == crc32(data[8...])
        }
    }

    private static func readMatrix(_ reader: inout BinarySpanReader, at offset: Int) -> [[Float]] {
        var m = Array(repeating: Array(repeating: Float(0), count: 10), count: 3)
        guard reader.seek(to: offset) else { return m }
        for r in 0..<3 {
            for c in 0..<10 {
                m[r][c] = reader.readFloatLE() ?? 0
            }
        }
        return m
    }

    public static func decode(_ data: [[UInt8]?]) -> Eeprom {
        var e = Eeprom()
        let normalized: [[UInt8]?]
        if data.count == 4 {
            normalized = data
        } else {
            e.warnings.append("expected 4 EEPROM sections, got \(data.count)")
            var buf = Array<[UInt8]?>(repeating: nil, count: 4)
            for i in 0..<min(data.count, 4) {
                buf[i] = data[i]
            }
            normalized = buf
        }
        for c in EepromCopyId.allCases {
            e.valid[c.rawValue] = normalized[c.rawValue].map { copyValid(c, data: $0) } ?? false
        }

        for s in 0..<2 {
            let pri = EepromCopyId.allCases[2 * s]
            let bak = EepromCopyId.allCases[2 * s + 1]
            let n = pri.size
            let sName = s == 0 ? "A" : "B"
            if let p = normalized[pri.rawValue], let b = normalized[bak.rawValue], p.count == n, b.count == n {
                e.copiesEqual[s] = (p == b)
            } else {
                e.copiesEqual[s] = nil
            }
            let vp = e.valid[pri.rawValue]
            let vb = e.valid[bak.rawValue]
            e.selected[s] = vp ? pri : (vb ? bak : nil)
            if !vp && !vb {
                e.warnings.append("section \(sName): neither copy validates")
            } else if !vp || !vb {
                let bad = vp ? "backup" : "primary"
                let used = vp ? "primary" : "backup"
                e.warnings.append("section \(sName): \(bad) invalid, \(used) selected")
            } else if e.copiesEqual[s] == false {
                e.warnings.append("section \(sName): valid copies differ, primary selected")
            }
        }

        var ok = e.selected[0] != nil && e.selected[1] != nil

        if let c = e.selected[0], let a = normalized[c.rawValue] {
            BinarySpanReader.withBytes(a) { reader in
                e.hardwareVersion = reader.loadLE(UInt32.self, at: 0x08) ?? 0
                e.scannerType = reader.loadLE(UInt32.self, at: 0x0C) ?? 0
                e.serial = reader.loadLE(UInt32.self, at: 0x10) ?? 0
                if e.scannerModel == nil {
                    e.warnings.append("unknown scanner type \(e.scannerType)")
                    ok = false
                }
                for (bIdx, at) in aBaseAt.enumerated() {
                    e.base[bIdx] = EepromBaseValues(
                        offset: reader.loadLE(UInt16.self, at: at) ?? 0,
                        motorSpeed: reader.loadLE(UInt16.self, at: at + 2) ?? 0,
                        motorSpeedIr: reader.loadLE(UInt16.self, at: at + 4) ?? 0
                    )
                }
                e.negMatrix = readMatrix(&reader, at: aNegMatrixAt)
                e.posMatrix = readMatrix(&reader, at: aPosMatrixAt)
            }
            let allFinite = (e.negMatrix + e.posMatrix).joined().allSatisfy { $0.isFinite }
            if !allFinite {
                e.warnings.append("nonfinite matrix coefficients")
                ok = false
            }
        }

        if let c = e.selected[1], let b = normalized[c.rawValue] {
            BinarySpanReader.withBytes(b) { reader in
                for (i, at) in bAdjustAt.enumerated() {
                    e.adjust[i] = EepromMotorAdjust(
                        normal: reader.loadLE(UInt16.self, at: at) ?? 0,
                        drag: reader.loadLE(UInt16.self, at: at + 2) ?? 0,
                        ir: reader.loadLE(UInt16.self, at: at + 4) ?? 0,
                        dragIr: reader.loadLE(UInt16.self, at: at + 6) ?? 0
                    )
                }
                e.sectionBUnknown = reader.loadLE(UInt32.self, at: bUnknownAt) ?? 0
            }
        }

        e.decodable = ok
        return e
    }

    public static func loadDir(_ dir: URL) -> [[UInt8]?] {
        EepromCopyId.allCases.map { c in
            let url = dir.appendingPathComponent("eeprom_0x52_\(c.name).bin")
            return (try? Data(contentsOf: url)).map { [UInt8]($0) }
        }
    }
}
