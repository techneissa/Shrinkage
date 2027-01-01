import Foundation

/// Reduces an RGBA bitmap to a palette of at most 256 colors.
///
/// Median cut over a histogram picks the colors, a few k-means passes
/// refine them, and Floyd-Steinberg dithering maps the pixels. Alpha is a
/// fourth channel throughout, so translucent edges keep their shape.
struct PaletteQuantizer {
    /// One histogram cell: the pixels whose channels agree in their top 5
    /// bits. The sums keep the exact mean, so a palette entry is the true
    /// average of the pixels it stands for.
    private struct Cell {
        var count = 0
        var sum = SIMD4<Double>()
        var mean = SIMD4<Float>()
    }

    private let cells: [Cell]

    /// Builds the histogram once; each palette size is then cheap to try.
    init(_ bitmap: RGBABitmap) {
        var slots = [Int32](repeating: -1, count: 1 << 20)
        var cells: [Cell] = []
        cells.reserveCapacity(4096)
        bitmap.pixels.withUnsafeBufferPointer { p in
            slots.withUnsafeMutableBufferPointer { s in
                var i = 0
                let count = p.count
                while i < count {
                    let r = p[i]
                    let g = p[i + 1]
                    let b = p[i + 2]
                    let a = p[i + 3]
                    let key = Int(r >> 3) << 15 | Int(g >> 3) << 10 | Int(b >> 3) << 5 | Int(a >> 3)
                    var slot = Int(s[key])
                    if slot < 0 {
                        slot = cells.count
                        s[key] = Int32(slot)
                        cells.append(Cell(
                            count: 1,
                            sum: SIMD4(Double(r), Double(g), Double(b), Double(a))
                        ))
                    } else {
                        cells[slot].count += 1
                        cells[slot].sum += SIMD4(Double(r), Double(g), Double(b), Double(a))
                    }
                    i += 4
                }
            }
        }
        cells.withUnsafeMutableBufferPointer { buf in
            for i in 0..<buf.count {
                buf[i].mean = SIMD4<Float>(buf[i].sum / Double(buf[i].count))
            }
        }
        self.cells = cells
    }

    /// Up to `size` colors, as packed RGBA with red in the high byte.
    func palette(size: Int) -> [UInt32] {
        var colors = medianCut(size: size)
        for _ in 0..<3 {
            colors = refine(colors)
        }
        return colors.map(Self.pack)
    }

    /// Maps every pixel to its nearest palette entry, spreading each
    /// pixel's error to its unvisited neighbours. Rows alternate direction
    /// so the error does not drift to one side.
    func remap(_ bitmap: RGBABitmap, to palette: [UInt32]) -> IndexedBitmap {
        let search = NearestColor(palette.map(Self.unpack))
        let width = bitmap.width
        let height = bitmap.height
        var indices = [UInt8](repeating: 0, count: width * height)
        // Error rows padded by one pixel each side.
        var current = [SIMD4<Float>](repeating: .zero, count: width + 2)
        var next = [SIMD4<Float>](repeating: .zero, count: width + 2)
        var cache = NearestCache()

        bitmap.pixels.withUnsafeBufferPointer { p in
            indices.withUnsafeMutableBufferPointer { out in
                search.withQueryContext { query in
                    current.withUnsafeMutableBufferPointer { curBuf in
                        next.withUnsafeMutableBufferPointer { nextBuf in
                            var curPtr = curBuf.baseAddress!
                            var nextPtr = nextBuf.baseAddress!
                            let rowLen = width + 2
                            let upper = SIMD4<Float>(repeating: 255)
                            let zeroIndex = UInt8(query.nearest(to: .zero, hint: 0))
                            cache.withUnsafeBuffers { cachePtr, seedPtr in
                                var prevIndex = 0
                                for y in 0..<height {
                                    let forward = y & 1 == 0
                                    let step = forward ? 1 : -1
                                    var x = forward ? 0 : width - 1
                                    let rowStart = y * width
                                    for _ in 0..<width {
                                        let i = rowStart + x
                                        let pi = i << 2
                                        let alpha = p[pi + 3]
                                        if alpha == 0 {
                                            // Hidden pixels neither take nor pass on error.
                                            out[i] = zeroIndex
                                            x += step
                                            continue
                                        }
                                        let source = SIMD4<Float>(Float(p[pi]), Float(p[pi + 1]), Float(p[pi + 2]), Float(alpha))
                                        var wanted = source + curPtr[x + 1]
                                        wanted.clamp(lowerBound: .zero, upperBound: upper)
                                        let roundedFloat = wanted.rounded(.toNearestOrEven)
                                        let rounded = SIMD4<UInt32>(roundedFloat)
                                        let key = rounded.x << 24 | rounded.y << 16 | rounded.z << 8 | rounded.w
                                        let index = NearestCache.index(
                                            of: key, unpacked: roundedFloat, hint: prevIndex,
                                            entries: cachePtr, seeds: seedPtr, query: &query
                                        )
                                        prevIndex = index
                                        out[i] = UInt8(index)

                                        let error = wanted - query.colors[index]
                                        curPtr[x + 1 + step] += error * (7 / 16)
                                        nextPtr[x + 1 - step] += error * (3 / 16)
                                        nextPtr[x + 1] += error * (5 / 16)
                                        nextPtr[x + 1 + step] += error * (1 / 16)
                                        x += step
                                    }
                                    swap(&curPtr, &nextPtr)
                                    nextPtr.update(repeating: .zero, count: rowLen)
                                }
                            }
                        }
                    }
                }
            }
        }
        return IndexedBitmap(width: width, height: height, indices: indices, palette: palette, profile: bitmap.profile)
    }

