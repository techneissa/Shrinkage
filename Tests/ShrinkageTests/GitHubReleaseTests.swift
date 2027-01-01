import Foundation
import Testing
@testable import Shrinkage

struct GitHubReleaseTests {
    private let json = """
    {
      "tag_name": "v1.1.0",
      "html_url": "https://github.com/techneissa/Shrinkage/releases/tag/v1.1.0",
      "body": "Fixes",
      "assets": [
        { "name": "Source.zip", "browser_download_url": "https://example.com/src.zip", "size": 10 },
        { "name": "Shrinkage-1.1.0.zip", "browser_download_url": "https://example.com/app.zip", "size": 123 }
      ],
      "draft": false
    }
    """

    @Test func decodesAndPicksAppArchive() throws {
        let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
        #expect(release.version == AppVersion("1.1.0"))
        #expect(release.appArchive?.name == "Shrinkage-1.1.0.zip")
        #expect(release.appArchive?.size == 123)
        #expect(release.htmlURL.host == "github.com")
    }

    private func release(tag: String, assets: [String]) -> GitHubRelease {
        GitHubRelease(
            tagName: tag,
            htmlURL: URL(string: "https://github.com/techneissa/Shrinkage/releases/tag/\(tag)")!,
            body: nil,
            assets: assets.map { .init(name: $0, browserDownloadURL: URL(string: "https://example.com/\($0)")!, size: 1) }
        )
    }

    @Test func archiveForAnotherVersionIsNotTaken() {
        #expect(release(tag: "v1.2.3", assets: ["Shrinkage-1.2.2.zip", "Shrinkage.zip", "Shrinkage-1.2.3.dmg"]).appArchive == nil)
        #expect(release(tag: "nightly", assets: ["Shrinkage-nightly.zip"]).appArchive == nil)
        #expect(release(tag: "nightly", assets: []).version == nil)
    }

    @Test func extractsTagFromGitHubWebReleaseRedirect() {
        let latest = URL(string: "https://github.com/techneissa/Shrinkage/releases/latest")!
        let api = URL(string: "https://api.github.com/repos/techneissa/Shrinkage/releases/latest")!
        #expect(UpdateFeed.isWebLatestURL(latest))
        #expect(!UpdateFeed.isWebLatestURL(api))

        let tagURL = URL(string: "https://github.com/techneissa/Shrinkage/releases/tag/v1.1.2")!
        #expect(UpdateFeed.tag(fromReleaseURL: tagURL) == "v1.1.2")
        #expect(UpdateFeed.tag(fromReleaseURL: latest) == nil)
    }
}
