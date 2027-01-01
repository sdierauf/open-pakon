import Foundation

/// Clean-room port of FDIA's class stage (`0x3bea0` subject -> `0x397c8` kao -> `0x2e8b8` class map).
package enum FrontierClassOwn {
    package static func classMapsOwn(
        imgS: [UInt16],
        w: Int,
        h: Int,
        post: [UInt16],
        pw: Int,
        ph: Int,
        tbl: [Int16],
        par: [UInt8]
    ) throws -> (n: UInt8, scores: [Int64], cls: [UInt8]) {
        guard tbl.count >= 4096 else {
            throw FrontierError.invalidData("tbl too short: \(tbl.count)")
        }
        let wi = Int16(truncatingIfNeeded: w)
        let hi = Int16(truncatingIfNeeded: h)
        let face: [Int16] = [0, 0, wi, hi, wi, hi, wi / 2, hi / 2]
        let srcRgb = imgS.map { Int16(bitPattern: $0) }
        var dstMask = [UInt8](repeating: 0, count: w * h)
        var outBoxes = [FrontierSubject.SubjectBox](repeating: FrontierSubject.SubjectBox(), count: 256)
        var outCount: UInt8 = 0

        let retS = FrontierSubject.fun1003bea0(
            face,
            tbl,
            srcRgb,
            wi,
            hi,
            &dstMask,
            wi,
            hi,
            &outBoxes,
            &outCount
        )
        guard retS == 0 else {
            throw FrontierError.runtimeError("subject 0x3bea0 returned \(retS)")
        }

        let n = Int(outCount)
        var scores = [Int64]()
        scores.reserveCapacity(n)
        if n > 0 {
            var cands = outBoxes[0..<n].map { b in
                FrontierKao.KaoCandidate(
                    x0: UInt16(bitPattern: b.x0),
                    y0: UInt16(bitPattern: b.y0),
                    x1: UInt16(bitPattern: b.x1),
                    y1: UInt16(bitPattern: b.y1),
                    score: UInt16(bitPattern: b.classId),
                    pad: UInt16(bitPattern: b.label)
                )
            }
            let pwi = Int16(truncatingIfNeeded: pw)
            let phi = Int16(truncatingIfNeeded: ph)
            let kimg = FrontierKao.KaoImage(
                data: post,
                width: pwi,
                height: phi,
                boxW: pwi,
                boxH: phi,
                centerX: pwi / 2,
                centerY: phi / 2
            )
            let retK = FrontierKao.fun100397c8FromDict(kimg, par, Int8(truncatingIfNeeded: outCount), &cands)
            guard retK == 0 else {
                throw FrontierError.runtimeError("kao 0x397c8 returned \(retK)")
            }
            for c in cands {
                scores.append(Int64(c.score))
            }
        }

        let lat = try FrontierUnits.lattice(h: Int64(h), w: Int64(w), pct: 5)
        let th = Int(lat.shape.0)
        let tw = Int(lat.shape.1)
        let (mx, my, sx, sy) = lat.par
        let srcImg = FrontierClassMap.ClassImage(data: dstMask, width: wi, height: hi)
        let grid = FrontierClassMap.ClassMapGrid(
            startX: Int32(truncatingIfNeeded: mx),
            startY: Int32(truncatingIfNeeded: my),
            stepX: Int32(truncatingIfNeeded: sx),
            stepY: Int32(truncatingIfNeeded: sy)
        )
        var dstImg = FrontierClassMap.ClassImage(
            data: [UInt8](repeating: 0, count: tw * th),
            width: Int16(truncatingIfNeeded: tw),
            height: Int16(truncatingIfNeeded: th)
        )
        let retM = FrontierClassMap.rebuildClassMap(src: srcImg, cropWidth: wi, cropHeight: hi, grid: grid, dst: &dstImg)
        guard retM == 0 else {
            throw FrontierError.runtimeError("class_map 0x2e8b8 returned \(retM)")
        }

        return (outCount, scores, dstImg.data)
    }
}
