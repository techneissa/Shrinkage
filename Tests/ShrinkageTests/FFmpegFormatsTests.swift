import AVFoundation
import Foundation
import os
import Testing
import UniformTypeIdentifiers
@testable import Shrinkage

extension VideoTests {
/// Formats AVFoundation cannot open or decode, made with ffmpeg and run
/// through the backends' ffmpeg side. Skipped when ffmpeg is not installed.
@Suite(.enabled(if: FFmpegFixtures.ffmpeg != nil))
struct FFmpegFormatsTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageFFmpeg-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    struct Sample: CustomTestStringConvertible, Sendable {
        let file: String
        /// Encoders the fixture needs; the sample is skipped without them.
        let encoders: [String]
        let arguments: [String]
        var testDescription: String { file }
    }

    /// Whether the registry sends `file` to `backend`. Skipped where the
    /// extension has no declared type yet, as ".dts" has until the app
    /// declares one.
    private func expectRouted(_ file: URL, to backend: String, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let type = UTType(filenameExtension: file.pathExtension), !type.isDynamic else { return }
        #expect(BackendRegistry.shared.backend(for: file)?.id == backend, sourceLocation: sourceLocation)
    }

    // MARK: Video

    static let video: [Sample] = [
        Sample(file: "vp9.webm", encoders: ["libvpx-vp9", "libopus"], arguments: [
            "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-c:a", "libopus",
        ]),
    ]

    @Test(.timeLimit(.minutes(1)), arguments: video)
    func videoConvertsToMP4(_ sample: Sample) async throws {
        guard await FFmpegFixtures.has(sample.encoders) else { return }
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: sample.file)
        try await FormatFixtures.make(source, audio: true, video: true, arguments: sample.arguments)

        expectRouted(source, to: VideoBackend.id)
        let backend = VideoBackend()
        guard case .ffmpeg = try await backend.route(source) else {
            Issue.record("\(sample.file) should need ffmpeg")
            return
        }
        #expect(try await backend.summary(of: source) == "240p · 0:02")
        #expect(try await backend.estimate(source, settings: VideoSettings()) > 0)

