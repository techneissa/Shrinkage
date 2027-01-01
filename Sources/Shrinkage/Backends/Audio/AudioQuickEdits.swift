import Foundation

extension AudioBackend {
    static var quickEdits: [QuickEdit<AudioSettings>] {
        [
            .choice("Target Size", \.targetSize, AudioSettings.targetPresets, label: TargetSize.label),
            .choice("Format", \.format, availableFormats, label: \.label),
            .choice("Bitrate", \.bitrate, AudioSettings.bitratePresets) { "\($0) kbps" },
            .toggle("Mono", \.mono),
            .toggle("Keep Metadata", \.keepMetadata),
        ]
    }
}
