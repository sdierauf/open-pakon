import Foundation

public struct AsyncReadCompletion: Sendable {
    public let bufferIndex: Int
    public let status: USBError?
    public let actualLength: Int
    public let cancelledWithPartial: Bool
    public let generation: UInt64

    public init(bufferIndex: Int, status: USBError?, actualLength: Int, cancelledWithPartial: Bool = false, generation: UInt64 = 0) {
        self.bufferIndex = bufferIndex
        self.status = status
        self.actualLength = actualLength
        self.cancelledWithPartial = cancelledWithPartial
        self.generation = generation
    }
}

/// Abstract pipe backend so RingStream can be driven by IOKit or a unit-test mock.
public protocol AsyncBulkPipe: AnyObject {
    var maxPacketSize: Int { get }
    func startAsync() throws
    func stopAsync()
    func submitRead(bufferIndex: Int, pointer: UnsafeMutablePointer<UInt8>, length: Int, timeoutMs: UInt32, onComplete: @escaping (AsyncReadCompletion) -> Void) -> USBError?
    func abortPipe()
    func clearHalt()
}

public final class RingStream: @unchecked Sendable {
    private final class SlotBuffer: @unchecked Sendable {
        let raw: UnsafeMutableRawBufferPointer
        let basePointer: UnsafeMutablePointer<UInt8>

        init(byteCount: Int) {
            let buf = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: MemoryLayout<UInt8>.alignment)
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            self.raw = buf
            self.basePointer = buf.baseAddress!.assumingMemoryBound(to: UInt8.self)
        }

