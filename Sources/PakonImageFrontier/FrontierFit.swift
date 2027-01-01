import Foundation

package struct FrontierPipelineParams: Equatable, Sendable {
    package var feMatrix: [Double]
    package var feGain: [Double]
    package var resA: [Double]
    package var resB: [Double]
    package var postMatrix: [Double]

    package init(feMatrix: [Double], feGain: [Double], resA: [Double], resB: [Double], postMatrix: [Double]) {
        self.feMatrix = feMatrix
        self.feGain = feGain
        self.resA = resA
        self.resB = resB
        self.postMatrix = postMatrix
    }
}

package enum FrontierFit {
    package static let nx: Int = 24
    package static let eye: [Double] = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]

    private static func need(_ x: [Double], _ n: Int, _ what: String) throws {
        if x.count < n {
            throw FrontierError.invalidDimensions("\(what): x has \(x.count) values, needs \(n)")
        }
    }

    private static func rowsOne(_ o: [Double]) -> [Double] {
        var m = [Double](repeating: 0.0, count: 9)
        m[1] = o[0]; m[2] = o[1]
        m[3] = o[2]; m[5] = o[3]
        m[6] = o[4]; m[7] = o[5]
        m[0] = 1.0 - (m[1] + m[2])
        m[4] = 1.0 - (m[3] + m[5])
        m[8] = 1.0 - (m[6] + m[7])
        return m
    }

    package static func feParams(_ x: [Double]) throws -> (matrix: [Double], gain: [Double]) {
        try need(x, 9, "fe_params")
        return (rowsOne([x[3], x[4], x[5], x[6], x[7], x[8]]), [x[0], x[1], x[2]])
    }

    package static func postMatrix(_ x: [Double]) throws -> [Double] {
        try need(x, 20, "post_matrix")
        return rowsOne([x[14], x[15], x[16], x[17], x[18], x[19]])
    }

    package static func pipelineParams(_ x: [Double]) throws -> FrontierPipelineParams {
        let (fm, fg) = try feParams(x)
        try need(x, 14, "pipeline_params")
        return FrontierPipelineParams(
            feMatrix: fm,
            feGain: fg,
            resA: [x[10], 0.0, x[12]],
            resB: [x[11], 1.0, x[13]],
            postMatrix: try postMatrix(x)
        )
    }

    package static func isclose(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) <= 1e-8 + 1e-5 * abs(b) || a == b
    }

    package static func allclose(_ a: [Double], _ b: [Double]) -> Bool {
        guard a.count == b.count else { return false }
        for i in 0..<a.count {
            if !isclose(a[i], b[i]) {
                return false
            }
        }
        return true
    }

    package static func renderFit(_ x: [Double]) throws -> (
        res: [(Double, Double)],
        x23: Double,
        fe: (matrix: [Double], gain: [Double])?,
        postM: [Double]?
    ) {
        try need(x, nx, "render_fit")
        let pp = try pipelineParams(x)
        let (fm, fg) = try feParams(x)
        let m = try postMatrix(x)
        let feId = allclose(fm, eye) && allclose(fg, [1.0, 1.0, 1.0])
        let res = (0..<3).map { (pp.resA[$0], pp.resB[$0]) }
        return (res, x[23], feId ? nil : (fm, fg), allclose(m, eye) ? nil : m)
    }
}
