import Foundation
import CoreGraphics

/// Testable protocol seam over `RollPreviewer` so `RollManager` / `AutoGradeStore` /
/// `RollPreviewStore` can be unit-tested cleanly with an in-memory `FakeRollPreviewer`.
public protocol RollPreviewing: AnyObject, Sendable {
    var hasIR: Bool { get }
    var resolvedFrontierChannel: FrontierFilmChannel? { get }
    func setFilmISO(_ iso: UInt32?)
    func setPrintLut(_ lut: PrintLutKind)
    func setFrontierSettings(_ settings: FrontierRollSettings)
    func releaseKept()
    func frameImageU8(
        index: Int,
        size: String,
        crop: FrameCrop,
        original: Bool,
        icePreview: Bool
    ) throws -> ImageU8
    func frameCGImage(
        index: Int,
        size: String,
        crop: FrameCrop,
        original: Bool,
        icePreview: Bool
    ) throws -> CGImage?
    func framePostPfdRpd(
        index: Int,
        size: String,
        crop: FrameCrop,
        icePreview: Bool
    ) -> ImageF32?
    func frameSbaColorDeltaRPD(index: Int) -> SIMD3<Float>?
}

public extension RollPreviewing {
    var resolvedFrontierChannel: FrontierFilmChannel? { nil }
    func setFilmISO(_ iso: UInt32?) {}
    func setPrintLut(_ lut: PrintLutKind) {}
    func setFrontierSettings(_ settings: FrontierRollSettings) {}
    func releaseKept() {}

    func framePostPfdRpd(
        index: Int,
        size: String,
        crop: FrameCrop,
        icePreview: Bool
    ) -> ImageF32? {
        nil
    }

    func frameSbaColorDeltaRPD(index: Int) -> SIMD3<Float>? {
        nil
    }
}
