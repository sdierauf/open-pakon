import Foundation
import simd
import PakonImageCore
import PakonImageContracts

/// Clusters roll frames into lighting sessions using illuminant vector, exposure EV shift,
/// and optional Vision `VNFeaturePrintObservation` distance or cosine embedding fallback.
public enum RollSessionGraph {
    public struct FrameNode: Sendable {
        public var index: Int
        public var stats: AutoGrade.FrameStats
        public var illuminant: ColorConstancy.IlluminantEstimate
        public var evShift: Double
        public var semantic: AutoGrade.SemanticFrameContext?

        public init(index: Int, stats: AutoGrade.FrameStats, illuminant: ColorConstancy.IlluminantEstimate,
                    evShift: Double, semantic: AutoGrade.SemanticFrameContext? = nil) {
            self.index = index; self.stats = stats; self.illuminant = illuminant
            self.evShift = evShift; self.semantic = semantic
        }
    }

    public struct GraphResult: Equatable, Sendable {
        public var sessionAssignments: [Int: Int]
        public var anchorBySession: [Int: Int]
        public var sessions: [AutoGrade.SessionClusterSummary]
        public var summary: AutoGrade.AutoGradeSessionSummary
        public var pooledCastBySession: [Int: SIMD3<Double>]
        public var pooledHighlightResBySession: [Int: SIMD3<Double>]
        public var pooledShadowResBySession: [Int: SIMD3<Double>]
        public var pooledEVBySession: [Int: Double]
        public var pooledC85BySession: [Int: Double]
        public var medianCCTBySession: [Int: Double]
    }

    /// Optional injected feature-print distance provider (installed by `PakonImageVision`).
    public typealias FeatureDistanceProvider = @Sendable (Data, Data) -> Double?
    private static let providerLock = NSLock()
    private static var _featureDistanceProvider: FeatureDistanceProvider?
    public static var featureDistanceProvider: FeatureDistanceProvider? {
        get { providerLock.lock(); defer { providerLock.unlock() }; return _featureDistanceProvider }
        set { providerLock.lock(); _featureDistanceProvider = newValue; providerLock.unlock() }
    }

    @inline(__always) private static func zeroCenter(_ v: SIMD3<Double>) -> SIMD3<Double> { v - (v.x + v.y + v.z) / 3.0 }

    private static func visualDistance(_ a: AutoGrade.SemanticFrameContext?, _ b: AutoGrade.SemanticFrameContext?,
                                       provider: FeatureDistanceProvider?) -> Double? {
        guard let sa = a, let sb = b else { return nil }
        if let da = sa.featurePrintData, let db = sb.featurePrintData, !da.isEmpty, !db.isEmpty,
           let d = (provider ?? featureDistanceProvider)?(da, db), d.isFinite {
            return max(d, 0.0)
        }
        if let ea = sa.sessionEmbedding, let eb = sb.sessionEmbedding, !ea.isEmpty, ea.count == eb.count {
            var dot = 0.0, na = 0.0, nb = 0.0
            for (x, y) in zip(ea, eb) {
                let vx = Double(x), vy = Double(y)
                dot += vx * vy; na += vx * vx; nb += vy * vy
            }
            if na > 1e-12 && nb > 1e-12 { return 1.0 - min(max(dot / (na * nb).squareRoot(), -1.0), 1.0) }
        }
        return nil
    }

    private static func nodeDistance(_ a: FrameNode, _ b: FrameNode, isGrey: Bool,
                                     provider: FeatureDistanceProvider?) -> (distance: Double, hardSplit: Bool) {
        let evDist = abs(a.evShift - b.evShift), visDist = visualDistance(a.semantic, b.semantic, provider: provider)
        if isGrey {
            var d = evDist / 1.35, hard = evDist > 2.4
            if let v = visDist { d = 0.65 * d + 0.35 * (v / 0.35); hard = hard || v > 0.72 }
            return (d, hard)
        }
        let illumDist = simd_length(a.illuminant.logCast - b.illuminant.logCast)
        let cctRatio = max(a.illuminant.cctKelvin, b.illuminant.cctKelvin) / max(min(a.illuminant.cctKelvin, b.illuminant.cctKelvin), 100.0)
        var d = (illumDist / 0.075) + (evDist / 2.8)
        var hard = illumDist > 0.085 || cctRatio > 1.38 || evDist > 3.0
        if let v = visDist { d += 0.22 * (v / 0.50); hard = hard || (v > 0.90 && illumDist > 0.07) }
        return (d, hard)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        let s = values.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : 0.5 * (s[m - 1] + s[m])
    }

