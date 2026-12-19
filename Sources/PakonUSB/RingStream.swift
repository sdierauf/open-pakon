import Foundation
import CPakonIOKit

public struct AsyncReadCompletion: Sendable {
    public let bufferIndex: Int
    public let status: USBError?
    public let actualLength: Int
    public let cancelledWithPartial: Bool

    public init(bufferIndex: Int, status: USBError?, actualLength: Int, cancelledWithPartial: Bool = false) {
        self.bufferIndex = bufferIndex
        self.status = status
        self.actualLength = actualLength
        self.cancelledWithPartial = cancelledWithPartial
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
    struct Leftover {
        var bufferIndex: Int
        var pos: Int
        var len: Int
        var pendingErr: USBError?
    }

    private let pipe: AsyncBulkPipe
    private let alignedChunk: Int
    private let depth: Int
    private let lock = NSLock()
    private let cond = NSCondition()

    private var buffers: [UnsafeMutableBufferPointer<UInt8>] = []
    private var slotBusy: [Bool] = []
    private var refillScratch: [Int] = []
    private var pendingCount = 0
    private var completions: [AsyncReadCompletion] = []
    private var completionHead = 0
    private var leftover: Leftover? = nil
    private var started = false
    private var draining = false

    public init(pipe: AsyncBulkPipe, chunkSize: Int, depth: Int = PakonUSBIDs.defaultRingDepth) throws {
        self.pipe = pipe
        self.alignedChunk = USBPolicy.alignChunkSize(chunkSize, maxPacketSize: pipe.maxPacketSize)
        self.depth = max(depth, 1)

        try pipe.startAsync()
        self.buffers = (0..<self.depth).map { _ in
            let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: self.alignedChunk)
            ptr.initialize(repeating: 0, count: self.alignedChunk)
            return UnsafeMutableBufferPointer(start: ptr, count: self.alignedChunk)
        }
        self.slotBusy = Array(repeating: false, count: self.depth)
        self.refillScratch.reserveCapacity(self.depth)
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
        for b in buffers {
            b.baseAddress?.deallocate()
        }
        buffers.removeAll()
    }

    private func submitClaimedSlot(_ idx: Int, pointer ptr: UnsafeMutablePointer<UInt8>, timeoutMs: UInt32) -> USBError? {
        pipe.submitRead(bufferIndex: idx, pointer: ptr, length: alignedChunk, timeoutMs: timeoutMs, onComplete: { [weak self] comp in
            guard let self = self else { return }
            self.cond.lock()
            self.pendingCount = max(0, self.pendingCount - 1)
            self.completions.append(comp)
            self.cond.broadcast()
            self.cond.unlock()
        })
    }

    private func submitSlot(_ idx: Int, timeoutMs: UInt32) -> USBError? {
        guard let ptr = buffers[idx].baseAddress else { return .usb("null buffer") }
        cond.lock()
        slotBusy[idx] = true
        pendingCount += 1
        cond.unlock()

        if let err = submitClaimedSlot(idx, pointer: ptr, timeoutMs: timeoutMs) {
            cond.lock()
            slotBusy[idx] = false
            pendingCount = max(0, pendingCount - 1)
            cond.unlock()
            return err
        }
        return nil
    }

