import Foundation

/// Clean-room translation of FDIA's `subject` module (root `FUN_1003bea0` @ RVA `0x3bea0`).
package enum FrontierSubject {
    package struct SubjectBox: Equatable, Sendable {
        package var x0: Int16
        package var y0: Int16
        package var x1: Int16
        package var y1: Int16
        package var classId: Int16
        package var label: Int16

        package init(x0: Int16 = 0, y0: Int16 = 0, x1: Int16 = 0, y1: Int16 = 0, classId: Int16 = 0, label: Int16 = 0) {
            self.x0 = x0
            self.y0 = y0
            self.x1 = x1
            self.y1 = y1
            self.classId = classId
            self.label = label
        }
    }

    private static let f64_10128760: Double = 2.0
    private static let f64_10138260: Double = 1000.0
    private static let f64_10138268: Double = 1.0
    private static let f64_10138270: Double = 0.0

    @inline(__always)
    private static func truncToI32(_ x: Double) -> Int32 {
        if x.isNaN { return 0 }
        let t = x.rounded(.towardZero)
        if t >= 2147483648.0 { return Int32.max }
        if t <= -2147483649.0 { return Int32.min }
        return Int32(t)
    }

    /// RVA `0x35548`: `FUN_10035548`
    private static func fun10035548(_ param1: inout [Int32], _ param2: Int32, _ param3: Int32) -> Int32 {
        var localA10 = [Int32](repeating: 0, count: 640)
        let iVar7 = param1[1]
        var iVar13 = param1[0]
        let copyLen = Int(param2 * param3)

        while true {
            for i in 0..<copyLen { localA10[i] = param1[i] }
            var localA38 = iVar7
            if iVar7 <= iVar13 {
                var iVar9 = iVar7
                while true {
                    let idx9 = Int(iVar9 * 5)
                    let iVar1 = localA10[idx9 + 4]
                    if iVar1 != 0 {
                        var localA30 = localA10[idx9]
                        var localA2c = localA10[idx9 + 1]
                        var localA24 = localA10[idx9 + 2]
                        var localA34 = localA10[idx9 + 3]
                        var iVar8 = iVar9 + 1
                        var localA44 = (localA30 + localA2c) / 2
                        var localA40 = (localA24 + localA34) / 2
                        if iVar8 <= iVar13 {
                            var iVar6 = Int(iVar8 * 5)
                            while true {
                                if iVar1 == localA10[iVar6 + 4] {
                                    let iVar2 = localA10[iVar6]
                                    let iVar3 = localA10[iVar6 + 1]
                                    let iVar4 = localA10[iVar6 + 2]
                                    let iVar5 = localA10[iVar6 + 3]
                                    let iVar10 = (iVar2 + iVar3) / 2
                                    let iVar14 = (iVar4 + iVar5) / 2
                                    if ((localA30 <= iVar10 && iVar10 <= localA2c)
                                        && (localA24 <= iVar14 && iVar14 <= localA34))
                                        || ((iVar2 <= localA44 && localA44 <= iVar3)
                                            && (iVar4 <= localA40 && localA40 <= iVar5))
                                    {
                                        if iVar2 <= localA30 { localA30 = iVar2 }
                                        localA10[iVar6 + 4] = 0
                                        if localA2c <= iVar3 { localA2c = iVar3 }
                                        if iVar4 <= localA24 { localA24 = iVar4 }
                                        if localA34 <= iVar5 { localA34 = iVar5 }
                                        localA44 = (localA30 + localA2c) / 2
                                        localA40 = (localA24 + localA34) / 2
                                    }
                                }
                                iVar6 += 5
                                iVar8 += 1
                                if iVar8 > iVar13 { break }
                            }
                        }
                        let dst = Int(localA38 * param2)
                        localA38 += 1
                        param1[dst] = localA30
                        param1[dst + 1] = localA2c
                        param1[dst + 2] = localA24
                        param1[dst + 3] = localA34
                        param1[dst + 4] = iVar1
                    }
                    iVar9 += 1
                    if iVar9 > iVar13 { break }
                }
            }
            if iVar13 == localA38 - 1 { break }
            iVar13 = localA38 - 1
        }
        param1[0] = iVar13
        return 0
    }

    /// RVA `0x40834`: `FUN_10040834`
    private static func fun10040834(
        _ param1: inout [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: inout [Int16],
        _ param7: inout Int32
    ) {
        var iVar1 = param7
        var iVar2: Int32 = 1
        if 0 < iVar1 {
            while true {
                let iVar4 = Int32(param4[Int(iVar2)])
                if iVar2 != iVar4 {
                    param4[Int(iVar2)] = param4[Int(iVar4)]
                    iVar1 = param7
                }
                iVar2 += 1
                if iVar2 > iVar1 { break }
            }
        }
        var iVar4: Int32 = 0
        var iVar2b: Int32 = 0
        var iVar3: Int32 = 1
        if 0 < iVar1 {
            while true {
                let cur = Int32(param4[Int(iVar3)])
                if iVar2b < cur {
                    iVar4 += 1
                    param4[Int(iVar3)] = Int16(truncatingIfNeeded: iVar4)
                    iVar2b = cur
                } else {
                    param4[Int(iVar3)] = param4[Int(cur)]
                }
                iVar3 += 1
                if iVar3 > param7 { break }
            }
        }
        param7 = iVar4
        let total = param3 * param2
        if 0 < total {
            let totalU = Int(total)
            param1.withUnsafeMutableBufferPointer { p1Buf in
                param4.withUnsafeBufferPointer { p4Buf in
                    for idx in 0..<totalU {
                        let v = Int32(p1Buf[idx])
                        if v != 0 {
                            p1Buf[idx] = p4Buf[Int(v)]
                        }
                    }
                }
            }
        }
    }

    /// RVA `0x3f6ec`: `FUN_1003f6ec`
    private static func fun1003f6ec(
        _ param1: inout [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: Int32,
        _ param5: inout Int32
    ) -> Int32 {
        let local38 = (param3 * param2) / 2
        let total = Int(param2 * param3)
        var local90 = [Int16](repeating: 0, count: total)
        var local44 = [Int16](repeating: 0, count: Int(local38))

        for i in 0..<total { local90[i] = param1[i] }
        let borderVal: Int16 = param4 != 0 ? 1 : 0
        var local28: Int32 = param4 != 0 ? 1 : 0

        if 0 < param2 {
            for x in 0..<Int(param2) { param1[x] = borderVal }
        }
        if 0 < param3 {
            for y in 0..<Int(param3) { param1[y * Int(param2)] = borderVal }
        }
        local44[0] = 0
        local44[1] = 1

        if 0 < param2 {
            let lastRow = Int((param3 - 1) * param2)
            for x in 0..<Int(param2) {
                local90[lastRow + x] = 0xff
                local90[x] = 0xff
            }
        }
        if 0 < param3 {
            for y in 0..<Int(param3) {
                let row = y * Int(param2)
                local90[row + Int(param2) - 1] = 0xff
                local90[row] = 0xff
            }
        }

        local28 += 1
        var local24: Int32 = 1
        if 1 < param3 {
            let w = Int(param2)
            while true {
                if 1 < param2 {
                    var x: Int32 = 1
                    let row = Int(local24) * w
                    let prevRow = row - w
                    while true {
                        let curX = Int(x)
                        x += 1
                        if local90[row + curX] == 0 {
                            param1[row + curX] = 0
                        } else {
                            let sVar2 = local90[prevRow + curX]
                            let sVar3 = local44[Int(param1[row + curX - 1])]
                            let iVar10 = Int32(sVar3)
                            let sVar4 = local44[Int(param1[prevRow + curX])]
                            let iVar7 = Int32(sVar4)
                            if local90[row + curX - 1] == 0 {
                                if sVar2 == 0 {
                                    local44[Int(local28)] = Int16(truncatingIfNeeded: local28)
                                    let nextLabel = local28 + 1
                                    param1[row + curX] = Int16(truncatingIfNeeded: local28)
                                    local28 = nextLabel
                                    if nextLabel == local38 {
                                        return 0x100
                                    }
                                } else {
                                    param1[row + curX] = sVar4
                                }
                            } else {
                                param1[row + curX] = sVar3
                                if sVar2 != 0 {
                                    if iVar7 < iVar10 {
                                        local44[Int(iVar10)] = sVar4
                                    } else if iVar10 < iVar7 {
                                        local44[Int(iVar7)] = sVar3
                                    }
                                }
                            }
                        }
                        if x >= param2 { break }
                    }
                }
                local24 += 1
                if local24 >= param3 { break }
            }
        }
        param5 = local28 - 1
        fun10040834(&param1, param2, param3, &local44, &param5)
        return 0
    }

    /// RVA `0x40c00`: `FUN_10040c00`
    private static func fun10040c00(_ param1: inout [Int16], _ param2: Int32, _ param3: Int32, _ param4: inout [Int16]) {
        let total = Int(param2 * param3)
        for i in 0..<total { param4[i] = param1[i] }
        if 0 < param2 {
            let lastRow = Int((param3 - 1) * param2)
            for x in 0..<Int(param2) {
                param4[lastRow + x] = 0xff
                param4[x] = 0xff
            }
        }
        if 0 < param3 {
            for y in 0..<Int(param3) {
                let row = y * Int(param2)
                param4[row + Int(param2) - 1] = 0xff
                param4[row] = 0xff
            }
        }
        let w = Int(param2)
        if 1 < param3 - 1 && 1 < param2 - 1 {
            param1.withUnsafeMutableBufferPointer { p1Buf in
                param4.withUnsafeBufferPointer { p4Buf in
                    for y in 1..<Int(param3 - 1) {
                        let row = y * w
                        for cx in 1..<Int(param2 - 1) {
                            if p4Buf[row + cx] != 0 {
                                let v = UInt16(bitPattern: p4Buf[row + cx + 1])
                                    & UInt16(bitPattern: p4Buf[row + cx - 1])
                                    & UInt16(bitPattern: p4Buf[row + w + cx])
                                    & UInt16(bitPattern: p4Buf[row - w + cx])
                                p1Buf[row + cx] = Int16(bitPattern: v)
                            }
                        }
                    }
                }
            }
        }
    }

    /// RVA `0x40f38`: `FUN_10040f38`
    private static func fun10040f38(_ param1: inout [Int16], _ param2: Int32, _ param3: Int32, _ param4: inout [Int16]) {
        let total = Int(param2 * param3)
        for i in 0..<total { param4[i] = param1[i] }
        let w = Int(param2)
        if 1 < param3 - 1 && 1 < param2 - 1 {
            param1.withUnsafeMutableBufferPointer { p1Buf in
                param4.withUnsafeBufferPointer { p4Buf in
                    for y in 1..<Int(param3 - 1) {
                        let row = y * w
                        for cx in 1..<Int(param2 - 1) {
                            if p4Buf[row + cx] == 0 {
                                let v = UInt16(bitPattern: p4Buf[row + cx + 1])
                                    | UInt16(bitPattern: p4Buf[row + cx - 1])
                                    | UInt16(bitPattern: p4Buf[row + w + cx])
                                    | UInt16(bitPattern: p4Buf[row - w + cx])
                                p1Buf[row + cx] = Int16(bitPattern: v)
                            }
                        }
                    }
                }
            }
        }
    }

    /// RVA `0x357c8`: `FUN_100357c8`
    private static func fun100357c8(
        _ param1: [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: inout [Int32],
        _ param5: Int32
    ) -> Int32 {
        let iVar14 = Int(param2 * param3)
        var local84 = [Int16](repeating: 0, count: iVar14)
        var local38 = [Int16](repeating: 0, count: iVar14)

        var localE0 = param4[1]
        let iVar3 = param4[0]
        var localD4 = localE0
        var local14: Int32 = 0

        if localE0 <= iVar3 {
            while true {
                for i in 0..<iVar14 { local84[i] = 0xff }
                let idx = Int(localE0 * param5)
                let iVar7 = param4[idx]
                let iVar4 = param4[idx + 1]
                let iVar5 = param4[idx + 2]
                let iVar6 = param4[idx + 3]
                let iVar16 = param4[idx + 4]

                let iVar10 = 2 < iVar7 ? iVar7 : 2
                var iVar8 = iVar4 <= param2 - 3 ? iVar4 : param2 - 3
                var iVar17 = 2 < iVar5 ? iVar5 : 2
                let iVar11Max = iVar6 <= param3 - 3 ? iVar6 : param3 - 3

                let iVar1 = (iVar11Max - iVar17) + 1
                iVar8 -= iVar10
                let local24 = (iVar11Max - iVar17) + 5
                let local28 = iVar8 + 5
                let iVar13 = local24 * local28

                var iVar11: Int32 = 2
                if 1 < iVar1 {
                    var iVar15 = local28 * 2
                    while true {
                        var iVar12: Int32 = 2
                        if 1 < iVar8 + 1 {
                            var srcIdx = Int(param2 * iVar17 + iVar10)
                            while true {
                                if Int16(truncatingIfNeeded: iVar16) == param1[srcIdx] {
                                    local84[Int(iVar15 + iVar12)] = 0
                                } else {
                                    local84[Int(iVar15 + iVar12)] = 0xff
                                }
                                srcIdx += 1
                                iVar12 += 1
                                if iVar12 > iVar8 + 1 { break }
                            }
                        }
                        iVar15 += local28
                        iVar17 += 1
                        iVar11 += 1
                        if iVar11 > iVar1 { break }
                    }
                }

                fun10040c00(&local84, local28, local24, &local38)
                let err = fun1003f6ec(&local84, local28, local24, 0xff, &local14)
                if err != 0 { return err }

                var countOne: Int32 = 0
                for i in 0..<Int(iVar13) {
                    if local84[i] == 1 {
                        local84[i] = 0xff
                        countOne += 1
                    } else {
                        local84[i] = 0
                    }
                }

                fun10040f38(&local84, local28, local24, &local38)
                var countNz: Int32 = 0
                for i in 0..<Int(iVar13) {
                    if local84[i] != 0 { countNz += 1 }
                }

                let diff = countNz - countOne
                if (diff * diff) / (iVar13 - countNz) < 0x12 {
                    let dst = Int(param5 * localD4)
                    localD4 += 1
                    param4[dst] = iVar7
                    param4[dst + 1] = iVar4
                    param4[dst + 2] = iVar5
                    param4[dst + 3] = iVar6
                    param4[dst + 4] = Int32(Int16(truncatingIfNeeded: iVar16))
                }

                localE0 += 1
                if localE0 > iVar3 { break }
            }
        }
        param4[0] = localD4 - 1
        return 0
    }

    /// RVA `0x35c34`: `FUN_10035c34`
    private static func fun10035c34(
        _ param1: inout [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: inout [Int32],
        _ param5: Int32
    ) -> Int32 {
        let total = Int(param2 * param3)
        var local88 = [Int16](repeating: 0, count: total)
        let iVar2 = param4[0]
        var iVar7: Int32 = 1
        if 0 < iVar2 {
            while true {
                let base = Int(iVar7 * param5)
                let iVar3 = param4[base]
                let local14 = param4[base + 1]
                var iVar6 = param4[base + 2]
                let iVar4 = param4[base + 3]
                let iVar5 = param4[base + 4]
                if iVar6 <= iVar4 {
                    var row = iVar6 * param2
                    while true {
                        if iVar3 <= local14 {
                            var x = iVar3
                            while true {
                                if param1[Int(row + x)] == Int16(truncatingIfNeeded: iVar5) {
                                    local88[Int(row + x)] = Int16(truncatingIfNeeded: iVar7)
                                }
                                x += 1
                                if x > local14 { break }
                            }
                        }
                        row += param2
                        iVar6 += 1
                        if iVar6 > iVar4 { break }
                    }
                }
                param4[base + 4] = iVar7
                iVar7 += 1
                if iVar7 > iVar2 { break }
            }
        }
        for i in 0..<total { param1[i] = local88[i] }
        return 0
    }

    /// RVA `0x35dc8`: `FUN_10035dc8`
    private static func fun10035dc8(_ param1: [Int16], _ param2: Int32, _ param4: inout [Int32], _ param5: Int32) {
        let iVar2 = param4[0]
        var local40 = param4[1]
        if local40 <= iVar2 {
            var srcIdx = Int(local40 * param5)
            var local3c = local40
            while true {
                let iVar3 = param4[srcIdx]
                let iVar4 = param4[srcIdx + 1]
                let iVar5 = param4[srcIdx + 2]
                let iVar6 = param4[srcIdx + 3]
                let iVar7 = param4[srcIdx + 4]
                var local18: Int32 = 0
                if iVar5 <= iVar6 {
                    var row = iVar5 * param2
                    var y = iVar5
                    while true {
                        if iVar3 <= iVar4 {
                            var x = iVar3
                            while true {
                                if param1[Int(row + x)] == Int16(truncatingIfNeeded: iVar7) {
                                    local18 += 1
                                }
                                x += 1
                                if x > iVar4 { break }
                            }
                        }
                        row += param2
                        y += 1
                        if y > iVar6 { break }
                    }
                }
                if (0x14 < local18)
                    && (0x2c < ((local18 * 100) / ((iVar4 - iVar3) + 1)) / ((iVar6 - iVar5) + 1))
                {
                    let dst = Int(local40 * param5)
                    local40 += 1
                    param4[dst] = iVar3
                    param4[dst + 1] = iVar4
                    param4[dst + 2] = iVar5
                    param4[dst + 3] = iVar6
                    param4[dst + 4] = Int32(Int16(truncatingIfNeeded: iVar7))
                }
                srcIdx += Int(param5)
                local3c += 1
                if local3c > iVar2 { break }
            }
        }
        param4[0] = local40 - 1
    }

    /// RVA `0x35f2c`: `FUN_10035f2c`
    private static func fun10035f2c(
        _ param1: inout [UInt8],
        _ dstOff: Int,
        _ param2: Int32,
        _ param4: [Int16],
        _ param5: Int32,
        _ param6: Int32,
        _ param7: Int32
    ) {
        if 0 < param6 {
            var iVar2 = dstOff
            for iVar4 in 0..<param6 {
                var dst = iVar2
                if 0 < param5 {
                    let srcRow = Int(param5 * iVar4)
                    for iVar7 in 0..<Int(param5) {
                        let uVar1 = UInt8(truncatingIfNeeded: param4[srcRow + iVar7])
                        if 0 < param7 {
                            for _ in 0..<Int(param7) {
                                param1[dst] = uVar1
                                dst += 1
                            }
                        }
                    }
                }
                let rowBytes = Int(param7 * param5)
                var puVar6 = iVar2
                if 1 < param7 {
                    for _ in 1..<Int(param7) {
                        let nextRow = puVar6 + Int(param2)
                        for k in 0..<rowBytes {
                            param1[nextRow + k] = param1[iVar2 + k]
                        }
                        puVar6 = nextRow
                    }
                }
                iVar2 += Int(param7 * param2)
            }
        }
    }

    /// RVA `0x35414`: `FUN_10035414`
    private static func fun10035414(
        _ param1: inout [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: inout [Int32],
        _ param5: Int32,
        _ param6: Int32,
        _ param7: inout [UInt8],
        _ dstOff: Int,
        _ param8: Int32,
        _ param10: Int32
    ) -> Int32 {
        fun10035dc8(param1, param2, &param4, param5)
        var iVar1 = fun10035548(&param4, param5, param6)
        if iVar1 != 0 { return iVar1 }
        iVar1 = fun100357c8(param1, param2, param3, &param4, param5)
        if iVar1 != 0 { return iVar1 }
        iVar1 = fun10035c34(&param1, param2, param3, &param4, param5)
        if iVar1 != 0 { return iVar1 }
        let count = param4[0]
        if param10 != 1 && 0 < count {
            var idx = 0
            for _ in 1...Int(count) {
                idx += Int(param5)
                param4[idx] *= param10
                param4[idx + 1] = param10 - 1 + param4[idx + 1] * param10
                param4[idx + 2] *= param10
                param4[idx + 3] = param10 - 1 + param4[idx + 3] * param10
            }
        }
        fun10035f2c(&param7, dstOff, param8, param1, param2, param3, param10)
        return 0
    }

    /// RVA `0x368d0`: `FUN_100368d0`
    private static func fun100368d0(
        _ param1: [Int32],
        _ param4: [Int32],
        _ param7: inout [UInt8],
        _ param8: Int32,
        _ param9: Int32,
        _ param10: [Int16]
    ) -> Int32 {
        let n = Int(param8 * param9)
        for i in 0..<n { param7[i] = 0 }
        var local8: Int32 = 0
        if 0 < n {
            for i in 0..<n {
                let iVar1 = param1[i]
                let iVar2 = param4[i]
                let idxX = (iVar1 / 4) + 0x19
                let idxY = (iVar2 / 4) + 0x1f
                if idxX >= 0 && idxX < 0x40 && idxY >= 0 && idxY < 0x40 && 1 < param10[Int(idxY * 0x40 + idxX)] {
                    param7[i] = 0xff
                    local8 += 1
                }
            }
        }
        return local8
    }

    /// RVA `0x40260`: `FUN_10040260`
    private static func fun10040260(_ param1: inout [Int16], _ param2: Int32, _ param3: Int32, _ param4: inout Int32) -> Int32 {
        let iVar11 = (param3 * param2) / 2
        let total = Int(param2 * param3)
        var local68 = [Int16](repeating: 0, count: total)
        var local1c = [Int16](repeating: 0, count: Int(iVar11))

        if 0 < param2 {
            let lastRow = Int((param3 - 1) * param2)
            for x in 0..<Int(param2) {
                param1[lastRow + x] = 0
                param1[x] = 0
            }
        }
        if 0 < param3 {
            for y in 0..<Int(param3) {
                let row = y * Int(param2)
                param1[row + Int(param2) - 1] = 0
                param1[row] = 0
            }
        }

        for i in 0..<total { local68[i] = param1[i] }
        var local74: Int32 = 1
        let w = Int(param2)

        if 1 < param3 - 1 && 1 < param2 - 1 {
            for y in 1..<Int(param3 - 1) {
                let row = y * w
                let prevRow = row - w
                for cx in 1..<Int(param2 - 1) {
                    if local68[row + cx] == 0 {
                        param1[row + cx] = 0
                    } else {
                        let sVar1 = local68[prevRow + cx + 1]
                        let sVar2 = local68[prevRow + cx]
                        let sVar3 = local68[prevRow + cx - 1]
                        let sVar4 = local1c[Int(param1[row + cx - 1])]
                        let iVar10 = Int32(sVar4)
                        let sVar5 = local1c[Int(param1[prevRow + cx + 1])]
                        let iVar14 = Int32(sVar5)
                        let sVar6 = local1c[Int(param1[prevRow + cx])]
                        let sVar7 = local1c[Int(param1[prevRow + cx - 1])]

                        if local68[row + cx - 1] == 0 {
                            if sVar1 == 0 {
                                if sVar2 == 0 {
                                    if sVar3 == 0 {
                                        local1c[Int(local74)] = Int16(truncatingIfNeeded: local74)
                                        param1[row + cx] = Int16(truncatingIfNeeded: local74)
                                        local74 += 1
                                        if local74 == iVar11 { return 0x100 }
                                    } else {
                                        param1[row + cx] = sVar7
                                    }
                                } else {
                                    param1[row + cx] = sVar6
                                }
                            } else {
                                param1[row + cx] = sVar5
                                if sVar3 != 0 {
                                    if Int32(sVar7) < iVar14 {
                                        local1c[Int(iVar14)] = sVar7
                                    } else {
                                        local1c[Int(sVar7)] = sVar5
                                    }
                                }
                            }
                        } else {
                            param1[row + cx] = sVar4
                            if sVar1 == 0 {
                                if sVar2 != 0 {
                                    if Int32(sVar6) < iVar10 {
                                        local1c[Int(iVar10)] = sVar6
                                    } else {
                                        local1c[Int(sVar6)] = sVar4
                                    }
                                }
                            } else if iVar14 < iVar10 {
                                local1c[Int(iVar10)] = sVar5
                            } else {
                                local1c[Int(iVar14)] = sVar4
                            }
                        }
                    }
                }
            }
        }

        param4 = local74 - 1
        fun10040834(&param1, param2, param3, &local1c, &param4)
        return 0
    }

    /// RVA `0x3698c`: `FUN_1003698c`
    private static func fun1003698c(
        _ param1: [Int32],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: inout [Int16],
        _ param5: Int32,
        _ param6: Int32,
        _ param7: inout Int32,
        _ param8: inout Int32
    ) -> Int32 {
        var local6c: Int32 = 0
        var local84: Int32 = 0
        var local70: Int32 = 0
        let limitY = param3 - 1

        if 1 < limitY {
            for y in 1..<limitY {
                if 1 < param2 - 1 {
                    let row = Int(y * param2)
                    for x in 1..<(param2 - 1) {
                        let iVar5 = param1[row + Int(x)]
                        if iVar5 != 0 {
                            local6c &+= iVar5
                            local70 += 1
                            local84 &+= (iVar5 &* iVar5)
                        }
                    }
                }
            }
        }
        if local70 == 0 { local70 = 1 }

        let mean = local6c / local70
        let sqMean = (local6c &* local6c) / local70
        let vVar = (local84 &- sqMean) / local70
        let dVar6 = Double(vVar).squareRoot()
        param8 = truncToI32(dVar6 * f64_10128760) &+ mean

        for i in 0..<Int(param5 * param6) { param4[i] = 0 }

        if 1 < limitY {
            for y in 1..<limitY {
                if 1 < param2 - 1 {
                    let srcRow = Int(y * param2)
                    let dstRow = Int(y * param5)
                    for ux in 1..<Int(param2 - 1) {
                        if mean < param1[srcRow + ux] {
                            param4[dstRow + ux] = 0xff
                        }
                    }
                }
            }
        }

        return fun10040260(&param4, param5, param6, &param7)
    }

    /// RVA `0x36c24`: `FUN_10036c24`
    private static func fun10036c24(
        _ param1: inout [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: inout [Int32],
        _ param5: Int32,
        _ param7: Int32,
        _ param8: Int32
    ) -> Int32 {
        let total = Int(param2 * param3)
        var local5c = [Int16](repeating: 0, count: total)

        let iVar5 = (param8 + 0x28) / 2 + 1
        let iVar8 = (param8 + 0x5c) / 2 + 1
        let iVar1 = (param3 * 3 - 6) / 4 + 1
        let iVar2 = (param3 - 2) / 2 + 1
        let minXHigh = (param8 + 0x10) / 2 + 1
        let minYLow = (param3 - 2) / 4 + 1
        var local70: Int32 = 0

        if 0 < param7 {
            for iVar9 in 1...param7 {
                let base = Int(iVar9 * param5)
                param4[base + 4] = 0
                if param4[base + 3] != 0 && iVar1 <= param4[base + 1] {
                    var local68: Int32 = 0
                    if 0 < param3 {
                        for y in 0..<param3 {
                            let row = Int(y * param2)
                            for x in 0..<param2 {
                                if Int32(param1[row + Int(x)]) == iVar9 && local68 < x {
                                    local68 = x
                                }
                            }
                        }
                    }
                    if param4[base] < minXHigh || iVar8 < param4[base] || local68 < iVar5 {
                        param4[base + 4] = 0xff
                    } else {
                        local70 = 0xff
                    }
                }
            }
        }

        if 0 < param7 {
            for iVar9 in 1...param7 {
                let base = Int(iVar9 * param5)
                if param4[base + 3] != 0 && param4[base + 1] < iVar1
                    && (local70 == 0xff || iVar8 < param4[base] || param4[base] < iVar5 || param4[base + 1] < iVar2)
                {
                    param4[base + 4] = 0xff
                }
            }
        }

        if 0 < param7 {
            for iVar1Idx in 1...param7 {
                let base = Int(iVar1Idx * param5)
                if param4[base + 3] == 0
                    && param4[base + 1] < iVar2
                    && (param4[base + 1] < minYLow || param4[base] < iVar5)
                {
                    param4[base + 4] = 0xff
                }
            }
        }

        if 0 < param3 {
            for y in 0..<Int(param3) {
                let row = y * Int(param2)
                for x in 0..<Int(param2) {
                    let lbl = Int32(param1[row + x])
                    if lbl != 0 {
                        local5c[row + x] = Int16(truncatingIfNeeded: param4[Int(lbl * param5 + 4)])
                    }
                }
            }
        }

        for i in 0..<total { param1[i] = local5c[i] }
        return 0
    }

    /// RVA `0x3705c`: `FUN_1003705c`
    private static func fun1003705c(
        _ param1: [Int32],
        _ param4: [Int32],
        _ param7: inout [UInt8],
        _ param8: Int32,
        _ param9: Int32,
        _ param10: [Int16],
        _ param11: Int32
    ) -> Int32 {
        let total = Int(param8 * param9)
        var iVar3: Int32 = 0
        var iVar4: Int32 = 0
        if 0 < param8 * param9 {
            for i in 0..<total {
                iVar4 = iVar3
                if param7[i] != 0 {
                    iVar4 = iVar3 + 1
                    let idx = Int(param4[i] * param11 + param1[i])
                    if param10[idx] != 0 {
                        param7[i] = 0
                        iVar4 = iVar3
                    }
                }
                iVar3 = iVar4
            }
        }
        return iVar4
    }

    /// RVA `0x370d0`: `FUN_100370d0`
    private static func fun100370d0(
        _ param1: inout [Int32],
        _ param4: inout [Int32],
        _ param7: inout [Int32],
        _ param8: Int32,
        _ param9: Int32,
        _ param10: [UInt8],
        _ param11: Int32,
        _ param12: Int32,
        _ param13: Int32,
        _ param14: Int32
    ) {
        for i in 0..<Int(param8 * param9) { param7[i] = 0 }
        let total = Int(param11 * param12)
        if 0 < total {
            for i in 0..<total {
                if param10[i] != 0 {
                    let iVar5 = (param1[i] + param14) / 2
                    let iVar4 = (param4[i] + param13) / 2 + 1
                    let histIdx = Int(param8 * iVar4 + iVar5 + 1)
                    param7[histIdx] += 1
                    param1[i] = iVar5 + 1
                    param4[i] = iVar4
                }
            }
        }
    }

    /// RVA `0x3718c`: `FUN_1003718c`
    private static func fun1003718c(
        _ param1: [Int32],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: [Int16],
        _ param5: Int32,
        _ param7: inout [Int32],
        _ param8: Int32,
        _ param9: Int32,
        _ param10: Int32,
        _ param11: Int32
    ) {
        for i in 0..<Int(param8 * param9) { param7[i] = 0 }
        var local14: Int32 = 0
        if 0 < param3 && 0 < param2 {
            for y in 0..<param3 {
                let row1 = Int(y * param2)
                let row4 = Int(y * param5)
                for x in 0..<param2 {
                    let lbl = Int32(param4[row4 + Int(x)])
                    if lbl != 0 {
                        let base = Int(lbl * param8)
                        let val = param1[row1 + Int(x)]
                        local14 += val
                        param7[base + 4] += val
                        if param7[base + 2] < val {
                            param7[base] = x
                            param7[base + 1] = y
                            param7[base + 2] = val
                        }
                    }
                }
            }
        }
        if 0 < param10 {
            for k in 1...param10 {
                let base = Int(k * param8)
                if param11 <= param7[base + 2] && 6 < (param7[base + 4] * 100) / local14 {
                    param7[base + 3] = 0xff
                }
            }
        }
    }

    /// RVA `0x36054`: `FUN_10036054`
    private static func fun10036054(
        _ param1: [Int16],
        _ param4: [Int16],
        _ param7: [Int16],
        _ param10: [Int16],
        _ param13: inout [Int16],
        _ param14: Int32,
        _ param15: Int32
    ) -> Int32 {
        let iVar5 = Int(param14 * param15)
        var localA0 = [Int32](repeating: 0, count: iVar5)
        var local54 = [Int32](repeating: 0, count: iVar5)
        var local48 = [UInt8](repeating: 0, count: iVar5)

        for i in 0..<iVar5 {
            let g = Int32(param7[i])
            let b = Int32(param10[i])
            let r = Int32(param4[i])
            localA0[i] = r - g
            local54[i] = b - g
        }

        let hitCount = fun100368d0(localA0, local54, &local48, param14, param15, param1)
        if hitCount == 0 { return 0x100 }
        if (hitCount * 100) / (param14 * param15) < 6 {
            for i in 0..<iVar5 { param13[i] = Int16(local48[i]) }
            return 0
        }

        var iVar8: Int32 = 0x400
        var iVar7: Int32 = -0x400
        var localB0: Int32 = 0x400
        var localB4: Int32 = -0x400

        for i in 0..<iVar5 {
            let r = Int32(param4[i])
            let g = Int32(param7[i])
            let b = Int32(param10[i])
            local54[i] = (r + g + b) / 3
            let v = local54[i]
            if v < iVar8 { iVar8 = v }
            if iVar7 < v { iVar7 = v }
            if local48[i] != 0 {
                localA0[i] = (r * 0x3c + g * -0x1c + b * -0x20) / 0x3c
                let c = localA0[i]
                if localB4 < c { localB4 = c }
                if c < localB0 { localB0 = c }
            }
        }

        let local38 = ((localB4 - localB0) + 1) / 2 + 3
        let local34 = ((iVar7 - iVar8) + 1) / 2 + 3
        var local3c = [Int32](repeating: 0, count: Int(local38 * local34))
        var local30 = [Int16](repeating: 0, count: Int(local38 * local34))

        fun100370d0(&localA0, &local54, &local3c, local38, local34, local48, param14, param15, -iVar8, -localB0)

        var local24: Int32 = 0
        var local20: Int32 = 0
        var err = fun1003698c(local3c, local38, local34, &local30, local38, local34, &local24, &local20)
        if err != 0 { return err }

        let local18: Int32 = 5
        let local14 = local24 + 1
        var local1c = [Int32](repeating: 0, count: Int(local14 * local18))

        fun1003718c(local3c, local38, local34, local30, local38, &local1c, local18, local14, local24, local20)
        err = fun10036c24(&local30, local38, local34, &local1c, local18, local24, -localB0)
        if err != 0 { return err }

        let kept = fun1003705c(localA0, local54, &local48, param14, param15, local30, local38)
        if kept == 0 { return 0x100 }

        for i in 0..<iVar5 { param13[i] = Int16(local48[i]) }
        return 0
    }

    /// RVA `0x3c980`: `FUN_1003c980`
    private static func fun1003c980(_ param1: inout [Int16], _ param2: Int32, _ param3: Int32) -> Int32 {
        let total = Int(param2 * param3)
        let local78 = Array(param1[0..<total])
        let w = Int(param2)
        var aiStack = [Int32](repeating: 0, count: 9)

        if 1 < param3 - 1 && 1 < param2 - 1 {
            local78.withUnsafeBufferPointer { lBuf in
                param1.withUnsafeMutableBufferPointer { pBuf in
                    for y in 1..<Int(param3 - 1) {
                        for ux in 1..<Int(param2 - 1) {
                            for dy in 0..<3 {
                                let r = (y - 1 + dy) * w
                                let base = dy * 3
                                aiStack[base] = Int32(lBuf[r + ux - 1])
                                aiStack[base + 1] = Int32(lBuf[r + ux])
                                aiStack[base + 2] = Int32(lBuf[r + ux + 1])
                            }
                            var iVar5 = 4
                            while 0 < iVar5 {
                                var iVar4 = iVar5
                                while iVar4 < 9 {
                                    var iVar6 = iVar4 - iVar5
                                    while -1 < iVar6 {
                                        let iVar1 = aiStack[iVar6]
                                        if iVar1 <= aiStack[iVar5 + iVar6] { break }
                                        aiStack[iVar6] = aiStack[iVar5 + iVar6]
                                        aiStack[iVar5 + iVar6] = iVar1
                                        iVar6 -= iVar5
                                    }
                                    iVar4 += 1
                                }
                                iVar5 /= 2
                            }
                            pBuf[y * w + ux] = Int16(truncatingIfNeeded: aiStack[4])
                        }
                    }
                }
            }
        }
        return 0
    }

    /// RVA `0x3cb60`: `FUN_1003cb60`
    private static func fun1003cb60(
        _ param1: [Int16],
        _ srcOff: Int,
        _ param2: Int32,
        _ param4: inout [Int16],
        _ param7: inout [Int16],
        _ param8: Int32,
        _ param9: Int32,
        _ param10: inout [Int16]
    ) {
        var dstIdx = 0
        if 0 < param9 {
            var rowOff = srcOff
            for _ in 0..<Int(param9) {
                var srcIdx = rowOff
                if 0 < param8 {
                    for _ in 0..<Int(param8) {
                        param4[dstIdx] = param1[srcIdx]
                        param7[dstIdx] = param1[srcIdx + 1]
                        param10[dstIdx] = param1[srcIdx + 2]
                        srcIdx += 3
                        dstIdx += 1
                    }
                }
                rowOff += Int(param2)
            }
        }
    }

    /// RVA `0x3cd34`: `FUN_1003cd34`
    private static func fun1003cd34(_ param1: inout [Int16], _ param2: Int32, _ param3: Int32) {
        let total = Int(param2 * param3)
        if 0 < total {
            for i in 0..<total {
                var iVar2 = ((Int32(param1[i]) * 800) >> 10) - 0x67
                if 0x3ff < iVar2 { iVar2 = 0x3ff }
                if iVar2 < 1 { iVar2 = 0 }
                param1[i] = Int16(truncatingIfNeeded: iVar2)
            }
        }
    }

    /// RVA `0x3c47c`: `FUN_1003c47c`
    private static func fun1003c47c(
        _ param1: [Int16],
        _ srcOff: Int,
        _ param2: Int32,
        _ param4: inout [Int16],
        _ param5: Int32,
        _ param6: Int32,
        _ param7: inout [Int16],
        _ param8: Int32,
        _ param9: Int32,
        _ param10: inout [Int16],
        _ param11: Int32,
        _ param12: Int32,
        _ param13: Int32
    ) -> Int32 {
        let iVar12 = param13 * param9
        let iVar9 = param13 * param8
        let bufLen = Int(iVar9 * iVar12)
        var local74 = [Int16](repeating: 0, count: bufLen)
        var local28 = [Int16](repeating: 0, count: bufLen)
        var local1c = [Int16](repeating: 0, count: bufLen)

        fun1003cb60(param1, srcOff, param2, &local74, &local28, iVar9, iVar12, &local1c)
        fun1003cd34(&local74, iVar9, iVar12)
        fun1003cd34(&local28, iVar9, iVar12)
        fun1003cd34(&local1c, iVar9, iVar12)

        let area = param13 * param13
        if 0 < param9 {
            var yBase: Int32 = 0
            for y in 0..<param9 {
                if 0 < param8 {
                    var xBase: Int32 = 0
                    for x in 0..<param8 {
                        var sum0: Int32 = 0
                        var sum1: Int32 = 0
                        var sum2: Int32 = 0
                        if 0 < param13 {
                            for dy in 0..<param13 {
                                let row = Int((yBase + dy) * iVar9)
                                for dx in 0..<param13 {
                                    let idx = row + Int(xBase + dx)
                                    sum0 += Int32(local74[idx])
                                    sum1 += Int32(local28[idx])
                                    sum2 += Int32(local1c[idx])
                                }
                            }
                        }
                        xBase += param13
                        param4[Int(y * param5 + x)] = Int16(truncatingIfNeeded: sum0 / area)
                        param7[Int(y * param8 + x)] = Int16(truncatingIfNeeded: sum1 / area)
                        param10[Int(y * param11 + x)] = Int16(truncatingIfNeeded: sum2 / area)
                    }
                }
                yBase += param13
            }
        }

        var err = fun1003c980(&param4, param5, param6)
        if err != 0 { return err }
        err = fun1003c980(&param7, param8, param9)
        if err != 0 { return err }
        return fun1003c980(&param10, param11, param12)
    }

    /// RVA `0x3ccc8`: `FUN_1003ccc8`
    private static func fun1003ccc8(
        _ param1: Int32,
        _ param2: Int32,
        _ param3: inout Int32,
        _ param4: inout Int32,
        _ param5: inout Int32
    ) {
        var iVar3: Int32 = 1
        let iVar2 = param1 <= param2 ? param1 : param2
        var iVar1 = iVar2
        while 0x37 < iVar1 {
            iVar3 += 1
            iVar1 = iVar2 / iVar3
        }
        param3 = param1 / iVar3
        param4 = param2 / iVar3
        param5 = iVar3
    }

    /// RVA `0x3ceb8`: `FUN_1003ceb8`
    private static func fun1003ceb8(
        _ param1: [Int32],
        _ param2: Int32,
        _ param4: inout [SubjectBox],
        _ param5: inout UInt8
    ) {
        var iVar4 = param1[0]
        if 99 < iVar4 { iVar4 = 100 }
        param5 = UInt8(truncatingIfNeeded: iVar4)
        if 0 < iVar4 {
            for i in 0..<Int(iVar4) {
                let src = (i + 1) * Int(param2)
                param4[i] = SubjectBox(
                    x0: Int16(truncatingIfNeeded: param1[src]),
                    y0: Int16(truncatingIfNeeded: param1[src + 2]),
                    x1: Int16(truncatingIfNeeded: param1[src + 1]),
                    y1: Int16(truncatingIfNeeded: param1[src + 3]),
                    classId: 10,
                    label: Int16(truncatingIfNeeded: param1[src + 4])
                )
            }
        }
    }

    /// RVA `0x3d470`: `FUN_1003d470`
    private static func fun1003d470(
        _ param1: [Int16],
        _ param2: Int32,
        _ param4: inout [Int16],
        _ param5: Int32,
        _ param6: Int32,
        _ param7: Int32,
        _ param8: inout Int32
    ) -> Int32 {
        let iVar8 = (param6 * param5) / 2
        let total = Int(param5 * param6)
        var local68 = [Int16](repeating: 0, count: total)
        var local1c = [Int16](repeating: 0, count: Int(iVar8))

        if 0 < param5 {
            let rBot1 = Int((param6 - 1) * param5)
            let rBot2 = Int((param6 - 2) * param5)
            let rTop2 = Int(param5)
            for x in 0..<Int(param5) {
                param4[rBot1 + x] = 0
                param4[x] = 0
                param4[rBot2 + x] = 0
                param4[rTop2 + x] = 0
            }
        }
        if 0 < param6 {
            let w = Int(param5)
            for y in 0..<Int(param6) {
                let row = y * w
                param4[row + w - 1] = 0
                param4[row] = 0
                param4[row + w - 2] = 0
                param4[row + 1] = 0
            }
        }

        for i in 0..<total { local68[i] = param4[i] }
        var localB4: Int32 = 1

        if 2 < param6 - 2 && 2 < param5 - 2 {
            let w5 = Int(param5)
            let w2 = Int(param2)
            for localB8 in 2..<Int(param6 - 2) {
                let row5 = localB8 * w5
                let prevRow5 = row5 - w5
                let row2 = localB8 * w2
                let prevRow2 = row2 - w2
                for cx in 2..<Int(param5 - 2) {
                    if local68[row5 + cx] == 0 {
                        param4[row5 + cx] = 0
                    } else {
                        let sVar1 = local68[prevRow5 + cx]
                        let sVar2 = local1c[Int(param4[row5 + cx - 1])]
                        let sVar3 = local1c[Int(param4[prevRow5 + cx])]
                        let iVar7 = Int32(param1[row2 + cx - 1])
                        let iVar5 = Int32(param1[row2 + cx])
                        let iVar9 = Int32(param1[prevRow2 + cx])
                        if local68[row5 + cx - 1] == 0 || iVar7 < iVar5 - param7 || param7 + iVar5 < iVar7 {
                            if sVar1 == 0 || iVar9 < iVar5 - param7 || iVar5 + param7 < iVar9 {
                                local1c[Int(localB4)] = Int16(truncatingIfNeeded: localB4)
                                param4[row5 + cx] = Int16(truncatingIfNeeded: localB4)
                                localB4 += 1
                                if localB4 == iVar8 { return 0x100 }
                            } else {
                                param4[row5 + cx] = sVar3
                            }
                        } else {
                            param4[row5 + cx] = sVar2
                            if sVar1 != 0 && iVar5 - param7 <= iVar9 && iVar9 <= param7 + iVar5 {
                                if Int32(sVar3) < Int32(sVar2) {
                                    local1c[Int(sVar2)] = sVar3
                                } else {
                                    local1c[Int(sVar3)] = sVar2
                                }
                            }
                        }
                    }
                }
            }
        }

        param8 = localB4 - 1
        fun10040834(&param4, param5, param6, &local1c, &param8)
        return 0
    }

    /// RVA `0x3dacc`: `FUN_1003dacc`
    private static func fun1003dacc(
        _ param1: inout [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: inout Int32,
        _ param5: Int32
    ) -> Int32 {
        let iVar6 = Int(param2 * param3)
        let local58 = (param2 * param3) / 2
        var local5c = [Int32](repeating: 0, count: Int(local58))

        if 0 < param2 {
            let lastRow = Int((param3 - 1) * param2)
            for x in 0..<Int(param2) {
                param1[lastRow + x] = 0
                param1[x] = 0
            }
        }
        if 0 < param3 {
            let w = Int(param2)
            for y in 0..<Int(param3) {
                let row = y * w
                param1[row + w - 1] = 0
                param1[row] = 0
            }
        }

        let w = Int(param2)
        if 1 < param3 - 1 && 1 < param2 - 1 {
            for y in 1..<Int(param3 - 1) {
                let row = y * w
                for cx in 1..<Int(param2 - 1) {
                    let iVar5 = Int32(param1[row + cx])
                    if iVar5 != 0 {
                        let mask = UInt16(bitPattern: param1[row + cx + 1])
                            & UInt16(bitPattern: param1[row + cx - 1])
                            & UInt16(bitPattern: param1[row + w + cx])
                            & UInt16(bitPattern: param1[row - w + cx])
                        if iVar5 == Int32(Int16(bitPattern: mask)) {
                            local5c[Int(iVar5)] += 1
                        }
                    }
                }
            }
        }

        local5c[0] = 0
        var iVar4: Int32 = 1
        if 0 < param4 {
            for i in 1...Int(param4) {
                if param5 < local5c[i] {
                    local5c[i] = iVar4
                    iVar4 += 1
                } else {
                    local5c[i] = 0
                }
            }
        }
        param4 = iVar4 - 1
        for i in 0..<iVar6 {
            param1[i] = Int16(truncatingIfNeeded: local5c[Int(param1[i])])
        }
        return 0
    }

    /// RVA `0x3df5c`: `FUN_1003df5c`
    private static func fun1003df5c(
        _ param1: [Int16],
        _ param2: Int32,
        _ param4: [Int16],
        _ param5: Int32,
        _ param6: Int32,
        _ param7: inout Int32
    ) {
        let dVar4 = f64_10138260
        var dVar17 = f64_10138270
        var dVar1 = f64_10138270
        var dVar2 = f64_10138270

        if 1 < param6 - 1 && 1 < param5 - 1 {
            let w1 = Int(param2)
            let w4 = Int(param5)
            for y in 1..<Int(param6 - 1) {
                let row4 = y * w4
                let row1 = y * w1
                for ux in 1..<Int(param5 - 1) {
                    if param4[row4 + ux] != 0 {
                        let iVar14 = Int32(param1[row1 + ux])
                        var iVar11: Int32 = 0
                        var iVar6 = y - 1
                        while iVar6 <= y + 1 {
                            let r = iVar6 * w1
                            let diffL = abs(iVar14 - Int32(param1[r + ux - 1]))
                            let iVar16 = diffL <= iVar11 ? iVar11 : diffL
                            let diffR = abs(iVar14 - Int32(param1[r + ux + 1]))
                            iVar11 = diffR <= iVar16 ? iVar16 : diffR
                            iVar6 += 2
                        }
                        if iVar11 != 0 {
                            dVar2 += f64_10138268
                            let dVar3 = Double(iVar11) / f64_10138260
                            dVar17 += dVar3
                            dVar1 += dVar3 * dVar3
                        }
                    }
                }
            }
        }

        if dVar2 < f64_10138268 { dVar2 = f64_10138268 }
        let std = ((dVar1 - (dVar17 * dVar17) / dVar2) / dVar2).squareRoot()
        var iVar10 = truncToI32(std * dVar4 * f64_10138268)
        if iVar10 < 2 { iVar10 = 1 }
        param7 = iVar10
    }

    /// RVA `0x3d3d8`: `FUN_1003d3d8`
    private static func fun1003d3d8(
        _ param1: [Int16],
        _ param2: Int32,
        _ param4: inout [Int16],
        _ param5: Int32,
        _ param6: Int32,
        _ param7: inout Int32
    ) -> Int32 {
        var thresh: Int32 = 0
        fun1003df5c(param1, param2, param4, param5, param6, &thresh)
        var err = fun1003d470(param1, param2, &param4, param5, param6, thresh, &param7)
        if err != 0 { return err }
        if param7 == 0 { return 0x100 }
        err = fun1003dacc(&param4, param5, param6, &param7, 3)
        if err != 0 { return err }
        return param7 < 0x81 ? 0 : 0x100
    }

    /// RVA `0x3f0c4`: `FUN_1003f0c4`
    private static func fun1003f0c4(
        _ param1: inout [Int16],
        _ param4: inout [Int16],
        _ param5: Int32,
        _ param6: Int32,
        _ param7: Int32
    ) -> Int32 {
        var iVar3: Int32 = 0
        let total = Int(param5 * param6)
        let target = Int16(truncatingIfNeeded: param7)
        for i in 0..<total {
            if param4[i] == target {
                param4[i] = 0
                iVar3 += 1
                param1[i] = 0xff
            } else {
                param1[i] = 0
            }
        }
        return iVar3
    }

    /// RVA `0x3f1ac`: `FUN_1003f1ac`
    private static func fun1003f1ac(
        _ param1: [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: inout [Int32],
        _ param7: inout [Int32],
        _ param10: Int32
    ) {
        if -1 < param10 {
            for i in 0...Int(param10) {
                param4[i] = 0
                param7[i] = 0
            }
        }
        let w = Int(param2)
        if 1 < param3 - 1 && 1 < param2 - 1 {
            for y in 1..<Int(param3 - 1) {
                let row = y * w
                for cx in 1..<Int(param2 - 1) {
                    let sVar3 = param1[row + cx]
                    let lbl = Int(sVar3)
                    if lbl != 0 {
                        param4[lbl] += 1
                        var uVar6: Int32 = sVar3 != param1[row + cx + 1] ? 1 : 0
                        if sVar3 != param1[row + cx - 1] { uVar6 += 1 }
                        if sVar3 != param1[row + w + cx] { uVar6 += 1 }
                        if sVar3 != param1[row - w + cx] { uVar6 += 1 }
                        param7[lbl] += uVar6
                    }
                }
            }
        }
    }

    /// RVA `0x3fd54`: `FUN_1003fd54`
    private static func fun1003fd54(_ param1: inout [Int16], _ param2: Int32, _ param3: Int32, _ param4: inout Int32) -> Int32 {
        let iVar6 = (param3 * param2) / 2
        let total = Int(param2 * param3)
        var local68 = [Int16](repeating: 0, count: total)
        var local1c = [Int16](repeating: 0, count: Int(iVar6))

        if 0 < param2 {
            let lastRow = Int((param3 - 1) * param2)
            for x in 0..<Int(param2) {
                param1[lastRow + x] = 0
                param1[x] = 0
            }
        }
        if 0 < param3 {
            let w = Int(param2)
            for y in 0..<Int(param3) {
                let row = y * w
                param1[row + w - 1] = 0
                param1[row] = 0
            }
        }

        for i in 0..<total { local68[i] = param1[i] }
        var localA4: Int32 = 1
        let w = Int(param2)

        if 1 < param3 - 1 && 1 < param2 - 1 {
            for y in 1..<Int(param3 - 1) {
                let row = y * w
                let prevRow = row - w
                for cx in 1..<Int(param2 - 1) {
                    if local68[row + cx] == 0 {
                        param1[row + cx] = 0
                    } else {
                        let sVar1 = local68[prevRow + cx]
                        let sVar2 = local1c[Int(param1[row + cx - 1])]
                        let sVar3 = local1c[Int(param1[prevRow + cx])]
                        if local68[row + cx - 1] == 0 {
                            if sVar1 == 0 {
                                let lbl = Int16(truncatingIfNeeded: localA4)
                                local1c[Int(localA4)] = lbl
                                localA4 += 1
                                param1[row + cx] = lbl
                                if localA4 == iVar6 { return 0x100 }
                            } else {
                                param1[row + cx] = sVar3
                            }
                        } else {
                            param1[row + cx] = sVar2
                            if sVar1 != 0 {
                                if Int32(sVar3) < Int32(sVar2) {
                                    local1c[Int(sVar2)] = sVar3
                                } else {
                                    local1c[Int(sVar3)] = sVar2
                                }
                            }
                        }
                    }
                }
            }
        }

        param4 = localA4 - 1
        fun10040834(&param1, param2, param3, &local1c, &param4)
        return 0
    }

    /// RVA `0x413b8`: `FUN_100413b8`
    private static func fun100413b8(_ param1: inout [Int16], _ param2: Int32, _ param3: Int32, _ param4: inout [Int16]) {
        let total = Int(param2 * param3)
        for i in 0..<total { param4[i] = param1[i] }
        let w = Int(param2)
        if 1 < param3 - 1 && 1 < param2 - 1 {
            for y in 1..<Int(param3 - 1) {
                let row = y * w
                let nextRow = row + w
                let prevRow = row - w
                for cx in 1..<Int(param2 - 1) {
                    if param4[row + cx] == 0 {
                        let v = UInt16(bitPattern: param4[row + cx + 1])
                            | UInt16(bitPattern: param4[row + cx - 1])
                            | UInt16(bitPattern: param4[nextRow + cx])
                            | UInt16(bitPattern: param4[prevRow + cx])
                            | UInt16(bitPattern: param4[nextRow + cx + 1])
                            | UInt16(bitPattern: param4[nextRow + cx - 1])
                            | UInt16(bitPattern: param4[prevRow + cx + 1])
                            | UInt16(bitPattern: param4[prevRow + cx - 1])
                        param1[row + cx] = Int16(bitPattern: v)
                    }
                }
            }
        }
    }

    /// RVA `0x3e4fc`: `FUN_1003e4fc`
    private static func fun1003e4fc(_ param1: inout [Int16], _ param2: Int32, _ param3: Int32, _ param4: inout Int32) -> Int32 {
        let iVar3 = param2 * param3
        let iVar4Cap = iVar3 / 2
        let total = Int(iVar3)
        var local94 = [Int16](repeating: 0, count: total)
        var local48 = [Int16](repeating: 0, count: total)
        var local3c = [Int16](repeating: 0, count: total)
        var local30 = [Int32](repeating: 0, count: Int(iVar4Cap))
        var local24 = [Int32](repeating: 0, count: Int(iVar4Cap))

        for i in 0..<total {
            local94[i] = param1[i] == 0 ? 0xff : 0
            local48[i] = local94[i]
        }

        fun10040c00(&local94, param2, param3, &local3c)
        var local18: Int32 = 0
        var err = fun1003f6ec(&local94, param2, param3, 0xff, &local18)
        if err != 0 { return err }

        let iVar4 = fun1003f0c4(&param1, &local94, param2, param3, 1)
        fun10040f38(&param1, param2, param3, &local3c)

        var iVar2: Int32 = 0
        for i in 0..<total {
            if param1[i] == 0 {
                param1[i] = 0xff
            } else {
                param1[i] = 0
                iVar2 += 1
            }
        }

        let diff = (iVar3 - iVar4) - (iVar3 - iVar2)
        if (diff * diff) / (iVar3 - iVar2) < 0x11 {
            param4 = 0
            return 0
        }

        param4 = 0xff
        if local18 == 1 { return 0 }

        fun1003f1ac(local94, param2, param3, &local30, &local24, local18)
        if 0 < local18 {
            for idx in 1...Int(local18) {
                let area = local30[idx]
                let perim = local24[idx]
                local30[idx] = area == 0 ? 0x13 : (perim * perim) / area
            }
        }

        for i in 0..<total {
            let lbl = Int(local94[i])
            if lbl != 0 {
                local94[i] = local30[lbl] < 0x13 ? 0 : 0xff
            }
        }

        fun100413b8(&local94, param2, param3, &local3c)
        err = fun1003fd54(&local94, param2, param3, &local18)
        if err != 0 { return err }

        fun1003f1ac(local94, param2, param3, &local30, &local24, local18)
        if 0 < local18 {
            for idx in 1...Int(local18) {
                let area = local30[idx]
                let perim = local24[idx]
                local30[idx] = area == 0 ? 0 : (perim * perim) / area
            }
        }

        for i in 0..<total {
            let lbl = Int(local94[i])
            if lbl != 0 && local30[lbl] < 0x13 {
                local94[i] = 0
            }
        }

        for i in 0..<total {
            if local94[i] != 0 && local48[i] != 0 {
                param1[i] = 0
            }
        }
        return 0
    }

    /// RVA `0x3f12c`: `FUN_1003f12c`
    private static func fun1003f12c(_ param1: [Int16], _ param2: Int32, _ param3: Int32, _ param4: inout [Int32], _ param7: Int32) {
        if -1 < param7 {
            for i in 0...Int(param7) { param4[i] = 0 }
        }
        for i in 0..<Int(param2 * param3) {
            let v = Int(param1[i])
            if v != 0 { param4[v] += 1 }
        }
    }

    /// RVA `0x3f304`: `FUN_1003f304`
    private static func fun1003f304(
        _ param1: [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: inout [Int32],
        _ param5: Int32,
        _ param7: Int32
    ) {
        let s1 = Int(param5)
        let s2 = Int(param5 * 2)
        let s3 = Int(param5 * 3)
        if 0 < param7 {
            for k in 1...Int(param7) {
                param4[k] = param2
                param4[s1 + k] = 0
                param4[s2 + k] = param3
                param4[s3 + k] = 0
            }
        }
        let w = Int(param2)
        if 0 < param3 && 0 < param2 {
            for y in 0..<param3 {
                let row = Int(y) * w
                for x in 0..<param2 {
                    let lbl = Int(param1[row + Int(x)])
                    if lbl != 0 {
                        if x <= param4[lbl] { param4[lbl] = x }
                        if param4[s1 + lbl] <= x { param4[s1 + lbl] = x }
                        if y <= param4[s2 + lbl] { param4[s2 + lbl] = y }
                        if param4[s3 + lbl] <= y { param4[s3 + lbl] = y }
                    }
                }
            }
        }
    }

    /// RVA `0x408d4`: `FUN_100408d4`
    private static func fun100408d4(_ param1: inout [Int16], _ param2: Int32, _ param3: Int32, _ param4: inout [Int16]) {
        let total = Int(param2 * param3)
        for i in 0..<total { param4[i] = param1[i] }
        if 0 < param2 {
            let lastRow = Int((param3 - 1) * param2)
            for x in 0..<Int(param2) {
                param4[lastRow + x] = 0
                param4[x] = 0
            }
        }
        if 0 < param3 {
            let w = Int(param2)
            for y in 0..<Int(param3) {
                let row = y * w
                param4[row + w - 1] = 0
                param4[row] = 0
            }
        }
        let w = Int(param2)
        if 1 < param3 - 1 && 1 < param2 - 1 {
            for y in 1..<Int(param3 - 1) {
                let row = y * w
                for cx in 1..<Int(param2 - 1) {
                    if param4[row + cx] != 0 {
                        let v = UInt16(bitPattern: param4[row + cx + 1])
                            & UInt16(bitPattern: param4[row + cx - 1])
                            & UInt16(bitPattern: param4[row + w + cx])
                            & UInt16(bitPattern: param4[row - w + cx])
                        param1[row + cx] = Int16(bitPattern: v)
                    }
                }
            }
        }
    }

    /// RVA `0x41064`: `FUN_10041064`
    private static func fun10041064(_ param1: inout [Int16], _ param2: Int32, _ param3: Int32, _ param4: inout [Int16]) {
        let total = Int(param2 * param3)
        for i in 0..<total { param4[i] = param1[i] }
        if 0 < param2 {
            let lastRow = Int((param3 - 1) * param2)
            for x in 0..<Int(param2) {
                param4[lastRow + x] = 0
                param4[x] = 0
            }
        }
        if 0 < param3 {
            let w = Int(param2)
            for y in 0..<Int(param3) {
                let row = y * w
                param4[row + w - 1] = 0
                param4[row] = 0
            }
        }
        let w = Int(param2)
        if 1 < param3 - 1 && 1 < param2 - 1 {
            for y in 1..<Int(param3 - 1) {
                let row = y * w
                let nextRow = row + w
                let prevRow = row - w
                for cx in 1..<Int(param2 - 1) {
                    if param4[row + cx] != 0 {
                        let v = UInt16(bitPattern: param4[row + cx + 1])
                            & UInt16(bitPattern: param4[row + cx - 1])
                            & UInt16(bitPattern: param4[nextRow + cx])
                            & UInt16(bitPattern: param4[prevRow + cx])
                            & UInt16(bitPattern: param4[nextRow + cx + 1])
                            & UInt16(bitPattern: param4[nextRow + cx - 1])
                            & UInt16(bitPattern: param4[prevRow + cx + 1])
                            & UInt16(bitPattern: param4[prevRow + cx - 1])
                        param1[row + cx] = Int16(bitPattern: v)
                    }
                }
            }
        }
    }

    /// RVA `0x3ea50`: `FUN_1003ea50`
    private static func fun1003ea50(
        _ param1: inout [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: inout Int32,
        _ param5: Int32,
        _ param6: inout [Int32],
        _ param7: Int32
    ) -> Int32 {
        let iVar4Cap = (param2 * param3) / 2
        let total = Int(param2 * param3)
        var localB8 = [Int16](repeating: 0, count: total)
        var local6c = [Int16](repeating: 0, count: total)
        var local60 = [Int32](repeating: 0, count: Int(iVar4Cap))
        var local54 = [Int32](repeating: 0, count: Int(iVar4Cap * 4))

        if param5 == 0 {
            let base = Int(param4 * param7)
            param6[base] = 2
            param6[base + 1] = param2 - 3
            param6[base + 2] = 2
            param6[base + 3] = param3 - 3
            param4 += 1
            return 0
        }

        let local50 = Int(iVar4Cap)
        var local48: Int32 = 0
        var local40: Int32 = 1
        while true {
            for i in 0..<total { localB8[i] = param1[i] }
            var iVar8: Int32 = 0
            while true {
                let err = fun10040260(&localB8, param2, param3, &local48)
                if err != 0 { return err }
                if local48 == 0 { break }
                fun1003f304(localB8, param2, param3, &local54, iVar4Cap, local48)
                fun10041064(&localB8, param2, param3, &local6c)
                fun100408d4(&localB8, param2, param3, &local6c)
                fun1003f12c(localB8, param2, param3, &local60, local48)

                if 0 < local48 {
                    for iVar4 in 1...Int(local48) {
                        if local60[iVar4] < 4 {
                            let iVar6 = local54[iVar4] - iVar8
                            let iVar5 = local54[iVar4 + local50] + iVar8
                            let local14 = local54[iVar4 + local50 * 2] - iVar8
                            let local18 = local54[iVar4 + local50 * 3] + iVar8
                            let iVar2 = ((iVar5 - iVar6) + (local18 - local14)) * 2 + 4
                            if (iVar2 * iVar2) / (((iVar5 - iVar6) + 1) * ((local18 - local14) + 1)) < 0x13 {
                                let dst = Int(param4 * param7)
                                param6[dst] = iVar6
                                param6[dst + 1] = iVar5
                                param6[dst + 2] = local14
                                param6[dst + 3] = local18
                                param4 += 1
                            }
                            if local14 <= local18 {
                                for y in local14...local18 {
                                    if iVar6 <= iVar5 {
                                        let row = Int(y * param2)
                                        for x in iVar6...iVar5 {
                                            param1[row + Int(x)] = 0
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                iVar8 += 2
            }
            if local40 == 2 { break }
            local40 += 1
        }
        return 0
    }

    /// RVA `0x3efa4`: `FUN_1003efa4`
    private static func fun1003efa4(_ param1: inout [Int32], _ param2: Int32, _ param3: Int32, _ param4: [Int32]) -> Int32 {
        var localA0c = [Int32](repeating: 0, count: 640)
        let iVar2 = param1[0]
        let copyLen = Int(param2 * param3)
        for i in 0..<copyLen { localA0c[i] = param1[i] }
        var iVar3 = param1[1]
        var iVar7: Int32 = 1
        if 0 < iVar2 {
            var src = 5
            for iVar4 in 1...Int(iVar2) {
                let dst: Int
                if param4[iVar4] == 0 {
                    dst = Int(iVar3 * param2)
                    iVar3 += 1
                } else {
                    dst = Int(iVar7 * param2)
                    iVar7 += 1
                }
                for k in 0..<5 { param1[dst + k] = localA0c[src + k] }
                src += 5
            }
        }
        return 0
    }

    /// RVA `0x3f4fc`: `FUN_1003f4fc`
    private static func fun1003f4fc(
        _ param1: inout [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: [Int16],
        _ param5: Int32,
        _ param6: Int32,
        _ param7: Int32,
        _ param8: inout Int32,
        _ param9: inout Int32,
        _ param10: inout Int32,
        _ param11: inout Int32
    ) {
        for i in 0..<Int(param2 * param3) { param1[i] = 0 }

        var local20 = param6
        var local24 = param5
        var local1c: Int32 = 0
        var local18: Int32 = 0
        let target = Int16(truncatingIfNeeded: param7)

        if 0 < param6 {
            var idx = 0
            for y in 0..<param6 {
                if 0 < param5 {
                    for x in 0..<param5 {
                        if param4[idx] == target {
                            param1[idx] = 0xff
                            if y < local20 { local20 = y }
                            if local1c < y { local1c = y }
                            if x < local24 { local24 = x }
                            if local18 < x { local18 = x }
                        }
                        idx += 1
                    }
                }
            }
        }

        local24 -= 2
        if local24 < 1 { local24 = 0 }
        local20 -= 2
        if local20 < 1 { local20 = 0 }

        let iVar2 = local18 + 2 < param5 ? local18 + 2 : param5 - 1
        let iVar4 = local1c + 2 < param6 ? local1c + 2 : param6 - 1

        param8 = local24
        param9 = local20
        let outW = (iVar2 - local24) + 1
        let outH = (iVar4 - local20) + 1
        param10 = outW
        param11 = outH

        if 0 < outH {
            var srcRow = Int(local20 * param2 + local24)
            var dstRow = 0
            for _ in 0..<Int(outH) {
                if 0 < outW {
                    for x in 0..<Int(outW) {
                        param1[dstRow + x] = param1[srcRow + x] == 0 ? 0 : 0xff
                    }
                }
                srcRow += Int(param2)
                dstRow += Int(outW)
            }
        }
    }

    /// RVA `0x3e1cc`: `FUN_1003e1cc`
    private static func fun1003e1cc(
        _ param1: [Int16],
        _ param2: Int32,
        _ param3: Int32,
        _ param4: Int32,
        _ param5: inout [Int32],
        _ param6: Int32,
        _ param7: Int32
    ) -> Int32 {
        var local8c = [Int16](repeating: 0, count: Int(param2 * param3))
        var local40 = [Int32](repeating: 0, count: Int(param7))

        var local34: Int32 = 1
        var local30: Int32 = 0
        var local2c: Int32 = 0
        var local28: Int32 = 0
        var local24: Int32 = 0
        var local14: Int32 = 0

        if 0 < param4 {
            for iVar3 in 1...param4 {
                let iVar4 = local34
                fun1003f4fc(&local8c, param2, param3, param1, param2, param3, iVar3, &local24, &local28, &local2c, &local30)
                var err = fun1003e4fc(&local8c, local2c, local30, &local14)
                if err != 0 { return err }
                if local14 == 0 {
                    local40[0] += 1
                    local40[Int(local34)] = 0xff
                }
                err = fun1003ea50(&local8c, local2c, local30, &local34, local14, &param5, param6)
                if err != 0 { return err }
                if 0x7f < local34 { return 0x100 }
                if iVar4 < local34 {
                    for k in iVar4..<local34 {
                        let base = Int(k * param6)
                        param5[base] += local24
                        param5[base + 1] += local24
                        param5[base + 2] += local28
                        param5[base + 4] = iVar3
                        param5[base + 3] += local28
                    }
                }
            }
        }

        param5[0] = local34 - 1
        param5[1] = local40[0] + 1
        return fun1003efa4(&param5, param6, param7, local40)
    }

    /// RVA `0x3bea0`: `FUN_1003bea0` (root entry point of the `subject` module).
    package static func fun1003bea0(
        _ face: [Int16],
        _ lut: [Int16],
        _ srcRgb: [Int16],
        _ srcW: Int16,
        _ srcH: Int16,
        _ dstMask: inout [UInt8],
        _ dstW: Int16,
        _ dstH: Int16,
        _ outBoxes: inout [SubjectBox],
        _ outCount: inout UInt8
    ) -> Int32 {
        if srcRgb.isEmpty || dstMask.isEmpty {
            return 0x21
        }
        _ = srcH

        outCount = 0
        let dstLen = Int(Int32(dstW) * Int32(dstH))
        for i in 0..<dstLen { dstMask[i] = 0 }

        let iVar5 = Int32(face[4])
        let iVar10 = Int32(face[5])
        let iVar9 = Int32(face[6]) - (iVar5 - 3) / 2
        let iVar7 = Int32(face[7]) - (iVar10 - 3) / 2

        var localAa0: Int32 = 0
        var localAa4: Int32 = 0
        var localAa8: Int32 = 0
        fun1003ccc8(iVar5 - 2, iVar10 - 2, &localAa0, &localAa4, &localAa8)

        let bufLen = Int(localAa0 * localAa4)
        var localA9c = [Int16](repeating: 0, count: bufLen)
        var localA50 = [Int16](repeating: 0, count: bufLen)
        var localA44 = [Int16](repeating: 0, count: bufLen)
        var localA38 = [Int16](repeating: 0, count: bufLen)
        var localA2c = [Int32](repeating: 0, count: 640)

        let srcStride = Int32(srcW) * 3
        let srcOff = Int(iVar9 * 3 + Int32(srcW) * 3 * iVar7)
        let iVar6 = fun1003c47c(
            srcRgb,
            srcOff,
            srcStride,
            &localA9c,
            localAa0,
            localAa4,
            &localA50,
            localAa0,
            localAa4,
            &localA44,
            localAa0,
            localAa4,
            localAa8
        )
        let err: Int32
        if iVar6 == 0 {
            let e1 = fun10036054(lut, localA9c, localA50, localA44, &localA38, localAa0, localAa4)
            if e1 == 0 {
                var local20: Int32 = 0
                let e2 = fun1003d3d8(localA9c, localAa0, &localA38, localAa0, localAa4, &local20)
                if e2 == 0 {
                    let local18: Int32 = 5
                    let local14: Int32 = 0x80
                    let e3 = fun1003e1cc(localA38, localAa0, localAa4, local20, &localA2c, local18, local14)
                    if e3 == 0 {
                        let dstOff = Int(iVar9 + Int32(dstW) * iVar7)
                        let e4 = fun10035414(&localA38, localAa0, localAa4, &localA2c, local18, local14, &dstMask, dstOff, Int32(dstW), localAa8)
                        if e4 == 0 {
                            let count = localA2c[0]
                            if 0 < count {
                                for k in 1...Int(count) {
                                    let base = k * Int(local18)
                                    localA2c[base] += iVar9
                                    localA2c[base + 1] += iVar9
                                    localA2c[base + 2] += iVar7
                                    localA2c[base + 3] += iVar7
                                }
                            }
                            fun1003ceb8(localA2c, local18, &outBoxes, &outCount)
                            return 0
                        }
                        err = e4
                    } else {
                        err = e3
                    }
                } else {
                    err = e2
                }
            } else {
                err = e1
            }
        } else {
            err = iVar6
        }

        if err != 0x100 { return err }
        return 0
    }
}
