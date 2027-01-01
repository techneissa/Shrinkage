import Foundation

/// One settings value per backend. Decoding tolerates missing keys so adding
/// a backend never invalidates settings saved by an older build.
struct BackendSettings: Codable, Equatable, Sendable {
    var pdf: PDFSettings = PDFBackend.defaultSettings
    var image: ImageSettings = ImageBackend.defaultSettings
    var video: VideoSettings = VideoBackend.defaultSettings
    var audio: AudioSettings = AudioBackend.defaultSettings
    var document: DocumentSettings = DocumentBackend.defaultSettings

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pdf = try container.decodeIfPresent(PDFSettings.self, forKey: .pdf) ?? PDFBackend.defaultSettings
        image = try container.decodeIfPresent(ImageSettings.self, forKey: .image) ?? ImageBackend.defaultSettings
        video = try container.decodeIfPresent(VideoSettings.self, forKey: .video) ?? VideoBackend.defaultSettings
        audio = try container.decodeIfPresent(AudioSettings.self, forKey: .audio) ?? AudioBackend.defaultSettings
        document = try container.decodeIfPresent(DocumentSettings.self, forKey: .document) ?? DocumentBackend.defaultSettings
    }

    /// Whether results of the kind `backendID` names keep the original's
    /// metadata and file dates. Documents always do: only their pictures
    /// are rewritten.
    func keepsMetadata(for backendID: String) -> Bool {
        switch backendID {
        case PDFBackend.id: pdf.keepMetadata
        case ImageBackend.id: image.keepMetadata
        case VideoBackend.id: video.keepMetadata
        case AudioBackend.id: audio.keepMetadata
        default: true
        }
    }

    /// The target size of the kind `backendID` names, or `TargetSize.off`.
    func targetSize(for backendID: String) -> Int64 {
        switch backendID {
        case PDFBackend.id: pdf.targetSize
        case ImageBackend.id: image.targetSize
        case VideoBackend.id: video.targetSize
        case AudioBackend.id: audio.format.isLossless ? TargetSize.off : audio.targetSize
        case DocumentBackend.id: document.targetSize
        default: TargetSize.off
        }
    }

    /// These settings with every field that differs between `before` and
    /// `after` taken from `after`. Editing several rows at once then changes
    /// only the field that was touched, and each row keeps its other values.
    func applying(changesFrom before: BackendSettings, to after: BackendSettings) -> BackendSettings {
        guard
            let own = Self.jsonObject(self),
            let old = Self.jsonObject(before),
            let new = Self.jsonObject(after),
            let data = try? JSONSerialization.data(withJSONObject: Self.merge(own, old, new)),
            let merged = try? JSONDecoder().decode(BackendSettings.self, from: data)
        else { return after }
        return merged
    }

    private static func jsonObject(_ settings: BackendSettings) -> Any? {
        (try? JSONEncoder().encode(settings)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    /// Walks the three JSON trees together. A leaf comes from `new` when it
    /// changed between `old` and `new`, and from `own` otherwise.
    private static func merge(_ own: Any, _ old: Any, _ new: Any) -> Any {
        guard
            let ownFields = own as? [String: Any],
            let oldFields = old as? [String: Any],
            let newFields = new as? [String: Any]
        else {
            return (old as? NSObject)?.isEqual(new) == true ? own : new
        }
        var result = ownFields
        for (key, value) in newFields {
            result[key] = merge(ownFields[key] ?? value, oldFields[key] ?? NSNull(), value)
        }
        return result
    }
}
