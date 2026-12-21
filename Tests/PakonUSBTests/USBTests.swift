import Foundation
import Testing
import PakonUSB
import PakonProto

private final class MockAsyncBulkPipe: AsyncBulkPipe, @unchecked Sendable {
    let maxPacketSize: Int = 512
    private let lock = NSLock()
    private var stopFlag = false
    private var pending: [(Int, UnsafeMutablePointer<UInt8>, Int, (AsyncReadCompletion) -> Void)] = []
    private let queue = DispatchQueue(label: "pakon.test.mock-pipe", qos: .userInitiated)
    private var counter = 0

    func startAsync() throws {}

    func stopAsync() {
        lock.lock()
        stopFlag = true
        let copy = pending
        pending.removeAll()
        lock.unlock()
        for item in copy {
            item.3(AsyncReadCompletion(bufferIndex: item.0, status: .timeout, actualLength: 0, cancelledWithPartial: false))
        }
    }

    func abortPipe() { stopAsync() }
    func clearHalt() {}

    func submitRead(
        bufferIndex: Int,
        pointer: UnsafeMutablePointer<UInt8>,
        length: Int,
        timeoutMs: UInt32,
        onComplete: @escaping (AsyncReadCompletion) -> Void
    ) -> USBError? {
        lock.lock()
        if stopFlag {
            lock.unlock()
            return .timeout
        }
        let seq = counter
        counter += 1
        pending.append((bufferIndex, pointer, length, onComplete))
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stopped = self.stopFlag
            self.pending.removeAll { $0.0 == bufferIndex }
            self.lock.unlock()
            guard !stopped else { return }
            let fill = UInt8(seq & 0xFF)
            pointer.update(repeating: fill, count: length)
            onComplete(AsyncReadCompletion(bufferIndex: bufferIndex, status: nil, actualLength: length, cancelledWithPartial: false))
        }
        return nil
    }
}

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

    @Test("RingStream(depth: 4) handles concurrent multi-URB burst and lock-free stop()")
    func ringStreamDepth4BurstAndStop() throws {
        let pipe = MockAsyncBulkPipe()
        let stream = try RingStream(pipe: pipe, chunkSize: 1024, depth: 4)
        var buf = [UInt8](repeating: 0, count: 1024)
        var totalBytes = 0
        for _ in 0..<16 {
            let n = try buf.withUnsafeMutableBytes { try stream.read(into: $0, timeoutMs: 2000) }
            #expect(n == 1024)
            totalBytes += n
        }
        #expect(totalBytes == 16 * 1024)
        stream.stop()
        stream.stop() // idempotent
    }

    @Test("loadFirmwarePakfwFile rejects invalid .pakfw before touching USB")
    func loadFirmwarePakfwFileRejectsInvalidBeforeUSB() throws {
        let tmpDir = FileManager.default.temporaryDirectory
        let cases: [(String, String)] = [
            ("empty", ""),
            ("missing-personality", "40 a0 7f92 0000 0001 01\n"),
            ("bad-hex", "40 a0 7f92 0000 0001 zz\n40 a4 00a1 0000 0000\nc0 a9 0000 0000 0008\n"),
            ("vendor-a2", "40 a2 0000 0000 0001 00\n40 a4 00a1 0000 0000\nc0 a9 0000 0000 0008\n"),
        ]
        for (name, content) in cases {
            let url = tmpDir.appendingPathComponent("pakon-invalid-\(name)-\(UUID().uuidString).pakfw")
            defer { try? FileManager.default.removeItem(at: url) }
            try content.write(to: url, atomically: true, encoding: .utf8)
            do {
                try USBDevice.loadFirmwarePakfwFile(url)
                Issue.record("Expected loadFirmwarePakfwFile to throw for case '\(name)'")
            } catch let e as USBError {
                if case .firmware = e {
                    // Expected: rejected during strict parsing before touching USB.
                } else {
                    Issue.record("Expected USBError.firmware for case '\(name)', got \(e)")
                }
            }
        }
    }
}
