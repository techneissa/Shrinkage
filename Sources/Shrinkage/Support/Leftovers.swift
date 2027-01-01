import Foundation

/// Clears files a crash or a forced quit left behind: sample renders and
/// unpacked documents in the scratch folder, and half-written results in
/// output folders. Only items older than an hour are touched, so a second
/// copy of the app that is working right now keeps its files.
enum Leftovers {
    /// Results are written under this name first, then renamed into place.
    static let stagingPrefix = ".shrinking-"
    static let minimumAge: TimeInterval = 60 * 60

    /// Called once at launch.
    static func sweepScratch() {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "Shrinkage", directoryHint: .isDirectory)
        let kinds = (try? FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)) ?? []
        for kind in kinds {
            removeOld(in: kind) { _ in true }
        }
    }

    /// Called once per output folder in a run, before the first result.
    static func sweepStaging(in folder: URL) {
        removeOld(in: folder) { $0.lastPathComponent.hasPrefix(stagingPrefix) }
    }

    private static func removeOld(in folder: URL, where matches: (URL) -> Bool) {
        let fileManager = FileManager.default
        let items = (try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        let cutoff = Date().addingTimeInterval(-minimumAge)
        for item in items where matches(item) {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff {
                try? fileManager.removeItem(at: item)
            }
        }
    }
}
