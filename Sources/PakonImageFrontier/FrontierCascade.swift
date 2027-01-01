import Foundation

public typealias FrontierCascadeProgram = FrontierCascade.Program

/// The face detector's cascade VM (`cascade.rs`).
public enum FrontierCascade {
    private static let nv: Int = 64
    private static let zReg: UInt8 = UInt8(nv - 1)

    private enum Opd {
        case none
        case reg(UInt8)
        case regMask(UInt8, UInt32)
        case imm(UInt32)
        case slot(UInt16)
        case slotMask(UInt16, UInt32)
        case slotSx(UInt16, UInt8)
        case subSx(UInt8, UInt8)
        case mem(size: UInt8, signed: Bool, r1: Int8, k1: UInt32, r2: Int8, k2: UInt32, disp: UInt32, site: UInt32)
    }

    private struct Op {
        var opc: UInt8
        var aux: UInt8
        var tgt: UInt32
        var d: Opd
        var a: Opd
        var b: Opd
    }

    fileprivate enum Src {
        case l(UInt8)
        case i(UInt32)
        case lm(UInt8, UInt32)
        case lSx(UInt8, UInt8)
        case m(UInt16)
        case bad
    }

    fileprivate enum Dst {
        case l(UInt8)
        case m(UInt16)
        case bad
    }

    fileprivate struct MD {
        var size: UInt8
        var signed: Bool
        var r1: UInt8
        var r2: UInt8
        var k1: UInt32
        var k2: UInt32
        var disp: UInt32
        var site: UInt32
    }

    fileprivate enum F {
        case movLL(UInt8, UInt8)
        case movLI(UInt8, UInt32)
        case ldL(UInt8, UInt16)
        case ld4(UInt8, UInt16)
        case ld2s(UInt8, UInt16)
        case ld2u(UInt8, UInt16)
        case ld1s(UInt8, UInt16)
        case ld1u(UInt8, UInt16)
        case stL(UInt16, UInt8)
        case stI(UInt16, UInt32)
        case addLLI(UInt8, UInt8, UInt32)
        case addLLL(UInt8, UInt8, UInt8)
        case subLLL(UInt8, UInt8, UInt8)
        case leaL(UInt8, UInt16)
        case movLM(UInt8, UInt8, UInt32)
        case movLSx(UInt8, UInt8, UInt8)
        case stLM(UInt16, UInt8, UInt32)
        case aluLLL(UInt8, UInt8, UInt8, UInt8)
        case mulLLL(UInt8, UInt8, UInt8)
        case sarLLM(UInt8, UInt8, UInt8, UInt32)
        case cmpLL(UInt8, UInt8)
        case cmpLI(UInt8, UInt32)
        case testLL(UInt8, UInt8)
        case cjLL(UInt8, UInt8, UInt8, UInt32)
        case cjLI(UInt8, UInt8, UInt32, UInt32)
        case tjLL(UInt8, UInt8, UInt8, UInt32)
        case j(UInt32)
        case jcc(UInt8, UInt32)
        case ret
        case mov(Dst, Src)
        case lea(Dst, UInt16)
        case alu(UInt8, Dst, Src, Src)
        case neg(Dst, Src)
        case sar(Dst, Src, Src)
        case mul(Dst, Src, Src)
        case cmp(Src, Src)
        case test(Src, Src)
        case nop
        case fail(UInt16)
        case end
    }

    fileprivate struct Func {
        var va: UInt32
        var initSlots: [(UInt8, UInt8)]
        var ops: [F]
        var md: [MD]
        var errs: [String]
    }

    public struct Program: Sendable {
        fileprivate var funcs: [Func]
        fileprivate var kernels: [UInt32: Int]
        fileprivate var selectors: [UInt32: Int]
        fileprivate var nsites: Int

        public func kernelVAs() -> [UInt32] {
            kernels.keys.sorted()
        }

