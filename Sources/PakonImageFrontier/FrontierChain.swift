import Foundation

package struct FrontierChainParams {
    package var a: [[Double]]
    package var b: [[Int32]]
    package var mid: (mid: [Double], x23: Double)?
    package var fe: (matrix: [Double], gain: [Double])?
    package var m: [Double]?

    package init(
        a: [[Double]],
        b: [[Int32]],
        mid: (mid: [Double], x23: Double)? = nil,
        fe: (matrix: [Double], gain: [Double])? = nil,
        m: [Double]? = nil
    ) {
        self.a = a
        self.b = b
        self.mid = mid
        self.fe = fe
        self.m = m
    }
}

package enum FrontierChain {
    @inline(__always)
    private static func roundClip(_ v: Double) -> Double {
        let f = floor(v + 0.5)
        return f.isNaN ? 0.0 : min(max(f, 0.0), 4095.0)
    }

    package static func chainCodes(_ x: [Int32], params p: FrontierChainParams) throws -> [Int32] {
        guard x.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("chain: x must be n*3")
        }
        guard p.a.count == 3, p.b.count == 3 else {
            throw FrontierError.invalidDimensions("chain: a and b must have 3 channels")
        }
        var v = x.map { Double($0) }
        if let (mid, x23) = p.mid {
            v.withUnsafeMutableBufferPointer { buf in
                for i in 0..<buf.count {
                    let c = mid[i % 3]
                    buf[i] = roundClip(c + x23 * (buf[i] - c))
                }
            }
        }
        if let (fm, fg) = p.fe {
            FrontierChainFloat.matmul(&v, fm)
            v.withUnsafeMutableBufferPointer { buf in
                for i in 0..<buf.count {
                    buf[i] = roundClip(buf[i] * fg[i % 3])
                }
            }
        }
        for i in 0..<v.count {
            let t = p.a[i % 3]
            let e = v[i]
            guard e >= 0.0 && e < Double(t.count) else {
                throw FrontierError.invalidData("chain: code \(e) outside table A")
            }
            let idx = Int(e.rounded(.towardZero))
            guard idx >= 0 && idx < t.count else {
                throw FrontierError.invalidData("chain: code \(e) outside table A")
            }
            v[i] = t[idx]
        }
        if let m = p.m {
            FrontierChainFloat.matmul(&v, m)
        }
        var out = [Int32]()
        out.reserveCapacity(v.count)
        for i in 0..<v.count {
            let t = p.b[i % 3]
            let k = Int(roundClip(v[i]).rounded(.towardZero))
            guard k >= 0 && k < t.count else {
                throw FrontierError.invalidData("chain: code \(k) outside table B")
            }
            out.append(t[k])
        }
        return out
    }
}
