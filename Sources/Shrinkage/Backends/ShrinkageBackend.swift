import SwiftUI
import UniformTypeIdentifiers

/// Reports how far one file is, from 0 to 1. Called from any thread.
typealias ProgressHandler = @Sendable (Double) -> Void

/// One file type family the app knows how to shrink.
///
/// Every backend owns its settings type and its settings view. Output location,
/// collision handling and persistence are shared and never appear here.
protocol ShrinkageBackend: Sendable {
    associatedtype Settings: Codable & Equatable & Sendable
    associatedtype SettingsView: View

    static var id: String { get }
    static var displayName: String { get }
    /// SF Symbol shown next to the display name in the settings card.
    static var symbol: String { get }
    static var contentTypes: [UTType] { get }
    static var defaultSettings: Settings { get }

    static func isAvailable() -> Availability

    /// Only the parts of `settings` that change the predicted size. Editing
    /// anything else must not re-sample files.
    static func estimateKey(_ settings: Settings) -> String

    /// Writes the original at `destination`, to stand in for a result that
    /// came out larger. Defaults to a plain copy; a backend changes it when a
    /// copy would undo something the user asked for, such as stripping GPS.
    static func copyOriginal(_ file: URL, to destination: URL, settings: Settings) throws

    /// True for kinds that already use the whole machine, such as video on
    /// the hardware encoder. Their files run one at a time; other files
    /// share the run in parallel.
    static var runsAlone: Bool { get }

    /// Settings the list's context menu offers, so selected rows can be
    /// changed without the settings card.
    static var quickEdits: [QuickEdit<Settings>] { get }

    @MainActor static func settingsView(_ settings: Binding<Settings>) -> SettingsView

    /// Validates the file and returns a short description for the list, such as
    /// a page count or pixel dimensions.
    func summary(of file: URL) async throws -> String

    /// File name of the result. Defaults to the source name.
    func outputFileName(for file: URL, settings: Settings) -> String

    /// A few short words for the row under the file's name, such as "JPEG",
    /// "80%" and "2048 px": only what decides the result. `info` is the
    /// row's Info text, which says, for example, whether a video is HDR.
    func settingsLine(for file: URL, info: String, settings: Settings) -> [String]

    func estimate(_ file: URL, settings: Settings) async throws -> Int64
    func compact(_ file: URL, to destination: URL, settings: Settings, progress: @escaping ProgressHandler) async throws
}

extension ShrinkageBackend {
    static func copyOriginal(_ file: URL, to destination: URL, settings: Settings) throws {
        try FileManager.default.copyItem(at: file, to: destination)
    }

    static var runsAlone: Bool { false }

    static var quickEdits: [QuickEdit<Settings>] { [] }

    func outputFileName(for file: URL, settings: Settings) -> String {
        file.lastPathComponent
    }

    func settingsLine(for file: URL, info: String, settings: Settings) -> [String] {
        []
    }

    func compact(_ file: URL, to destination: URL, settings: Settings) async throws {
        try await compact(file, to: destination, settings: settings, progress: { _ in })
    }
}
