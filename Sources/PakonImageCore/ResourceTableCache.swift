import Foundation
import PakonImageContracts

/// Process-shared cache for bundled 52^3 `Table3D` lookup tables (shared by `RollRenderer`,
/// `PlanarFolder`, and `LiveStrip` to avoid redundant disk reads and duplicate RAM copies).
public final class ResourceTableCache: @unchecked Sendable {
    public static let shared = ResourceTableCache()
    private let lock = NSLock()
    private var tables: [String: Table3D] = [:]

    public init() {}

    private struct CachedProdTable {
        let mtime: Date?
        let size: Int64?
        let table: ProdTable
    }
    private var prodTables: [String: CachedProdTable] = [:]

    public func prodTable(at url: URL) -> ProdTable {
        let key = url.resolvingSymlinksInPath().standardizedFileURL.path
        let attrs = try? FileManager.default.attributesOfItem(atPath: key)
        let mtime = attrs?[.modificationDate] as? Date
        let size = (attrs?[.size] as? NSNumber)?.int64Value

        lock.lock()
        if let cached = prodTables[key], cached.mtime == mtime, cached.size == size {
            lock.unlock()
            return cached.table
        }
        lock.unlock()

        let built = ProdTable.readUncached(url: url)
        lock.lock()
        prodTables[key] = CachedProdTable(mtime: mtime, size: size, table: built)
        lock.unlock()
        return built
    }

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

    /// Loads (or builds and caches) the 52^3 RPD->sRGB `Table3D` for a `(ColorEngineKind, PrintLutKind)` pair.
    /// Stable `Table3D.cacheToken` across calls guarantees Metal texture cache reuse and zero collisions.
    public func rpdTable(for engine: ColorEngineKind, printLut: PrintLutKind) throws -> Table3D {
        switch printLut {
        case .kodak:
            return try table(named: engine.rpdTableResource, n: 52)
        case .modern:
            let key = "\(printLut.tableIdentity(for: engine))#52"
            lock.lock()
            if let cached = tables[key] {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let base = try table(named: engine.rpdTableResource, n: 52)
            let built = PrintLutBuilder.buildModernTable(from: base)
            lock.lock()
            if let existing = tables[key] {
                lock.unlock()
                return existing
            }
            tables[key] = built
            lock.unlock()
            return built
        }
    }

    public func purge() {
        lock.lock()
        tables.removeAll()
        prodTables.removeAll()
        lock.unlock()
    }
}
