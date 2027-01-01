import Foundation
import os

enum FFmpegError: LocalizedError, Sendable, Equatable {
    case notInstalled
    /// No encoder for the chosen codec in this ffmpeg build.
    case missingEncoder(String)
    /// An HDR source asked to become H.264, which is always SDR here, when
    /// this ffmpeg build cannot tone map.
    case cannotToneMap
    case missingOutput
    case wouldReplaceOriginal

    var errorDescription: String? {
        switch self {
        case .wouldReplaceOriginal:
            "The result would replace the original."
        case .notInstalled:
            "Needs ffmpeg. Install it with: brew install ffmpeg"
        case .missingEncoder(let codec):
            "The installed ffmpeg has no \(codec) encoder."
        case .cannotToneMap:
            "Is HDR, and the installed ffmpeg can't turn HDR into SDR for H.264. Choose HEVC to keep it HDR."
        case .missingOutput:
            "ffmpeg did not write an output file."
        }
    }
}

/// Finds ffmpeg for a file. Tests swap in one that finds nothing.
typealias FFmpegLocator = @Sendable () -> FFmpeg?

/// ffmpeg and ffprobe, used for audio and video that AVFoundation cannot
/// open or decode. Everything is converted to what AVFoundation writes
/// itself: MP4 or QuickTime with HEVC or H.264, and M4A with AAC or Apple Lossless.
struct FFmpeg: Sendable {
    let ffmpeg: Subprocess
    let ffprobe: Subprocess

    /// Both tools, with ffprobe taken from ffmpeg's own folder when it is there.
    static func locate() -> FFmpeg? {
        guard let ffmpeg = Subprocess.locate("ffmpeg") else { return nil }
        let sibling = ffmpeg.executableURL.deletingLastPathComponent().appending(path: "ffprobe").path
        guard let ffprobe = Subprocess.locate("ffprobe", extraCandidates: [sibling]) else { return nil }
        return FFmpeg(ffmpeg: ffmpeg, ffprobe: ffprobe)
    }

    /// Options every conversion starts with: no prompts, no banner, only
    /// errors on stderr, and machine-readable progress on stdout.
    static let commonArguments = [
        "-nostdin", "-hide_banner", "-loglevel", "error", "-nostats", "-progress", "pipe:1", "-stats_period", "0.25",
    ]

    /// A path ffmpeg takes literally. Without the prefix, a name with a
    /// colon could read as a protocol such as "http:".
    static func path(_ url: URL) -> String {
        "file:" + url.path
    }

    // MARK: - Probe

    func probe(_ file: URL) async throws -> MediaProbe {
        let output = Output()
        let args = ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-i", Self.path(file)]
        do {
            try await ffprobe.run(arguments: args) { output.append($0) }
        } catch SubprocessError.failed(_, _, let message) {
            throw MediaError.failed(Self.errorText(message, file: file))
        }
        return try MediaProbe.parse(output.text)
    }

    // MARK: - Capabilities

    /// What this build can encode and filter. Builds differ: one without
    /// libx265, another without the VideoToolbox filters.
    struct Capabilities: Sendable, Equatable {
        var encoders: Set<String>
        var filters: Set<String>
        var hardware: Set<String>

        /// The hardware encoder, or the software one when the build lacks it.
        func videoEncoder(_ codec: VideoCodec) throws -> String {
            let names = codec == .hevc ? ["hevc_videotoolbox", "libx265"] : ["h264_videotoolbox", "libx264"]
            guard let name = names.first(where: encoders.contains) else {
                throw FFmpegError.missingEncoder(codec.label)
            }
            return name
        }

        /// AudioToolbox's AAC, the one AVFoundation uses, or ffmpeg's own.
        var aacEncoder: String {
            encoders.contains("aac_at") ? "aac_at" : "aac"
        }

        /// VideoToolbox's color conversion, which tone maps HDR to SDR the
        /// way AVFoundation does. ffmpeg's own `tonemap` filter needs
        /// `zscale` to reach linear light and turns out dark without it.
        var canToneMap: Bool {
            hardware.contains("videotoolbox") && ["hwupload", "hwdownload", "scale_vt"].allSatisfy(filters.contains)
        }

