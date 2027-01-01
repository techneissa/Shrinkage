import SwiftUI

/// The tabs of the Settings window, in toolbar order. A new tab is a case
/// here and a view in `SettingsWindow`.
enum SettingsTab: String, CaseIterable, Identifiable {
    case appearance
    case metadata
    case about

    /// Remembers the last tab between launches.
    static let storageKey = "settingsTab"

    /// A value saved by another version that names no tab here opens the
    /// first tab.
    init(stored: String) {
        self = SettingsTab(rawValue: stored) ?? .appearance
    }

    var id: Self { self }

    var title: String {
        switch self {
        case .appearance: "Appearance"
        case .metadata: "Metadata"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .appearance: "paintpalette"
        case .metadata: "tag"
        case .about: "info.circle"
        }
    }
}

/// The standard Settings window (⌘,), with a toolbar of tabs.
struct SettingsWindow: View {
    @Environment(UpdateController.self) private var updates
    @Environment(ShrinkageModel.self) private var model
    @AppStorage(SettingsTab.storageKey) private var storedTab = SettingsTab.appearance.rawValue
    @AppStorage(AppTheme.storageKey) private var storedTheme = AppTheme.standard.rawValue

    private var selection: Binding<SettingsTab> {
        Binding { SettingsTab(stored: storedTab) } set: { storedTab = $0.rawValue }
    }

    private var theme: Binding<AppTheme> {
        Binding { AppTheme(stored: storedTheme) } set: { storedTheme = $0.rawValue }
    }

    var body: some View {
        TabView(selection: selection) {
            ForEach(SettingsTab.allCases) { tab in
                content(for: tab)
                    .themedWindowBackground()
                    // A plain image, not a symbol name: the toolbar redraws a
                    // selected symbol with its fill layers, which turns the
                    // palette into a solid blob.
                    .tabItem {
                        Label {
                            Text(tab.title)
                        } icon: {
                            Image(nsImage: NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title) ?? NSImage())
                        }
                    }
                    .tag(tab)
            }
        }
        .focusEffectDisabled()
    }

    @ViewBuilder
    private func content(for tab: SettingsTab) -> some View {
        switch tab {
        case .appearance: AppearanceTab(selection: theme)
        case .metadata: MetadataTab(model: model)
        case .about: AboutTab(updates: updates)
        }
    }
}
