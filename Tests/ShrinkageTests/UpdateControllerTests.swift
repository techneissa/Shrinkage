import Foundation
import Testing
@testable import Shrinkage

@MainActor
struct UpdateControllerTests {
    private func makeDefaults() -> UserDefaults {
        let name = "dev.techneissa.ShrinkageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private let feed = UpdateFeed(url: URL(string: "https://updates.test/latest.json")!)

    /// Only a launch argument turns on installing without a click.
    @Test func savedPreferenceCannotInstallWithoutAClick() {
        let defaults = makeDefaults()
        defaults.set("YES", forKey: "updateInstallWhenFound")
        defaults.set(true, forKey: "updateInstallWhenFound")
        defaults.set("http://127.0.0.1:1/latest.json", forKey: UpdateFeed.overrideKey)
        defaults.set(Date(), forKey: "updateLastCheck")
        let updates = UpdateController(feed: feed, defaults: defaults)
        updates.checkIfDue()
        #expect(updates.state == .idle)
    }
}