        public static func decode(_ b: [UInt8]) throws -> Program {
            var i = 0
            func word() throws -> Int32 {
                let o = i * 4
                guard o + 4 <= b.count else {
                    throw FrontierError.invalidData("cascade program truncated")
                }
                i += 1
                let u = UInt32(b[o])
                    | (UInt32(b[o + 1]) << 8)
                    | (UInt32(b[o + 2]) << 16)
                    | (UInt32(b[o + 3]) << 24)
                return Int32(bitPattern: u)
            }
            func reg(_ v: Int32) throws -> UInt8 {
                guard (0..<8).contains(v) else {
                    throw FrontierError.invalidData("register \(v)")
                }
                return UInt8(v)
            }
            func opd(_ w: ArraySlice<Int32>, nslots: Int, sites: inout UInt32) throws -> Opd {
                let base = w.startIndex
                func slot(_ s: Int32) throws -> UInt16 {
                    guard s >= 0 && Int(s) < nslots else {
                        throw FrontierError.invalidData("slot \(s)")
                    }
                    return UInt16(s)
                }
                switch w[base] {
                case 0: return .none
                case 1: return .reg(try reg(w[base + 1]))
                case 2: return .regMask(try reg(w[base + 1]), UInt32(bitPattern: w[base + 2]))
                case 3: return .imm(UInt32(bitPattern: w[base + 1]))
                case 4: return .slot(try slot(w[base + 1]))
                case 5: return .slotMask(try slot(w[base + 1]), UInt32(bitPattern: w[base + 2]))
                case 6: return .slotSx(try slot(w[base + 1]), UInt8(truncatingIfNeeded: w[base + 2]))
                case 7: return .subSx(try reg(w[base + 1]), UInt8(truncatingIfNeeded: w[base + 2]))
                case 8:
                    let size = UInt8(truncatingIfNeeded: w[base + 1] & 15)
                    guard size == 1 || size == 2 || size == 4 else {
                        throw FrontierError.invalidData("access size \(size)")
                    }
                    func rr(_ v: Int32) throws -> Int8 {
                        v == -1 ? -1 : Int8(try reg(v))
                    }
                    let site = sites
                    sites += 1
                    return .mem(
                        size: size,
                        signed: (w[base + 1] & 16) != 0,
                        r1: try rr(w[base + 2]),
                        k1: UInt32(bitPattern: w[base + 3]),
                        r2: try rr(w[base + 4]),
                        k2: UInt32(bitPattern: w[base + 5]),
                        disp: UInt32(bitPattern: w[base + 6]),
                        site: site
                    )
                case let k:
                    throw FrontierError.invalidData("operand kind \(k)")
                }
            }

            let magic = try word()
            let ver = try word()
            guard magic == 0x5249_4346 && ver == 1 else {
                throw FrontierError.invalidData("not a cascade program (FCIR v1)")
            }
            let n = try word()
            var funcs = [Func]()
            var kernels = [UInt32: Int]()
            var selectors = [UInt32: Int]()
            var sites: UInt32 = 0
            for _ in 0..<max(0, Int(n)) {
                let kind = try word()
                let va = UInt32(bitPattern: try word())
                let ns = try word()
                guard (0..<65536).contains(ns) else {
                    throw FrontierError.invalidData("slot count")
                }
                var initArgs = [Int32]()
                initArgs.reserveCapacity(Int(ns))
                for _ in 0..<Int(ns) {
                    let k = try word()
                    guard (-1..<11).contains(k) else {
                        throw FrontierError.invalidData("slot argument \(k)")
                    }
                    initArgs.append(k)
                }
                let no = try word()
                guard no >= 0 else {
                    throw FrontierError.invalidData("op count")
                }
                var ops = [Op]()
                ops.reserveCapacity(Int(no))
                var w = [Int32](repeating: 0, count: 24)
                for _ in 0..<Int(no) {
                    for x in 0..<24 { w[x] = try word() }
                    let opc = w[0]
                    guard (0..<12).contains(opc) else {
                        throw FrontierError.invalidData("opcode \(opc)")
                    }
                    if (opc == 8 || opc == 9) && !(0..<no).contains(w[2]) {
                        throw FrontierError.invalidData("jump target \(w[2])")
                    }
                    ops.append(Op(
                        opc: UInt8(opc),
                        aux: UInt8(truncatingIfNeeded: w[1]),
                        tgt: UInt32(bitPattern: max(w[2], 0)),
                        d: try opd(w[3..<10], nslots: Int(ns), sites: &sites),
                        a: try opd(w[10..<17], nslots: Int(ns), sites: &sites),
                        b: try opd(w[17..<24], nslots: Int(ns), sites: &sites)
                    ))
                }
                let fi = funcs.count
                funcs.append(try lower(va: va, initArgs: initArgs, src: ops))
                if kind == 1 {
                    selectors[va] = fi
                } else {
                    kernels[va] = fi
                }
            }
            guard i * 4 == b.count else {
                throw FrontierError.invalidData("cascade program: trailing bytes")
            }
            return Program(funcs: funcs, kernels: kernels, selectors: selectors, nsites: Int(sites))
        }
    }

