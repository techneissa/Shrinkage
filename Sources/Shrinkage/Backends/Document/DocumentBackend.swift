import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Office, OpenDocument, EPUB and iWork files are zip archives, and iWork
/// files can also be package folders. The embedded images are re-encoded in
/// place, keeping their names so the document's references hold.
struct DocumentBackend: ShrinkageBackend {
    static let id = "document"
    static let displayName = "Document"
    static let symbol = "doc.text"
    static let contentTypes: [UTType] = [
        "org.openxmlformats.wordprocessingml.document",
        "org.openxmlformats.presentationml.presentation",
        "org.openxmlformats.spreadsheetml.sheet",
        "org.oasis-open.opendocument.text",
        "org.oasis-open.opendocument.spreadsheet",
        "org.oasis-open.opendocument.presentation",
        "org.oasis-open.opendocument.graphics",
        "org.idpf.epub-container",
        // iWork saves either a single file or a package folder.
        "com.apple.iwork.keynote.sffkey",
        "com.apple.iwork.keynote.key",
        "com.apple.keynote.key",
        "com.apple.iwork.pages.sffpages",
        "com.apple.iwork.pages.pages",
        "com.apple.iwork.numbers.sffnumbers",
        "com.apple.iwork.numbers.numbers",
    ].compactMap { UTType($0) }
    static let defaultSettings = DocumentSettings()

    /// Single-file iWork documents keep every entry uncompressed, as iWork writes them.
    private static let storedTypes: [UTType] = [
        "com.apple.iwork.keynote.sffkey",
        "com.apple.iwork.pages.sffpages",
        "com.apple.iwork.numbers.sffnumbers",
    ].compactMap { UTType($0) }

    static func isAvailable() -> Availability { .available }

    static func estimateKey(_ settings: DocumentSettings) -> String {
        "\(settings.quality)-\(settings.maxDimension)-\(settings.targetSize)"
    }

    @MainActor static func settingsView(_ settings: Binding<DocumentSettings>) -> DocumentSettingsView {
        DocumentSettingsView(settings: settings)
    }

    /// Also refuses documents with a password, a signature or DRM.
    func summary(of file: URL) async throws -> String {
        let count = try await DocumentProtection.check(file).filter(Self.isMedia).count
        return count == 0 ? "No images" : "\(count) image\(count == 1 ? "" : "s")"
    }

    /// Documents are small enough to rebuild for real, so the estimate is exact.
    func estimate(_ file: URL, settings: DocumentSettings) async throws -> Int64 {
        let scratch = try URL.scratchDirectory(named: Self.id)
        let sample = scratch.appending(path: "estimate-\(UUID().uuidString).\(Self.archiveExtension(of: file))")
        defer { try? FileManager.default.removeItem(at: sample) }
        try await compact(file, to: sample, settings: settings)
        return try sample.fileSize()
    }

    /// With a target size each of `settings.attempts` is tried in turn until
    /// the rebuilt document fits. The last try stands even when it does not.
    func compact(
        _ file: URL,
        to destination: URL,
        settings: DocumentSettings,
        progress: @escaping ProgressHandler
    ) async throws {
        try await DocumentProtection.check(file)
        let fileManager = FileManager.default
        let work = try URL.scratchDirectory(named: Self.id)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }
        let source = work.appending(path: "source", directoryHint: .isDirectory)
        try await Self.unpack(file, into: source)

