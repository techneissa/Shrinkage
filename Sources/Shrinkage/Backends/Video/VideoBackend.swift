import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import VideoToolbox

/// Re-encodes movies through AVFoundation, or through ffmpeg for movies
/// AVFoundation cannot open or decode. Output is always MP4.
struct VideoBackend: ShrinkageBackend {
    static let id = "video"
    static let displayName = "Video"
    static let symbol = "film"
    static let contentTypes: [UTType] = [
        .mpeg4Movie, .quickTimeMovie, UTType("com.apple.m4v-video"), UTType("public.3gpp"), UTType("public.3gpp2"),
    ].compactMap { $0 } + laterTypes + ffmpegTypes

    /// MPEG program and transport streams, AVCHD included, which older
    /// macOS releases may not read. ffmpeg reads them there.
    static let laterTypes: [UTType] = [
        "public.mpeg", "public.mpeg-2-transport-stream", "public.avchd-mpeg-2-transport-stream",
    ].compactMap { UTType($0) }

    /// Containers only ffmpeg reads. Without ffmpeg such a file is refused
    /// with a message saying how to install it. Matroska and Ogg video have
    /// no system type on every macOS release; the app imports them, and a
    /// type nothing declares is left out.
    static let ffmpegTypes: [UTType] = [
        "org.matroska.mkv", "org.webmproject.webm", "public.avi", "com.adobe.flash.video",
        "com.microsoft.windows-media-wmv", "org.xiph.ogv",
    ].compactMap { UTType($0) }
    static let defaultSettings = VideoSettings()
    static let runsAlone = true

    /// Finds ffmpeg for files AVFoundation cannot read.
    var locateFFmpeg: FFmpegLocator = FFmpeg.locate

    static func isAvailable() -> Availability { .available }

    static func estimateKey(_ settings: VideoSettings) -> String {
        "\(settings.format.rawValue)-\(settings.codec.rawValue)-\(settings.maxDimension)-\(settings.quality.rawValue)-\(settings.audio.rawValue)-\(settings.targetSize)"
    }

    @MainActor static func settingsView(_ settings: Binding<VideoSettings>) -> VideoSettingsView {
        VideoSettingsView(settings: settings)
    }

    func summary(of file: URL) async throws -> String {
        let lines: Double
        let isHDR: Bool
        let seconds: Double
        switch try await route(file) {
        case .avFoundation:
            let info = try await Info(file)
            (lines, isHDR, seconds) = (min(info.naturalSize.width, info.naturalSize.height), info.isHDR, info.duration.seconds)
        case .ffmpeg(let probe):
            let size = probe.video?.displaySize ?? .zero
            (lines, isHDR, seconds) = (min(size.width, size.height), probe.video?.isHDR == true, probe.duration)
        }
        return "\(Int(lines))p\(isHDR ? " HDR" : "") · \(CMTime.clockLabel(seconds: seconds))"
    }

    /// AVFoundation when it opens and decodes the file, otherwise ffmpeg.
    func route(_ file: URL) async throws -> MediaRoute {
        try await MediaRoute.decide(file, kind: "video", ffmpegTypes: Self.ffmpegTypes, locate: locateFFmpeg) { asset in
            let info = try await Info(asset)
            try await MediaCheck.check(asset, track: info.videoTrack, kind: "video")
        }
    }

    /// The original's own name when the result keeps its format, so a
    /// phone's .MOV stays one; otherwise MP4. See `VideoContainer`.
    func outputFileName(for file: URL, settings: VideoSettings) -> String {
        file.deletingPathExtension().lastPathComponent + "." + outputExtension(for: file, settings: settings)
    }

    func outputExtension(for file: URL, settings: VideoSettings) -> String {
        let container = container(for: file, settings: settings)
        return VideoContainer(extension: file.pathExtension) == container ? file.pathExtension : container.rawValue
    }

    /// The container the Format setting gives this file. MKV without
    /// ffmpeg falls back to MP4.
    func container(for file: URL, settings: VideoSettings) -> VideoContainer {
        let hasFFmpeg = locateFFmpeg() != nil
        switch settings.format {
        case .same: return VideoContainer.output(for: file, hasFFmpeg: hasFFmpeg)
        case .mp4: return .mp4
        case .mov: return .mov
        case .mkv: return hasFFmpeg ? .mkv : .mp4
        }
    }

