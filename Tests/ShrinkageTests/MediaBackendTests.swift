import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VideoToolbox
@testable import Shrinkage

extension VideoTests {
/// End-to-end runs of the media and document backends on synthesized files.
/// The limit turns a stuck encoder into a failure instead of a hung run.
@Suite(.timeLimit(.minutes(2)))
struct MediaBackendTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ShrinkageMedia-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Audio

    /// Voice memos are often 8 or 16 kHz mono; the top bitrate must still encode.
    @Test(arguments: [8_000])
    func lowSampleRateMonoAtHighBitrate(sampleRate: Int) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "memo.wav")
        try Fixtures.writeWAV(to: wav, seconds: 1, sampleRate: sampleRate)

        var settings = AudioSettings()
        settings.bitrate = AudioSettings.bitratePresets.max()!
        settings.mono = true
        let out = dir.appending(path: "memo.m4a")
        try await AudioBackend().compact(wav, to: out, settings: settings)
        #expect(try await AVURLAsset(url: out).loadTracks(withMediaType: .audio).count == 1)
    }

    /// Lossless keeps a 24-bit 96 kHz master as it is, surround included.
    @Test(arguments: [6])
    func losslessKeepsDepthRateAndChannels(channels: Int) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "master.wav")
        try Fixtures.writePCM(to: wav, seconds: 1, sampleRate: 96_000, channels: channels, bitDepth: 24)

        var settings = AudioSettings()
        settings.format = .alac
        let backend = AudioBackend()
        let out = dir.appending(path: "master.m4a")
        try await backend.compact(wav, to: out, settings: settings)

        let track = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .audio).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee)
        #expect(asbd.mFormatID == kAudioFormatAppleLossless)
        #expect(asbd.mSampleRate == 96_000)
        #expect(Int(asbd.mChannelsPerFrame) == channels)
        #expect(asbd.mFormatFlags == kAppleLosslessFormatFlag_24BitSourceData)

        // The estimate assumes about 60% of the PCM size.
        let estimate = Double(try await backend.estimate(wav, settings: settings))
        #expect(abs(estimate - 96_000 * Double(channels) * 3 * 0.6) < 1_000)

        settings.mono = true
        try await backend.compact(wav, to: out, settings: settings)
        let mono = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .audio).first)
        let monoFormat = try #require(try await mono.load(.formatDescriptions).first)
        #expect(CMAudioFormatDescriptionGetStreamBasicDescription(monoFormat)?.pointee.mChannelsPerFrame == 1)
    }

    /// With a target size, AAC takes the highest allowed bitrate that fits.
    @Test func aacFitsTheTargetSize() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "talk.wav")
        try Fixtures.writeWAV(to: wav, seconds: 20)

        var settings = AudioSettings()
        settings.bitrate = 256
        settings.targetSize = 200_000
        let backend = AudioBackend()
        let estimate = try await backend.estimate(wav, settings: settings)
        #expect(estimate <= settings.targetSize)
        #expect(estimate > settings.targetSize * 3 / 4)

        let out = dir.appending(path: "talk.m4a")
        try await backend.compact(wav, to: out, settings: settings)
        let size = try out.fileSize()
        #expect(size <= settings.targetSize)
        // A pure tone needs fewer bits than speech or music.
        #expect(abs(Double(size - estimate)) < Double(estimate) * 0.25)

        // Lossless ignores the target.
        settings.format = .alac
        #expect(try await backend.estimate(wav, settings: settings) > settings.targetSize)
    }

    // MARK: Video

    /// PCM audio, common in camera files, is copied or re-encoded but never
    /// stops the video from converting.
    @Test(arguments: [VideoAudio.keep])
    func movieWithPCMAudioKeepsItsSound(audio: VideoAudio) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "camera.mov")
        try await Fixtures.writeMovie(to: mov, width: 320, height: 240, frames: 24, pcmAudio: true)

        var settings = VideoSettings()
        settings.codec = .h264
        settings.audio = audio
        let backend = VideoBackend()
        #expect(try await backend.estimate(mov, settings: settings) > 0)
        let out = dir.appending(path: backend.outputFileName(for: mov, settings: settings))
        try await backend.compact(mov, to: out, settings: settings)

        let asset = AVURLAsset(url: out)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    }

    /// Stopping a conversion part way ends promptly with a cancellation.
    @Test func cancellingAVideoStopsIt() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "long.mov")
        try await Fixtures.writeMovie(to: mov, width: 640, height: 360, frames: 240)

        var settings = VideoSettings()
        settings.maxDimension = 0
        let out = dir.appending(path: "long.mp4")
        let task = Task { try await VideoBackend().compact(mov, to: out, settings: settings) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// With a target size the video takes what the budget leaves after the
    /// sound, and the result fits.
    @Test(arguments: [VideoCodec.hevc])
    func videoFitsTheTargetSize(codec: VideoCodec) async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "clip.mov")
        try await Fixtures.writeMovie(to: mov, width: 640, height: 360, frames: 240, pcmAudio: true)

        var settings = VideoSettings()
        settings.codec = codec
        settings.quality = .high
        settings.audio = .aac
        settings.targetSize = 400_000
        let backend = VideoBackend()
        let estimate = try await backend.estimate(mov, settings: settings)
        #expect(estimate <= settings.targetSize)
        #expect(estimate > settings.targetSize * 9 / 10)

        let out = dir.appending(path: "clip.mp4")
        try await backend.compact(mov, to: out, settings: settings)
        #expect(try out.fileSize() <= settings.targetSize)
    }

    // MARK: Image

    /// An animated GIF kept as GIF keeps every frame and its timing.
    @Test func animatedGIFKeepsItsFrames() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let gif = dir.appending(path: "anim.gif")
        try Fixtures.writeGIF(to: gif, width: 200, height: 100, frames: 4)

        var settings = ImageSettings()
        settings.maxDimension = 100
        let backend = ImageBackend()
        let out = dir.appending(path: backend.outputFileName(for: gif, settings: settings))
        #expect(out.pathExtension == "gif")
        try await backend.compact(gif, to: out, settings: settings)

        let source = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 4)
        #expect(try ImageBackend.pixelSize(of: out) == (100, 50))
        let frame = CGImageSourceCopyPropertiesAtIndex(source, 1, nil) as? [CFString: Any]
        let gifInfo = frame?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        #expect((gifInfo?[kCGImagePropertyGIFDelayTime] as? Double ?? 0) > 0.05)

        // A still format takes the first frame only.
        settings.format = .jpeg
        let still = dir.appending(path: backend.outputFileName(for: gif, settings: settings))
        try await backend.compact(gif, to: still, settings: settings)
        #expect(CGImageSourceGetCount(try #require(CGImageSourceCreateWithURL(still as CFURL, nil))) == 1)
    }

    /// A phone video's date, location and title survive, and none of them
    /// without "Keep metadata".
    @Test func videoKeepsMetadataUnlessAskedNotTo() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appending(path: "phone.mov")
        try await Fixtures.writeMovie(to: clip, width: 320, height: 240, frames: 12, metadata: [
            Fixtures.metadataItem(.quickTimeMetadataLocationISO6709, "+52.3600+004.8852/"),
            Fixtures.metadataItem(.quickTimeMetadataCreationDate, "2025-08-27T16:30:00+0200"),
            Fixtures.metadataItem(.quickTimeMetadataTitle, "Louvre"),
        ])

        func values(_ url: URL) async throws -> [String: String] {
            var found: [String: String] = [:]
            for item in try await AVURLAsset(url: url).load(.metadata) {
                guard let identifier = item.identifier?.rawValue else { continue }
                found[identifier] = try await item.load(.stringValue)
            }
            return found
        }
        let kept = dir.appending(path: "kept.mov")
        try await VideoBackend().compact(clip, to: kept, settings: VideoSettings()) { _ in }
        let keptValues = try await values(kept)
        #expect(keptValues[AVMetadataIdentifier.quickTimeMetadataLocationISO6709.rawValue] == "+52.3600+004.8852/", "\(keptValues)")
        #expect(keptValues[AVMetadataIdentifier.quickTimeMetadataCreationDate.rawValue] == "2025-08-27T16:30:00+0200")
        #expect(keptValues[AVMetadataIdentifier.quickTimeMetadataTitle.rawValue] == "Louvre")

        var settings = VideoSettings()
        settings.keepMetadata = false
        let stripped = dir.appending(path: "stripped.mov")
        try await VideoBackend().compact(clip, to: stripped, settings: settings) { _ in }
        #expect(try await values(stripped).isEmpty)
    }

    /// A song's title, artist and cover art survive, and none of them
    /// without "Keep metadata". ffmpeg only makes the tagged source.
    @Test(.enabled(if: FFmpeg.locate() != nil))
    func audioKeepsTagsAndCoverArtUnlessAskedNotTo() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ffmpeg = try #require(FFmpeg.locate())
        let song = dir.appending(path: "song.m4a")
        try await ffmpeg.ffmpeg.run(arguments: [
            "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
            "-f", "lavfi", "-i", "color=c=red:s=64x64:d=1", "-map", "0:a", "-map", "1:v", "-frames:v", "1",
            "-c:a", "aac", "-b:a", "256k", "-c:v", "png", "-disposition:v", "attached_pic",
            "-metadata", "title=Night Train", "-metadata", "artist=The Band", "-f", "ipod", song.path,
        ])

        func tags(_ url: URL) async throws -> (title: String?, artist: String?, hasArt: Bool) {
            let items = try await AVURLAsset(url: url).load(.commonMetadata)
            func first(_ key: AVMetadataKey) async throws -> AVMetadataItem? {
                AVMetadataItem.metadataItems(from: items, withKey: key, keySpace: .common).first
            }
            return (
                try await first(.commonKeyTitle)?.load(.stringValue),
                try await first(.commonKeyArtist)?.load(.stringValue),
                try await first(.commonKeyArtwork) != nil
            )
        }
        var settings = AudioSettings()
        settings.bitrate = 64
        let kept = dir.appending(path: "kept.m4a")
        try await AudioBackend().compact(song, to: kept, settings: settings) { _ in }
        let keptTags = try await tags(kept)
        #expect(keptTags.title == "Night Train")
        #expect(keptTags.artist == "The Band")
        #expect(keptTags.hasArt)

        settings.keepMetadata = false
        let stripped = dir.appending(path: "stripped.m4a")
        try await AudioBackend().compact(song, to: stripped, settings: settings) { _ in }
        let strippedTags = try await tags(stripped)
        #expect(strippedTags.title == nil && strippedTags.artist == nil && !strippedTags.hasArt)
    }
}
}

