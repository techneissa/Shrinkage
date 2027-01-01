import AVFoundation
import Foundation
import Testing
@testable import Shrinkage

extension VideoTests {
/// HDR sources stay HDR with HEVC and Keep, and become BT.709 SDR otherwise.
struct VideoHDRTests {
    private struct Result {
        let codec: FourCharCode
        let transfer: String?
        let primaries: String?
        /// HEVC `general_profile_idc`: 1 is Main (8-bit), 2 is Main 10.
        let hevcProfile: Int?
        let isHDR: Bool
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageHDR-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func inspect(_ url: URL) async throws -> Result {
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        let (formats, characteristics) = try await track.load(.formatDescriptions, .mediaCharacteristics)
        let format = try #require(formats.first)
        let atoms = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
        ) as? [String: Any]
        let hvcC = atoms?["hvcC"] as? Data
        return Result(
            codec: CMFormatDescriptionGetMediaSubType(format),
            transfer: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
            primaries: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String,
            hevcProfile: hvcC.flatMap { $0.count > 1 ? Int($0[$0.startIndex + 1] & 0x1F) : nil },
            isHDR: characteristics.contains(.containsHDRVideo)
        )
    }

    private func shrink(_ source: URL, in dir: URL, codec: VideoCodec, hdr: VideoHDR) async throws -> Result {
        var settings = VideoSettings()
        settings.codec = codec
        settings.hdr = hdr
        settings.maxDimension = 180
        let out = dir.appending(path: "\(codec.rawValue)-\(hdr.rawValue).mp4")
        try await VideoBackend().compact(source, to: out, settings: settings)
        let track = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 320, height: 180))
        return try await inspect(out)
    }

    @Test(arguments: [AVVideoTransferFunction_SMPTE_ST_2084_PQ])
    func hdrIsKeptWithHEVC(transfer: String) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "hdr.mov")
        try await Fixtures.writeHDRMovie(to: mov, width: 640, height: 360, frames: 24, transfer: transfer)
        #expect(try await VideoBackend().summary(of: mov) == "360p HDR · 0:01")

        let result = try await shrink(mov, in: dir, codec: .hevc, hdr: .keep)
        #expect(result.codec == kCMVideoCodecType_HEVC)
        #expect(result.hevcProfile == 2)
        #expect(result.transfer == transfer)
        #expect(result.primaries == AVVideoColorPrimaries_ITU_R_2020)
        #expect(result.isHDR)
    }

    /// The 10-bit PQ codes at the sampled columns of the ramp the fixture
    /// writes are 66, 173, 283, 392, 503, 612, 723, 831 and 938. A tone
    /// map, as ffmpeg's VideoToolbox one does it, gives these 8-bit codes
    /// (17, 35, 63, 107, 175, 226, 235, 235, 235 there); a plain rescale
    /// of the HDR codes gives 17, 44, 71, 98, 126, 153, 181, 208, 234 and
    /// a picture that is dim and flat.
    static let sampledColumns = [0, 80, 160, 240, 320, 400, 480, 560, 639]
    static let toneMappedPQ = [17, 35, 63, 106, 174, 225, 234, 234, 234]

    @Test(arguments: [VideoCodec.hevc])
    func pqIsToneMappedNotRescaled(codec: VideoCodec) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "ramp.mov")
        try await Fixtures.writeHDRMovie(to: mov, width: 640, height: 360, frames: 24, ramp: true)

        var settings = VideoSettings()
        settings.codec = codec
        settings.hdr = .sdr
        settings.maxDimension = 360
        let out = dir.appending(path: "ramp-out.mp4")
        try await VideoBackend().compact(mov, to: out, settings: settings)

        let luma = try await FramePixels.luma(of: out, at: Self.sampledColumns.map { ($0, 180) })
        for (value, expected) in zip(luma, Self.toneMappedPQ) {
            #expect(abs(value - expected) <= 8, "luma \(luma), expected about \(Self.toneMappedPQ)")
        }
    }
}
}

/// Decoded 8-bit pixels of a clip's first frame.
enum FramePixels {
    /// Luma, video range, at each (x, y) of the stored frame.
    static func luma(of url: URL, at points: [(x: Int, y: Int)]) async throws -> [Int] {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        reader.add(output)
        #expect(reader.startReading())
        let sample = try #require(output.copyNextSampleBuffer(), "no frame: \(String(describing: reader.error))")
        let pixels = try #require(CMSampleBufferGetImageBuffer(sample))
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, 0)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        return points.map { Int(base[$0.y * stride + $0.x]) }
    }
}
