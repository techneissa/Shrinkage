import SwiftUI

/// Amber-to-green ramp for compression results.
///
/// The reduction percentage drives the hue: a weak result stays amber, anything
/// near total stays green. The gradient spans the 50–95% band, which is where
/// scanned PDFs actually land; outside it the color clamps so it still reads as
/// a warning or a win. Saturation and brightness come from the color scheme so
/// the same hue stays legible in light and dark mode.
enum SavingsPalette {
    static let weakest = 50.0
    static let strongest = 95.0

    static func hue(forReduction percent: Int) -> Double {
        let span = (Double(percent) - weakest) / (strongest - weakest)
        let clamped = min(max(span, 0), 1)
        return 0.11 + clamped * 0.29
    }

    static func color(forReduction percent: Int, scheme: ColorScheme) -> Color {
        // A result that grows is a warning, not a point on the savings scale.
        if percent < 0 { return .orange }
        let saturation = scheme == .dark ? 0.72 : 0.95
        let brightness = scheme == .dark ? 1.0 : 0.72
        return Color(hue: hue(forReduction: percent), saturation: saturation, brightness: brightness)
    }
}