    private static func lower(va: UInt32, initArgs: [Int32], src: [Op]) throws -> Func {
        let ns = initArgs.count
        guard 8 + ns < nv else {
            throw FrontierError.invalidData("kernel \(String(va, radix: 16)): \(ns) slots")
        }
        var initSlots = [(UInt8, UInt8)]()
        for (idx, k) in initArgs.enumerated() where k >= 0 {
            initSlots.append((UInt8(8 + idx), UInt8(k)))
        }
        var md = [MD]()
        var errs = [String]()
        var outOps = [F]()
        outOps.reserveCapacity(src.count + 1)

        @inline(__always)
        func slot(_ s: UInt16) -> UInt8 { UInt8(8 + s) }

        func addMem(_ o: Opd) throws -> UInt16 {
            guard case let .mem(size, signed, r1, k1, r2, k2, disp, site) = o else {
                throw FrontierError.invalidData("not a memory operand")
            }
            md.append(MD(
                size: size,
                signed: signed,
                r1: r1 < 0 ? zReg : UInt8(r1),
                r2: r2 < 0 ? zReg : UInt8(r2),
                k1: k1,
                k2: k2,
                disp: disp,
                site: site
            ))
            let idx = md.count - 1
            guard idx <= Int(UInt16.max) else {
                throw FrontierError.invalidData("too many memory operands")
            }
            return UInt16(idx)
        }

        func srcOpd(_ o: Opd) throws -> Src {
            switch o {
            case .none: return .bad
            case .reg(let r): return .l(r)
            case .regMask(let r, let k): return .lm(r, k)
            case .imm(let v): return .i(v)
            case .slot(let s): return .l(slot(s))
            case .slotMask(let s, let k): return .lm(slot(s), k)
            case .slotSx(let s, let b): return .lSx(slot(s), b)
            case .subSx(let r, let b): return .lSx(r, b)
            case .mem: return .m(try addMem(o))
            }
        }

        func fail(_ e: String) throws -> F {
            errs.append(e)
            let idx = errs.count - 1
            guard idx <= Int(UInt16.max) else {
                throw FrontierError.invalidData("errors")
            }
            return .fail(UInt16(idx))
        }

        for op in src {
            let d: Dst
            switch op.d {
            case .reg(let r): d = .l(r)
            case .slot(let s): d = .l(slot(s))
            case .mem: d = .m(try addMem(op.d))
            default: d = .bad
            }
            let x: F
            switch op.opc {
            case 0:
                let a = try srcOpd(op.a)
                switch (d, a) {
                case (_, .bad):
                    x = try fail("read of no operand")
                case (.l(let dd), .l(let aa)):
                    x = .movLL(dd, aa)
                case (.l(let dd), .i(let v)):
                    x = .movLI(dd, v)
                case (.l(let dd), .m(let m)):
                    let info = md[Int(m)]
                    switch (info.size, info.signed) {
                    case (4, _): x = .ld4(dd, m)
                    case (2, true): x = .ld2s(dd, m)
                    case (2, false): x = .ld2u(dd, m)
                    case (1, true): x = .ld1s(dd, m)
                    case (1, false): x = .ld1u(dd, m)
                    default: x = .ldL(dd, m)
                    }
                case (.m(let m), .l(let aa)):
                    x = .stL(m, aa)
                case (.m(let m), .i(let v)):
                    x = .stI(m, v)
                case (.l(let dd), .lm(let aa, let k)):
                    x = .movLM(dd, aa, k)
                case (.l(let dd), .lSx(let aa, let b)):
                    x = .movLSx(dd, aa, b)
                case (.m(let m), .lm(let aa, let k)):
                    x = .stLM(m, aa, k)
                default:
                    x = .mov(d, a)
                }
            case 1:
                if case .l(let dd) = d, case .mem = op.a {
                    x = .leaL(dd, try addMem(op.a))
                } else if case .mem = op.a {
                    x = .lea(d, try addMem(op.a))
                } else {
                    x = try fail("lea operand")
                }
            case 2...7:
                let a = try srcOpd(op.a)
                let b = try srcOpd(op.b)
                let aBad: Bool = { if case .bad = a { return true }; return false }()
                let bBad: Bool = { if case .bad = b { return true }; return false }()
                if aBad || (bBad && op.opc != 3) {
                    x = try fail("read of no operand")
                } else {
                    switch op.opc {
                    case 2:
                        let k = op.aux
                        if k > 4 {
                            x = try fail("alu \(k)")
                        } else if k == 0, case .l(let dd) = d, case .l(let aa) = a, case .i(let v) = b {
                            x = .addLLI(dd, aa, v)
                        } else if k == 1, case .l(let dd) = d, case .l(let aa) = a, case .i(let v) = b {
                            x = .addLLI(dd, aa, 0 &- v)
                        } else if k == 0, case .l(let dd) = d, case .l(let aa) = a, case .l(let bb) = b {
                            x = .addLLL(dd, aa, bb)
                        } else if k == 1, case .l(let dd) = d, case .l(let aa) = a, case .l(let bb) = b {
                            x = .subLLL(dd, aa, bb)
                        } else if case .l(let dd) = d, case .l(let aa) = a, case .l(let bb) = b {
                            x = .aluLLL(k, dd, aa, bb)
                        } else {
                            x = .alu(k, d, a, b)
                        }
                    case 3:
                        x = .neg(d, a)
                    case 4:
                        if case .l(let dd) = d, case .l(let aa) = a, case .lm(let c, let k) = b {
                            x = .sarLLM(dd, aa, c, k)
                        } else if case .l(let dd) = d, case .l(let aa) = a, case .l(let c) = b {
                            x = .sarLLM(dd, aa, c, UInt32.max)
                        } else {
                            x = .sar(d, a, b)
                        }
                    case 5:
                        if case .l(let dd) = d, case .l(let aa) = a, case .l(let bb) = b {
                            x = .mulLLL(dd, aa, bb)
                        } else {
                            x = .mul(d, a, b)
                        }
                    case 6:
                        if case .l(let aa) = a, case .l(let bb) = b {
                            x = .cmpLL(aa, bb)
                        } else if case .l(let aa) = a, case .i(let v) = b {
                            x = .cmpLI(aa, v)
                        } else {
                            x = .cmp(a, b)
                        }
                    default:
                        if case .l(let aa) = a, case .l(let bb) = b {
                            x = .testLL(aa, bb)
                        } else {
                            x = .test(a, b)
                        }
                    }
                }
            case 8:
                x = .j(op.tgt)
            case 9:
                x = op.aux <= 5 ? .jcc(op.aux, op.tgt) : try fail("jcc \(op.aux)")
            case 10:
                x = .ret
            default:
                x = .nop
            }
            outOps.append(x)
        }
        outOps.append(.end)
        if outOps.count >= 2 {
            for i in 0..<(outOps.count - 1) {
                if case .jcc(let c, let t) = outOps[i + 1] {
                    switch outOps[i] {
                    case .cmpLL(let a, let b): outOps[i] = .cjLL(c, a, b, t)
                    case .cmpLI(let a, let x): outOps[i] = .cjLI(c, a, x, t)
                    case .testLL(let a, let b): outOps[i] = .tjLL(c, a, b, t)
                    default: break
                    }
                }
            }
        }
        return Func(va: va, initSlots: initSlots, ops: outOps, md: md, errs: errs)
    }