    private static func weightedMedian(_ pairs: [(value: Double, weight: Double)]) -> Double {
        let s = pairs.filter { $0.value.isFinite && $0.weight > 0 }.sorted { $0.value < $1.value }
        let half = s.reduce(0.0) { $0 + $1.weight } * 0.5
        guard half > 0 else { return 0.0 }
        var cum = 0.0
        for p in s { cum += p.weight; if cum >= half { return p.value } }
        return s.last!.value
    }

    private static func weightedMedianCast(_ pairs: [(SIMD3<Double>, Double)]) -> SIMD3<Double> {
        pairs.isEmpty ? .zero : zeroCenter(SIMD3(
            weightedMedian(pairs.map { ($0.0.x, $0.1) }),
            weightedMedian(pairs.map { ($0.0.y, $0.1) }),
            weightedMedian(pairs.map { ($0.0.z, $0.1) })
        ))
    }

    private static func lightingLabel(cct: Double, isGrey: Bool) -> String {
        if isGrey { return "B&W" }
        switch cct {
        case ..<3500: return "Tungsten"
        case ..<4400: return "Warm Indoor"
        case ..<5100: return "Warm Daylight"
        case ..<6300: return "Daylight"
        case ..<7800: return "Overcast"
        default: return "Cool Shade"
        }
    }

    private static func anchorScore(_ n: FrameNode) -> Double {
        0.45 * n.illuminant.confidence + 0.25 * (1.0 - min(abs(n.evShift), 3.0) / 3.0)
            + 0.20 * (n.semantic?.aestheticsScore ?? 0.5) + 0.10 * (n.stats.brightNeutralFrac > 0.02 ? 1.0 : 0.0)
            - ((n.semantic?.smudgeConfidence ?? 0.0) > 0.5 ? 0.25 : 0.0)
    }

