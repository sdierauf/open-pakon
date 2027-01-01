import Foundation
import Synchronization

/// Bounded-concurrency work-stealing helpers backed by `Synchronization.Atomic<Int>`
/// and `ParallelContext.withOuterParallelism` so inner row-parallel loops do not oversubscribe.
package enum ParallelWork {
    @inline(__always)
    private static func withContext(suppressInnerParallelism: Bool, _ body: () -> Void) {
        if suppressInnerParallelism {
            ParallelContext.withOuterParallelism(body)
        } else {
            body()
        }
    }

    /// Executes `body` for each index in `0..<count` across at most `maxWorkers` workers
    /// using atomic work-stealing. Stops claiming new indices early if `shouldContinue` returns `false`
    /// or after the first error is thrown. Non-throwing closures infer `E == Never` with zero `try`.
    package static func forEachBounded<E: Error>(
        count: Int,
        maxWorkers: Int,
        suppressInnerParallelism: Bool = true,
        shouldContinue: (@Sendable () -> Bool)? = nil,
        _ body: @Sendable (Int) throws(E) -> Void
    ) throws(E) {
        guard count > 0 else { return }
        let workers = max(1, min(count, maxWorkers))
        if workers == 1 {
            for i in 0..<count {
                if let check = shouldContinue, !check() { break }
                var caught: E?
                autoreleasepool {
                    do throws(E) {
                        try body(i)
                    } catch {
                        caught = error
                    }
                }
                if let err = caught { throw err }
            }
            return
        }

        let nextIndex = Atomic<Int>(0)
        let hasError = Atomic<Bool>(false)
        let firstError = Mutex<E?>(nil)

        withContext(suppressInnerParallelism: suppressInnerParallelism) {
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                withContext(suppressInnerParallelism: suppressInnerParallelism) {
                    while !hasError.load(ordering: .acquiring) {
                        if let check = shouldContinue, !check() { break }
                        let i = nextIndex.wrappingAdd(1, ordering: .relaxed).oldValue
                        if i >= count { break }
                        var caught: E?
                        autoreleasepool {
                            do throws(E) {
                                try body(i)
                            } catch {
                                caught = error
                            }
                        }
                        if let err = caught {
                            firstError.withLock { slot in
                                if slot == nil { slot = err }
                            }
                            hasError.store(true, ordering: .releasing)
                            break
                        }
                    }
                }
            }
        }

        if let err = firstError.withLock({ $0 }) {
            throw err
        }
    }

    /// Maps `items` in parallel across at most `maxWorkers` workers using atomic work-stealing,
    /// preserving input order in the returned array. Non-throwing closures infer `E == Never`.
    package static func mapBounded<Element: Sendable, Result: Sendable, E: Error>(
        _ items: [Element],
        maxWorkers: Int,
        suppressInnerParallelism: Bool = true,
        _ transform: @Sendable (Element) throws(E) -> Result
    ) throws(E) -> [Result] {
        guard !items.isEmpty else { return [] }
        let results = Mutex<[Result?]>(Array(repeating: nil, count: items.count))
        try forEachBounded(
            count: items.count,
            maxWorkers: maxWorkers,
            suppressInnerParallelism: suppressInnerParallelism
        ) { (i: Int) throws(E) in
            let value = try transform(items[i])
            results.withLock { $0[i] = value }
        }
        return results.withLock { $0.map { $0! } }
    }
}
