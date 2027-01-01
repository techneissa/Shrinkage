import SwiftUI

struct AudioSettingsView: View {
    @Binding var settings: AudioSettings

    var body: some View {
        // Lossless cannot trade quality for size, so it wins over a target.
        TargetSizeField(
            bytes: $settings.targetSize,
            presets: AudioSettings.targetPresets,
            method: "Lowers the bitrate to fit. Not available for lossless formats.",
            isDisabled: settings.format.isLossless
        )

        // Every choice in one row, as the other settings show theirs.
        SettingField(
            title: "Format",
            symbol: "doc.badge.gearshape",
            info: "Same keeps each file's format. FLAC and ALAC are lossless but larger."
        ) {
            SegmentedChoice(
                selection: $settings.format,
                options: formats,
                label: \.shortLabel,
                accessibilityLabel: "Format"
            )
        }
        .help("Same keeps each file's format and kind of compression where the Mac can write it: MP3 stays MP3, FLAC stays FLAC. Pick another to convert. ALAC is Apple Lossless.")

        SettingField(
            title: "Bitrate",
            symbol: "waveform",
            info: "Lower is smaller. 128 kbps suits music, 64 kbps speech."
        ) {
            SegmentedChoice(
                selection: $settings.bitrate,
                options: AudioSettings.bitratePresets,
                label: { "\($0) kbps" },
                accessibilityLabel: "Bitrate"
            )
            .disabled(settings.format.isLossless || settings.usesTarget)
        }

        SettingField(
            title: "Mono",
            symbol: "speaker",
            inline: true,
            info: "One channel. Good for voice, smaller file."
        ) {
            Toggle("Mono", isOn: $settings.mono)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .help("Halves the size of voice recordings.")

        KeepMetadataField(isOn: $settings.keepMetadata, help: "Title, artist, album, track number, cover art and chapters.")
    }

    /// The formats this Mac writes, and the chosen one even if it no longer can.
    private var formats: [AudioFormat] {
        let available = AudioBackend.availableFormats
        return available.contains(settings.format) ? available : available + [settings.format]
    }
}