    // MARK: Median cut

    private struct Box {
        var range: Range<Int>
        var error: Double
        var widestChannel: Int
        var totalCount: Int
        var sum: SIMD4<Double>
    }

    /// Splits the box with the largest squared error at the weighted
    /// median of its widest channel, until there are `size` boxes.
    private func medianCut(size: Int) -> [SIMD4<Float>] {
        var cells = cells
        guard !cells.isEmpty else { return [] }
        var boxes: [Box] = []
        boxes.reserveCapacity(size)
        boxes.append(Self.makeBox(range: cells.indices, in: cells))

        while boxes.count < size {
            var worst = -1
            var worstError = 0.0
            for i in 0..<boxes.count {
                let box = boxes[i]
                if box.error > worstError, box.range.count > 1 {
                    worstError = box.error
                    worst = i
                }
            }
            guard worst >= 0 else { break }
            let box = boxes[worst]
            let range = box.range
            switch box.widestChannel {
            case 0: cells[range].sort { $0.mean.x < $1.mean.x }
            case 1: cells[range].sort { $0.mean.y < $1.mean.y }
            case 2: cells[range].sort { $0.mean.z < $1.mean.z }
            default: cells[range].sort { $0.mean.w < $1.mean.w }
            }

            let total = box.totalCount
            var seen = 0
            var split = range.lowerBound + 1
            cells.withUnsafeBufferPointer { buf in
                for index in range {
                    seen += buf[index].count
                    if seen * 2 >= total {
                        split = min(max(index + 1, range.lowerBound + 1), range.upperBound - 1)
                        break
                    }
                }
            }
            let low = range.lowerBound..<split
            let high = split..<range.upperBound
            boxes[worst] = Self.makeBox(range: low, in: cells)
            boxes.append(Self.makeBox(range: high, in: cells))
        }
        return boxes.map { SIMD4<Float>($0.sum / Double($0.totalCount)) }
    }

    /// Computes total count, sum, per-channel variance and widest channel in
    /// one pass over the box.
    private static func makeBox(range: Range<Int>, in cells: [Cell]) -> Box {
        cells.withUnsafeBufferPointer { buf in
            var sum = SIMD4<Double>()
            var count = 0
            for i in range {
                sum += buf[i].sum
                count += buf[i].count
            }
            let mean = sum / Double(max(count, 1))
            var variance = SIMD4<Double>()
            for i in range {
                let delta = SIMD4<Double>(buf[i].mean) - mean
                variance += delta * delta * Double(buf[i].count)
            }
            var widest = 0
            var best = variance.x
            if variance.y > best { best = variance.y; widest = 1 }
            if variance.z > best { best = variance.z; widest = 2 }
            if variance.w > best { widest = 3 }
            return Box(range: range, error: variance.sum(), widestChannel: widest, totalCount: count, sum: sum)
        }
    }

    // MARK: k-means

