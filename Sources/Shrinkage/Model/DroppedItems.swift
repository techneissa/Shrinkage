import Foundation

/// What a drop, an open or a Quick Action hands the app, sorted into files
/// to add and files to refuse. Folders are searched all the way down.
struct DroppedItems: Sendable {
    var accepted: [(url: URL, backend: AnyBackend)] = []
    /// Files named directly that no backend handles.
    var refused: [String] = []
    /// Files the app has no permission to read.
    var unreadable: [String] = []
    /// Files found inside dropped folders that no backend handles. Counted
    /// rather than listed, since a folder can hold thousands.
    var skippedInFolders = 0

    /// Reads the file system, so call it off the main actor. Hidden files
    /// are ignored, packages such as a Keynote document count as one file,
    /// and folders named like the output folder are skipped so earlier
    /// results are not shrunk again.
    static func collect(_ urls: [URL], registry: BackendRegistry, skippingFoldersNamed outputFolder: String?) -> DroppedItems {
        var items = DroppedItems()
        for url in urls {
            guard isFolder(url, registry: registry) else {
                if !FileManager.default.isReadableFile(atPath: url.path) {
                    items.unreadable.append(url.lastPathComponent)
                } else if let backend = registry.backend(for: url) {
                    items.accepted.append((url, backend))
                } else {
                    items.refused.append(url.lastPathComponent)
                }
                continue
            }
            let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
            guard let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }

            var found: [(URL, AnyBackend)] = []
            for case let file as URL in enumerator {
                if isFolder(file, registry: registry) {
                    if file.lastPathComponent == outputFolder { enumerator.skipDescendants() }
                    continue
                }
                if DroppedItems.isDirectory(file) { enumerator.skipDescendants() }
                guard let backend = registry.backend(for: file) else {
                    items.skippedInFolders += 1
                    continue
                }
                if !FileManager.default.isReadableFile(atPath: file.path) {
                    items.unreadable.append(file.lastPathComponent)
                } else {
                    found.append((file, backend))
                }
            }
            // Finder order, so "Scan 2" comes before "Scan 10".
            found.sort { $0.0.path.localizedStandardCompare($1.0.path) == .orderedAscending }
            items.accepted.append(contentsOf: found.map { (url: $0.0, backend: $0.1) })
        }
        return items
    }

    /// A plain folder. A package is a folder on disk but a file to the user,
    /// and so is a folder named like a document a backend handles, such as
    /// "Deck.key" on a Mac without Keynote to declare it a package.
    static func isFolder(_ url: URL, registry: BackendRegistry) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        guard values?.isDirectory == true, values?.isPackage != true else { return false }
        return registry.backend(forExtensionOf: url) == nil
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}
