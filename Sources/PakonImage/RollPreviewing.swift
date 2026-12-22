import Foundation
import CoreGraphics

/// Testable protocol seam over `RollPreviewer` so `RollManager` / `AutoGradeStore` /
/// `RollPreviewStore` can be unit-tested cleanly with an in-memory `FakeRollPreviewer`.
public protocol RollPreviewing: AnyObject, Sendable {
    var hasIR: Bool { get }
    func setColourLock(_ on: Bool)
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
}

public extension RollPreviewing {
    func framePostPfdRpd(
        index: Int,
        size: String,
        crop: FrameCrop,
        icePreview: Bool
    ) -> ImageF32? {
        nil
    }
}
