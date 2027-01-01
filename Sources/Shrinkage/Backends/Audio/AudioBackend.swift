import AVFoundation
import Foundation
import os
import SwiftUI
import UniformTypeIdentifiers

/// Re-encodes audio through AVFoundation, or through ffmpeg for audio
/// AVFoundation cannot open or decode. Output is always M4A.
struct AudioBackend: ShrinkageBackend {
    static let id = "audio"
    static let displayName = "Audio"
    static let symbol = "waveform"
    static let contentTypes: [UTType] = [
        .mp3, .wav, .aiff, .mpeg4Audio, UTType("org.xiph.flac"),
        UTType("com.apple.coreaudio-format"), UTType("public.aac-audio"), UTType("public.aifc-audio"),
        UTType("public.au-audio"), UTType("com.sony.wave64"), UTType("com.apple.protected-mpeg-4-audio-b"),
        UTType("org.3gpp.adaptive-multi-rate-audio"),
    ].compactMap { $0 } + laterTypes + ffmpegTypes

    /// Ogg (Vorbis and Opus), MP2, AC-3 and E-AC-3, which older macOS
    /// releases may not read. ffmpeg reads them there.
    static let laterTypes: [UTType] = [
        "org.xiph.ogg-audio", "public.mp2", "public.ac3-audio", "public.enhanced-ac3-audio",
    ].compactMap { UTType($0) }

    /// Formats only ffmpeg reads. Without ffmpeg such a file is refused
    /// with a message saying how to install it. Some have no system type
    /// on every macOS release, DTS on none; the app imports those, and a
    /// type nothing declares is left out.
    static let ffmpegTypes: [UTType] = [
        "org.matroska.mka", "com.microsoft.windows-media-wma", "com.dts.dts-audio",
        "com.monkeysaudio.ape", "com.wavpack.wv",
    ].compactMap { UTType($0) }

    static let defaultSettings = AudioSettings()

    static func isAvailable() -> Availability { .available }

    /// Finds ffmpeg for files AVFoundation cannot read.
    var locateFFmpeg: FFmpegLocator = FFmpeg.locate

    static func estimateKey(_ settings: AudioSettings) -> String {
        "\(settings.format.rawValue)-\(settings.bitrate)-\(settings.mono)-\(settings.targetSize)-\(settings.keepMetadata)"
    }

    @MainActor static func settingsView(_ settings: Binding<AudioSettings>) -> AudioSettingsView {
        AudioSettingsView(settings: settings)
    }