    /// A memory region: base address, owned bytes (or borrowed pointer inside `Mem`), writable flag.
    public final class Region {
        public var base: UInt32
        public var buf: [UInt8]
        public var writable: Bool
        fileprivate var borrowedPtr: UnsafeBufferPointer<UInt8>?

        public init(base: UInt32, buf: [UInt8], writable: Bool) {
            self.base = base
            self.buf = buf
            self.writable = writable
            self.borrowedPtr = nil
        }

        fileprivate init(base: UInt32, borrowed: UnsafeBufferPointer<UInt8>) {
            self.base = base
            self.buf = []
            self.writable = false
            self.borrowedPtr = borrowed
        }

        @inline(__always)
        fileprivate var byteCount: Int {
            borrowedPtr?.count ?? buf.count
        }
    }

    private struct RegionSpan {
        var base: UInt32
        var length: Int
        var writable: Bool
        var rPtr: UnsafePointer<UInt8>?
        var wPtr: UnsafeMutablePointer<UInt8>?
    }

    private final class Mem {
        var spans: [RegionSpan]
        var hints: [UInt16]
        var err: String?

        init(spans: [RegionSpan], nsites: Int) {
            self.spans = spans
            self.hints = [UInt16](repeating: 0, count: nsites)
            self.err = nil
        }

        @inline(__always)
        func load(_ a: UInt32, size: UInt8, signed: Bool, site: UInt32) -> UInt32 {
            let h = Int(site) < hints.count ? Int(hints[Int(site)]) : 0
            if h < spans.count {
                let sp = spans[h]
                if a >= sp.base {
                    let o = Int(a - sp.base)
                    if o + Int(size) <= sp.length, let ptr = sp.rPtr {
                        switch size {
                        case 4:
                            return UInt32(ptr[o])
                                | (UInt32(ptr[o + 1]) << 8)
                                | (UInt32(ptr[o + 2]) << 16)
                                | (UInt32(ptr[o + 3]) << 24)
                        case 2:
                            let v = UInt16(ptr[o]) | (UInt16(ptr[o + 1]) << 8)
                            return signed ? UInt32(bitPattern: Int32(Int16(bitPattern: v))) : UInt32(v)
                        default:
                            let x = ptr[o]
                            return signed ? UInt32(bitPattern: Int32(Int8(bitPattern: x))) : UInt32(x)
                        }
                    }
                }
            }
            return loadSlow(a, size: size, signed: signed, site: site)
        }

        @inline(__always)
        func store(_ a: UInt32, size: UInt8, v: UInt32, site: UInt32) {
            let h = Int(site) < hints.count ? Int(hints[Int(site)]) : 0
            if h < spans.count {
                let sp = spans[h]
                if sp.writable && a >= sp.base {
                    let o = Int(a - sp.base)
                    if o + Int(size) <= sp.length, let ptr = sp.wPtr {
                        ptr[o] = UInt8(truncatingIfNeeded: v)
                        if size >= 2 {
                            ptr[o + 1] = UInt8(truncatingIfNeeded: v >> 8)
                        }
                        if size == 4 {
                            ptr[o + 2] = UInt8(truncatingIfNeeded: v >> 16)
                            ptr[o + 3] = UInt8(truncatingIfNeeded: v >> 24)
                        }
                        return
                    }
                }
            }
            storeSlow(a, size: size, v: v, site: site)
        }

        @inline(never)
        private func scan(_ a: UInt32, sz: UInt8, w: Bool, site: UInt32) -> Int? {
            let e = UInt64(a) + UInt64(sz)
            for i in 0..<spans.count {
                let sp = spans[i]
                if a >= sp.base && e <= UInt64(sp.base) + UInt64(sp.length) {
                    if w && !sp.writable { break }
                    if Int(site) < hints.count {
                        hints[Int(site)] = UInt16(i)
                    }
                    return i
                }
            }
            if err == nil {
                err = "\(w ? "store to unmapped or read-only" : "load from unmapped") address 0x\(String(a, radix: 16))"
            }
            return nil
        }

        @inline(never)
        private func loadSlow(_ a: UInt32, size: UInt8, signed: Bool, site: UInt32) -> UInt32 {
            if scan(a, sz: size, w: false, site: site) != nil {
                return load(a, size: size, signed: signed, site: site)
            }
            return 0
        }

        @inline(never)
        private func storeSlow(_ a: UInt32, size: UInt8, v: UInt32, site: UInt32) {
            if scan(a, sz: size, w: true, site: site) != nil {
                store(a, size: size, v: v, site: site)
            }
        }
    }

