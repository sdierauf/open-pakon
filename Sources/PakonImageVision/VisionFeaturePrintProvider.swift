import Foundation
import PakonImageAutoGrade

/// Connects Vision's `VNFeaturePrintObservation.computeDistance` to `RollSessionGraph`
/// so `PakonImageAutoGrade` stays completely free of `Vision`.
package enum VisionFeaturePrintProvider {
    package static func install() {
        RollSessionGraph.featureDistanceProvider = { lhs, rhs in
            VisionSemanticsAnalyzer.featurePrintDistance(between: lhs, and: rhs)
        }
    }
}
