import Foundation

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
        let nextLock = NSLock()
        var nextIndex = 0
        let collectLock = NSLock()
        var collected = [Result<T, Error>?](repeating: nil, count: bs.count)

        withoutActuallyEscaping(body) { escapingBody in
            DispatchQueue.concurrentPerform(iterations: nt) { _ in
                var local: [(Int, Result<T, Error>)] = []
                while true {
                    nextLock.lock()
                    let i = nextIndex
                    if i >= bs.count {
                        nextLock.unlock()
                        break
                    }
                    nextIndex = i + 1
                    nextLock.unlock()

                    let (a, b) = bs[i]
                    do {
                        local.append((i, .success(try escapingBody(a, b))))
                    } catch {
                        local.append((i, .failure(error)))
                    }
                }
                if !local.isEmpty {
                    collectLock.lock()
                    for (idx, res) in local {
                        collected[idx] = res
                    }
                    collectLock.unlock()
                }
            }
        }

        var out = [T]()
        out.reserveCapacity(bs.count)
        for item in collected {
            guard let item else {
                throw FrontierError.runtimeError("parMap: worker missing band result")
            }
            out.append(try item.get())
        }
        return out
    }
}
