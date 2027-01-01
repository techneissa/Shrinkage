import SwiftUI
import UniformTypeIdentifiers

/// Type-erased backend so the model and registry can hold a mixed list.
///
/// Each closure reads the backend's own settings out of the shared
/// `BackendSettings` value through the key path given at construction.
struct AnyBackend: Identifiable, Sendable {
    let id: String
    let displayName: String
    let symbol: String
    let contentTypes: [UTType]
    let runsAlone: Bool
    let quickEdits: [QuickEdit<BackendSettings>]
    let availability: @Sendable () -> Availability
    let estimateKey: @Sendable (BackendSettings) -> String
    let copyOriginal: @Sendable (URL, URL, BackendSettings) throws -> Void
    let summary: @Sendable (URL) async throws -> String
    let outputFileName: @Sendable (URL, BackendSettings) -> String
    let settingsLine: @Sendable (URL, String, BackendSettings) -> [String]
    let estimate: @Sendable (URL, BackendSettings) async throws -> Int64
    let compact: @Sendable (URL, URL, BackendSettings, @escaping ProgressHandler) async throws -> Void
    let settingsView: @MainActor @Sendable (Binding<BackendSettings>) -> AnyView

    init<B: ShrinkageBackend>(_ backend: B, settings keyPath: WritableKeyPath<BackendSettings, B.Settings> & Sendable) {
        id = B.id
        displayName = B.displayName
        symbol = B.symbol
        contentTypes = B.contentTypes
        runsAlone = B.runsAlone
        quickEdits = B.quickEdits.map { $0.reaching(through: keyPath) }
        availability = { B.isAvailable() }
        estimateKey = { B.estimateKey($0[keyPath: keyPath]) }
        copyOriginal = { try B.copyOriginal($0, to: $1, settings: $2[keyPath: keyPath]) }
        summary = { try await backend.summary(of: $0) }
        outputFileName = { backend.outputFileName(for: $0, settings: $1[keyPath: keyPath]) }
        settingsLine = { backend.settingsLine(for: $0, info: $1, settings: $2[keyPath: keyPath]) }
        estimate = { try await backend.estimate($0, settings: $1[keyPath: keyPath]) }
        compact = { try await backend.compact($0, to: $1, settings: $2[keyPath: keyPath], progress: $3) }
        settingsView = { all in
            AnyView(B.settingsView(all[dynamicMember: keyPath]))
        }
    }

    func accepts(_ type: UTType) -> Bool {
        contentTypes.contains { type.conforms(to: $0) }
    }
}
