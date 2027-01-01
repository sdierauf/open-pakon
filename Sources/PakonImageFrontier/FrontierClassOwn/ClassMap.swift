import Foundation

/// Clean-room translation of the `class_map` module (`0x05e5c`, `0x2e8b8`).
package enum FrontierClassMap {
    /// 8-byte image buffer descriptor (`void *data; short width; short height;`).
    package struct ClassImage: Equatable, Sendable {
        package var data: [UInt8]
        package var width: Int16
        package var height: Int16

        package init(data: [UInt8] = [], width: Int16 = 0, height: Int16 = 0) {
            self.data = data
            self.width = width
            self.height = height
        }
    }

    /// Sampling grid parameters read from `param_4` at offsets `0x7a224..=0x7a230`.
    package struct ClassMapGrid: Equatable, Sendable {
        package var startX: Int32
        package var startY: Int32
        package var stepX: Int32
        package var stepY: Int32

        package init(startX: Int32 = 0, startY: Int32 = 0, stepX: Int32 = 0, stepY: Int32 = 0) {
            self.startX = startX
            self.startY = startY
            self.stepX = stepX
            self.stepY = stepY
        }
    }

    /// Allocates and zero-initializes a `ClassImage` buffer (`FUN_10005e5c` @ `0x05e5c`).
    /// Returns `0` on success, or `0x11` if `(width as i32) * (height as i32) < 0`.
    @discardableResult
    package static func allocClassImage(_ img: inout ClassImage, height: Int16, width: Int16) -> Int32 {
        img.width = width
        img.height = height
        let byteCount = Int32(width) &* Int32(height)
        if byteCount < 0 {
            img.data = []
            return 0x11
        }
        img.data = [UInt8](repeating: 0, count: Int(byteCount))
        return 0
    }

    /// Rebuilds the staggered class map from `src` (`FUN_1002e8b8` @ `0x2e8b8`).
    package static func rebuildClassMap(
        src: ClassImage,
        cropWidth: Int16,
        cropHeight: Int16,
        grid: ClassMapGrid,
        dst: inout ClassImage
    ) -> Int32 {
        let startX = grid.startX
        let startY = grid.startY
        let stepX = grid.stepX
        let stepY = grid.stepY
        let dstW = Int32(dst.width)
        let dstH = dst.height

        var cropped = ClassImage()
        let err = allocClassImage(&cropped, height: cropHeight, width: cropWidth)
        if err != 0 {
            return err
        }

        let srcW = Int32(src.width)
        let srcH = Int32(src.height)
        var srcIdx = (srcW &- Int32(cropWidth)) / 2 &+ srcW &* ((srcH &- Int32(cropHeight)) / 2)

        let cropWStride: Int32
        if cropHeight < 1 {
            cropWStride = Int32(cropped.width)
        } else {
            let copyLen = Int(cropWidth)
            var dstIdx = 0
            src.data.withUnsafeBufferPointer { srcBuf in
                cropped.data.withUnsafeMutableBufferPointer { cropBuf in
                    for _ in 0..<Int(cropHeight) {
                        let s = Int(srcIdx)
                        for i in 0..<copyLen {
                            cropBuf[dstIdx + i] = srcBuf[s + i]
                        }
                        dstIdx += Int(cropped.width)
                        srcIdx &+= srcW
                    }
                }
            }
            cropWStride = Int32(cropped.width)
        }

        let rowStepBytes = cropWStride &* stepY
        var puIdx = startX &+ startY &* cropWStride
        var outIdx = 0
        let halfStepX = stepX / 2

        var y: Int32 = 0
        if 0 < dstH {
            let dstHI32 = Int32(dstH)
            let dstLen = dst.data.count
            cropped.data.withUnsafeBufferPointer { cropBuf in
                dst.data.withUnsafeMutableBufferPointer { dstBuf in
                    while y < dstHI32 {
                        if 0 < dstW {
                            for _ in 0..<Int(dstW) {
                                dstBuf[outIdx] = cropBuf[Int(puIdx)]
                                puIdx &+= stepX
                                outIdx += 1
                            }
                        }
                        puIdx = puIdx
                            &+ (halfStepX &- (stepX &* dstW))
                            &+ rowStepBytes

                        if 0 < dstW && outIdx + Int(dstW) <= dstLen {
                            for _ in 0..<Int(dstW) {
                                dstBuf[outIdx] = cropBuf[Int(puIdx)]
                                puIdx &+= stepX
                                outIdx += 1
                            }
                        }
                        puIdx = puIdx &+ (rowStepBytes &- ((stepX &* dstW) &+ halfStepX))

                        y += 2
                    }
                }
            }
        }

        return 0
    }
}