    /// Interleaved little-endian integer PCM. `layout` is required above
    /// two channels.
    static func pcmSettings(channels: Int, bitDepth: Int = 16, layout: Data? = nil) -> [String: Any] {
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: bitDepth,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: channels,
        ]
        settings[AVChannelLayoutKey] = layout
        return settings
    }

    func summary(of file: URL) async throws -> String {
        // Whether a result can stay MP3 or FLAC depends on ffmpeg's encoders.
        _ = try? await locateFFmpeg()?.capabilities()
        let (source, seconds) = try await source(of: file)
        Self.losslessSources.withLock { $0[file.standardizedFileURL.path] = source.isLossless }
        let channels = source.channels == 1 ? "Mono" : source.channels == 2 ? "Stereo" : "\(source.channels) ch"
        return "\(CMTime.clockLabel(seconds: seconds)) · \(channels)"
    }

    /// AVFoundation when it opens and decodes the file, otherwise ffmpeg.
    func route(_ file: URL) async throws -> MediaRoute {
        try await MediaRoute.decide(file, kind: "audio", ffmpegTypes: Self.ffmpegTypes, locate: locateFFmpeg) { asset in
            let info = try await Info(asset)
            try await MediaCheck.check(asset, track: info.track, kind: "audio")
        }
    }

    /// The source's facts and length, from whichever side reads it.
    private func source(of file: URL) async throws -> (Source, seconds: Double) {
        switch try await route(file) {
        case .avFoundation:
            let info = try await Info(file)
            return (info.source, info.duration.seconds)
        case .ffmpeg(let probe):
            guard let audio = probe.audio else { throw MediaError.noTrack("audio") }
            return (Self.ffmpegSource(audio), probe.duration)
        }
    }

    /// Tags cannot be taken out of a copy without rewriting it, so without
    /// Keep metadata the larger re-encoded result stays instead.
    static func copyOriginal(_ file: URL, to destination: URL, settings: AudioSettings) throws {
        guard settings.keepMetadata else { throw CocoaError(.featureUnsupported) }
        try FileManager.default.copyItem(at: file, to: destination)
    }

    /// The original's own name when the result keeps its format, so
    /// song.oga stays song.oga; otherwise the container's.
    func outputFileName(for file: URL, settings: AudioSettings) -> String {
        file.deletingPathExtension().lastPathComponent + "." + outputExtension(for: file, container: target(for: file, settings: settings).container)
    }

    func outputExtension(for file: URL, container: AudioContainer) -> String {
        AudioContainer(extension: file.pathExtension) == container ? file.pathExtension : container.fileExtension
    }

    /// What the result is written as. ffmpeg's encoders are known once a
    /// file's summary has asked, and so is whether an M4A or CAF is
    /// lossless; before that only AVFoundation's formats count, and such a
    /// file is taken as lossy.
    func target(for file: URL, settings: AudioSettings, sourceIsLossless: Bool? = nil) -> AudioTarget {
        AudioTarget.resolve(
            for: file, settings: settings, encoders: locateFFmpeg()?.knownCapabilities?.encoders,
            sourceIsLossless: sourceIsLossless ?? Self.isLossless(file)
        )
    }

    /// Lossless by its kind, or as its summary found for kinds that can be either.
    static func isLossless(_ file: URL) -> Bool {
        switch file.pathExtension.lowercased() {
        case "flac", "wav", "wave", "aif", "aiff", "aifc", "ape", "wv", "w64", "tta": true
        case "m4a", "caf", "mka", "mp4", "ogg", "oga": losslessSources.withLock { $0[file.standardizedFileURL.path] } ?? false
        default: false
        }
    }

    /// The Format choices this Mac can write.
    static var availableFormats: [AudioFormat] {
        AudioFormat.available(encoders: FFmpeg.locate()?.knownCapabilities?.encoders)
    }

    private static let losslessSources = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])

    func estimate(_ file: URL, settings: AudioSettings) async throws -> Int64 {
        let (source, seconds) = try await source(of: file)
        let codec = target(for: file, settings: settings, sourceIsLossless: source.isLossless).codec
        return Self.estimate(Output(source, codec: codec, mono: settings.mono), codec: codec, settings: settings, seconds: seconds)
    }

    static func estimate(_ output: Output, codec: AudioCodec, settings: AudioSettings, seconds: Double) -> Int64 {
        if codec.isLossless {
            // Lossless lands near 60% of PCM at the kept depth, rate and channels.
            let bytesPerSecond = output.sampleRate * Double(output.channels) * Double(output.bitDepth) / 8
            return Int64(bytesPerSecond * 0.6 * seconds)
        }
        let bitrate = codec == .aac ? output.aacBitrate(settings, seconds: seconds) : output.lossyBitrate(settings, seconds: seconds)
        return Int64(Double(bitrate) / 8 * seconds)
    }

    /// The AAC encoder accepts only certain bitrates for each sample rate and
    /// channel count; an 8 kHz mono memo tops out at 24 kbps. Asking for more
    /// fails the whole file, so the nearest allowed rate at or below the
    /// request is used, or the lowest allowed when the request is below all.
    static func encodableBitrate(_ requested: Int, sampleRate: Double, channels: Int) -> Int {
        var aac = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0,
            mReserved: 0
        )
        guard
            let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate,
                                    channels: AVAudioChannelCount(channels), interleaved: true),
            let target = AVAudioFormat(streamDescription: &aac),
            let allowed = AVAudioConverter(from: pcm, to: target)?.applicableEncodeBitRates?.map(\.intValue).sorted(),
            let lowest = allowed.first
        else { return requested }
        return allowed.last { $0 <= requested } ?? lowest
    }

    /// Bit depth a lossless copy keeps: the source's own for integer PCM and
    /// lossless sources, 24 for floating point, and 16 for lossy sources,
    /// which hold no more than that.
    static func losslessBitDepth(formatID: AudioFormatID, flags: AudioFormatFlags, bits: Int) -> Int {
        switch formatID {
        case kAudioFormatLinearPCM:
            if flags & kAudioFormatFlagIsFloat != 0 { return 24 }
            return [16, 20, 24, 32].first { $0 >= bits } ?? 32
        case kAudioFormatAppleLossless, kAudioFormatFLAC:
            // Both carry the source depth in the Apple Lossless flags.
            switch flags {
            case kAppleLosslessFormatFlag_20BitSourceData: return 20
            case kAppleLosslessFormatFlag_24BitSourceData: return 24
            case kAppleLosslessFormatFlag_32BitSourceData: return 32
            default: return 16
            }
        default:
            return 16
        }
    }

    /// Apple Lossless takes one fixed speaker layout for each channel count
    /// from three to eight; any other layout raises an exception. The
    /// reader maps the source's channels onto it by speaker position.
    static func losslessLayout(channels: Int) -> Data? {
        var format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatAppleLossless, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 0, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0,
            mReserved: 0
        )
        let specifierSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var size: UInt32 = 0
        guard AudioFormatGetPropertyInfo(
            kAudioFormatProperty_AvailableEncodeChannelLayoutTags, specifierSize, &format, &size
        ) == noErr else { return nil }
        var tags = [AudioChannelLayoutTag](repeating: 0, count: Int(size) / MemoryLayout<AudioChannelLayoutTag>.size)
        guard AudioFormatGetProperty(
            kAudioFormatProperty_AvailableEncodeChannelLayoutTags, specifierSize, &format, &size, &tags
        ) == noErr else { return nil }
        // The low 16 bits of a tag are its channel count.
        guard let tag = tags.first(where: { Int($0 & 0xFFFF) == channels }) else { return nil }
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = tag
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }

    func compact(
        _ file: URL,
        to destination: URL,
        settings: AudioSettings,
        progress: @escaping ProgressHandler
    ) async throws {
        // The name was chosen by `outputFileName`, so its extension says
        // what to write. MP3, Ogg, Opus and FLAC need ffmpeg even when
        // AVFoundation reads the original.
        let container = AudioContainer(extension: destination.pathExtension) ?? .m4a
        let (source, _) = try await source(of: file)
        let target = AudioTarget(
            container: container,
            codec: target(for: file, settings: settings, sourceIsLossless: source.isLossless).codec(in: container)
        )
        let routed: MediaProbe? = if case .ffmpeg(let probe) = try await route(file) { probe } else { nil }
        if routed == nil, let fileType = container.avFileType {
            return try await compactWithAVFoundation(
                file, to: destination, fileType: fileType, codec: target.codec, settings: settings, progress: progress
            )
        }
        let ffmpeg = try MediaRoute.tools(locateFFmpeg)
        let probe = if let routed { routed } else { try await ffmpeg.probe(file) }
        let arguments = try Self.ffmpegArguments(
            source: file, destination: destination, probe: probe, settings: settings,
            capabilities: try await ffmpeg.capabilities(), target: target
        )
        try await ffmpeg.convert(
            arguments: arguments, source: file, destination: destination, duration: probe.duration, progress: progress
        )
    }

    private func compactWithAVFoundation(
        _ file: URL,
        to destination: URL,
        fileType: AVFileType,
        codec: AudioCodec,
        settings: AudioSettings,
        progress: @escaping ProgressHandler
    ) async throws {
        let asset = AVURLAsset(url: file)
        let info = try await Info(asset)
        try? FileManager.default.removeItem(at: destination)

        let output = Output(info.source, codec: codec, mono: settings.mono)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType)
        if settings.keepMetadata {
            writer.metadata = try await asset.load(.metadata)
        }

        var outputSettings: [String: Any] = [
            AVFormatIDKey: codec.formatID ?? kAudioFormatMPEG4AAC,
            AVSampleRateKey: output.sampleRate,
            AVNumberOfChannelsKey: output.channels,
        ]
        outputSettings[AVChannelLayoutKey] = output.layout
        if codec.isLossless {
            outputSettings[AVEncoderBitDepthHintKey] = output.bitDepth
        } else {
            outputSettings[AVEncoderBitRateKey] = output.aacBitrate(settings, seconds: info.duration.seconds)
        }
        // 20-bit samples travel in 24-bit words.
        let readDepth = output.bitDepth == 20 ? 24 : output.bitDepth
        let trackOutput = AVAssetReaderTrackOutput(
            track: info.track,
            outputSettings: Self.pcmSettings(channels: output.channels, bitDepth: readDepth, layout: output.layout)
        )
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false

        try await MediaTranscoder(
            reader: reader, writer: writer, pairs: [.init(output: trackOutput, input: input)],
            duration: info.duration, progress: progress
        ).run()
    }

    /// The facts about a source that decide what the result holds.
    struct Source: Equatable {
        let channels: Int
        let sampleRate: Double
        let losslessBitDepth: Int
        /// Whether the file says which speaker each channel is for.
        let hasLayout: Bool
        /// PCM, Apple Lossless, FLAC and the like, which Same keeps lossless.
        var isLossless = false

    }

    /// What the result holds. AAC stays within stereo at 48 kHz, where it
    /// is most compatible; lossless keeps the source's rate, depth and
    /// channels. Mono always downmixes.
    struct Output: Equatable {
        let channels: Int
        let sampleRate: Double
        let bitDepth: Int
        /// Passed to both sides above two channels.
        let layout: Data?

        init(_ source: Source, codec: AudioCodec, mono: Bool) {
            if codec.isLossless {
                // Surround whose layout is unknown, or wider than Apple
                // Lossless allows, folds to stereo.
                let surround = source.channels > 2 && source.hasLayout
                    ? AudioBackend.losslessLayout(channels: source.channels) : nil
                channels = mono ? 1 : surround != nil ? source.channels : min(source.channels, 2)
                sampleRate = source.sampleRate
                bitDepth = source.losslessBitDepth
                layout = channels > 2 ? surround : nil
            } else {
                channels = mono ? 1 : min(source.channels, 2)
                sampleRate = min(source.sampleRate, 48_000)
                bitDepth = 16
                layout = nil
            }
        }

        /// The chosen bitrate, or with a target size the highest the encoder
        /// allows that fits it, never above the top preset.
        func aacBitrate(_ settings: AudioSettings, seconds: Double) -> Int {
            AudioBackend.encodableBitrate(lossyBitrate(settings, seconds: seconds), sampleRate: sampleRate, channels: channels)
        }

        /// The Bitrate setting, or with a target size what the budget allows.
        func lossyBitrate(_ settings: AudioSettings, seconds: Double) -> Int {
            var requested = settings.bitrate * 1000
            if settings.usesTarget, seconds > 0 {
                let budget = Double(settings.targetSize) * 8 * 0.95 / seconds
                requested = Int(min(budget, Double(AudioSettings.bitratePresets.max()! * 1000)))
            }
            return max(requested, 32_000)
        }
    }

    private struct Info {
        let track: AVAssetTrack
        let duration: CMTime
        let source: Source

        init(_ file: URL) async throws {
            try await self.init(AVURLAsset(url: file))
        }

        init(_ asset: AVURLAsset) async throws {
            guard let audio = try await asset.loadTracks(withMediaType: .audio).first else {
                throw MediaError.noTrack("audio")
            }
            track = audio
            duration = try await asset.load(.duration)
            let descriptions = try await audio.load(.formatDescriptions)
            if let first = descriptions.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(first)?.pointee {
                var size = 0
                source = Source(
                    channels: max(1, Int(asbd.mChannelsPerFrame)),
                    sampleRate: asbd.mSampleRate > 0 ? asbd.mSampleRate : 44_100,
                    losslessBitDepth: AudioBackend.losslessBitDepth(
                        formatID: asbd.mFormatID, flags: asbd.mFormatFlags, bits: Int(asbd.mBitsPerChannel)
                    ),
                    hasLayout: CMAudioFormatDescriptionGetChannelLayout(first, sizeOut: &size) != nil,
                    isLossless: [kAudioFormatLinearPCM, kAudioFormatAppleLossless, kAudioFormatFLAC].contains(asbd.mFormatID)
                )
            } else {
                source = Source(channels: 2, sampleRate: 44_100, losslessBitDepth: 16, hasLayout: false)
            }
        }
    }
}
