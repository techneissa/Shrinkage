import Foundation

/// A column of the file list that can sort it.
enum JobColumn: String, CaseIterable, Codable, Sendable {
    case name, info, original, result, saved
}

/// The sort the column headers set. Nil keeps the order files were added.
struct JobSort: Equatable, Codable, Sendable {
    var column: JobColumn
    var ascending: Bool

    /// Clicking a header cycles ascending, descending, then back to unsorted.
    static func next(after sort: JobSort?, clicking column: JobColumn) -> JobSort? {
        guard let sort, sort.column == column else { return JobSort(column: column, ascending: true) }
        return sort.ascending ? JobSort(column: column, ascending: false) : nil
    }
}

/// How the file list is split into sections.
enum JobGrouping: String, CaseIterable, Identifiable, Codable, Sendable {
    case none, name, format, date, size

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: "None"
        case .name: "Name"
        case .format: "Format"
        case .date: "Date Modified"
        case .size: "Size"
        }
    }
}

struct JobGroup: Identifiable {
    let id: String
    let title: String
    /// SF Symbol for the section header, so groups tell apart at a glance.
    let symbol: String
    var jobs: [CompactJob]
}

/// Orders and groups the list for display. The list's own order, and so the
/// order a run takes, follows what this returns.
enum JobArrangement {
    static func arrange(
        _ jobs: [CompactJob],
        grouping: JobGrouping,
        sort: JobSort?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [JobGroup] {
        let sorted = self.sorted(jobs, by: sort)
        guard grouping != .none else { return [JobGroup(id: "all", title: "", symbol: "", jobs: sorted)] }

        let todayStart = grouping == .date ? calendar.startOfDay(for: now) : now
        var buckets: [String: (bucket: Bucket, jobs: [CompactJob])] = [:]
        for job in sorted {
            let bucket = self.bucket(for: job, grouping: grouping, now: now, todayStart: todayStart, calendar: calendar)
            buckets[bucket.id, default: (bucket, [])].jobs.append(job)
        }
        // Sections of equal rank, such as formats, go by title.
        var ordered = buckets.values.sorted { a, b in
            a.bucket.rank != b.bucket.rank
                ? a.bucket.rank < b.bucket.rank
                : a.bucket.title.localizedStandardCompare(b.bucket.title) == .orderedAscending
        }
        // Sorting by the grouped value turns the sections round too, as Finder does.
        if let sort, !sort.ascending, sort.column == grouping.column {
            ordered.reverse()
        }
        return ordered.map { JobGroup(id: $0.bucket.id, title: $0.bucket.title, symbol: $0.bucket.symbol, jobs: $0.jobs) }
    }

    // MARK: Sorting

    /// A stable sort: rows that compare equal keep the order they were added.
    /// Rows without a value yet, such as a result still being estimated, go
    /// last in either direction.
    static func sorted(_ jobs: [CompactJob], by sort: JobSort?) -> [CompactJob] {
        guard let sort else { return jobs }
        return jobs.enumerated().sorted { a, b in
            let (known, otherKnown) = (hasValue(a.element, sort.column), hasValue(b.element, sort.column))
            if known != otherKnown { return known }
            switch compare(a.element, b.element, column: sort.column) {
            case .orderedSame: return a.offset < b.offset
            case .orderedAscending: return sort.ascending
            case .orderedDescending: return !sort.ascending
            }
        }.map(\.element)
    }

    private static func compare(_ a: CompactJob, _ b: CompactJob, column: JobColumn) -> ComparisonResult {
        switch column {
        case .name: return a.name.localizedStandardCompare(b.name)
        case .info: return a.summary.localizedStandardCompare(b.summary)
        case .original: return compare(a.originalSize, b.originalSize)
        case .result: return compare(a.actualSize ?? a.estimatedSize, b.actualSize ?? b.estimatedSize)
        case .saved: return compare(a.reduction, b.reduction)
        }
    }

    private static func hasValue(_ job: CompactJob, _ column: JobColumn) -> Bool {
        switch column {
        case .result: job.actualSize ?? job.estimatedSize != nil
        case .saved: job.reduction != nil
        default: true
        }
    }

    /// Both values are known by the time this is called; see `hasValue`.
    private static func compare<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
        guard let a, let b else { return .orderedSame }
        return a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
    }

    // MARK: Grouping

    private struct Bucket {
        let id: String
        let title: String
        let rank: Double
        var symbol = ""
    }

