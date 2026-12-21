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

        public init(
            index: Int,
            stats: AutoGrade.FrameStats,
            illuminant: ColorConstancy.IlluminantEstimate,
            evShift: Double,
            semantic: AutoGrade.SemanticFrameContext? = nil
        ) {
            self.index = index
            self.stats = stats
            self.illuminant = illuminant
            self.evShift = evShift
            self.semantic = semantic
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

    /// Optional injected visual feature-print distance provider (installed by `PakonImageVision`
    /// so `PakonImageAutoGrade` remains completely free of `Vision`).
    public typealias FeatureDistanceProvider = @Sendable (Data, Data) -> Double?
    private static let providerLock = NSLock()
    private static var _featureDistanceProvider: FeatureDistanceProvider?
    public static var featureDistanceProvider: FeatureDistanceProvider? {
        get {
            providerLock.lock()
            defer { providerLock.unlock() }
            return _featureDistanceProvider
        }
        set {
            providerLock.lock()
            _featureDistanceProvider = newValue
            providerLock.unlock()
        }
    }

    /// Computes normalized visual feature distance if both nodes carry compatible feature prints or embeddings.
    private static func visualDistance(
        _ a: AutoGrade.SemanticFrameContext?,
        _ b: AutoGrade.SemanticFrameContext?,
        provider: FeatureDistanceProvider?
    ) -> Double? {
        guard let sa = a, let sb = b else { return nil }
        if let da = sa.featurePrintData, let db = sb.featurePrintData, !da.isEmpty, !db.isEmpty,
           let provider = provider ?? featureDistanceProvider,
           let visionDist = provider(da, db),
           visionDist.isFinite {
            return max(visionDist, 0.0)
        }
        if let ea = sa.sessionEmbedding, let eb = sb.sessionEmbedding, !ea.isEmpty, ea.count == eb.count {
            var dot = 0.0, na = 0.0, nb = 0.0
            for i in 0..<ea.count {
                let va = Double(ea[i])
                let vb = Double(eb[i])
                dot += va * vb
                na += va * va
                nb += vb * vb
            }
            if na > 1e-12 && nb > 1e-12 {
                let cosSim = min(max(dot / (na * nb).squareRoot(), -1.0), 1.0)
                return 1.0 - cosSim
            }
        }
        return nil
    }

    private static func nodeDistance(
        _ a: FrameNode,
        _ b: FrameNode,
        isGrey: Bool,
        provider: FeatureDistanceProvider?
    ) -> (distance: Double, hardSplit: Bool) {
        let evDist = abs(a.evShift - b.evShift)
        let visDist = visualDistance(a.semantic, b.semantic, provider: provider)

        if isGrey {
            var d = evDist / 1.35
            var hard = evDist > 2.4
            if let v = visDist {
                d = 0.65 * d + 0.35 * (v / 0.35)
                if v > 0.72 { hard = true }
            }
            return (d, hard)
        }

        let illumDist = simd_length(a.illuminant.logCast - b.illuminant.logCast)
        let cctRatio = max(a.illuminant.cctKelvin, b.illuminant.cctKelvin)
            / max(min(a.illuminant.cctKelvin, b.illuminant.cctKelvin), 100.0)
        // Hard-split genuinely distinct lighting (e.g. blue-sky/snow vs neutral fog, or tungsten vs daylight)
        // while keeping continuous frames inside coherent sessions.
        var hard = illumDist > 0.085 || cctRatio > 1.38 || evDist > 3.0
        var d = (illumDist / 0.075) + (evDist / 2.8)
        if let v = visDist {
            d += 0.22 * (v / 0.50)
            if v > 0.90 && illumDist > 0.07 { hard = true }
        }
        return (d, hard)
    }

    private static func weightedMedian(_ pairs: [(value: Double, weight: Double)]) -> Double {
        let valid = pairs.filter { $0.value.isFinite && $0.weight > 0 }
        guard !valid.isEmpty else { return 0.0 }
        let sorted = valid.sorted { $0.value < $1.value }
        let total = sorted.reduce(0.0) { $0 + $1.weight }
        guard total > 0 else { return 0.0 }
        var cum = 0.0
        let half = total * 0.5
        for p in sorted {
            cum += p.weight
            if cum >= half { return p.value }
        }
        return sorted.last!.value
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        let s = values.sorted()
        let mid = s.count / 2
        return (s.count % 2 == 1) ? s[mid] : 0.5 * (s[mid - 1] + s[mid])
    }

    private static func lightingLabel(cct: Double, isGrey: Bool) -> String {
        if isGrey { return "B&W" }
        if cct < 3500.0 { return "Tungsten" }
        if cct < 4400.0 { return "Warm Indoor" }
        if cct < 5100.0 { return "Warm Daylight" }
        if cct < 6300.0 { return "Daylight" }
        if cct < 7800.0 { return "Overcast" }
        return "Cool Shade"
    }

    /// Clusters `nodes` into lighting sessions and pools robust session-level WB/exposure priors.
    public static func cluster(
        nodes: [FrameNode],
        isGrey: Bool = false,
        enabled: Bool = true,
        anchorFrameIndices: [Int] = [],
        featureDistance: FeatureDistanceProvider? = nil
    ) -> GraphResult {
        guard !nodes.isEmpty else {
            return GraphResult(
                sessionAssignments: [:],
                anchorBySession: [:],
                sessions: [],
                summary: AutoGrade.AutoGradeSessionSummary(sessions: []),
                pooledCastBySession: [:],
                pooledHighlightResBySession: [:],
                pooledShadowResBySession: [:],
                pooledEVBySession: [:],
                pooledC85BySession: [:],
                medianCCTBySession: [:]
            )
        }

        let ordered = nodes.sorted { $0.index < $1.index }
        var rawClusters: [[FrameNode]] = []

        if !enabled || ordered.count == 1 {
            rawClusters = [ordered]
        } else {
            // Deterministic centroid-medoid greedy assignment preventing single-linkage chaining.
            let threshold = 1.25
            var repIndices: [Int] = []
            for node in ordered {
                var bestCluster = -1
                var bestDist = Double.infinity
                for (ci, cluster) in rawClusters.enumerated() {
                    let rep = cluster[repIndices[ci]]
                    let (d, hard) = nodeDistance(node, rep, isGrey: isGrey, provider: featureDistance)
                    if hard || d > threshold { continue }
                    // Also guard against drifting away from cluster average illuminant
                    if !isGrey {
                        let meanCast = cluster.reduce(SIMD3<Double>.zero) { $0 + $1.illuminant.logCast } / Double(cluster.count)
                        if simd_length(node.illuminant.logCast - meanCast) > 0.10 {
                            continue
                        }
                    }
                    if d < bestDist {
                        bestDist = d
                        bestCluster = ci
                    }
                }
                if bestCluster >= 0 {
                    rawClusters[bestCluster].append(node)
                } else {
                    rawClusters.append([node])
                    repIndices.append(0)
                }
            }

            // One refinement pass against each cluster's median node (keeps output tightly grouped).
            if rawClusters.count > 1 {
                let centers: [FrameNode] = rawClusters.map { cluster in
                    let medCast = SIMD3<Double>(
                        median(cluster.map(\.illuminant.logCastR)),
                        median(cluster.map(\.illuminant.logCastG)),
                        median(cluster.map(\.illuminant.logCastB))
                    )
                    let medEV = median(cluster.map(\.evShift))
                    let best = cluster.min { a, b in
                        let da = simd_length(a.illuminant.logCast - medCast) + 0.05 * abs(a.evShift - medEV)
                        let db = simd_length(b.illuminant.logCast - medCast) + 0.05 * abs(b.evShift - medEV)
                        return da < db
                    }
                    return best ?? cluster[0]
                }
                var refined = [[FrameNode]](repeating: [], count: centers.count)
                // Track each node's initial cluster as fallback when all centers trigger hardSplit.
                var initialClusterByIndex: [Int: Int] = [:]
                for (ci, cluster) in rawClusters.enumerated() {
                    for n in cluster { initialClusterByIndex[n.index] = ci }
                }
                for node in ordered {
                    var bestCi = -1
                    var bestD = Double.infinity
                    for (ci, cNode) in centers.enumerated() {
                        let (d, hard) = nodeDistance(node, cNode, isGrey: isGrey, provider: featureDistance)
                        if hard { continue }
                        if d < bestD {
                            bestD = d
                            bestCi = ci
                        }
                    }
                    let assignedCi = bestCi >= 0 ? bestCi : (initialClusterByIndex[node.index] ?? 0)
                    refined[assignedCi].append(node)
                }
                rawClusters = refined.filter { !$0.isEmpty }
            }
        }

        // Order sessions deterministically by their earliest frame index.
        rawClusters.sort { ($0.first?.index ?? 0) < ($1.first?.index ?? 0) }

        let anchorSet = Set(anchorFrameIndices)
        var assignments: [Int: Int] = [:]
        var anchorBySession: [Int: Int] = [:]
        var summaries: [AutoGrade.SessionClusterSummary] = []
        var pooledCastBySession: [Int: SIMD3<Double>] = [:]
        var pooledHiBySession: [Int: SIMD3<Double>] = [:]
        var pooledShBySession: [Int: SIMD3<Double>] = [:]
        var pooledEVBySession: [Int: Double] = [:]
        var pooledC85BySession: [Int: Double] = [:]
        var medianCCTBySession: [Int: Double] = [:]

        for (sid, cluster) in rawClusters.enumerated() {
            let indices = cluster.map(\.index).sorted()
            for idx in indices { assignments[idx] = sid }

            let userAnchor = indices.first { anchorSet.contains($0) }
            let chosenAnchor: Int
            if let ua = userAnchor {
                chosenAnchor = ua
            } else {
                let bestNode = cluster.max { a, b in
                    anchorScore(a) < anchorScore(b)
                }
                chosenAnchor = bestNode?.index ?? indices[0]
            }
            anchorBySession[sid] = chosenAnchor

            let pCast: SIMD3<Double>
            let pHi: SIMD3<Double>
            let pSh: SIMD3<Double>
            if isGrey {
                pCast = .zero
                pHi = .zero
                pSh = .zero
            } else {
                let pr = weightedMedian(cluster.map { ($0.illuminant.logCastR, $0.illuminant.confidence) })
                let pg = weightedMedian(cluster.map { ($0.illuminant.logCastG, $0.illuminant.confidence) })
                let pb = weightedMedian(cluster.map { ($0.illuminant.logCastB, $0.illuminant.confidence) })
                let pm = (pr + pg + pb) / 3.0
                let medCast = SIMD3<Double>(pr - pm, pg - pm, pb - pm)
                // Honor user-pinned anchor frame strongly (~60%) in the session's pooled cast.
                if let ua = userAnchor,
                   cluster.count > 1,
                   let anchorNode = cluster.first(where: { $0.index == ua }) {
                    let blended = anchorNode.illuminant.logCast * 0.60 + medCast * 0.40
                    let bm = (blended.x + blended.y + blended.z) / 3.0
                    pCast = SIMD3<Double>(blended.x - bm, blended.y - bm, blended.z - bm)
                } else {
                    pCast = medCast
                }

                // Subtract each frame's own global illuminant cast so WB variation never leaks into crossover residuals.
                let hiPairs = cluster.compactMap { n -> (r: Double, g: Double, b: Double, w: Double)? in
                    guard n.illuminant.highlightConfidence > 0.05 else { return nil }
                    let res = n.illuminant.highlightCast - n.illuminant.logCast
                    return (res.x, res.y, res.z, n.illuminant.highlightConfidence)
                }
                if !hiPairs.isEmpty {
                    let hr = weightedMedian(hiPairs.map { ($0.r, $0.w) })
                    let hg = weightedMedian(hiPairs.map { ($0.g, $0.w) })
                    let hb = weightedMedian(hiPairs.map { ($0.b, $0.w) })
                    let hm = (hr + hg + hb) / 3.0
                    pHi = SIMD3<Double>(hr - hm, hg - hm, hb - hm)
                } else {
                    pHi = .zero
                }

                let shPairs = cluster.compactMap { n -> (r: Double, g: Double, b: Double, w: Double)? in
                    guard n.illuminant.shadowConfidence > 0.10 else { return nil }
                    let res = n.illuminant.shadowCast - n.illuminant.logCast
                    return (res.x, res.y, res.z, n.illuminant.shadowConfidence)
                }
                if !shPairs.isEmpty {
                    let sr = weightedMedian(shPairs.map { ($0.r, $0.w) })
                    let sg = weightedMedian(shPairs.map { ($0.g, $0.w) })
                    let sb = weightedMedian(shPairs.map { ($0.b, $0.w) })
                    let sm = (sr + sg + sb) / 3.0
                    pSh = SIMD3<Double>(sr - sm, sg - sm, sb - sm)
                } else {
                    pSh = .zero
                }
            }

            let medEV = median(cluster.map(\.evShift))
            let medC85 = isGrey ? 0.0 : median(cluster.map(\.stats.c85))
            let medCCT = isGrey ? 5500.0 : weightedMedian(cluster.map { ($0.illuminant.cctKelvin, $0.illuminant.confidence) })

            pooledCastBySession[sid] = pCast
            pooledHiBySession[sid] = pHi
            pooledShBySession[sid] = pSh
            pooledEVBySession[sid] = medEV
            pooledC85BySession[sid] = medC85
            medianCCTBySession[sid] = medCCT

            let cctRound = Int((medCCT / 50.0).rounded()) * 50
            let lightName = lightingLabel(cct: medCCT, isGrey: isGrey)
            let label = isGrey
                ? "S\(sid + 1) · \(lightName)"
                : "S\(sid + 1) · \(lightName) \(cctRound)K"

            summaries.append(AutoGrade.SessionClusterSummary(
                sessionID: sid,
                label: label,
                frameIndices: indices,
                anchorFrameIndex: chosenAnchor,
                estimatedCCTKelvin: isGrey ? nil : medCCT
            ))
        }

        return GraphResult(
            sessionAssignments: assignments,
            anchorBySession: anchorBySession,
            sessions: summaries,
            summary: AutoGrade.AutoGradeSessionSummary(sessions: summaries),
            pooledCastBySession: pooledCastBySession,
            pooledHighlightResBySession: pooledHiBySession,
            pooledShadowResBySession: pooledShBySession,
            pooledEVBySession: pooledEVBySession,
            pooledC85BySession: pooledC85BySession,
            medianCCTBySession: medianCCTBySession
        )
    }

    private static func anchorScore(_ node: FrameNode) -> Double {
        let evTerm = 1.0 - min(abs(node.evShift), 3.0) / 3.0
        let aesTerm = node.semantic?.aestheticsScore ?? 0.5
        let neutralTerm = node.stats.brightNeutralFrac > 0.02 ? 1.0 : 0.0
        let smudgePenalty = (node.semantic?.smudgeConfidence ?? 0.0) > 0.5 ? 0.25 : 0.0
        return 0.45 * node.illuminant.confidence + 0.25 * evTerm + 0.20 * aesTerm + 0.10 * neutralTerm - smudgePenalty
    }
}