    private static func withMem<R>(regs: [Region], nsites: Int, _ body: (Mem) throws -> R) throws -> R {
        var spans = [RegionSpan]()
        spans.reserveCapacity(regs.count)
        func recurse(_ idx: Int) throws -> R {
            if idx == regs.count {
                let m = Mem(spans: spans, nsites: nsites)
                return try body(m)
            }
            let r = regs[idx]
            if let bp = r.borrowedPtr {
                spans.append(RegionSpan(base: r.base, length: bp.count, writable: false, rPtr: bp.baseAddress, wPtr: nil))
                return try recurse(idx + 1)
            } else if r.writable {
                return try r.buf.withUnsafeMutableBufferPointer { mbp in
                    spans.append(RegionSpan(base: r.base, length: mbp.count, writable: true, rPtr: UnsafePointer(mbp.baseAddress), wPtr: mbp.baseAddress))
                    return try recurse(idx + 1)
                }
            } else {
                return try r.buf.withUnsafeBufferPointer { bp in
                    spans.append(RegionSpan(base: r.base, length: bp.count, writable: false, rPtr: bp.baseAddress, wPtr: nil))
                    return try recurse(idx + 1)
                }
            }
        }
        return try recurse(0)
    }

    @inline(__always)
    private static func sx(_ v: UInt32, _ bits: UInt8) -> UInt32 {
        if bits == 8 {
            return UInt32(bitPattern: Int32(Int8(truncatingIfNeeded: v)))
        } else {
            return UInt32(bitPattern: Int32(Int16(truncatingIfNeeded: v)))
        }
    }

    @inline(__always)
    private static func cond(_ c: UInt8, _ fa: Int32, _ fb: Int32) -> Bool {
        switch c {
        case 0: return fa < fb
        case 1: return fa >= fb
        case 2: return fa <= fb
        case 3: return fa > fb
        case 4: return fa == fb
        default: return fa != fb
        }
    }

