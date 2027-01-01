import SwiftUI

/// Settings › Appearance: the theme for the whole app, applied at once.
struct AppearanceTab: View {
    @Binding var selection: AppTheme

    var body: some View {
        SettingsCard(title: "Theme", symbol: "paintpalette") {
            HStack(spacing: 14) {
                ForEach(AppTheme.allCases) { theme in
                    ThemeTile(theme: theme, isSelected: theme == selection) {
                        selection = theme
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 440)
        .focusEffectDisabled()
    }
}

/// One theme as a small window drawn in that theme, with its name below.
private struct ThemeTile: View {
    let theme: AppTheme
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ThemePreview()
                    .environment(\.appTheme, theme)
                    .frame(width: 112, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary),
                                          lineWidth: isSelected ? 2.5 : 1)
                    }
                Label(theme.title, systemImage: theme.symbol)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("\(theme.title) theme")
        .accessibilityLabel("\(theme.title) theme")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A miniature of the main window: title bar dots, the list and two cards.
private struct ThemePreview: View {
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 3) {
                ForEach([Color.red, .yellow, .green], id: \.self) { color in
                    Circle().fill(color.opacity(0.85)).frame(width: 5, height: 5)
                }
            }
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .themedSurface(.list, cornerRadius: 3)
            HStack(spacing: 5) {
                Color.clear.themedSurface(.card, cornerRadius: 3)
                Color.clear.themedSurface(.card, cornerRadius: 3)
                    .frame(width: 30)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { window }
        .accessibilityHidden(true)
    }

    /// The desktop can't blur into a preview, so Frosted shows a colourful
    /// one through a material instead.
    @ViewBuilder
    private var window: some View {
        switch theme {
        case .standard:
            Color(nsColor: .windowBackgroundColor)
        case .liquidGlass:
            LiquidBackdrop()
        case .frosted:
            LinearGradient(
                colors: [Color(red: 0.36, green: 0.55, blue: 0.95), Color(red: 0.75, green: 0.42, blue: 0.85), Color(red: 0.98, green: 0.62, blue: 0.40)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .overlay { Rectangle().fill(.regularMaterial) }
        }
    }
}
