import Foundation

package enum FrontierError: Error, LocalizedError, Equatable, Sendable {
    case invalidDimensions(String)
    case invalidData(String)
    case assetLoadFailed(String)
    case missingInput(String)
    case runtimeError(String)

    package var errorDescription: String? {
        switch self {
        case .invalidDimensions(let msg): return "Frontier invalid dimensions: \(msg)"
        case .invalidData(let msg): return "Frontier invalid data: \(msg)"
        case .assetLoadFailed(let msg): return "Frontier asset error: \(msg)"
        case .missingInput(let msg): return "Frontier missing input: \(msg)"
        case .runtimeError(let msg): return "Frontier error: \(msg)"
        }
    }
}
