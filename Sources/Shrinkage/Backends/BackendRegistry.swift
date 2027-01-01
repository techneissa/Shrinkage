import Foundation
import UniformTypeIdentifiers

/// Picks the backend for a file by its uniform type. Files that match no
/// backend are refused by the caller with a message; they are never dropped silently.
struct BackendRegistry: Sendable {
    let backends: [AnyBackend]

    static let shared = BackendRegistry(backends: [
        AnyBackend(PDFBackend(), settings: \.pdf),
        AnyBackend(ImageBackend(), settings: \.image),
        AnyBackend(VideoBackend(), settings: \.video),
        AnyBackend(AudioBackend(), settings: \.audio),
        AnyBackend(DocumentBackend(), settings: \.document),
    ])

    var contentTypes: [UTType] { backends.flatMap(\.contentTypes) }

    func backend(id: String) -> AnyBackend? {
        backends.first { $0.id == id }
    }

    func backend(for url: URL) -> AnyBackend? {
        if let type = Self.contentType(of: url), let backend = backends.first(where: { $0.accepts(type) }) {
            return backend
        }
        return backend(forExtensionOf: url)
    }

    /// Goes by the name alone. A document package such as "Deck.key" reads
    /// as a plain folder on a Mac with no app that declares the type.
    func backend(forExtensionOf url: URL) -> AnyBackend? {
        guard !url.pathExtension.isEmpty, let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        return backends.first { $0.accepts(type) }
    }

    static func contentType(of url: URL) -> UTType? {
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return type
        }
        return UTType(filenameExtension: url.pathExtension)
    }
}
