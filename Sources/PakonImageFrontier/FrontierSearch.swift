import Foundation

package typealias FrontierPoseBox = FrontierSearch.PoseBox

/// The face candidate search (`search.rs`).
package enum FrontierSearch {
    package static let scaleQ10: [Int64] = [1024, 813, 645]
    package static let levelLast: Int = 3
    package static let angle: [Int32] = [0, -30, 30, 0]
    package static let poseOf: [Int64] = [0, 1, 3, 2]
    package static let maxRec: Int = 20
    package static let patchBuf: Int = 0xcb1
    package static let order: [Int64] = [0, 3, 9, 0xb, 1, 0xa, 8, 2, 4, 6, 5, 7]
    package static let short: Int64 = 384
    private static let poseBoxVA: Int = 0x101de720

    private static func passOf(_ k: Int64) -> (Int, Int) {
        switch k {
        case 0: return (0, 0)
        case 1: return (0, 2)
        case 2: return (1, 1)
        case 3: return (1, 0)
        case 4: return (1, 2)
        case 5: return (3, 1)
        case 6: return (3, 0)
        case 7: return (3, 2)
        case 8: return (2, 1)
        case 9: return (2, 0)
        case 10: return (2, 2)
        case 11: return (0, 1)
        default: return (0, 0)
        }
    }

    @inline(__always)
    private static func cdiv(_ a: Int64, _ b: Int64) throws -> Int64 {
        guard b != 0 else { throw FrontierError.runtimeError("division by zero") }
        return a / b
    }

    @inline(__always)
    private static func fdiv(_ a: Int64, _ b: Int64) throws -> Int64 {
        guard b != 0 else { throw FrontierError.runtimeError("division by zero") }
        let q = a / b
        return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
    }

    @inline(__always)
    private static func s16(_ v: Int64) -> Int64 {
        Int64(Int16(truncatingIfNeeded: v))
    }

    @inline(__always)
    private static func s32(_ v: Int64) -> Int64 {
        Int64(Int32(truncatingIfNeeded: v))
    }

    @inline(__always)
    package static func round16(_ v: Int64) -> Int64 {
        (v + (((v >> 3) & 0xffff_ffff) >> 28)) >> 4
    }

    /// The node corner table (`12 x 4` `Int16`, Q10) from the cascade table image (`va - 0x10000000`).
    package typealias PoseBox = [[Int16]]

    package static func poseBox(_ image: [UInt8]) throws -> PoseBox {
        try poseBox(image: image)
    }

    package static func poseBox(image: [UInt8]) throws -> PoseBox {
        let o = poseBoxVA - 0x1000_0000
        guard o >= 0 && o + 96 <= image.count else {
            throw FrontierError.invalidData("pose_box outside the image")
        }
        var t = [[Int16]](repeating: [Int16](repeating: 0, count: 4), count: 12)
        for i in 0..<48 {
            let p = o + 2 * i
            let u = UInt16(image[p]) | (UInt16(image[p + 1]) << 8)
            t[i / 4][i % 4] = Int16(bitPattern: u)
        }
        return t
    }

    package struct Node: Equatable, Sendable {
        package var prev: Int?
        package var next: Int?
        package var y: Int64 = 0
        package var x: Int64 = 0
        package var size: Int64 = 0
        package var score: Int64 = 0
        package var kind: Int64 = 0
        package var pose: Int64 = 0
        package var c6: Int64 = 0
        package var c7: Int64 = 0
        package var c8: Int64 = 0
        package var c9: Int64 = 0
        package var group: Int64 = 0
        package var level: Int64 = 0
        package var flag: Int64 = -1

        package init() {}
    }

    package struct List: Sendable {
        package var n: [Node] = []

        package init() {}

        @discardableResult
        package mutating func newNode() -> Int {
            n.append(Node())
            return n.count - 1
        }

        package func headOf(_ start: Int) -> Int {
            var i = start
            while let p = n[i].prev { i = p }
            return i
        }

        package func tailOf(_ start: Int) -> Int {
            var i = start
            while let nx = n[i].next { i = nx }
            return i
        }

        package func chain(_ i: Int) -> [Node] {
            var o = [Node]()
            var c: Int? = headOf(i)
            while let k = c {
                o.append(n[k])
                c = n[k].next
            }
            return o
        }

        package func countVerified(_ i: Int) -> Int {
            var cur = headOf(i)
            var k = 0
            while let nx = n[cur].next {
                if n[cur].flag == 0 { k += 1 }
                cur = nx
            }
            return k
        }

        fileprivate mutating func unlink(_ nodeIdx: Int) -> Int? {
            let nxt = n[nodeIdx].next
            let prv = n[nodeIdx].prev
            switch (prv, nxt) {
            case (nil, .some(let x)):
                n[x].prev = nil
            case (nil, nil):
                return nil
            case (.some(let p), nil):
                n[p].next = nil
            case (.some(let p), .some(let x)):
                n[p].next = x
                n[x].prev = p
            }
            return nxt
        }
    }

    package typealias Lst = [[Int16]] // 3 arrays

    /// `0x1007a898`: one node per entry whose score exceeds `thr`; returns the new blank end node.
    package static func addNodes(
        l: inout List,
        lst: Lst,
        tail: Int,
        scale: Int64,
        angle: Int64,
        pose: Int64,
        thr: Int64,
        group: Int64,
        level: Int64,
        pb: PoseBox
    ) throws -> Int {
        let xs = lst[0]
        let ys = lst[1]
        let sc = lst[2]
        var p6 = tail
        for i in 0..<sc.count {
            l.n[p6].score = Int64(sc[i])
            var p3 = p6
            if thr < l.n[p6].score {
                p3 = l.newNode()
                let a = try cdiv((Int64(ys[i]) * 16 + 0x100) * 0x400 + 0x2000, scale)
                let b = try cdiv((Int64(xs[i]) * 16 + 0x100) * 0x400 + 0x2000, scale)
                let pbIdx = Int((try cdiv(angle, 0x1e) + 1 + pose * 3) & 0xffff)
                guard pbIdx >= 0 && pbIdx < pb.count else {
                    throw FrontierError.invalidData("pose_box index")
                }
                let t = pb[pbIdx]
                let c9 = s32(try cdiv(Int64(t[0]) << 10, scale) - 8 + b)
                let c7 = s32(try cdiv(Int64(t[1]) << 10, scale) - 8 + a)
                let c8 = s32(try cdiv(Int64(t[2]) << 10, scale) - 8 + b)
                let c6 = s32(try cdiv(Int64(t[3]) << 10, scale) - 8 + a)
                l.n[p6].flag = -1
                l.n[p6].y = s32(a - 8)
                l.n[p6].size = s16(scale)
                l.n[p6].x = s32(b - 8)
                l.n[p6].group = group
                l.n[p6].level = level
                l.n[p6].c9 = c9
                l.n[p6].c7 = c7
                l.n[p6].c8 = c8
                l.n[p6].c6 = c6
                l.n[p6].kind = s16(pose * 0x5a + angle)
                l.n[p6].pose = pose
                l.n[p6].next = p3
                l.n[p3].prev = p6
            }
            p6 = p3
        }
        return p6
    }

    /// `0x1007c83c`: drop candidates that lie inside a larger or better neighbour; returns the head.
    package static func merge(l: inout List, head initialHead: Int) throws -> Int {
        var head = initialHead
        if l.n[head].next == nil { return head }
        var local10 = head
        var p6 = head
        while true {
            var p3 = l.headOf(local10)
            if l.n[p3].next != nil {
                while true {
                    if p3 == p6 {
                        guard let nx = l.n[p3].next else { throw FrontierError.runtimeError("merge: past the end") }
                        p3 = nx
                    } else {
                        let a = l.n[p6]
                        let b = l.n[p3]
                        let f1 = Double(Float(a.size))
                        let f2 = Double(Float(b.size))
                        let c = 0.5
                        if f1 < Double(Float(f2 * c)) && Double(Float(f1 * c)) < f2 {
                            guard let nx = l.n[p3].next else { throw FrontierError.runtimeError("merge: past the end") }
                            p3 = nx
                        } else {
                            let dy0 = round16(a.y - b.y)
                            let dy = dy0 == 0 ? 0 : s32(dy0 &* dy0)
                            let dx0 = round16(a.x - b.x)
                            let dx = dx0 == 0 ? 0 : s32(dx0 &* dx0)
                            let r0 = try cdiv(0x8000, a.size) + cdiv(0x8000, b.size)
                            let r = r0 == 0 ? 0 : s32(r0 &* r0)
                            if round16(r) <= s32(dy &+ dx) {
                                guard let nx = l.n[p3].next else { throw FrontierError.runtimeError("merge: past the end") }
                                p3 = nx
                            } else {
                                let fa = b.flag
                                let fb = a.flag
                                let lt = a.score < b.score
                                let drop: Bool
                                switch (fa, fb) {
                                case (1, 1), (0, 0), (-1, -1): drop = !lt
                                case (1, 0): drop = true
                                default: drop = (fa == -1 && fb == 0)
                                }
                                if !drop {
                                    guard let nx = l.n[p3].next else { throw FrontierError.runtimeError("merge: past the end") }
                                    p3 = nx
                                } else {
                                    guard let nx = l.unlink(p3) else { throw FrontierError.runtimeError("merge: unlinked the end node") }
                                    p3 = nx
                                    if l.n[p3].prev == nil { local10 = p3 }
                                }
                            }
                        }
                    }
                    if l.n[p3].next == nil { break }
                }
            }
            guard let nx6 = l.n[p6].next else { throw FrontierError.runtimeError("merge: past the end") }
            p6 = nx6
            head = local10
            if l.n[p6].next == nil { break }
        }
        return head
    }

    /// `0x1007caa0`: node coordinates from the working size back to the input size.
    package static func rescale(l: inout List, head: Int, scale: Int64) throws {
        var n = head
        @inline(__always)
        func q(_ v: Int64) throws -> Int64 {
            s32(try cdiv(v * 0x400 + 0x2000, scale) - 8)
        }
        while let nx = l.n[n].next {
            l.n[n].y = try q(l.n[n].y)
            l.n[n].x = try q(l.n[n].x)
            l.n[n].size = s16(try cdiv(l.n[n].size * scale, 1024))
            l.n[n].c6 = try q(l.n[n].c6)
            l.n[n].c8 = try q(l.n[n].c8)
            l.n[n].c7 = try q(l.n[n].c7)
            l.n[n].c9 = try q(l.n[n].c9)
            n = nx
        }
    }

    private static func crop(
        img: FrontierPyramid.Grey,
        x0: Int64,
        y0: Int64,
        w initialW: Int64,
        h initialH: Int64,
        buf: inout [UInt8]
    ) throws -> (Int64, Int64) {
        let hh = Int64(img.h)
        let ww = Int64(img.w)
        let x = max(x0, 0)
        let y = max(y0, 0)
        var w = initialW
        var h = initialH
        if ww - 1 < x + w { w = ww - x - 1 }
        if hh - 1 < y + h { h = hh - y - 1 }
        if w > 0 && h > 0 {
            let wu = Int(w)
            guard Int(h) * wu <= buf.count else {
                throw FrontierError.invalidDimensions("crop larger than the patch buffer")
            }
            for r in 0..<Int(h) {
                let s = Int((y + Int64(r)) * ww + x)
                guard s >= 0 && s + wu <= img.p.count else {
                    throw FrontierError.invalidDimensions("crop source")
                }
                let d = r * wu
                buf.replaceSubrange(d..<(d + wu), with: img.p[s..<(s + wu)])
            }
        }
        return (w, h)
    }

    private static func patchOrigin(_ n: Node) -> (Int64, Int64) {
        var a = n.x * n.size
        var b = n.size * n.y
        a += ((a >> 3) & 0xffff_ffff) >> 28
        b += ((b >> 3) & 0xffff_ffff) >> 28
        @inline(__always)
        func f(_ v: Int64) -> Int64 {
            ((((v >> 13) & 0xffff_ffff) >> 22) + (v >> 4)) >> 10
        }
        return (f(a), f(b))
    }

    private static func level(_ sets: [[FrontierPyramid.Grey]], g: Int64, lv: Int64) throws -> FrontierPyramid.Grey {
        guard g >= 0 && lv >= 0 && Int(g) < sets.count && Int(lv) < sets[Int(g)].count else {
            throw FrontierError.invalidData("set \(g) level \(lv)")
        }
        return sets[Int(g)][Int(lv)]
    }

    /// `0x1007d488`: second-stage test of every untested node.
    package static func verifyNodes(
        l: inout List,
        sets: [[FrontierPyramid.Grey]],
        head: Int,
        vt: FrontierVerify.Tables
    ) throws -> Int {
        var buf = [UInt8](repeating: 0, count: patchBuf)
        var cnt = 0
        var cur: Int? = head
        while let n = cur {
            guard let nxt = l.n[n].next else { break }
            if l.n[n].flag != -1 {
                if l.n[n].flag == 0 { cnt += 1 }
                cur = nxt
                continue
            }
            l.n[n].flag = 1
            let nd = l.n[n]
            let img = try level(sets, g: nd.group, lv: nd.level)
            let side: Int64 = (nd.kind % 0x5a) == 0 ? 0x2c : 0x39
            let (qx, qy) = patchOrigin(nd)
            func attempt(_ im: FrontierPyramid.Grey, _ x0: Int64, _ y0: Int64) throws -> Int64? {
                let (w, h) = try crop(img: im, x0: x0, y0: y0, w: side, h: side, buf: &buf)
                if w > 0x20 && h > 0x20 {
                    let (r, sc) = try FrontierVerify.checkPatch(
                        t: vt,
                        buf: buf,
                        w: Int(w),
                        h: Int(h),
                        pose: Int32(nd.pose),
                        kind: Int32(nd.kind)
                    )
                    if r == 1 {
                        guard let s = sc else { throw FrontierError.runtimeError("accepted without a score") }
                        return Int64(s)
                    }
                }
                return nil
            }
            var found = try attempt(img, qx - (side >> 1), qy - (side >> 1))
            if found == nil {
                var g = nd.group + 1
                var lv = nd.level
                if g == 3 { g = 0; lv += 1 }
                let im2 = try level(sets, g: g, lv: lv)
                let x0 = try cdiv(qx * Int64(im2.w), Int64(img.w)) - (side >> 1)
                let y0 = try cdiv(qy * Int64(im2.h), Int64(img.h)) - (side >> 1)
                found = try attempt(im2, x0, y0)
                if found == nil {
                    var g3 = nd.group - 1
                    var lv3 = nd.level
                    if g3 == -1 { g3 = 2; lv3 -= 1 }
                    if lv3 >= 0 {
                        let im3 = try level(sets, g: g3, lv: lv3)
                        let x03 = try cdiv(qx * Int64(im3.w), Int64(img.w)) - (side >> 1)
                        let y03 = try cdiv(qy * Int64(im3.h), Int64(img.h)) - (side >> 1)
                        found = try attempt(im3, x03, y03)
                    }
                }
            }
            if let sc = found {
                l.n[n].flag = 0
                l.n[n].score = s16(sc)
                cnt += 1
            }
            cur = nxt
        }
        return cnt
    }

    package struct MaskRef {
        package var m: [UInt8]
        package var mh: Int64
        package var mw: Int64

        package init(m: [UInt8], mh: Int64, mw: Int64) {
            self.m = m
            self.mh = mh
            self.mw = mw
        }
    }

    private static func candidates(
        rows: Int64,
        cols: Int64,
        last: Bool,
        mask: MaskRef?
    ) throws -> ([Int64], [Int64]) {
        let off: Int64 = last ? 0x19 : 0x20
        let ymax = rows - off
        let xmax = cols - off
        var xs = [Int64]()
        var ys = [Int64]()
        if ymax < 0 || xmax < 0 { return (xs, ys) }
        var y: Int64 = 0
        while y <= ymax {
            var x: Int64 = 0
            while x <= xmax {
                if let m = mask {
                    let my = try fdiv(y * (m.mh - 1), rows - 1)
                    let mx = try fdiv(x * (m.mw - 1), cols - 1)
                    if !(mx < m.mw && my < m.mh) {
                        x += 3
                        continue
                    }
                    if my < 0 || mx < 0 {
                        throw FrontierError.invalidDimensions("mask index below 0")
                    }
                    let idx = Int(my * m.mw + mx)
                    guard idx < m.m.count else {
                        throw FrontierError.invalidDimensions("mask index")
                    }
                    if m.m[idx] == 0 {
                        x += 3
                        continue
                    }
                }
                xs.append(x)
                ys.append(y)
                x += 3
            }
            y += 3
        }
        return (xs, ys)
    }

    private static func refineList(
        xs: [Int16],
        ys: [Int16],
        sc: [Int16],
        ymax: Int64,
        xmax: Int64
    ) -> ([Int16], [Int16]) {
        var ox = [Int16]()
        var oy = [Int16]()
        for i in 0..<xs.count {
            if sc[i] <= 9 { continue }
            for dy in Int64(-1)...Int64(1) {
                for dx in Int64(-1)...Int64(1) {
                    if dy == 0 && dx == 0 { continue }
                    let y = Int64(ys[i]) + dy
                    let x = Int64(xs[i]) + dx
                    if y >= 0 && y <= ymax && x >= 0 && x <= xmax {
                        ox.append(Int16(truncatingIfNeeded: x))
                        oy.append(Int16(truncatingIfNeeded: y))
                    }
                }
            }
        }
        return (ox, oy)
    }

    package protocol CascadeDispatch {
        mutating func dispatch(
            levels: [FrontierCascade.Level],
            first: Int,
            n: Int,
            lst: [[Int16]],
            variant: Int,
            pose: Int32,
            kind: Int
        ) throws -> Lst
    }

    package struct RustCascade: CascadeDispatch {
        package var p: FrontierCascade.Program
        package var image: [UInt8]
        package var cache: FrontierCascade.DispatchCache?

        package init(p: FrontierCascade.Program, image: [UInt8], cache: FrontierCascade.DispatchCache? = nil) {
            self.p = p
            self.image = image
            self.cache = cache
        }

        package mutating func dispatch(
            levels: [FrontierCascade.Level],
            first: Int,
            n: Int,
            lst: [[Int16]],
            variant: Int,
            pose: Int32,
            kind: Int
        ) throws -> Lst {
            try FrontierCascade.dispatch(
                p: p,
                image: image,
                levels: levels,
                first: first,
                n: n,
                lst: lst,
                variant: variant,
                pose: pose,
                kind: kind,
                cache: cache
            )
        }
    }

    package struct Ctx {
        package var d: CascadeDispatch
        package var vt: FrontierVerify.Tables
        package var pb: PoseBox

        package init(d: CascadeDispatch, vt: FrontierVerify.Tables, pb: PoseBox) {
            self.d = d
            self.vt = vt
            self.pb = pb
        }
    }

    /// `0x1007be74`: scan the pyramid sets, level 3 down to 0, set 2 down to 0.
    package static func scan(
        l: inout List,
        cx: inout Ctx,
        sets: [[FrontierPyramid.Grey]],
        tail: Int,
        variant: Int,
        pose: Int64,
        mask: MaskRef?
    ) throws -> Int {
        try scanImpl(l: &l, cx: &cx, sets: sets, paddedSets: nil, tail: tail, variant: variant, pose: pose, mask: mask)
    }

    private static func scanImpl(
        l: inout List,
        cx: inout Ctx,
        sets: [[FrontierPyramid.Grey]],
        paddedSets: [[FrontierCascade.Level]]?,
        tail: Int,
        variant: Int,
        pose: Int64,
        mask: MaskRef?
    ) throws -> Int {
        guard l.n[tail].next == nil else {
            throw FrontierError.runtimeError("scan: list does not end in a blank node")
        }
        let ang = Int64(angle[variant])
        var found = 0
        var head = tail
        for lev in stride(from: 3, through: 0, by: -1) {
            for st in stride(from: 2, through: 0, by: -1) {
                if found > 0 {
                    found += 1
                    if found > 3 { break }
                }
                guard st < sets.count && lev < sets[st].count else {
                    throw FrontierError.invalidData("set/level")
                }
                let set = sets[st]
                let img = set[lev]
                let rows = Int64(img.h)
                let cols = Int64(img.w)
                let (xs, ys) = try candidates(rows: rows, cols: cols, last: lev == levelLast, mask: mask)
                let off: Int64 = lev == levelLast ? 0x19 : 0x20
                let ymax = rows - off
                let xmax = cols - off
                var levels = [FrontierCascade.Level]()
                levels.reserveCapacity(3)
                if let pSets = paddedSets, st < pSets.count {
                    let pSet = pSets[st]
                    for r in 0..<3 where lev + r < pSet.count {
                        levels.append(pSet[lev + r])
                    }
                } else {
                    for r in 0..<3 where lev + r < set.count {
                        let g = set[lev + r]
                        levels.append(FrontierCascade.Level(p: g.p, rows: g.h, stride: g.w))
                    }
                }
                let scale = scaleQ10[st] >> lev
                let xs16 = xs.map { Int16(truncatingIfNeeded: $0) }
                let ys16 = ys.map { Int16(truncatingIfNeeded: $0) }
                let z = [Int16](repeating: 0, count: xs16.count)
                let lst = try cx.d.dispatch(
                    levels: levels,
                    first: lev,
                    n: lev,
                    lst: [xs16, ys16, z],
                    variant: Int(pose),
                    pose: Int32(ang),
                    kind: 0
                )
                if !lst[0].isEmpty {
                    head = try merge(l: &l, head: l.headOf(head))
                    head = try addNodes(
                        l: &l,
                        lst: lst,
                        tail: l.tailOf(head),
                        scale: scale,
                        angle: ang,
                        pose: pose,
                        thr: 0x50,
                        group: Int64(st),
                        level: Int64(lev),
                        pb: cx.pb
                    )
                    head = try merge(l: &l, head: l.headOf(head))
                    let c = try verifyNodes(l: &l, sets: sets, head: l.headOf(head), vt: cx.vt)
                    head = l.tailOf(head)
                    if c >= 1 && found == 0 { found = 1 }
                }
                let (x2, y2) = refineList(xs: lst[0], ys: lst[1], sc: lst[2], ymax: ymax, xmax: xmax)
                let l2: Lst
                if x2.isEmpty && cx.d is RustCascade {
                    l2 = [[], [], []]
                } else {
                    let z2 = [Int16](repeating: 0, count: x2.count)
                    l2 = try cx.d.dispatch(
                        levels: levels,
                        first: lev,
                        n: lev,
                        lst: [x2, y2, z2],
                        variant: Int(pose),
                        pose: Int32(ang),
                        kind: 1
                    )
                }
                if !l2[0].isEmpty {
                    head = try addNodes(
                        l: &l,
                        lst: l2,
                        tail: l.tailOf(head),
                        scale: scale,
                        angle: ang,
                        pose: pose,
                        thr: 0x5a,
                        group: Int64(st),
                        level: Int64(lev),
                        pb: cx.pb
                    )
                    head = try merge(l: &l, head: l.headOf(head))
                    let c = try verifyNodes(l: &l, sets: sets, head: l.headOf(head), vt: cx.vt)
                    head = l.tailOf(head)
                    if c >= 1 && found == 0 { found = 1 }
                }
            }
        }
        return l.tailOf(head)
    }

    /// `0x1007b7d8`: the scan passes named by `order` until one node is verified; returns `(list, head)`.
    package static func search(
        cx: inout Ctx,
        sets: [[FrontierPyramid.Grey]],
        scaleQ10: Int64,
        order: [Int64],
        mask: MaskRef?
    ) throws -> (List, Int) {
        var l = List()
        var tail = l.newNode()
        // Pre-pad pyramid levels once when using the real cascade VM so passes never copy levels.
        let paddedSets: [[FrontierCascade.Level]]? = (cx.d is RustCascade)
            ? sets.map { set in set.map { FrontierCascade.Level.makePadded(p: $0.p, rows: $0.h, stride: $0.w) } }
            : nil
        if !order.isEmpty && order[0] != 0xff {
            var k = 0
            while l.countVerified(tail) == 0 {
                let (a, b) = passOf(order[k])
                tail = try scanImpl(l: &l, cx: &cx, sets: sets, paddedSets: paddedSets, tail: tail, variant: b, pose: poseOf[a], mask: mask)
                k += 1
                if k == 12 { break }
                guard k < order.count else { throw FrontierError.invalidData("order index") }
                if order[k] == 0xff { break }
            }
        }
        let head0 = l.headOf(tail)
        try rescale(l: &l, head: head0, scale: scaleQ10)
        let head = try merge(l: &l, head: head0)
        return (l, head)
    }

    /// `0x1007edd4` tail: `[cx, cy, w, h, weight]` of every verified node, at most `maxRec`.
    package static func records(l: List, head: Int) throws -> [[Int64]] {
        var out = [[Int64]]()
        var cur: Int? = head
        while let n = cur {
            guard let nxt = l.n[n].next else { break }
            if out.count >= maxRec { break }
            let m = l.n[n]
            if m.flag == 0 {
                var cx = round16(m.x + 8)
                var cy = round16(m.y + 8)
                let v = try cdiv(0x5000, m.size)
                let d = try fdiv(v, 6)
                switch m.pose {
                case 0: cy -= d
                case 2: cy += d
                case 1: cx += d
                case 3: cx -= d
                default: break
                }
                out.append([cx, cy, v, v, m.score])
            }
            cur = nxt
        }
        return out
    }

    /// `detect.detect(img8 (h, w, 3) u8, order)`: skin mask, the three-set pyramid, search, records.
    package static func detect(
        cx: inout Ctx,
        img8: [UInt8],
        w: Int,
        h: Int,
        order: [Int64]
    ) throws -> [[Int64]] {
        let (_, _, mask) = try FrontierSkin.prestage(img8: img8, w: w, h: h, flag: 0)
        guard mask.m.contains(where: { $0 != 0 }) else {
            return []
        }
        let sets = try FrontierDetectorInput.nodesFromImg8(img8: img8, w: w, h: h).nodes
        let s = min(h, w)
        guard s > 0 else {
            throw FrontierError.invalidDimensions("empty image")
        }
        let scaleVal = Double(short) / Double(s)
        let scaleProd = 1024.0 * scaleVal
        let scale = scaleProd.isFinite ? Int64(scaleProd.rounded(.towardZero)) : 0
        let mr = MaskRef(m: mask.m, mh: Int64(mask.rows), mw: Int64(mask.cols))
        let (l, head) = try search(cx: &cx, sets: sets, scaleQ10: scale, order: order, mask: mr)
        return try records(l: l, head: head)
    }
}
