import Foundation

/// Every address the app opens or fetches. Nothing else spells out a URL.
enum AppLinks {
    static let repository = URL(string: "https://github.com/techneissa/Shrinkage")!
    static let releases = repository.appending(path: "releases")
    /// Redirects to `/releases/tag/<tag>` without hitting `api.github.com` IP rate limits.
    static let latestRelease = releases.appending(path: "latest")
    static let kofi = URL(string: "https://ko-fi.com/P3E528MZS0")!
}
