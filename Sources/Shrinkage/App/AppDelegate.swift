import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        TextFieldPolicy.installLaunchDefaults()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Finder's Services menu lists the services in Info.plist.
        NSApp.servicesProvider = self
        DispatchQueue.global(qos: .utility).async { Leftovers.sweepScratch() }
        TextFieldPolicy.installObserver()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Unsupported files are passed through so the model can refuse them
        // with a message instead of dropping them silently.
        PendingOpen.urls.append(contentsOf: urls)
        NotificationCenter.default.post(name: .openFiles, object: nil)
    }

    // MARK: - Services

    /// "Shrink with Shrinkage": lists the files and folders and shrinks them.
    @objc func shrinkFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        receive(pasteboard, shrink: true)
    }

    /// "Add to Shrinkage": lists them for a look at the settings first.
    @objc func addFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        receive(pasteboard, shrink: false)
    }

    private func receive(_ pasteboard: NSPasteboard, shrink: Bool) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return }
        if shrink {
            PendingOpen.shrinkURLs.append(contentsOf: urls)
        } else {
            PendingOpen.urls.append(contentsOf: urls)
        }
        NSApp.activate()
        NotificationCenter.default.post(name: .openFiles, object: nil)
    }

    /// Closing the window quits the app. Not while it hosts the tests,
    /// which open and drop windows of their own: the last one going would
    /// end the run part way.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !Self.isHostingTests
    }

    static let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Child processes outlive the app unless stopped, and a Ghostscript run
    /// would keep writing after the window is gone.
    func applicationWillTerminate(_ notification: Notification) {
        Subprocess.terminateAll()
    }
}
