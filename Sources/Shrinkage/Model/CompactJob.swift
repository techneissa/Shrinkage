import Foundation

struct CompactJob: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case queued
        case estimating
        case running
        case done
        case failed(String)
    }

    let id = UUID()
    let url: URL
    let backendID: String
    /// Backend-supplied description shown in the list, such as "12 pages".
    let summary: String
    let originalSize: Int64
    /// The file type in words, such as "PNG image", for grouping by format.
    var formatName = ""
    /// When the original was last changed, for grouping by date.
    var modified: Date?
    var estimatedSize: Int64?
    var actualSize: Int64?
    /// Where the last successful run wrote the result. Cleared when the
    /// settings change, because the file on disk no longer matches them.
    var outputURL: URL?
    var status: Status = .queued
    /// How far a running file is, 0 to 1. Nil while it is not running or
    /// its backend has not reported yet.
    var progress: Double?
    /// Why a finished result falls short, such as coming out larger. The
    /// file is done, but the row says so in orange.
    var warning: String?
    /// Settings this file uses instead of the shared defaults. Only the
    /// backend's own slice is ever read; the rest rides along unused.
    var overrides: BackendSettings?

    var name: String { url.lastPathComponent }
    var hasCustomSettings: Bool { overrides != nil }

    func settings(defaults: BackendSettings) -> BackendSettings {
        overrides ?? defaults
    }
    var isDone: Bool { status == .done }

    /// What falls short in a finished result, if anything. A result is kept
    /// even when larger (a new format was the point) and a target size is
    /// best effort, so neither fails the file, but both are worth a word.
    static func finishWarning(original: Int64, result: Int64, target: Int64) -> String? {
        if result > original {
            return "Larger than the original."
        }
        if (ByteFormat.reduction(from: original, to: result) ?? 0) < 1 {
            return "No smaller than the original."
        }
        if target > 0, result > target {
            return "Over the \(ByteFormat.string(target)) target; this is as small as it gets."
        }
        return nil
    }
    var isFailed: Bool {
        if case .failed = status { return true }
        return false
    }
}

/// One word of a row's settings line. `isCustom` marks a value the row's
/// own settings changed from the defaults.
struct SettingsTag: Hashable, Sendable {
    let text: String
    let isCustom: Bool
}
