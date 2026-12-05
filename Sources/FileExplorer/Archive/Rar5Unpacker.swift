import Foundation

// RAR 5 decompression: LZ77 with Huffman-coded symbols, four repeat distances and
// post-processing filters (delta, x86 E8/E9, ARM). Independent implementation, read-only.

/// Most-significant-bit-first reader over a source, with zero padding after the end so the
/// symbol loop can peek ahead without bounds checks.
final class RarBitInput {
    private static let capacity = 64 * 1024
    private static let padding = 16
    /// Bytes one symbol (or table item) may consume, with slack.
    static let lookahead = 16

    private let source: ByteSource
    private let buffer: UnsafeMutablePointer<UInt8>
    private var end = 0
    private var sourceEnded = false
    /// Stream offset of `buffer[0]`.
    private var base: Int64 = 0
    private(set) var address = 0
    private(set) var bit = 0

    init(_ source: ByteSource) {
        self.source = source
        let bytes = Self.capacity + Self.padding
        let storage = UnsafeMutablePointer<UInt8>.allocate(capacity: bytes)
        storage.update(repeating: 0, count: bytes)
        self.buffer = storage
    }

    deinit { buffer.deallocate() }

    /// Absolute byte offset of the read position.
    var position: Int64 { base + Int64(address) }
    var isEmpty: Bool { sourceEnded && address >= end }

    /// Makes `lookahead` bytes readable (zero-filled past the end of the stream).
    func prepare() throws {
        if end - address >= Self.lookahead { return }
        if !sourceEnded {
            let kept = max(end - address, 0)
            if address > 0 {
                if kept > 0 { buffer.update(from: buffer + address, count: kept) }
                base += Int64(address)
                address = 0
                end = kept
            }
            while end < Self.lookahead && !sourceEnded {
                let got = try source.read(into: buffer + end, count: Self.capacity - end)
                if got <= 0 { sourceEnded = true } else { end += got }
            }
            (buffer + end).update(repeating: 0, count: Self.padding)
        }
        if address > end { throw ArchiveError.corrupt("compressed data is truncated") }
    }

    /// The next 16 bits, without consuming them.
    @inline(__always)
    func peek16() -> UInt32 {
        let value = (UInt32(buffer[address]) << 16) | (UInt32(buffer[address + 1]) << 8) | UInt32(buffer[address + 2])
        return (value >> UInt32(8 - bit)) & 0xFFFF
    }

    /// The next 32 bits, without consuming them.
    @inline(__always)
    func peek32() -> UInt32 {
        var value: UInt64 = 0
        for index in 0..<5 { value = (value << 8) | UInt64(buffer[address + index]) }
        return UInt32(truncatingIfNeeded: value >> UInt64(8 - bit))
    }

    @inline(__always)
    func advance(_ count: Int) {
        let bits = bit + count
        address += bits >> 3
        bit = bits & 7
    }

    /// Reads `count` (≤ 16) bits.
    @inline(__always)
    func read(_ count: Int) -> Int {
        let value = Int(peek16() >> UInt32(16 - count))
        advance(count)
        return value
    }

    func alignToByte() {
        if bit != 0 { advance(8 - bit) }
    }
}

/// Canonical Huffman decoder with a direct lookup for short codes.
struct RarHuffmanDecoder {
    private static let maxCodeLength = 15
    private static let quickBits = 9

    private var limits = [UInt32](repeating: 0, count: 16)
    private var positions = [Int](repeating: 0, count: 16)
    private var symbols: [UInt16] = [0]
    private var quickLengths = [UInt8](repeating: 0, count: 1 << 9)
    private var quickSymbols = [UInt16](repeating: 0, count: 1 << 9)

    init() {}

    /// Builds the tables from one code length (0 – 15) per symbol.
    mutating func build(_ lengths: ArraySlice<UInt8>) {
        var counts = [Int](repeating: 0, count: 16)
        for length in lengths { counts[Int(length & 0x0F)] += 1 }
        counts[0] = 0
        symbols = [UInt16](repeating: 0, count: max(lengths.count, 1))
        limits = [UInt32](repeating: 0, count: 16)
        positions = [Int](repeating: 0, count: 16)
        var upper: UInt32 = 0
        for index in 1..<16 {
            upper = upper &+ UInt32(counts[index])
            limits[index] = upper &<< UInt32(16 - index)
            upper = upper &* 2
            positions[index] = positions[index - 1] + counts[index - 1]
        }
        var next = positions
        for (symbol, length) in lengths.enumerated() {
            let bits = Int(length & 0x0F)
            if bits != 0 && next[bits] < symbols.count {
                symbols[next[bits]] = UInt16(truncatingIfNeeded: symbol)
                next[bits] += 1
            }
        }
        let quick = Self.quickBits
        for code in 0..<(1 << quick) {
            let field = UInt32(code) << UInt32(16 - quick)
            var found = 0
            for bits in 1...quick where field < limits[bits] {
                found = bits
                break
            }
            quickLengths[code] = 0
            if found != 0 {
                let position = positions[found] + Int((field &- limits[found - 1]) >> UInt32(16 - found))
                if position < symbols.count {
                    quickLengths[code] = UInt8(found)
                    quickSymbols[code] = symbols[position]
                }
            }
        }
    }

