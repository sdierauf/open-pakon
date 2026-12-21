import Foundation
import Testing
import PakonUSB
import PakonProto

@Suite("USB Types & Policy")
struct USBTests {
    @Test("USBPolicy classifies Pakon cold/warm IDs, forbids 0xA2, and aligns chunk sizes")
    func usbPolicyDeviceClassification() throws {
        #expect(PakonUSBIDs.vid == 0x0F05)
        #expect(PakonUSBIDs.coldPid != PakonUSBIDs.warmPid)
        #expect(USBPolicy.alignChunkSize(1000, maxPacketSize: 512) == 1024)
        #expect(USBPolicy.alignChunkSize(512, maxPacketSize: 512) == 512)
        #expect(throws: Error.self) {
            try USBPolicy.checkRequest(bmRequestType: 0x40, request: PakonUSBIDs.forbiddenRequest)
        }
        let a = DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.warmPid, bus: "0x1", address: 2, devClass: 0, version: 1)
        let b = DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.warmPid, bus: "0x1", address: 2, devClass: 0, version: 1)
        #expect(a == b)
        #expect(a.isWarm)
        #expect(!a.isCold)
        let cold = DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.coldPid, bus: "0x1", address: 2, devClass: 0, version: 1)
        #expect(cold.isCold)
        #expect(!cold.isWarm)
    }
}
