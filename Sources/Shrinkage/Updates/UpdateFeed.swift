import Foundation

enum UpdateFeedError: LocalizedError, Sendable {
    case badResponse(Int)
    case noArchive(String)

    var errorDescription: String? {
        switch self {
        case .badResponse(let code): "The update server answered with status \(code)."
        case .noArchive(let name): "The latest release has no \(name) to download."
        }
    }
}

/// Where releases are published. The URL can be overridden with
/// `defaults write dev.techneissa.Shrinkage updateFeedURL <url>` for testing.
struct UpdateFeed: Sendable {
    static let overrideKey = "updateFeedURL"
    static let defaultURL = AppLinks.latestRelease

    let url: URL

    static var configured: UpdateFeed {
        let override = UserDefaults.standard.string(forKey: overrideKey).flatMap(URL.init(string:))
        return UpdateFeed(url: override ?? defaultURL)
    }

    func latestRelease(session: URLSession = .shared) async throws -> GitHubRelease {
        if Self.isWebLatestURL(url) {
            return try await latestReleaseFromWebRedirect(session: session)
        }
        return try await latestReleaseFromJSON(session: session)
    }

    private func latestReleaseFromJSON(session: URLSession) async throws -> GitHubRelease {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Shrinkage", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UpdateFeedError.badResponse(http.statusCode)
        }
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    /// Reads the `302` redirect from `github.com/<owner>/<repo>/releases/latest`
    /// to `/releases/tag/<tag>`, avoiding `api.github.com`'s 60 req/hr IP limit.
    private func latestReleaseFromWebRedirect(session: URLSession) async throws -> GitHubRelease {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("Shrinkage", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let (_, response) = try await session.data(for: request, delegate: NoRedirectDelegate.shared)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateFeedError.badResponse(0)
        }
        guard (300..<400).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              let targetURL = URL(string: location, relativeTo: url)?.absoluteURL,
              let tag = Self.tag(fromReleaseURL: targetURL) else {
            throw UpdateFeedError.badResponse(http.statusCode)
        }

        let archiveName = GitHubRelease.archiveName(forTag: tag)
        let repoURL = url.deletingLastPathComponent().deletingLastPathComponent()
        let downloadURL = repoURL
            .appending(path: "releases/download")
            .appending(path: tag)
            .appending(path: archiveName)

        var head = URLRequest(url: downloadURL)
        head.httpMethod = "HEAD"
        head.setValue("Shrinkage", forHTTPHeaderField: "User-Agent")
        head.cachePolicy = .reloadIgnoringLocalCacheData
        let (_, assetResponse) = try await session.data(for: head)
        let assets: [GitHubRelease.Asset]
        if let assetHTTP = assetResponse as? HTTPURLResponse, (200..<300).contains(assetHTTP.statusCode) {
            let length = max(0, assetHTTP.expectedContentLength)
            assets = [GitHubRelease.Asset(name: archiveName, browserDownloadURL: downloadURL, size: length)]
        } else {
            assets = []
        }
        return GitHubRelease(tagName: tag, htmlURL: targetURL, body: nil, assets: assets)
    }

    static func isWebLatestURL(_ url: URL) -> Bool {
        url.host?.lowercased() == "github.com"
            && Array(url.pathComponents.suffix(2)) == ["releases", "latest"]
    }

    /// Extracts `<tag>` from `https://github.com/<owner>/<repo>/releases/tag/<tag>`.
    static func tag(fromReleaseURL url: URL) -> String? {
        let parts = url.pathComponents
        guard parts.count >= 4,
              parts[parts.count - 3] == "releases",
              parts[parts.count - 2] == "tag" else {
            return nil
        }
        let tag = parts.last ?? ""
        return tag.isEmpty ? nil : tag
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirectDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
