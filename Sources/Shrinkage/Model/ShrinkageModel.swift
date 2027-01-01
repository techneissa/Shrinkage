import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
@Observable
final class ShrinkageModel {
    let registry: BackendRegistry
    private let store: SettingsStore

    var backendSettings: BackendSettings {
        didSet {
            store.save(backendSettings)
            rescheduleEstimates(changedFrom: oldValue)
        }
    }

    var output: OutputSettings {
        didSet {
            // Choosing or clearing a location replaces an offline one.
            if output.rootFolder != oldValue.rootFolder { offlineRootFolder = nil }
            // The question was about where results go; a new answer to that
            // makes it stale.
            if !output.writesBesideOriginals { besideRunToConfirm = nil }
            var saved = output
            if saved.rootFolder == nil { saved.rootFolder = offlineRootFolder }
            store.save(saved)
        }
    }

    /// A saved location whose volume is not mounted. It is written back with
    /// every other output change so it is not lost while the drive is away.
    @ObservationIgnored private var offlineRootFolder: URL?

    var revealWhenFinished: Bool {
        didSet { store.saveRevealWhenFinished(revealWhenFinished) }
    }

    /// How the list is split into sections, and sorted within them.
    var grouping: JobGrouping {
        didSet { store.save(grouping) }
    }

    var sort: JobSort? {
        didSet { store.save(sort) }
    }

    /// Sections folded shut, by group id such as "format-PNG image".
    /// Remembered, so a folded group stays folded after a relaunch.
    var collapsedGroups: Set<String> {
        didSet { store.save(collapsedGroups: collapsedGroups) }
    }

    func toggleGroup(_ id: String) {
        if collapsedGroups.remove(id) == nil { collapsedGroups.insert(id) }
    }

    /// Folds or opens every section of the current grouping.
    func setAllGroups(collapsed: Bool) {
        let shown = Set(arrangedGroups.map(\.id))
        collapsedGroups = collapsed ? collapsedGroups.union(shown) : collapsedGroups.subtracting(shown)
    }

    /// What happened this session, shown inline under the settings and never
    /// as a modal: each finished, warned, failed or refused file. Kept for
    /// the session only, like the list.
    private(set) var log: [LogEntry] = []

    var logCounts: LogCounts { LogCounts(log) }

    func clearLog() {
        log.removeAll()
    }

    private func record(_ kind: LogEntry.Kind, _ text: String, result: LogResult? = nil) {
        log.append(LogEntry(date: Date(), kind: kind, text: text, result: result))
    }

    var selection: Set<CompactJob.ID> = [] {
        // The settings tab follows the rows again once the selection moves.
        didSet { chosenBackendID = nil }
    }

    /// The settings tab the user clicked. Nil follows the selection instead.
    var chosenBackendID: String?
    /// Whether edits in the settings card go to the selected rows or to the
    /// shared defaults. Ignored while nothing of the shown kind is selected.
    var editsSelection = true

    /// The file Quick Look is showing, and the set it can page through.
    var quickLookItem: URL?
    var quickLookItems: [URL] = []

    private(set) var jobs: [CompactJob] = [] {
        didSet {
            if !isProgressOnlyUpdate {
                jobsVersion &+= 1
            }
        }
    }
    private(set) var isCompressing = false
    /// Files finished in the current run, and how many it covers. Plain
    /// values so the footer's "3 of 8" redraws as the run moves on.
    private(set) var completedCount = 0
    private(set) var runCount = 0
    private(set) var lastOutputFolder: URL?
    /// A run of `OutputSettings.besideWarningCount` or more files that would
    /// write beside the originals, held until the user confirms it inline.
    private(set) var besideRunToConfirm: [CompactJob.ID]?

    @ObservationIgnored var jobsVersion: UInt64 = 0
    @ObservationIgnored private var isProgressOnlyUpdate = false
    @ObservationIgnored var indexByID: [CompactJob.ID: Int] = [:]
    @ObservationIgnored var indexVersion: UInt64 = .max
    @ObservationIgnored var cachedArrangement: ArrangementCache?
    @ObservationIgnored var cachedTotals: TotalsCache?
    @ObservationIgnored private var estimateTasks: [String: Task<Void, Never>] = [:]

    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var addTask: Task<Void, Never>?
    /// Files a Quick Action asked to shrink while a run was going.
    @ObservationIgnored private var shrinkAfterRun: Set<CompactJob.ID> = []
    /// Result paths taken in the current run, and output folders already
    /// cleared of leftovers. Only touched on the main actor.
    @ObservationIgnored var claimed: Set<String> = []
    @ObservationIgnored var sweptFolders: Set<URL> = []

