import Foundation
import ImageIO
import os
import SwiftUI
import UniformTypeIdentifiers

/// Re-encodes bitmaps with an optional resize: single-frame PNG through
/// `PNGEncoder`, everything else through ImageIO.
struct ImageBackend: ShrinkageBackend {
    static let id = "image"
    static let displayName = "Image"
    static let symbol = "photo"
    static let contentTypes: [UTType] = [
        .jpeg, .png, .heic, .heif, ImageFormat.avifType, .tiff, .bmp, .gif, .webP, .rawImage,
    ] + ["public.jpeg-2000", "public.jpeg-xl", "com.adobe.photoshop-image", "com.truevision.tga-image"]
        .compactMap { UTType($0) }
    static let defaultSettings = ImageSettings()

    static func isAvailable() -> Availability { .available }

    static func estimateKey(_ settings: ImageSettings) -> String {
        "\(settings.quality)-\(settings.maxDimension)-\(settings.format.rawValue)-\(settings.keepMetadata)-\(settings.targetSize)"
    }

    @MainActor static func settingsView(_ settings: Binding<ImageSettings>) -> ImageSettingsView {
        ImageSettingsView(settings: settings)
    }

    func summary(of file: URL) async throws -> String {
        let size = try await Self.detached { _ in
            try Self.pixelSize(of: file)
        }
        return "\(size.width) × \(size.height)"
    }

    func outputFileName(for file: URL, settings: ImageSettings) -> String {
        let source = BackendRegistry.contentType(of: file) ?? .jpeg
        let target = Self.outputType(for: file, settings: settings)
        guard !source.conforms(to: target), let ext = target.preferredFilenameExtension else {
            return file.lastPathComponent
        }
        return file.deletingPathExtension().lastPathComponent + "." + ext
    }

    /// Without Keep metadata the stand-in copy loses its EXIF, GPS, IPTC and
    /// XMP too. ImageIO rewrites only the metadata, so the pixels are the
    /// original's bit for bit. A format it cannot copy that way throws, and
    /// the larger re-encoded result stays.
    ///
    /// The orientation stays: it is not private, and a portrait phone JPEG
    /// without it lies on its side.
    static func copyOriginal(_ file: URL, to destination: URL, settings: ImageSettings) throws {
        guard !settings.keepMetadata else {
            return try FileManager.default.copyItem(at: file, to: destination)
        }
        guard
            let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let type = CGImageSourceGetType(source),
            let target = CGImageDestinationCreateWithURL(destination as CFURL, type, CGImageSourceGetCount(source), nil)
        else { throw ImageBackendError.encodingFailed }
        let options: [CFString: Any] = [
            kCGImageDestinationMetadata: orientationOnlyMetadata(of: source),
            kCGImageDestinationMergeMetadata: false,
            kCGImageMetadataShouldExcludeGPS: true,
            kCGImageMetadataShouldExcludeXMP: true,
        ]
        guard CGImageDestinationCopyImageSource(target, source, options as CFDictionary, nil) else {
            try? FileManager.default.removeItem(at: destination)
            throw ImageBackendError.encodingFailed
        }
    }

    /// Metadata holding nothing but the orientation of the first image, or
    /// nothing when it is upright.
    private static func orientationOnlyMetadata(of source: CGImageSource) -> CGMutableImageMetadata {
        let metadata = CGImageMetadataCreateMutable()
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if let orientation = properties?[kCGImagePropertyOrientation] as? Int, orientation != 1 {
            CGImageMetadataSetValueWithPath(metadata, nil, "tiff:Orientation" as CFString, orientation as CFNumber)
        }
        return metadata
    }

    /// Runs the same encode as `compact`, target size search included, so
    /// the estimate is the exact result. Keeps the encoded bytes in a
    /// bounded cache keyed by file identity and settings so `compact` can
    /// write them directly instead of encoding a second time.
    func estimate(_ file: URL, settings: ImageSettings) async throws -> Int64 {
        try await Self.detached { isCancelled in
            if isCancelled() { throw CancellationError() }
            let key = EstimateCache.key(for: file, settings: settings)
            if let key, let cached = EstimateCache.shared.lookup(key) {
                return Int64(cached.count)
            }
            let type = Self.outputType(for: file, settings: settings)
            let data = try ImageEncoder(file: file, type: type, settings: settings, isCancelled: isCancelled).encode { _ in }
            // Re-stat after encoding so a file modified mid-encode is never cached under its old key.
            if let key, key == EstimateCache.key(for: file, settings: settings) {
                EstimateCache.shared.store(data, for: key)
            }
            return Int64(data.count)
        }
    }

    func compact(
        _ file: URL,
        to destination: URL,
        settings: ImageSettings,
        progress: @escaping ProgressHandler
    ) async throws {
        try await Self.detached { isCancelled in
            if isCancelled() { throw CancellationError() }
            if let key = EstimateCache.key(for: file, settings: settings),
               let cached = EstimateCache.shared.lookup(key) {
                try cached.write(to: destination)
                EstimateCache.shared.remove(key)
                progress(1)
                return
            }
            let type = Self.outputType(for: file, settings: settings)
            try ImageEncoder(file: file, type: type, settings: settings, isCancelled: isCancelled)
                .encode(progress: progress)
                .write(to: destination)
        }
    }