    private static func bucket(
        for job: CompactJob, grouping: JobGrouping, now: Date, todayStart: Date, calendar: Calendar
    ) -> Bucket {
        switch grouping {
        case .none:
            return Bucket(id: "all", title: "", rank: 0)
        case .name:
            let first = job.name.first.map { String($0).uppercased() } ?? "#"
            let letter = first.first?.isLetter == true ? first : "#"
            // "#" first, then the letters in alphabetical order.
            return Bucket(id: "name-\(letter)", title: letter, rank: letter == "#" ? -1 : 0, symbol: letterSymbol(letter))
        case .format:
            let name = job.formatName.isEmpty ? job.url.pathExtension.uppercased() : job.formatName
            return Bucket(id: "format-\(name)", title: name, rank: 0, symbol: formatSymbol(job))
        case .date:
            return dateBucket(job.modified, now: now, todayStart: todayStart, calendar: calendar)
        case .size:
            return sizeBucket(job.originalSize)
        }
    }

    /// Finder's date sections: recent days by name, then months of this
    /// year, then years. Newest first.
    private static func dateBucket(_ date: Date?, now: Date, todayStart: Date, calendar: Calendar) -> Bucket {
        guard let date else {
            return Bucket(id: "date-unknown", title: "Unknown", rank: .greatestFiniteMagnitude, symbol: "questionmark.circle")
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: todayStart).day ?? 0
        switch days {
        case ..<1: return Bucket(id: "date-today", title: "Today", rank: 0, symbol: "clock")
        case 1: return Bucket(id: "date-yesterday", title: "Yesterday", rank: 1, symbol: "clock.arrow.circlepath")
        case 2..<7: return Bucket(id: "date-week", title: "Previous 7 Days", rank: 2, symbol: "calendar")
        case 7..<30: return Bucket(id: "date-month", title: "Previous 30 Days", rank: 3, symbol: "calendar")
        default:
            let age = now.timeIntervalSince(date)
            if calendar.isDate(date, equalTo: now, toGranularity: .year) {
                let month = calendar.component(.month, from: date)
                return Bucket(id: "date-m\(month)", title: date.formatted(.dateTime.month(.wide)), rank: 4 + age / 1e10, symbol: "calendar")
            }
            let year = calendar.component(.year, from: date)
            return Bucket(id: "date-y\(year)", title: String(year), rank: 5 + Double(10_000 - year), symbol: "calendar")
        }
    }

    private static let sizeLimits: [Int64] = [1_000_000, 10_000_000, 100_000_000, 1_000_000_000]

    private static func sizeBucket(_ bytes: Int64) -> Bucket {
        let index = sizeLimits.firstIndex { bytes < $0 } ?? sizeLimits.count
        let title: String
        switch index {
        case 0: title = "Under \(ByteFormat.string(sizeLimits[0]))"
        case sizeLimits.count: title = "Over \(ByteFormat.string(sizeLimits[sizeLimits.count - 1]))"
        default: title = "\(ByteFormat.string(sizeLimits[index - 1])) to \(ByteFormat.string(sizeLimits[index]))"
        }
        // A leaf for the light ones, a box for everything heavier.
        return Bucket(id: "size-\(index)", title: title, rank: Double(index), symbol: index == 0 ? "leaf" : "shippingbox")
    }

    /// The kind's own icon, a photo for images and a film for video, with
    /// documents told apart: sheets, slides, books and text.
    static func formatSymbol(_ job: CompactJob) -> String {
        if job.backendID == DocumentBackend.id {
            switch job.url.pathExtension.lowercased() {
            case "xlsx", "ods", "numbers": return "tablecells"
            case "pptx", "odp", "key": return "rectangle.on.rectangle"
            case "epub": return "book"
            default: return "doc.text"
            }
        }
        return BackendRegistry.shared.backend(id: job.backendID)?.symbol ?? "doc"
    }

    /// "a.circle" for A. Letters outside a to z, such as É, share a generic
    /// character symbol, and "#" gets the number sign.
    static func letterSymbol(_ letter: String) -> String {
        if letter == "#" { return "number.circle" }
        let lower = letter.lowercased()
        guard lower.count == 1, let scalar = lower.unicodeScalars.first, ("a"..."z").contains(scalar) else {
            return "character.circle"
        }
        return "\(lower).circle"
    }
}

extension JobGrouping {
    /// The column whose sort also orders these sections.
    var column: JobColumn? {
        switch self {
        case .name: .name
        case .size: .original
        default: nil
        }
    }
}

extension CompactJob {
    /// Percent saved by the result, or by the estimate before a run.
    var reduction: Int? {
        guard let basis = actualSize ?? estimatedSize else { return nil }
        return ByteFormat.reduction(from: originalSize, to: basis)
    }
}
