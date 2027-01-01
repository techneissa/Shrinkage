import Foundation
import Testing
@testable import Shrinkage

struct AudioSettingsTests {
    /// Settings saved before target size existed keep their fields. The
    /// old Lossless choice becomes Apple Lossless; the old lossy one Same.
    @Test func decodesOlderSettings() throws {
        let json = #"{"format":"lossless","bitrate":192,"mono":true}"#
        let settings = try JSONDecoder().decode(AudioSettings.self, from: Data(json.utf8))
        #expect(settings.format == .alac)
        let lossy = try JSONDecoder().decode(AudioSettings.self, from: Data(#"{"format":"aac","bitrate":96}"#.utf8))
        #expect(lossy.format == .same)
        #expect(lossy.bitrate == 96)
        var mp3 = AudioSettings()
        mp3.format = .mp3
        #expect(try JSONDecoder().decode(AudioSettings.self, from: JSONEncoder().encode(mp3)).format == .mp3)
        #expect(settings.bitrate == 192)
        #expect(settings.mono)
        #expect(settings.targetSize == TargetSize.off)
    }
}
