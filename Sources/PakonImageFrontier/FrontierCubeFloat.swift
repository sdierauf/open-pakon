import Foundation
import Darwin

public struct FrontierFloatCube: Sendable {
    private static let tokenLock = NSLock()
    private static var nextToken: UInt64 = 1

    private static func allocateCacheKey() -> UInt64 {
        tokenLock.lock()
        let key = nextToken
        nextToken &+= 1
        if nextToken == 0 { nextToken = 1 }
        tokenLock.unlock()
        return key
    }

    public let cacheKey: UInt64
    public let k: [Float]
    public let idx: [Int32]
    public let base: [Float]
    public let inv: [Float]
    public let n1: Int
    public let outmax: Float

    public init(k: [Float], idx: [Int32], base: [Float], inv: [Float], n1: Int, outmax: Float) throws {
        guard idx.count == 3072, base.count == 3072, inv.count == 3072 else {
            throw FrontierError.invalidData("axis tables must be 3*1024")
        }
        guard n1 >= 1 else {
            throw FrontierError.invalidData("grid must have at least 2 entries per axis")
        }
        guard k.count == n1 * n1 * n1 * 24 else {
            throw FrontierError.invalidData("k has the wrong size (got \(k.count), expected \(n1 * n1 * n1 * 24))")
        }
        guard idx.allSatisfy({ $0 >= 0 && Int($0) < n1 }) else {
            throw FrontierError.invalidData("idx entry out of range 0..<\(n1)")
        }
        self.cacheKey = Self.allocateCacheKey()
        self.k = k
        self.idx = idx
        self.base = base
        self.inv = inv
        self.n1 = n1
        self.outmax = outmax
    }

    public static func fromBytes(
        k kData: Data,
        idx idxData: Data,
        base baseData: Data,
        inv invData: Data,
        n1: Int,
        outmax: Float
    ) throws -> FrontierFloatCube {
        func readF32(_ d: Data) throws -> [Float] {
            guard d.count % 4 == 0 else {
                throw FrontierError.invalidData("cube float table byte count \(d.count) not divisible by 4")
            }
            let count = d.count / 4
            var out = [Float](repeating: 0, count: count)
            d.withUnsafeBytes { raw in
                guard let src = raw.baseAddress else { return }
                for i in 0..<count {
                    let bits = src.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self).littleEndian
                    out[i] = Float(bitPattern: bits)
                }
            }
            return out
        }
        func readI32(_ d: Data) throws -> [Int32] {
            guard d.count % 4 == 0 else {
                throw FrontierError.invalidData("cube int32 table byte count \(d.count) not divisible by 4")
            }
            let count = d.count / 4
            var out = [Int32](repeating: 0, count: count)
            d.withUnsafeBytes { raw in
                guard let src = raw.baseAddress else { return }
                for i in 0..<count {
                    let bits = src.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self).littleEndian
                    out[i] = Int32(bitPattern: bits)
                }
            }
            return out
        }
        return try FrontierFloatCube(
            k: try readF32(kData),
            idx: try readI32(idxData),
            base: try readF32(baseData),
            inv: try readF32(invData),
            n1: n1,
            outmax: outmax
        )
    }

    @inline(__always)
    public static func px(
        p0: Float,
        p1: Float,
        p2: Float,
        kp: UnsafePointer<Float>,
        idxp: UnsafePointer<Int32>,
        basep: UnsafePointer<Float>,
        invp: UnsafePointer<Float>,
        n1: Int,
        outmax: Float
    ) -> (Float, Float, Float) {
        @inline(__always)
        func axisIndex(_ v: Float) -> Int {
            if v.isNaN || v <= 0 { return 0 }
            if v >= 1023 { return 1023 }
            return Int(v.rounded(.towardZero))
        }

        let j0 = axisIndex(p0)
        let j1 = 1024 + axisIndex(p1)
        let j2 = 2048 + axisIndex(p2)

        let i0 = Int(idxp[j0])
        let i1 = Int(idxp[j1])
        let i2 = Int(idxp[j2])

        let w0 = Float.minimum((p0 - basep[j0]) * invp[j0], 1.0)
        let w1 = Float.minimum((p1 - basep[j1]) * invp[j1], 1.0)
        let w2 = Float.minimum((p2 - basep[j2]) * invp[j2], 1.0)

        let b0: Float = 1.0
        let b1 = w0
        let b2 = w1
        let b3 = w2
        let b4 = w0 * w1
        let b5 = w1 * w2
        let b6 = w0 * w2
        let b7 = w0 * w1 * w2

        let row = kp.advanced(by: ((i0 * n1 + i1) * n1 + i2) * 24)

        @inline(__always)
        func evalChannel(_ c: Int) -> Float {
            var acc: Float = 0.0
            acc = Darwin.fma(row[0  + c], b0, acc)
            acc = Darwin.fma(row[3  + c], b1, acc)
            acc = Darwin.fma(row[6  + c], b2, acc)
            acc = Darwin.fma(row[9  + c], b3, acc)
            acc = Darwin.fma(row[12 + c], b4, acc)
            acc = Darwin.fma(row[15 + c], b5, acc)
            acc = Darwin.fma(row[18 + c], b6, acc)
            acc = Darwin.fma(row[21 + c], b7, acc)
            return Float.minimum(Float.maximum(acc, 0.0), outmax)
        }

        return (evalChannel(0), evalChannel(1), evalChannel(2))
    }

    @inline(__always)
    public func px(_ p0: Float, _ p1: Float, _ p2: Float) -> (Float, Float, Float) {
        k.withUnsafeBufferPointer { kb in
            idx.withUnsafeBufferPointer { idxb in
                base.withUnsafeBufferPointer { baseb in
                    inv.withUnsafeBufferPointer { invb in
                        Self.px(
                            p0: p0,
                            p1: p1,
                            p2: p2,
                            kp: kb.baseAddress!,
                            idxp: idxb.baseAddress!,
                            basep: baseb.baseAddress!,
                            invp: invb.baseAddress!,
                            n1: n1,
                            outmax: outmax
                        )
                    }
                }
            }
        }
    }

    public func px(_ p: [Float]) -> [Float] {
        precondition(p.count >= 3, "FrontierFloatCube.px requires at least 3 channels")
        let r = px(p[0], p[1], p[2])
        return [r.0, r.1, r.2]
    }
}
