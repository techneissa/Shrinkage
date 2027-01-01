import Foundation
import Testing
@testable import Shrinkage

struct PDFBackendArgumentsTests {
    /// Ghostscript reads `%` in the output name as a page number pattern.
    @Test func percentInOutputPathIsLiteral() {
        let args = PDFBackend.arguments(
            source: URL(fileURLWithPath: "/in/100% done/a.pdf"),
            destination: URL(fileURLWithPath: "/out/Sale 20% off.pdf"),
            settings: PDFSettings()
        )
        #expect(args.contains("-sOutputFile=/out/Sale 20%% off.pdf"))
        // The input is a plain path, not a pattern.
        #expect(args.last == "/in/100% done/a.pdf")
    }
}
