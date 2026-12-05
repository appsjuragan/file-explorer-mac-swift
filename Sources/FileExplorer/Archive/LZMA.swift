import Foundation

// LZMA and LZMA2 decoders (7z; LZMA also inside ZIP). Written for bounded memory: the
// dictionary is sized to the smaller of the declared dictionary and the data it will ever
// hold, input arrives through a 64 KiB buffer, and output goes straight to the caller.

/// Binary range decoder state. A value type so the hot loop keeps it in registers.
private struct RangeDecoder {
    static let topValue: UInt32 = 1 << 24
    static let modelBits: UInt32 = 11
    static let moveBits: UInt32 = 5
    static let initialProbability: UInt16 = 1 << 10

    var range: UInt32
    var code: UInt32
    let input: UnsafePointer<UInt8>
    var position: Int

    @inline(__always)
    mutating func normalize() {
        if range < Self.topValue {
            range = range &<< 8
            code = (code &<< 8) | UInt32(input[position])
            position &+= 1
        }
    }

    /// Decodes one bit with an adaptive probability.
    @inline(__always)
    mutating func bit(_ probability: UnsafeMutablePointer<UInt16>) -> UInt32 {
        normalize()
        let value = UInt32(probability.pointee)
        let bound = (range &>> Self.modelBits) &* value
        if code < bound {
            range = bound
            probability.pointee = UInt16(truncatingIfNeeded: value &+ ((2_048 &- value) &>> Self.moveBits))
            return 0
        }
        range = range &- bound
        code = code &- bound
        probability.pointee = UInt16(truncatingIfNeeded: value &- (value &>> Self.moveBits))
        return 1
    }

    /// Decodes `count` equiprobable bits, most significant first.
    @inline(__always)
    mutating func directBits(_ count: Int) -> UInt32 {
        var result: UInt32 = 0
        var left = count
        while left > 0 {
            normalize()
            range = range &>> 1
            if code >= range {
                code = code &- range
                result = (result &<< 1) | 1
            } else {
                result = result &<< 1
            }
            left -= 1
        }
        return result
    }

    /// Bit tree, most significant bit first. Returns the symbol without the leading one.
    @inline(__always)
    mutating func bitTree(_ probabilities: UnsafeMutablePointer<UInt16>, bits: Int) -> UInt32 {
        var symbol: UInt32 = 1
        var left = bits
        while left > 0 {
            symbol = (symbol &<< 1) | bit(probabilities + Int(symbol))
            left -= 1
        }
        return symbol &- (UInt32(1) &<< UInt32(bits))
    }

    /// Bit tree, least significant bit first.
    @inline(__always)
    mutating func reverseBitTree(_ probabilities: UnsafeMutablePointer<UInt16>, bits: Int) -> UInt32 {
        var symbol: UInt32 = 1
        var result: UInt32 = 0
        var index = 0
        while index < bits {
            let decoded = bit(probabilities + Int(symbol))
            symbol = (symbol &<< 1) | decoded
            result |= decoded &<< UInt32(index)
            index += 1
        }
        return result
    }
}

/// Offsets of each probability group inside one flat allocation.
private enum LZMAModel {
    static let states = 12
    static let literalStates = 7
    static let positionStatesMax = 16
    static let lengthLowSymbols = 8
    static let lengthMidSymbols = 8
    static let lengthHighSymbols = 256
    static let distanceStates = 4
    static let distanceSlots = 64
    static let distanceModelStart: UInt32 = 4
    static let distanceModelEnd: UInt32 = 14
    static let alignBits = 4
    static let minMatchLength = 2
    static let literalCoderSize = 0x300

    static let isMatch = 0
    static let isRep = isMatch + states * positionStatesMax
    static let isRep0 = isRep + states
    static let isRep1 = isRep0 + states
    static let isRep2 = isRep1 + states
    static let isRep0Long = isRep2 + states
    static let distanceSlot = isRep0Long + states * positionStatesMax
    static let distanceSpecial = distanceSlot + distanceStates * distanceSlots
    static let distanceSpecialCount = 115
    static let distanceAlign = distanceSpecial + distanceSpecialCount
    static let matchLength = distanceAlign + (1 << alignBits)
    /// Layout of one length coder: 2 choice bits, then low, mid and high trees.
    static let lengthChoice = 0
    static let lengthLow = 2
    static let lengthMid = lengthLow + positionStatesMax * lengthLowSymbols
    static let lengthHigh = lengthMid + positionStatesMax * lengthMidSymbols
    static let lengthCoderSize = lengthHigh + lengthHighSymbols
    static let repLength = matchLength + lengthCoderSize
    static let literal = repLength + lengthCoderSize

