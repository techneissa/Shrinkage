import Foundation

extension VideoBackend {
    /// "HEVC · 1080p · Medium". The resolution appears only when the clip
    /// is larger, since nothing is scaled up; "SDR" only for an HDR clip
    /// that will lose its HDR; the sound only when it is not kept as it is.
    func settingsLine(for file: URL, info: String, settings requested: VideoSettings) -> [String] {
        let container = container(for: file, settings: requested)
        let settings = container.settings(requested)
        var parts = [settings.codec.label]
        // A chosen format by name; with Same, "AVI → MP4" when the Mac
        // cannot write the original's format, and the same when a chosen
        // MKV cannot be written.
        let chosen: VideoContainer? = switch requested.format {
        case .same: nil
        case .mp4: .mp4
        case .mov: .mov
        case .mkv: .mkv
        }
        if let chosen, chosen == container {
            parts.append(requested.format.label)
        } else if let change = FormatChange.token(from: file, to: outputExtension(for: file, settings: requested)) {
            parts.append(change)
        }
        // The Info text starts with the clip's own lines, as in "2160p · 0:30".
        let lines = Int(info.prefix { $0.isNumber }) ?? .max
        if settings.maxDimension > 0, lines > settings.maxDimension {
            parts.append(VideoSettings.dimensionLabel(settings.maxDimension))
        }
        parts.append(TargetSize.token(settings.targetSize) ?? settings.quality.label)
        if info.contains("HDR"), !settings.keepsHDR {
            parts.append(VideoHDR.sdr.label)
        }
        switch settings.audio {
        case .keep: break
        case .aac: parts.append("AAC audio")
        case .none: parts.append("No audio")
        }
        if !settings.keepMetadata {
            parts.append("No metadata")
        }
        return parts
    }
}
