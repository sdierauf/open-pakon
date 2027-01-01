import Foundation

package enum FrontierPivot {
    /// NumPy's `pairwise_sum` over `n` values provided by `get(i)`.
    package static func pairwiseSum(_ get: (Int) -> Double, lo: Int, n: Int) -> Double {
        pairwise(get, lo: lo, n: n)
    }

    private static func pairwise(_ get: (Int) -> Double, lo: Int, n: Int) -> Double {
        if n < 8 {
            var res = 0.0
            for i in 0..<n {
                res += get(lo + i)
            }
            return res
        } else if n <= 128 {
            var r0 = get(lo + 0)
            var r1 = get(lo + 1)
            var r2 = get(lo + 2)
            var r3 = get(lo + 3)
            var r4 = get(lo + 4)
            var r5 = get(lo + 5)
            var r6 = get(lo + 6)
            var r7 = get(lo + 7)
            var i = 8
            let limit = n - (n % 8)
            while i < limit {
                r0 += get(lo + i + 0)
                r1 += get(lo + i + 1)
                r2 += get(lo + i + 2)
                r3 += get(lo + i + 3)
                r4 += get(lo + i + 4)
                r5 += get(lo + i + 5)
                r6 += get(lo + i + 6)
                r7 += get(lo + i + 7)
                i += 8
            }
            var res = ((r0 + r1) + (r2 + r3)) + ((r4 + r5) + (r6 + r7))
            while i < n {
                res += get(lo + i)
                i += 1
            }
            return res
        } else {
            var n2 = n / 2
            n2 -= n2 % 8
            return pairwise(get, lo: lo, n: n2) + pairwise(get, lo: lo + n2, n: n - n2)
        }
    }

    /// Mean of the middle 60% of `post` (`h * w * 3` UInt16), per channel.
    package static func pivot(post: [UInt16], h: Int, w: Int) throws -> [Double] {
        guard h >= 0, w >= 0, post.count == h * w * 3 else {
            throw FrontierError.invalidDimensions("pivot: post must be \(h)x\(w)x3, got \(post.count) values")
        }
        let r0 = Int((Double(h) * 0.2).rounded(.towardZero))
        let r1 = Int((Double(h) * 0.8).rounded(.towardZero))
        let c0 = Int((Double(w) * 0.2).rounded(.towardZero))
        let c1 = Int((Double(w) * 0.8).rounded(.towardZero))
        let nr = max(0, r1 - r0)
        let nc = max(0, c1 - c0)
        let n = nr * nc
        if n == 0 {
            return [.nan, .nan, .nan]
        }
        return post.withUnsafeBufferPointer { buf in
            var out = [0.0, 0.0, 0.0]
            for ch in 0..<3 {
                let sum = pairwise({ k in
                    let r = k / nc
                    let c = k % nc
                    return Double(buf[((r0 + r) * w + (c0 + c)) * 3 + ch])
                }, lo: 0, n: n)
                out[ch] = sum / Double(n)
            }
            return out
        }
    }

    /// Mean of the middle 60% of `post` (`h * w * 3` Float), sequential f64 accumulation along axis 0.
    package static func pivotF32(post: [Float], h: Int, w: Int) throws -> [Double] {
        guard h >= 0, w >= 0, post.count == h * w * 3 else {
            throw FrontierError.invalidDimensions("pivot_f32: post must be \(h)x\(w)x3, got \(post.count) values")
        }
        let r0 = Int((Double(h) * 0.2).rounded(.towardZero))
        let r1 = Int((Double(h) * 0.8).rounded(.towardZero))
        let c0 = Int((Double(w) * 0.2).rounded(.towardZero))
        let c1 = Int((Double(w) * 0.8).rounded(.towardZero))
        let nr = max(0, r1 - r0)
        let nc = max(0, c1 - c0)
        let n = nr * nc
        if n == 0 {
            return [.nan, .nan, .nan]
        }
        var sum0 = 0.0
        var sum1 = 0.0
        var sum2 = 0.0
        post.withUnsafeBufferPointer { buf in
            for r in r0..<r1 {
                let rowBase = r * w
                for c in c0..<c1 {
                    let base = (rowBase + c) * 3
                    sum0 += Double(buf[base + 0])
                    sum1 += Double(buf[base + 1])
                    sum2 += Double(buf[base + 2])
                }
            }
        }
        let dn = Double(n)
        return [sum0 / dn, sum1 / dn, sum2 / dn]
    }
}
