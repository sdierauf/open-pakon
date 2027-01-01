import Foundation
import Synchronization
import PakonImageContracts

/// Process-shared cache for bundled 52^3 `Table3D` lookup tables (shared by `RollRenderer`,
/// `PlanarFolder`, and `LiveStrip` to avoid redundant disk reads and duplicate RAM copies).
package final class ResourceTableCache: Sendable {
    package static let shared = ResourceTableCache()

    private struct CachedProdTable: Sendable {
        let mtime: Date?
        let size: Int64?
        let table: ProdTable
    }

    private struct CacheState: Sendable {
        var tables: [String: Table3D] = [:]
        var prodTables: [String: CachedProdTable] = [:]
    }

    private let state = Mutex<CacheState>(CacheState())

    package init() {}

    package func prodTable(at url: URL) -> ProdTable {
        let key = url.resolvingSymlinksInPath().standardizedFileURL.path
        let attrs = try? FileManager.default.attributesOfItem(atPath: key)
        let mtime = attrs?[.modificationDate] as? Date
        let size = (attrs?[.size] as? NSNumber)?.int64Value

        if let cached = state.withLock({ state -> ProdTable? in
            guard let entry = state.prodTables[key], entry.mtime == mtime, entry.size == size else {
                return nil
            }
            return entry.table
        }) {
            return cached
        }

        let built = ProdTable.readUncached(url: url)
        state.withLock { state in
            state.prodTables[key] = CachedProdTable(mtime: mtime, size: size, table: built)
        }
        return built
    }

    package func table(named name: String, n: Int = 52) throws -> Table3D {
        let key = "\(name)#\(n)"
        if let cached = state.withLock({ $0.tables[key] }) {
            return cached
        }

        let bytes = try PakonImageResources.loadData(name)
        let built = try Table3D.fromU8(n: n, bytes: bytes)
        return state.withLock { state in
            if let existing = state.tables[key] {
                return existing
            }
            state.tables[key] = built
            return built
        }
    }

    /// Loads (or builds and caches) the 52^3 RPD->sRGB `Table3D` for a `(ColorEngineKind, PrintLutKind)` pair.
    /// Stable `Table3D.cacheToken` across calls guarantees Metal texture cache reuse and zero collisions.
    package func rpdTable(for engine: ColorEngineKind, printLut: PrintLutKind) throws -> Table3D {
        switch printLut {
        case .kodak:
            return try table(named: engine.rpdTableResource, n: 52)
        case .modern:
            let key = "\(printLut.tableIdentity(for: engine))#52"
            if let cached = state.withLock({ $0.tables[key] }) {
                return cached
            }

            let base = try table(named: engine.rpdTableResource, n: 52)
            let built = PrintLutBuilder.buildModernTable(from: base)
            return state.withLock { state in
                if let existing = state.tables[key] {
                    return existing
                }
                state.tables[key] = built
                return built
            }
        }
    }

    package func purge() {
        state.withLock { state in
            state.tables.removeAll()
            state.prodTables.removeAll()
        }
    }
}
