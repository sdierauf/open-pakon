import Foundation
import PakonProto
import PakonSidecar
import PakonImageCore

public struct StripInfo: Codable, Equatable, Sendable {
    public var start: Int
    public var end: Int
    public var fed: Int

    public init(start: Int, end: Int, fed: Int) {
        self.start = start
        self.end = end
        self.fed = fed
    }
}

public struct FedStrip: Equatable, Sendable {
    public var rows: Range<Int>
    public var film: Int?
    public var dx: [UInt8]

    public init(rows: Range<Int>, film: Int? = nil, dx: [UInt8] = []) {
        self.rows = rows
        self.film = film
        self.dx = dx
    }
}

private struct StripSegment: Equatable {
    var old: Range<Int>
    var newAt: Int
    var newLen: Int
    var dropped: Int
}

public struct RowMap: Equatable {
    public let oldRows: Int
    private let segs: [StripSegment]

    fileprivate init(oldRows: Int, segs: [StripSegment]) {
        self.oldRows = oldRows
        self.segs = segs
    }

    public func map(_ row: Int) -> Int {
        guard let g = segs.first(where: { row < $0.old.upperBound }) ?? segs.last else {
            return row
        }
        let rel = max(0, row - g.old.lowerBound)
        let afterDrop = max(0, rel - g.dropped)
        return g.newAt + min(afterDrop, max(0, g.newLen - 1))
    }
}

public struct StripPlan: Equatable {
    public var ranges: [Range<Int>]
    public var strips: [StripInfo]
    public var reordered: Bool
    public var moved: RowMap?

    public var repacked: Bool {
        reordered || moved != nil
    }
}

private struct FileStripJSON: Codable {
    var start: Int
    var film: Int?
    var end: Int
    var dx: [UInt8]?
}

private struct StripsFileJSON: Codable {
    var version: UInt32
    var row_samples: Int
    var strips: [FileStripJSON]
}

