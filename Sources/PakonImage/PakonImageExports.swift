// Intentional umbrella facade re-exporting pure imaging sub-modules for convenience.
// `PakonImageVision`, `PakonImageLabDirector`, `PakonImageLive`, and `PakonImageFrontier` are
// intentionally excluded to preserve compile-time isolation and prevent pulling Vision,
// FoundationModels, IOKit, or internal Frontier engines into UI targets.
//
// Access hygiene: `PakonImageMetal`, `PakonImageColour`, `PakonImageClean`, and all internal
// plumbing across `PakonImageCore`/`PakonImageDecode`/`PakonImageOutput` declare `package`
// visibility only — keeping intra-package callers (e.g. `PakonCore`, test targets) compiling
// without leaking low-level Metal buffers, shader uniforms, or DSP stages to external consumers
// of the `PakonImage` library product.
@_exported import PakonImageCore
@_exported import PakonImageMetal
@_exported import PakonImageAutoGrade
@_exported import PakonImageDecode
@_exported import PakonImageOutput
@_exported import PakonImageColour
@_exported import PakonImageClean
