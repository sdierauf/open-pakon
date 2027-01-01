import Foundation

/// Zero-copy sequential and indexed little-endian binary reader over an `UnsafeRawBufferPointer`.
public struct BinarySpanReader {
    private let buffer: UnsafeRawBufferPointer
    public private(set) var offset: Int = 0

    public init(_ buffer: UnsafeRawBufferPointer) {
        self.buffer = buffer
    }

    public var count: Int { buffer.count }
    public var remaining: Int { buffer.count - offset }
    public var isAtEnd: Bool { offset == buffer.count }

    @discardableResult
    public mutating func seek(to newOffset: Int) -> Bool {
        guard newOffset >= 0 && newOffset <= buffer.count else { return false }
        offset = newOffset
        return true
    }

    public mutating func readLE<T: FixedWidthInteger>(_ type: T.Type = T.self) -> T? {
        let size = MemoryLayout<T>.size
        guard size <= buffer.count - offset else { return nil }
        let raw = buffer.loadUnaligned(fromByteOffset: offset, as: T.self)
        offset += size
        return T(littleEndian: raw)
    }

    public func loadLE<T: FixedWidthInteger>(_ type: T.Type = T.self, at byteOffset: Int) -> T? {
        let size = MemoryLayout<T>.size
        guard byteOffset >= 0, byteOffset <= buffer.count, size <= buffer.count - byteOffset else { return nil }
        return T(littleEndian: buffer.loadUnaligned(fromByteOffset: byteOffset, as: T.self))
    }

    public mutating func readFloatLE() -> Float? {
        readLE(UInt32.self).map(Float.init(bitPattern:))
    }

    public func loadFloatLE(at byteOffset: Int) -> Float? {
        loadLE(UInt32.self, at: byteOffset).map(Float.init(bitPattern:))
    }

    public mutating func readDoubleLE() -> Double? {
        readLE(UInt64.self).map(Double.init(bitPattern:))
    }

    public mutating func readDoublesLE(count: Int) -> [Double]? {
        guard count >= 0 else { return nil }
        let (byteCount, overflow) = count.multipliedReportingOverflow(by: MemoryLayout<UInt64>.size)
        guard !overflow, byteCount <= buffer.count - offset else { return nil }
        var out = [Double]()
        out.reserveCapacity(count)
        for i in 0..<count {
            let bits = buffer.loadUnaligned(fromByteOffset: offset + i * 8, as: UInt64.self).littleEndian
            out.append(Double(bitPattern: bits))
        }
        offset += byteCount
        return out
    }

    public mutating func consumeExact(_ expected: [UInt8]) -> Bool {
        guard expected.count <= buffer.count - offset else { return false }
        for i in 0..<expected.count {
            if buffer[offset + i] != expected[i] { return false }
        }
        offset += expected.count
        return true
    }

    public static func withBytes<R>(
        _ data: Data,
        _ body: (inout BinarySpanReader) throws -> R
    ) rethrows -> R {
        try data.withUnsafeBytes { raw in
            var reader = BinarySpanReader(raw)
            return try body(&reader)
        }
    }

    public static func withBytes<R>(
        _ bytes: [UInt8],
        _ body: (inout BinarySpanReader) throws -> R
    ) rethrows -> R {
        try bytes.withUnsafeBytes { raw in
            var reader = BinarySpanReader(raw)
            return try body(&reader)
        }
    }
}