        deinit {
            raw.deallocate()
        }
    }

    struct Leftover {
        var bufferIndex: Int
        var pos: Int
        var len: Int
        var pendingErr: USBError?
        var ownedData: [UInt8]? = nil
    }

    private let pipe: AsyncBulkPipe
    private let alignedChunk: Int
    private let depth: Int
    private let cond = NSCondition()

    private var buffers: [SlotBuffer] = []
    private var slotBusy: [Bool] = []
    private var pendingCount = 0
    private var completions: [AsyncReadCompletion] = []
    private var completionHead = 0
    private var leftover: Leftover? = nil
    private var started = false
    private var draining = false
    private var generation: UInt64 = 0

    public init(pipe: AsyncBulkPipe, chunkSize: Int, depth: Int = PakonUSBIDs.defaultRingDepth) throws {
        self.pipe = pipe
        self.alignedChunk = max(USBPolicy.alignChunkSize(chunkSize, maxPacketSize: pipe.maxPacketSize), 1)
        self.depth = max(depth, 1)

        try pipe.startAsync()
        self.buffers = (0..<self.depth).map { _ in
            SlotBuffer(byteCount: self.alignedChunk)
        }
        self.slotBusy = Array(repeating: false, count: self.depth)
        self.completions.reserveCapacity(self.depth * 2)
        self.started = true

        do {
            try refill(timeoutMs: 5000)
        } catch {
            stop()
            throw error
        }
    }

    deinit {
        stop()
        buffers.removeAll()
    }

    private func submitClaimedSlot(_ idx: Int, buffer: SlotBuffer, generation gen: UInt64, timeoutMs: UInt32) -> USBError? {
        pipe.submitRead(bufferIndex: idx, pointer: buffer.basePointer, length: alignedChunk, timeoutMs: timeoutMs, onComplete: { [weak self, buffer] comp in
            withExtendedLifetime(buffer) {
                guard let self = self else { return }
                self.cond.lock()
                self.pendingCount = max(0, self.pendingCount - 1)
                if gen == self.generation && !self.draining {
                    self.completions.append(AsyncReadCompletion(
                        bufferIndex: comp.bufferIndex,
                        status: comp.status,
                        actualLength: comp.actualLength,
                        cancelledWithPartial: comp.cancelledWithPartial,
                        generation: gen
                    ))
                }
                self.cond.broadcast()
                self.cond.unlock()
            }
        })
    }

    private func submitSlot(_ idx: Int, timeoutMs: UInt32) -> USBError? {
        cond.lock()
        guard started else {
            cond.unlock()
            return .usb("image stream stopped")
        }
        slotBusy[idx] = true
        pendingCount += 1
        let gen = generation
        cond.unlock()

        if let err = submitClaimedSlot(idx, buffer: buffers[idx], generation: gen, timeoutMs: timeoutMs) {
            cond.lock()
            slotBusy[idx] = false
            pendingCount = max(0, pendingCount - 1)
            cond.unlock()
            return err
        }
        return nil
    }

    private func refill(timeoutMs: UInt32) throws {
        var toSubmit: [Int] = []
        toSubmit.reserveCapacity(depth)
        cond.lock()
        guard started else {
            cond.unlock()
            throw USBError.usb("image stream stopped")
        }
        let gen = generation
        for idx in 0..<depth where !slotBusy[idx] {
            slotBusy[idx] = true
            pendingCount += 1
            toSubmit.append(idx)
        }
        cond.unlock()

        if toSubmit.isEmpty { return }
        for (offset, idx) in toSubmit.enumerated() {
            if let err = submitClaimedSlot(idx, buffer: buffers[idx], generation: gen, timeoutMs: timeoutMs) {
                cond.lock()
                for rem in toSubmit[offset...] {
                    slotBusy[rem] = false
                    pendingCount = max(0, pendingCount - 1)
                }
                cond.unlock()
                throw err
            }
        }
    }

    private func releaseSlot(_ idx: Int) {
        cond.lock()
        if idx >= 0 && idx < slotBusy.count {
            slotBusy[idx] = false
        }
        cond.unlock()
    }

    private func setLeftover(_ lo: Leftover?) {
        cond.lock()
        if started {
            leftover = lo
        }
        cond.unlock()
    }

    private func drainPending(timeoutMs: UInt32 = PakonUSBIDs.drainTimeoutMs) {
        cond.lock()
        generation &+= 1
        draining = true
        cond.unlock()
        pipe.abortPipe()
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        cond.lock()
        while pendingCount > 0 {
            if !cond.wait(until: deadline) {
                break
            }
        }
        if pendingCount == 0 {
            for i in 0..<slotBusy.count { slotBusy[i] = false }
        } else {
            for i in completionHead..<completions.count {
                let idx = completions[i].bufferIndex
                if idx >= 0 && idx < slotBusy.count {
                    slotBusy[idx] = false
                }
            }
        }
        completions.removeAll(keepingCapacity: true)
        completionHead = 0
        draining = false
        cond.unlock()
    }

    public func stop() {
        cond.lock()
        guard started else {
            cond.unlock()
            return
        }
        started = false
        leftover = nil
        cond.broadcast()
        cond.unlock()
        drainPending()
        pipe.stopAsync()
    }

    public func read(into dst: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int {
        cond.lock()
        guard started else {
            cond.unlock()
            throw USBError.usb("image stream stopped")
        }
        if dst.isEmpty {
            cond.unlock()
            return 0
        }
        let currentLeftover = leftover
        leftover = nil
        cond.unlock()

        if var lo = currentLeftover {
            let avail = lo.len - lo.pos
            let take = min(avail, dst.count)
            if take > 0, let dstBase = dst.baseAddress {
                if let owned = lo.ownedData {
                    _ = owned.withUnsafeBytes { src in
                        memcpy(dstBase, src.baseAddress!.advanced(by: lo.pos), take)
                    }
                } else if let src = buffers[lo.bufferIndex].raw.baseAddress {
                    memcpy(dstBase, src.advanced(by: lo.pos), take)
                }
            }
            lo.pos += take
            if lo.pos < lo.len {
                setLeftover(lo)
                return take
            }
            let pendingErr = lo.pendingErr
            let slotIdx = lo.bufferIndex
            if let err = pendingErr {
                if take > 0 {
                    // Defer throwing until next read if caller already received bytes,
                    // storing an empty leftover with pendingErr so the next read surfaces it.
                    setLeftover(Leftover(bufferIndex: slotIdx, pos: 0, len: 0, pendingErr: err))
                    return take
                }
                throw err
            }
            releaseSlot(slotIdx)
            if let err = submitSlot(slotIdx, timeoutMs: timeoutMs) {
                if take > 0 {
                    setLeftover(Leftover(bufferIndex: slotIdx, pos: 0, len: 0, pendingErr: err))
                    return take
                }
                throw err
            }
            return take
        }

        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while true {
            do {
                try refill(timeoutMs: timeoutMs)
            } catch {
                cond.lock()
                let hasCompleted = completionHead < completions.count
                let isStarted = started
                cond.unlock()
                if !isStarted {
                    throw USBError.usb("image stream stopped")
                }
                if !hasCompleted {
                    throw error
                }
            }

            cond.lock()
            while completionHead >= completions.count {
                guard started else {
                    cond.unlock()
                    throw USBError.usb("image stream stopped")
                }
                if !cond.wait(until: deadline) {
                    cond.unlock()
                    // Timeout does NOT cancel pending URBs so the pipeline stays warm.
                    throw USBError.timeout
                }
            }
            let comp = completions[completionHead]
            completionHead += 1
            if completionHead == completions.count {
                completions.removeAll(keepingCapacity: true)
                completionHead = 0
            } else if completionHead >= 64 && completionHead * 2 >= completions.count {
                completions.removeFirst(completionHead)
                completionHead = 0
            }
            cond.unlock()

            let idx = comp.bufferIndex
            let actual = min(comp.actualLength, alignedChunk)

            if comp.status == nil {
                if actual == 0 {
                    // ZLP: resubmit and keep waiting up to deadline
                    releaseSlot(idx)
                    if let err = submitSlot(idx, timeoutMs: timeoutMs) { throw err }
                    if Date() >= deadline {
                        throw USBError.timeout
                    }
                    continue
                }
                let take = min(actual, dst.count)
                if let src = buffers[idx].raw.baseAddress, let dstBase = dst.baseAddress {
                    memcpy(dstBase, src, take)
                }
                if take < actual {
                    setLeftover(Leftover(bufferIndex: idx, pos: take, len: actual, pendingErr: nil))
                } else {
                    releaseSlot(idx)
                    if let err = submitSlot(idx, timeoutMs: timeoutMs) {
                        if take > 0 {
                            setLeftover(Leftover(bufferIndex: idx, pos: 0, len: 0, pendingErr: err))
                            return take
                        }
                        throw err
                    }
                }
                return take
            }

            if comp.cancelledWithPartial && actual > 0 {
                let take = min(actual, dst.count)
                if let src = buffers[idx].raw.baseAddress, let dstBase = dst.baseAddress {
                    memcpy(dstBase, src, take)
                }
                if take < actual {
                    setLeftover(Leftover(bufferIndex: idx, pos: take, len: actual, pendingErr: nil))
                } else {
                    releaseSlot(idx)
                    if let err = submitSlot(idx, timeoutMs: timeoutMs) {
                        if take > 0 {
                            setLeftover(Leftover(bufferIndex: idx, pos: 0, len: 0, pendingErr: err))
                            return take
                        }
                        throw err
                    }
                }
                return take
            }

            if comp.status == .stall {
                var stallBytes: [UInt8]? = nil
                if actual > 0, let src = buffers[idx].raw.baseAddress {
                    stallBytes = Array(UnsafeBufferPointer(start: src.assumingMemoryBound(to: UInt8.self), count: actual))
                }
                drainPending()
                pipe.clearHalt()
                if let bytes = stallBytes {
                    let take = min(bytes.count, dst.count)
                    if take > 0, let dstBase = dst.baseAddress {
                        _ = bytes.withUnsafeBytes { src in
                            memcpy(dstBase, src.baseAddress!, take)
                        }
                    }
                    setLeftover(Leftover(bufferIndex: idx, pos: take, len: bytes.count, pendingErr: .stall, ownedData: bytes))
                    return take
                }
                throw USBError.stall
            }

            if comp.status == .timeout {
                if actual > 0 {
                    let take = min(actual, dst.count)
                    if let src = buffers[idx].raw.baseAddress, let dstBase = dst.baseAddress {
                        memcpy(dstBase, src, take)
                    }
                    if take < actual {
                        setLeftover(Leftover(bufferIndex: idx, pos: take, len: actual, pendingErr: nil))
                    } else {
                        releaseSlot(idx)
                        if let err = submitSlot(idx, timeoutMs: timeoutMs) {
                            if take > 0 {
                                setLeftover(Leftover(bufferIndex: idx, pos: 0, len: 0, pendingErr: err))
                                return take
                            }
                            throw err
                        }
                    }
                    return take
                }
                releaseSlot(idx)
                if let err = submitSlot(idx, timeoutMs: timeoutMs) {
                    throw err
                }
                if Date() >= deadline {
                    throw USBError.timeout
                }
                continue
            }

            let err = comp.status ?? .usb("unknown async read error")
            drainPending()
            throw err
        }
    }
}
