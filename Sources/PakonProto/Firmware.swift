import Foundation

public struct ControlXfer: Equatable, Sendable {
    public var requestType: UInt8
    public var request: UInt8
    public var value: UInt16
    public var index: UInt16
    public var length: UInt16
    public var data: [UInt8]

    public init(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, length: UInt16, data: [UInt8]) {
        self.requestType = requestType
        self.request = request
        self.value = value
        self.index = index
        self.length = length
        self.data = data
    }
}

public struct FirmwareSequence: Equatable, Sendable {
    public var xfers: [ControlXfer]
    public var personalityAt: Int
}

public enum FirmwareError: Error, LocalizedError, Equatable, Sendable {
    case hex(String)
    case badRecord(UInt32)

    public var errorDescription: String? {
        switch self {
        case .hex(let e): return "firmware HEX: \(e)"
        case .badRecord(let a): return String(format: "firmware record at 0x%x does not fit the FX2 load", a)
        }
    }
}

public enum FirmwareBuilder {
    private static let cpucsEzUsb: UInt16 = 0x7F92
    private static let cpucsFx2: UInt16 = 0xE600
    private static let extRam: UInt32 = 0x2000

    private static func out(_ req: UInt8, _ value: UInt16, _ data: [UInt8]) -> ControlXfer {
        ControlXfer(requestType: 0x40, request: req, value: value, index: 0, length: UInt16(data.count), data: data)
    }

    private static func cpucs(_ v: inout [ControlXfer], _ b: UInt8) {
        v.append(out(0xA0, cpucsEzUsb, [b]))
        v.append(out(0xA0, cpucsFx2, [b]))
    }

    public static func build(stage1: String, mainImage: String) throws -> FirmwareSequence {
        let s1: [HexChunk]
        let main: [HexChunk]
        do {
            s1 = try IntelHex.parse(stage1)
            main = try IntelHex.parse(mainImage)
        } catch let e as HexError {
            throw FirmwareError.hex(e.localizedDescription)
        }
        for c in s1 + main {
            if c.data.count > 16 || c.addr > 0xFFFF {
                throw FirmwareError.badRecord(c.addr)
            }
        }
        if let bad = s1.first(where: { $0.addr >= extRam }) {
            throw FirmwareError.badRecord(bad.addr)
        }

        var v = [ControlXfer]()
        cpucs(&v, 1)
        cpucs(&v, 1)
        for c in s1 { v.append(out(0xA0, UInt16(c.addr), c.data)) }
        cpucs(&v, 0)
        v.append(out(0xA4, 0x00A1, []))
        let personalityAt = v.count
        v.append(ControlXfer(requestType: 0xC0, request: 0xA9, value: 0, index: 0, length: 8, data: []))
        for c in main where c.addr >= extRam { v.append(out(0xA3, UInt16(c.addr), c.data)) }
        cpucs(&v, 1)
        for c in main where c.addr < extRam { v.append(out(0xA0, UInt16(c.addr), c.data)) }
        cpucs(&v, 1)
        cpucs(&v, 0)
        return FirmwareSequence(xfers: v, personalityAt: personalityAt)
    }

    public static func personalityIsF135(_ rec: [UInt8]) -> Bool {
        rec.count >= 7 && Array(rec[0..<7]) == [0xC0, 0x05, 0x0F, 0x35, 0xF2, 0x07, 0xAA]
    }

    public static func parsePakfw(_ text: String) -> [ControlXfer] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("#") }
            .compactMap { line -> ControlXfer? in
                let w = line.split(whereSeparator: { $0.isWhitespace })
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
    }
}
