import Foundation
import Synchronization

/// Bounded-concurrency work-stealing helpers backed by `Synchronization.Atomic<Int>`
/// and `ParallelContext.withOuterParallelism` so inner row-parallel loops do not oversubscribe.
public enum ParallelWork {
    @inline(__always)
    private static func withContext<R>(suppressInnerParallelism: Bool, _ body: () throws -> R) rethrows -> R {
        if suppressInnerParallelism {
            return try ParallelContext.withOuterParallelism(body)
        }
        return try body()
    }

    /// Executes `body` for each index in `0..<count` across at most `maxWorkers` workers
    /// using atomic work-stealing. Stops claiming new indices early if `shouldContinue` returns `false`.
    public static func forEachBounded(
        count: Int,
        maxWorkers: Int,
        suppressInnerParallelism: Bool = true,
        shouldContinue: (@Sendable () -> Bool)? = nil,
        _ body: @Sendable (Int) -> Void
    ) {
        guard count > 0 else { return }
        let workers = max(1, min(count, maxWorkers))
        if workers == 1 {
            withContext(suppressInnerParallelism: suppressInnerParallelism) {
                for i in 0..<count {
                    if let check = shouldContinue, !check() { break }
                    autoreleasepool { body(i) }
                }
            }
            return
        }

        let nextIndex = Atomic<Int>(0)
        withContext(suppressInnerParallelism: suppressInnerParallelism) {
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                withContext(suppressInnerParallelism: suppressInnerParallelism) {
                    while true {
                        if let check = shouldContinue, !check() { break }
                        let i = nextIndex.wrappingAdd(1, ordering: .relaxed).oldValue
                        if i >= count { break }
                        autoreleasepool { body(i) }
                    }
                }
            }
        }
    }

    /// Throwing variant of `forEachBounded`. Captures the first thrown error, stops claiming
    /// remaining indices, and rethrows that error once active workers finish.
    public static func forEachBounded(
        count: Int,
        maxWorkers: Int,
        suppressInnerParallelism: Bool = true,
        shouldContinue: (@Sendable () -> Bool)? = nil,
        _ body: @Sendable (Int) throws -> Void
    ) throws {
        guard count > 0 else { return }
        let workers = max(1, min(count, maxWorkers))
        if workers == 1 {
            try withContext(suppressInnerParallelism: suppressInnerParallelism) {
                for i in 0..<count {
                    if let check = shouldContinue, !check() { break }
                    try autoreleasepool { try body(i) }
                }
            }
            return
        }

        let nextIndex = Atomic<Int>(0)
        let hasError = Atomic<Bool>(false)
        let firstError = Mutex<(any Error)?>(nil)

        withContext(suppressInnerParallelism: suppressInnerParallelism) {
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                withContext(suppressInnerParallelism: suppressInnerParallelism) {
                    while !hasError.load(ordering: .acquiring) {
                        if let check = shouldContinue, !check() { break }
                        let i = nextIndex.wrappingAdd(1, ordering: .relaxed).oldValue
                        if i >= count { break }
                        do {
                            try autoreleasepool { try body(i) }
                        } catch {
                            firstError.withLock { slot in
                                if slot == nil { slot = error }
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
    /// preserving input order in the returned array.
    public static func mapBounded<Element: Sendable, Result: Sendable>(
        _ items: [Element],
        maxWorkers: Int,
        suppressInnerParallelism: Bool = true,
        _ transform: @Sendable (Element) -> Result
    ) -> [Result] {
        guard !items.isEmpty else { return [] }
        let results = Mutex<[Result?]>(Array(repeating: nil, count: items.count))
        forEachBounded(
            count: items.count,
            maxWorkers: maxWorkers,
            suppressInnerParallelism: suppressInnerParallelism
        ) { i in
            let value = transform(items[i])
            results.withLock { $0[i] = value }
        }
        return results.withLock { $0.map { $0! } }
    }

    /// Throwing variant of `mapBounded`.
    public static func mapBounded<Element: Sendable, Result: Sendable>(
        _ items: [Element],
        maxWorkers: Int,
        suppressInnerParallelism: Bool = true,
        _ transform: @Sendable (Element) throws -> Result
    ) throws -> [Result] {
        guard !items.isEmpty else { return [] }
        let results = Mutex<[Result?]>(Array(repeating: nil, count: items.count))
        try forEachBounded(
            count: items.count,
            maxWorkers: maxWorkers,
            suppressInnerParallelism: suppressInnerParallelism
        ) { i in
            let value = try transform(items[i])
            results.withLock { $0[i] = value }
        }
        return results.withLock { $0.map { $0! } }
    }
}