    static func count(lc: Int, lp: Int) -> Int { literal + (literalCoderSize << (lc + lp)) }
}

/// LZMA symbol decoder with its input buffer and sliding dictionary. LZMA and LZMA2 are
/// thin stream wrappers around it.
final class LZMACore {
    private static let inputCapacity = 64 * 1024
    /// Zero bytes kept readable after the real input, so the hot loop needs no bounds checks.
    private static let inputPadding = 64
    /// One symbol never consumes more than 20 input bytes; refill below this margin.
    private static let symbolInputMargin = 24
    private static let minimumWindow = 4_096

    // Input
    private let source: ByteSource
    private let input: UnsafeMutablePointer<UInt8>
    private var inputPosition = 0
    private var inputEnd = 0
    private var sourceEnded = false
    /// Stream offset of `input[0]`; with `inputPosition` it gives bytes consumed so far.
    private var inputBase: Int64 = 0

    // Dictionary
    private let window: UnsafeMutablePointer<UInt8>
    private let windowSize: Int
    private var windowPosition = 0
    private var windowFill = 0
    /// Uncompressed position since the last dictionary reset (drives the context bits).
    private var position: UInt32 = 0

    // Model
    private var probabilities: UnsafeMutablePointer<UInt16>
    private var probabilityCount: Int
    private var lc = 3
    private var lp = 0
    private var pb = 2
    private var state = 0
    private var rep0: UInt32 = 0
    private var rep1: UInt32 = 0
    private var rep2: UInt32 = 0
    private var rep3: UInt32 = 0
    private var pendingMatchLength = 0
    private var range: UInt32 = 0xFFFF_FFFF
    private var code: UInt32 = 0
    private(set) var reachedEndMarker = false

