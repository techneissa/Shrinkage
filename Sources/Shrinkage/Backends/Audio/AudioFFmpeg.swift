import Foundation

/// The ffmpeg side of `AudioBackend`, for audio AVFoundation cannot read.
/// It follows the AVFoundation side: the same channels, rates, bitrates
/// and target size arithmetic.
extension AudioBackend {
    /// ffmpeg's Apple Lossless encoder writes 16 or 24 bits, so a 20-bit
    /// source travels in 24 and a 32-bit one keeps its top 24.
    static func ffmpegSource(_ audio: MediaProbe.Audio) -> Source {
        Source(
            channels: audio.channels, sampleRate: audio.sampleRate,
            losslessBitDepth: audio.losslessBitDepth <= 16 ? 16 : 24, hasLayout: audio.hasLayout,
            isLossless: audio.codec.hasPrefix("pcm_")
                || ["flac", "alac", "wavpack", "ape", "tta", "mlp", "truehd"].contains(audio.codec)
        )
    }

    /// The only place that maps `AudioSettings` onto ffmpeg options. Only
    /// the first audio stream is kept. With "Keep metadata" the tags,
    /// chapters and cover art come along; without it, none of them.
    static func ffmpegArguments(
        source: URL,
        destination: URL,
        probe: MediaProbe,
        settings: AudioSettings,
        capabilities: FFmpeg.Capabilities,
        target: AudioTarget = AudioTarget(container: .m4a, codec: .aac)
    ) throws -> [String] {
        guard let audio = probe.audio else { throw MediaError.noTrack("audio") }
        let container = target.container
        if let encoder = target.codec.ffmpegEncoder, !capabilities.encoders.contains(encoder) {
            throw FFmpegError.missingEncoder(target.codec.label)
        }
        let output = Output(ffmpegSource(audio), codec: target.codec, mono: settings.mono)

        var args = FFmpeg.commonArguments
        args += ["-i", FFmpeg.path(source), "-map", "0:\(audio.index)"]
        // Ogg and Opus files hold no cover art here, and CAF none at all.
        let takesCover = [.m4a, .m4b, .mp3, .flac].contains(container)
        if settings.keepMetadata {
            if let cover = probe.coverIndex, takesCover {
                args += ["-map", "0:\(cover)", "-c:v", "copy", "-disposition:v:0", "attached_pic"]
            } else {
                args += ["-vn"]
            }
            args += ["-sn", "-dn", "-map_metadata", "0"]
        } else {
            args += ["-vn", "-sn", "-dn", "-map_metadata", "-1", "-map_chapters", "-1"]
        }
        let lossy = output.lossyBitrate(settings, seconds: probe.duration)
        var sampleRate = Int(output.sampleRate)
        switch target.codec {
        case .mp3:
            args += ["-c:a", "libmp3lame", "-b:a", "\(min(lossy, 320_000))", "-id3v2_version", "3"]
        case .vorbis:
            args += ["-c:a", "libvorbis", "-b:a", "\(lossy)"]
        case .opus:
            // Opus runs at 48 kHz whatever the source.
            args += ["-c:a", "libopus", "-b:a", "\(lossy)"]
            sampleRate = 48_000
        case .flac:
            args += ["-c:a", "flac", "-compression_level", "8", "-sample_fmt", output.bitDepth <= 16 ? "s16" : "s32"]
            if output.bitDepth > 16 {
                args += ["-bits_per_raw_sample", "24"]
            }
        case .aac:
            let bitrate = output.aacBitrate(settings, seconds: probe.duration)
            args += ["-c:a", capabilities.aacEncoder, "-b:a", "\(bitrate)"]
        case .alac:
            args += ["-c:a", "alac", "-sample_fmt", output.bitDepth <= 16 ? "s16p" : "s32p"]
        }
        args += ["-ac", "\(output.channels)", "-ar", "\(sampleRate)"]
        // ffmpeg 9 crashes (SIGBUS) moving the index of an audio-only Apple
        // Lossless file to the front, so only AAC gets that pass. For a local
        // audio file it saves nothing anyway.
        if target.codec == .aac, container == .m4a || container == .m4b {
            args += ["-movflags", "+faststart"]
        }
        args += ["-f", container.ffmpegFormat, "-y", FFmpeg.path(destination)]
        return args
    }
}
