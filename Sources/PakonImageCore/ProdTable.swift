import Foundation

public struct FilmInfo: Codable, Equatable, Sendable {
    public var name: String?
    public var iso: UInt32
    public var product: Int32
    public var generation: Int32

    public init(name: String?, iso: UInt32, product: Int32, generation: Int32) {
        self.name = name
        self.iso = iso
        self.product = product
        self.generation = generation
    }
}

package struct ProdTable: Sendable {
    private var entries: [Int32: (String, [UInt32])]

    package init(entries: [Int32: (String, [UInt32])] = [:]) {
        self.entries = entries
    }

    package static func path(repoRoot: URL) -> URL {
        repoRoot.appendingPathComponent("oem/ansel/common/common-ProdCodeTable.dpi")
    }

    package static func read(url: URL) -> ProdTable {
        ResourceTableCache.shared.prodTable(at: url)
    }

    static func readUncached(url: URL) -> ProdTable {
        guard let data = try? Data(contentsOf: url) else { return ProdTable() }
        let latin = String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        return parse(latin)
    }

    private static let labelFixes: [(String, String)] = [
        ("Illford", "Ilford"),
        ("Fujicolohr", "Fujicolor"),
        ("Kodakcolgold", "Kodacolor Gold"),
    ]

    private struct ProductGenerationKey: Hashable, Sendable {
        let product: Int32
        let generation: Int32
    }

    private static let modernGenerationFallbacks: [ProductGenerationKey: (String, UInt32)] = [
        ProductGenerationKey(product: 95, generation: 7): ("Kodak UltraMax 400", 400),
        ProductGenerationKey(product: 95, generation: 11): ("Kodak Ektar 100", 100),
        ProductGenerationKey(product: 97, generation: 10): ("Kodak 800", 800),
    ]

    private static let modernFallbacks: [Int32: (String, [UInt32])] = [
        95: ("Kodak Ektar 100", Array(repeating: 100, count: 16)),
    ]

    private static func pythonTitle(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        var prevCased = false
        for ch in s {
            if ch.isLetter {
                out.append(contentsOf: prevCased ? ch.lowercased() : ch.uppercased())
                prevCased = true
            } else {
                out.append(ch)
                prevCased = false
            }
        }
        return out
    }

    package static func parse(_ text: String) -> ProdTable {
        var out: [Int32: (String, [UInt32])] = [:]
        var product: Int32?
        var label = ""
        @inline(__always) func isDigits(_ s: Substring) -> Bool {
            !s.isEmpty && s.allSatisfy(\.isASCII) && s.allSatisfy { $0 >= "0" && $0 <= "9" }
        }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("#") {
                var words = s.dropFirst().split(whereSeparator: { $0.isWhitespace })
                if words.first == "ProdCode" { words.removeFirst() }
                if let w = words.first, isDigits(w) {
                    product = Int32(w)
                    label = words.dropFirst().joined(separator: " ")
                }
                continue
            }
            let speeds = s.split(whereSeparator: { $0.isWhitespace })
            if let p = product, speeds.count == 16, speeds.allSatisfy(isDigits) {
                let vals = speeds.map { UInt32($0) ?? 0 }
                out[p] = (label, vals)
                product = nil
            }
        }
        return ProdTable(entries: out)
    }

    package func lookup(product: Int32, generation: Int32) -> FilmInfo? {
        guard generation >= 0 && generation < 16 else { return nil }
        let label: String
        let iso: UInt32
        let applyTitleCase: Bool
        if let (entryLabel, speeds) = entries[product], Int(generation) < speeds.count, speeds[Int(generation)] != 0 {
            label = entryLabel
            iso = speeds[Int(generation)]
            applyTitleCase = true
        } else if let (fallbackLabel, fallbackIso) = Self.modernGenerationFallbacks[ProductGenerationKey(product: product, generation: generation)] {
            label = fallbackLabel
            iso = fallbackIso
            applyTitleCase = false
        } else if let (fallbackLabel, speeds) = Self.modernFallbacks[product] {
            label = fallbackLabel
            iso = speeds[Int(generation)]
            applyTitleCase = true
        } else {
            return nil
        }
        guard iso != 0 else { return nil }
        var name: String? = label.isEmpty ? nil : (applyTitleCase ? Self.pythonTitle(label) : label)
        if var n = name {
            for (wrong, right) in Self.labelFixes {
                n = n.replacingOccurrences(of: wrong, with: right)
            }
            let isoStr = String(iso)
            if !n.split(whereSeparator: { $0.isWhitespace }).contains(where: { $0 == isoStr }) {
                n = "\(n) \(iso)"
            }
            name = n
        }
        return FilmInfo(name: name, iso: iso, product: product, generation: generation)
    }
}
