import SwiftUI

/// How the whole app is drawn: the windows, every card, the file list and
/// the controls drawn by hand. Chosen in Settings › Appearance.
enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    /// The plain system look.
    case standard
    /// Panes and buttons of the system's Liquid Glass over a soft wash of
    /// colour. Before macOS 26, a translucent imitation.
    case liquidGlass
    /// Translucent windows that blur the desktop, with frosted-glass panes.
    case frosted

    /// Remembers the theme between launches.
    static let storageKey = "appTheme"

    /// A value saved by another version that names no theme here is Standard.
    init(stored: String) {
        self = AppTheme(rawValue: stored) ?? .standard
    }

    var id: Self { self }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .liquidGlass: "Liquid Glass"
        case .frosted: "Frosted"
        }
    }

    var symbol: String {
        switch self {
        case .standard: "macwindow"
        case .liquidGlass: "drop"
        case .frosted: "snowflake"
        }
    }

    /// The window lets the desktop show through.
    var isTranslucent: Bool { self == .frosted }

    /// Content runs under a transparent title bar, so the window's
    /// background is one surface from top to bottom.
    var extendsUnderTitleBar: Bool { self != .standard }
}

extension EnvironmentValues {
    @Entry var appTheme: AppTheme = .standard
    /// Off draws Liquid Glass's imitation even on macOS 26 and later. The
    /// system composites real glass on screen, so offscreen snapshots turn it
    /// off to picture something: the look macOS 14 and 15 get.
    @Entry var allowsSystemGlass: Bool = true
}
