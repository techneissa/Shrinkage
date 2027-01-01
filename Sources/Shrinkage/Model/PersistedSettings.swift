import Foundation

struct PersistedSettings: Equatable, Sendable {
    var backends = BackendSettings()
    var output = OutputSettings()
    var revealWhenFinished = false
    var grouping = JobGrouping.none
    var sort: JobSort?
    var collapsedGroups: Set<String> = []
    /// The saved root folder when its volume is not mounted. `output` goes
    /// without it this session, but it stays saved so it comes back.
    var offlineRootFolder: URL?
}
