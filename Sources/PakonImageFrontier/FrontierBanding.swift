import Foundation
import Synchronization

public enum FrontierBanding {
    public static let chainChunk: Int = 1 << 16
    public static let tailChunk: Int = 1 << 15
    public static let bandHalo: Int = 16

    /// Splits `[0, n)` into `[a, b)` bands matching `par.run_chunks`.
    public static func bands(n: Int, chunk: Int, workers: Int) -> [(Int, Int)] {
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

    /// Evaluates `body` over each band on up to `workers` threads using dynamic work stealing,
    /// returning results in deterministic band order.
    public static func parMap<T>(
        bands bs: [(Int, Int)],
        workers: Int,
        body: (Int, Int) throws -> T
    ) throws -> [T] {
        if bs.count <= 1 || workers <= 1 {
            return try bs.map { try body($0.0, $0.1) }
        }
        let nt = min(workers, bs.count)
        let nextIndex = Atomic<Int>(0)
        let collected = Mutex([UncheckedBox<Result<T, Error>>?](repeating: nil, count: bs.count))

        withoutActuallyEscaping(body) { escapingBody in
            let boxedBody = UncheckedBox(escapingBody)
            DispatchQueue.concurrentPerform(iterations: nt) { _ in
                var local: [(Int, UncheckedBox<Result<T, Error>>)] = []
                while true {
                    let i = nextIndex.wrappingAdd(1, ordering: .relaxed).oldValue
                    if i >= bs.count { break }

                    let (a, b) = bs[i]
                    do {
                        local.append((i, UncheckedBox(.success(try boxedBody.value(a, b)))))
                    } catch {
                        local.append((i, UncheckedBox(.failure(error))))
                    }
                }
                if !local.isEmpty {
                    let batch = local
                    collected.withLock { dst in
                        for (idx, res) in batch {
                            dst[idx] = res
                        }
                    }
                }
            }
        }

        let finished = collected.withLock { $0 }
        var out = [T]()
        out.reserveCapacity(bs.count)
        for item in finished {
            guard let item else {
                throw FrontierError.runtimeError("parMap: worker missing band result")
            }
            out.append(try item.value.get())
        }
        return out
    }
}
