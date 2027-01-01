import Foundation

enum ByteFormat {
    static func string(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: bytes)
    }

    static func reduction(from original: Int64, to compressed: Int64) -> Int? {
        guard original > 0 else { return nil }
        let ratio = 1 - Double(compressed) / Double(original)
        return Int((ratio * 100).rounded())
    }

    /// "12% smaller", "40% larger" or "Same size", with a leading "~" when
    /// the figure is an estimate.
    static func savingsLabel(reduction: Int, estimated: Bool) -> String {
        let prefix = estimated ? "~" : ""
        switch reduction {
        case ..<0: return "\(prefix)\(-reduction)% larger"
        case 0: return "\(prefix)Same size"
        default: return "\(prefix)\(reduction)% smaller"
        }
    }

    /// The short form for the list's Saved column: "12%", "0%" or "Larger".
    static func savingsCell(reduction: Int, estimated: Bool) -> String {
        let prefix = estimated ? "~" : ""
        return reduction < 0 ? "\(prefix)Larger" : "\(prefix)\(reduction)%"
    }
}
