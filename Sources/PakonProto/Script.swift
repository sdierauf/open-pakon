import Foundation

public enum ScriptLine: Equatable, Sendable {
    case out([UInt8])
    case image(Int)
    case control(String)
}

public struct ScriptError: Error, LocalizedError, Equatable, Sendable {
    public let line: Int
    public let msg: String

    public init(line: Int, msg: String) {
        self.line = line
        self.msg = msg
    }

    public var errorDescription: String? {
        "script line \(line): \(msg)"
    }
}

public enum ScriptParser {
    private static func hexPrefix(_ s: Substring) -> [UInt8] {
        let bytes = Array(s.utf8)
        func nib(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        var out = [UInt8]()
        var i = 0
        while i + 1 < bytes.count {
            guard let h = nib(bytes[i]), let l = nib(bytes[i + 1]) else { break }
            out.append((h << 4) | l)
            i += 2
        }
        return out
    }

    public static func parse(_ text: String) throws -> [ScriptLine] {
        var out = [ScriptLine]()
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for (idx, raw) in lines.enumerated() {
            let lineNum = idx + 1
            var line = raw
            if line.hasSuffix("\r") { line = line.dropLast() }
            while let last = line.last, last.isWhitespace { line = line.dropLast() }
            guard let kind = line.first else { continue }
            let rest = line.dropFirst(min(2, line.count)).drop(while: { $0.isWhitespace })
            switch kind {
            case "#":
                continue
            case "O":
                out.append(.out(hexPrefix(rest)))
            case "M":
                let tok = rest.split(whereSeparator: { $0.isWhitespace }).first ?? ""
                guard let n = Int(tok), n >= 0 else {
                    throw ScriptError(line: lineNum, msg: "bad image length \"\(tok)\"")
                }
                out.append(.image(n))
            case "C":
                out.append(.control(String(rest)))
            default:
                throw ScriptError(line: lineNum, msg: "unknown line \"\(line)\"")
            }
        }
        return out
    }

    public static func parseFile(_ url: URL) throws -> [ScriptLine] {
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw ScriptError(line: 0, msg: "\(url.path): \(error.localizedDescription)")
        }
        return try parse(text)
    }

    public static func isFrameSafe(_ bytes: [UInt8]) -> Bool {
        guard let f = try? Frame.parse(bytes), f.isSafeOutbound(allowBootloaderProbe: true) else { return false }
        let isBoot = BusAddress(rawValue: f.addr)?.isBootloader ?? false
        if isBoot {
            // Only the 5-byte presence probe 04 03 <addr> 00 00 is permitted to a bootloader address.
            return bytes.count == 5
        }
        // Reject service-only DX pot writes (LOW 0x94 / 0x96).
        if f.rawType == PacketType.write.rawValue,
           (f.addr == BusAddress.picL.rawValue || f.addr == BusAddress.picLPlus.rawValue),
           f.data.count >= 3,
           (f.data[2] == 0x94 || f.data[2] == 0x96) {
            return false
        }
        return true
    }

    public static func parseControl(_ text: String) -> ControlXfer? {
        let w = text.split(whereSeparator: { $0.isWhitespace })
        guard w.count >= 5,
              let bm = UInt8(w[0], radix: 16),
              let rq = UInt8(w[1], radix: 16),
              let wv = UInt16(w[2], radix: 16),
              let wi = UInt16(w[3], radix: 16),
              let wl = UInt16(w[4], radix: 16) else { return nil }
        var data = [UInt8]()
        if (bm & 0x80) == 0, w.count >= 6 {
            let s = Array(w[5].utf8)
            var i = 0
            while i + 1 < s.count {
                guard let b = UInt8(String(decoding: s[i..<(i + 2)], as: UTF8.self), radix: 16) else { return nil }
                data.append(b)
                i += 2
            }
        }
        return ControlXfer(requestType: bm, request: rq, value: wv, index: wi, length: wl, data: data)
    }

    public static func isControlSafe(_ x: ControlXfer) -> Bool {
        let ty = (x.requestType >> 5) & 3
        if ty == 3 { return false }
        if ty == 2 && x.request == 0xA2 { return false }
        return true
    }

    public static func checkScript(_ lines: [ScriptLine]) throws {
        for (i, l) in lines.enumerated() {
            switch l {
            case .out(let b):
                guard isFrameSafe(b) else {
                    throw ScriptError(line: i + 1, msg: "unsafe frame in script")
                }
            case .control(let s):
                guard let x = parseControl(s), isControlSafe(x) else {
                    throw ScriptError(line: i + 1, msg: "unsafe or invalid control transfer in script")
                }
            case .image:
                break
            }
        }
    }
}
