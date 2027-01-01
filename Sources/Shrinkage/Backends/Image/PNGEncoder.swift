import Foundation
import zlib

/// An image as palette indices, one byte per pixel.
struct IndexedBitmap {
    let width: Int
    let height: Int
    var indices: [UInt8]
    /// Packed RGBA with red in the high byte.
    var palette: [UInt32]
    let profile: RGBABitmap.Profile

    init(width: Int, height: Int, indices: [UInt8], palette: [UInt32], profile: RGBABitmap.Profile) {
        self.width = width
        self.height = height
        self.indices = indices
        self.palette = palette
        self.profile = profile
    }

    /// The exact colors of `bitmap` as a palette, or nil when there are
    /// more than `limit` of them.
    init?(exactColorsOf bitmap: RGBABitmap, limit: Int = 256) {
        var lookup: [UInt32: UInt8] = [:]
        var palette: [UInt32] = []
        var indices = [UInt8](repeating: 0, count: bitmap.width * bitmap.height)
        let found = bitmap.pixels.withUnsafeBufferPointer { p in
            indices.withUnsafeMutableBufferPointer { out in
                // Neighbours usually match, which skips most dictionary lookups.
                var previous: (color: UInt32, index: UInt8)?
                for i in 0..<out.count {
                    let color = UInt32(p[i * 4]) << 24 | UInt32(p[i * 4 + 1]) << 16
                        | UInt32(p[i * 4 + 2]) << 8 | UInt32(p[i * 4 + 3])
                    if let previous, previous.color == color {
                        out[i] = previous.index
                        continue
                    }
                    let index: UInt8
                    if let known = lookup[color] {
                        index = known
                    } else {
                        guard palette.count < limit else { return false }
                        index = UInt8(palette.count)
                        lookup[color] = index
                        palette.append(color)
                    }
                    out[i] = index
                    previous = (color, index)
                }
                return true
            }
        }
        guard found else { return nil }
        self.init(width: bitmap.width, height: bitmap.height, indices: indices, palette: palette, profile: bitmap.profile)
    }
}

/// A chunk copied into the file ahead of the image data, such as eXIf.
struct PNGChunk {
    let type: String
    let body: Data
}

/// Writes 8-bit PNG files smaller than ImageIO's: the leanest color type the
/// pixels allow, palettes down to 1 bit per pixel, a filter chosen per row,
/// and zlib at its highest level.
enum PNGEncoder {
    private enum ColorType: UInt8 {
        case gray = 0, rgb = 2, palette = 3, grayAlpha = 4, rgba = 6
    }

    /// The smallest lossless layout: a palette when there are few enough
    /// colors, otherwise truecolor or grayscale. `exactColors` is the
    /// bitmap's own palette when it has at most 256 colors.
    ///
    /// `quick` output uses zlib's default level, several times faster and
    /// up to about 15% larger. It is for comparing sizes, not for writing.
    static func encodeLossless(
        _ bitmap: RGBABitmap, exactColors: IndexedBitmap?, extra: [PNGChunk] = [], quick: Bool = false
    ) -> Data {
        if let exactColors {
            // Plain grayscale needs no palette table, which beats it once
            // the palette no longer fits in 4 bits.
            let gray = exactColors.palette.count > 16 && bitmap.mayBeGray && bitmap.isGray && bitmap.isOpaque
            if !gray { return encode(exactColors, extra: extra, quick: quick) }
        }
        return encode(bitmap, extra: extra, quick: quick)
    }

    /// Truecolor or grayscale, with alpha only when some pixel needs it.
    static func encode(_ bitmap: RGBABitmap, extra: [PNGChunk] = [], quick: Bool = false) -> Data {
        let opaque = bitmap.isOpaque
        let gray = bitmap.mayBeGray && bitmap.isGray
        let type: ColorType = gray ? (opaque ? .gray : .grayAlpha) : (opaque ? .rgb : .rgba)
        let channels = [ColorType.gray: 1, .grayAlpha: 2, .rgb: 3, .rgba: 4][type]!
        let rowBytes = bitmap.width * channels

        var raw = [UInt8](repeating: 0, count: rowBytes * bitmap.height)
        bitmap.pixels.withUnsafeBufferPointer { p in
            raw.withUnsafeMutableBufferPointer { out in
                if channels == 4 {
                    _ = out.update(fromContentsOf: p)
                    return
                }
                for i in 0..<(bitmap.width * bitmap.height) {
                    let o = i * channels
                    switch type {
                    case .gray: out[o] = p[i * 4]
                    case .grayAlpha: out[o] = p[i * 4]; out[o + 1] = p[i * 4 + 3]
                    default: out[o] = p[i * 4]; out[o + 1] = p[i * 4 + 1]; out[o + 2] = p[i * 4 + 2]
                    }
                }
            }
        }
        let filtered = filter(raw, rowBytes: rowBytes, height: bitmap.height, bytesPerPixel: channels, adaptive: true)
        let data = compress(filtered, level: quick ? Z_DEFAULT_COMPRESSION : Z_BEST_COMPRESSION, strategy: Z_FILTERED)
        return file(width: bitmap.width, height: bitmap.height, bitDepth: 8, type: type, profile: bitmap.profile,
                    extra: extra, palette: [], data: data)
    }

