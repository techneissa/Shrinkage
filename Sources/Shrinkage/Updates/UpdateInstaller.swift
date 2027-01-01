import AppKit
import Foundation

enum UpdateInstallError: LocalizedError, Sendable {
    case archiveMissingApp
    case notWritable(String)

    var errorDescription: String? {
        switch self {
        case .archiveMissingApp:
            "The downloaded archive does not contain Shrinkage.app."
        case .notWritable(let path):
            "Shrinkage cannot replace itself at \(path). Download the update from the release page instead."
        }
    }
}

/// Downloads a release archive and swaps it in for the running bundle.
///
/// The old bundle goes to the Trash rather than being deleted, and any
/// quarantine attribute is cleared after signature verification succeeds.
enum UpdateInstaller {
    /// Fetches the archive with a download task, which writes to disk in
    /// large chunks, and reports the bytes received so far. Cancelling the
    /// Swift task cancels the download.
    static func download(
        _ asset: GitHubRelease.Asset,
        configuration: URLSessionConfiguration = .default,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        // The name comes from the network; only its last component is used.
        let name = URL(fileURLWithPath: asset.name).lastPathComponent
        let target = try URL.scratchDirectory(named: "updates").appending(path: name)
        let receiver = DownloadReceiver(target: target, onProgress: onProgress)
        let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
        let task = session.downloadTask(with: asset.browserDownloadURL)
        // The session holds its delegate until it is invalidated; this lets
        // the one task finish first.
        session.finishTasksAndInvalidate()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    receiver.start(task, continuation: continuation)
                }
            } onCancel: {
                task.cancel()
            }
        } catch {
            // A partial archive is useless; it is not left in the scratch folder.
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        return target
    }

    /// `verify` sees the unpacked app before anything else happens and
    /// throws to refuse it. `retire` moves the current bundle out of the way;
    /// the default sends it to the Trash.
    static func install(
        archive: URL,
        replacing bundle: URL,
        verify: @Sendable (URL) throws -> Void,
        retire: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) async throws {
        let fileManager = FileManager.default
        let parent = bundle.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: parent.path) else {
            throw UpdateInstallError.notWritable(parent.path)
        }

        let staging = try URL.scratchDirectory(named: "updates")
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/ditto"))
            .run(arguments: ["-x", "-k", archive.path, staging.path])

        let contents = try fileManager.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
        guard let newApp = contents.first(where: { $0.lastPathComponent == bundle.lastPathComponent })
                ?? contents.first(where: { $0.pathExtension == "app" }) else {
            throw UpdateInstallError.archiveMissingApp
        }
        do {
            try verify(newApp)
        } catch {
            // A refused archive is not kept for a second try.
            try? fileManager.removeItem(at: archive)
            throw error
        }

        try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/xattr"))
            .run(arguments: ["-dr", "com.apple.quarantine", newApp.path])

        // The new bundle is moved beside the old one before the old one is
        // retired. The move out of the scratch folder may cross volumes and
        // can fail; the final rename within one folder does not, so no
        // failure leaves the user without an app.
        let incoming = parent.appending(path: ".\(bundle.lastPathComponent)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.moveItem(at: newApp, to: incoming)
        do {
            try retire(bundle)
        } catch {
            try? fileManager.removeItem(at: incoming)
            throw error
        }
        try fileManager.moveItem(at: incoming, to: bundle)
        try? fileManager.removeItem(at: archive)

        // Point PlugInKit at the updated bundle so Finder's Quick Action does
        // not keep referencing the trashed copy.
        let quickAction = bundle.appending(path: "Contents/PlugIns/ShrinkageQuickAction.appex")
        if fileManager.fileExists(atPath: quickAction.path) {
            _ = try? await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/pluginkit"))
                .run(arguments: ["-a", quickAction.path])
        }
    }

    @MainActor
    static func relaunch(_ bundle: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", bundle.path]
        try? process.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApp.terminate(nil)
        }
    }
}

/// Receives one download task's callbacks on the session's serial queue and
/// hands the result to the waiting Swift task.
private final class DownloadReceiver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let target: URL
    private let onProgress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?
    /// Set when the finished file cannot be kept.
    private var failure: (any Error)?

    init(target: URL, onProgress: @escaping @Sendable (Int64) -> Void) {
        self.target = target
        self.onProgress = onProgress
    }

    func start(_ task: URLSessionDownloadTask, continuation: CheckedContinuation<Void, any Error>) {
        lock.withLock { self.continuation = continuation }
        task.resume()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten)
    }

    /// The temporary file is deleted when this returns, so it is moved now.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.withLock { failure = UpdateFeedError.badResponse(http.statusCode) }
            return
        }
        do {
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: location, to: target)
            onProgress(downloadTask.countOfBytesReceived)
        } catch {
            lock.withLock { failure = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, failure) = lock.withLock {
            defer { self.continuation = nil }
            return (self.continuation, self.failure)
        }
        if let error = error ?? failure {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
    }
}
