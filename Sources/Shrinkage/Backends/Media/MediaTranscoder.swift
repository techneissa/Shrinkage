import AVFoundation
import Foundation

/// Pumps samples from reader outputs into writer inputs until every track is
/// drained, reporting progress along the way. Cancelling the calling task
/// aborts both sides.
///
/// Everything after `run()` starts happens on one serial queue, and the
/// continuation is resumed exactly once by whichever comes first: every
/// track draining, a write failing, or cancellation.
final class MediaTranscoder: @unchecked Sendable {
    struct Pair {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
    }

    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let pairs: [Pair]
    private let seconds: Double
    private let progress: ProgressHandler
    private let queue = DispatchQueue(label: "shrinkage.transcode")
    private let lock = NSLock()
    private var cancelled = false

    // Only touched on `queue`.
    private var continuation: CheckedContinuation<Void, any Error>?
    private var drained: Set<Int> = []
    private var isFinishing = false
    /// Seconds each track has written so far.
    private var positions: [Double]
    private var reported = 0.0
    private var reportedAt: UInt64 = 0

    /// Throws instead of adding a track the reader or writer cannot take;
    /// `add` raises an Objective-C exception for those, which would crash.
    init(
        reader: AVAssetReader,
        writer: AVAssetWriter,
        pairs: [Pair],
        duration: CMTime,
        progress: @escaping ProgressHandler = { _ in }
    ) throws {
        self.reader = reader
        self.writer = writer
        self.pairs = pairs
        seconds = duration.seconds.isFinite ? duration.seconds : 0
        self.progress = progress
        positions = Array(repeating: 0, count: pairs.count)
        for pair in pairs {
            guard reader.canAdd(pair.output) else {
                throw MediaError.failed("The \(pair.input.mediaType.rawValue) track cannot be read.")
            }
            guard writer.canAdd(pair.input) else {
                throw MediaError.failed("The \(pair.input.mediaType.rawValue) track cannot be written with these settings.")
            }
            reader.add(pair.output)
            writer.add(pair.input)
        }
    }

    private var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                queue.async { [self] in
                    self.continuation = continuation
                    start()
                }
            }
        } onCancel: {
            lock.withLock { cancelled = true }
            queue.async { [weak self] in self?.abort() }
        }
    }

    // MARK: - On the queue

    private func start() {
        if isCancelled { return abort() }
        guard reader.startReading() else {
            return finish(.failure(MediaError.failed(reader.error?.localizedDescription ?? "Could not read the file.")))
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            return finish(.failure(MediaError.failed(writer.error?.localizedDescription ?? "Could not write the file.")))
        }
        writer.startSession(atSourceTime: .zero)

        for (index, pair) in pairs.enumerated() {
            // Weak, because the input keeps this block until the writer goes away.
            pair.input.requestMediaDataWhenReady(on: queue) { [weak self] in
                self?.pump(index)
            }
        }
    }

    private func pump(_ index: Int) {
        guard continuation != nil, !isFinishing, !drained.contains(index) else { return }
        let pair = pairs[index]
        while pair.input.isReadyForMoreMediaData {
            guard reader.status == .reading, let sample = pair.output.copyNextSampleBuffer() else {
                pair.input.markAsFinished()
                return trackDrained(index)
            }
            // A failed writer refuses the sample and may never ask for more,
            // so the run ends here rather than waiting on it.
            guard pair.input.append(sample) else {
                reader.cancelReading()
                return finish(.failure(MediaError.failed(writer.error?.localizedDescription ?? "Could not write the file.")))
            }
            // Decoded frames often carry no duration; their start will do.
            let start = CMSampleBufferGetPresentationTimeStamp(sample)
            let duration = CMSampleBufferGetDuration(sample)
            let end = duration.isNumeric ? CMTimeAdd(start, duration) : start
            if end.isNumeric { positions[index] = max(positions[index], end.seconds) }
            report()
        }
    }

    /// The slowest track decides how far the file is. Calls are held to 1%
    /// steps at most 20 times a second, so a long film does not flood the UI.
    private func report() {
        guard seconds > 0 else { return }
        let fraction = min(1, max(0, (positions.min() ?? 0) / seconds))
        let now = DispatchTime.now().uptimeNanoseconds
        guard fraction >= reported + 0.01, now - reportedAt >= 50_000_000 else { return }
        reported = fraction
        reportedAt = now
        progress(fraction)
    }

    private func trackDrained(_ index: Int) {
        drained.insert(index)
        positions[index] = seconds
        guard drained.count == pairs.count else { return }
        if reader.status == .failed {
            writer.cancelWriting()
            return finish(.failure(MediaError.failed(reader.error?.localizedDescription ?? "Could not read the file.")))
        }
        isFinishing = true
        writer.finishWriting { [weak self] in
            guard let self else { return }
            queue.async { [self] in
                if writer.status == .completed {
                    progress(1)
                    finish(.success(()))
                } else {
                    finish(.failure(MediaError.failed(writer.error?.localizedDescription ?? "Could not write the file.")))
                }
            }
        }
    }

    /// Stops both sides. Once the writer is finishing it is left to
    /// complete, since cancelling then is not allowed.
    private func abort() {
        guard continuation != nil, !isFinishing else { return }
        if reader.status == .reading { reader.cancelReading() }
        if writer.status == .writing { writer.cancelWriting() }
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<Void, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }
}