    @inline(__always)
    func decode(_ input: RarBitInput) -> Int {
        let field = input.peek16() & 0xFFFE
        let quick = Int(field >> UInt32(16 - Self.quickBits))
        let quickLength = Int(quickLengths[quick])
        if quickLength != 0 {
            input.advance(quickLength)
            return Int(quickSymbols[quick])
        }
        var bits = Self.maxCodeLength
        var candidate = Self.quickBits + 1
        while candidate < Self.maxCodeLength {
            if field < limits[candidate] {
                bits = candidate
                break
            }
            candidate += 1
        }
        input.advance(bits)
        var position = positions[bits] + Int((field &- limits[bits - 1]) >> UInt32(16 - bits))
        if position >= symbols.count { position = 0 }
        return Int(symbols[position])
    }
}

/// RAR 5 decompressor. Keeps its window between files so solid archives can continue.
final class Rar5Unpacker {
    private enum TableSize {
        static let main = 306
        static let distance = 64
        static let lowDistance = 16
        static let repeatLength = 44
        static let level = 20
        static let all = main + distance + lowDistance + repeatLength
    }

    private enum FilterType: Int {
        case delta = 0, e8 = 1, e8e9 = 2, arm = 3
    }

    private struct Filter {
        let start: UInt64
        let length: Int
        let type: Int
        let channels: Int
    }

    private static let maxFilterBlock = 0x40_0000
    private static let maxPendingFilters = 8_192
    /// Room kept free in the window for the longest possible match.
    private static let matchMargin = 8_192
    /// Extra window bytes beyond the data it must hold, so a full-size filter block still fits.
    static let windowSlack = 64 * 1024
    private static let flushThreshold = 256 * 1024

    private let window: UnsafeMutablePointer<UInt8>
    private let windowSize: Int
    private var windowPosition = 0
    /// Bytes produced / delivered since the window was last reset.
    private var total: UInt64 = 0
    private var written: UInt64 = 0
    private var oldDistances: [UInt64] = [0, 0, 0, 0]
    private var lastLength = 0
    private var tablesReady = false
    private var mainTable = RarHuffmanDecoder()
    private var distanceTable = RarHuffmanDecoder()
    private var lowDistanceTable = RarHuffmanDecoder()
    private var repeatTable = RarHuffmanDecoder()
    private var filters: [Filter] = []
    private var filterBuffer: [UInt8] = []
    private var filterScratch: [UInt8] = []
    // Current block
    private var blockLastByte: Int64 = 0
    private var blockBitCount = 0
    private var isLastBlock = false

    /// - Parameter capacity: bytes the window must be able to reference (dictionary size,
    ///   or less when the data is known to be shorter).
    init(capacity: UInt64) throws {
        guard capacity <= UInt64(ArchiveLimits.maxDictionaryBytes) else { throw ArchiveError.limit("dictionary size") }
        let bytes = Int(capacity) + Self.windowSlack
        windowSize = bytes
        window = UnsafeMutablePointer<UInt8>.allocate(capacity: bytes)
    }

    deinit { window.deallocate() }

    private func reset() {
        windowPosition = 0
        total = 0
        written = 0
        oldDistances = [0, 0, 0, 0]
        lastLength = 0
        tablesReady = false
    }

