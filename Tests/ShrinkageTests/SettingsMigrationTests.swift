import Foundation
import Testing
@testable import Shrinkage

@MainActor
struct SettingsMigrationTests {
    private func makeDefaults() -> UserDefaults {
        let name = "dev.techneissa.ShrinkageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func legacyDefaults(dpi: Int, color: String, folder: String, reveal: Bool) -> UserDefaults {
        let legacy = makeDefaults()
        let json = #"{"rootFolder":"file:///","colorMode":"\#(color)","outputFolderName":"\#(folder)","dpi":\#(dpi)}"#
        legacy.set(Data(json.utf8), forKey: LegacySettings.settingsKey)
        legacy.set(reveal, forKey: LegacySettings.revealKey)
        return legacy
    }

    @Test func migratesLegacyValuesOnce() {
        let defaults = makeDefaults()
        let legacy = legacyDefaults(dpi: 300, color: "grayscale", folder: "tiny", reveal: true)
        let store = SettingsStore(defaults: defaults, legacy: legacy)

        let loaded = store.load()
        #expect(loaded.backends.pdf.dpi == 300)
        #expect(loaded.backends.pdf.colorMode == .grayscale)
        #expect(loaded.output.outputFolderName == "tiny")
        #expect(loaded.output.rootFolder == URL(string: "file:///"))
        #expect(loaded.revealWhenFinished == true)
        #expect(loaded.backends.image == ImageSettings())
        #expect(defaults.bool(forKey: SettingsStore.migratedKey))

        // The old domain is never read again, even if it changes.
        legacy.set(Data(#"{"dpi":72}"#.utf8), forKey: LegacySettings.settingsKey)
        #expect(store.load().backends.pdf.dpi == 300)
    }

    @Test func copiesShrinkageEraSettingsVerbatim() {
        let defaults = makeDefaults()
        let previous = makeDefaults()
        let legacy = legacyDefaults(dpi: 300, color: "grayscale", folder: "old", reveal: false)
        var backends = BackendSettings()
        backends.image.quality = 0.55
        previous.set(try! JSONEncoder().encode(backends), forKey: SettingsStore.backendsKey)
        previous.set(true, forKey: SettingsStore.revealKey)

        let store = SettingsStore(defaults: defaults, legacy: legacy, previous: previous)
        let loaded = store.load()
        #expect(loaded.backends == backends)
        #expect(loaded.revealWhenFinished)
        // The newer domain wins over the 1.0 blob.
        #expect(loaded.output.outputFolderName == "compact")
    }

    @Test func prefersNewerPreviousDomainAndCopiesListState() {
        let defaults = makeDefaults()
        let newer = makeDefaults()
        let older = makeDefaults()

        var newerBackends = BackendSettings()
        newerBackends.image.quality = 0.42
        newer.set(try! JSONEncoder().encode(newerBackends), forKey: SettingsStore.backendsKey)
        newer.set(JobGrouping.format.rawValue, forKey: SettingsStore.groupingKey)
        newer.set(["PDF"], forKey: SettingsStore.collapsedGroupsKey)

        var olderBackends = BackendSettings()
        olderBackends.image.quality = 0.88
        older.set(try! JSONEncoder().encode(olderBackends), forKey: SettingsStore.backendsKey)

        let store = SettingsStore(defaults: defaults, legacy: nil, previous: [newer, older])
        let loaded = store.load()
        #expect(loaded.backends == newerBackends)
        #expect(loaded.grouping == .format)
        #expect(loaded.collapsedGroups == ["PDF"])
    }

    /// Settings saved before Keep metadata existed for a kind keep metadata;
    /// an image choice that was saved stands.
    @Test func keepMetadataDefaultsOnAndSavedChoicesStand() throws {
        let older = #"{"pdf":{"dpi":120},"video":{"codec":"h264"},"audio":{"bitrate":96},"image":{"quality":0.7}}"#
        let decoded = try JSONDecoder().decode(BackendSettings.self, from: Data(older.utf8))
        #expect(decoded.pdf.keepMetadata)
        #expect(decoded.video.keepMetadata)
        #expect(decoded.audio.keepMetadata)
        #expect(decoded.image.keepMetadata)
        #expect(decoded.pdf.dpi == 120 && decoded.video.codec == .h264 && decoded.audio.bitrate == 96)
        // Format did not exist for video; Same keeps what every result did.
        #expect(decoded.video.format == .same)
        #expect(decoded.audio.format == .same)

        let chosen = #"{"image":{"quality":0.7,"keepMetadata":false},"audio":{"keepMetadata":false}}"#
        let kept = try JSONDecoder().decode(BackendSettings.self, from: Data(chosen.utf8))
        #expect(!kept.image.keepMetadata)
        #expect(!kept.audio.keepMetadata)
        #expect(kept.keepsMetadata(for: DocumentBackend.id))
    }
}
