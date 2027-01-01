import Testing
@testable import Shrinkage

struct AppVersionTests {
    @Test func comparesNumerically() {
        #expect(AppVersion("1.10")! > AppVersion("1.9")!)
        #expect(AppVersion("2.0")! > AppVersion("1.99.99")!)
        #expect(AppVersion("1.0")! == AppVersion("1.0.0")!)
        #expect(AppVersion("1.0.1")! > AppVersion("1.0")!)
    }
}
