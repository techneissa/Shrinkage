import Foundation
import Testing
@testable import Shrinkage

struct VideoSettingsTests {
    /// "1080p" means 1080 lines on the shorter side, whatever the orientation.
    @Test func scalesShortSideAndKeepsEvenDimensions() {
        var settings = VideoSettings()
        settings.maxDimension = 1080
        #expect(settings.outputSize(for: CGSize(width: 3840, height: 2160)) == CGSize(width: 1920, height: 1080))
        #expect(settings.outputSize(for: CGSize(width: 2160, height: 3840)) == CGSize(width: 1080, height: 1920))
        #expect(settings.outputSize(for: CGSize(width: 1080, height: 1920)) == CGSize(width: 1080, height: 1920))
        settings.maxDimension = 720
        #expect(settings.outputSize(for: CGSize(width: 1440, height: 1080)) == CGSize(width: 960, height: 720))
        #expect(settings.outputSize(for: CGSize(width: 2000, height: 1001)) == CGSize(width: 1438, height: 720))
    }

    @Test func roundTripsAndSurvivesBadValues() throws {
        var settings = VideoSettings()
        settings.hdr = .sdr
        settings.targetSize = 50_000_000
        let decoded = try JSONDecoder().decode(VideoSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)

        let json = #"{"codec":"av1","hdr":"dolby","targetSize":25000000}"#
        let fallback = try JSONDecoder().decode(VideoSettings.self, from: Data(json.utf8))
        #expect(fallback.codec == .hevc)
        #expect(fallback.hdr == .keep)
        #expect(fallback.targetSize == 25_000_000)
    }
}
