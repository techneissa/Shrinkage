import Foundation

/// One line of the activity log under the settings: a file that finished,
/// one that finished with a warning or was turned away, and one that failed.
struct LogEntry: Identifiable, Equatable, Sendable {
    enum Kind: Sendable, CaseIterable {
        case success, warning, error
    }

    let id = UUID()
    let date: Date
    let kind: Kind
    let text: String
    /// The sizes of a file that finished, for the log's totals.
    var result: LogResult? = nil
}

/// A finished file's kind and sizes.
struct LogResult: Equatable, Sendable {
    /// The backend's display name, such as "PDF" or "Image".
    let kind: String
    let original: Int64
    let size: Int64
}

/// How many lines of each kind the log holds, for its collapsed summary.
struct LogCounts: Equatable, Sendable {
    var success = 0
    var warning = 0
    var error = 0

    init(_ entries: [LogEntry] = []) {
        for entry in entries {
            switch entry.kind {
            case .success: success += 1
            case .warning: warning += 1
            case .error: error += 1
            }
        }
    }
}

/// What the finished files of the log add up to, per kind in the order
/// they first finished, for the log's one-line header. Three wordings from
/// long to short, so the header can take the longest that fits.
struct LogTotals: Equatable, Sendable {
    struct Group: Equatable, Sendable {
        let kind: String
        var count = 0
        var original: Int64 = 0
        var size: Int64 = 0
    }

    private(set) var groups: [Group] = []

    init(_ entries: [LogEntry]) {
        for result in entries.compactMap(\.result) {
            if let index = groups.firstIndex(where: { $0.kind == result.kind }) {
                groups[index].count += 1
                groups[index].original += result.original
                groups[index].size += result.size
            } else {
                groups.append(Group(kind: result.kind, count: 1, original: result.original, size: result.size))
            }
        }
    }

    var isEmpty: Bool { groups.isEmpty }

    /// "3 PDFs 1 GB → 100 MB · 2 images 500 MB → 98 MB"
    var full: String {
        groups.map { "\(Self.noun($0.kind, count: $0.count)) \(ByteFormat.string($0.original)) → \(ByteFormat.string($0.size))" }
            .joined(separator: " · ")
    }

    /// "3 PDFs ↓ 900 MB · 2 images ↓ 402 MB"
    var compact: String {
        groups.map { "\(Self.noun($0.kind, count: $0.count)) \(Self.saved($0.original, $0.size))" }
            .joined(separator: " · ")
    }

    /// "5 files 1.4 GB → 198 MB"
    var total: String {
        let count = groups.reduce(0) { $0 + $1.count }
        let original = groups.reduce(Int64(0)) { $0 + $1.original }
        let size = groups.reduce(Int64(0)) { $0 + $1.size }
        return "\(count) file\(count == 1 ? "" : "s") \(ByteFormat.string(original)) → \(ByteFormat.string(size))"
    }

    /// An arrow and how much smaller the files got, or larger.
    private static func saved(_ original: Int64, _ size: Int64) -> String {
        size <= original ? "↓ \(ByteFormat.string(original - size))" : "↑ \(ByteFormat.string(size - original))"
    }

    /// "1 PDF", "3 PDFs", "2 images", "1 audio file". "PDF" stays as it is;
    /// the other names read better in lowercase.
    static func noun(_ kind: String, count: Int) -> String {
        var word = kind == kind.uppercased() ? kind : kind.lowercased()
        // "Audio" is not a countable noun on its own.
        if word == "audio" { word = "audio file" }
        return "\(count) \(word)\(count == 1 ? "" : "s")"
    }
}