    /// - Parameters:
    ///   - dictionarySize: size declared by the stream.
    ///   - unpackedSize: total bytes the stream will produce, when known. The window never
    ///     needs to be larger than that, which keeps small files in huge-dictionary archives cheap.
    init(source: ByteSource, dictionarySize: UInt64, unpackedSize: UInt64?) throws {
        var needed = dictionarySize
        if let unpackedSize, unpackedSize < needed { needed = unpackedSize }
        guard needed <= UInt64(ArchiveLimits.maxDictionaryBytes) else { throw ArchiveError.limit("dictionary size") }
        let windowBytes = max(Int(needed), Self.minimumWindow)
        let inputBytes = Self.inputCapacity + Self.inputPadding
        let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: inputBytes)
        inputBuffer.update(repeating: 0, count: inputBytes)
        let modelSize = LZMAModel.count(lc: 3, lp: 0)
        let model = UnsafeMutablePointer<UInt16>.allocate(capacity: modelSize)
        model.update(repeating: RangeDecoder.initialProbability, count: modelSize)
        self.source = source
        self.windowSize = windowBytes
        self.window = UnsafeMutablePointer<UInt8>.allocate(capacity: windowBytes)
        self.input = inputBuffer
        self.probabilityCount = modelSize
        self.probabilities = model
    }

    deinit {
        window.deallocate()
        input.deallocate()
        probabilities.deallocate()
    }

    /// Bytes taken from the source so far.
    var consumedInput: Int64 { inputBase + Int64(inputPosition) }

    // MARK: Configuration

    /// Decodes the classic properties byte into (lc, lp, pb).
    static func properties(from byte: UInt8) throws -> (lc: Int, lp: Int, pb: Int) {
        guard byte < 9 * 5 * 5 else { throw ArchiveError.corrupt("invalid LZMA properties") }
        var value = Int(byte)
        let lc = value % 9
        value /= 9
        return (lc, value % 5, value / 5)
    }

    func setProperties(lc: Int, lp: Int, pb: Int) {
        let needed = LZMAModel.count(lc: lc, lp: lp)
        if needed != probabilityCount {
            probabilities.deallocate()
            probabilities = UnsafeMutablePointer<UInt16>.allocate(capacity: needed)
            probabilityCount = needed
        }
        self.lc = lc
        self.lp = lp
        self.pb = pb
        resetState()
    }

    func resetState() {
        probabilities.update(repeating: RangeDecoder.initialProbability, count: probabilityCount)
        state = 0
        rep0 = 0
        rep1 = 0
        rep2 = 0
        rep3 = 0
        pendingMatchLength = 0
    }

    func resetDictionary() {
        windowPosition = 0
        windowFill = 0
        position = 0
    }

    // MARK: Input

    /// Guarantees `count` readable bytes at `inputPosition` unless the source has ended,
    /// in which case the missing bytes read as zero and are detected by `checkInput()`.
    private func ensureInput(_ count: Int) throws {
        if inputEnd - inputPosition >= count || sourceEnded { return }
        let kept = inputEnd - inputPosition
        if inputPosition > 0 {
            if kept > 0 { input.update(from: input + inputPosition, count: kept) }
            inputBase += Int64(inputPosition)
            inputPosition = 0
            inputEnd = kept
        }
        while inputEnd - inputPosition < count && !sourceEnded {
            let got = try source.read(into: input + inputEnd, count: Self.inputCapacity - inputEnd)
            if got <= 0 { sourceEnded = true } else { inputEnd += got }
        }
        (input + inputEnd).update(repeating: 0, count: Self.inputPadding)
    }

    private func checkInput() throws {
        if inputPosition > inputEnd { throw ArchiveError.corrupt("compressed data is truncated") }
    }

    /// One raw byte from the stream (LZMA2 chunk headers).
    func readByte() throws -> UInt8 {
        try ensureInput(1)
        guard inputPosition < inputEnd else { throw ArchiveError.corrupt("compressed data is truncated") }
        let value = input[inputPosition]
        inputPosition += 1
        return value
    }

    /// Starts the range decoder: five bytes, the first of which must be zero.
    func startRangeDecoder() throws {
        try ensureInput(5)
        guard inputEnd - inputPosition >= 5, input[inputPosition] == 0 else {
            throw ArchiveError.corrupt("invalid LZMA stream")
        }
        var value: UInt32 = 0
        for index in 1..<5 { value = (value << 8) | UInt32(input[inputPosition + index]) }
        inputPosition += 5
        code = value
        range = 0xFFFF_FFFF
    }

    /// Brings the range decoder to the state an encoder leaves at the end of a chunk and
    /// reports whether it ended cleanly (LZMA2 integrity check).
    func finishRangeDecoder() throws -> Bool {
        try ensureInput(1)
        if range < RangeDecoder.topValue {
            range <<= 8
            code = (code << 8) | UInt32(input[inputPosition])
            inputPosition += 1
        }
        try checkInput()
        return code == 0 && pendingMatchLength == 0
    }

    // MARK: Output

    /// Copies stored bytes from the input into the dictionary and `output` (LZMA2 raw chunks).
    func copyUncompressed(into output: UnsafeMutablePointer<UInt8>, count: Int) throws {
        var done = 0
        while done < count {
            try ensureInput(1)
            let available = inputEnd - inputPosition
            guard available > 0 else { throw ArchiveError.corrupt("compressed data is truncated") }
            let take = min(available, count - done)
            for index in 0..<take {
                let value = input[inputPosition + index]
                window[windowPosition] = value
                windowPosition += 1
                if windowPosition == windowSize { windowPosition = 0 }
                output[done + index] = value
            }
            inputPosition += take
            done += take
            windowFill = min(windowFill + take, windowSize)
            position = position &+ UInt32(truncatingIfNeeded: take)
        }
    }

    /// Decodes up to `count` bytes. Returns fewer only when the end marker was reached.
    func decode(into output: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        var produced = 0
        if pendingMatchLength > 0 {
            produced = copyMatch(into: output, produced: 0, limit: count)
        }
        if produced == count || reachedEndMarker { return produced }

        let probabilities = self.probabilities
        let window = self.window
        let windowSize = self.windowSize
        let positionMask = (UInt32(1) << UInt32(pb)) &- 1
        let literalPositionMask = (UInt32(1) << UInt32(lp)) &- 1
        let lc = self.lc
        var decoder = RangeDecoder(range: range, code: code, input: UnsafePointer(input), position: inputPosition)
        var state = self.state
        var failure: ArchiveError?

        while produced < count {
            if inputEnd - decoder.position < Self.symbolInputMargin && !sourceEnded {
                inputPosition = decoder.position
                try ensureInput(Self.symbolInputMargin)
                decoder.position = inputPosition
            }
            if decoder.position > inputEnd {
                failure = ArchiveError.corrupt("compressed data is truncated")
                break
            }
            let positionState = Int(position & positionMask)

            if decoder.bit(probabilities + (LZMAModel.isMatch + state * LZMAModel.positionStatesMax + positionState)) == 0 {
                // Literal
                var previous: UInt32 = 0
                if windowFill > 0 {
                    previous = UInt32(window[windowPosition == 0 ? windowSize - 1 : windowPosition - 1])
                }
                let context = Int(((position & literalPositionMask) << UInt32(lc)) &+ (previous >> UInt32(8 - lc)))
                let coder = probabilities + (LZMAModel.literal + LZMAModel.literalCoderSize * context)
                var symbol: UInt32 = 1
                if state < LZMAModel.literalStates {
                    repeat {
                        symbol = (symbol << 1) | decoder.bit(coder + Int(symbol))
                    } while symbol < 0x100
                } else {
                    var matchIndex = windowPosition - Int(rep0) - 1
                    if matchIndex < 0 { matchIndex += windowSize }
                    var matchByte = UInt32(window[matchIndex])
                    var offset: UInt32 = 0x100
                    repeat {
                        matchByte <<= 1
                        let matchBit = matchByte & offset
                        let decoded = decoder.bit(coder + Int(offset &+ matchBit &+ symbol))
                        symbol = (symbol << 1) | decoded
                        if decoded != 0 { offset &= matchBit } else { offset &= ~matchBit }
                    } while symbol < 0x100
                }
                let value = UInt8(truncatingIfNeeded: symbol)
                window[windowPosition] = value
                windowPosition += 1
                if windowPosition == windowSize { windowPosition = 0 }
                if windowFill < windowSize { windowFill += 1 }
                position = position &+ 1
                output[produced] = value
                produced += 1
                state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6)
                continue
            }

            let length: Int
            if decoder.bit(probabilities + (LZMAModel.isRep + state)) == 0 {
                // Match with a new distance
                rep3 = rep2
                rep2 = rep1
                rep1 = rep0
                length = Self.decodeLength(&decoder, probabilities + LZMAModel.matchLength, positionState)
                state = state < LZMAModel.literalStates ? 7 : 10
                let distanceState = min(length - LZMAModel.minMatchLength, LZMAModel.distanceStates - 1)
                let slot = decoder.bitTree(probabilities + (LZMAModel.distanceSlot + distanceState * LZMAModel.distanceSlots), bits: 6)
                if slot < LZMAModel.distanceModelStart {
                    rep0 = slot
                } else {
                    let directBitCount = Int(slot >> 1) - 1
                    var distance = (2 | (slot & 1)) << UInt32(directBitCount)
                    if slot < LZMAModel.distanceModelEnd {
                        let base = LZMAModel.distanceSpecial + Int(distance) - Int(slot)
                        distance = distance &+ decoder.reverseBitTree(probabilities + base, bits: directBitCount)
                    } else {
                        distance = distance &+ (decoder.directBits(directBitCount - LZMAModel.alignBits) << UInt32(LZMAModel.alignBits))
                        distance = distance &+ decoder.reverseBitTree(probabilities + LZMAModel.distanceAlign, bits: LZMAModel.alignBits)
                    }
                    rep0 = distance
                    if distance == 0xFFFF_FFFF {
                        reachedEndMarker = true
                        break
                    }
                }
            } else {
                if decoder.bit(probabilities + (LZMAModel.isRep0 + state)) == 0 {
                    if decoder.bit(probabilities + (LZMAModel.isRep0Long + state * LZMAModel.positionStatesMax + positionState)) == 0 {
                        // Short repeat: one byte from the last distance
                        guard windowFill > 0, Int(rep0) < windowFill else {
                            failure = ArchiveError.corrupt("invalid match distance")
                            break
                        }
                        state = state < LZMAModel.literalStates ? 9 : 11
                        var matchIndex = windowPosition - Int(rep0) - 1
                        if matchIndex < 0 { matchIndex += windowSize }
                        let value = window[matchIndex]
                        window[windowPosition] = value
                        windowPosition += 1
                        if windowPosition == windowSize { windowPosition = 0 }
                        if windowFill < windowSize { windowFill += 1 }
                        position = position &+ 1
                        output[produced] = value
                        produced += 1
                        continue
                    }
                } else {
                    let distance: UInt32
                    if decoder.bit(probabilities + (LZMAModel.isRep1 + state)) == 0 {
                        distance = rep1
                    } else {
                        if decoder.bit(probabilities + (LZMAModel.isRep2 + state)) == 0 {
                            distance = rep2
                        } else {
                            distance = rep3
                            rep3 = rep2
                        }
                        rep2 = rep1
                    }
                    rep1 = rep0
                    rep0 = distance
                }
                length = Self.decodeLength(&decoder, probabilities + LZMAModel.repLength, positionState)
                state = state < LZMAModel.literalStates ? 8 : 11
            }

            guard UInt64(rep0) < UInt64(windowFill) else {
                failure = ArchiveError.corrupt("invalid match distance")
                break
            }
            pendingMatchLength = length
            produced = copyMatch(into: output, produced: produced, limit: count)
        }

        self.state = state
        range = decoder.range
        code = decoder.code
        inputPosition = decoder.position
        if let failure { throw failure }
        try checkInput()
        return produced
    }

    @inline(__always)
    private static func decodeLength(_ decoder: inout RangeDecoder, _ coder: UnsafeMutablePointer<UInt16>, _ positionState: Int) -> Int {
        if decoder.bit(coder + LZMAModel.lengthChoice) == 0 {
            let base = coder + (LZMAModel.lengthLow + positionState * LZMAModel.lengthLowSymbols)
            return LZMAModel.minMatchLength + Int(decoder.bitTree(base, bits: 3))
        }
        if decoder.bit(coder + (LZMAModel.lengthChoice + 1)) == 0 {
            let base = coder + (LZMAModel.lengthMid + positionState * LZMAModel.lengthMidSymbols)
            return LZMAModel.minMatchLength + LZMAModel.lengthLowSymbols + Int(decoder.bitTree(base, bits: 3))
        }
        return LZMAModel.minMatchLength + LZMAModel.lengthLowSymbols + LZMAModel.lengthMidSymbols
            + Int(decoder.bitTree(coder + LZMAModel.lengthHigh, bits: 8))
    }

    /// Copies as much of the pending match as the output budget allows.
    private func copyMatch(into output: UnsafeMutablePointer<UInt8>, produced: Int, limit: Int) -> Int {
        let take = min(pendingMatchLength, limit - produced)
        guard take > 0 else { return produced }
        var source = windowPosition - Int(rep0) - 1
        if source < 0 { source += windowSize }
        var target = windowPosition
        var written = produced
        var left = take
        while left > 0 {
            let value = window[source]
            window[target] = value
            output[written] = value
            written += 1
            source += 1
            if source == windowSize { source = 0 }
            target += 1
            if target == windowSize { target = 0 }
            left -= 1
        }
        windowPosition = target
        windowFill = min(windowFill + take, windowSize)
        position = position &+ UInt32(truncatingIfNeeded: take)
        pendingMatchLength -= take
        return written
    }
}

