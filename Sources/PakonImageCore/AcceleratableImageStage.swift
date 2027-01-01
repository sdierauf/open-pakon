import Foundation

/// Mixin protocol for image-processing stages that prefer GPU acceleration above a
/// minimum pixel threshold and fall back seamlessly to a CPU implementation.
package protocol AcceleratableImageStage {
    associatedtype Input
    associatedtype Output = Void
    associatedtype Accelerator

    /// Minimum pixel count (`width * height`) required before dispatching to the GPU.
    static var minGPUPixels: Int { get }
    /// Whether GPU acceleration should be attempted when available.
    var preferGPU: Bool { get }
    /// Pixel count of `input` compared against `minGPUPixels`.
    func pixelCount(for input: Input) -> Int
    /// Optional per-invocation guard evaluated before attempting GPU dispatch.
    func canUseGPU(for input: Input) -> Bool
    /// Attempts GPU execution using `accelerator`; returns `nil` to fall back to `runCPU`.
    func runGPU(_ input: inout Input, using accelerator: Accelerator) -> Output?
    /// CPU fallback execution.
    func runCPU(_ input: inout Input) -> Output
}

extension AcceleratableImageStage {
    package static var minGPUPixels: Int { 16_384 }

    @inline(__always)
    package func canUseGPU(for input: Input) -> Bool { true }

    @inline(__always)
    package func execute(_ input: inout Input, accelerator: () -> Accelerator?) -> Output {
        if preferGPU,
           canUseGPU(for: input),
           pixelCount(for: input) >= Self.minGPUPixels,
           let gpu = accelerator(),
           let result = runGPU(&input, using: gpu) {
            return result
        }
        return runCPU(&input)
    }

    @inline(__always)
    package func execute(_ input: Input, accelerator: () -> Accelerator?) -> Output {
        var mutableInput = input
        return execute(&mutableInput, accelerator: accelerator)
    }
}

extension AcceleratableImageStage where Input == ImageU16 {
    @inline(__always)
    package func pixelCount(for input: ImageU16) -> Int {
        input.rows * input.cols
    }
}

extension AcceleratableImageStage where Input == EbpFPlanes {
    @inline(__always)
    package func pixelCount(for input: EbpFPlanes) -> Int {
        input.w * input.h
    }
}
