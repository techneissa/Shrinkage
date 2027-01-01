import Foundation

/// Every address the app opens or fetches. Nothing else spells out a URL.
enum AppLinks {
    static let repository = URL(string: "https://github.com/techneissa/Shrinkage")!
    static let releases = repository.appending(path: "releases")
    /// The GitHub API answer that `UpdateFeed` reads.
    static let latestRelease = URL(string: "https://api.github.com/repos/techneissa/Shrinkage/releases/latest")!
    static let kofi = URL(string: "https://ko-fi.com/P3E528MZS0")!
}