// MARK: - LZMA (single stream)

/// Raw LZMA stream with known output size, as stored in 7z and ZIP.
final class LZMASource: ByteSource {
    private let core: LZMACore
    private var remaining: UInt64
    private var started = false

    /// - Parameter properties: 5 bytes — lc/lp/pb byte, then the dictionary size (little endian).
    init(_ upstream: ByteSource, properties: [UInt8], unpackedSize: UInt64) throws {
        guard properties.count >= 5 else { throw ArchiveError.corrupt("invalid LZMA properties") }
        let model = try LZMACore.properties(from: properties[0])
        let dictionarySize = try UInt64(Bytes.uint32(properties, 1))
        core = try LZMACore(source: upstream, dictionarySize: dictionarySize, unpackedSize: unpackedSize)
        core.setProperties(lc: model.lc, lp: model.lp, pb: model.pb)
        remaining = unpackedSize
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let want = Int(min(UInt64(count), remaining))
        guard want > 0 else { return 0 }
        if !started {
            try core.startRangeDecoder()
            started = true
        }
        let got = try core.decode(into: buffer, count: want)
        guard got == want else { throw ArchiveError.corrupt("compressed data ended early") }
        remaining -= UInt64(got)
        return got
    }
}

// MARK: - LZMA2

/// LZMA2: a sequence of chunks, each either stored or LZMA-coded, with explicit resets.
final class LZMA2Source: ByteSource {
    private let core: LZMACore
    private var remaining: UInt64
    private var chunkRemaining = 0
    private var chunkIsCompressed = false
    private var chunkInputStart: Int64 = 0
    private var chunkCompressedSize = 0
    private var needsDictionaryReset = true
    private var needsProperties = true
    private var needsStateReset = true
    private var ended = false

