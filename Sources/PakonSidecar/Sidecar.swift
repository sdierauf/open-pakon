import Foundation

public enum SidecarSection: String, CaseIterable, Sendable {
    case film
    case format
    case flat
    case dx
    case strips
    case crops

    public var key: String { rawValue }

    var legacySuffix: String {
        switch self {
        case .film: return ".film"
        case .format: return ".format"
        case .flat: return ".flat.json"
        case .dx: return ".dx.json"
        case .strips: return ".strips.json"
        case .crops: return ".crops.json"
        }
    }

    var legacyIsWord: Bool {
        self == .film || self == .format
    }
}

public enum SidecarError: Error, LocalizedError, Equatable {
    case io(String)
    case invalidFormat(String)
    case newerVersion(path: String, fileVersion: UInt64, supportedVersion: UInt64)

    public var errorDescription: String? {
        switch self {
        case .io(let msg): return msg
        case .invalidFormat(let msg): return msg
        case .newerVersion(let path, let fileVersion, let supported):
            return "\(path): written by a newer version of the app (sidecar version \(fileVersion), this build writes \(supported))"
        }
    }
}

public enum Sidecar {
    public static let version: UInt64 = 1
    private static let lock = NSLock()

    public static func path(for raw: URL) -> URL {
        URL(fileURLWithPath: raw.path + ".json")
    }

    public static func legacyPath(for raw: URL, section: SidecarSection) -> URL {
        URL(fileURLWithPath: raw.path + section.legacySuffix)
    }

    public static func get(_ raw: URL, section: SidecarSection) -> Any? {
        let fromSidecar: Any?
        do {
            fromSidecar = try load(raw)?[section.key]
        } catch {
            fputs("sidecar not read: \(error.localizedDescription)\n", stderr)
            fromSidecar = nil
        }
        return fromSidecar ?? readLegacy(raw, section: section)
    }

    public static func getString(_ raw: URL, section: SidecarSection) -> String? {
        get(raw, section: section) as? String
    }

    public static func getDict(_ raw: URL, section: SidecarSection) -> [String: Any]? {
        get(raw, section: section) as? [String: Any]
    }

    public static func set(_ raw: URL, section: SidecarSection, value: Any) throws {
        lock.lock()
        defer { lock.unlock() }
        var map = try loadForWrite(raw)
        map["version"] = NSNumber(value: version)
        map[section.key] = value
        try store(raw, map: map)
        try? FileManager.default.removeItem(at: legacyPath(for: raw, section: section))
    }

    @discardableResult
    public static func consolidate(_ raw: URL) throws -> Int {
        let fm = FileManager.default
        let found = SidecarSection.allCases.filter { section in
            var isDir: ObjCBool = false
            let p = legacyPath(for: raw, section: section).path
            return fm.fileExists(atPath: p, isDirectory: &isDir) && !isDir.boolValue
        }
        if found.isEmpty { return 0 }

        lock.lock()
        defer { lock.unlock() }
        var map = try loadForWrite(raw)
        var folded: [SidecarSection] = []
        for s in found {
            if map[s.key] != nil {
                folded.append(s)
            } else if let val = readLegacy(raw, section: s) {
                map[s.key] = val
                folded.append(s)
            }
        }
        if folded.isEmpty { return 0 }
        map["version"] = NSNumber(value: version)
        try store(raw, map: map)
        for s in folded {
            try? fm.removeItem(at: legacyPath(for: raw, section: s))
        }
        return folded.count
    }

    // MARK: - Internal helpers

    private static func load(_ raw: URL) throws -> [String: Any]? {
        let p = path(for: raw)
        let data: Data
        do {
            data = try Data(contentsOf: p)
        } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError {
            return nil
        } catch {
            throw SidecarError.io("\(p.path): \(error.localizedDescription)")
        }
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw SidecarError.invalidFormat("\(p.path): \(error.localizedDescription)")
        }
        guard let dict = obj as? [String: Any] else {
            throw SidecarError.invalidFormat("\(p.path): not a JSON object")
        }
        return dict
    }

    private static func readLegacy(_ raw: URL, section: SidecarSection) -> Any? {
        let p = legacyPath(for: raw, section: section)
        guard let text = try? String(contentsOf: p, encoding: .utf8) else { return nil }
        if section.legacyIsWord {
            let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return word.isEmpty ? nil : word
        }
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private static func versionOf(_ map: [String: Any]) -> UInt64 {
        guard let num = map["version"] as? NSNumber else { return 0 }
        if CFGetTypeID(num) == CFBooleanGetTypeID() { return 0 }
        let v = num.int64Value
        return v >= 0 ? UInt64(v) : 0
    }

    private static func loadForWrite(_ raw: URL) throws -> [String: Any] {
        let map = try load(raw) ?? [:]
        let v = versionOf(map)
        if v > version {
            throw SidecarError.newerVersion(path: path(for: raw).path, fileVersion: v, supportedVersion: version)
        }
        return map
    }

    private static func store(_ raw: URL, map: [String: Any]) throws {
        let p = path(for: raw)
        let tmp = URL(fileURLWithPath: raw.path + ".json.tmp")
        let rendered = try render(map)
        guard let data = rendered.data(using: .utf8) else {
            throw SidecarError.io("\(tmp.path): utf8 encoding failed")
        }
        do {
            try data.write(to: tmp, options: [])
            if rename(tmp.path, p.path) != 0 {
                let err = String(cString: strerror(errno))
                try? FileManager.default.removeItem(at: tmp)
                throw SidecarError.io("\(p.path): \(err)")
            }
        } catch let e as SidecarError {
            throw e
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw SidecarError.io("\(tmp.path): \(error.localizedDescription)")
        }
    }

    private static func render(_ map: [String: Any]) throws -> String {
        var orderedKeys = ["version"]
        orderedKeys.append(contentsOf: SidecarSection.allCases.map(\.key))
        let knownSet = Set(orderedKeys)

        var lines: [String] = []
        func appendKey(_ k: String, _ v: Any) throws {
            let keyJSON = encodeJSONValue(k)
            let valJSON = encodeJSONValue(v)
            lines.append("  \(keyJSON): \(valJSON)")
        }

        for k in orderedKeys {
            if let v = map[k] {
                try appendKey(k, v)
            }
        }
        for k in map.keys.sorted() where !knownSet.contains(k) {
            if let v = map[k] {
                try appendKey(k, v)
            }
        }
        return "{\n" + lines.joined(separator: ",\n") + "\n}\n"
    }

    public static func encodeJSONValue(_ value: Any) -> String {
        switch value {
        case is NSNull:
            return "null"
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return n.boolValue ? "true" : "false"
            }
            return n.stringValue
        case let s as String:
            if let data = try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes]),
               let arrStr = String(data: data, encoding: .utf8),
               arrStr.count >= 2 {
                return String(arrStr.dropFirst().dropLast())
            }
            return "\"\(s)\""
        case let arr as [Any]:
            if let data = try? JSONSerialization.data(withJSONObject: arr, options: [.sortedKeys, .withoutEscapingSlashes]),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
            return "[]"
        case let dict as [String: Any]:
            if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys, .withoutEscapingSlashes]),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
            return "{}"
        default:
            if JSONSerialization.isValidJSONObject(value),
               let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
            return "null"
        }
    }
}
