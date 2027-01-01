import Foundation
import os

enum SubprocessError: LocalizedError, Sendable {
    case failed(tool: String, code: Int32, message: String)
    /// Ended by a signal, such as a crash, rather than by exiting.
    case crashed(tool: String, signal: Int32)

    var errorDescription: String? {
        switch self {
        case .failed(let tool, let code, let message):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "\(tool) exited with code \(code)." : detail
        case .crashed(let tool, let signal):
            return "\(tool) stopped unexpectedly (signal \(signal)). Try again."
        }
    }
}

/// Runs a command-line tool off the main actor. Cancelling the calling task
/// terminates the child process instead of letting it finish in the background.
struct Subprocess: Sendable {
    let executableURL: URL

    /// One run of the tool. The lock makes starting and cancelling exclusive,
    /// so a cancel that lands before launch stops the process from starting
    /// at all rather than missing it.
    private final class Box: @unchecked Sendable {
        let process = Process()
        private let lock = NSLock()
        private var cancelled = false

        /// Launches the process unless the run was cancelled first.
        func start() throws -> Bool {
            try lock.withLock {
                guard !cancelled else { return false }
                try process.run()
                Running.shared.insert(self)
                return true
            }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                if process.isRunning { process.terminate() }
            }
        }

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }
    }

    /// Every process still running, so quitting the app can stop them.
    /// Without this a Ghostscript run outlives the app and keeps writing.
    private final class Running: @unchecked Sendable {
        static let shared = Running()
        private let lock = NSLock()
        private var boxes: [ObjectIdentifier: Box] = [:]

        func insert(_ box: Box) {
            lock.withLock { boxes[ObjectIdentifier(box)] = box }
        }

        func remove(_ box: Box) {
            _ = lock.withLock { boxes.removeValue(forKey: ObjectIdentifier(box)) }
        }

        func cancelAll() {
            let all = lock.withLock { Array(boxes.values) }
            all.forEach { $0.cancel() }
        }
    }

    /// Terminates every child process. Called when the app quits.
    static func terminateAll() {
        Running.shared.cancelAll()
    }

    private struct LocateKey: Hashable {
        let name: String
        let extraCandidates: [String]
    }

    private struct LocateEntry {
        let url: URL?
        let expires: ContinuousClock.Instant
    }

    /// Short-lived cache for `locate` so repeated UI redraws (such as row
    /// settings lines checking for ffmpeg) do not hit the disk every time,
    /// while newly installed or removed tools are still picked up promptly.
    private static let locateCache = OSAllocatedUnfairLock<[LocateKey: LocateEntry]>(initialState: [:])
    private static let locateTTL: Duration = .seconds(5)

    static func locate(_ name: String, extraCandidates: [String] = []) -> Subprocess? {
        let key = LocateKey(name: name, extraCandidates: extraCandidates)
        let now = ContinuousClock.now
        if let cached = locateCache.withLock({ cache -> URL?? in
            guard let entry = cache[key], now < entry.expires else { return nil }
            return .some(entry.url)
        }) {
            return cached.map(Subprocess.init(executableURL:))
        }

        let fileManager = FileManager.default
        var candidates = extraCandidates + [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/opt/local/bin/\(name)",
            "/usr/bin/\(name)",
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map { "\($0)/\(name)" })
        }
        let found = candidates.first { fileManager.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        locateCache.withLock { cache in
            if cache.count >= 64 { cache.removeAll() }
            cache[key] = LocateEntry(url: found, expires: now + locateTTL)
        }
        return found.map(Subprocess.init(executableURL:))
    }

    /// `onLine` receives each line of output while the tool runs, for
    /// progress. The whole output is still kept for the error message.
    ///
    /// Reading and waiting run on a dispatch source and the process's
    /// termination handler, so a running tool never holds a thread of Swift's
    /// cooperative pool.
    func run(
        arguments: [String],
        currentDirectory: URL? = nil,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws {
        let box = Box()
        box.process.executableURL = executableURL
        box.process.arguments = arguments
        // Tools start in the temporary folder unless told otherwise, never in
        // the app's own working directory: under Xcode that is the project,
        // often in Documents, where touching it asks for folder access.
        box.process.currentDirectoryURL = currentDirectory ?? FileManager.default.temporaryDirectory
        let tool = executableURL.lastPathComponent

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let pipe = Pipe()
                let readHandle = pipe.fileHandleForReading
                box.process.standardOutput = pipe
                box.process.standardError = pipe

                let runner = RunState(
                    box: box,
                    tool: tool,
                    readHandle: readHandle,
                    onLine: onLine,
                    continuation: continuation
                )
                runner.begin()
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// Drives one running process on its own serial queue, resuming the
    /// continuation once both the pipe has reached EOF and the process has
    /// exited (or immediately on exit after cancellation).
    private final class RunState: @unchecked Sendable {
        private let box: Box
        private let tool: String
        private let readHandle: FileHandle
        private let onLine: (@Sendable (String) -> Void)?
        private let queue = DispatchQueue(label: "shrinkage.subprocess", qos: .userInitiated)
        private var continuation: CheckedContinuation<Void, any Error>?
        private var source: (any DispatchSourceRead)?
        private var data = Data()
        private var lines = LineSplitter()
        private var eof = false
        private var exited = false

        init(
            box: Box,
            tool: String,
            readHandle: FileHandle,
            onLine: (@Sendable (String) -> Void)?,
            continuation: CheckedContinuation<Void, any Error>
        ) {
            self.box = box
            self.tool = tool
            self.readHandle = readHandle
            self.onLine = onLine
            self.continuation = continuation
        }

        func begin() {
            queue.async { self.start() }
        }

        private func start() {
            box.process.terminationHandler = { _ in
                self.queue.async { self.handleExit() }
            }
            do {
                guard try box.start() else {
                    box.process.terminationHandler = nil
                    try? readHandle.close()
                    resume(.failure(CancellationError()))
                    return
                }
            } catch {
                box.process.terminationHandler = nil
                try? readHandle.close()
                resume(.failure(error))
                return
            }

            let fd = readHandle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

            let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            readSource.setEventHandler { self.handleRead() }
            readSource.setCancelHandler { [readHandle] in try? readHandle.close() }
            source = readSource
            readSource.resume()
        }

        private func handleRead() {
            let fd = readHandle.fileDescriptor
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    let chunk = Data(bytes: buffer, count: count)
                    data.append(chunk)
                    if let onLine { lines.append(chunk, to: onLine) }
                } else if count == 0 {
                    finishReading()
                    return
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                } else {
                    finishReading()
                    return
                }
            }
        }

        private func finishReading() {
            guard !eof else { return }
            eof = true
            if let onLine { lines.finish(to: onLine) }
            source?.cancel()
            source = nil
            maybeFinish()
        }

        private func handleExit() {
            box.process.terminationHandler = nil
            Running.shared.remove(box)
            exited = true
            if box.isCancelled {
                source?.cancel()
                source = nil
                eof = true
            }
            maybeFinish()
        }

        private func maybeFinish() {
            guard exited, eof else { return }
            if box.isCancelled {
                resume(.failure(CancellationError()))
            } else if box.process.terminationReason == .uncaughtSignal {
                resume(.failure(SubprocessError.crashed(tool: tool, signal: box.process.terminationStatus)))
            } else if box.process.terminationStatus != 0 {
                resume(.failure(SubprocessError.failed(
                    tool: tool,
                    code: box.process.terminationStatus,
                    message: String(decoding: data, as: UTF8.self)
                )))
            } else {
                resume(.success(()))
            }
        }

        private func resume(_ result: Result<Void, any Error>) {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(with: result)
        }
    }

    /// Cuts streamed output into lines. A chunk can end part way through a
    /// line, so the tail waits for the next chunk. Blank lines are dropped,
    /// which also keeps `\r\n` from reading as two lines.
    private struct LineSplitter {
        private var pending = Data()

        mutating func append(_ chunk: Data, to handler: (String) -> Void) {
            pending.append(chunk)
            var start = pending.startIndex
            for index in pending.indices where pending[index] == UInt8(ascii: "\n") || pending[index] == UInt8(ascii: "\r") {
                if index > start { handler(String(decoding: pending[start..<index], as: UTF8.self)) }
                start = pending.index(after: index)
            }
            if start == pending.endIndex {
                pending.removeAll(keepingCapacity: true)
            } else if start > pending.startIndex {
                pending = Data(pending[start...])
            }
        }

        mutating func finish(to handler: (String) -> Void) {
            if !pending.isEmpty { handler(String(decoding: pending, as: UTF8.self)) }
            pending.removeAll(keepingCapacity: false)
        }
    }
}
