import PakonImageCore
import PakonImageMetal

extension AcceleratableImageStage where Accelerator == MetalEngine {
    @inline(__always)
    func execute(_ input: inout Input) -> Output {
        execute(&input, accelerator: { MetalEngine.shared })
    }

    @inline(__always)
    func execute(_ input: Input) -> Output {
        execute(input, accelerator: { MetalEngine.shared })
    }
}
