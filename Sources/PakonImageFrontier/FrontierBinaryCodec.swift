import CryptoKit
import Foundation

/// Little-endian binary decoding helpers for FDIA asset blobs.
/// Uses bulk `memcpy` on little-endian hosts (Apple Silicon / x86_64) so loading
/// multi-megabyte tables stays sub-millisecond even in unoptimized Debug builds.
package protocol LittleEndianBinaryDecodable: Sendable {
    static var zeroValue: Self { get }
    static func decodePortableLittleEndian(from base: UnsafeRawPointer, offset: Int) -> Self
}

extension Int16: LittleEndianBinaryDecodable {
    package static var zeroValue: Int16 { 0 }
    @inline(__always)
    package static func decodePortableLittleEndian(from base: UnsafeRawPointer, offset: Int) -> Int16 {
        Int16(bitPattern: base.loadUnaligned(fromByteOffset: offset, as: UInt16.self).littleEndian)
    }
}

extension Int32: LittleEndianBinaryDecodable {
    package static var zeroValue: Int32 { 0 }
    @inline(__always)
    package static func decodePortableLittleEndian(from base: UnsafeRawPointer, offset: Int) -> Int32 {
        Int32(bitPattern: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
    }
}

extension Int64: LittleEndianBinaryDecodable {
    package static var zeroValue: Int64 { 0 }
    @inline(__always)
    package static func decodePortableLittleEndian(from base: UnsafeRawPointer, offset: Int) -> Int64 {
        Int64(bitPattern: base.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian)
    }
}

extension Float: LittleEndianBinaryDecodable {
    package static var zeroValue: Float { 0 }
    @inline(__always)
    package static func decodePortableLittleEndian(from base: UnsafeRawPointer, offset: Int) -> Float {
        Float(bitPattern: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
    }
}

extension Double: LittleEndianBinaryDecodable {
    package static var zeroValue: Double { 0 }
    @inline(__always)
    package static func decodePortableLittleEndian(from base: UnsafeRawPointer, offset: Int) -> Double {
        Double(bitPattern: base.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian)
    }
}

package enum FrontierBinaryCodec {
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    package static func decodeArray<B: ContiguousBytes, T: LittleEndianBinaryDecodable>(
        _ bytes: B,
        as type: T.Type = T.self,
        name: String
    ) throws -> [T] {
        try bytes.withUnsafeBytes { raw in
            try decodeArray(raw, as: type, name: name)
        }
    }

    package static func decodeArray<T: LittleEndianBinaryDecodable>(
        _ raw: UnsafeRawBufferPointer,
        as type: T.Type = T.self,
        name: String
    ) throws -> [T] {
        let stride = MemoryLayout<T>.stride
        guard raw.count % stride == 0 else {
            throw FrontierError.invalidData("\(name): \(raw.count) bytes is not a multiple of \(stride)")
        }
        return decodePrefix(raw, count: raw.count / stride, as: type)
    }

    package static func decodePrefix<T: LittleEndianBinaryDecodable>(
        _ raw: UnsafeRawBufferPointer,
        count: Int,
        as type: T.Type = T.self
    ) -> [T] {
        let stride = MemoryLayout<T>.stride
        precondition(MemoryLayout<T>.size == stride, "LittleEndianBinaryDecodable requires tightly packed layout")
        precondition(count >= 0 && count <= raw.count / stride)
        guard count > 0, let src = raw.baseAddress else { return [] }
        let byteCount = count * stride
        var out = [T](repeating: T.zeroValue, count: count)
        #if _endian(little)
        out.withUnsafeMutableBytes { dst in
            if let dstBase = dst.baseAddress {
                memcpy(dstBase, src, byteCount)
            }
        }
        #else
        for i in 0..<count {
            out[i] = T.decodePortableLittleEndian(from: src, offset: i * stride)
        }
        #endif
        return out
    }

    package static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        var chars = [UInt8]()
        chars.reserveCapacity(64)
        for byte in digest {
            chars.append(hexDigits[Int(byte >> 4)])
            chars.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: chars, as: UTF8.self)
    }
}
