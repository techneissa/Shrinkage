import Foundation

/// The parts of a GitHub release the updater needs.
struct GitHubRelease: Codable, Equatable, Sendable {
    struct Asset: Codable, Equatable, Sendable {
        let name: String
        let browserDownloadURL: URL
        let size: Int64

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    let tagName: String
    let htmlURL: URL
    let body: String?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case body
        case assets
    }

    var version: AppVersion? { AppVersion(tagName) }

    /// `Shrinkage-1.2.3.zip` for tag `v1.2.3`, as `scripts/release.sh` names it.
    static func archiveName(forTag tag: String) -> String {
        let version = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        return "Shrinkage-\(version).zip"
    }

    /// The app zip for this release's tag. A zip named for another version
    /// is not taken, so a mislabeled upload cannot be installed by accident.
    var appArchive: Asset? {
        guard version != nil else { return nil }
        let expected = Self.archiveName(forTag: tagName)
        return assets.first { $0.name == expected }
    }
}
