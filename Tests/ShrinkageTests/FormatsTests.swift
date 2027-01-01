import Foundation
import Testing
@testable import Shrinkage

/// Audio and video formats AVFoundation reads on newer macOS releases, made
/// with ffmpeg when it is installed and run through estimate and compact.
struct FormatsTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageFormats-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Ogg holding FLAC opens but never yields a sample. Without ffmpeg it
    /// is refused when added with a hint to install it, and a run started
    /// anyway fails instead of hanging. With ffmpeg it converts.
    @Test(.enabled(if: FormatFixtures.ffmpeg != nil), .timeLimit(.minutes(1)))
    func undecodableAudioNeedsFFmpeg() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "lossless.oga")
        try await FormatFixtures.make(source, audio: true, video: false, arguments: ["-c:a", "flac"])

        let without = AudioBackend(locateFFmpeg: { nil })
        await #expect(throws: MediaError.needsFFmpeg("audio")) { try await without.summary(of: source) }
        await #expect(throws: (any Error).self) {
            try await without.compact(source, to: dir.appending(path: "out.m4a"), settings: AudioSettings())
        }
        #expect(try await AudioBackend().summary(of: source) == "0:02 · Stereo")
    }
}

enum FormatFixtures {
    static let ffmpeg = Subprocess.locate("ffmpeg")

    /// Two seconds of a 440 Hz stereo tone at 48 kHz and, with `video`,
    /// a 320 × 240 test pattern at 25 fps, encoded with `arguments`.
    static func make(_ url: URL, audio: Bool, video: Bool, arguments: [String]) async throws {
        let ffmpeg = try #require(ffmpeg)
        var args = ["-y", "-hide_banner", "-loglevel", "error"]
        if video {
            args += ["-f", "lavfi", "-i", "testsrc=size=320x240:rate=25:duration=2"]
        }
        if audio {
            args += ["-f", "lavfi", "-i", "sine=frequency=440:duration=2:sample_rate=48000", "-ac", "2"]
        }
        if video {
            args += ["-pix_fmt", "yuv420p"]
        }
        try await ffmpeg.run(arguments: args + arguments + [url.path])
    }
}