    private static func exec(_ f: Func, args: [Int32], m: Mem) throws -> Int32 {
        var v = [UInt32](repeating: 0, count: nv)
        for (i, k) in f.initSlots {
            let arg = Int(k) < args.count ? args[Int(k)] : 0
            v[Int(i) & (nv - 1)] = UInt32(bitPattern: arg)
        }
        let md = f.md
        let ops = f.ops

        @inline(__always)
        func g(_ i: UInt8) -> UInt32 { v[Int(i) & (nv - 1)] }

        @inline(__always)
        func setG(_ i: UInt8, _ val: UInt32) { v[Int(i) & (nv - 1)] = val }

        @inline(__always)
        func ad(_ d: MD) -> UInt32 {
            d.disp &+ (d.k1 &* g(d.r1)) &+ (d.k2 &* g(d.r2))
        }

        @inline(__always)
        func ld(_ mi: UInt16) throws -> UInt32 {
            let idx = Int(mi)
            guard idx < md.count else { throw FrontierError.invalidData("memory operand") }
            let d = md[idx]
            return m.load(ad(d), size: d.size, signed: d.signed, site: d.site)
        }

        @inline(__always)
        func lds(_ mi: UInt16, _ n: UInt8, _ sg: Bool) throws -> UInt32 {
            let idx = Int(mi)
            guard idx < md.count else { throw FrontierError.invalidData("memory operand") }
            let d = md[idx]
            return m.load(ad(d), size: n, signed: sg, site: d.site)
        }

        @inline(__always)
        func st(_ mi: UInt16, _ x: UInt32) throws {
            let idx = Int(mi)
            guard idx < md.count else { throw FrontierError.invalidData("memory operand") }
            let d = md[idx]
            m.store(ad(d), size: d.size, v: x, site: d.site)
        }

        @inline(__always)
        func rd(_ o: Src) throws -> UInt32 {
            switch o {
            case .l(let i): return g(i)
            case .i(let x): return x
            case .lm(let i, let k): return g(i) & k
            case .lSx(let i, let b): return sx(g(i), b)
            case .m(let mi): return try ld(mi)
            case .bad: throw FrontierError.invalidData("read of no operand")
            }
        }

        @inline(__always)
        func wr(_ o: Dst, _ x: UInt32) throws {
            switch o {
            case .l(let i): setG(i, x)
            case .m(let mi): try st(mi, x)
            case .bad: throw FrontierError.invalidData("write to a non-writable operand")
            }
        }

        @inline(__always)
        func chk() throws {
            if let e = m.err {
                m.err = nil
                throw FrontierError.runtimeError(e)
            }
        }

        var fa: Int32 = 0
        var fb: Int32 = 0
        var pc = 0
        while true {
            guard pc < ops.count else {
                throw FrontierError.runtimeError("kernel \(String(f.va, radix: 16)): jump out of range")
            }
            let op = ops[pc]
            pc += 1
            switch op {
            case .movLL(let d, let a):
                setG(d, g(a))
            case .movLI(let d, let x):
                setG(d, x)
            case .ldL(let d, let mi):
                setG(d, try ld(mi))
            case .ld4(let d, let mi):
                setG(d, try lds(mi, 4, false))
            case .ld2s(let d, let mi):
                setG(d, try lds(mi, 2, true))
            case .ld2u(let d, let mi):
                setG(d, try lds(mi, 2, false))
            case .ld1s(let d, let mi):
                setG(d, try lds(mi, 1, true))
            case .ld1u(let d, let mi):
                setG(d, try lds(mi, 1, false))
            case .stL(let mi, let a):
                try st(mi, g(a))
            case .stI(let mi, let x):
                try st(mi, x)
            case .movLM(let d, let a, let k):
                setG(d, g(a) & k)
            case .movLSx(let d, let a, let b):
                setG(d, sx(g(a), b))
            case .stLM(let mi, let a, let k):
                try st(mi, g(a) & k)
            case .aluLLL(let k, let d, let a, let b):
                let x = g(a)
                let y = g(b)
                switch k {
                case 0: setG(d, x &+ y)
                case 1: setG(d, x &- y)
                case 2: setG(d, x ^ y)
                case 3: setG(d, x & y)
                default: setG(d, x | y)
                }
            case .mulLLL(let d, let a, let b):
                setG(d, g(a) &* g(b))
            case .sarLLM(let d, let a, let c, let k):
                let shift = Int32(g(c) & k & 31)
                setG(d, UInt32(bitPattern: Int32(bitPattern: g(a)) >> shift))
            case .addLLI(let d, let a, let x):
                setG(d, g(a) &+ x)
            case .addLLL(let d, let a, let b):
                setG(d, g(a) &+ g(b))
            case .subLLL(let d, let a, let b):
                setG(d, g(a) &- g(b))
            case .leaL(let d, let mi):
                guard Int(mi) < md.count else { throw FrontierError.invalidData("memory operand") }
                setG(d, ad(md[Int(mi)]))
            case .cmpLL(let a, let b):
                fa = Int32(bitPattern: g(a))
                fb = Int32(bitPattern: g(b))
            case .cmpLI(let a, let x):
                fa = Int32(bitPattern: g(a))
                fb = Int32(bitPattern: x)
            case .testLL(let a, let b):
                fa = Int32(bitPattern: g(a) & g(b))
                fb = 0
            case .cjLL(let c, let a, let b, let t):
                fa = Int32(bitPattern: g(a))
                fb = Int32(bitPattern: g(b))
                if cond(c, fa, fb) {
                    pc = Int(t)
                    try chk()
                } else {
                    pc += 1
                }
            case .cjLI(let c, let a, let x, let t):
                fa = Int32(bitPattern: g(a))
                fb = Int32(bitPattern: x)
                if cond(c, fa, fb) {
                    pc = Int(t)
                    try chk()
                } else {
                    pc += 1
                }
            case .tjLL(let c, let a, let b, let t):
                fa = Int32(bitPattern: g(a) & g(b))
                fb = 0
                if cond(c, fa, fb) {
                    pc = Int(t)
                    try chk()
                } else {
                    pc += 1
                }
            case .j(let t):
                pc = Int(t)
                try chk()
            case .jcc(let c, let t):
                if cond(c, fa, fb) {
                    pc = Int(t)
                    try chk()
                }
            case .ret:
                try chk()
                return Int32(bitPattern: v[0])
            case .mov(let d, let a):
                try wr(d, try rd(a))
            case .lea(let d, let mi):
                guard Int(mi) < md.count else { throw FrontierError.invalidData("memory operand") }
                try wr(d, ad(md[Int(mi)]))
            case .alu(let k, let d, let a, let b):
                let x = try rd(a)
                let y = try rd(b)
                switch k {
                case 0: try wr(d, x &+ y)
                case 1: try wr(d, x &- y)
                case 2: try wr(d, x ^ y)
                case 3: try wr(d, x & y)
                default: try wr(d, x | y)
                }
            case .neg(let d, let a):
                try wr(d, 0 &- (try rd(a)))
            case .sar(let d, let a, let b):
                let x = try rd(a)
                let c = try rd(b)
                try wr(d, UInt32(bitPattern: Int32(bitPattern: x) >> Int32(c & 31)))
            case .mul(let d, let a, let b):
                try wr(d, (try rd(a)) &* (try rd(b)))
            case .cmp(let a, let b):
                fa = Int32(bitPattern: try rd(a))
                fb = Int32(bitPattern: try rd(b))
            case .test(let a, let b):
                fa = Int32(bitPattern: (try rd(a)) & (try rd(b)))
                fb = 0
            case .nop:
                break
            case .fail(let i):
                try chk()
                let msg = Int(i) < f.errs.count ? f.errs[Int(i)] : ""
                throw FrontierError.runtimeError(msg)
            case .end:
                try chk()
                throw FrontierError.runtimeError("kernel \(String(f.va, radix: 16)) runs past its end")
            }
        }
    }

    public static func run(
        p: Program,
        image: [UInt8],
        va: UInt32,
        args: [Int32],
        regs: inout [Region]
    ) throws -> Int32 {
        guard args.count == 11 else {
            throw FrontierError.invalidData("args must have 11 entries")
        }
        guard let fi = p.kernels[va] else {
            throw FrontierError.invalidData("no kernel \(String(va, radix: 16))")
        }
        return try image.withUnsafeBufferPointer { imgPtr in
            regs.append(Region(base: 0x1000_0000, borrowed: imgPtr))
            defer { _ = regs.popLast() }
            return try withMem(regs: regs, nsites: p.nsites) { m in
                try exec(p.funcs[fi], args: args, m: m)
            }
        }
    }

    public static func selector(
        p: Program,
        image: [UInt8],
        selVA: UInt32,
        b0: Int32,
        b1: Int32
    ) throws -> UInt32? {
        guard let fi = p.selectors[selVA] else {
            throw FrontierError.invalidData("no selector \(String(selVA, radix: 16))")
        }
        let outReg = Region(base: 0x3000_0000, buf: [0, 0, 0, 0], writable: true)
        return try image.withUnsafeBufferPointer { imgPtr in
            let regs = [outReg, Region(base: 0x1000_0000, borrowed: imgPtr)]
            var a = [Int32](repeating: 0, count: 11)
            a[0] = b0
            a[1] = b1
            a[2] = 0x3000_0000
            _ = try withMem(regs: regs, nsites: p.nsites) { m in
                try exec(p.funcs[fi], args: a, m: m)
            }
            let b = outReg.buf
            let v = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
            return v == 0 ? nil : v
        }
    }

