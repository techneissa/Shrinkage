import Foundation
import Testing
@testable import Shrinkage

struct URLUniquifiedTests {
    private let url = URL(fileURLWithPath: "/tmp/out/report.pdf")

    /// Mac volumes ignore case and Unicode normalization by default, so
    /// these names are the same file.
    @Test func collidesIgnoringCaseAndNormalization() {
        let upper = URL(fileURLWithPath: "/tmp/out/Report.PDF")
        #expect(upper.uniquified(avoiding: [url.collisionKey]).path == "/tmp/out/Report 2.PDF")

        let composed = URL(fileURLWithPath: "/tmp/out/caf\u{E9}.jpg")
        let decomposed = URL(fileURLWithPath: "/tmp/out/cafe\u{301}.jpg")
        #expect(composed.collisionKey == decomposed.collisionKey)
    }
}
