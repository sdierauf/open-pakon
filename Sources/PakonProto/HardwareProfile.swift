import Foundation

/// Hardware characteristics and timing/addressing policy for a Pakon scanner model.
public protocol ScannerHardwareProfile: Sendable {
    var model: ScannerModel { get }
    var displayName: String { get }
    var archiveTag: String { get }
    var lowAddress: BusAddress { get }
    var motorAddress: BusAddress { get }
    var eepromScannerType: UInt32 { get }
    var defaultLedPeriod: UInt16 { get }
    var motorSpeedRange: ClosedRange<UInt16> { get }
    var enablesAcquireDuringTransport: Bool { get }
    var usesFullTeardownOnTransportStop: Bool { get }

    func ledPeriod(integration: UInt16) -> UInt16
    func ledCeiling(irOn: Bool) -> LedValues
    func triggerAndIntegration(base: ScanBase, ir: Bool) -> (trigger: UInt16, integration: UInt16)
    func advanceSpeed(eeprom: Eeprom) -> UInt16
}

public struct F135Profile: ScannerHardwareProfile, Equatable, Sendable {
    public init() {}

    public var model: ScannerModel { .f135 }
    public var displayName: String { "F-135" }
    public var archiveTag: String { "F135" }
    public var lowAddress: BusAddress { .picL }
    public var motorAddress: BusAddress { .picM }
    public var eepromScannerType: UInt32 { EepromLayout.typeF135 }
    public var defaultLedPeriod: UInt16 { PakonConstants.ledPeriodF135 }
    public var motorSpeedRange: ClosedRange<UInt16> { 400...9500 }
    public var enablesAcquireDuringTransport: Bool { false }
    public var usesFullTeardownOnTransportStop: Bool { false }

    public func ledPeriod(integration: UInt16) -> UInt16 {
        UInt16(UInt32(integration) * 6 / 10)
    }

    public func ledCeiling(irOn: Bool) -> LedValues {
        irOn
            ? LedValues(r: 8, g: 8, b: 8, ir: 8)
            : LedValues(r: 6, g: 8, b: 8, ir: 0)
    }

    public func triggerAndIntegration(base: ScanBase, ir: Bool) -> (trigger: UInt16, integration: UInt16) {
        switch base {
        case .b16: return ir ? (0x0010, 0x0C1A) : (24, 0x0FF0)
        case .b8: return ir ? (28, 0x0913) : (38, 0x0D9D)
        case .b4: return ir ? (64, 0x060D) : (85, 0x0913)
        }
    }

    public func advanceSpeed(eeprom: Eeprom) -> UInt16 {
        PakonConstants.advanceSpeedF135
    }
}

public struct F135PlusProfile: ScannerHardwareProfile, Equatable, Sendable {
    public init() {}

    public var model: ScannerModel { .f135Plus }
    public var displayName: String { "F-135+" }
    public var archiveTag: String { "F135plus" }
    public var lowAddress: BusAddress { .picLPlus }
    public var motorAddress: BusAddress { .picMPlus }
    public var eepromScannerType: UInt32 { EepromLayout.typeF135Plus }
    public var defaultLedPeriod: UInt16 { PakonConstants.ledPeriodF135Plus }
    public var motorSpeedRange: ClosedRange<UInt16> { 1000...32766 }
    public var enablesAcquireDuringTransport: Bool { true }
    public var usesFullTeardownOnTransportStop: Bool { true }

    public func ledPeriod(integration: UInt16) -> UInt16 {
        UInt16(UInt32(integration) * 6 / 25)
    }

    public func ledCeiling(irOn: Bool) -> LedValues {
        irOn
            ? LedValues(r: 8, g: 24, b: 24, ir: 8)
            : LedValues(r: 4, g: 20, b: 20, ir: 0)
    }

    public func triggerAndIntegration(base: ScanBase, ir: Bool) -> (trigger: UInt16, integration: UInt16) {
        switch base {
        case .b16: return ir ? (0x0031, 0x09C2) : (0x003C, 0x0FFD)
        case .b8: return ir ? (0x004D, 0x0850) : (0x0075, 0x0AFD)
        case .b4: return ir ? (0x00C5, 0x04E2) : (0x0107, 0x0753)
        }
    }

    public func advanceSpeed(eeprom: Eeprom) -> UInt16 {
        Setup.motorSpeed(eepromSpeed: eeprom.base(for: .b4).motorSpeed, adjust: 1000, model: .f135Plus)
    }
}
