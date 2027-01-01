import AppKit
import Foundation
import os

/// Checks GitHub for a newer release and installs it on request.
@MainActor
@Observable
final class UpdateController {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(GitHubRelease)
        case downloading
        case installing
        case failed(String)
    }

    static let lastCheckKey = "updateLastCheck"
    static let skippedKey = "updateSkippedVersion"
    static let autoCheckKey = "updateCheckAutomatically"
    /// Launch argument only (`-updateInstallWhenFound YES`), never read from
    /// saved preferences: check at once and install what is found. Used by
    /// `scripts/update-test.sh` and honored only with a feed override.
    static let installWhenFoundKey = "updateInstallWhenFound"
    private static let checkInterval: TimeInterval = 24 * 60 * 60
    nonisolated private static let log = Logger(subsystem: "dev.techneissa.Shrinkage", category: "updates")

    private(set) var state: State = .idle
    private(set) var downloadProgress = Progress()
    /// When a check last reached the server, whatever it found.
    private(set) var lastChecked: Date?

    var checkAutomatically: Bool {
        didSet { defaults.set(checkAutomatically, forKey: Self.autoCheckKey) }
    }

    private let feed: UpdateFeed
    private let defaults: UserDefaults
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The release being downloaded, so cancelling can offer it again.
    @ObservationIgnored private var downloadingRelease: GitHubRelease?
    /// The release whose installation failed, so Retry installs it again
    /// rather than only checking.
    private var failedRelease: GitHubRelease?

    init(feed: UpdateFeed = .configured, defaults: UserDefaults = .standard) {
        self.feed = feed
        self.defaults = defaults
        checkAutomatically = defaults.object(forKey: Self.autoCheckKey) as? Bool ?? true
        lastChecked = defaults.object(forKey: Self.lastCheckKey) as? Date
    }

    var availableRelease: GitHubRelease? {
        if case .available(let release) = state { return release }
        return nil
    }

    private var installsWhenFound: Bool {
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        return arguments[Self.installWhenFoundKey] as? String == "YES"
            && defaults.string(forKey: UpdateFeed.overrideKey) != nil
    }

    /// Runs at launch. Silent unless a newer, unskipped version exists.
    func checkIfDue() {
        if installsWhenFound {
            check(userInitiated: true)
            return
        }
        guard checkAutomatically, state == .idle else { return }
        let last = lastChecked ?? .distantPast
        guard Date().timeIntervalSince(last) > Self.checkInterval else { return }
        check(userInitiated: false)
    }

    func check(userInitiated: Bool) {
        // A check must not cancel an update that is already on its way in.
        guard state != .downloading, state != .installing else { return }
        task?.cancel()
        failedRelease = nil
        state = .checking
        task = Task { [feed, defaults] in
            let started = ContinuousClock.now
            do {
                let release = try await feed.latestRelease()
                if userInitiated && !installsWhenFound {
                    let remaining = .milliseconds(350) - (ContinuousClock.now - started)
                    if remaining > .zero { try? await Task.sleep(for: remaining) }
                    if Task.isCancelled { return }
                }
                let now = Date()
                defaults.set(now, forKey: Self.lastCheckKey)
                lastChecked = now
                guard let latest = release.version, let current = AppVersion.current, latest > current else {
                    state = userInitiated ? .upToDate : .idle
                    return
                }
                let skipped = defaults.string(forKey: Self.skippedKey).flatMap(AppVersion.init)
                if !userInitiated, let skipped, skipped == latest {
                    state = .idle
                    return
                }
                state = .available(release)
                if installsWhenFound { install() }
            } catch {
                // A cancelled check was replaced or dismissed; whoever did
                // that already set the state. URLSession reports it as
                // URLError.cancelled, not CancellationError.
                if Task.isCancelled { return }
                if userInitiated && !installsWhenFound {
                    let remaining = .milliseconds(350) - (ContinuousClock.now - started)
                    if remaining > .zero { try? await Task.sleep(for: remaining) }
                    if Task.isCancelled { return }
                }
                Self.log.error("Check failed: \(error.localizedDescription, privacy: .public)")
                state = userInitiated ? .failed(error.localizedDescription) : .idle
            }
        }
    }

    func install() {
        guard let release = availableRelease else { return }
        guard let asset = release.appArchive else {
            fail(UpdateFeedError.noArchive(GitHubRelease.archiveName(forTag: release.tagName)), installing: release)
            return
        }
        let verifier: UpdateVerifier
        do {
            verifier = try UpdateVerifier.forRunningApp()
        } catch {
            fail(error, installing: release)
            return
        }
        let progress = Progress(totalUnitCount: asset.size)
        downloadProgress = progress
        downloadingRelease = release
        state = .downloading
        task = Task {
            do {
                let archive = try await UpdateInstaller.download(asset) { written in
                    Task { @MainActor in progress.completedUnitCount = written }
                }
                state = .installing
                let bundle = Bundle.main.bundleURL
                try await UpdateInstaller.install(
                    archive: archive,
                    replacing: bundle,
                    verify: { try verifier.verify($0) },
                    retire: { old in
                        var trashed: NSURL?
                        try FileManager.default.trashItem(at: old, resultingItemURL: &trashed)
                        Self.log.notice("Moved the previous copy to \(trashed?.path ?? "the Trash", privacy: .public)")
                    }
                )
                Self.log.notice("Installed \(release.tagName, privacy: .public) at \(bundle.path, privacy: .public)")
                UpdateInstaller.relaunch(bundle)
            } catch {
                if Task.isCancelled { return }
                fail(error, installing: release)
            }
        }
    }

    private func fail(_ error: any Error, installing release: GitHubRelease) {
        Self.log.error("Install of \(release.tagName, privacy: .public) refused: \(error.localizedDescription, privacy: .public)")
        failedRelease = release
        state = .failed(error.localizedDescription)
    }

    /// Tries a failed installation again, or a failed check.
    func retry() {
        guard case .failed = state else { return }
        if let release = failedRelease {
            failedRelease = nil
            state = .available(release)
            install()
        } else {
            check(userInitiated: true)
        }
    }

    /// Stops a download and offers the release again.
    func cancelDownload() {
        guard state == .downloading else { return }
        task?.cancel()
        state = downloadingRelease.map { .available($0) } ?? .idle
    }

    func openReleasePage() {
        guard let release = availableRelease else { return }
        NSWorkspace.shared.open(release.htmlURL)
    }

    func skipAvailableVersion() {
        guard let release = availableRelease else { return }
        defaults.set(release.tagName, forKey: Self.skippedKey)
        state = .idle
    }

    func dismiss() {
        task?.cancel()
        failedRelease = nil
        state = .idle
    }
}
