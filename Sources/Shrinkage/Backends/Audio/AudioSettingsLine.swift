import Foundation

extension AudioBackend {
    /// "MP3 128 kbps · Mono", "Apple Lossless" or "FLAC", then "WAV → M4A"
    /// when the result cannot be what was asked: with Same, the original's
    /// format; otherwise the chosen one. A target size replaces the
    /// bitrate, since it picks one.
    func settingsLine(for file: URL, info: String, settings: AudioSettings) -> [String] {
        let target = target(for: file, settings: settings)
        var parts: [String]
        if target.codec.isLossless {
            parts = [target.codec.label]
        } else {
            let rate = TargetSize.token(settings.targetSize) ?? "\(settings.bitrate) kbps"
            parts = ["\(target.codec.label) \(rate)"]
        }
        let forced = settings.format == .same || settings.format.codec != target.codec
        if forced, let change = FormatChange.token(from: file, to: outputExtension(for: file, container: target.container)) {
            parts.append(change)
        }
        if settings.mono {
            parts.append("Mono")
        }
        if !settings.keepMetadata {
            parts.append("No metadata")
        }
        return parts
    }
}
