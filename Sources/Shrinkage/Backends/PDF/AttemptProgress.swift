import Foundation

/// Shares one file's progress between the tries of a target size search.
/// How many tries a file needs is unknown up front, so the first gets half
/// the bar, each later one half of what is left, and the last possible try
/// the rest. The bar never runs backwards and a file that fits at once
/// jumps from half to done.
struct AttemptProgress: Sendable {
    let count: Int
    let report: ProgressHandler

    func handler(for attempt: Int) -> ProgressHandler {
        let start = 1 - pow(0.5, Double(attempt))
        let end = attempt >= count - 1 ? 1 : 1 - pow(0.5, Double(attempt + 1))
        let report = report
        return { fraction in
            report(start + (end - start) * min(max(fraction, 0), 1))
        }
    }
}