    /// Decompresses one file.
    /// - Parameters:
    ///   - isSolid: continue with the window and tables left by the previous file.
    ///   - emit: receives the output in order; the caller trims it to the file size.
    func unpack(_ source: ByteSource, unpackedSize: UInt64, isSolid: Bool,
                emit: (UnsafePointer<UInt8>, Int) throws -> Void) throws {
        if !isSolid { reset() }
        filters.removeAll(keepingCapacity: true)
        let fileStart = total
        let input = RarBitInput(source)
        try input.prepare()
        if input.isEmpty { return }                       // nothing was stored for this file
        try readBlockHeader(input)
        let softLimit = UInt64(min(Self.flushThreshold, windowSize - Self.matchMargin))
        let hardLimit = UInt64(windowSize - Self.matchMargin)

        while true {
            let unflushed = total - written
            if unflushed >= softLimit {
                try flush(upTo: total, fileStart: fileStart, emit: emit)
                if total - written > hardLimit { throw ArchiveError.corrupt("RAR filter exceeds the window") }
            }
            try input.prepare()
            if input.position > blockLastByte || (input.position == blockLastByte && input.bit >= blockBitCount) {
                if isLastBlock { break }
                try readBlockHeader(input)
                continue
            }
            if total - fileStart >= unpackedSize { break }

            let symbol = mainTable.decode(input)
            if symbol < 256 {
                window[windowPosition] = UInt8(truncatingIfNeeded: symbol)
                windowPosition += 1
                if windowPosition == windowSize { windowPosition = 0 }
                total += 1
                continue
            }
            if symbol >= 262 {
                var length = Self.length(fromSlot: symbol - 262, input)
                let slot = distanceTable.decode(input)
                var distance: UInt64 = 1
                var extraBits = 0
                if slot < 4 {
                    distance += UInt64(slot)
                } else {
                    extraBits = slot / 2 - 1
                    distance += UInt64(2 | (slot & 1)) << UInt64(extraBits)
                }
                if extraBits > 0 {
                    if extraBits >= 4 {
                        if extraBits > 4 {
                            distance += UInt64(input.peek32() >> UInt32(36 - extraBits)) << 4
                            input.advance(extraBits - 4)
                        }
                        distance += UInt64(lowDistanceTable.decode(input))
                    } else {
                        distance += UInt64(input.peek32() >> UInt32(32 - extraBits))
                        input.advance(extraBits)
                    }
                }
                if distance > 0x100 {
                    length += 1
                    if distance > 0x2000 {
                        length += 1
                        if distance > 0x4_0000 { length += 1 }
                    }
                }
                oldDistances[3] = oldDistances[2]
                oldDistances[2] = oldDistances[1]
                oldDistances[1] = oldDistances[0]
                oldDistances[0] = distance
                lastLength = length
                try copy(length: length, distance: distance)
                continue
            }
            if symbol == 256 {
                try readFilter(input)
                continue
            }
            if symbol == 257 {
                if lastLength != 0 { try copy(length: lastLength, distance: oldDistances[0]) }
                continue
            }
            // 258 – 261: reuse one of the last four distances, moving it to the front.
            let index = symbol - 258
            let distance = oldDistances[index]
            var cursor = index
            while cursor > 0 {
                oldDistances[cursor] = oldDistances[cursor - 1]
                cursor -= 1
            }
            oldDistances[0] = distance
            let length = Self.length(fromSlot: repeatTable.decode(input), input)
            lastLength = length
            try copy(length: length, distance: distance)
        }

        try flush(upTo: total, fileStart: fileStart, emit: emit)
        if written < total {
            // A filter that never completed: deliver its bytes unfiltered.
            try emitRange(from: written, to: total, emit: emit)
        }
        filters.removeAll(keepingCapacity: true)
    }

    // MARK: Blocks and tables

    private func readBlockHeader(_ input: RarBitInput) throws {
        input.alignToByte()
        try input.prepare()
        let flags = input.read(8)
        let sizeBytes = ((flags >> 3) & 3) + 1
        guard sizeBytes != 4 else { throw ArchiveError.corrupt("invalid RAR block header") }
        let savedChecksum = input.read(8)
        var size = 0
        for index in 0..<sizeBytes { size += input.read(8) << (8 * index) }
        let checksum = (0x5A ^ flags ^ size ^ (size >> 8) ^ (size >> 16)) & 0xFF
        guard checksum == savedChecksum else { throw ArchiveError.corrupt("invalid RAR block header") }
        blockLastByte = input.position + Int64(size) - 1
        blockBitCount = (flags & 7) + 1
        isLastBlock = (flags & 0x40) != 0
        if (flags & 0x80) != 0 {
            try readTables(input)
        } else if !tablesReady {
            throw ArchiveError.corrupt("RAR data starts without tables")
        }
    }