    private func refill(timeoutMs: UInt32) throws {
        refillScratch.removeAll(keepingCapacity: true)
        cond.lock()
        for idx in 0..<depth where !slotBusy[idx] {
            slotBusy[idx] = true
            pendingCount += 1
            refillScratch.append(idx)
        }
        cond.unlock()

        if refillScratch.isEmpty { return }
        for (offset, idx) in refillScratch.enumerated() {
            guard let ptr = buffers[idx].baseAddress else {
                cond.lock()
                for rem in refillScratch[offset...] {
                    slotBusy[rem] = false
                    pendingCount = max(0, pendingCount - 1)
                }
                cond.unlock()
                throw USBError.usb("null buffer")
            }
            if let err = submitClaimedSlot(idx, pointer: ptr, timeoutMs: timeoutMs) {
                cond.lock()
                for rem in refillScratch[offset...] {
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

    private func drainPending(timeoutMs: UInt32 = PakonUSBIDs.drainTimeoutMs) {
        pipe.abortPipe()
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        cond.lock()
        draining = true
        while pendingCount > 0 {
            if !cond.wait(until: deadline) {
                break
            }
        }
        completions.removeAll(keepingCapacity: true)
        completionHead = 0
        for i in 0..<slotBusy.count { slotBusy[i] = false }
        draining = false
        cond.unlock()
    }

    public func stop() {
        guard started else { return }
        started = false
        leftover = nil
        drainPending()
        pipe.stopAsync()
    }

    public func read(into dst: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int {
        guard started else { throw USBError.usb("image stream stopped") }
        if dst.isEmpty { return 0 }

        if var lo = leftover {
            let avail = lo.len - lo.pos
            let take = min(avail, dst.count)
            if take > 0, let src = buffers[lo.bufferIndex].baseAddress, let dstBase = dst.baseAddress {
                memcpy(dstBase, src.advanced(by: lo.pos), take)
            }
            lo.pos += take
            if lo.pos < lo.len {
                leftover = lo
                return take
            }
            let pendingErr = lo.pendingErr
            let slotIdx = lo.bufferIndex
            leftover = nil
            if let err = pendingErr {
                if take > 0 {
                    // Defer throwing until next read if caller already received bytes,
                    // or wait: if lo had pendingErr and pos == len right now, we return take > 0
                    // and store an empty leftover with pendingErr so the next read surfaces it.
                    leftover = Leftover(bufferIndex: slotIdx, pos: 0, len: 0, pendingErr: err)
                    return take
                }
                throw err
            }
            releaseSlot(slotIdx)
            _ = submitSlot(slotIdx, timeoutMs: timeoutMs)
            return take
        }

        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while true {
            try refill(timeoutMs: timeoutMs)

            cond.lock()
            while completionHead >= completions.count {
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
                    // ZLP: resubmit and keep waiting
                    releaseSlot(idx)
                    if let err = submitSlot(idx, timeoutMs: timeoutMs) { throw err }
                    continue
                }
                let take = min(actual, dst.count)
                if let src = buffers[idx].baseAddress, let dstBase = dst.baseAddress {
                    memcpy(dstBase, src, take)
                }
                if take < actual {
                    leftover = Leftover(bufferIndex: idx, pos: take, len: actual, pendingErr: nil)
                } else {
                    releaseSlot(idx)
                    if let err = submitSlot(idx, timeoutMs: timeoutMs) { throw err }
                }
                return take
            }

            if comp.cancelledWithPartial && actual > 0 {
                let take = min(actual, dst.count)
                if let src = buffers[idx].baseAddress, let dstBase = dst.baseAddress {
                    memcpy(dstBase, src, take)
                }
                if take < actual {
                    leftover = Leftover(bufferIndex: idx, pos: take, len: actual, pendingErr: nil)
                } else {
                    releaseSlot(idx)
                    _ = submitSlot(idx, timeoutMs: timeoutMs)
                }
                return take
            }

            if comp.status == .stall {
                drainPending()
                pipe.clearHalt()
                if actual > 0 {
                    let take = min(actual, dst.count)
                    if let src = buffers[idx].baseAddress, let dstBase = dst.baseAddress {
                        memcpy(dstBase, src, take)
                    }
                    leftover = Leftover(bufferIndex: idx, pos: take, len: actual, pendingErr: .stall)
                    return take
                }
                throw USBError.stall
            }

            if comp.status == .timeout {
                if actual > 0 {
                    let take = min(actual, dst.count)
                    if let src = buffers[idx].baseAddress, let dstBase = dst.baseAddress {
                        memcpy(dstBase, src, take)
                    }
                    if take < actual {
                        leftover = Leftover(bufferIndex: idx, pos: take, len: actual, pendingErr: nil)
                    } else {
                        releaseSlot(idx)
                        _ = submitSlot(idx, timeoutMs: timeoutMs)
                    }
                    return take
                }
                releaseSlot(idx)
                _ = submitSlot(idx, timeoutMs: timeoutMs)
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
