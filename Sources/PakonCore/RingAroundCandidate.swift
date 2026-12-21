import Foundation
import CoreGraphics
import PakonImageContracts
import PakonImageCore

extension AutoGrade {
    // MARK: - Ring-Around Candidates

    public struct RingAroundCandidate: Identifiable, Equatable, Sendable {
        public let id: UUID
        public var title: String
        public var subtitle: String
        public var flavor: Flavor?
        public var labLook: LabLookKind?
        public var bwGrade: BWGrade?
        public var adjust: Adjust
        public var image: CGImage?
        public var isCurrentBaseline: Bool

        public init(
            id: UUID = UUID(),
            title: String,
            subtitle: String = "",
            flavor: Flavor? = nil,
            labLook: LabLookKind? = nil,
            bwGrade: BWGrade? = nil,
            adjust: Adjust,
            image: CGImage? = nil,
            isCurrentBaseline: Bool = false
        ) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.flavor = flavor
            self.labLook = labLook
            self.bwGrade = bwGrade
            self.adjust = adjust
            self.image = image
            self.isCurrentBaseline = isCurrentBaseline
        }

        public static func == (lhs: RingAroundCandidate, rhs: RingAroundCandidate) -> Bool {
            lhs.id == rhs.id
                && lhs.title == rhs.title
                && lhs.subtitle == rhs.subtitle
                && lhs.flavor == rhs.flavor
                && lhs.labLook == rhs.labLook
                && lhs.bwGrade == rhs.bwGrade
                && lhs.adjust == rhs.adjust
                && lhs.image === rhs.image
                && lhs.isCurrentBaseline == rhs.isCurrentBaseline
        }
    }
}
