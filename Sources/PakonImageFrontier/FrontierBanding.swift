import Foundation
import PakonImageCore

package enum FrontierBanding {
    package static let chainChunk: Int = 1 << 16
    package static let tailChunk: Int = 1 << 15
    package static let bandHalo: Int = 16

    /// Splits `[0, n)` into `[a, b)` bands matching `par.run_chunks`.
    package static func bands(n: Int, chunk: Int, workers: Int) -> [(Int, Int)] {
        if chunk <= 0 || n <= chunk || workers <= 1 {
            return [(0, n)]
        }
        var result = [(Int, Int)]()
        result.reserveCapacity((n + chunk - 1) / chunk)
        var a = 0
        while a < n {
            result.append((a, min(a + chunk, n)))
            a += chunk
        }
        return result
    }

    internal struct UncheckedBox<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private struct BandRange: Sendable {
        let start: Int
        let end: Int
    }

    /// Evaluates `body` over each band on up to `workers` threads using dynamic work stealing,
    /// returning results in deterministic band order.
    package static func parMap<T>(
        bands bs: [(Int, Int)],
        workers: Int,
        body: (Int, Int) throws -> T
    ) throws -> [T] {
        if bs.count <= 1 || workers <= 1 {
            return try bs.map { try body($0.0, $0.1) }
        }
        let ranges = bs.map { BandRange(start: $0.0, end: $0.1) }
        return try withoutActuallyEscaping(body) { escapingBody in
            let boxedBody = UncheckedBox(escapingBody)
            let boxedResults = try ParallelWork.mapBounded(
                ranges,
                maxWorkers: workers,
                suppressInnerParallelism: false
            ) { band in
                UncheckedBox(try boxedBody.value(band.start, band.end))
            }
            return boxedResults.map(\.value)
        }
    }
}