    init(registry: BackendRegistry = .shared, store: SettingsStore = .standard) {
        self.registry = registry
        self.store = store
        let persisted = store.load()
        backendSettings = persisted.backends
        output = persisted.output
        revealWhenFinished = persisted.revealWhenFinished
        grouping = persisted.grouping
        sort = persisted.sort
        collapsedGroups = persisted.collapsedGroups
        offlineRootFolder = persisted.offlineRootFolder
        // Which formats ffmpeg can write decides the Format choices and
        // result names; asking now has the answer ready for the first file.
        Task.detached(priority: .utility) { _ = try? await FFmpeg.locate()?.capabilities() }
    }

    // MARK: - Per-file settings

    /// Selected rows of the shown kind. These are what the settings card edits
    /// while `editsSelection` is on.
    var editableJobs: [CompactJob] {
        let id = activeBackend.id
        return jobs.filter { selection.contains($0.id) && $0.backendID == id }
    }

    var isEditingSelection: Bool {
        editsSelection && !editableJobs.isEmpty
    }

    /// Rows of the shown kind that keep their own settings.
    var customizedJobCount: Int {
        let id = activeBackend.id
        return jobs.filter { $0.backendID == id && $0.hasCustomSettings }.count
    }

    /// What the settings card binds to: the selected rows' own settings, or
    /// the shared defaults. Writing to selected rows gives each one a copy.
    var editedSettings: BackendSettings {
        get {
            guard isEditingSelection, let first = editableJobs.first else { return backendSettings }
            return first.settings(defaults: backendSettings)
        }
        set {
            guard isEditingSelection, let first = editableJobs.first else {
                backendSettings = newValue
                return
            }
            // The card shows the first row's settings; only what changed
            // there is copied to the others.
            let shown = first.settings(defaults: backendSettings)
            setOverrides(from: shown, to: newValue, for: Set(editableJobs.map(\.id)))
        }
    }

    func settings(for job: CompactJob) -> BackendSettings {
        job.settings(defaults: backendSettings)
    }

    /// The words under a row's name, such as "JPEG · 80% · 2048 px". For a
    /// row with its own settings, the words the defaults would not give are
    /// marked, so what was changed stands out.
    func settingsLine(for job: CompactJob) -> [SettingsTag] {
        guard let backend = registry.backend(id: job.backendID) else { return [] }
        let own = backend.settingsLine(job.url, job.summary, settings(for: job))
        let usual = job.hasCustomSettings ? Set(backend.settingsLine(job.url, job.summary, backendSettings)) : Set(own)
        return own.map { SettingsTag(text: $0, isCustom: !usual.contains($0)) }
    }

    func showSettings(for backendID: String) {
        chosenBackendID = backendID
    }

    /// Drops the rows' own settings so they follow the shared defaults again.
    func useDefaultSettings(_ ids: Set<CompactJob.ID>) {
        var changed: Set<CompactJob.ID> = []
        for index in jobs.indices where ids.contains(jobs[index].id) && jobs[index].hasCustomSettings {
            jobs[index].overrides = nil
            changed.insert(jobs[index].id)
        }
        guard !changed.isEmpty, !isCompressing else { return }
        scheduleEstimates(for: changed)
    }

    private func setOverrides(from shown: BackendSettings, to edited: BackendSettings, for ids: Set<CompactJob.ID>) {
        var changed: Set<CompactJob.ID> = []
        for index in jobs.indices where ids.contains(jobs[index].id) {
            let job = jobs[index]
            guard let backend = registry.backend(id: job.backendID) else { continue }
            let current = self.settings(for: job)
            let updated = current.applying(changesFrom: shown, to: edited)
            jobs[index].overrides = updated
            if backend.estimateKey(updated) != backend.estimateKey(current) {
                changed.insert(job.id)
            }
        }
        guard !changed.isEmpty, !isCompressing else { return }
        scheduleEstimates(for: changed)
    }