        // Matroska stays Matroska with ffmpeg; the others become MP4.
        let name = backend.outputFileName(for: source, settings: VideoSettings())
        #expect(name.hasSuffix(source.pathExtension == "mkv" ? ".mkv" : ".mp4"))
        let out = dir.appending(path: "result.mp4")
        let log = FFmpegProgressLog()
        try await backend.compact(source, to: out, settings: VideoSettings()) { log.record($0) }
        log.expectEndsAtOne()
        let asset = AVURLAsset(url: out)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 320, height: 240))
        let format = try #require(try await track.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        #expect(abs(try await asset.load(.duration).seconds - 2) < 0.2)
    }

    // MARK: HDR

    /// The mastering display and light level data describe the HDR picture.
    /// Tone mapped to SDR the picture is BT.709 and the data must go, or a
    /// player may tone map it again; a kept HDR picture keeps it.
    @Test(.timeLimit(.minutes(1)), arguments: [
        (VideoCodec.hevc, VideoHDR.sdr), (.hevc, .keep),
    ])
    func hdrSideDataFollowsTheToneMap(codec: VideoCodec, hdr: VideoHDR) async throws {
        guard await FFmpegFixtures.has(["libx265"]), let ffmpeg = FFmpegFixtures.ffmpeg,
              try await ffmpeg.capabilities().canToneMap else { return }
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "mastered.mkv")
        try await FFmpegFixtures.masteredHDRMovie(source)
        #expect(try await FFmpegFixtures.sideData(of: source).isSuperset(of: FFmpegFixtures.hdrSideData))

        var settings = VideoSettings()
        settings.codec = codec
        settings.hdr = hdr
        settings.maxDimension = 180
        let out = dir.appending(path: "out.mkv")
        try await VideoBackend().compact(source, to: out, settings: settings)
        let sideData = try await FFmpegFixtures.sideData(of: out)
        if hdr == .keep {
            #expect(sideData.isSuperset(of: FFmpegFixtures.hdrSideData))
        } else {
            #expect(sideData.isDisjoint(with: FFmpegFixtures.hdrSideData), "left over: \(sideData)")
            let video = try #require(try await ffmpeg.probe(out).video)
            #expect(video.colorTransfer == "bt709")
        }
    }

    /// A stored 640 × 360 frame turned by a `rotate` tag, or by a display
    /// matrix, comes out as an upright 360 × 640 picture carrying neither,
    /// so no player turns it again, and left edge up as the turn says.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func rotationComesOutUprightAndOnce(byTag: Bool) async throws {
        guard await FFmpegFixtures.has(["mpeg4"]), let ffmpeg = FFmpegFixtures.ffmpeg else { return }
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "rotated.mkv")
        try await FFmpegFixtures.rotatedRamp(source, byTag: byTag)
        let stored = try #require(try await ffmpeg.probe(source).video)
        #expect(stored.rotation == 270)
        #expect(stored.rotatedByTag == byTag)

        var settings = VideoSettings()
        settings.maxDimension = 360
        let out = dir.appending(path: "rotated.mp4")
        try await VideoBackend().compact(source, to: out, settings: settings)

        let video = try #require(try await ffmpeg.probe(out).video)
        #expect(video.rotation == 0)
        #expect(video.width == 360)
        #expect(video.height == 640)
        // The ramp runs dark to bright from left to right; turned clockwise
        // the dark edge is the top.
        let luma = try await FramePixels.luma(of: out, at: [(180, 10), (180, 630)])
        #expect(luma[0] < 50 && luma[1] > 200, "top and bottom luma \(luma)")
    }

    // MARK: Audio

    static let audio: [Sample] = [
        Sample(file: "voice.wma", encoders: ["wmav2"], arguments: ["-ac", "2", "-c:a", "wmav2"]),
        Sample(file: "pack.wv", encoders: ["wavpack"], arguments: ["-ac", "2", "-c:a", "wavpack"]),
    ]

    @Test(.timeLimit(.minutes(1)), arguments: audio)
    func audioConvertsToM4A(_ sample: Sample) async throws {
        guard await FFmpegFixtures.has(sample.encoders) else { return }
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: sample.file)
        try await FFmpegFixtures.sound(source, arguments: sample.arguments)

        expectRouted(source, to: AudioBackend.id)
        let backend = AudioBackend()
        let channels = sample.file.hasSuffix(".amr") ? "Mono" : "Stereo"
        #expect(try await backend.summary(of: source) == "0:02 · \(channels)")
        for format in AudioFormat.allCases {
            var settings = AudioSettings()
            settings.format = format
            #expect(try await backend.estimate(source, settings: settings) > 0)
        }

        let out = dir.appending(path: backend.outputFileName(for: source, settings: AudioSettings()))
        let log = FFmpegProgressLog()
        try await backend.compact(source, to: out, settings: AudioSettings()) { log.record($0) }
        log.expectEndsAtOne()
        let asset = AVURLAsset(url: out)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        // With Same, a lossless original such as WavPack stays lossless.
        var lossless = false
        if case .ffmpeg(let probe) = try await backend.route(source), let audio = probe.audio {
            lossless = AudioBackend.ffmpegSource(audio).isLossless
        }
        #expect(CMFormatDescriptionGetMediaSubType(format) == (lossless ? kAudioFormatAppleLossless : kAudioFormatMPEG4AAC))
        #expect(abs(try await asset.load(.duration).seconds - 2) < 0.2)
    }

    // MARK: Runs

    /// A place or name in the original must be gone with "Keep metadata"
    /// off, and stays with it on.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func privateDetailsFollowKeepMetadata(keep: Bool) async throws {
        guard await FFmpegFixtures.has(["libvpx-vp9", "wavpack"]) else { return }
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let secret = "PRIVATE-PLACE"

        let movie = dir.appending(path: "clip.webm")
        try await FormatFixtures.make(movie, audio: false, video: true, arguments: [
            "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-metadata", "title=\(secret)",
        ])
        var video = VideoSettings()
        video.keepMetadata = keep
        let movieOut = dir.appending(path: "clip.mp4")
        try await VideoBackend().compact(movie, to: movieOut, settings: video)
        #expect((try Data(contentsOf: movieOut).range(of: Data(secret.utf8)) != nil) == keep)

        let song = dir.appending(path: "song.wv")
        try await FFmpegFixtures.sound(song, arguments: ["-ac", "2", "-c:a", "wavpack", "-metadata", "title=\(secret)"])
        var audio = AudioSettings()
        audio.keepMetadata = keep
        let songOut = dir.appending(path: "song.m4a")
        try await AudioBackend().compact(song, to: songOut, settings: audio)
        #expect((try Data(contentsOf: songOut).range(of: Data(secret.utf8)) != nil) == keep)
    }

    /// Names that look like options, protocols or patterns are read as files.
    @Test(.timeLimit(.minutes(1)))
    func oddNamesAreFiles() async throws {
        guard await FFmpegFixtures.has(["h264_videotoolbox", "aac"]) else { return }
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "-y http: 100% [1] 'x'.mkv")
        try await FormatFixtures.make(source, audio: true, video: true, arguments: ["-c:v", "h264_videotoolbox", "-c:a", "aac"])
        let backend = VideoBackend()
        let out = dir.appending(path: "-out %d.mp4")
        try await backend.compact(source, to: out, settings: VideoSettings())
        #expect(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).count == 1)
    }
}
}

