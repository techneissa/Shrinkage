import Foundation

/// What the views read from the list: its order, sections, totals and the
/// kind whose settings show. Cached until the list changes.
extension ShrinkageModel {
    struct ArrangementCache {
        var version: UInt64
        var grouping: JobGrouping
        var sort: JobSort?
        /// When the date sections were named; "Today" is wrong after midnight.
        var day: Date?
        var groups: [JobGroup]
        var positions: [CompactJob.ID: (group: Int, item: Int)]
    }

    struct TotalsCache {
        var version: UInt64
        var original: Int64
        var estimated: Int64?
        var actual: Int64?
        var isEstimating: Bool
        var runningIndices: [Int]
    }

    func jobIndex(for id: CompactJob.ID) -> Int? {
        if let idx = indexByID[id], idx < jobs.count, jobs[idx].id == id {
            return idx
        }
        guard indexVersion != jobsVersion else { return nil }
        indexByID.removeAll(keepingCapacity: true)
        indexByID.reserveCapacity(jobs.count)
        for i in jobs.indices {
            indexByID[jobs[i].id] = i
        }
        indexVersion = jobsVersion
        return indexByID[id]
    }

    func currentTotals() -> TotalsCache {
        let currentJobs = jobs
        if let cachedTotals, cachedTotals.version == jobsVersion {
            return cachedTotals
        }
        var original: Int64 = 0
        var estimated: Int64 = 0
        var allEstimated = !currentJobs.isEmpty
        var actual: Int64 = 0
        var allActual = !currentJobs.isEmpty
        var estimating = false
        var running: [Int] = []
        for (index, job) in currentJobs.enumerated() {
            original += job.originalSize
            if let est = job.estimatedSize {
                estimated += est
            } else {
                allEstimated = false
            }
            if let act = job.actualSize {
                actual += act
            } else {
                allActual = false
            }
            if job.status == .estimating {
                estimating = true
            } else if job.status == .running {
                running.append(index)
            }
        }
        let totals = TotalsCache(
            version: jobsVersion,
            original: original,
            estimated: allEstimated ? estimated : nil,
            actual: allActual ? actual : nil,
            isEstimating: estimating,
            runningIndices: running
        )
        cachedTotals = totals
        return totals
    }

    var isEstimating: Bool {
        currentTotals().isEstimating
    }

    var totalOriginalSize: Int64 {
        currentTotals().original
    }

    var totalEstimatedSize: Int64? {
        currentTotals().estimated
    }

    var totalActualSize: Int64? {
        currentTotals().actual
    }

    var canCompress: Bool {
        !jobs.isEmpty && !isCompressing
    }

    func jobs(in ids: Set<CompactJob.ID>) -> [CompactJob] {
        arrangedJobs.filter { ids.contains($0.id) }
    }

    /// The list as shown: sorted, and split into sections when grouped.
    var arrangedGroups: [JobGroup] {
        let currentJobs = jobs
        let currentGrouping = grouping
        let currentSort = sort
        let day = currentGrouping == .date ? Calendar.current.startOfDay(for: .now) : nil
        if let cache = cachedArrangement,
           cache.version == jobsVersion,
           cache.grouping == currentGrouping,
           cache.sort == currentSort,
           cache.day == day {
            return cache.groups
        }
        let groups = JobArrangement.arrange(currentJobs, grouping: currentGrouping, sort: currentSort)
        var positions: [CompactJob.ID: (group: Int, item: Int)] = [:]
        positions.reserveCapacity(currentJobs.count)
        for (groupIndex, group) in groups.enumerated() {
            for (itemIndex, job) in group.jobs.enumerated() {
                positions[job.id] = (groupIndex, itemIndex)
            }
        }
        cachedArrangement = ArrangementCache(
            version: jobsVersion,
            grouping: currentGrouping,
            sort: currentSort,
            day: day,
            groups: groups,
            positions: positions
        )
        return groups
    }

    /// Every row in the order shown, which is also the order a run takes.
    var arrangedJobs: [CompactJob] {
        let groups = arrangedGroups
        if groups.count == 1 { return groups[0].jobs }
        return groups.flatMap(\.jobs)
    }

    func sort(by column: JobColumn) {
        sort = JobSort.next(after: sort, clicking: column)
    }

    /// True when at least one of the rows has a result file on disk.
    func hasResults(in ids: Set<CompactJob.ID>) -> Bool {
        jobs.contains { ids.contains($0.id) && $0.outputURL != nil }
    }

    /// The backend whose settings panel is shown: the tab the user clicked,
    /// else the selected row's, else the majority of the list, else the first
    /// registered backend.
    var activeBackend: AnyBackend {
        if let chosenBackendID, let backend = registry.backend(id: chosenBackendID) {
            return backend
        }
        if selection.count == 1, let only = selection.first, let idx = jobIndex(for: only),
           let backend = registry.backend(id: jobs[idx].backendID) {
            return backend
        }
        if !selection.isEmpty,
           let id = jobs.first(where: { selection.contains($0.id) })?.backendID,
           let backend = registry.backend(id: id) {
            return backend
        }
        // Ties resolve in registry order so the panel does not flip between runs.
        var counts: [String: Int] = [:]
        for job in jobs { counts[job.backendID, default: 0] += 1 }
        let best = counts.values.max() ?? 0
        return registry.backends.first { counts[$0.id] == best && best > 0 } ?? registry.backends[0]
    }
}
