import CoreGraphics
import Foundation

/// What ffprobe reports about a file: the first video stream that is not
/// cover art, the first audio stream, and how long the file runs.
struct MediaProbe: Sendable, Equatable {
    struct Video: Sendable, Equatable {
        /// Stream index in the file, for `-map 0:<index>`.
        let index: Int
        let codec: String
        /// Stored size, before rotation.
        let width: Int
        let height: Int
        /// Degrees the player turns the picture, a multiple of 90.
        let rotation: Int
        /// The rotation comes from a `rotate` stream tag (Matroska, WebM,
        /// AVI), not a display matrix. ffmpeg does not turn the picture for
        /// a tag, so the conversion has to.
        var rotatedByTag = false
        let frameRate: Float
        let colorPrimaries: String?
        let colorTransfer: String?
        let colorSpace: String?

        /// PQ or HLG.
        var isHDR: Bool {
            colorTransfer.map(MediaProbe.hdrTransfers.contains) == true
        }

        /// The size as shown. ffmpeg turns the picture upright while
        /// converting, so a portrait phone clip stored sideways comes out
        /// portrait and its output size is worked out from this.
        var displaySize: CGSize {
            rotation % 180 == 0
                ? CGSize(width: width, height: height)
                : CGSize(width: height, height: width)
        }

        /// The filter that turns a tag-rotated picture upright, which
        /// ffmpeg does by itself only for a display matrix. A tag value T
        /// turns the picture by -T degrees, as ffmpeg's own autorotate reads it.
        var uprightFilter: String? {
            guard rotatedByTag else { return nil }
            switch rotation {
            case 90: return "transpose=cclock"
            case 180: return "hflip,vflip"
            case 270: return "transpose=clock"
            default: return nil
            }
        }
    }

    struct Audio: Sendable, Equatable {
        let index: Int
        let codec: String
        let channels: Int
        let sampleRate: Double
        /// Bits per second, when the file says.
        let bitRate: Int?
        /// Depth a lossless copy keeps, by the rule `AudioBackend` uses.
        let losslessBitDepth: Int
        /// Whether the file says which speaker each channel is for.
        let hasLayout: Bool

        /// The stated bitrate, or a fair guess for the codec when a
        /// container such as WebM or Ogg leaves it out.
        var estimatedBitRate: Int {
            if let bitRate, bitRate > 0 { return bitRate }
            switch codec {
            case "ac3", "eac3", "dts": return 384_000 * max(1, channels) / 6
            case "flac", "alac", "wavpack", "ape", "tta", "mlp", "truehd":
                return Int(sampleRate * Double(channels * losslessBitDepth) * 0.6)
            default:
                if codec.hasPrefix("pcm_") { return Int(sampleRate) * channels * losslessBitDepth }
                return 128_000 * min(2, max(1, channels)) / 2
            }
        }
    }

    let duration: Double
    let video: Video?
    let audio: Audio?
    /// The stream holding cover art, a JPEG or PNG attached picture.
    var coverIndex: Int? = nil

    static let hdrTransfers: Set<String> = ["smpte2084", "arib-std-b67"]

    enum ParseError: LocalizedError {
        case unreadable

        var errorDescription: String? { "ffprobe could not read the file." }
    }

    /// Reads `ffprobe -print_format json -show_format -show_streams`.
    /// Anything printed around the JSON, such as a warning, is skipped.
    static func parse(_ output: String) throws -> MediaProbe {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end else {
            throw ParseError.unreadable
        }
        let data = Data(output[start...end].utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let raw = try? decoder.decode(Raw.self, from: data) else { throw ParseError.unreadable }
        let streams = raw.streams ?? []

        let video = streams.first { $0.codecType == "video" && $0.disposition?.attachedPic != 1 }.map { stream in
            Video(
                index: stream.index,
                codec: stream.codecName ?? "",
                width: stream.width ?? 0,
                height: stream.height ?? 0,
                rotation: rotation(of: stream),
                rotatedByTag: rotatedByTag(stream),
                frameRate: frameRate(of: stream),
                colorPrimaries: known(stream.colorPrimaries),
                colorTransfer: known(stream.colorTransfer),
                colorSpace: known(stream.colorSpace)
            )
        }
        let audio = streams.first { $0.codecType == "audio" }.map { stream in
            let codec = stream.codecName ?? ""
            let layout = stream.channelLayout ?? ""
            return Audio(
                index: stream.index,
                codec: codec,
                channels: max(1, stream.channels ?? 2),
                sampleRate: stream.sampleRate.flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil } ?? 44_100,
                bitRate: stream.bitRate.flatMap { Int($0) }
                    ?? (stream.tags?["BPS"] ?? stream.tags?["BPS-eng"]).flatMap { Int($0) },
                losslessBitDepth: losslessBitDepth(
                    codec: codec,
                    sampleFormat: stream.sampleFmt,
                    bits: Int(stream.bitsPerRawSample ?? "") ?? stream.bitsPerSample ?? 0
                ),
                hasLayout: !layout.isEmpty && layout != "unknown" && !layout.hasSuffix("channels")
            )
        }

        let durations = [raw.format?.duration.flatMap(Double.init)]
            + streams.map { $0.duration.flatMap(Double.init) ?? $0.tags?["DURATION"].flatMap(clockSeconds) }
        let duration = durations.compactMap { $0 }.first { $0.isFinite && $0 > 0 } ?? 0
        // An M4A holds JPEG or PNG cover art.
        let cover = streams.first {
            $0.codecType == "video" && $0.disposition?.attachedPic == 1 && ["mjpeg", "png"].contains($0.codecName ?? "")
        }
        return MediaProbe(duration: duration, video: video, audio: audio, coverIndex: cover?.index)
    }