enum Fixtures {
    static func writeWAV(to url: URL, seconds: Int, sampleRate: Int = 44_100) throws {
        let frames = seconds * sampleRate
        var pcm = Data(capacity: frames * 4)
        for i in 0..<frames {
            let value = Int16(sin(Double(i) / Double(sampleRate) * 440 * 2 * .pi) * 12_000)
            for _ in 0..<2 { withUnsafeBytes(of: value.littleEndian) { pcm.append(contentsOf: $0) } }
        }
        var data = Data()
        func append(_ string: String) { data.append(contentsOf: Array(string.utf8)) }
        func append32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append("RIFF"); append32(UInt32(36 + pcm.count)); append("WAVE")
        append("fmt "); append32(16); append16(1); append16(2)
        append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 4)); append16(4); append16(16)
        append("data"); append32(UInt32(pcm.count)); data.append(pcm)
        try data.write(to: url)
    }

    static func makeImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        for y in stride(from: 0, to: height, by: 8) {
            for x in stride(from: 0, to: width, by: 8) {
                context.setFillColor(CGColor(red: Double(x % 255) / 255, green: Double(y % 255) / 255, blue: Double((x + y) % 255) / 255, alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 8, height: 8))
            }
        }
        return context.makeImage()!
    }

    static func writeJPEG(to url: URL, width: Int, height: Int) throws {
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, makeImage(width: width, height: height), [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    static func writeGIF(to url: URL, width: Int, height: Int, frames: Int) throws {
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil)!
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        for _ in 0..<frames {
            CGImageDestinationAddImage(destination, makeImage(width: width, height: height), [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1],
            ] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
    }

    /// A metadata item as a phone or camera writes it.
    static func metadataItem(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    /// 24 fps H.264, with an optional 48 kHz stereo PCM track of silence
    /// and optional metadata, such as a phone's location and date.
    static func writeMovie(
        to url: URL, width: Int, height: Int, frames: Int, pcmAudio: Bool = false, metadata: [AVMetadataItem] = []
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.metadata = metadata
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        ])
        writer.add(input)
        let audioInput = pcmAudio ? AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]) : nil
        if let audioInput { writer.add(audioInput) }
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let image = makeImage(width: width, height: height)
        let started = ContinuousClock.now
        // Whichever side the writer is ready for goes next; it interleaves
        // the tracks and stops taking one that runs too far ahead. A track is
        // marked finished at its last sample, or the writer waits for more of
        // it and never takes the rest of the other.
        var frame = 0
        var chunk = audioInput == nil ? frames : 0
        while frame < frames || chunk < frames {
            var appended = false
            if frame < frames, input.isReadyForMoreMediaData {
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
                let pixelBuffer = buffer!
                CVPixelBufferLockBaseAddress(pixelBuffer, [])
                let context = CGContext(
                    data: CVPixelBufferGetBaseAddress(pixelBuffer), width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                )!
                context.draw(image, in: CGRect(x: frame, y: 0, width: width, height: height))
                CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
                #expect(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 24)))
                frame += 1
                appended = true
                if frame == frames { input.markAsFinished() }
            }
            if chunk < frames, let audioInput, audioInput.isReadyForMoreMediaData {
                #expect(audioInput.append(try silence(frames: 2_000, at: chunk * 2_000)))
                chunk += 1
                appended = true
                if chunk == frames { audioInput.markAsFinished() }
            }
            if !appended { try await waitForWriter(writer, since: started) }
        }
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    /// A short pause while the writer catches up. A failed writer never
    /// becomes ready again, so the fixture stops with its error instead of
    /// waiting forever, and gives up after 30 seconds in any case.
    private static func waitForWriter(_ writer: AVAssetWriter, since start: ContinuousClock.Instant) async throws {
        if writer.status == .failed {
            throw writer.error ?? MediaError.failed("The fixture writer failed.")
        }
        guard ContinuousClock.now - start < .seconds(30) else {
            throw MediaError.failed("The fixture writer stopped taking samples.")
        }
        try await Task.sleep(for: .milliseconds(5))
    }

    /// Interleaved 16-bit stereo PCM at 48 kHz.
    private static func silence(frames: Int, at start: Int) throws -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
            mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
            magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        )
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: frames * 4, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: frames * 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block!, offsetIntoDestination: 0, dataLength: frames * 4)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: frames,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48_000),
            packetDescriptions: nil, sampleBufferOut: &sample
        )
        return try #require(sample)
    }

    /// A sine per channel in integer PCM, written through Core Audio. Six
    /// channels are tagged 5.1.
    static func writePCM(to url: URL, seconds: Double, sampleRate: Double, channels: Int, bitDepth: Int) throws {
        let layout = AVAudioChannelLayout(
            layoutTag: channels == 6 ? kAudioChannelLayoutTag_MPEG_5_1_A : kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
        )!
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, interleaved: false, channelLayout: layout
        )
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: bitDepth, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        if channels > 2 {
            settings[AVChannelLayoutKey] = Data(bytes: layout.layout, count: MemoryLayout<AudioChannelLayout>.size)
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<channels {
            let pitch = 220 * Double(channel + 1)
            for i in 0..<Int(frames) {
                buffer.floatChannelData![channel][i] = Float(sin(Double(i) / sampleRate * pitch * 2 * .pi) * 0.3)
            }
        }
        try file.write(from: buffer)
    }

    /// 24 fps 10-bit HEVC tagged BT.2020 with a PQ or HLG transfer function.
    /// With `ramp` the picture is a grey ramp from left to right, the 10-bit
    /// codes 64 to 939 with neutral colour, so a column's value is known.
    static func writeHDRMovie(
        to url: URL, width: Int, height: Int, frames: Int,
        transfer: String = AVVideoTransferFunction_SMPTE_ST_2084_PQ,
        ramp: Bool = false
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
            ],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let started = ContinuousClock.now
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await waitForWriter(writer, since: started) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            let pixelBuffer = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            // Ten-bit samples sit in the top bits of each 16-bit word.
            let luma = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)!
            let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            for y in 0..<height {
                let row = (luma + y * lumaRow).assumingMemoryBound(to: UInt16.self)
                for x in 0..<width {
                    row[x] = UInt16(ramp ? 64 + x * 875 / (width - 1) : 64 + (x * 3 + y + frame * 4) % 876) << 6
                }
            }
            let chroma = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)!
            let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            for y in 0..<height / 2 {
                let row = (chroma + y * chromaRow).assumingMemoryBound(to: UInt16.self)
                for x in 0..<width { row[x] = UInt16(ramp ? 512 : 384 + (x + y) % 256) << 6 }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, transfer as CFString, .shouldPropagate)
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            #expect(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 24)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    static func writeDOCX(to url: URL, image: URL) async throws {
        let root = url.deletingLastPathComponent().appending(path: "docx-src", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "word/media"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "_rels"), withIntermediateDirectories: true)
        try fm.copyItem(at: image, to: root.appending(path: "word/media/image1.jpeg"))
        try """
        <?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="jpeg" ContentType="image/jpeg"/><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>
        """.write(to: root.appending(path: "[Content_Types].xml"), atomically: true, encoding: .utf8)
        try """
        <?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
        """.write(to: root.appending(path: "_rels/.rels"), atomically: true, encoding: .utf8)
        try """
        <?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Hello</w:t></w:r></w:p></w:body></w:document>
        """.write(to: root.appending(path: "word/document.xml"), atomically: true, encoding: .utf8)
        try await Subprocess(executableURL: URL(fileURLWithPath: "/usr/bin/zip"))
            .run(arguments: ["-q", "-r", "-X", url.path, "."], currentDirectory: root)
    }
}