    /// Writes `file` re-encoded as `type`. Also used by the document backend on embedded media.
    static func transcode(_ file: URL, to destination: URL, type: UTType, settings: ImageSettings) throws {
        try ImageEncoder(file: file, type: type, settings: settings).encode { _ in }.write(to: destination)
    }

    /// Runs long synchronous work on GCD rather than Swift's cooperative pool,
    /// so heavy image encodes never starve unrelated async tasks or timers.
    private static func detached<T: Sendable>(
        _ work: @escaping @Sendable (@escaping @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let isCancelled: @Sendable () -> Bool = { cancelled.withLock { $0 } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    if isCancelled() {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    do {
                        continuation.resume(returning: try work(isCancelled))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// Formats whose extra frames or pages survive a re-encode into the same
    /// format: animated GIF and PNG, and multi-page TIFF.
    private static let multiFrameTypes: [UTType] = [.gif, .png, .tiff]

    /// How many frames of `source` the result keeps. Every frame when the
    /// source and target are the same multi-frame format, otherwise the first.
    static func frameCount(of source: CGImageSource, writingAs target: UTType) -> Int {
        let count = CGImageSourceGetCount(source)
        guard count > 1,
              let identifier = CGImageSourceGetType(source) as String?,
              let sourceType = UTType(identifier)
        else { return 1 }
        let sameFormat = multiFrameTypes.contains { sourceType.conforms(to: $0) && target.conforms(to: $0) }
        return sameFormat ? count : 1
    }

    /// The type `compact` writes. A "Same" source ImageIO cannot write
    /// becomes PNG when it has transparency, so the result keeps it.
    static func outputType(for file: URL, settings: ImageSettings) -> UTType {
        settings.format.outputType(for: BackendRegistry.contentType(of: file) ?? .jpeg, hasAlpha: hasAlpha(file))
    }

    private static func hasAlpha(_ file: URL) -> Bool {
        guard
            let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return false }
        return properties[kCGImagePropertyHasAlpha] as? Bool ?? false
    }

    static func pixelSize(of file: URL) throws -> (width: Int, height: Int) {
        guard
            let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw ImageBackendError.unreadable }
        return (width, height)
    }
}

/// Memory-bounded LRU cache holding encoded bytes from recent `ImageBackend`
/// estimates so `compact` does not repeat the same encode. Keys include file
/// path, device, inode, size, nanosecond modification/change times and every
/// field of `ImageSettings`, so any file edit or setting change misses.
private final class EstimateCache: Sendable {
    static let shared = EstimateCache()

    static let maxBytes = 64 * 1024 * 1024
    static let maxEntryBytes = 32 * 1024 * 1024
    static let maxEntries = 128

    struct Key: Hashable, Sendable {
        let path: String
        let device: Int32
        let inode: UInt64
        let size: Int64
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
        let settings: ImageSettings
    }

    private struct State {
        struct Entry {
            var data: Data
            var stamp: UInt64
        }
        var entries: [Key: Entry] = [:]
        var totalBytes = 0
        var clock: UInt64 = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    static func key(for file: URL, settings: ImageSettings) -> Key? {
        let standardized = file.standardizedFileURL.path
        var info = stat()
        guard stat(standardized, &info) == 0 else { return nil }
        return Key(
            path: standardized,
            device: info.st_dev,
            inode: info.st_ino,
            size: info.st_size,
            mtimeSec: info.st_mtimespec.tv_sec,
            mtimeNsec: info.st_mtimespec.tv_nsec,
            ctimeSec: info.st_ctimespec.tv_sec,
            ctimeNsec: info.st_ctimespec.tv_nsec,
            settings: settings
        )
    }

    func lookup(_ key: Key) -> Data? {
        state.withLock { state in
            guard var entry = state.entries[key] else { return nil }
            state.clock &+= 1
            entry.stamp = state.clock
            state.entries[key] = entry
            return entry.data
        }
    }

    func store(_ data: Data, for key: Key) {
        let bytes = data.count
        guard bytes <= Self.maxEntryBytes else { return }
        state.withLock { state in
            if let existing = state.entries.removeValue(forKey: key) {
                state.totalBytes -= existing.data.count
            }
            while state.totalBytes + bytes > Self.maxBytes || state.entries.count >= Self.maxEntries {
                guard let oldest = state.entries.min(by: { $0.value.stamp < $1.value.stamp })?.key else { break }
                if let removed = state.entries.removeValue(forKey: oldest) {
                    state.totalBytes -= removed.data.count
                }
            }
            state.clock &+= 1
            state.entries[key] = State.Entry(data: data, stamp: state.clock)
            state.totalBytes += bytes
        }
    }

    func remove(_ key: Key) {
        state.withLock { state in
            if let removed = state.entries.removeValue(forKey: key) {
                state.totalBytes -= removed.data.count
            }
        }
    }
}
