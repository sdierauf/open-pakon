import Foundation
import Synchronization
import PakonFoundation

public enum SidecarSection: String, CaseIterable, Sendable {
    case film
    case format
    case flat
    case dx
    case strips
    case crops
    case edits

    public var key: String { rawValue }

    var legacySuffix: String {
        switch self {
        case .film: return ".film"
        case .format: return ".format"
        case .flat: return ".flat.json"
        case .dx: return ".dx.json"
        case .strips: return ".strips.json"
        case .crops: return ".crops.json"
        case .edits: return ".edits.json"
        }
    }

    var legacyIsWord: Bool {
        self == .film || self == .format
    }
}

public enum SidecarError: Error, LocalizedError, Equatable, Sendable {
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

/// Strictly `Sendable`, `Codable`, `Equatable` internal JSON representation used inside `Sidecar`
/// so all locked file I/O operates on value types without `@unchecked Sendable`.
enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    case unsigned(UInt64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(any value: Any) throws(SidecarError) {
        switch value {
        case is NSNull:
            self = .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else {
                let d = n.doubleValue
                guard d.isFinite else {
                    throw SidecarError.invalidFormat("non-finite number cannot be encoded as JSON: \(n)")
                }
                if CFNumberIsFloatType(n) {
                    self = .double(d)
                } else if d >= Double(Int64.max) {
                    self = .unsigned(n.uint64Value)
                } else {
                    self = .integer(n.int64Value)
                }
            }
        case let s as String:
            self = .string(s)
        case let arr as [Any]:
            var out: [JSONValue] = []
            out.reserveCapacity(arr.count)
            for item in arr {
                out.append(try JSONValue(any: item))
            }
            self = .array(out)
        case let dict as [String: Any]:
            var out: [String: JSONValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = try JSONValue(any: v)
            }
            self = .object(out)
        default:
            throw SidecarError.invalidFormat("value of type \(type(of: value)) is not a valid JSON object")
        }
    }

    var foundationObject: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return NSNumber(value: b)
        case .integer(let i): return NSNumber(value: i)
        case .unsigned(let u): return NSNumber(value: u)
        case .double(let d): return NSNumber(value: d)
        case .string(let s): return s
        case .array(let arr): return arr.map(\.foundationObject)
        case .object(let obj): return obj.mapValues(\.foundationObject)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .integer(i)
        } else if let u = try? container.decode(UInt64.self) {
            self = .unsigned(u)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .integer(let i): try container.encode(i)
        case .unsigned(let u): try container.encode(u)
        case .double(let d): try container.encode(d)
        case .string(let s): try container.encode(s)
        case .array(let arr): try container.encode(arr)
        case .object(let obj): try container.encode(obj)
        }
    }

    func encodeJSONString() throws(SidecarError) -> String {
        switch self {
        case .null:
            return "null"
        case .bool(let b):
            return b ? "true" : "false"
        case .integer(let i):
            return String(i)
        case .unsigned(let u):
            return String(u)
        case .double(let d):
            guard d.isFinite else {
                throw SidecarError.invalidFormat("non-finite number cannot be encoded as JSON: \(d)")
            }
            return NSNumber(value: d).stringValue
        case .string(let s):
            let data: Data
            do {
                data = try JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])
            } catch {
                throw SidecarError.invalidFormat("string JSON encoding failed: \(error.localizedDescription)")
            }
            guard let arrStr = String(data: data, encoding: .utf8),
                  arrStr.count >= 2 else {
                throw SidecarError.invalidFormat("string JSON encoding produced invalid UTF-8")
            }
            return String(arrStr.dropFirst().dropLast())
        case .array:
            let obj = foundationObject
            guard JSONSerialization.isValidJSONObject(obj) else {
                throw SidecarError.invalidFormat("array is not a valid JSON object")
            }
            let data: Data
            do {
                data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
            } catch {
                throw SidecarError.invalidFormat("array JSON encoding failed: \(error.localizedDescription)")
            }
            guard let str = String(data: data, encoding: .utf8) else {
                throw SidecarError.invalidFormat("array JSON encoding produced invalid UTF-8")
            }
            return str
        case .object:
            let obj = foundationObject
            guard JSONSerialization.isValidJSONObject(obj) else {
                throw SidecarError.invalidFormat("dictionary is not a valid JSON object")
            }
            let data: Data
            do {
                data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
            } catch {
                throw SidecarError.invalidFormat("dictionary JSON encoding failed: \(error.localizedDescription)")
            }
            guard let str = String(data: data, encoding: .utf8) else {
                throw SidecarError.invalidFormat("dictionary JSON encoding produced invalid UTF-8")
            }
            return str
        }
    }
}

public enum Sidecar {
    public static let version: UInt64 = 1
    private static let lock = Mutex(())

    public static func path(for raw: URL) -> URL {
        URL(fileURLWithPath: raw.path + ".json")
    }

    public static func legacyPath(for raw: URL, section: SidecarSection) -> URL {
        URL(fileURLWithPath: raw.path + section.legacySuffix)
    }

    /// Reads the entire sidecar (and any missing legacy section files) in a single locked pass.
    public static func readAll(_ raw: URL) -> [SidecarSection: Any] {
        let sections: [SidecarSection: JSONValue] = lock.withLock { _ in
            let dict: [String: JSONValue]?
            do {
                dict = try load(raw)
            } catch {
                fputs("sidecar not read: \(error.localizedDescription)\n", stderr)
                dict = nil
            }
            var out: [SidecarSection: JSONValue] = [:]
            for section in SidecarSection.allCases {
                if let val = dict?[section.key] ?? readLegacy(raw, section: section) {
                    out[section] = val
                }
            }
            return out
        }
        return sections.mapValues(\.foundationObject)
    }

