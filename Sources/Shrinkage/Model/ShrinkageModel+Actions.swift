import AppKit

/// Opening, showing and copying rows, and choosing files and folders.
extension ShrinkageModel {
    func quickLook(_ ids: Set<CompactJob.ID>) {
        let urls = jobs(in: ids).map(\.url)
        guard let first = urls.first else { return }
        // Paging covers the chosen rows, or the whole list for a single row.
        quickLookItems = urls.count > 1 ? urls : arrangedJobs.map(\.url)
        quickLookItem = first
    }

    func openOriginals(_ ids: Set<CompactJob.ID>) {
        for url in jobs(in: ids).map(\.url) {
            NSWorkspace.shared.open(url)
        }
    }

    func revealOriginals(_ ids: Set<CompactJob.ID>) {
        let urls = jobs(in: ids).map(\.url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func openResults(_ ids: Set<CompactJob.ID>) {
        for url in jobs(in: ids).compactMap(\.outputURL) {
            NSWorkspace.shared.open(url)
        }
    }

    func revealResults(_ ids: Set<CompactJob.ID>) {
        let urls = jobs(in: ids).compactMap(\.outputURL)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func revealLastOutputFolder() {
        guard let folder = lastOutputFolder else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    /// One path per line, so several rows paste cleanly into a shell or a note.
    func copyPaths(_ ids: Set<CompactJob.ID>) {
        let paths = jobs(in: ids).map { $0.url.path(percentEncoded: false) }
        guard !paths.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = registry.contentTypes + [.folder]
        panel.prompt = "Add"
        panel.message = "Select files or folders to shrink"
        if panel.runModal() == .OK {
            add(urls: panel.urls)
        }
    }

    func chooseRootFolder() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose where the compacted files are written"
        if panel.runModal() == .OK {
            output.rootFolder = panel.urls.first
        }
    }
}