    /// Tags cannot be taken out of a copy without rewriting it, so without
    /// Keep metadata the larger re-encoded result stays instead.
    static func copyOriginal(_ file: URL, to destination: URL, settings: VideoSettings) throws {
        guard settings.keepMetadata else { throw CocoaError(.featureUnsupported) }
        try FileManager.default.copyItem(at: file, to: destination)
    }

    /// Bitrate arithmetic; encoding a sample would take longer than it is worth.
    func estimate(_ file: URL, settings requested: VideoSettings) async throws -> Int64 {
        let settings = container(for: file, settings: requested).settings(requested)
        if case .ffmpeg(let probe) = try await route(file) {
            let capabilities = try await MediaRoute.tools(locateFFmpeg).capabilities()
            return try Self.ffmpegEstimate(probe, settings: settings, capabilities: capabilities)
        }
        let info = try await Info(file)
        // Nothing is written until `startWriting`, so this only answers
        // whether the sound can be copied.
        let probe = try AVAssetWriter(
            outputURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString),
            fileType: VideoContainer.output(for: file, hasFFmpeg: false).avFileType ?? .mp4
        )
        let audio = Self.audioPlan(info, settings: settings, writer: probe)
        let seconds = info.duration.seconds
        let video = settings.videoBitrate(
            for: settings.outputSize(for: info.naturalSize), frameRate: info.frameRate,
            seconds: seconds, audioBitrate: audio.bitrate
        )
        return Int64(Double(video + audio.bitrate) / 8 * seconds)
    }

    func compact(
        _ file: URL,
        to destination: URL,
        settings: VideoSettings,
        progress: @escaping ProgressHandler
    ) async throws {
        // The name was chosen by `outputFileName`, so its extension says
        // what to write. Matroska and transport streams need ffmpeg even
        // when AVFoundation reads the original.
        let container = VideoContainer(extension: destination.pathExtension) ?? .mp4
        let routed: MediaProbe? = if case .ffmpeg(let probe) = try await route(file) { probe } else { nil }
        guard routed == nil, let fileType = container.avFileType else {
            let ffmpeg = try MediaRoute.tools(locateFFmpeg)
            let probe = if let routed { routed } else { try await ffmpeg.probe(file) }
            let arguments = try Self.ffmpegArguments(
                source: file, destination: destination, probe: probe, settings: settings,
                capabilities: try await ffmpeg.capabilities()
            )
            return try await ffmpeg.convert(
                arguments: arguments, source: file, destination: destination, duration: probe.duration, progress: progress
            )
        }
        let asset = AVURLAsset(url: file)
        let info = try await Info(asset)
        try? FileManager.default.removeItem(at: destination)

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: destination, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = true
        if settings.keepMetadata {
            writer.metadata = try await asset.load(.metadata)
        }
        let audio = Self.audioPlan(info, settings: settings, writer: writer)

        let size = settings.outputSize(for: info.naturalSize)
        let bitrate = settings.videoBitrate(
            for: size, frameRate: info.frameRate, seconds: info.duration.seconds, audioBitrate: audio.bitrate
        )
        var outputSettings: [String: Any] = [
            AVVideoCodecKey: settings.codec.avCodec,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
        ]
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: Int(info.frameRate.rounded()),
        ]
        let videoOutput: AVAssetReaderOutput
        if info.isHDR && settings.keepsHDR {
            videoOutput = AVAssetReaderTrackOutput(track: info.videoTrack, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            ])
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            outputSettings[AVVideoColorPropertiesKey] = info.colorProperties
        } else if info.isHDR {
            videoOutput = Self.toneMappedOutput(info)
            outputSettings[AVVideoColorPropertiesKey] = Self.sdrColorProperties
        } else {
            videoOutput = AVAssetReaderTrackOutput(track: info.videoTrack, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
        }
        outputSettings[AVVideoCompressionPropertiesKey] = compression
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        videoInput.transform = info.transform
        videoInput.expectsMediaDataInRealTime = false
        var pairs: [MediaTranscoder.Pair] = [.init(output: videoOutput, input: videoInput)]

        if let audioTrack = info.audioTrack {
            switch audio {
            case .passthrough: pairs.append(Self.passthroughAudio(audioTrack, format: info.audioFormat))
            case .aac: pairs.append(Self.aacAudio(audioTrack))
            case .none: break
            }
        }

        try await MediaTranscoder(
            reader: reader, writer: writer, pairs: pairs, duration: info.duration, progress: progress
        ).run()
    }

    /// How the sound travels, decided the same way for the estimate and the run.
    enum AudioPlan: Equatable {
        case passthrough(bitrate: Int)
        case aac
        case none

        var bitrate: Int {
            switch self {
            case .passthrough(let bitrate): bitrate
            case .aac: VideoAudio.aacBitrate
            case .none: 0
            }
        }
    }

    /// Audio that MP4 cannot carry as it is gets re-encoded rather than
    /// failing the whole file.
    private static func audioPlan(_ info: Info, settings: VideoSettings, writer: AVAssetWriter) -> AudioPlan {
        guard info.hasAudio else { return .none }
        switch settings.audio {
        case .keep:
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: info.audioFormat)
            return writer.canAdd(input) ? .passthrough(bitrate: Int(info.audioDataRate)) : .aac
        case .aac: return .aac
        case .none: return .none
        }
    }

    private static let sdrColorProperties: [String: String] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ]

    /// Frames converted to 8-bit BT.709 by the reader itself. Naming the
    /// colour properties on the reader output makes AVFoundation tone map
    /// PQ and HLG down to SDR; a BT.709 video composition does not, it
    /// only rescales the HDR codes and tags them BT.709, which comes out
    /// dim and flat. The track output keeps the source's frame timing, and
    /// the writer applies the rotation, as it does for other files.
    private static func toneMappedOutput(_ info: Info) -> AVAssetReaderOutput {
        AVAssetReaderTrackOutput(track: info.videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            AVVideoColorPropertiesKey: sdrColorProperties,
        ])
    }

    private static func passthroughAudio(_ track: AVAssetTrack, format: CMFormatDescription?) -> MediaTranscoder.Pair {
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
        return .init(output: output, input: input)
    }

    private static func aacAudio(_ track: AVAssetTrack) -> MediaTranscoder.Pair {
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: AudioBackend.pcmSettings(channels: 2))
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: VideoAudio.aacBitrate,
        ])
        input.expectsMediaDataInRealTime = false
        return .init(output: output, input: input)
    }

    private struct Info {
        let videoTrack: AVAssetTrack
        let audioTrack: AVAssetTrack?
        let naturalSize: CGSize
        let transform: CGAffineTransform
        let frameRate: Float
        let duration: CMTime
        let audioDataRate: Float
        let audioFormat: CMFormatDescription?
        /// PQ or HLG.
        let isHDR: Bool
        /// The source's primaries, transfer function and matrix, for an
        /// HDR result to carry over.
        let colorProperties: [String: String]

        var hasAudio: Bool { audioTrack != nil }

        init(_ file: URL) async throws {
            try await self.init(AVURLAsset(url: file))
        }

        init(_ asset: AVURLAsset) async throws {
            guard let video = try await asset.loadTracks(withMediaType: .video).first else {
                throw MediaError.noTrack("video")
            }
            videoTrack = video
            let characteristics: [AVMediaCharacteristic]
            let formats: [CMFormatDescription]
            (naturalSize, transform, frameRate, characteristics, formats) = try await video.load(
                .naturalSize, .preferredTransform, .nominalFrameRate, .mediaCharacteristics, .formatDescriptions
            )
            duration = try await asset.load(.duration)
            audioTrack = try await asset.loadTracks(withMediaType: .audio).first
            if let audioTrack {
                audioDataRate = try await audioTrack.load(.estimatedDataRate)
                audioFormat = try await audioTrack.load(.formatDescriptions).first
            } else {
                audioDataRate = 0
                audioFormat = nil
            }

            func extensionValue(_ key: CFString) -> String? {
                formats.first.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) as? String }
            }
            let transfer = extensionValue(kCMFormatDescriptionExtension_TransferFunction)
            let hdrTransfers = [
                kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String,
                kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String,
            ]
            isHDR = characteristics.contains(.containsHDRVideo) || transfer.map(hdrTransfers.contains) == true
            colorProperties = [
                AVVideoColorPrimariesKey: extensionValue(kCMFormatDescriptionExtension_ColorPrimaries)
                    ?? AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: transfer.flatMap { hdrTransfers.contains($0) ? $0 : nil }
                    ?? AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: extensionValue(kCMFormatDescriptionExtension_YCbCrMatrix)
                    ?? AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
    }
}
