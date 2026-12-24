import Foundation
import simd

/// A compact shadow lift specified in gamma sRGB display codes (0...255).
public struct ShadowToe: Codable, Hashable, Sendable {
    public var floor: Float
    public var ceiling: Float
    public var lift: Float

    public init(floor: Float, ceiling: Float, lift: Float) {
        self.floor = floor
        self.ceiling = ceiling
        self.lift = lift
    }

    /// Applies a smooth, compact-support lift to normalized gamma-encoded RGB.
    /// The bump and its first derivative are zero at both support boundaries.
    @inline(__always)
    public func applying(to rgb: SIMD3<Float>) -> SIMD3<Float> {
        Applicator(self).applying(to: rgb)
    }

    /// Prevalidated parameters for applying the same toe to many pixels.
    public struct Applicator: Sendable {
        private let lo: Float
        private let width: Float
        private let lift: Float

        public init(_ toe: ShadowToe) {
            let floor = min(max(toe.floor, 0), 255) / 255
            let ceiling = min(max(toe.ceiling, 0), 255) / 255
            lo = floor
            width = max(ceiling - floor, 0)
            let amount = min(max(toe.lift, 0), 255) / 255
            // |d(16t²(1-t)²)/dt| peaks at 16/(3√3); 0.24 keeps the added slope < 0.74.
            lift = min(amount, max(ceiling - floor, 0) * 0.24)
        }

        @inline(__always)
        public func applying(to rgb: SIMD3<Float>) -> SIMD3<Float> {
            guard width > 0 else { return rgb }
            let y = 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
            guard y > lo && y < lo + width else { return rgb }
            let t = (y - lo) / width
            let m = 1 - t
            let bump = 16 * t * t * m * m
            let headroom = max(0, 1 - max(rgb.x, max(rgb.y, rgb.z)))
            let delta = min(lift * bump, headroom)
            return SIMD3<Float>(rgb.x + delta, rgb.y + delta, rgb.z + delta)
        }
    }
}
