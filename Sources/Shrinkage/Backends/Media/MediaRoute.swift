import AVFoundation
import Foundation
import os
import UniformTypeIdentifiers

/// How a file is read: by AVFoundation, which handles everything it can
/// open and decode, or by ffmpeg for the rest.
enum MediaRoute: Sendable, Equatable {
    case avFoundation
    case ffmpeg(MediaProbe)
}

extension MediaRoute {
    /// Decides once per file, remembered by path and modification date so
    /// the summary, estimates and the run do not each probe it again.
    ///
    /// AVFoundation gets the file first when it lists the type and its
    /// track decodes. Otherwise ffmpeg reads it when installed. Without
    /// ffmpeg, a file of one of `ffmpegTypes`, or of a type AVFoundation
    /// does not list, is refused as needing it, and an undecodable track
    /// keeps its refusal with a hint to install ffmpeg. Copy-protected
    /// files are refused either way.
    static func decide(
        _ file: URL,
        kind: String,
        ffmpegTypes: [UTType],
        locate: @escaping FFmpegLocator,
        checkAVFoundation: @escaping @Sendable (AVURLAsset) async throws -> Void
    ) async throws -> MediaRoute {
        try await RouteCache.shared.route(for: file, kind: kind) {
            var avError: (any Error)?
            if MediaCheck.avFoundationReads(file) {
                do {
                    try await checkAVFoundation(AVURLAsset(url: file))
                    return .avFoundation
                } catch MediaError.copyProtected {
                    throw MediaError.copyProtected
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    avError = error
                }
            }
            guard let ffmpeg = locate() else {
                let type = BackendRegistry.contentType(of: file)
                if let type, ffmpegTypes.contains(where: type.conforms(to:)) { throw FFmpegError.notInstalled }
                switch avError {
                case nil: throw FFmpegError.notInstalled
                case MediaError.undecodable(let kind)?: throw MediaError.needsFFmpeg(kind)
                case let error?: throw error
                }
            }
            let probe = try await ffmpeg.probe(file)
            let hasTrack = kind == "video" ? probe.video != nil : probe.audio != nil
            guard hasTrack else { throw MediaError.noTrack(kind) }
            return .ffmpeg(probe)
        }
    }

    /// The tools for a file routed to ffmpeg, which may have been removed
    /// since the file was added.
    static func tools(_ locate: FFmpegLocator) throws -> FFmpeg {
        guard let ffmpeg = locate() else { throw FFmpegError.notInstalled }
        return ffmpeg
    }
}

/// Routes decided so far. Only successes are kept: a refusal is decided
/// again, since installing ffmpeg can change it.
private final class RouteCache: Sendable {
    static let shared = RouteCache()

    private struct Key: Hashable {
        let path: String
        let kind: String
        let modified: Date?
        let size: Int?
    }

    private let entries = OSAllocatedUnfairLock<[Key: Task<MediaRoute, any Error>]>(initialState: [:])

    func route(
        for file: URL,
        kind: String,
        decide: @escaping @Sendable () async throws -> MediaRoute
    ) async throws -> MediaRoute {
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let key = Key(path: file.standardizedFileURL.path, kind: kind, modified: values?.contentModificationDate, size: values?.fileSize)
        let task = entries.withLock { entries in
            if let task = entries[key] { return task }
            // A long session adds thousands of files; the oldest decisions
            // are cheap to make again.
            if entries.count >= 1000 { entries.removeAll() }
            let task = Task { try await decide() }
            entries[key] = task
            return task
        }
        do {
            return try await task.value
        } catch {
            entries.withLock { entries in
                if entries[key] == task { entries[key] = nil }
            }
            throw error
        }
    }
}
