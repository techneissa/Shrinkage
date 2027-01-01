import Foundation

enum ImageBackendError: LocalizedError, Sendable {
    case unreadable
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .unreadable: "The image could not be read."
        case .encodingFailed: "The image could not be encoded."
        }
    }
}