    private func readTables(_ input: RarBitInput) throws {
        var levelLengths = [UInt8](repeating: 0, count: TableSize.level)
        var index = 0
        while index < TableSize.level {
            try input.prepare()
            let length = input.read(4)
            if length == 15 {
                var zeros = input.read(4)
                if zeros == 0 {
                    levelLengths[index] = 15
                    index += 1
                } else {
                    zeros += 2
                    while zeros > 0 && index < TableSize.level {
                        levelLengths[index] = 0
                        index += 1
                        zeros -= 1
                    }
                }
            } else {
                levelLengths[index] = UInt8(length)
                index += 1
            }
        }
        var levelTable = RarHuffmanDecoder()
        levelTable.build(levelLengths[...])

        var lengths = [UInt8](repeating: 0, count: TableSize.all)
        index = 0
        while index < TableSize.all {
            try input.prepare()
            let code = levelTable.decode(input)
            if code < 16 {
                lengths[index] = UInt8(code)
                index += 1
            } else if code < 18 {
                // Repeat the previous length 3 – 10 or 11 – 138 times.
                var count = code == 16 ? input.read(3) + 3 : input.read(7) + 11
                guard index > 0 else { throw ArchiveError.corrupt("invalid RAR tables") }
                while count > 0 && index < TableSize.all {
                    lengths[index] = lengths[index - 1]
                    index += 1
                    count -= 1
                }
            } else {
                // A run of zeros.
                var count = code == 18 ? input.read(3) + 3 : input.read(7) + 11
                while count > 0 && index < TableSize.all {
                    lengths[index] = 0
                    index += 1
                    count -= 1
                }
            }
        }
        var offset = 0
        mainTable.build(lengths[offset..<(offset + TableSize.main)])
        offset += TableSize.main
        distanceTable.build(lengths[offset..<(offset + TableSize.distance)])
        offset += TableSize.distance
        lowDistanceTable.build(lengths[offset..<(offset + TableSize.lowDistance)])
        offset += TableSize.lowDistance
        repeatTable.build(lengths[offset..<(offset + TableSize.repeatLength)])
        tablesReady = true
    }

    @inline(__always)
    private static func length(fromSlot slot: Int, _ input: RarBitInput) -> Int {
        if slot < 8 { return 2 + slot }
        let extraBits = slot / 4 - 1
        let base = 2 + ((4 | (slot & 3)) << extraBits)
        return base + input.read(extraBits)
    }

    private func readFilter(_ input: RarBitInput) throws {
        try input.prepare()
        let blockStart = Self.filterNumber(input)
        try input.prepare()
        var blockLength = Self.filterNumber(input)
        if blockLength > Self.maxFilterBlock { blockLength = 0 }
        let type = input.read(3)
        let channels = type == FilterType.delta.rawValue ? input.read(5) + 1 : 0
        guard filters.count < Self.maxPendingFilters else { throw ArchiveError.corrupt("too many RAR filters") }
        filters.append(Filter(start: total + UInt64(blockStart), length: blockLength, type: type, channels: channels))
    }

    /// 1 – 4 bytes, little endian, preceded by a 2-bit byte count.
    private static func filterNumber(_ input: RarBitInput) -> Int {
        let count = input.read(2) + 1
        var value = 0
        for index in 0..<count { value += input.read(8) << (8 * index) }
        return value
    }

    // MARK: Window

    private func copy(length: Int, distance: UInt64) throws {
        guard distance != 0, distance <= total, distance <= UInt64(windowSize) else {
            throw ArchiveError.corrupt("invalid RAR match distance")
        }
        var source = windowPosition - Int(distance)
        if source < 0 { source += windowSize }
        var target = windowPosition
        var left = length
        while left > 0 {
            window[target] = window[source]
            source += 1
            if source == windowSize { source = 0 }
            target += 1
            if target == windowSize { target = 0 }
            left -= 1
        }
        windowPosition = target
        total += UInt64(length)
    }

    /// Delivers finished output up to `limit`, stopping at a filter block that isn't complete yet.
    private func flush(upTo limit: UInt64, fileStart: UInt64, emit: (UnsafePointer<UInt8>, Int) throws -> Void) throws {
        while written < limit {
            guard let filter = filters.first else {
                try emitRange(from: written, to: limit, emit: emit)
                return
            }
            if filter.start < written {
                filters.removeFirst()                       // overlapping or stale: ignore it
                continue
            }
            if filter.start > written {
                try emitRange(from: written, to: min(filter.start, limit), emit: emit)
                continue
            }
            let end = filter.start + UInt64(filter.length)
            if end > limit { return }                        // wait for the rest of the block
            try applyFilter(filter, fileOffset: UInt32(truncatingIfNeeded: filter.start - fileStart), emit: emit)
            written = end
            filters.removeFirst()
        }
    }