    /// - Parameter properties: 1 byte encoding the dictionary size.
    init(_ upstream: ByteSource, properties: [UInt8], unpackedSize: UInt64) throws {
        guard let first = properties.first, first <= 40 else { throw ArchiveError.corrupt("invalid LZMA2 properties") }
        let dictionarySize: UInt64 = first == 40
            ? 0xFFFF_FFFF
            : UInt64(2 | (first & 1)) << UInt64(first / 2 + 11)
        core = try LZMACore(source: upstream, dictionarySize: dictionarySize, unpackedSize: unpackedSize)
        remaining = unpackedSize
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let want = Int(min(UInt64(count), remaining))
        var produced = 0
        while produced < want && !ended {
            if chunkRemaining == 0 {
                try readChunkHeader()
                if ended { break }
            }
            let take = min(want - produced, chunkRemaining)
            if chunkIsCompressed {
                let got = try core.decode(into: buffer + produced, count: take)
                guard got == take else { throw ArchiveError.corrupt("compressed data ended early") }
            } else {
                try core.copyUncompressed(into: buffer + produced, count: take)
            }
            produced += take
            chunkRemaining -= take
            if chunkRemaining == 0 && chunkIsCompressed {
                let clean = try core.finishRangeDecoder()
                let used = core.consumedInput - chunkInputStart
                guard clean, used == Int64(chunkCompressedSize) else {
                    throw ArchiveError.corrupt("compressed chunk is inconsistent")
                }
            }
        }
        remaining -= UInt64(produced)
        return produced
    }

