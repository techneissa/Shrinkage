import SwiftUI

struct VideoSettingsView: View {
    @Binding var settings: VideoSettings

    var body: some View {
        TargetSizeField(
            bytes: $settings.targetSize,
            presets: VideoSettings.targetPresets,
            method: "Lowers the bitrate to fit."
        )

        SettingField(
            title: "Format",
            symbol: "doc.badge.gearshape",
            inline: true,
            info: "Same keeps each file's type. MP4 plays everywhere."
        ) {
            SegmentedChoice(
                selection: $settings.format,
                options: formats,
                label: \.label,
                accessibilityLabel: "Format"
            )
            .frame(width: SettingLayout.segmentWidth)
        }
        .help("Same keeps each file's format where the Mac can write it: MOV, MP4, M4V, and with ffmpeg MKV and MPEG-TS. Others become MP4. Pick one to convert.")

        SettingField(
            title: "Codec",
            symbol: "film.stack",
            inline: true,
            info: "HEVC is smaller. H.264 plays everywhere."
        ) {
            SegmentedChoice(
                selection: $settings.codec,
                options: VideoCodec.allCases,
                label: \.label,
                accessibilityLabel: "Codec"
            )
            .frame(width: SettingLayout.segmentWidth)
        }
        .help("HEVC is smaller; H.264 plays everywhere.")

        SettingField(
            title: "Resolution",
            symbol: "arrow.left.and.right.square",
            info: "Pixels on the shorter side, as in 1080p. Never scales up."
        ) {
            SegmentedChoice(
                selection: $settings.maxDimension,
                options: VideoSettings.dimensionPresets,
                label: VideoSettings.dimensionLabel,
                accessibilityLabel: "Resolution"
            )
        }
        .help("Lines on the shorter side, as in 1080p. Smaller videos are never scaled up.")

        SettingField(
            title: "Quality",
            symbol: "dial.medium",
            inline: true,
            info: "Higher looks better but is larger."
        ) {
            SegmentedChoice(
                selection: $settings.quality,
                options: VideoQuality.allCases,
                label: \.label,
                accessibilityLabel: "Quality"
            )
            .frame(width: SettingLayout.segmentWidth)
            .disabled(settings.targetSize != TargetSize.off)
        }

        SettingField(
            title: "HDR",
            symbol: "sun.max",
            inline: true,
            info: "Keep HDR (needs HEVC), or convert to SDR for older screens."
        ) {
            SegmentedChoice(
                selection: hdr,
                options: VideoHDR.allCases,
                label: \.label,
                accessibilityLabel: "HDR"
            )
            .frame(width: SettingLayout.segmentWidth)
            .disabled(settings.codec == .h264)
        }
        .help("HDR needs HEVC. SDR suits older screens.")

        SettingField(
            title: "Audio",
            symbol: "speaker.wave.2",
            inline: true,
            info: "Keep the sound as is, re-encode it to AAC, or remove it."
        ) {
            SegmentedChoice(
                selection: $settings.audio,
                options: VideoAudio.allCases,
                label: \.label,
                accessibilityLabel: "Audio"
            )
            .frame(width: SettingLayout.segmentWidth)
        }
        .help("AAC re-encodes at 96 kbps.")

        KeepMetadataField(isOn: $settings.keepMetadata, help: "Recording date, location, camera and title.")
    }

    /// H.264 always gives SDR, so the choice reads SDR while it is picked;
    /// the stored choice comes back with HEVC.
    private var hdr: Binding<VideoHDR> {
        Binding(
            get: { settings.codec == .h264 ? .sdr : settings.hdr },
            set: { settings.hdr = $0 }
        )
    }

    /// The formats this Mac writes, and the chosen one even if it no longer can.
    private var formats: [VideoFormat] {
        let available = VideoFormat.available(hasFFmpeg: FFmpeg.locate() != nil)
        return available.contains(settings.format) ? available : available + [settings.format]
    }
}
