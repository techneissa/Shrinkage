import Foundation

extension Notification.Name {
    static let openFiles = Notification.Name("dev.techneissa.Shrinkage.openFiles")
}

/// Files delivered by Finder before the window exists. `ContentView` drains it
/// both on the notification and in `.task`, so a cold launch loses nothing.
@MainActor
enum PendingOpen {
    /// Files to list.
    static var urls: [URL] = []
    /// Files to list and shrink straight away, from the Quick Action.
    static var shrinkURLs: [URL] = []

    static func drain() -> (add: [URL], shrink: [URL]) {
        defer {
            urls.removeAll()
            shrinkURLs.removeAll()
        }
        return (urls, shrinkURLs)
    }
}
