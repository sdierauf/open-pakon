import Foundation

/// Process-shared cache for bundled 52^3 `Table3D` lookup tables (shared by `RollRenderer`,
/// `PlanarFolder`, and `LiveStrip` to avoid redundant disk reads and duplicate RAM copies).
public final class ResourceTableCache: @unchecked Sendable {
    public static let shared = ResourceTableCache()
    private let lock = NSLock()
    private var tables: [String: Table3D] = [:]

    public init() {}

    public func table(named name: String, n: Int = 52) throws -> Table3D {
        let key = "\(name)#\(n)"
        lock.lock()
        if let cached = tables[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let bytes = try PakonImageResources.loadData(name)
        let built = try Table3D.fromU8(n: n, bytes: bytes)
        lock.lock()
        if let existing = tables[key] {
            lock.unlock()
            return existing
        }
        tables[key] = built
        lock.unlock()
        return built
    }

    public func purge() {
        lock.lock()
        tables.removeAll()
        lock.unlock()
    }
}