    private static let wrapEntries: [(String, UInt32)] = [
        ("a098", 0x100714ec),
        ("a198", 0x100788f0),
        ("a298", 0x100762ac),
        ("a398", 0x10073aec),
        ("a498", 0x100727e4),
        ("a598", 0x10074ed8),
        ("a698", 0x100775c4),
        ("a798", 0x10079b54),
    ]

    private static func wrapSel(_ key: String) -> UInt32 {
        wrapEntries.first { $0.0 == key }?.1 ?? 0
    }

    private static func poseTables(_ pose: Int32) throws -> (addrs: (UInt32, UInt32, UInt32), counts: [Int], wraps: [String]) {
        switch pose {
        case 0:
            return ((0x101c2aa0, 0x101c0340, 0x101a7a40), [200, 1006], ["a098", "a398", "a298", "a198"])
        case 30:
            return ((0x101dd820, 0x101db2a0, 0x101c3ba0), [200, 960], ["a498", "a598", "a698", "a798"])
        case -30:
            return ((0x101dd820, 0x101db2a0, 0x101c3ba0), [200, 960], ["a098", "a398", "a298", "a198"])
        default:
            throw FrontierError.invalidData("pose \(pose)")
        }
    }

    private static func tableSlice(_ image: [UInt8], va: UInt32, n: Int) throws -> UnsafeBufferPointer<UInt8>? {
        // Validates bounds cleanly; actual borrowed slice created inside withUnsafeBufferPointer.
        let o = Int(va - 0x1000_0000)
        guard o >= 0 && o + n <= image.count else {
            throw FrontierError.invalidData("table \(String(va, radix: 16)) outside the image")
        }
        return nil
    }

    public struct Level: Sendable {
        public var p: [UInt8]
        public var rows: Int
        public var stride: Int

        public init(p: [UInt8], rows: Int, stride: Int) {
            self.p = p
            self.rows = rows
            self.stride = stride
        }
    }

