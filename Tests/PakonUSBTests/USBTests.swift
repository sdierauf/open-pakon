import Foundation
import IOKit
import IOKit.usb
import Testing
import CPakonIOKit
import PakonUSB
import PakonProto

private struct SendableBytePointer: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<UInt8>
}

private final class MockAsyncBulkPipe: AsyncBulkPipe, @unchecked Sendable {
    let maxPacketSize: Int = 512
    private let lock = NSLock()
    private var stopFlag = false
    private var pending: [(Int, UnsafeMutablePointer<UInt8>, Int, (AsyncReadCompletion) -> Void)] = []
    private let queue = DispatchQueue(label: "pakon.test.mock-pipe", qos: .userInitiated)
    private var counter = 0

    func startAsync() throws(USBError) {}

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
        onComplete: @escaping @Sendable (AsyncReadCompletion) -> Void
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

        let ptrBox = SendableBytePointer(pointer: pointer)
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stopped = self.stopFlag
            self.pending.removeAll { $0.0 == bufferIndex }
            self.lock.unlock()
            guard !stopped else { return }
            let fill = UInt8(seq & 0xFF)
            ptrBox.pointer.update(repeating: fill, count: length)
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
            } catch .firmware {
                // Expected: rejected during strict parsing before touching USB.
            } catch {
                Issue.record("Expected USBError.firmware for case '\(name)', got \(error)")
            }
        }
    }

    @Test("USBError.cancelled is distinct from USBError.timeout")
    func usbErrorCancelledDistinctFromTimeout() {
        #expect(USBError.cancelled != USBError.timeout)
        #expect(USBError.cancelled.localizedDescription != USBError.timeout.localizedDescription)
    }

    @Test("RingStream enforces deadline on continuous zero-length packets")
    func ringStreamZLPDeadline() throws {
        final class ZLPPipe: AsyncBulkPipe, @unchecked Sendable {
            let maxPacketSize: Int = 512
            private let lock = NSLock()
            private var stopped = false
            private let queue = DispatchQueue(label: "pakon.test.zlp-pipe")
            func startAsync() throws(USBError) {}
            func stopAsync() {
                lock.lock()
                stopped = true
                lock.unlock()
            }
            func abortPipe() { stopAsync() }
            func clearHalt() {}
            func submitRead(bufferIndex: Int, pointer: UnsafeMutablePointer<UInt8>, length: Int, timeoutMs: UInt32, onComplete: @escaping @Sendable (AsyncReadCompletion) -> Void) -> USBError? {
                lock.lock()
                let isStopped = stopped
                lock.unlock()
                if isStopped { return .cancelled }
                queue.asyncAfter(deadline: .now() + .milliseconds(5)) {
                    onComplete(AsyncReadCompletion(bufferIndex: bufferIndex, status: nil, actualLength: 0))
                }
                return nil
            }
        }
        let pipe = ZLPPipe()
        let stream = try RingStream(pipe: pipe, chunkSize: 512, depth: 1)
        defer { stream.stop() }
        var buf = [UInt8](repeating: 0, count: 512)
        let start = Date()
        #expect(throws: USBError.timeout) {
            _ = try buf.withUnsafeMutableBytes { try stream.read(into: $0, timeoutMs: 80) }
        }
        #expect(Date().timeIntervalSince(start) < 2.0)
    }

    @Test("RingStream propagates submitRead .noDevice error immediately")
    func ringStreamResubmitErrorPropagates() throws {
        final class FailResubmitPipe: AsyncBulkPipe, @unchecked Sendable {
            let maxPacketSize: Int = 512
            private let lock = NSLock()
            private var submissions = 0
            private let queue = DispatchQueue(label: "pakon.test.fail-resubmit")
            func startAsync() throws(USBError) {}
            func stopAsync() {}
            func abortPipe() {}
            func clearHalt() {}
            func submitRead(bufferIndex: Int, pointer: UnsafeMutablePointer<UInt8>, length: Int, timeoutMs: UInt32, onComplete: @escaping @Sendable (AsyncReadCompletion) -> Void) -> USBError? {
                lock.lock()
                submissions += 1
                let count = submissions
                lock.unlock()
                if count == 1 {
                    // Deliver empty timeout so RingStream tries to resubmit immediately with actual == 0
                    queue.async {
                        onComplete(AsyncReadCompletion(bufferIndex: bufferIndex, status: .timeout, actualLength: 0))
                    }
                    return nil
                }
                return .noDevice
            }
        }
        let pipe = FailResubmitPipe()
        let stream = try RingStream(pipe: pipe, chunkSize: 512, depth: 1)
        defer { stream.stop() }
        var buf = [UInt8](repeating: 0, count: 512)
        #expect(throws: USBError.noDevice) {
            _ = try buf.withUnsafeMutableBytes { try stream.read(into: $0, timeoutMs: 2000) }
        }
    }

    @Test("RingStream discards stale completion from pre-drain epoch")
    func ringStreamEpochDiscardsStaleCompletion() throws {
        final class EpochPipe: AsyncBulkPipe, @unchecked Sendable {
            let maxPacketSize: Int = 512
            private let lock = NSLock()
            private var submissions = 0
            private var staleCallback: (@Sendable (AsyncReadCompletion) -> Void)?
            private let queue = DispatchQueue(label: "pakon.test.epoch-pipe")
            func startAsync() throws(USBError) {}
            func stopAsync() {}
            func abortPipe() {}
            func clearHalt() {}
            func submitRead(bufferIndex: Int, pointer: UnsafeMutablePointer<UInt8>, length: Int, timeoutMs: UInt32, onComplete: @escaping @Sendable (AsyncReadCompletion) -> Void) -> USBError? {
                lock.lock()
                submissions += 1
                let count = submissions
                lock.unlock()
                if count == 1 {
                    // First URB stalls with 0 bytes so drainPending() runs and increments generation
                    queue.async {
                        onComplete(AsyncReadCompletion(bufferIndex: bufferIndex, status: .stall, actualLength: 0))
                    }
                    return nil
                }
                let ptrBox = SendableBytePointer(pointer: pointer)
                if count == 2 {
                    // Capture callback and fire it later as a stale pre-drain/old-gen completion
                    staleCallback = onComplete
                    queue.asyncAfter(deadline: .now() + .milliseconds(10)) {
                        ptrBox.pointer.update(repeating: 0xAA, count: 8)
                        onComplete(AsyncReadCompletion(bufferIndex: bufferIndex, status: .stall, actualLength: 0))
                    }
                    return nil
                }
                queue.asyncAfter(deadline: .now() + .milliseconds(25)) {
                    ptrBox.pointer.update(repeating: 0x42, count: 16)
                    onComplete(AsyncReadCompletion(bufferIndex: bufferIndex, status: nil, actualLength: 16))
                }
                return nil
            }
            func fireStale() {
                staleCallback?(AsyncReadCompletion(bufferIndex: 0, status: .noDevice, actualLength: 0))
            }
        }
        let pipe = EpochPipe()
        let stream = try RingStream(pipe: pipe, chunkSize: 512, depth: 1)
        defer { stream.stop() }
        var buf = [UInt8](repeating: 0, count: 64)
        #expect(throws: USBError.stall) {
            _ = try buf.withUnsafeMutableBytes { try stream.read(into: $0, timeoutMs: 2000) }
        }
        // Second read triggers another stall -> drainPending() bumps epoch again
        #expect(throws: USBError.stall) {
            _ = try buf.withUnsafeMutableBytes { try stream.read(into: $0, timeoutMs: 2000) }
        }
        // Late callback from generation 1 must be ignored
        pipe.fireStale()
        let n = try buf.withUnsafeMutableBytes { try stream.read(into: $0, timeoutMs: 2000) }
        #expect(n == 16)
        #expect(Array(buf[0..<16]) == [UInt8](repeating: 0x42, count: 16))
    }

    @Test("RingStream copies stall leftover into owned buffer safe across slot recycle")
    func ringStreamStallLeftoverSurvivesBufferOverwrite() throws {
        final class StallOverwritePipe: AsyncBulkPipe, @unchecked Sendable {
            let maxPacketSize: Int = 512
            private let lock = NSLock()
            private var savedPtr: UnsafeMutablePointer<UInt8>?
            private var submissions = 0
            private let queue = DispatchQueue(label: "pakon.test.stall-overwrite")
            func startAsync() throws(USBError) {}
            func stopAsync() {}
            func abortPipe() {
                lock.lock()
                let ptr = savedPtr
                lock.unlock()
                // Simulate DMA recycling / overwriting the slot buffer during drainPending()
                ptr?.update(repeating: 0xEE, count: 32)
            }
            func clearHalt() {}
            func submitRead(bufferIndex: Int, pointer: UnsafeMutablePointer<UInt8>, length: Int, timeoutMs: UInt32, onComplete: @escaping @Sendable (AsyncReadCompletion) -> Void) -> USBError? {
                lock.lock()
                submissions += 1
                let count = submissions
                savedPtr = pointer
                lock.unlock()
                if count == 1 {
                    let payload: [UInt8] = Array(10..<30) // 20 bytes
                    _ = payload.withUnsafeBytes { memcpy(pointer, $0.baseAddress!, payload.count) }
                    queue.async {
                        onComplete(AsyncReadCompletion(bufferIndex: bufferIndex, status: .stall, actualLength: payload.count))
                    }
                    return nil
                }
                return nil
            }
        }
        let pipe = StallOverwritePipe()
        let stream = try RingStream(pipe: pipe, chunkSize: 512, depth: 1)
        defer { stream.stop() }
        var buf1 = [UInt8](repeating: 0, count: 8)
        let n1 = try buf1.withUnsafeMutableBytes { try stream.read(into: $0, timeoutMs: 2000) }
        #expect(n1 == 8)
        #expect(buf1 == Array(10..<18))
        var buf2 = [UInt8](repeating: 0, count: 32)
        let n2 = try buf2.withUnsafeMutableBytes { try stream.read(into: $0, timeoutMs: 2000) }
        #expect(n2 == 12)
        #expect(Array(buf2[0..<12]) == Array(18..<30))
        #expect(throws: USBError.stall) {
            _ = try buf2.withUnsafeMutableBytes { try stream.read(into: $0, timeoutMs: 2000) }
        }
    }

    @Test("waitForWarm predicate excludes pre-existing warm devices and ignores cold devices")
    func warmDeviceKeyExclusionPredicate() {
        let cold = DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.coldPid, bus: "0x00100000", address: 2, devClass: 0, version: 0)
        let warm1 = DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.warmPid, bus: "0x00100000", address: 3, devClass: 0, version: 0)
        let warm2 = DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.warmPid, bus: "0x00200000", address: 4, devClass: 0, version: 0)
        let f235 = DevInfo(vid: PakonUSBIDs.vid, pid: 0x35F2, bus: "0x00300000", address: 5, devClass: 0, version: 0)

        let preExisting = USBDevice.warmDeviceKeys(in: [cold, warm1, f235])
        #expect(preExisting == Set(["0x00100000:3"]))
        #expect(!USBDevice.hasNewWarmDevice(in: [cold, warm1, f235], excludingKeys: preExisting))
        #expect(USBDevice.hasNewWarmDevice(in: [warm1, warm2], excludingKeys: preExisting))
        #expect(USBDevice.hasNewWarmDevice(in: [warm1], excludingKeys: []))
        #expect(!USBDevice.hasNewWarmDevice(in: [cold, f235], excludingKeys: []))
    }

    @Test("IOKit matching dictionary nests idVendor/idProduct under IOPropertyMatch")
    func iokitMatchingDictionaryStructureAndLiveRoundTrip() throws {
        // VID-only dictionary (used by pakon_usb_list and hotplug notifications)
        let vidOnly = try #require(pakon_usb_create_match_dict(PakonUSBIDs.vid, false, 0) as NSDictionary?)
        #expect(vidOnly[kIOProviderClassKey] as? String == kIOUSBDeviceClassName)
        #expect(vidOnly[kUSBVendorID] == nil)
        #expect(vidOnly[kUSBProductID] == nil)
        let vidOnlyProps = try #require(vidOnly[kIOPropertyMatchKey] as? NSDictionary)
        #expect((vidOnlyProps[kUSBVendorID] as? NSNumber)?.intValue == Int(PakonUSBIDs.vid))
        #expect(vidOnlyProps[kUSBProductID] == nil)

        // VID+PID dictionaries (used by pakon_usb_open) — verify high-bit uint16 PIDs do not sign-extend
        for pid in [PakonUSBIDs.coldPid, PakonUSBIDs.warmPid] {
            let vidPid = try #require(pakon_usb_create_match_dict(PakonUSBIDs.vid, true, pid) as NSDictionary?)
            #expect(vidPid[kIOProviderClassKey] as? String == kIOUSBDeviceClassName)
            #expect(vidPid[kUSBVendorID] == nil)
            #expect(vidPid[kUSBProductID] == nil)
            let props = try #require(vidPid[kIOPropertyMatchKey] as? NSDictionary)
            #expect((props[kUSBVendorID] as? NSNumber)?.intValue == Int(PakonUSBIDs.vid))
            #expect((props[kUSBProductID] as? NSNumber)?.intValue == Int(pid))
        }

        // If any IOUSBDevice exists on this host, verify pakon_usb_create_match_dict actually
        // matches it via IOServiceGetMatchingServices for both VID-only and VID+PID queries.
        var allIter: io_iterator_t = IO_OBJECT_NULL
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOUSBDeviceClassName), &allIter) == KERN_SUCCESS,
           allIter != IO_OBJECT_NULL {
            defer { IOObjectRelease(allIter) }
            while case let svc = IOIteratorNext(allIter), svc != IO_OBJECT_NULL {
                defer { IOObjectRelease(svc) }
                guard let vidNum = IORegistryEntryCreateCFProperty(svc, kUSBVendorID as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber,
                      let pidNum = IORegistryEntryCreateCFProperty(svc, kUSBProductID as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber,
                      (0...Int(UInt16.max)).contains(vidNum.intValue),
                      (0...Int(UInt16.max)).contains(pidNum.intValue) else {
                    continue
                }
                let vid = UInt16(vidNum.intValue)
                let pid = UInt16(pidNum.intValue)

                for filterPid in [false, true] {
                    let match = try #require(pakon_usb_create_match_dict(vid, filterPid, pid))
                    var matchIter: io_iterator_t = IO_OBJECT_NULL
                    let kr = IOServiceGetMatchingServices(kIOMainPortDefault, match, &matchIter)
                    #expect(kr == KERN_SUCCESS)
                    #expect(matchIter != IO_OBJECT_NULL)
                    var count = 0
                    if matchIter != IO_OBJECT_NULL {
                        defer { IOObjectRelease(matchIter) }
                        while case let m = IOIteratorNext(matchIter), m != IO_OBJECT_NULL {
                            count += 1
                            IOObjectRelease(m)
                        }
                    }
                    #expect(count >= 1)
                }
                break
            }
        }
    }

    @Test("IOKit pakon_usb_resolve_bulk_read zeroes actual length on timeout and other errors")
    func iokitResolveBulkReadZeroesActualOnError() {
        let usbTransactionTimeout = Int32(bitPattern: 0xe0004051) // kIOUSBTransactionTimeout
        let usbPipeStalled = Int32(bitPattern: 0xe000404f) // kIOUSBPipeStalled
        let cases: [(Int32, pakon_usb_status_t)] = [
            (usbTransactionTimeout, PAKON_USB_TIMEOUT),
            (kIOReturnTimeout, PAKON_USB_TIMEOUT),
            (kIOReturnAborted, PAKON_USB_CANCELLED),
            (usbPipeStalled, PAKON_USB_STALL),
            (kIOReturnNoDevice, PAKON_USB_DISCONNECTED),
            (kIOReturnError, PAKON_USB_ERROR),
        ]
        func decodeCString(_ buf: [CChar]) -> String {
            let len = buf.firstIndex(of: 0) ?? buf.count
            return String(decoding: buf.prefix(len).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        for (iokitRet, expectedStatus) in cases {
            var actual: UInt32 = 999
            var errBuf = [CChar](repeating: 0, count: 128)
            // ReadPipeTO leaves `size` equal to the requested buffer length on error.
            let st = pakon_usb_resolve_bulk_read(iokitRet, PakonUSBIDs.epCmdIn, 512, &actual, &errBuf, errBuf.count)
            #expect(st == expectedStatus)
            #expect(actual == 0)
            #expect(!decodeCString(errBuf).isEmpty)
        }

        // Success propagates the reported transferred byte count and clears any stale error text.
        var actual: UInt32 = 0
        var errBuf = [CChar](repeating: CChar(UInt8(ascii: "x")), count: 128)
        errBuf[127] = 0
        let ok = pakon_usb_resolve_bulk_read(kIOReturnSuccess, PakonUSBIDs.epCmdIn, 4, &actual, &errBuf, errBuf.count)
        #expect(ok == PAKON_USB_OK)
        #expect(actual == 4)
        #expect(decodeCString(errBuf).isEmpty)

        // Null-pointer safety for optional out_actual_len / err_buf and nil handle on pakon_usb_bulk_read.
        #expect(pakon_usb_resolve_bulk_read(usbTransactionTimeout, PakonUSBIDs.epCmdIn, 512, nil, nil, 0) == PAKON_USB_TIMEOUT)
        #expect(pakon_usb_resolve_bulk_read(kIOReturnSuccess, PakonUSBIDs.epCmdIn, 4, nil, nil, 0) == PAKON_USB_OK)
        var nilHandleActual: UInt32 = 77
        #expect(pakon_usb_bulk_read(nil, PakonUSBIDs.epCmdIn, nil, 64, 100, &nilHandleActual, nil, 0) == PAKON_USB_NO_DEVICE)
        #expect(nilHandleActual == 0)
    }

    @Test("IOKit USBDevice.list() and USBHotplugMonitor succeed cleanly")
    func iokitEnumerateAndMonitorLifecycle() throws {
        let devices = try USBDevice.list()
        for dev in devices {
            #expect(dev.vid == PakonUSBIDs.vid)
        }
        let monitor = USBHotplugMonitor {}
        #expect(monitor.isActive)
    }
}
