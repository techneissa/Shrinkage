import Foundation

/// Writes the result of one file. Originals are never touched.
extension ShrinkageModel {
    /// Writes one result and returns where it went and its size.
    ///
    /// The backend writes to a hidden file beside the destination, which
    /// takes the destination's place only once it is complete. A failed or
    /// stopped run therefore never leaves a half-written file behind, and
    /// never destroys the result of an earlier run.
    func shrink(_ job: CompactJob, output: OutputSettings) async throws -> (url: URL, size: Int64) {
        guard let backend = registry.backend(id: job.backendID) else {
            throw CompactError.noBackend
        }
        let settings = settings(for: job)
        let fileName = backend.outputFileName(job.url, settings)
        let wanted = output.destination(for: job.url, named: fileName)
        var destination = wanted.uniquified(avoiding: claimed)
        // A locked file in the way is the user's to keep, so the result
        // takes the next free name instead. Without a subfolder of its own
        // any file in the way may be the user's, even one named like an
        // earlier result, so none is replaced.
        while Self.isLocked(destination)
            || (output.writesWithoutSubfolder && FileManager.default.fileExists(atPath: destination.path)) {
            claimed.insert(destination.collisionKey)
            destination = wanted.uniquified(avoiding: claimed)
        }
        guard destination.collisionKey != job.url.collisionKey else {
            throw CompactError.wouldOverwriteOriginal
        }
        claimed.insert(destination.collisionKey)

        let fileManager = FileManager.default
        let folder = destination.deletingLastPathComponent()
        // Named for the user: the chosen location, or the original's folder.
        let shownFolder = (output.rootFolder ?? job.url.deletingLastPathComponent()).lastPathComponent
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch let error as CocoaError where [.fileWriteNoPermission, .fileWriteVolumeReadOnly].contains(error.code) {
            throw CompactError.outputNotWritable(shownFolder)
        }
        guard fileManager.isWritableFile(atPath: folder.path) else {
            throw CompactError.outputNotWritable(shownFolder)
        }
        if sweptFolders.insert(folder).inserted {
            Leftovers.sweepStaging(in: folder)
        }
        // The staging name keeps the extension, since `zip` adds ".zip" to a
        // name without one.
        let ext = destination.pathExtension.isEmpty ? "tmp" : destination.pathExtension
        let staging = folder.appending(path: "\(Leftovers.stagingPrefix)\(UUID().uuidString).\(ext)")
        defer { try? fileManager.removeItem(at: staging) }

        let id = job.id
        try await backend.compact(job.url, staging, settings) { [weak self] value in
            Task { @MainActor in self?.report(value, for: id) }
        }
        var size = try staging.fileSize()
        // A result that grew is no result. When the format did not change,
        // the original is copied instead so the output is never larger than
        // what went in. A converted file keeps the larger result, since the
        // new format was the point.
        if size >= job.originalSize, fileName == job.url.lastPathComponent {
            let original = folder.appending(path: "\(Leftovers.stagingPrefix)\(UUID().uuidString).\(ext)")
            defer { try? fileManager.removeItem(at: original) }
            let copiedOriginal = (try? backend.copyOriginal(job.url, original, settings)) != nil
            // A copy of a locked original is locked too, and a locked file
            // can be neither moved into place, cleaned up, nor replaced later.
            if copiedOriginal, Self.isLocked(original) {
                try fileManager.setAttributes([.immutable: false], ofItemAtPath: original.path)
            }
            if copiedOriginal, let copied = try? original.fileSize(), copied <= size {
                try fileManager.removeItem(at: staging)
                try fileManager.moveItem(at: original, to: staging)
                size = copied
            }
        }

        // A document package such as a Keynote file is a folder on disk, so
        // an earlier result of that kind is replaced like any file. Any other
        // folder in the way is left alone.
        var isFolder: ObjCBool = false
        if fileManager.fileExists(atPath: destination.path, isDirectory: &isFolder) {
            var stagingIsFolder: ObjCBool = false
            fileManager.fileExists(atPath: staging.path, isDirectory: &stagingIsFolder)
            guard !isFolder.boolValue || stagingIsFolder.boolValue else { throw CompactError.destinationIsFolder }
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: staging, to: destination)
        if settings.keepsMetadata(for: job.backendID) {
            Self.copyFileDates(from: job.url, to: destination)
        }
        return (destination, size)
    }

    /// Gives a result the original's created and modified dates, so it
    /// sorts beside the original. Only a label: a failure leaves the
    /// result dated now.
    private static func copyFileDates(from original: URL, to result: URL) {
        let fileManager = FileManager.default
        guard let attributes = try? fileManager.attributesOfItem(atPath: original.path) else { return }
        var dates: [FileAttributeKey: Any] = [:]
        dates[.creationDate] = attributes[.creationDate]
        dates[.modificationDate] = attributes[.modificationDate]
        try? fileManager.setAttributes(dates, ofItemAtPath: result.path)
    }

    /// Locked in Finder's Get Info.
    private static func isLocked(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.immutable] as? Bool) == true
    }
}
