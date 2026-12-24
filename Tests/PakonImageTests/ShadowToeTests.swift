import Foundation
import Testing
@testable import PakonImageContracts

@Suite struct ShadowToeTests {
    @Test("Shadow toe has compact support, preserves channel differences, and stays monotone")
    func shadowToeContract() {
        let toe = ShadowToe(floor: 20, ceiling: 100, lift: 10)
        let apply = ShadowToe.Applicator(toe)
        #expect(apply.applying(to: SIMD3<Float>(19 / 255, 19 / 255, 19 / 255)) == SIMD3<Float>(repeating: 19 / 255))
        #expect(apply.applying(to: SIMD3<Float>(101 / 255, 101 / 255, 101 / 255)) == SIMD3<Float>(repeating: 101 / 255))

        let input = SIMD3<Float>(45 / 255, 50 / 255, 55 / 255)
        let output = apply.applying(to: input)
        let luma: Float = 0.2126 * 45 + 0.7152 * 50 + 0.0722 * 55
        let t: Float = (luma - 20) / 80
        let expectedDelta = 10 / 255 * 16 * t * t * (1 - t) * (1 - t)
        #expect(abs((output.x - input.x) - expectedDelta) < 1e-6)
        #expect(abs((output.y - input.y) - expectedDelta) < 1e-6)
        #expect(abs((output.z - input.z) - expectedDelta) < 1e-6)
        #expect(abs((output.y - output.x) - (input.y - input.x)) < 1e-6)

        var previous: Float = 0
        for code in 0...255 {
            let value = apply.applying(to: SIMD3<Float>(repeating: Float(code) / 255)).x
            #expect(value >= previous - 1e-7 && value <= 1)
            previous = value
        }
        let saturated = SIMD3<Float>(0.99, 0.04, 0.04)
        let clipped = apply.applying(to: saturated)
        #expect(clipped.x == 1)
        #expect(abs((clipped.y - saturated.y) - (clipped.z - saturated.z)) < 1e-6)
    }

    @Test("Adjust keeps shadow toe optional and cleans invalid support")
    func adjustShadowToeCodableAndCleaned() throws {
        let encoded = try JSONEncoder().encode(Adjust(shadowToe: ShadowToe(floor: 10, ceiling: 80, lift: 4)))
        let decoded = try JSONDecoder().decode(Adjust.self, from: encoded)
        #expect(decoded.shadowToe == ShadowToe(floor: 10, ceiling: 80, lift: 4))
        #expect(Adjust().cleaned == nil)
        #expect(Adjust(shadowToe: ShadowToe(floor: 80, ceiling: 10, lift: 4)).cleaned == nil)
    }
}
