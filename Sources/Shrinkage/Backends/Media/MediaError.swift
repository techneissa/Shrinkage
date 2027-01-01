import Foundation

enum MediaError: LocalizedError, Sendable, Equatable {
    case noTrack(String)
    case copyProtected
    case undecodable(String)
    /// Undecodable by macOS, and ffmpeg, which could convert it, is missing.
    case needsFFmpeg(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noTrack(let kind): "The file has no \(kind) track."
        case .copyProtected: "Is copy protected, so it can't be read."
        case .undecodable(let kind): "Uses a kind of \(kind) that macOS can't decode."
        case .needsFFmpeg(let kind):
            "Uses a kind of \(kind) that macOS can't decode. Install ffmpeg to convert it: brew install ffmpeg"
        case .failed(let message): message
        }
    }
}
