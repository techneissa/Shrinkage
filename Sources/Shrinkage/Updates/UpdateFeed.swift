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
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UpdateFeedError.badResponse(http.statusCode)
        }
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }
}