    private func emitRange(from start: UInt64, to end: UInt64, emit: (UnsafePointer<UInt8>, Int) throws -> Void) throws {
        guard end > start else { return }
        let count = Int(end - start)
        let index = Int(start % UInt64(windowSize))
        if index + count <= windowSize {
            try emit(UnsafePointer(window + index), count)
        } else {
            let first = windowSize - index
            try emit(UnsafePointer(window + index), first)
            try emit(UnsafePointer(window), count - first)
        }
        written = end
    }

    // MARK: Filters

    private func applyFilter(_ filter: Filter, fileOffset: UInt32, emit: (UnsafePointer<UInt8>, Int) throws -> Void) throws {
        let count = filter.length
        guard count > 0 else { return }
        if filterBuffer.count < count { filterBuffer = [UInt8](repeating: 0, count: count) }
        let index = Int(filter.start % UInt64(windowSize))
        let window = self.window
        let windowSize = self.windowSize
        filterBuffer.withUnsafeMutableBufferPointer { buffer in
            let first = min(count, windowSize - index)
            buffer.baseAddress!.update(from: window + index, count: first)
            if first < count { (buffer.baseAddress! + first).update(from: window, count: count - first) }
        }

        guard let type = FilterType(rawValue: filter.type) else {
            // Unknown filter: pass the data through unchanged.
            try filterBuffer.withUnsafeBufferPointer { data in
                try emit(data.baseAddress!, count)
            }
            return
        }
        switch type {
        case .delta:
            if filterScratch.count < count { filterScratch = [UInt8](repeating: 0, count: count) }
            let channels = max(filter.channels, 1)
            try filterBuffer.withUnsafeBufferPointer { data in
                try filterScratch.withUnsafeMutableBufferPointer { output in
                    var sourceIndex = 0
                    for channel in 0..<channels {
                        var previous: UInt8 = 0
                        var position = channel
                        while position < count {
                            previous = previous &- data[sourceIndex]
                            sourceIndex += 1
                            output[position] = previous
                            position += channels
                        }
                    }
                    try emit(UnsafePointer(output.baseAddress!), count)
                }
            }
        case .e8, .e8e9:
            let alternate: UInt8 = type == .e8e9 ? 0xE9 : 0xE8
            try filterBuffer.withUnsafeMutableBufferPointer { data in
                Self.convertX86(data.baseAddress!, count: count, fileOffset: fileOffset, alternate: alternate)
                try emit(UnsafePointer(data.baseAddress!), count)
            }
        case .arm:
            try filterBuffer.withUnsafeMutableBufferPointer { data in
                Self.convertARM(data.baseAddress!, count: count, fileOffset: fileOffset)
                try emit(UnsafePointer(data.baseAddress!), count)
            }
        }
    }

    private static func convertX86(_ data: UnsafeMutablePointer<UInt8>, count: Int, fileOffset: UInt32, alternate: UInt8) {
        let fileSize: UInt32 = 0x100_0000
        var position = 0
        while position + 4 < count {
            let opcode = data[position]
            position += 1
            guard opcode == 0xE8 || opcode == alternate else { continue }
            let offset = (UInt32(truncatingIfNeeded: position) &+ fileOffset) % fileSize
            let address = UInt32(data[position]) | (UInt32(data[position + 1]) << 8)
                | (UInt32(data[position + 2]) << 16) | (UInt32(data[position + 3]) << 24)
            var converted: UInt32?
            if (address & 0x8000_0000) != 0 {
                if ((address &+ offset) & 0x8000_0000) == 0 { converted = address &+ fileSize }
            } else if ((address &- fileSize) & 0x8000_0000) != 0 {
                converted = address &- offset
            }
            if let value = converted {
                data[position] = UInt8(truncatingIfNeeded: value)
                data[position + 1] = UInt8(truncatingIfNeeded: value >> 8)
                data[position + 2] = UInt8(truncatingIfNeeded: value >> 16)
                data[position + 3] = UInt8(truncatingIfNeeded: value >> 24)
            }
            position += 4
        }
    }

    private static func convertARM(_ data: UnsafeMutablePointer<UInt8>, count: Int, fileOffset: UInt32) {
        var position = 0
        while position + 3 < count {
            if data[position + 3] == 0xEB {
                var offset = UInt32(data[position]) | (UInt32(data[position + 1]) << 8) | (UInt32(data[position + 2]) << 16)
                offset = offset &- ((fileOffset &+ UInt32(truncatingIfNeeded: position)) / 4)
                data[position] = UInt8(truncatingIfNeeded: offset)
                data[position + 1] = UInt8(truncatingIfNeeded: offset >> 8)
                data[position + 2] = UInt8(truncatingIfNeeded: offset >> 16)
            }
            position += 4
        }
    }
}