enum FFmpegFixtures {
    static let ffmpeg = FFmpeg.locate()

    static func has(_ encoders: [String]) async -> Bool {
        guard let ffmpeg, let capabilities = try? await ffmpeg.capabilities() else { return false }
        return encoders.allSatisfy(capabilities.encoders.contains)
    }

    /// ffmpeg 9's experimental DTS encoder, used only to make fixtures,
    /// now and then overflows its thread's stack and dies with SIGBUS. The
    /// app only ever reads DTS, so a crashed fixture is simply made again.
    static func run(_ arguments: [String]) async throws {
        let ffmpeg = try #require(ffmpeg)
        for attempt in 1...3 {
            do {
                try await ffmpeg.ffmpeg.run(arguments: ["-y", "-nostdin", "-hide_banner", "-loglevel", "error"] + arguments)
                return
            } catch SubprocessError.crashed where attempt < 3 {
                continue
            }
        }
    }

    /// Two seconds of a 440 Hz tone at 48 kHz, encoded with `arguments`,
    /// which set the channel count.
    static func sound(_ url: URL, arguments: [String]) async throws {
        try await run(["-f", "lavfi", "-i", "sine=frequency=440:duration=2:sample_rate=48000"] + arguments + [url.path])
    }
}

extension FFmpegFixtures {
    /// What ffprobe lists as side data on the first frame and the stream.
    static let hdrSideData: Set<String> = ["Mastering display metadata", "Content light level metadata"]

    /// One second of 640 × 360 HEVC in PQ with BT.2020 primaries and the
    /// mastering display and light level data a camera or grade writes.
    static func masteredHDRMovie(_ url: URL) async throws {
        try await run([
            "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24:duration=1",
            "-vf", "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv,"
                + "scale=out_transfer=smpte2084:out_primaries=bt2020:out_color_matrix=bt2020nc:out_range=tv,"
                + "format=yuv420p10le",
            "-c:v", "libx265", "-preset", "ultrafast", "-x265-params",
            "master-display=G(8500,39850)B(6550,2300)R(35400,14600)WP(15635,16450)L(10000000,1):max-cll=1000,400"
                + ":colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:log-level=error",
            url.path,
        ])
    }

    /// The side data types ffprobe lists for the first video frame and stream.
    static func sideData(of file: URL) async throws -> Set<String> {
        let ffmpeg = try #require(ffmpeg)
        let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
        try await ffmpeg.ffprobe.run(arguments: [
            "-v", "error", "-select_streams", "v:0", "-show_streams", "-show_frames", "-read_intervals", "%+#1",
            "-i", FFmpeg.path(file),
        ]) { line in lines.withLock { $0.append(line) } }
        let prefix = "side_data_type="
        return Set(lines.withLock { $0 }.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    /// A 640 × 360 grey ramp, dark on the left, that a player turns
    /// clockwise a quarter: by a `rotate` tag or by a display matrix.
    static func rotatedRamp(_ url: URL, byTag: Bool) async throws {
        let plain = url.deletingLastPathComponent().appending(path: "plain-ramp.mkv")
        try await run([
            "-f", "lavfi", "-i", "color=c=gray:size=640x360:rate=25:duration=1,geq=lum='255*X/W':cb=128:cr=128",
            "-pix_fmt", "yuv420p", "-c:v", "mpeg4", "-q:v", "2", plain.path,
        ])
        if byTag {
            try await run(["-i", plain.path, "-c", "copy", "-metadata:s:v:0", "rotate=-90", url.path])
        } else {
            try await run(["-display_rotation", "-90", "-i", plain.path, "-c", "copy", url.path])
        }
    }
}

/// Progress values from one run, collected from any thread.
final class FFmpegProgressLog: Sendable {
    private let lock = OSAllocatedUnfairLock<[Double]>(initialState: [])

    func record(_ value: Double) {
        lock.withLock { $0.append(value) }
    }

    var values: [Double] {
        lock.withLock { $0 }
    }

    /// Rises to exactly 1. A short run may report only once, at the end.
    func expectEndsAtOne(sourceLocation: SourceLocation = #_sourceLocation) {
        let values = values
        #expect(!values.isEmpty, sourceLocation: sourceLocation)
        #expect(values == values.sorted(), sourceLocation: sourceLocation)
        #expect(values.allSatisfy { (0...1).contains($0) }, sourceLocation: sourceLocation)
        #expect(values.last == 1, sourceLocation: sourceLocation)
    }
}
