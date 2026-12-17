import Foundation

public struct DxEntry: Equatable, Sendable {
    public var ty: UInt8
    public var hi: UInt8
    public var flag: UInt8
    public var b: [UInt8] // 3 bytes

    public init(ty: UInt8 = 0, hi: UInt8 = 0, flag: UInt8 = 0, b: [UInt8] = [0, 0, 0]) {
        self.ty = ty
        self.hi = hi
        self.flag = flag
        self.b = b
    }

    public var position: UInt16 {
        (UInt16(b[0]) << 8) | UInt16(b[1])
    }

    public var code: DxCode? {
        ty == DX.code ? DxCode.decode(self) : nil
    }
}

public struct DxCode: Equatable, Sendable {
    public var frameRaw: UInt8
    public var product: UInt8
    public var generation: UInt8
    public var slot: UInt8
    public var parityOk: Bool
    public var valid: Bool

    public static func decode(_ e: DxEntry) -> DxCode {
        let b2 = e.b[0], b3 = e.b[1], b4 = e.b[2]
        let ones = b2.nonzeroBitCount + b3.nonzeroBitCount + (b4 & 0x1F).nonzeroBitCount
        let parityOk = (ones % 2) == 0
        return DxCode(
            frameRaw: ((b3 & 0x01) << 6) | (b2 >> 2),
            product: ((b4 & 0x1F) << 2) | (b3 >> 6),
            generation: (b3 >> 1) & 0x0F,
            slot: e.flag,
            parityOk: parityOk,
            valid: parityOk && (b3 & 0x20) == 0 && (b2 & 0x02) == 0
        )
    }
}

public struct DxBlock: Equatable, Sendable, CustomStringConvertible {
    public var position: UInt16
    public var entries: [DxEntry]

    public var description: String {
        let n = entries.count
        var s = String(format: "pos 0x%04x, %d entr%@", position, n, n == 1 ? "y" : "ies")
        for e in entries {
            if let c = e.code {
                let note = c.valid ? "" : (c.parityOk ? " INVALID" : " BAD-PARITY")
                s += "; code \(DX.frameLabel(c.frameRaw)) \(c.product)/\(c.generation) slot \(c.slot)\(note)"
            } else if e.ty == DX.none {
                s += "; none"
            } else {
                s += String(format: "; type %d flag 0x%02x pos 0x%04x", e.ty, e.flag, e.position)
            }
        }
        return s
    }
}

public struct DxRollCode: Equatable, Sendable {
    public var frameRaw: UInt8
    public var slot: UInt8
    public var position: UInt16?
}

public struct DxFilmVotes: Equatable, Sendable {
    public var product: UInt8
    public var generation: UInt8
    public var votes: UInt32
}

public struct DxRoll: Equatable, Sendable, CustomStringConvertible {
    public static let rollMax = 512
    public static let rollFilms = 8

    public var blocks: UInt32 = 0
    public var entries: UInt32 = 0
    public var codes: UInt32 = 0
    public var rejected: UInt32 = 0
    public var typeCount: [UInt32] = Array(repeating: 0, count: 16)
    public var films: [DxFilmVotes] = []
    public var code: [DxRollCode] = []
    private var lastPosition: UInt16? = nil

    public init() {}

    public mutating func add(_ b: DxBlock) {
        blocks += 1
        for e in b.entries {
            entries += 1
            typeCount[Int(e.ty)] += 1
            if e.ty == DX.position {
                lastPosition = e.position
                continue
            }
            guard let c = e.code else { continue }
            if !c.valid {
                rejected += 1
                continue
            }
            codes += 1
            if let i = films.firstIndex(where: { $0.product == c.product && $0.generation == c.generation }) {
                films[i].votes += 1
            } else if films.count < Self.rollFilms {
                films.append(DxFilmVotes(product: c.product, generation: c.generation, votes: 1))
            }
            if code.count < Self.rollMax {
                code.append(DxRollCode(frameRaw: c.frameRaw, slot: c.slot, position: lastPosition))
            }
            lastPosition = nil
        }
    }

    public var film: (UInt8, UInt8)? {
        var best: DxFilmVotes? = nil
        for f in films {
            if best == nil || f.votes > best!.votes {
                best = f
            }
        }
        return best.map { ($0.product, $0.generation) }
    }

    public var description: String {
        guard let (prod, gen) = film else {
            return "no code read (\(blocks) sensor reads, \(entries) entries, \(rejected) rejected)"
        }
        let first = code.first.map { DX.frameLabel($0.frameRaw) } ?? "-"
        let last = code.last.map { DX.frameLabel($0.frameRaw) } ?? "-"
        return "film \(prod)/\(gen), \(codes) codes (\(rejected) rejected), frames \(first)..\(last), \(blocks) sensor reads"
    }
}

public enum DX {
    public static let replyLen = 30
    public static let maxEntries = 5

    public static let none: UInt8 = 0
    public static let code: UInt8 = 3
    public static let position: UInt8 = 5
    public static let edgeA: UInt8 = 7
    public static let edgeB: UInt8 = 8

    public static func parse(_ payload: [UInt8]) -> DxBlock? {
        guard payload.count >= replyLen else { return nil }
        let count = Int(payload[2])
        guard count <= maxEntries else { return nil }
        var entries = [DxEntry]()
        entries.reserveCapacity(count)
        for i in 0..<count {
            let off = 3 + 5 * i
            entries.append(DxEntry(
                ty: payload[off] & 0x0F,
                hi: payload[off] >> 4,
                flag: payload[off + 1],
                b: [payload[off + 2], payload[off + 3], payload[off + 4]]
            ))
        }
        let pos = (UInt16(payload[0]) << 8) | UInt16(payload[1])
        return DxBlock(position: pos, entries: entries)
    }

    public static func frameLabel(_ frameRaw: UInt8) -> String {
        let frame = (frameRaw & 0x7F) >> 1
        let half = (frameRaw & 1) != 0 ? "A" : ""
        switch frame {
        case 62: return "X\(half)"
        case 63: return "00\(half)"
        default: return "\(frame)\(half)"
        }
    }

    public static func frameKey(_ frameRaw: UInt8) -> Int32 {
        let frame = Int32((frameRaw & 0x7F) >> 1)
        let f: Int32
        switch frame {
        case 62: f = -2
        case 63: f = -1
        default: f = frame
        }
        return f * 2 + Int32(frameRaw & 1)
    }

    public static func stripOrder(_ codes: [[UInt8]]) -> ([Int], Bool) {
        func median(_ c: [UInt8]) -> Int32? {
            guard !c.isEmpty else { return nil }
            let k = c.map(frameKey).sorted()
            return k[(k.count - 1) / 2]
        }
        var keys = [(Int32, Int)]()
        keys.reserveCapacity(codes.count)
        var last = Int32.min
        for (i, c) in codes.enumerated() {
            let k = median(c) ?? last
            last = k
            keys.append((k, i))
        }
        keys.sort { a, b in a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }
        let order = keys.map(\.1)
        let moved = order.enumerated().contains { $0.offset != $0.element }
        return (order, moved)
    }
}