    public static func get(_ raw: URL, section: SidecarSection) -> Any? {
        let value: JSONValue? = lock.withLock { _ in
            let fromSidecar: JSONValue?
            do {
                fromSidecar = try load(raw)?[section.key]
            } catch {
                fputs("sidecar not read: \(error.localizedDescription)\n", stderr)
                fromSidecar = nil
            }
            return fromSidecar ?? readLegacy(raw, section: section)
        }
        return value?.foundationObject
    }

    public static func getString(_ raw: URL, section: SidecarSection) -> String? {
        get(raw, section: section) as? String
    }

    public static func getDict(_ raw: URL, section: SidecarSection) -> [String: Any]? {
        get(raw, section: section) as? [String: Any]
    }

    public static func set(_ raw: URL, section: SidecarSection, value: Any) throws(SidecarError) {
        let jsonValue = try JSONValue(any: value)
        try lock.withLock { _ throws(SidecarError) in
            var map = try loadForWrite(raw)
            map["version"] = .unsigned(version)
            map[section.key] = jsonValue
            try store(raw, map: map)
            try? FileManager.default.removeItem(at: legacyPath(for: raw, section: section))
        }
    }

    @discardableResult
    public static func consolidate(_ raw: URL) throws(SidecarError) -> Int {
        let fm = FileManager.default
        let found = SidecarSection.allCases.filter { section in
            var isDir: ObjCBool = false
            let p = legacyPath(for: raw, section: section).path
            return fm.fileExists(atPath: p, isDirectory: &isDir) && !isDir.boolValue
        }
        if found.isEmpty { return 0 }

        return try lock.withLock { _ throws(SidecarError) -> Int in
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
            map["version"] = .unsigned(version)
            try store(raw, map: map)
            for s in folded {
                try? fm.removeItem(at: legacyPath(for: raw, section: s))
            }
            return folded.count
        }
    }

    // MARK: - Internal helpers

    private static func load(_ raw: URL) throws(SidecarError) -> [String: JSONValue]? {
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
        var out: [String: JSONValue] = [:]
        out.reserveCapacity(dict.count)
        for (k, v) in dict {
            out[k] = try JSONValue(any: v)
        }
        return out
    }

    private static func readLegacy(_ raw: URL, section: SidecarSection) -> JSONValue? {
        let p = legacyPath(for: raw, section: section)
        guard let text = try? String(contentsOf: p, encoding: .utf8) else { return nil }
        if section.legacyIsWord {
            let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return word.isEmpty ? nil : .string(word)
        }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return try? JSONValue(any: obj)
    }

    private static func versionOf(_ map: [String: JSONValue], path: String) throws(SidecarError) -> UInt64 {
        guard let rawVersion = map["version"] else {
            return 0
        }
        switch rawVersion {
        case .bool:
            throw SidecarError.invalidFormat("\(path): invalid sidecar version (boolean)")
        case .integer(let i):
            guard i >= 0 else {
                throw SidecarError.invalidFormat("\(path): invalid sidecar version (negative integer)")
            }
            return UInt64(i)
        case .unsigned(let u):
            return u
        case .double(let d):
            guard d.isFinite else {
                throw SidecarError.invalidFormat("\(path): invalid sidecar version (non-finite number)")
            }
            guard d >= 0 else {
                throw SidecarError.invalidFormat("\(path): invalid sidecar version (negative number)")
            }
            guard d.rounded(.towardZero) == d else {
                throw SidecarError.invalidFormat("\(path): invalid sidecar version (non-integer number)")
            }
            if d >= Double(UInt64.max) {
                throw SidecarError.newerVersion(path: path, fileVersion: UInt64.max, supportedVersion: version)
            }
            return UInt64(d)
        case .null, .string, .array, .object:
            throw SidecarError.invalidFormat("\(path): invalid sidecar version (expected non-negative integer)")
        }
    }

    private static func loadForWrite(_ raw: URL) throws(SidecarError) -> [String: JSONValue] {
        let p = path(for: raw).path
        let map = try load(raw) ?? [:]
        let v = try versionOf(map, path: p)
        if v > version {
            throw SidecarError.newerVersion(path: p, fileVersion: v, supportedVersion: version)
        }
        return map
    }

    private static func store(_ raw: URL, map: [String: JSONValue]) throws(SidecarError) {
        let p = path(for: raw)
        let rendered = try render(map)
        guard let data = rendered.data(using: .utf8) else {
            throw SidecarError.io("\(p.path): utf8 encoding failed")
        }
        do {
            try AtomicFileWriter.write(data, to: p, createParentDirectory: false, sync: true)
        } catch {
            throw SidecarError.io(error.localizedDescription)
        }
    }

    private static func render(_ map: [String: JSONValue]) throws(SidecarError) -> String {
        var orderedKeys = ["version"]
        orderedKeys.append(contentsOf: SidecarSection.allCases.map(\.key))
        let knownSet = Set(orderedKeys)

        var lines: [String] = []
        func appendKey(_ k: String, _ v: JSONValue) throws(SidecarError) {
            let keyJSON = try JSONValue.string(k).encodeJSONString()
            let valJSON = try v.encodeJSONString()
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
        (try? encodeJSONValueThrowing(value)) ?? "null"
    }

    public static func encodeJSONValueThrowing(_ value: Any) throws(SidecarError) -> String {
        try JSONValue(any: value).encodeJSONString()
    }
}
