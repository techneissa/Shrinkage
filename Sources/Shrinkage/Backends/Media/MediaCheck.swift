import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Checks, when a file is added, that AVFoundation can really decode it.
/// Opening a file proves little: Ogg holding FLAC opens but yields nothing,
/// and VP9 in MP4 opens but has no decoder. Such a file goes to ffmpeg, or
/// without it is refused with a message instead of failing part way
/// through a run.
enum MediaCheck {
    /// Throws for copy-protected files and for a `track` whose first
    /// sample does not decode. `kind` names the track in the message.
    static func check(_ asset: AVURLAsset, track: AVAssetTrack, kind: String) async throws {
        if try await asset.load(.hasProtectedContent) {
            throw MediaError.copyProtected
        }
        guard try await track.load(.isDecodable) else { throw MediaError.undecodable(kind) }
        let settings: [String: Any] = track.mediaType == .video
            ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            : [AVFormatIDKey: kAudioFormatLinearPCM]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaError.undecodable(kind) }
        reader.add(output)
        // Reading waits on AVFoundation's own threads. On the shared pool
        // a few files added at once would take every thread and never wake.
        let probe = FirstSample(reader: reader, output: output)
        let decodes = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: probe.decodes())
            }
        }
        guard decodes else { throw MediaError.undecodable(kind) }
    }

    /// Hands a reader to one other thread, which alone uses it from then on.
    private final class FirstSample: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderOutput

        init(reader: AVAssetReader, output: AVAssetReaderOutput) {
            self.reader = reader
            self.output = output
        }

        func decodes() -> Bool {
            defer { reader.cancelReading() }
            return reader.startReading() && output.copyNextSampleBuffer() != nil
        }
    }

    /// The candidates AVFoundation can open on this Mac, so an older macOS
    /// refuses a file it cannot read the normal way. A candidate stays when
    /// AVFoundation lists it or a type it conforms to.
    static func readable(_ candidates: [UTType]) -> [UTType] {
        candidates.filter { candidate in listed.contains { candidate.conforms(to: $0) } }
    }

    /// Whether AVFoundation is worth trying on `file` at all. A type it
    /// does not list, such as Matroska, goes straight to ffmpeg.
    static func avFoundationReads(_ file: URL) -> Bool {
        guard let type = BackendRegistry.contentType(of: file) else { return false }
        return !readable([type]).isEmpty
    }

    private static let listed: [UTType] = if #available(macOS 26, *) {
        AVURLAsset.audiovisualContentTypes
    } else {
        AVURLAsset.audiovisualTypes().compactMap { UTType($0.rawValue) }
    }
}
