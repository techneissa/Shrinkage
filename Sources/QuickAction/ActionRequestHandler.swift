import AppKit
import OSLog
import UniformTypeIdentifiers

/// Finder's "Shrink with Shrinkage" Quick Action. It collects the files and
/// folders Finder hands it and opens them in Shrinkage.
final class ActionRequestHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let request = Request(context: context)
        let providers = (context.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let group = DispatchGroup()
        for provider in providers {
            let types = provider.registeredTypeIdentifiers
            guard let type = types.first(where: { $0 == UTType.fileURL.identifier })
                ?? types.first(where: { UTType($0)?.conforms(to: .item) == true })
            else { continue }
            group.enter()
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, error in
                if let url = item as? URL {
                    request.add(url)
                } else if let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) {
                    request.add(url)
                } else if let error {
                    Request.log.error("Could not load \(type, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            request.finish()
        }
    }
}

private final class Request: @unchecked Sendable {
    static let log = Logger(subsystem: "dev.techneissa.Shrinkage.quick-action", category: "request")

    private let context: NSExtensionContext
    private let lock = NSLock()
    private var urls: [URL] = []

    init(context: NSExtensionContext) {
        self.context = context
    }

    func add(_ url: URL) {
        guard url.isFileURL else { return }
        lock.withLock { urls.append(url) }
    }

    /// Shrinkage.app is three folders up from Contents/PlugIns/<this>.appex.
    func finish() {
        let found = lock.withLock { urls }
        Self.log.info("Opening \(found.count) item(s) in Shrinkage")
        if !found.isEmpty {
            let app = Bundle.main.bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open(found, withApplicationAt: app, configuration: configuration) { _, error in
                if let error {
                    Request.log.error("Shrinkage did not open: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        context.completeRequest(returningItems: nil)
    }
}
