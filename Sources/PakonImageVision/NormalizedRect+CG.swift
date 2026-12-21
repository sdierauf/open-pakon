import CoreGraphics
import PakonImageContracts

extension AutoGrade.NormalizedRect {
    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}
