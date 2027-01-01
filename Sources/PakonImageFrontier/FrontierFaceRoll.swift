import Foundation

package struct FrontierFaces: Sendable {
    package var prog: (FrontierCascadeProgram, [UInt8])?
    package var vt: FrontierVerifyTables
    package var pb: FrontierPoseBox

    package init(prog: (FrontierCascadeProgram, [UInt8])?, vt: FrontierVerifyTables, pb: FrontierPoseBox) {
        self.prog = prog
        self.vt = vt
        self.pb = pb
    }
}

/// The face roll driver (`face_roll.rs`).
package struct FrontierFaceRoll: Equatable, Sendable {
    package var records: [[FrontierRect]]
    package var on: [Double]
    package var off: [Double]
    package var delta: [Double]
    package var detected: [Bool]
    package var seconds: [Double]

    package init(
        records: [[FrontierRect]],
        on: [Double],
        off: [Double],
        delta: [Double],
        detected: [Bool],
        seconds: [Double]
    ) {
        self.records = records
        self.on = on
        self.off = off
        self.delta = delta
        self.detected = detected
        self.seconds = seconds
    }

    package static func detectFrame(
        cx: inout FrontierSearch.Ctx,
        post: FrontierPost,
        lut: [UInt8]
    ) throws -> [FrontierRect] {
        let im = try FrontierImg8.makeImg8(post: post, lut: lut)
        return try FrontierSearch.detect(cx: &cx, img8: im, w: post.w, h: post.h, order: FrontierSearch.order)
    }

    package static func detectRoll(
        d: FrontierClsData,
        lut: [UInt8],
        f: FrontierFaces,
        posts: [FrontierPost],
        known: [[FrontierRect]?]? = nil,
        workers: Int
    ) throws -> FrontierFaceRoll {
        try detectRollImpl(d: d, lut: lut, f: f, disp: nil, posts: posts, known: known, workers: workers)
    }

    package static func detectRoll(
        d: FrontierClsData,
        lut: [UInt8],
        f: FrontierFaces,
        disp: inout FrontierSearch.CascadeDispatch,
        posts: [FrontierPost],
        known: [[FrontierRect]?]? = nil,
        workers: Int
    ) throws -> FrontierFaceRoll {
        var wrapper: FrontierSearch.CascadeDispatch? = disp
        defer {
            if let updated = wrapper {
                disp = updated
            }
        }
        return try detectRollImpl(d: d, lut: lut, f: f, disp: &wrapper, posts: posts, known: known, workers: workers)
    }

    private static func detectRollImpl(
        d: FrontierClsData,
        lut: [UInt8],
        f: FrontierFaces,
        disp: UnsafeMutablePointer<FrontierSearch.CascadeDispatch?>?,
        posts: [FrontierPost],
        known: [[FrontierRect]?]? = nil,
        workers: Int
    ) throws -> FrontierFaceRoll {
        let n = posts.count
        guard n > 0 else {
            throw FrontierError.invalidDimensions("empty roll")
        }
        if let known, known.count != n {
            throw FrontierError.invalidDimensions("known: one entry per frame")
        }
        func one(_ cx: inout FrontierSearch.Ctx, _ j: Int) throws -> ([FrontierRect], Bool, Double) {
            if let k = known, let r = k[j] {
                return (r, false, 0.0)
            }
            let t0 = DispatchTime.now().uptimeNanoseconds
            let r = try detectFrame(cx: &cx, post: posts[j], lut: lut)
            let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000_000.0
            return (r, true, dt)
        }

        let det: [([FrontierRect], Bool, Double)]
        if let dispPtr = disp, let dp = dispPtr.pointee {
            var cx = FrontierSearch.Ctx(d: dp, vt: f.vt, pb: f.pb)
            var tmp = [([FrontierRect], Bool, Double)]()
            tmp.reserveCapacity(n)
            for j in 0..<n {
                tmp.append(try one(&cx, j))
            }
            dispPtr.pointee = cx.d
            det = tmp
        } else {
            guard let (p, image) = f.prog else {
                throw FrontierError.missingInput("no cascade program and no dispatcher")
            }
            let dispatchCache = try FrontierCascade.DispatchCache(p: p, image: image)
            let bs = (0..<n).map { ($0, $0 + 1) }
            det = try FrontierBanding.parMap(bands: bs, workers: workers) { j, _ in
                let rc = FrontierSearch.RustCascade(p: p, image: image, cache: dispatchCache)
                var cx = FrontierSearch.Ctx(d: rc, vt: f.vt, pb: f.pb)
                return try one(&cx, j)
            }
        }

        let records = det.map { $0.0 }
        let onRes = try FrontierFacePath.analyseRoll(
            d: d,
            ims: posts,
            faces: records,
            tabs: nil,
            densS: 1.0,
            densBeta: 0.0,
            win: 3,
            workers: workers
        )
        let offRes = try FrontierFacePath.analyseRoll(
            d: d,
            ims: posts,
            faces: nil,
            tabs: onRes.tabs,
            densS: 1.0,
            densBeta: 0.0,
            win: 3,
            workers: workers
        )
        let on = onRes.frames.map { $0.off }
        let off = offRes.frames.map { $0.off }
        let delta = zip(on, off).map { $0 - $1 }
        return FrontierFaceRoll(
            records: records,
            on: on,
            off: off,
            delta: delta,
            detected: det.map { $0.1 },
            seconds: det.map { $0.2 }
        )
    }
}
