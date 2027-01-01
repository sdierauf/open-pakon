import CoreGraphics
import PakonImageContracts

extension AutoGrade.NormalizedRect {
    package var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}