    /// Moves each color to the mean of the cells nearest to it.
    private func refine(_ colors: [SIMD4<Float>]) -> [SIMD4<Float>] {
        let search = NearestColor(colors)
        var sums = [SIMD4<Double>](repeating: .zero, count: colors.count)
        var counts = [Int](repeating: 0, count: colors.count)
        var seeds = [Int16](repeating: -1, count: 1 << 14)
        cells.withUnsafeBufferPointer { buf in
            sums.withUnsafeMutableBufferPointer { sumBuf in
                counts.withUnsafeMutableBufferPointer { countBuf in
                    seeds.withUnsafeMutableBufferPointer { seedBuf in
                        let seedPtr = seedBuf.baseAddress!
                        search.withQueryContext { query in
                            var prevIndex = 0
                            for i in 0..<buf.count {
                                let cell = buf[i]
                                let m = cell.mean
                                let seedSlot = ((Int(m.x) >> 4) & 0xF) << 10 | ((Int(m.y) >> 4) & 0xF) << 6
                                    | ((Int(m.z) >> 4) & 0xF) << 2 | ((Int(m.w) >> 6) & 0x3)
                                let s = Int(seedPtr[seedSlot])
                                let index = query.nearest(to: m, hint: s >= 0 ? s : prevIndex)
                                seedPtr[seedSlot] = Int16(index)
                                prevIndex = index
                                sumBuf[index] += cell.sum
                                countBuf[index] += cell.count
                            }
                        }
                    }
                }
            }
        }
        return colors.indices.map { index in
            counts[index] > 0 ? SIMD4<Float>(sums[index] / Double(counts[index])) : colors[index]
        }
    }

    // MARK: Packing

    private static func pack(_ color: SIMD4<Float>) -> UInt32 {
        let c = SIMD4<UInt32>(color.rounded(.toNearestOrEven).clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 255)))
        return c.x << 24 | c.y << 16 | c.z << 8 | c.w
    }

    private static func unpack(_ color: UInt32) -> SIMD4<Float> {
        SIMD4(Float(color >> 24), Float(color >> 16 & 0xFF), Float(color >> 8 & 0xFF), Float(color & 0xFF))
    }
}

/// Nearest palette entry by squared distance over all four channels.
///
/// Uses Orchard's precomputed neighbor lists with greedy anchor jumping: for
/// each palette color, every other color is pre-sorted by distance. Whenever
/// a closer color is found, the search jumps to that color's neighbor list so
/// the stopping radius `2 * dist(anchor, q)` collapses immediately. Exact ties
/// break in the same channel-sum order as a walk outward from the query's sum,
/// so results are identical for every input.
private struct NearestColor {
    struct Neighbor {
        var distSq: Float
        var index: UInt16
        var sumRank: UInt16
    }

    let colors: [SIMD4<Float>]
    private let keys: [Float]
    private let sumRanks: [UInt16]
    /// Flattened `count * count` table: row `i` holds all palette entries
    /// sorted by squared Euclidean distance from `colors[i]`.
    private let neighbors: [Neighbor]

    init(_ colors: [SIMD4<Float>]) {
        self.colors = colors
        let n = colors.count
        let order = colors.indices.sorted { colors[$0].sum() < colors[$1].sum() }
        self.keys = order.map { colors[$0].sum() }
        var ranks = [UInt16](repeating: 0, count: n)
        for (rank, index) in order.enumerated() { ranks[index] = UInt16(rank) }
        self.sumRanks = ranks

        var table = [Neighbor](repeating: Neighbor(distSq: 0, index: 0, sumRank: 0), count: n * n)
        table.withUnsafeMutableBufferPointer { tBuf in
            colors.withUnsafeBufferPointer { cBuf in
                ranks.withUnsafeBufferPointer { rBuf in
                    for i in 0..<n {
                        let ci = cBuf[i]
                        let rowStart = i * n
                        for j in 0..<n {
                            let d = cBuf[j] - ci
                            tBuf[rowStart + j] = Neighbor(distSq: (d * d).sum(), index: UInt16(j), sumRank: rBuf[j])
                        }
                        tBuf[rowStart..<(rowStart + n)].sort { $0.distSq < $1.distSq }
                    }
                }
            }
        }
        self.neighbors = table
    }

    struct QueryContext {
        let colors: UnsafePointer<SIMD4<Float>>
        let keys: UnsafePointer<Float>
        let sumRanks: UnsafePointer<UInt16>
        let neighbors: UnsafePointer<Neighbor>
        let count: Int

        @inline(__always)
        private func tieRank(_ pos: Int, key: Float, cachedLow: inout Int) -> Int {
            if cachedLow < 0 {
                var lo = 0
                var hi = count
                while lo < hi {
                    let m = (lo + hi) >> 1
                    if keys[m] < key { lo = m + 1 } else { hi = m }
                }
                cachedLow = lo
            }
            return pos >= cachedLow ? (pos - cachedLow) << 1 : ((cachedLow - 1 - pos) << 1) + 1
        }