    /// Bit depth a lossless copy keeps: the source's own for integer PCM and
    /// lossless codecs, 24 for floating point, and 16 for lossy codecs,
    /// which hold no more than that.
    static func losslessBitDepth(codec: String, sampleFormat: String?, bits: Int) -> Int {
        let lossless: Set<String> = ["flac", "alac", "wavpack", "ape", "tta", "mlp", "truehd"]
        let isPCM = codec.hasPrefix("pcm_")
        guard isPCM || lossless.contains(codec) else { return 16 }
        if isPCM, codec.hasPrefix("pcm_f") { return 24 }
        var depth = bits
        if depth <= 0 {
            // Without a stated depth, the decoded sample format is the bound.
            switch sampleFormat {
            case "u8", "u8p", "s16", "s16p": depth = 16
            case "s32", "s32p": depth = 24
            case "flt", "fltp", "dbl", "dblp": depth = 24
            default: depth = 16
            }
        }
        return [16, 20, 24, 32].first { $0 >= depth } ?? 32
    }

    /// "00:03:45.120000000", as Matroska writes stream durations.
    static func clockSeconds(_ text: String) -> Double? {
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else { return nil }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }

    private static func known(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value != "unknown", value != "unspecified", value != "reserved" else { return nil }
        return value
    }

    /// The `rotate` tag, which Matroska reports as `ROTATE`.
    private static func rotateTag(of stream: Raw.Stream) -> Double? {
        stream.tags?.first { $0.key.lowercased() == "rotate" }.flatMap { Double($0.value) }
    }

    /// The display matrix, or the older `rotate` tag, as a positive quarter turn.
    private static func rotation(of stream: Raw.Stream) -> Int {
        let matrix = stream.sideDataList?.compactMap(\.rotation).first
        let degrees = matrix ?? rotateTag(of: stream) ?? 0
        let quarter = Int((degrees / 90).rounded()) * 90
        return ((quarter % 360) + 360) % 360
    }

    /// Whether a quarter turn is stored only as a `rotate` tag.
    private static func rotatedByTag(_ stream: Raw.Stream) -> Bool {
        stream.sideDataList?.contains { $0.rotation != nil } != true && rotation(of: stream) != 0
    }

    /// The average rate, or the base rate when the container leaves the
    /// average out. A nonsense rate reads as 30, which only guides bitrates.
    private static func frameRate(of stream: Raw.Stream) -> Float {
        for text in [stream.avgFrameRate, stream.rFrameRate] {
            guard let text else { continue }
            let parts = text.split(separator: "/").compactMap { Double($0) }
            guard parts.count == 2, parts[1] > 0 else { continue }
            let rate = parts[0] / parts[1]
            if rate > 0, rate <= 240 { return Float(rate) }
        }
        return 30
    }

    private struct Raw: Decodable {
        struct Stream: Decodable {
            struct Disposition: Decodable {
                let attachedPic: Int?
            }

            struct SideData: Decodable {
                let rotation: Double?
            }

            let index: Int
            let codecName: String?
            let codecType: String?
            let width: Int?
            let height: Int?
            let avgFrameRate: String?
            let rFrameRate: String?
            let colorPrimaries: String?
            let colorTransfer: String?
            let colorSpace: String?
            let sampleFmt: String?
            let sampleRate: String?
            let channels: Int?
            let channelLayout: String?
            let bitsPerSample: Int?
            let bitsPerRawSample: String?
            let bitRate: String?
            let duration: String?
            let disposition: Disposition?
            let tags: [String: String]?
            let sideDataList: [SideData]?
        }

        struct Format: Decodable {
            let duration: String?
        }

        let streams: [Stream]?
        let format: Format?
    }
}
