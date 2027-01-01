import SwiftUI

@main
struct ShrinkageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = ShrinkageModel()
    @State private var updates: UpdateController
    @AppStorage(AppTheme.storageKey) private var storedTheme = AppTheme.standard.rawValue

    init() {
        let updates = UpdateController()
        _updates = State(initialValue: updates)
        if !AppDelegate.isHostingTests {
            Task { @MainActor in
                updates.checkIfDue()
            }
        }
    }

    private var theme: AppTheme { AppTheme(stored: storedTheme) }

    var body: some Scene {
        // A `Window`, not a `WindowGroup`: with document types declared, a
        // WindowGroup opens one window per file handed over by Finder.
        Window("Shrinkage", id: "main") {
            ContentView()
                .environment(model)
                .environment(updates)
                .environment(\.appTheme, theme)
                .background(WindowTheming(theme: theme))
                .background(WindowFrameAutosave(name: "MainWindow"))
                .background(NoInitialTextFocus())
                // Reaches every text field in the window through the environment.
                .autocorrectionDisabled()
        }
        .defaultSize(width: 800, height: 860)
        .windowResizability(.contentMinSize)
        .commands {
            AppInfoCommands(updates: updates)

            CommandGroup(replacing: .newItem) {
                Button("Add Files…") { model.chooseFiles() }
                    .keyboardShortcut("o")
            }

            CommandGroup(after: .newItem) {
                Divider()
                Button(shrinkTitle) { model.compress() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!model.canCompress)
                Button("Shrink Selected") { model.compress(only: model.selection) }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(!model.canCompress || model.selection.isEmpty)
                Button("Stop Shrinking") { model.cancel() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!model.isCompressing)
                Divider()
                Button("Show in Finder") { model.revealOriginals(model.selection) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.selection.isEmpty)
                Button("Show Result in Finder") { model.revealResults(model.selection) }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(!model.hasResults(in: model.selection))
                Button("Open Output Folder") { model.revealLastOutputFolder() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(model.lastOutputFolder == nil)
            }

            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Copy Path") { model.copyPaths(model.selection) }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                    .disabled(model.selection.isEmpty)
                Button("Quick Look") { model.quickLook(model.selection) }
                    .keyboardShortcut("y")
                    .disabled(model.selection.isEmpty)
                Divider()
                Button("Remove from List") { model.removeSelected() }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(model.selection.isEmpty)
                Button("Remove Finished") { model.removeFinished() }
                    .disabled(!model.jobs.contains(where: \.isDone))
                Button("Clear List") { model.removeAll() }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .disabled(model.jobs.isEmpty || model.isCompressing)
            }
        }

        Settings {
            SettingsWindow()
                .environment(model)
                .environment(updates)
                .environment(\.appTheme, theme)
                .background(WindowTheming(theme: theme))
                .background(NoInitialTextFocus())
                .autocorrectionDisabled()
        }
    }

    private var shrinkTitle: String {
        switch model.jobs.count {
        case 0, 1: return "Shrink"
        default: return "Shrink All"
        }
    }
}

/// About and Check for Updates both open Settings › About, where the
/// version, links and update status live.
private struct AppInfoCommands: Commands {
    let updates: UpdateController
    @Environment(\.openSettings) private var openSettings

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Shrinkage") { showAbout() }
            Button("Check for Updates…") {
                showAbout()
                updates.check(userInitiated: true)
            }
        }
    }

    private func showAbout() {
        UserDefaults.standard.set(SettingsTab.about.rawValue, forKey: SettingsTab.storageKey)
        openSettings()
        NSApp.activate()
    }
}