    /// Prepared palette image ready for either quick or final zlib compression.
    /// Reused between the quick search pass and the final settle pass so
    /// palette ordering, row filtering and the two quick comparisons only run once.
    struct PreparedPalette {
        let width: Int
        let height: Int
        let bitDepth: UInt8
        let profile: RGBABitmap.Profile
        let palette: [UInt32]
        fileprivate let chosenFiltered: [UInt8]
        fileprivate let quickData: Data
    }

    /// Orders the palette, packs rows, and runs the two quick zlib passes that
    /// decide between plain and adaptively filtered rows.
    static func prepare(_ indexed: IndexedBitmap) -> PreparedPalette {
        let (palette, indices) = ordered(indexed)
        let bitDepth = palette.count <= 2 ? 1 : palette.count <= 4 ? 2 : palette.count <= 16 ? 4 : 8
        let perByte = 8 / bitDepth
        let rowBytes = (indexed.width + perByte - 1) / perByte

        let raw: [UInt8]
        if bitDepth == 8 {
            raw = indices
        } else {
            var packed = [UInt8](repeating: 0, count: rowBytes * indexed.height)
            indices.withUnsafeBufferPointer { p in
                packed.withUnsafeMutableBufferPointer { out in
                    let width = indexed.width
                    for y in 0..<indexed.height {
                        let srcRow = y * width
                        let dstRow = y * rowBytes
                        for x in 0..<width {
                            let value = p[srcRow + x]
                            let shift = 8 - bitDepth * (x % perByte + 1)
                            out[dstRow + x / perByte] |= value << shift
                        }
                    }
                }
            }
            raw = packed
        }
        // Filters rarely help palette images, but sometimes do. Quick
        // passes over both pick one, and only that one gets the slow pass.
        let plain = filter(raw, rowBytes: rowBytes, height: indexed.height, bytesPerPixel: 1, adaptive: false)
        let filtered = filter(raw, rowBytes: rowBytes, height: indexed.height, bytesPerPixel: 1, adaptive: true)
        let quickPlain = compress(plain, level: Z_DEFAULT_COMPRESSION)
        let quickFiltered = compress(filtered, level: Z_DEFAULT_COMPRESSION)
        let useFiltered = quickFiltered.count < quickPlain.count
        return PreparedPalette(
            width: indexed.width,
            height: indexed.height,
            bitDepth: UInt8(bitDepth),
            profile: indexed.profile,
            palette: palette,
            chosenFiltered: useFiltered ? filtered : plain,
            quickData: useFiltered ? quickFiltered : quickPlain
        )
    }

    static func encode(_ prepared: PreparedPalette, extra: [PNGChunk] = [], quick: Bool = false) -> Data {
        let data = quick
            ? prepared.quickData
            : compress(prepared.chosenFiltered, level: Z_BEST_COMPRESSION)
        return file(width: prepared.width, height: prepared.height, bitDepth: prepared.bitDepth, type: .palette,
                    profile: prepared.profile, extra: extra, palette: prepared.palette, data: data)
    }

    /// A palette image at the lowest bit depth its color count allows.
    static func encode(_ indexed: IndexedBitmap, extra: [PNGChunk] = [], quick: Bool = false) -> Data {
        encode(prepare(indexed), extra: extra, quick: quick)
    }

