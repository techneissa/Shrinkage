import Foundation
import Testing
@testable import Shrinkage

struct BackendRegistryTests {
    private let registry = BackendRegistry.shared

    @Test(arguments: ["notes.txt", "archive.zip", "old.doc"])
    func refusesUnknownTypes(name: String) {
        #expect(registry.backend(for: URL(fileURLWithPath: "/nowhere/\(name)")) == nil)
    }
}
