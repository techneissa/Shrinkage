import Foundation
import Testing
@testable import Shrinkage

struct OutputSettingsTests {
    @Test func decodingOlderSettingsWithoutGroupingKey() throws {
        let json = #"{"outputFolderName":"tiny","rootFolder":"file:///tmp/"}"#
        let decoded = try JSONDecoder().decode(OutputSettings.self, from: Data(json.utf8))
        #expect(decoded.outputFolderName == "tiny")
        #expect(decoded.groupsByType == false)
    }
}
