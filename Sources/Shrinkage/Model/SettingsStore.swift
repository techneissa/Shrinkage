import Foundation

/// Remembers settings between launches as JSON in `UserDefaults`.
///
/// The app is not sandboxed, so a plain path is enough; no security-scoped
/// bookmark is needed to keep writing into the chosen root folder.
@MainActor
struct SettingsStore {
    static let backendsKey = "backendSettings"
    static let outputKey = "outputSettings"
    static let revealKey = "revealWhenFinished"
    static let migratedKey = "migratedFromPDFCompactor"
    static let groupingKey = "listGrouping"
    static let sortKey = "listSort"
    static let collapsedGroupsKey = "collapsedGroups"

    /// Older bundle domains that stored settings under the same keys, newest first.
    static let previousDomains = [
        "local.praxis.Shrinkage",
        "local.praxis.Compactor",
    ]

    let defaults: UserDefaults
    /// The old PDF Compactor domain, read once and then ignored.
    let legacy: UserDefaults?
    /// Newer legacy domains, read once in order and then ignored.
    let previous: [UserDefaults]

    static let standard = SettingsStore(
        defaults: .standard,
        legacy: UserDefaults(suiteName: LegacySettings.domain),
        previous: previousDomains.compactMap(UserDefaults.init(suiteName:))
    )

    init(defaults: UserDefaults, legacy: UserDefaults?, previous: [UserDefaults] = []) {
        self.defaults = defaults
        self.legacy = legacy
        self.previous = previous
    }

    init(defaults: UserDefaults, legacy: UserDefaults?, previous: UserDefaults?) {
        self.init(defaults: defaults, legacy: legacy, previous: previous.map { [$0] } ?? [])
    }

    func load() -> PersistedSettings {
        migrateIfNeeded()

        var settings = PersistedSettings()
        if let data = defaults.data(forKey: Self.backendsKey),
           let stored = try? JSONDecoder().decode(BackendSettings.self, from: data) {
            settings.backends = stored
        }
        if let data = defaults.data(forKey: Self.outputKey),
           let stored = try? JSONDecoder().decode(OutputSettings.self, from: data) {
            settings.output = stored
        }
        settings.revealWhenFinished = defaults.bool(forKey: Self.revealKey)
        settings.grouping = defaults.string(forKey: Self.groupingKey).flatMap(JobGrouping.init(rawValue:)) ?? .none
        settings.sort = defaults.data(forKey: Self.sortKey).flatMap { try? JSONDecoder().decode(JobSort.self, from: $0) }
        settings.collapsedGroups = Set(defaults.stringArray(forKey: Self.collapsedGroupsKey) ?? [])

        // A root folder on an unmounted volume is dropped for this session only,
        // so it comes back by itself once the volume is available again.
        if let root = settings.output.rootFolder, !FileManager.default.fileExists(atPath: root.path) {
            settings.output.rootFolder = nil
            settings.offlineRootFolder = root
        }
        return settings
    }

    func save(_ backends: BackendSettings) {
        guard let data = try? JSONEncoder().encode(backends) else { return }
        defaults.set(data, forKey: Self.backendsKey)
    }

    func save(_ output: OutputSettings) {
        guard let data = try? JSONEncoder().encode(output) else { return }
        defaults.set(data, forKey: Self.outputKey)
    }

    func saveRevealWhenFinished(_ value: Bool) {
        defaults.set(value, forKey: Self.revealKey)
    }

    func save(_ grouping: JobGrouping) {
        defaults.set(grouping.rawValue, forKey: Self.groupingKey)
    }

    func save(collapsedGroups: Set<String>) {
        defaults.set(collapsedGroups.sorted(), forKey: Self.collapsedGroupsKey)
    }

    /// Nil, unsorted, removes the key.
    func save(_ sort: JobSort?) {
        defaults.set(sort.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.sortKey)
    }

    /// Copies older settings over exactly once. The flag is written even when
    /// there is nothing to copy, so the old domains are never consulted again.
    private func migrateIfNeeded() {
        guard !defaults.bool(forKey: Self.migratedKey) else { return }
        defer { defaults.set(true, forKey: Self.migratedKey) }
        guard defaults.data(forKey: Self.backendsKey) == nil else { return }

        for domain in previous {
            guard let backends = domain.data(forKey: Self.backendsKey) else { continue }
            defaults.set(backends, forKey: Self.backendsKey)
            if let output = domain.data(forKey: Self.outputKey) {
                defaults.set(output, forKey: Self.outputKey)
            }
            saveRevealWhenFinished(domain.bool(forKey: Self.revealKey))
            if let grouping = domain.string(forKey: Self.groupingKey) {
                defaults.set(grouping, forKey: Self.groupingKey)
            }
            if let sort = domain.data(forKey: Self.sortKey) {
                defaults.set(sort, forKey: Self.sortKey)
            }
            if let collapsed = domain.stringArray(forKey: Self.collapsedGroupsKey) {
                defaults.set(collapsed, forKey: Self.collapsedGroupsKey)
            }
            return
        }

        guard
            let legacy,
            let data = legacy.data(forKey: LegacySettings.settingsKey),
            let old = try? JSONDecoder().decode(LegacySettings.self, from: data)
        else { return }

        let migrated = old.applied(to: PersistedSettings())
        save(migrated.backends)
        save(migrated.output)
        saveRevealWhenFinished(legacy.bool(forKey: LegacySettings.revealKey))
    }
}
