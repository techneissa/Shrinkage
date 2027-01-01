import Foundation

/// Where results go. Shared by every backend.
struct OutputSettings: Codable, Equatable, Sendable {
    static let defaultFolderName = "compact"
    /// Added to a result's name when it is written beside its original, so it
    /// never takes the original's name: "photo.jpg" becomes "photo-shrunk.jpg".
    static let besideSuffix = "-shrunk"
    /// A run this large that writes beside the originals asks first.
    static let besideWarningCount = 5

    /// An empty name writes each result straight into its parent folder,
    /// with `besideSuffix` added, instead of into a subfolder.
    var outputFolderName: String = OutputSettings.defaultFolderName
    /// `nil` writes a folder beside each original; otherwise one flat folder here.
    var rootFolder: URL?
    /// Puts each result in a subfolder named after its file type, such as
    /// `compact/pdf/` or `compact/jpg/`.
    var groupsByType = false

    init() {}

    /// Tolerates keys missing from settings saved by an older build.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        outputFolderName = try container.decodeIfPresent(String.self, forKey: .outputFolderName)
            ?? Self.defaultFolderName
        rootFolder = try container.decodeIfPresent(URL.self, forKey: .rootFolder)
        groupsByType = try container.decodeIfPresent(Bool.self, forKey: .groupsByType) ?? false
    }

    /// The subfolder results go into, or nil when the name is blank.
    var sanitizedFolderName: String? {
        let trimmed = outputFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.replacingOccurrences(of: "/", with: "-")
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Results share a folder with other files, so one already there is
    /// never replaced.
    var writesWithoutSubfolder: Bool { sanitizedFolderName == nil }

    /// Results land in the same folder as their originals.
    var writesBesideOriginals: Bool { writesWithoutSubfolder && rootFolder == nil }

    func destination(for file: URL, named fileName: String) -> URL {
        let parent = rootFolder?.standardizedFileURL ?? file.deletingLastPathComponent()
        guard let subfolder = sanitizedFolderName else {
            return parent.appending(path: Self.suffixed(fileName))
        }
        var folder = parent.appending(path: subfolder, directoryHint: .isDirectory)
        if groupsByType {
            folder = folder.appending(path: Self.typeFolderName(for: fileName), directoryHint: .isDirectory)
        }
        return folder.appending(path: fileName)
    }

    /// "photo.jpg" becomes "photo-shrunk.jpg"; a name without an extension
    /// gets the suffix at its end.
    static func suffixed(_ fileName: String) -> String {
        let name = URL(filePath: fileName)
        let ext = name.pathExtension
        let stem = name.deletingPathExtension().lastPathComponent
        return ext.isEmpty ? stem + besideSuffix : "\(stem)\(besideSuffix).\(ext)"
    }

    /// The subfolder for a result: its extension in lowercase, or "other"
    /// when it has none.
    static func typeFolderName(for fileName: String) -> String {
        let ext = URL(filePath: fileName).pathExtension.lowercased()
        return ext.isEmpty ? "other" : ext
    }
}
