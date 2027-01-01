import Foundation

extension VideoBackend {
    static var quickEdits: [QuickEdit<VideoSettings>] {
        [
            .choice("Target Size", \.targetSize, VideoSettings.targetPresets, label: TargetSize.label),
            .choice("Format", \.format, VideoFormat.available(hasFFmpeg: FFmpeg.locate() != nil), label: \.label),
            .choice("Codec", \.codec, VideoCodec.allCases, label: \.label),
            .choice("Resolution", \.maxDimension, VideoSettings.dimensionPresets, label: VideoSettings.dimensionLabel),
            .choice("Quality", \.quality, VideoQuality.allCases, label: \.label),
            .choice("HDR", \.hdr, VideoHDR.allCases, label: \.label),
            .choice("Audio", \.audio, VideoAudio.allCases, label: \.label),
            .toggle("Keep Metadata", \.keepMetadata),
        ]
    }
}
