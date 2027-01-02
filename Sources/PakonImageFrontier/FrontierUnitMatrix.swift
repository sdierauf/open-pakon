import Foundation
import PakonProto

package enum FrontierUnitMatrix {
    /// Median d3500 = 3500 * log10(16383 / x) of the 7 reference rolls on the reference unit.
    package static let dMid: [Double] = [3570.0, 3369.0, 3217.0]

    private static func le32(_ b: [UInt8], at offset: Int) -> UInt32 {
        UInt32(b[offset])
            | (UInt32(b[offset + 1]) << 8)
            | (UInt32(b[offset + 2]) << 16)
            | (UInt32(b[offset + 3]) << 24)
    }

    /// Parses NegMatrix from an EEPROM section A copy (`u32 length, u32 crc32, payload`; 30 f32 at 0x26),
    /// independent of Section B.
    package static func negMatrixSectionA(_ data: [UInt8]) throws -> [[Float]] {
        if data.count < 0x26 + 120 {
            throw FrontierError.invalidData("section A: \(data.count) bytes")
        }
        let n = Int(le32(data, at: 0))
        let crc = le32(data, at: 4)
        if n != data.count || EepromLayout.crc32(data[8..<n]) != crc {
            throw FrontierError.invalidData("section A: length or CRC check failed")
        }
        var m = [[Float]](repeating: [Float](repeating: 0, count: 10), count: 3)
        for i in 0..<30 {
            let o = 0x26 + 4 * i
            let v = Float(bitPattern: le32(data, at: o))
            if !v.isFinite {
                throw FrontierError.invalidData("section A: NegMatrix is not finite")
            }
            m[i / 10][i % 10] = v
        }
        return m
    }

    /// d(poly_unit)/d(d3500) at `d`, row-major 3x3.
    package static func jacobian(_ m: [[Float]], at d: [Double] = dMid) -> [Double] {
        let r = d[0], g = d[1], b = d[2]
        let dt: [[Double]] = [
            [1.0, 0.0, 0.0],
            [0.0, 1.0, 0.0],
            [0.0, 0.0, 1.0],
            [2.0 * r, 0.0, 0.0],
            [0.0, 2.0 * g, 0.0],
            [0.0, 0.0, 2.0 * b],
            [g, r, 0.0],
            [b, 0.0, r],
            [0.0, b, g],
            [0.0, 0.0, 0.0],
        ]
        var j = [Double](repeating: 0.0, count: 9)
        for i in 0..<3 {
            for c in 0..<3 {
                var sum = 0.0
                for t in 0..<10 {
                    sum += Double(m[i][t]) * dt[t][c]
                }
                j[i * 3 + c] = sum
            }
        }
        return j
    }

    package static func mul3x3(_ a: [Double], _ b: [Double]) -> [Double] {
        precondition(a.count == 9 && b.count == 9, "mul3x3 requires 9-element row-major matrices")
        var o = [Double](repeating: 0.0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 {
                var sum = 0.0
                for k in 0..<3 {
                    sum += a[i * 3 + k] * b[k * 3 + j]
                }
                o[i * 3 + j] = sum
            }
        }
        return o
    }

    private static func inv(_ a: [Double]) throws -> [Double] {
        @inline(__always) func c(_ i: Int, _ j: Int) -> Double { a[i * 3 + j] }
        let co = [
            c(1, 1) * c(2, 2) - c(1, 2) * c(2, 1),
            c(0, 2) * c(2, 1) - c(0, 1) * c(2, 2),
            c(0, 1) * c(1, 2) - c(0, 2) * c(1, 1),
            c(1, 2) * c(2, 0) - c(1, 0) * c(2, 2),
            c(0, 0) * c(2, 2) - c(0, 2) * c(2, 0),
            c(0, 2) * c(1, 0) - c(0, 0) * c(1, 2),
            c(1, 0) * c(2, 1) - c(1, 1) * c(2, 0),
            c(0, 1) * c(2, 0) - c(0, 0) * c(2, 1),
            c(0, 0) * c(1, 1) - c(0, 1) * c(1, 0),
        ]
        let det = c(0, 0) * co[0] + c(0, 1) * co[3] + c(0, 2) * co[6]
        if abs(det) < 1e-12 {
            throw FrontierError.invalidData("unit matrix: singular reference Jacobian")
        }
        return co.map { $0 / det }
    }

    /// M_U = M * J_ref(D_MID)^-1 * J_U(D_MID). Exactly `base` when `J_U == J_ref`.
    package static func unitMatrix(mUnit: [[Float]], base: [Double], jRef: [Double]) throws -> [Double] {
        guard mUnit.count == 3, mUnit.allSatisfy({ $0.count == 10 }),
              base.count == 9, jRef.count == 9 else {
            throw FrontierError.invalidDimensions("unitMatrix requires 3x10 mUnit and 3x3 base/jRef")
        }
        let j = jacobian(mUnit, at: dMid)
        if j == jRef {
            return base
        }
        return mul3x3(base, mul3x3(try inv(jRef), j))
    }

    /// Input matrix for a roll: M_U from `neg` when valid, else `base`.
    package static func inputMatrix(neg: [[Float]]?, base: [Double], jRef: [Double]) -> [Double] {
        guard let neg,
              neg.count == 3,
              neg.allSatisfy({ $0.count == 10 && $0.allSatisfy(\.isFinite) }) else {
            return base
        }
        return (try? unitMatrix(mUnit: neg, base: base, jRef: jRef)) ?? base
    }

    /// Resolves unit input matrix from sidecar `neg_matrix` or Section-A-only EEPROM archive (`primary` -> `backup`).
    package static func resolveNegMatrix(
        sidecarNegMatrix: [[Float]]?,
        eepromDir: URL?,
        base: [Double],
        jRef: [Double]
    ) -> [Double] {
        let validSidecar: [[Float]]? = sidecarNegMatrix.flatMap { m in
            guard m.count == 3, m.allSatisfy({ $0.count == 10 && $0.allSatisfy(\.isFinite) }) else {
                return nil
            }
            return m
        }
        let neg: [[Float]]? = validSidecar ?? eepromDir.flatMap { dir in
            for name in ["eeprom_0x52_sectionA_primary.bin", "eeprom_0x52_sectionA_backup.bin"] {
                let url = dir.appendingPathComponent(name)
                if let data = try? Data(contentsOf: url),
                   let m = try? negMatrixSectionA([UInt8](data)) {
                    return m
                }
            }
            return nil
        }
        return inputMatrix(neg: neg, base: base, jRef: jRef)
    }
}