public enum Strips {
    public static func planForRaw(_ raw: URL, rows: Int, rowSamples: Int) -> StripPlan? {
        guard let val = Sidecar.get(raw, section: .strips) else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: val, options: []),
              let f = try? JSONDecoder().decode(StripsFileJSON.self, from: data) else {
            fputs("strips not used: invalid strips json\n", stderr)
            return nil
        }
        guard f.version == 1 && f.row_samples == rowSamples else {
            fputs("strips not used: version \(f.version), \(f.row_samples) samples per row (raw has \(rowSamples))\n", stderr)
            return nil
        }
        let fed = f.strips.map {
            let lo = max(0, $0.start)
            let hi = max(lo, $0.end)
            return FedStrip(rows: lo..<hi, film: $0.film, dx: $0.dx ?? [])
        }
        return plan(fed, rows: rows)
    }

    public static func plan(_ strips: [FedStrip], rows: Int) -> StripPlan? {
        var kept: [(Int, Range<Int>, Range<Int>)] = []
        for (i, f) in strips.enumerated() {
            let from = f.film.map { max(0, $0 - pakonLeadRows) } ?? 0
            let end = min(f.rows.upperBound, rows)
            let oldRange = min(f.rows.lowerBound, rows)..<max(min(f.rows.lowerBound, rows), end)
            let newStart = min(max(f.rows.lowerBound, from), end)
            let newRange = newStart..<end
            if !newRange.isEmpty {
                kept.append((i, oldRange, newRange))
            }
        }
        if kept.isEmpty { return nil }

        let trimmed = kept.contains { $0.2.lowerBound > $0.1.lowerBound }
        let codes = kept.map { strips[$0.0].dx }
        let (order, reordered) = DX.stripOrder(codes)

        var ranges: [Range<Int>] = []
        var outStrips: [StripInfo] = []
        var segs: [StripSegment] = []
        var at = 0
        var oldAt = 0

        for k in order {
            let (i, oldRange, newRange) = kept[k]
            let start = (reordered || trimmed) ? at : newRange.lowerBound
            let oldStart = reordered ? oldAt : oldRange.lowerBound
            ranges.append(newRange)
            outStrips.append(StripInfo(start: start, end: start + newRange.count, fed: i + 1))
            segs.append(StripSegment(
                old: oldStart..<(oldStart + oldRange.count),
                newAt: start,
                newLen: newRange.count,
                dropped: newRange.lowerBound - oldRange.lowerBound
            ))
            at = start + newRange.count
            oldAt = oldStart + oldRange.count
        }

        let moved = trimmed ? RowMap(oldRows: reordered ? oldAt : rows, segs: segs) : nil
        return StripPlan(ranges: ranges, strips: outStrips, reordered: reordered, moved: moved)
    }

    public static func frameStrips(rgb: ImageU16, strips: [StripInfo], positive: Bool, format: FrameFormat) -> (starts: [Int], length: Int, pitch: Int) {
        if strips.isEmpty {
            return Framing.frameGrid(ribbon: rgb, positive: positive, format: format)
        }
        let rows = rgb.rows
        let (block, nomLength, nomPitch) = Framing.geometry(width: rgb.cols, format: format)
        let minStripRows = nomLength * 88 / 100
        let validRanges: [Range<Int>] = strips.compactMap { st in
            let lo = max(0, min(st.start, rows))
            let hi = max(lo, min(st.end, rows))
            let r = lo..<hi
            return r.count >= minStripRows ? r : nil
        }
        guard !validRanges.isEmpty else {
            return ([], nomLength, nomPitch)
        }
        if validRanges.count == 1 {
            let r = validRanges[0]
            let (s, len, pitch) = Framing.frameGrid(ribbon: rgb, rowRange: r, positive: positive, format: format)
            return (s.map { $0 + r.lowerBound }, len, pitch)
        }
        var allWidths: [Int] = []
        var allPitches: [Int] = []
        var allRunL: [[Int?]] = []
        var allRunR: [[Int?]] = []
        var stripRuns: [(runL: [[Int?]], runR: [[Int?]])] = []
        var bands = 1
        for r in validRanges {
            let m = Framing.measureSegment(ribbon: rgb, rowRange: r, positive: positive, format: format)
            bands = m.bands
            allRunL.append(contentsOf: m.runLeftEdges)
            allRunR.append(contentsOf: m.runRightEdges)
            stripRuns.append((m.runLeftEdges, m.runRightEdges))
        }
        let shapeL = Framing.learnRollShape(allRunL, isLeft: true, bands: bands)
        let shapeR = Framing.learnRollShape(allRunR, isLeft: false, bands: bands)
        for sr in stripRuns {
            let (w, p) = Framing.summarizeRuns(
                runLeftEdges: sr.runL,
                runRightEdges: sr.runR,
                shapeL: shapeL,
                shapeR: shapeR,
                bands: bands,
                nomLength: nomLength,
                nomPitch: nomPitch
            )
            allWidths.append(contentsOf: w)
            allPitches.append(contentsOf: p)
        }
        let (effLength, effPitch) = Framing.consistentGeometry(
            widths: allWidths,
            pitches: allPitches,
            nomLength: nomLength,
            nomPitch: nomPitch,
            block: block
        )
        var starts: [Int] = []
        for r in validRanges {
            let (s, _, _) = Framing.frameGrid(
                ribbon: rgb,
                rowRange: r,
                positive: positive,
                format: format,
                forcedLength: effLength,
                forcedPitch: effPitch,
                forcedShapeL: shapeL,
                forcedShapeR: shapeR
            )
            starts.append(contentsOf: s.map { $0 + r.lowerBound })
        }
        return (starts, effLength, effPitch)
    }

    public static func frameStrips(mapped: NpyArray, strips: [StripInfo], positive: Bool, format: FrameFormat) -> (starts: [Int], length: Int, pitch: Int) {
        if strips.isEmpty {
            return Framing.frameGrid(mapped: mapped, positive: positive, format: format)
        }
        let rows = mapped.shape.count >= 1 ? mapped.shape[0] : 0
        let cols = mapped.shape.count >= 2 ? mapped.shape[1] : 0
        let (block, nomLength, nomPitch) = Framing.geometry(width: cols, format: format)
        let minStripRows = nomLength * 88 / 100
        let validRanges: [Range<Int>] = strips.compactMap { st in
            let lo = max(0, min(st.start, rows))
            let hi = max(lo, min(st.end, rows))
            let r = lo..<hi
            return r.count >= minStripRows ? r : nil
        }
        guard !validRanges.isEmpty else {
            return ([], nomLength, nomPitch)
        }
        if validRanges.count == 1 {
            let r = validRanges[0]
            let (s, len, pitch) = Framing.frameGrid(mapped: mapped, rowRange: r, positive: positive, format: format)
            return (s.map { $0 + r.lowerBound }, len, pitch)
        }
        var allWidths: [Int] = []
        var allPitches: [Int] = []
        var allRunL: [[Int?]] = []
        var allRunR: [[Int?]] = []
        var stripRuns: [(runL: [[Int?]], runR: [[Int?]])] = []
        var bands = 1
        for r in validRanges {
            let m = Framing.measureSegment(mapped: mapped, rowRange: r, positive: positive, format: format)
            bands = m.bands
            allRunL.append(contentsOf: m.runLeftEdges)
            allRunR.append(contentsOf: m.runRightEdges)
            stripRuns.append((m.runLeftEdges, m.runRightEdges))
        }
        let shapeL = Framing.learnRollShape(allRunL, isLeft: true, bands: bands)
        let shapeR = Framing.learnRollShape(allRunR, isLeft: false, bands: bands)
        for sr in stripRuns {
            let (w, p) = Framing.summarizeRuns(
                runLeftEdges: sr.runL,
                runRightEdges: sr.runR,
                shapeL: shapeL,
                shapeR: shapeR,
                bands: bands,
                nomLength: nomLength,
                nomPitch: nomPitch
            )
            allWidths.append(contentsOf: w)
            allPitches.append(contentsOf: p)
        }
        let (effLength, effPitch) = Framing.consistentGeometry(
            widths: allWidths,
            pitches: allPitches,
            nomLength: nomLength,
            nomPitch: nomPitch,
            block: block
        )
        var starts: [Int] = []
        for r in validRanges {
            let (s, _, _) = Framing.frameGrid(
                mapped: mapped,
                rowRange: r,
                positive: positive,
                format: format,
                forcedLength: effLength,
                forcedPitch: effPitch,
                forcedShapeL: shapeL,
                forcedShapeR: shapeR
            )
            starts.append(contentsOf: s.map { $0 + r.lowerBound })
        }
        return (starts, effLength, effPitch)
    }
}