    // MARK: - Quick edits

    /// The kinds among the given rows, in registry order, for the context
    /// menu's settings submenus.
    func backends(in ids: Set<CompactJob.ID>) -> [AnyBackend] {
        let present = Set(jobs.filter { ids.contains($0.id) }.map(\.backendID))
        return registry.backends.filter { present.contains($0.id) }
    }

    /// True when every row of the option's kind among `ids` has it set.
    func isOn(_ option: QuickEdit<BackendSettings>.Option, for ids: Set<CompactJob.ID>, kind: String) -> Bool {
        let rows = jobs.filter { ids.contains($0.id) && $0.backendID == kind }
        return !rows.isEmpty && rows.allSatisfy { option.isOn(settings(for: $0)) }
    }

    /// Applies a context menu choice to each row of that kind among `ids`.
    /// Each row gets its own settings, as editing it in the card would.
    /// A switch turns on for all unless all are already on.
    func apply(_ option: QuickEdit<BackendSettings>.Option, isSwitch: Bool, to ids: Set<CompactJob.ID>, kind: String) {
        guard !isCompressing, let backend = registry.backend(id: kind) else { return }
        let turnOff = isSwitch && isOn(option, for: ids, kind: kind)
        var changed: Set<CompactJob.ID> = []
        for index in jobs.indices where ids.contains(jobs[index].id) && jobs[index].backendID == kind {
            let current = settings(for: jobs[index])
            var updated = current
            if !isSwitch || option.isOn(updated) == turnOff {
                option.apply(&updated)
            }
            guard updated != current else { continue }
            jobs[index].overrides = updated
            if backend.estimateKey(updated) != backend.estimateKey(current) {
                changed.insert(jobs[index].id)
            }
        }
        if !changed.isEmpty { scheduleEstimates(for: changed) }
    }

    var unavailableBackends: [(backend: AnyBackend, reason: String)] {
        registry.backends.compactMap { backend in
            if case .unavailable(let reason) = backend.availability() {
                return (backend, reason)
            }
            return nil
        }
    }

    // MARK: - Job management

    /// Adds files, and every supported file inside dropped folders.
    /// `thenShrink` shrinks them as soon as they are listed, as the Finder
    /// Quick Action does; during a run they wait for it to end.
    func add(urls: [URL], thenShrink: Bool = false) {
        guard !urls.isEmpty else { return }
        let registry = registry
        let outputFolder = output.sanitizedFolderName
        // Each add waits for the one before, so a file dropped twice in
        // quick succession is seen as already listed the second time.
        let previous = addTask
        addTask = Task { [weak self] in
            await previous?.value
            let items = await Task.detached(priority: .userInitiated) {
                DroppedItems.collect(urls, registry: registry, skippingFoldersNamed: outputFolder)
            }.value
            await self?.accept(items, thenShrink: thenShrink)
        }
    }