        @inline(__always)
        func nearest(to color: SIMD4<Float>, hint: Int) -> Int {
            guard count > 0 else { return 0 }
            var anchor = hint < count ? hint : 0
            let d0 = colors[anchor] - color
            var bestDistSq = (d0 * d0).sum()
            var bestIndex = anchor
            var bestRank = Int(sumRanks[anchor])
            var cachedLow = -1

            while true {
                // Any entry `c` with `distSq(anchor, c) > 4 * distSq(anchor, color)`
                // satisfies `dist(c, color) > dist(anchor, color)` by triangle
                // inequality and cannot improve or tie `bestDistSq`.
                // The slack covers Float rounding at any distance.
                let limit = bestDistSq * 4.0001 + 1e-2
                let row = neighbors + anchor * count
                var jumped = false
                // Starts at 0: two colors can round to the same entry, and then
                // the anchor's twin may come before the anchor itself.
                var k = 0
                while k < count {
                    let nb = row[k]
                    if nb.distSq > limit { break }
                    let idx = Int(nb.index)
                    let delta = colors[idx] - color
                    let distSq = (delta * delta).sum()
                    if distSq < bestDistSq {
                        bestDistSq = distSq
                        bestIndex = idx
                        bestRank = Int(nb.sumRank)
                        anchor = idx
                        jumped = true
                        break
                    } else if distSq == bestDistSq {
                        let key = color.sum()
                        let rank = Int(nb.sumRank)
                        if tieRank(rank, key: key, cachedLow: &cachedLow) < tieRank(bestRank, key: key, cachedLow: &cachedLow) {
                            bestIndex = idx
                            bestRank = rank
                        }
                    }
                    k += 1
                }
                if !jumped { return bestIndex }
            }
        }
    }

    func withQueryContext<R>(_ body: (inout QueryContext) -> R) -> R {
        colors.withUnsafeBufferPointer { cBuf in
            keys.withUnsafeBufferPointer { kBuf in
                sumRanks.withUnsafeBufferPointer { rBuf in
                    neighbors.withUnsafeBufferPointer { nBuf in
                        guard let c = cBuf.baseAddress, let k = kBuf.baseAddress,
                              let r = rBuf.baseAddress, let n = nBuf.baseAddress
                        else {
                            var empty = QueryContext(
                                colors: UnsafePointer<SIMD4<Float>>(bitPattern: 16)!,
                                keys: UnsafePointer<Float>(bitPattern: 16)!,
                                sumRanks: UnsafePointer<UInt16>(bitPattern: 16)!,
                                neighbors: UnsafePointer<Neighbor>(bitPattern: 16)!,
                                count: 0
                            )
                            return body(&empty)
                        }
                        var ctx = QueryContext(colors: c, keys: k, sumRanks: r, neighbors: n, count: colors.count)
                        return body(&ctx)
                    }
                }
            }
        }
    }
}

/// Remembers recent lookups and a coarse 4D spatial seed table so misses
/// start next to the nearest palette entry even on noisy images.
private struct NearestCache {
    struct Entry {
        var key: UInt32 = 0
        var value: Int16 = -1
    }

    private var entries = [Entry](repeating: Entry(), count: 1 << 16)
    /// Coarse 16x16x16x4 spatial seed table (32 KB) mapping nearby RGBA
    /// cubes to a recently matched palette entry.
    private var seeds = [Int16](repeating: -1, count: 1 << 14)

    mutating func withUnsafeBuffers(_ body: (UnsafeMutablePointer<Entry>, UnsafeMutablePointer<Int16>) -> Void) {
        entries.withUnsafeMutableBufferPointer { eBuf in
            seeds.withUnsafeMutableBufferPointer { sBuf in
                body(eBuf.baseAddress!, sBuf.baseAddress!)
            }
        }
    }

    @inline(__always)
    static func index(
        of color: UInt32, unpacked: SIMD4<Float>, hint: Int,
        entries: UnsafeMutablePointer<Entry>, seeds: UnsafeMutablePointer<Int16>,
        query: inout NearestColor.QueryContext
    ) -> Int {
        let slot = Int((color &* 2_654_435_761) >> 16)
        let entry = entries[slot]
        if entry.value >= 0, entry.key == color { return Int(entry.value) }
        let sr: UInt32 = (color >> 28) << 10
        let sg: UInt32 = ((color >> 20) & 0xF) << 6
        let sb: UInt32 = ((color >> 12) & 0xF) << 2
        let sa: UInt32 = (color >> 6) & 0x3
        let seedSlot = Int(sr | sg | sb | sa)
        let seeded = Int(seeds[seedSlot])
        let index = query.nearest(to: unpacked, hint: seeded >= 0 ? seeded : hint)
        entries[slot] = Entry(key: color, value: Int16(index))
        seeds[seedSlot] = Int16(index)
        return index
    }
}