    /// Drops unused entries and puts translucent ones first, so the tRNS
    /// chunk can stop at the last of them.
    private static func ordered(_ indexed: IndexedBitmap) -> (palette: [UInt32], indices: [UInt8]) {
        var used = [Bool](repeating: false, count: indexed.palette.count)
        indexed.indices.withUnsafeBufferPointer { src in
            used.withUnsafeMutableBufferPointer { u in
                for i in 0..<src.count { u[Int(src[i])] = true }
            }
        }
        let order = indexed.palette.indices.filter { used[$0] }.sorted { a, b in
            let (ca, cb) = (indexed.palette[a], indexed.palette[b])
            if ca & 0xFF != cb & 0xFF { return ca & 0xFF < cb & 0xFF }
            return luma(ca) < luma(cb)
        }
        var remap = [UInt8](repeating: 0, count: indexed.palette.count)
        for (new, old) in order.enumerated() { remap[old] = UInt8(new) }
        var remapped = [UInt8](repeating: 0, count: indexed.indices.count)
        indexed.indices.withUnsafeBufferPointer { src in
            remap.withUnsafeBufferPointer { map in
                remapped.withUnsafeMutableBufferPointer { dst in
                    for i in 0..<src.count {
                        dst[i] = map[Int(src[i])]
                    }
                }
            }
        }
        return (order.map { indexed.palette[$0] }, remapped)
    }

    private static func luma(_ color: UInt32) -> Int {
        Int(color >> 24) * 299 + Int(color >> 16 & 0xFF) * 587 + Int(color >> 8 & 0xFF) * 114
    }

    // MARK: File

    private static func file(
        width: Int, height: Int, bitDepth: UInt8, type: ColorType, profile: RGBABitmap.Profile,
        extra: [PNGChunk], palette: [UInt32], data: Data
    ) -> Data {
        var file = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var header = Data()
        header.appendBigEndian(UInt32(width))
        header.appendBigEndian(UInt32(height))
        header.append(contentsOf: [bitDepth, type.rawValue, 0, 0, 0])
        file.appendChunk("IHDR", header)

        switch profile {
        case .sRGB:
            file.appendChunk("sRGB", Data([0]))
        case .icc(let icc):
            var body = Data("ICC Profile".utf8)
            body.append(contentsOf: [0, 0])
            body.append(compress([UInt8](icc)))
            file.appendChunk("iCCP", body)
        case .untagged:
            break
        }
        for chunk in extra { file.appendChunk(chunk.type, chunk.body) }

        if type == .palette {
            file.appendChunk("PLTE", Data(palette.flatMap { [UInt8($0 >> 24), UInt8($0 >> 16 & 0xFF), UInt8($0 >> 8 & 0xFF)] }))
            if let last = palette.lastIndex(where: { $0 & 0xFF != 0xFF }) {
                file.appendChunk("tRNS", Data(palette[...last].map { UInt8($0 & 0xFF) }))
            }
        }
        file.appendChunk("IDAT", data)
        file.appendChunk("IEND", Data())
        return file
    }

    // MARK: Filters