        let isFolder = Self.isFolder(file)
        let attempts = settings.attempts
        let steps = AttemptProgress(count: attempts.count, report: progress)
        for (index, attempt) in attempts.enumerated() {
            let isLast = index == attempts.count - 1
            // Each try starts from the original images, so all but the last
            // work on a copy.
            let tree = isLast ? source : work.appending(path: "try-\(index)", directoryHint: .isDirectory)
            if !isLast {
                try fileManager.copyItem(at: source, to: tree)
            }
            try Self.shrinkImages(in: tree, settings: attempt, progress: steps.handler(for: index))

            let result = isFolder ? tree : work.appending(path: "result-\(index).\(Self.archiveExtension(of: file))")
            if !isFolder {
                try await Self.pack(tree, into: result, storesAll: Self.storesAll(file))
            }
            if try isLast || result.fileSize() <= settings.targetSize {
                try? fileManager.removeItem(at: destination)
                try fileManager.moveItem(at: result, to: destination)
                break
            }
            try? fileManager.removeItem(at: tree)
            try? fileManager.removeItem(at: result)
        }
        progress(1)
    }

    // MARK: - Archive handling

    static func isFolder(_ file: URL) -> Bool {
        (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private static func storesAll(_ file: URL) -> Bool {
        guard let type = BackendRegistry.contentType(of: file) else { return false }
        return storedTypes.contains { type.conforms(to: $0) }
    }

    /// `zip` adds ".zip" to an archive name without an extension.
    private static func archiveExtension(of file: URL) -> String {
        file.pathExtension.isEmpty ? "zip" : file.pathExtension
    }

    /// Unpacks an archive, or copies a package folder, into `folder`.
    private static func unpack(_ file: URL, into folder: URL) async throws {
        if isFolder(file) {
            try FileManager.default.copyItem(at: file, to: folder)
            return
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/ditto"))
                .run(arguments: ["-x", "-k", file.path, folder.path])
        } catch is SubprocessError {
            throw DocumentError.unreadable
        }
    }

    /// Zips `tree` into `archive`. ODF and EPUB readers look for the type in
    /// a `mimetype` entry that comes first and is not compressed.
    private static func pack(_ tree: URL, into archive: URL, storesAll: Bool) async throws {
        let zip = Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/zip"))
        // `-nw` keeps `[` and `]` in names from reading as wildcards.
        var rest = ["-q", "-r", "-X", "-D", "-nw"] + (storesAll ? ["-0"] : []) + [archive.path, "."]
        if FileManager.default.fileExists(atPath: tree.appending(path: "mimetype").path) {
            try await zip.run(arguments: ["-q", "-X", "-0", "-nw", archive.path, "mimetype"], currentDirectory: tree)
            rest += ["-x", "mimetype"]
        }
        try await zip.run(arguments: rest, currentDirectory: tree)
    }

    // MARK: - Images

    /// Every JPEG, PNG and TIFF anywhere in the unpacked document.
    static func mediaFiles(in root: URL) -> [URL] {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        var media: [URL] = []
        while let file = files?.nextObject() as? URL {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            if isMedia(file.lastPathComponent) { media.append(file) }
        }
        return media.sorted { $0.path < $1.path }
    }

    /// JPEG, PNG or TIFF by extension. Skips the resource fork copies that
    /// zips made on a Mac carry beside each file; unpacking turns those back
    /// into file attributes.
    private static func isMedia(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard !path.hasPrefix("__MACOSX/"), !name.hasPrefix("._"),
              let type = UTType(filenameExtension: (name as NSString).pathExtension)
        else { return false }
        return type.conforms(to: .jpeg) || type.conforms(to: .png) || type.conforms(to: .tiff)
    }

    private static func shrinkImages(in tree: URL, settings: DocumentSettings, progress: ProgressHandler) throws {
        let media = mediaFiles(in: tree)
        for (index, file) in media.enumerated() {
            try Task.checkCancellation()
            try shrinkInPlace(file, settings: settings)
            progress(Double(index + 1) / Double(media.count))
        }
    }

    /// Re-encodes the image beside itself and keeps whichever is smaller.
    private static func shrinkInPlace(_ media: URL, settings: DocumentSettings) throws {
        guard let type = UTType(filenameExtension: media.pathExtension) else { return }
        let original = try media.fileSize()
        let candidate = media.deletingLastPathComponent().appending(path: ".shrink-\(media.lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: candidate) }
        let imageSettings = settings.imageSettings(for: type)
        do {
            try ImageBackend.transcode(media, to: candidate, type: imageSettings.format.outputType(for: type), settings: imageSettings)
        } catch {
            return
        }
        guard try candidate.fileSize() < original else { return }
        _ = try FileManager.default.replaceItemAt(media, withItemAt: candidate)
    }
}
