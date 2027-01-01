import Foundation

/// The single JSON blob PDF Compactor 1.0 stored under `local.praxis.PDFCompactor`.
struct LegacySettings: Codable, Sendable {
    var dpi: Int?
    var colorMode: ColorMode?
    var outputFolderName: String?
    var rootFolder: URL?

    static let domain = "local.praxis.PDFCompactor"
    static let settingsKey = "compressionSettings"
    static let revealKey = "revealWhenFinished"

    func applied(to settings: PersistedSettings) -> PersistedSettings {
        var result = settings
        if let dpi { result.backends.pdf.dpi = dpi }
        if let colorMode { result.backends.pdf.colorMode = colorMode }
        if let outputFolderName { result.output.outputFolderName = outputFolderName }
        result.output.rootFolder = rootFolder
        return result
    }
}