    private func accept(_ items: DroppedItems, thenShrink: Bool) async {
        for name in items.refused {
            record(.warning, "\(name): Shrinkage can't shrink this kind of file.")
        }
        for name in items.unreadable {
            record(.warning, "\(name): Shrinkage has no permission to read it.")
        }
        if items.skippedInFolders > 0 {
            let count = items.skippedInFolders
            record(.warning, "Skipped \(count) file\(count == 1 ? "" : "s") in the folder that Shrinkage can't shrink.")
        }

        var seen = Set(jobs.map { $0.url.standardizedFileURL })
        let fresh = items.accepted.filter { seen.insert($0.url.standardizedFileURL).inserted }
        var added: [CompactJob] = []
        if !fresh.isEmpty {
            for (url, result) in await Self.inspect(fresh.map { ($0.url, $0.backend) }) {
                switch result {
                case .success(let job): added.append(job)
                case .failure(let error): record(.warning, "\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
        guard !added.isEmpty else { return }
        jobs.append(contentsOf: added)
        let ids = Set(added.map(\.id))
        scheduleEstimates(for: ids)
        if thenShrink {
            if isCompressing {
                shrinkAfterRun.formUnion(ids)
            } else {
                compress(only: ids)
            }
        }
    }

    private nonisolated static func inspect(
        _ files: [(URL, AnyBackend)]
    ) async -> [(URL, Result<CompactJob, any Error>)] {
        let concurrency = max(4, min(8, ProcessInfo.processInfo.activeProcessorCount))
        return await withTaskGroup(of: (Int, Result<CompactJob, any Error>).self) { group in
            var next = 0
            func enqueueNext() {
                guard next < files.count else { return }
                let index = next
                let (url, backend) = files[index]
                next += 1
                group.addTask {
                    do {
                        let summary = try await backend.summary(url)
                        let size = try url.fileSize()
                        var job = CompactJob(url: url, backendID: backend.id, summary: summary, originalSize: size)
                        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .contentModificationDateKey])
                        job.formatName = values?.contentType?.localizedDescription ?? url.pathExtension.uppercased()
                        job.modified = values?.contentModificationDate
                        return (index, .success(job))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            for _ in 0..<min(concurrency, files.count) { enqueueNext() }
            var results: [(Int, Result<CompactJob, any Error>)] = []
            results.reserveCapacity(files.count)
            for await result in group {
                results.append(result)
                enqueueNext()
            }
            return results.sorted { $0.0 < $1.0 }.map { (files[$0.0].0, $0.1) }
        }
    }

    func remove(_ ids: Set<CompactJob.ID>) {
        guard !ids.isEmpty else { return }
        let affected = Set(jobs.filter { ids.contains($0.id) }.map(\.backendID))
        jobs.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        besideRunToConfirm = nil
        // Restart estimation for the affected backends so a removed file's
        // sample render is cancelled instead of finishing for nothing.
        let pending = jobs.filter { affected.contains($0.backendID) && $0.status == .estimating }
        if !pending.isEmpty {
            scheduleEstimates(for: Set(pending.map(\.id)))
        }
    }

    func remove(_ job: CompactJob) {
        remove([job.id])
    }

    func removeSelected() {
        remove(selection)
    }

    func removeFinished() {
        remove(Set(jobs.filter(\.isDone).map(\.id)))
    }

    func keepOnly(_ ids: Set<CompactJob.ID>) {
        remove(Set(jobs.map(\.id)).subtracting(ids))
    }

    func removeAll() {
        guard !isCompressing else { return }
        estimateTasks.values.forEach { $0.cancel() }
        estimateTasks.removeAll()
        jobs.removeAll()
        indexByID.removeAll()
        cachedArrangement = nil
        cachedTotals = nil
        selection.removeAll()
        lastOutputFolder = nil
        besideRunToConfirm = nil
    }

    func selectAll() {
        selection = Set(jobs.map(\.id))
    }

    // MARK: - Estimation

    private func rescheduleEstimates(changedFrom old: BackendSettings) {
        let changed = Set(registry.backends
            .filter { $0.estimateKey(old) != $0.estimateKey(backendSettings) }
            .map(\.id))
        // Rows with their own settings are not affected by the defaults.
        let affected = jobs.filter { changed.contains($0.backendID) && !$0.hasCustomSettings }
        guard !affected.isEmpty, !isCompressing else { return }
        scheduleEstimates(for: Set(affected.map(\.id)))
    }

    /// Re-samples the given jobs after a short debounce. One task runs per
    /// backend, and it picks up every row of that kind still marked as
    /// estimating, so a second change before the debounce ends folds in.
    /// Finished sizes belong to the previous settings, so they are cleared;
    /// otherwise moving a slider looks like it does nothing.
    private func scheduleEstimates(for ids: Set<CompactJob.ID>) {
        var backendIDs: Set<String> = []
        for index in jobs.indices where ids.contains(jobs[index].id) {
            jobs[index].actualSize = nil
            jobs[index].outputURL = nil
            jobs[index].warning = nil
            jobs[index].status = .estimating
            backendIDs.insert(jobs[index].backendID)
        }
        for id in backendIDs {
            estimateTasks[id]?.cancel()
            guard let backend = registry.backend(id: id) else { continue }
            estimateTasks[id] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                await self?.estimate(using: backend)
            }
        }
    }

    private func estimate(using backend: AnyBackend) async {
        let snapshot = jobs
            .filter { $0.backendID == backend.id && $0.status == .estimating }
            .map { ($0, settings(for: $0)) }
        guard !snapshot.isEmpty else { return }
        let concurrency = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount))

        await withTaskGroup(of: (CompactJob.ID, Result<Int64, any Error>).self) { group in
            var next = snapshot.makeIterator()
            func enqueueNext() {
                guard !Task.isCancelled, let (job, settings) = next.next() else { return }
                group.addTask {
                    do {
                        return (job.id, .success(try await backend.estimate(job.url, settings)))
                    } catch {
                        return (job.id, .failure(error))
                    }
                }
            }
            for _ in 0..<min(concurrency, snapshot.count) { enqueueNext() }
            for await (id, result) in group {
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }
                if let index = jobIndex(for: id) {
                    switch result {
                    case .success(let size):
                        // A result that would grow is replaced by the original
                        // when the format stays, so it never shows as larger.
                        let job = jobs[index]
                        let keepsName = backend.outputFileName(job.url, settings(for: job)) == job.url.lastPathComponent
                        jobs[index].estimatedSize = keepsName ? min(size, job.originalSize) : size
                        jobs[index].status = .queued
                    case .failure(let error):
                        jobs[index].estimatedSize = nil
                        jobs[index].status = .failed(error.localizedDescription)
                    }
                }
                enqueueNext()
            }
        }
    }

    // MARK: - Compression

    /// Shrinks every job, or only the given ones. Rows are looked up by id on
    /// each turn, so removing a row while a run is going is safe.
    /// A large run that writes beside the originals waits for
    /// `confirmBesideRun` instead, since it scatters new files through every
    /// folder the originals live in.
    func compress(only ids: Set<CompactJob.ID>? = nil) {
        guard canCompress else { return }
        let shown = arrangedJobs
        let chosen = ids.map { ids in shown.filter { ids.contains($0.id) }.map(\.id) } ?? shown.map(\.id)
        guard !chosen.isEmpty else { return }
        if output.writesBesideOriginals, chosen.count >= OutputSettings.besideWarningCount {
            besideRunToConfirm = chosen
            return
        }
        start(chosen)
    }

    func confirmBesideRun() {
        guard let chosen = besideRunToConfirm, canCompress else { return }
        start(chosen)
    }

    func cancelBesideRun() {
        besideRunToConfirm = nil
    }

    private func start(_ chosen: [CompactJob.ID]) {
        besideRunToConfirm = nil
        estimateTasks.values.forEach { $0.cancel() }
        estimateTasks.removeAll()

        // Set before the task starts, so a second Shrink in the same turn
        // is refused by `canCompress` instead of starting a parallel run.
        isCompressing = true
        completedCount = 0
        runCount = chosen.count
        let output = self.output

        runTask = Task { [weak self] in
            guard let self else { return }
            await run(chosen, output: output)
            isCompressing = false
            // Estimates stopped when the run began start over for the rows
            // the run did not reach.
            let stale = jobs.filter { $0.status == .estimating || ($0.status == .queued && $0.estimatedSize == nil) }
            if !stale.isEmpty { scheduleEstimates(for: Set(stale.map(\.id))) }
            if !shrinkAfterRun.isEmpty, !Task.isCancelled {
                let next = shrinkAfterRun
                shrinkAfterRun = []
                compress(only: next)
            }
        }
    }

    /// Fraction of the current run that is done, counting part of each file
    /// still running.
    var runFraction: Double {
        guard runCount > 0 else { return 0 }
        let currentJobs = jobs
        let running = currentTotals().runningIndices
        var partial = 0.0
        for idx in running where idx < currentJobs.count {
            partial += currentJobs[idx].progress ?? 0
        }
        return min(1, (Double(completedCount) + partial) / Double(runCount))
    }

    /// How one file of a run ended.
    private struct Finished: Sendable {
        var runsAlone = false
        var folder: URL?
    }

    /// Files run a few at a time, since most kinds use one core each. A
    /// kind that `runsAlone`, such as video, waits for the others and holds
    /// the run until it is done.
    private func run(_ chosen: [CompactJob.ID], output: OutputSettings) async {
        // Every listed original is off limits, so no result can land on one.
        claimed = Set(jobs.map(\.url.collisionKey))
        sweptFolders = []
        let width = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        var outputFolders: [URL] = []
        func collect(_ finished: Finished) {
            if let folder = finished.folder, !outputFolders.contains(folder) { outputFolders.append(folder) }
        }

        await withTaskGroup(of: Finished.self) { group in
            var running = 0
            var aloneIsRunning = false
            for id in chosen {
                if Task.isCancelled { break }
                guard let idx = jobIndex(for: id) else { continue }
                let job = jobs[idx]
                let alone = registry.backend(id: job.backendID)?.runsAlone ?? false
                while running > 0, alone || aloneIsRunning || running >= width {
                    guard let finished = await group.next() else { break }
                    running -= 1
                    if finished.runsAlone { aloneIsRunning = false }
                    collect(finished)
                }
                if Task.isCancelled { break }
                running += 1
                aloneIsRunning = alone
                group.addTask { await self.process(id, output: output, alone: alone) }
            }
            for await finished in group { collect(finished) }
        }

        claimed = []
        if let folder = outputFolders.first {
            lastOutputFolder = folder
        }
        if revealWhenFinished, !Task.isCancelled, let folder = outputFolders.first {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        }
    }

    private func process(_ id: CompactJob.ID, output: OutputSettings, alone: Bool) async -> Finished {
        var finished = Finished(runsAlone: alone)
        guard let index = jobIndex(for: id) else { return finished }
        jobs[index].status = .running
        jobs[index].progress = nil
        jobs[index].warning = nil
        let job = jobs[index]

        do {
            let result = try await shrink(job, output: output)
            if let index = jobIndex(for: id) {
                jobs[index].actualSize = result.size
                jobs[index].outputURL = result.url
                jobs[index].warning = CompactJob.finishWarning(
                    original: job.originalSize,
                    result: result.size,
                    target: settings(for: job).targetSize(for: job.backendID)
                )
                jobs[index].status = .done
                jobs[index].progress = nil
                let sizes = LogResult(
                    kind: registry.backend(id: job.backendID)?.displayName ?? "File",
                    original: job.originalSize,
                    size: result.size
                )
                if let warning = jobs[index].warning {
                    record(.warning, "\(job.name): \(warning)", result: sizes)
                } else {
                    let saved = ByteFormat.reduction(from: job.originalSize, to: result.size) ?? 0
                    record(.success, "\(job.name): \(ByteFormat.string(job.originalSize)) → \(ByteFormat.string(result.size)), \(saved)% smaller.", result: sizes)
                }
            }
            finished.folder = result.url.deletingLastPathComponent()
            completedCount += 1
        } catch where Task.isCancelled {
            // Stopped part way: the row goes back to waiting, not failed.
            if let index = jobIndex(for: id) {
                jobs[index].status = .queued
                jobs[index].progress = nil
            }
        } catch {
            record(.error, "\(job.name): \(error.localizedDescription)")
            if let index = jobIndex(for: id) {
                jobs[index].status = .failed(error.localizedDescription)
                jobs[index].progress = nil
            }
            completedCount += 1
        }
        return finished
    }

    /// Backends report from their own threads. Updates in steps of about a
    /// percent, so a fast encoder does not redraw the list thousands of times.
    func report(_ value: Double, for id: CompactJob.ID) {
        guard let index = jobIndex(for: id), jobs[index].status == .running else { return }
        let current = jobs[index].progress ?? 0
        guard value >= 1 || value - current >= 0.01 else { return }
        let updated = min(1, max(current, value))
        // Progress never changes grouping, sort order or totals, so update the
        // cached group entry in place instead of re-sorting the whole list.
        isProgressOnlyUpdate = true
        jobs[index].progress = updated
        isProgressOnlyUpdate = false
        if cachedArrangement?.version == jobsVersion, let pos = cachedArrangement?.positions[id] {
            cachedArrangement?.groups[pos.group].jobs[pos.item].progress = updated
        }
    }

    func cancel() {
        runTask?.cancel()
    }
}
