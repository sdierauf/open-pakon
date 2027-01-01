import Foundation

public struct CalResult: Equatable, Sendable {
    public var gain: [Int32] = [0, 0, 0]
    public var off: [Int32] = [0, 0, 0]
    public var cur: [UInt32] = [0, 0, 0, 0]
    public var duty: [UInt16] = [0, 0, 0, 0]
    public var linePx: Int = 0
    public var px0: Int = 0
    public var blackPx: Int = 0
    public var ir: Bool = false
    public var linesDark: Int = 0
    public var linesBright: Int = 0
    public var dark: [Double] = []
    public var bright: [Double] = []

    public init() {}

    public init(record r: CalRecord) {
        self.gain = r.gain
        self.off = r.off
        self.cur = r.cur
        self.duty = r.duty
        self.linePx = r.linePx
        self.linesDark = r.linesDark
        self.linesBright = r.linesBright
        self.dark = r.dark
        self.bright = r.bright
    }

    public static func tableMean(_ t: [Double], linePx: Int, c: Int, p0: Int, p1: Int) -> Double {
        guard p1 > p0 else { return 0.0 }
        let start = c * linePx + p0
        let end = c * linePx + p1
        var s = 0.0
        for i in start..<end { s += t[i] }
        return s / Double(p1 - p0)
    }
}

public struct LiveInfo: Sendable {
    public var rowSamples: Int
    public var width: Int
    public var ir: Bool
    public var film: FilmKind
    public var cal: CalResult
    public var scanDuty: [UInt16]

    public init(rowSamples: Int, width: Int, ir: Bool, film: FilmKind, cal: CalResult, scanDuty: [UInt16]) {
        self.rowSamples = rowSamples
        self.width = width
        self.ir = ir
        self.film = film
        self.cal = cal
        self.scanDuty = scanDuty
    }
}

public protocol LiveTap: AnyObject {
    func configure(_ info: LiveInfo)
    func push(_ bytes: Data)
}

public final class NoopLiveTap: LiveTap {
    public init() {}
    public func configure(_ info: LiveInfo) {}
    public func push(_ bytes: Data) {}
}