    /// `cascade.dispatch(Levels(levels, first), n, lst, variant, pose, kind)`
    public static func dispatch(
        p: Program,
        image: [UInt8],
        levels: [Level],
        first: Int,
        n: Int,
        lst: [[Int16]],
        variant: Int,
        pose: Int32,
        kind: Int
    ) throws -> [[Int16]] {
        let (addrs, counts, wraps) = try poseTables(pose)
        guard (0...1).contains(kind) && (0...3).contains(variant) else {
            throw FrontierError.invalidData("kind \(kind) variant \(variant)")
        }
        guard lst.count == 3 else {
            throw FrontierError.invalidData("lst must have 3 arrays")
        }
        let ns = counts[kind]
        let sel = wrapSel(wraps[variant])
        let stOff = Int(addrs.0 - 0x1000_0000)
        let thOff = Int(addrs.1 - 0x1000_0000)
        let wtOff = Int(addrs.2 - 0x1000_0000)
        guard stOff >= 0 && stOff + 4 * ns <= image.count else {
            throw FrontierError.invalidData("table \(String(addrs.0, radix: 16)) outside the image")
        }
        guard thOff >= 0 && thOff + 10 * ns <= image.count else {
            throw FrontierError.invalidData("table \(String(addrs.1, radix: 16)) outside the image")
        }
        guard wtOff >= 0 && wtOff + 100 * ns <= image.count else {
            throw FrontierError.invalidData("table \(String(addrs.2, radix: 16)) outside the image")
        }

        let cnt0 = lst[0].count
        guard lst[1].count == cnt0 && lst[2].count == cnt0 else {
            throw FrontierError.invalidDimensions("list arrays of different lengths")
        }

        var regs = [Region]()
        var desc = [(UInt32, Int32, Int32)](repeating: (0, 0, 0), count: first)
        var base: UInt64 = 0x4000_0000
        for l in levels {
            guard l.p.count == l.rows * l.stride else {
                throw FrontierError.invalidDimensions("level size")
            }
            var b = [UInt8]()
            b.reserveCapacity(l.p.count + 16)
            b.append(contentsOf: l.p)
            b.append(contentsOf: repeatElement(UInt8(0), count: 16))
            if base + UInt64(b.count) > 0x5f00_0000 {
                throw FrontierError.invalidDimensions("levels too large for the address map")
            }
            desc.append((UInt32(base), Int32(l.rows), Int32(l.stride)))
            let len = UInt64(b.count)
            regs.append(Region(base: UInt32(base), buf: b, writable: false))
            base += (len + 0xfff) & ~0xfff
        }

        var cols = [Int32](repeating: 0, count: 9)
        for r in 0..<3 {
            let idx = n + r
            let d = idx < desc.count ? desc[idx] : (UInt32(0), Int32(0), Int32(0))
            cols[r] = Int32(bitPattern: d.0)
            cols[3 + r] = d.1
            cols[6 + r] = d.2
        }

        let lb: UInt32 = 0x2000_0000
        let cap = max(cnt0, 1) * 2 + 16
        var ls = [UInt8]()
        ls.reserveCapacity(16)
        func appendLE32(_ v: UInt32) {
            ls.append(UInt8(truncatingIfNeeded: v))
            ls.append(UInt8(truncatingIfNeeded: v >> 8))
            ls.append(UInt8(truncatingIfNeeded: v >> 16))
            ls.append(UInt8(truncatingIfNeeded: v >> 24))
        }
        for k in 0..<UInt32(3) {
            appendLE32(lb + 0x10_0000 * (k + 1))
        }
        appendLE32(UInt32(cnt0))

        var colsBytes = [UInt8]()
        colsBytes.reserveCapacity(cols.count * 4)
        for c in cols {
            let u = UInt32(bitPattern: c)
            colsBytes.append(UInt8(truncatingIfNeeded: u))
            colsBytes.append(UInt8(truncatingIfNeeded: u >> 8))
            colsBytes.append(UInt8(truncatingIfNeeded: u >> 16))
            colsBytes.append(UInt8(truncatingIfNeeded: u >> 24))
        }

        // Cache kernel function indices first
        var cache = [UInt16: Int]()
        var kidx = [Int]()
        kidx.reserveCapacity(ns)
        for i in 0..<ns {
            let b0 = image[stOff + 4 * i]
            let b1 = image[stOff + 4 * i + 1]
            let key = (UInt16(b0) << 8) | UInt16(b1)
            if let f = cache[key] {
                kidx.append(f)
            } else {
                guard let kv = try selector(p: p, image: image, selVA: sel, b0: Int32(b0), b1: Int32(b1)) else {
                    throw FrontierError.runtimeError("selector \(String(sel, radix: 16)) (\(b0), \(b1)) is null")
                }
                guard let f = p.kernels[kv] else {
                    throw FrontierError.runtimeError("no kernel \(String(kv, radix: 16))")
                }
                cache[key] = f
                kidx.append(f)
            }
        }

        let lsReg = Region(base: lb, buf: ls, writable: true)
        var arrRegs = [Region]()
        arrRegs.reserveCapacity(3)
        for k in 0..<3 {
            let src = lst[k]
            var a = [UInt8](repeating: 0, count: cap)
            for j in 0..<src.count {
                let u = UInt16(bitPattern: src[j])
                a[2 * j] = UInt8(truncatingIfNeeded: u)
                a[2 * j + 1] = UInt8(truncatingIfNeeded: u >> 8)
            }
            arrRegs.append(Region(base: lb + 0x10_0000 * UInt32(k + 1), buf: a, writable: true))
        }

        let cb = lb + 0x10000
        var cnt = Int32(cnt0)

        try image.withUnsafeBufferPointer { imgPtr in
            let thPtr = UnsafeBufferPointer(start: imgPtr.baseAddress!.advanced(by: thOff), count: 10 * ns)
            let wtPtr = UnsafeBufferPointer(start: imgPtr.baseAddress!.advanced(by: wtOff), count: 100 * ns)
            regs.append(Region(base: 0x5f00_0000, borrowed: thPtr))
            regs.append(Region(base: 0x5f80_0000, borrowed: wtPtr))
            regs.append(lsReg)
            regs.append(Region(base: lb + 0x10000, buf: colsBytes, writable: false))
            regs.append(contentsOf: arrRegs)
            regs.append(Region(base: 0x1000_0000, borrowed: imgPtr))

            let lsIdx = regs.count - 6 // nl + 2
            try withMem(regs: regs, nsites: p.nsites) { m in
                var a = [Int32](repeating: 0, count: 11)
                for i in 0..<ns {
                    if let wPtr = m.spans[lsIdx].wPtr {
                        let u = UInt32(bitPattern: cnt)
                        wPtr[12] = UInt8(truncatingIfNeeded: u)
                        wPtr[13] = UInt8(truncatingIfNeeded: u >> 8)
                        wPtr[14] = UInt8(truncatingIfNeeded: u >> 16)
                        wPtr[15] = UInt8(truncatingIfNeeded: u >> 24)
                    }
                    a[0] = Int32(imgPtr[stOff + 4 * i])
                    a[1] = Int32(i)
                    a[2] = Int32(imgPtr[stOff + 4 * i + 3])
                    a[3] = Int32(imgPtr[stOff + 4 * i + 2])
                    a[4] = Int32(bitPattern: cb)
                    a[5] = Int32(bitPattern: cb + 24)
                    a[6] = Int32(bitPattern: cb + 12)
                    a[7] = Int32(bitPattern: lb)
                    a[8] = 1
                    a[9] = 0x5f00_0000
                    a[10] = 0x5f80_0000
                    cnt = try exec(p.funcs[kidx[i]], args: a, m: m)
                    if cnt == 0 { break }
                }
            }
        }

        guard cnt >= 0 && 2 * Int(cnt) <= cap else {
            throw FrontierError.runtimeError("cascade count \(cnt)")
        }
        let c = Int(cnt)
        func extractOut(_ k: Int) -> [Int16] {
            let b = arrRegs[k].buf
            var out = [Int16](repeating: 0, count: c)
            for j in 0..<c {
                let u = UInt16(b[2 * j]) | (UInt16(b[2 * j + 1]) << 8)
                out[j] = Int16(bitPattern: u)
            }
            return out
        }
        return [extractOut(0), extractOut(1), extractOut(2)]
    }
}