    /// Prefixes each row with its filter type. The adaptive choice is the
    /// filter whose output, read as signed bytes, has the smallest sum of
    /// absolute values: the heuristic libpng uses.
    static func filter(_ raw: [UInt8], rowBytes: Int, height: Int, bytesPerPixel bpp: Int, adaptive: Bool) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: (rowBytes + 1) * height)
        if !adaptive {
            raw.withUnsafeBufferPointer { raw in
                out.withUnsafeMutableBufferPointer { out in
                    let srcBase = raw.baseAddress!
                    let dstBase = out.baseAddress!
                    for y in 0..<height {
                        let target = dstBase + y * (rowBytes + 1)
                        target[0] = 0
                        (target + 1).update(from: srcBase + y * rowBytes, count: rowBytes)
                    }
                }
            }
            return out
        }
        var scratch = [UInt8](repeating: 0, count: rowBytes * 4)
        let zero = [UInt8](repeating: 0, count: rowBytes)
        raw.withUnsafeBufferPointer { raw in
            out.withUnsafeMutableBufferPointer { out in
                scratch.withUnsafeMutableBufferPointer { scratch in
                    zero.withUnsafeBufferPointer { zero in
                        let srcBase = raw.baseAddress!
                        let dstBase = out.baseAddress!
                        let scratchBase = scratch.baseAddress!
                        let zeroPtr = zero.baseAddress!
                        for y in 0..<height {
                            let row = srcBase + y * rowBytes
                            let above = y > 0 ? row - rowBytes : zeroPtr
                            let target = dstBase + y * (rowBytes + 1)
                            let best = filterRow(row, above: above, count: rowBytes, bpp: bpp, scratch: scratchBase)
                            target[0] = UInt8(best)
                            let chosen: UnsafePointer<UInt8> = best == 0 ? row : UnsafePointer(scratchBase + (best - 1) * rowBytes)
                            (target + 1).update(from: chosen, count: rowBytes)
                        }
                    }
                }
            }
        }
        return out
    }

    /// Writes filters 1...4 of one row into `scratch` (filter 0 uses `row`
    /// directly) and returns the best filter index with zero heap allocations.
    private static func filterRow(
        _ row: UnsafePointer<UInt8>, above: UnsafePointer<UInt8>, count: Int, bpp: Int,
        scratch: UnsafeMutablePointer<UInt8>
    ) -> Int {
        let s1 = scratch
        let s2 = scratch + count
        let s3 = scratch + 2 * count
        let s4 = scratch + 3 * count
        var sum0 = 0
        var sum1 = 0
        var sum2 = 0
        var sum3 = 0
        var sum4 = 0

        let head = min(bpp, count)
        for i in 0..<head {
            let x = row[i]
            let b = above[i]
            let v1 = x
            let v2 = x &- b
            let v3 = x &- (b >> 1)
            let v4 = v2
            s1[i] = v1
            s2[i] = v2
            s3[i] = v3
            s4[i] = v4
            sum0 &+= magnitude(x)
            sum1 &+= magnitude(v1)
            sum2 &+= magnitude(v2)
            sum3 &+= magnitude(v3)
            sum4 &+= magnitude(v4)
        }

        var i = head
        while i < count {
            let x = row[i]
            let a = row[i - bpp]
            let b = above[i]
            let c = above[i - bpp]
            let v1 = x &- a
            let v2 = x &- b
            let v3 = x &- UInt8((Int(a) &+ Int(b)) >> 1)
            let v4 = x &- paeth(a, b, c)
            s1[i] = v1
            s2[i] = v2
            s3[i] = v3
            s4[i] = v4
            sum0 &+= magnitude(x)
            sum1 &+= magnitude(v1)
            sum2 &+= magnitude(v2)
            sum3 &+= magnitude(v3)
            sum4 &+= magnitude(v4)
            i &+= 1
        }

        var best = 0
        var bestSum = sum0
        if sum1 < bestSum { bestSum = sum1; best = 1 }
        if sum2 < bestSum { bestSum = sum2; best = 2 }
        if sum3 < bestSum { bestSum = sum3; best = 3 }
        if sum4 < bestSum { best = 4 }
        return best
    }

    @inline(__always)
    private static func magnitude(_ value: UInt8) -> Int {
        let s = Int(Int8(bitPattern: value))
        return s < 0 ? -s : s
    }

    @inline(__always)
    private static func paeth(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
        let ia = Int(a)
        let ib = Int(b)
        let ic = Int(c)
        let da = ib &- ic
        let db = ia &- ic
        let dc = da &+ db
        let pa = da < 0 ? -da : da
        let pb = db < 0 ? -db : db
        let pc = dc < 0 ? -dc : dc
        if pa <= pb, pa <= pc { return a }
        return pb <= pc ? b : c
    }

    // MARK: zlib

    /// A zlib stream. The filtered strategy suits truecolor rows after PNG
    /// filtering, the default one everything else.
    static func compress(
        _ bytes: [UInt8], level: Int32 = Z_BEST_COMPRESSION, strategy: Int32 = Z_DEFAULT_STRATEGY
    ) -> Data {
        var stream = z_stream()
        var status = deflateInit2_(
            &stream, level, Z_DEFLATED, MAX_WBITS, MAX_MEM_LEVEL, strategy,
            zlibVersion(), Int32(MemoryLayout<z_stream>.size)
        )
        precondition(status == Z_OK, "zlib failed to start")
        defer { deflateEnd(&stream) }
        // The bound fits the whole stream, so one call finishes it.
        let bound = Int(deflateBound(&stream, uLong(bytes.count)))
        var out = Data(count: bound)
        bytes.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBytes { output in
                stream.next_in = UnsafeMutablePointer(mutating: input.baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = output.baseAddress?.assumingMemoryBound(to: Bytef.self)
                stream.avail_out = uInt(bound)
                status = deflate(&stream, Z_FINISH)
            }
        }
        precondition(status == Z_STREAM_END, "zlib did not finish")
        out.count = Int(stream.total_out)
        return out
    }
}

private extension Data {
    mutating func appendBigEndian(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    /// Length, type, body, then the CRC-32 of type and body.
    mutating func appendChunk(_ type: String, _ body: Data) {
        let typeBytes = Array(type.utf8)
        appendBigEndian(UInt32(body.count))
        append(contentsOf: typeBytes)
        append(body)
        var crc = typeBytes.withUnsafeBufferPointer { bytes in
            crc32(0, bytes.baseAddress, uInt(bytes.count))
        }
        if !body.isEmpty {
            crc = body.withUnsafeBytes { bytes in
                crc32(crc, bytes.baseAddress?.assumingMemoryBound(to: Bytef.self), uInt(bytes.count))
            }
        }
        appendBigEndian(UInt32(crc))
    }
}