    /// Clusters `nodes` into lighting sessions and pools robust session-level WB/exposure priors.
    public static func cluster(
        nodes: [FrameNode], isGrey: Bool = false, enabled: Bool = true,
        anchorFrameIndices: [Int] = [], featureDistance: FeatureDistanceProvider? = nil
    ) -> GraphResult {
        guard !nodes.isEmpty else {
            return GraphResult(sessionAssignments: [:], anchorBySession: [:], sessions: [], summary: .init(sessions: []),
                               pooledCastBySession: [:], pooledHighlightResBySession: [:], pooledShadowResBySession: [:],
                               pooledEVBySession: [:], pooledC85BySession: [:], medianCCTBySession: [:])
        }

        let ordered = nodes.sorted { $0.index < $1.index }
        var clusters: [[FrameNode]] = []
        if !enabled || ordered.count == 1 {
            clusters = [ordered]
        } else {
            // Greedy seed-node assignment (prevents single-linkage chaining) + centroid drift guard.
            for node in ordered {
                let best = clusters.enumerated().compactMap { ci, c -> (Int, Double)? in
                    let (d, hard) = nodeDistance(node, c[0], isGrey: isGrey, provider: featureDistance)
                    guard !hard, d <= 1.25 else { return nil }
                    if !isGrey {
                        let mean = c.reduce(SIMD3<Double>.zero) { $0 + $1.illuminant.logCast } / Double(c.count)
                        guard simd_length(node.illuminant.logCast - mean) <= 0.085 else { return nil }
                        let medCCT = median(c.map(\.illuminant.cctKelvin))
                        let cctRatio = max(node.illuminant.cctKelvin, medCCT) / max(min(node.illuminant.cctKelvin, medCCT), 100.0)
                        guard cctRatio <= 1.38 else { return nil }
                    }
                    return (ci, d)
                }.min { $0.1 < $1.1 }
                if let (ci, _) = best { clusters[ci].append(node) } else { clusters.append([node]) }
            }
            // One refinement pass against each cluster's median medoid.
            if clusters.count > 1 {
                let centers = clusters.map { c in
                    let medC = SIMD3(median(c.map(\.illuminant.logCastR)), median(c.map(\.illuminant.logCastG)), median(c.map(\.illuminant.logCastB)))
                    let medEV = median(c.map(\.evShift))
                    return c.min {
                        simd_length($0.illuminant.logCast - medC) + 0.05 * abs($0.evShift - medEV)
                            < simd_length($1.illuminant.logCast - medC) + 0.05 * abs($1.evShift - medEV)
                    } ?? c[0]
                }
                var refined = [[FrameNode]](repeating: [], count: centers.count)
                var splitNodes: [FrameNode] = []
                for node in ordered {
                    let best = centers.enumerated().compactMap { ci, ctr -> (Int, Double)? in
                        let (d, hard) = nodeDistance(node, ctr, isGrey: isGrey, provider: featureDistance)
                        return hard ? nil : (ci, d)
                    }.min { $0.1 < $1.1 }
                    if let (ci, _) = best {
                        refined[ci].append(node)
                    } else {
                        splitNodes.append(node)
                    }
                }
                var splitClusters: [[FrameNode]] = []
                for node in splitNodes {
                    let best = splitClusters.enumerated().compactMap { ci, c -> (Int, Double)? in
                        guard let seed = c.first else { return nil }
                        let (d, hard) = nodeDistance(node, seed, isGrey: isGrey, provider: featureDistance)
                        guard !hard, d <= 1.25 else { return nil }
                        if !isGrey {
                            let mean = c.reduce(SIMD3<Double>.zero) { $0 + $1.illuminant.logCast } / Double(c.count)
                            guard simd_length(node.illuminant.logCast - mean) <= 0.085 else { return nil }
                            let medCCT = median(c.map(\.illuminant.cctKelvin))
                            let cctRatio = max(node.illuminant.cctKelvin, medCCT) / max(min(node.illuminant.cctKelvin, medCCT), 100.0)
                            guard cctRatio <= 1.38 else { return nil }
                        }
                        return (ci, d)
                    }.min { $0.1 < $1.1 }
                    if let (ci, _) = best { splitClusters[ci].append(node) } else { splitClusters.append([node]) }
                }
                clusters = (refined + splitClusters).filter { !$0.isEmpty }
            }
        }

        clusters.sort { ($0.first?.index ?? 0) < ($1.first?.index ?? 0) }
        let anchorSet = Set(anchorFrameIndices)
        var assignments: [Int: Int] = [:], anchors: [Int: Int] = [:], summaries: [AutoGrade.SessionClusterSummary] = []
        var pCasts: [Int: SIMD3<Double>] = [:], pHis: [Int: SIMD3<Double>] = [:], pShs: [Int: SIMD3<Double>] = [:]
        var pEVs: [Int: Double] = [:], pC85s: [Int: Double] = [:], mCCTs: [Int: Double] = [:]

        for (sid, c) in clusters.enumerated() {
            let indices = c.map(\.index).sorted()
            for idx in indices { assignments[idx] = sid }
            let userAnchor = indices.first { anchorSet.contains($0) }
            let anchor = userAnchor ?? (c.max { anchorScore($0) < anchorScore($1) }?.index ?? indices[0])
            anchors[sid] = anchor

            if isGrey {
                pCasts[sid] = .zero; pHis[sid] = .zero; pShs[sid] = .zero
            } else {
                let medCast = weightedMedianCast(c.map { ($0.illuminant.logCast, $0.illuminant.confidence) })
                pCasts[sid] = (userAnchor != nil && c.count > 1)
                    ? zeroCenter(c.first { $0.index == userAnchor }!.illuminant.logCast * 0.60 + medCast * 0.40)
                    : medCast
                pHis[sid] = weightedMedianCast(c.compactMap {
                    $0.illuminant.highlightConfidence > 0.05 ? ($0.illuminant.highlightCast - $0.illuminant.logCast, $0.illuminant.highlightConfidence) : nil
                })
                pShs[sid] = weightedMedianCast(c.compactMap {
                    $0.illuminant.shadowConfidence > 0.10 ? ($0.illuminant.shadowCast - $0.illuminant.logCast, $0.illuminant.shadowConfidence) : nil
                })
            }

            let medCCT = isGrey ? 5500.0 : weightedMedian(c.map { ($0.illuminant.cctKelvin, $0.illuminant.confidence) })
            pEVs[sid] = median(c.map(\.evShift)); pC85s[sid] = isGrey ? 0.0 : median(c.map(\.stats.c85)); mCCTs[sid] = medCCT
            let light = lightingLabel(cct: medCCT, isGrey: isGrey)
            summaries.append(.init(
                sessionID: sid,
                label: isGrey ? "S\(sid + 1) · \(light)" : "S\(sid + 1) · \(light) \(Int((medCCT / 50.0).rounded()) * 50)K",
                frameIndices: indices, anchorFrameIndex: anchor, estimatedCCTKelvin: isGrey ? nil : medCCT
            ))
        }

        return GraphResult(
            sessionAssignments: assignments, anchorBySession: anchors, sessions: summaries, summary: .init(sessions: summaries),
            pooledCastBySession: pCasts, pooledHighlightResBySession: pHis, pooledShadowResBySession: pShs,
            pooledEVBySession: pEVs, pooledC85BySession: pC85s, medianCCTBySession: mCCTs
        )
    }
}