    private func readChunkHeader() throws {
        let control = try core.readByte()
        if control == 0 {
            ended = true
            return
        }
        if control == 1 || control >= 0xE0 {
            core.resetDictionary()
            needsDictionaryReset = false
            if control == 1 {
                needsProperties = true
                needsStateReset = true
            }
        } else if needsDictionaryReset {
            throw ArchiveError.corrupt("invalid LZMA2 stream")
        }

        if control >= 0x80 {
            let sizeHigh = Int(control & 0x1F) << 16
            let unpackedHigh = try Int(core.readByte())
            let unpackedLow = try Int(core.readByte())
            let packedHigh = try Int(core.readByte())
            let packedLow = try Int(core.readByte())
            let unpacked = sizeHigh + (unpackedHigh << 8) + unpackedLow + 1
            let packed = (packedHigh << 8) + packedLow + 1
            let resetMode = Int(control >> 5) & 3
            if resetMode >= 2 {
                let model = try LZMACore.properties(from: core.readByte())
                guard model.lc + model.lp <= 4 else { throw ArchiveError.corrupt("invalid LZMA2 properties") }
                core.setProperties(lc: model.lc, lp: model.lp, pb: model.pb)
                needsProperties = false
                needsStateReset = false
            } else {
                guard !needsProperties else { throw ArchiveError.corrupt("invalid LZMA2 stream") }
                if resetMode == 1 {
                    core.resetState()
                    needsStateReset = false
                } else if needsStateReset {
                    throw ArchiveError.corrupt("invalid LZMA2 stream")
                }
            }
            chunkInputStart = core.consumedInput
            chunkCompressedSize = packed
            try core.startRangeDecoder()
            chunkRemaining = unpacked
            chunkIsCompressed = true
        } else if control <= 2 {
            let sizeHigh = try Int(core.readByte())
            let sizeLow = try Int(core.readByte())
            chunkRemaining = (sizeHigh << 8) + sizeLow + 1
            chunkIsCompressed = false
        } else {
            throw ArchiveError.corrupt("invalid LZMA2 stream")
        }
    }
}