        /// Reads `ffmpeg -encoders`, `-filters` and `-hwaccels`.
        static func parse(encoders: String, filters: String, hwaccels: String) -> Capabilities {
            func names(_ text: String, flags: (Substring) -> Bool) -> Set<String> {
                Set(text.split(whereSeparator: \.isNewline).compactMap { line in
                    let words = line.split(separator: " ", omittingEmptySubsequences: true)
                    guard words.count >= 2, flags(words[0]), words[1] != "=" else { return nil }
                    return String(words[1])
                })
            }
            let encoderFlags = /^[VAS][A-Z.]{5}$/
            let filterFlags = /^[A-Z.]{2,3}$/
            let hardware = hwaccels.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasSuffix(":") }
            return Capabilities(
                encoders: names(encoders) { $0.wholeMatch(of: encoderFlags) != nil },
                filters: names(filters) { $0.wholeMatch(of: filterFlags) != nil },
                hardware: Set(hardware)
            )
        }
    }

    private static let capabilityCache = OSAllocatedUnfairLock<[String: Task<Capabilities, any Error>]>(initialState: [:])

    /// Asked once per ffmpeg binary for the life of the app.
    func capabilities() async throws -> Capabilities {
        let key = ffmpeg.executableURL.path
        let tool = ffmpeg
        let task = Self.capabilityCache.withLock { cache in
            if let task = cache[key] { return task }
            let task = Task {
                async let encoders = Self.listing(tool, "-encoders")
                async let filters = Self.listing(tool, "-filters")
                async let hwaccels = Self.listing(tool, "-hwaccels")
                return try await Capabilities.parse(encoders: encoders, filters: filters, hwaccels: hwaccels)
            }
            cache[key] = task
            return task
        }
        do {
            let capabilities = try await task.value
            Self.knownCapabilities.withLock { $0[key] = capabilities }
            return capabilities
        } catch {
            _ = Self.capabilityCache.withLock { $0.removeValue(forKey: key) }
            throw error
        }
    }

    private static let knownCapabilities = OSAllocatedUnfairLock<[String: Capabilities]>(initialState: [:])

    /// What `capabilities()` has already found, without waiting: nil until
    /// it has run once for this binary. A result's file name is decided
    /// synchronously, and a file's summary asks first.
    var knownCapabilities: Capabilities? {
        Self.knownCapabilities.withLock { $0[ffmpeg.executableURL.path] }
    }

    private static func listing(_ tool: Subprocess, _ option: String) async throws -> String {
        let output = Output()
        try await tool.run(arguments: ["-hide_banner", option]) { output.append($0) }
        return output.text
    }

    // MARK: - Run

    /// Runs one conversion, reporting how far ffmpeg has written against
    /// `duration`. A failed or cancelled run leaves nothing at `destination`.
    func convert(
        arguments: [String],
        source: URL,
        destination: URL,
        duration: Double,
        progress: @escaping ProgressHandler
    ) async throws {
        // Clearing the way must never remove the original.
        guard source.standardizedFileURL.resolvingSymlinksInPath() != destination.standardizedFileURL.resolvingSymlinksInPath() else {
            throw FFmpegError.wouldReplaceOriginal
        }
        try? FileManager.default.removeItem(at: destination)
        let reporter = ProgressReporter(duration: duration, progress: progress)
        do {
            try await ffmpeg.run(arguments: arguments) { reporter.read($0) }
        } catch SubprocessError.failed(_, _, let message) {
            try? FileManager.default.removeItem(at: destination)
            throw MediaError.failed(Self.errorText(message, file: source))
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        guard FileManager.default.fileExists(atPath: destination.path) else { throw FFmpegError.missingOutput }
        progress(1)
    }

    /// Seconds written so far, from a `-progress` line.
    static func progressSeconds(_ line: String) -> Double? {
        // `out_time_ms` is in microseconds too, despite its name.
        for key in ["out_time_us=", "out_time_ms="] where line.hasPrefix(key) {
            return Double(line.dropFirst(key.count)).map { $0 / 1_000_000 }
        }
        return nil
    }

    /// Turns progress lines into calls held to 1% steps, never reaching 1
    /// before the run has ended.
    private final class ProgressReporter: Sendable {
        let duration: Double
        let progress: ProgressHandler
        let reported = OSAllocatedUnfairLock(initialState: 0.0)

        init(duration: Double, progress: @escaping ProgressHandler) {
            self.duration = duration
            self.progress = progress
        }

        func read(_ line: String) {
            guard duration > 0, let seconds = FFmpeg.progressSeconds(line), seconds >= 0 else { return }
            let fraction = min(0.99, seconds / duration)
            let step = reported.withLock { (last: inout Double) -> Bool in
                guard fraction >= last + 0.01 else { return false }
                last = fraction
                return true
            }
            if step { progress(fraction) }
        }
    }

    // MARK: - Errors

    /// ffmpeg's lines that only say that something earlier went wrong.
    private static let noise = [
        "Conversion failed", "Terminating thread", "Task finished with error", "Nothing was written into output",
        "Error opening output file", "Error while opening encoder", "Could not open encoder before EOF",
        "Error reinitializing filters", "Failed to configure output pad", "Error while filtering",
        "Exiting with exit code", "Error opening output files", "Error sending frames to consumers",
        "Error initializing output stream", "Error closing file",
    ]

    /// The first line of ffmpeg's output that says what went wrong, which
    /// is the cause; later lines only report its effects. Progress lines,
    /// "[mp4 @ 0x...]" prefixes and folder paths are left out.
    static func errorText(_ output: String, file: URL? = nil) -> String {
        let cause = output.split(whereSeparator: \.isNewline).lazy.compactMap { raw -> String? in
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.wholeMatch(of: /[a-z0-9_]+=.*/) != nil { return nil }
            while let prefix = line.prefixMatch(of: /\[[^\]]*\]\s*/) {
                line.removeSubrange(prefix.range)
            }
            if let file {
                line = line.replacingOccurrences(of: path(file), with: file.lastPathComponent)
                    .replacingOccurrences(of: file.path, with: file.lastPathComponent)
            }
            guard !line.isEmpty, !noise.contains(where: line.contains) else { return nil }
            return line
        }.first
        guard let cause else { return "ffmpeg could not convert the file." }
        return cause.hasSuffix(".") || cause.hasSuffix("!") ? cause : cause + "."
    }

    /// Lines collected from a run, from any thread.
    private final class Output: Sendable {
        private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])

        func append(_ line: String) {
            lines.withLock { $0.append(line) }
        }

        var text: String {
            lines.withLock { $0.joined(separator: "\n") }
        }
    }
}
