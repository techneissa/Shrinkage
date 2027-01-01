import CoreMedia
import Foundation

extension CMTime {
    /// `1:05` or `1:02:03`.
    var clockLabel: String {
        CMTime.clockLabel(seconds: seconds)
    }

    static func clockLabel(seconds: Double) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded())) : 0
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}
