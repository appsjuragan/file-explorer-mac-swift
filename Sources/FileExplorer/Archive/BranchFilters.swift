import Foundation

// Executable filters used by 7z. Compressors rewrite relative branch targets into absolute
// ones so repeated calls compress better; these put the original bytes back.

/// Address conversion applied in place to a buffer. Returns how many leading bytes are
/// final; the rest is carried over until more input arrives.
protocol BranchConverter {
    mutating func convert(_ buffer: UnsafeMutablePointer<UInt8>, count: Int, streamPosition: UInt32) -> Int
}

/// Runs a `BranchConverter` over a stream through one 64 KiB buffer.
final class BranchFilterSource<Converter: BranchConverter>: ByteSource {
    private let capacity = 64 * 1024
    private let upstream: ByteSource
    private var converter: Converter
    private let buffer: UnsafeMutablePointer<UInt8>
    /// Bytes held in `buffer`.
    private var filled = 0
    /// Next byte to hand out.
    private var readPosition = 0
    /// Converted bytes not yet handed out.
    private var ready = 0
    private var streamPosition: UInt32 = 0
    private var upstreamEnded = false

    init(_ upstream: ByteSource, converter: Converter) {
        self.upstream = upstream
        self.converter = converter
        self.buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64 * 1024)
    }

    deinit { buffer.deallocate() }

    func read(into output: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        guard count > 0 else { return 0 }
        while ready == 0 {
            let carried = filled - readPosition
            if upstreamEnded && carried == 0 { return 0 }
            if readPosition > 0 {
                if carried > 0 { buffer.update(from: buffer + readPosition, count: carried) }
                readPosition = 0
                filled = carried
            }
            if !upstreamEnded {
                let got = try upstream.read(into: buffer + filled, count: capacity - filled)
                if got <= 0 { upstreamEnded = true } else { filled += got }
            }
            let converted = converter.convert(buffer, count: filled, streamPosition: streamPosition)
            streamPosition = streamPosition &+ UInt32(truncatingIfNeeded: converted)
            // At the end of the stream the unconverted tail passes through unchanged.
            ready = upstreamEnded ? filled : converted
        }
        let take = min(count, ready)
        output.update(from: buffer + readPosition, count: take)
        readPosition += take
        ready -= take
        return take
    }
}

/// x86 CALL/JMP (E8/E9) filter, "BCJ".
struct X86BranchConverter: BranchConverter {
    private static let maskToAllowedStatus: [Bool] = [true, true, true, false, true, false, false, false]
    private static let maskToBitNumber: [UInt32] = [0, 1, 2, 2, 3, 3, 3, 3]

    private var previousMask: UInt32 = 0

    init() {}

    @inline(__always)
    private static func isSignByte(_ value: UInt8) -> Bool { value == 0x00 || value == 0xFF }

    mutating func convert(_ buffer: UnsafeMutablePointer<UInt8>, count: Int, streamPosition: UInt32) -> Int {
        guard count > 4 else { return 0 }
        let limit = count - 4
        var previousPosition = -1
        var mask = previousMask
        var index = 0
        while index < limit {
            if (buffer[index] & 0xFE) != 0xE8 {
                index += 1
                continue
            }
            let gap = index - previousPosition
            if gap > 3 {
                mask = 0
            } else {
                mask = (mask << UInt32(gap - 1)) & 7
                if mask != 0 {
                    let probe = buffer[index + 4 - Int(Self.maskToBitNumber[Int(mask)])]
                    if !Self.maskToAllowedStatus[Int(mask)] || Self.isSignByte(probe) {
                        previousPosition = index
                        mask = (mask << 1) | 1
                        index += 1
                        continue
                    }
                }
            }
            previousPosition = index

            if Self.isSignByte(buffer[index + 4]) {
                var source = UInt32(buffer[index + 1]) | (UInt32(buffer[index + 2]) << 8)
                    | (UInt32(buffer[index + 3]) << 16) | (UInt32(buffer[index + 4]) << 24)
                var destination: UInt32 = 0
                while true {
                    destination = source &- (streamPosition &+ UInt32(truncatingIfNeeded: index) &+ 5)
                    if mask == 0 { break }
                    let shift = Self.maskToBitNumber[Int(mask)] * 8
                    let probe = UInt8(truncatingIfNeeded: destination >> (24 - shift))
                    if !Self.isSignByte(probe) { break }
                    source = destination ^ ((UInt32(1) << (32 - shift)) &- 1)
                }
                destination &= 0x01FF_FFFF
                destination |= UInt32(0) &- (destination & 0x0100_0000)
                buffer[index + 1] = UInt8(truncatingIfNeeded: destination)
                buffer[index + 2] = UInt8(truncatingIfNeeded: destination >> 8)
                buffer[index + 3] = UInt8(truncatingIfNeeded: destination >> 16)
                buffer[index + 4] = UInt8(truncatingIfNeeded: destination >> 24)
                index += 4
            } else {
                mask = (mask << 1) | 1
            }
            index += 1
        }
        let gap = index - previousPosition
        previousMask = gap > 3 ? 0 : mask << UInt32(gap - 1)
        return index
    }
}

/// ARM64 BL and ADRP filter.
struct ARM64BranchConverter: BranchConverter {
    init() {}

    mutating func convert(_ buffer: UnsafeMutablePointer<UInt8>, count: Int, streamPosition: UInt32) -> Int {
        var index = 0
        while index + 4 <= count {
            var instruction = UInt32(buffer[index]) | (UInt32(buffer[index + 1]) << 8)
                | (UInt32(buffer[index + 2]) << 16) | (UInt32(buffer[index + 3]) << 24)
            let programCounter = streamPosition &+ UInt32(truncatingIfNeeded: index)
            var changed = false
            if (instruction >> 26) == 0x25 {
                let offset = UInt32(0) &- (programCounter >> 2)
                instruction = 0x9400_0000 | ((instruction &+ offset) & 0x03FF_FFFF)
                changed = true
            } else if (instruction & 0x9F00_0000) == 0x9000_0000 {
                let source = ((instruction >> 29) & 3) | ((instruction >> 3) & 0x001F_FFFC)
                if ((source &+ 0x0002_0000) & 0x001C_0000) == 0 {
                    let offset = UInt32(0) &- (programCounter >> 12)
                    let destination = source &+ offset
                    instruction &= 0x9000_001F
                    instruction |= (destination & 3) << 29
                    instruction |= (destination & 0x0003_FFFC) << 3
                    instruction |= (UInt32(0) &- (destination & 0x0002_0000)) & 0x00E0_0000
                    changed = true
                }
            }
            if changed {
                buffer[index] = UInt8(truncatingIfNeeded: instruction)
                buffer[index + 1] = UInt8(truncatingIfNeeded: instruction >> 8)
                buffer[index + 2] = UInt8(truncatingIfNeeded: instruction >> 16)
                buffer[index + 3] = UInt8(truncatingIfNeeded: instruction >> 24)
            }
            index += 4
        }
        return index
    }
}

/// 32-bit ARM BL filter.
struct ARMBranchConverter: BranchConverter {
    init() {}

    mutating func convert(_ buffer: UnsafeMutablePointer<UInt8>, count: Int, streamPosition: UInt32) -> Int {
        var index = 0
        while index + 4 <= count {
            if buffer[index + 3] == 0xEB {
                var source = UInt32(buffer[index]) | (UInt32(buffer[index + 1]) << 8) | (UInt32(buffer[index + 2]) << 16)
                source <<= 2
                let destination = (source &- (streamPosition &+ UInt32(truncatingIfNeeded: index) &+ 8)) >> 2
                buffer[index] = UInt8(truncatingIfNeeded: destination)
                buffer[index + 1] = UInt8(truncatingIfNeeded: destination >> 8)
                buffer[index + 2] = UInt8(truncatingIfNeeded: destination >> 16)
            }
            index += 4
        }
        return index
    }
}

/// Delta filter: each byte is stored as the difference from the byte `distance` back.
final class DeltaSource: ByteSource {
    private let upstream: ByteSource
    private let distance: Int
    private var history = [UInt8](repeating: 0, count: 256)
    private var position = 0

    /// - Parameter properties: one byte holding `distance - 1`.
    init(_ upstream: ByteSource, properties: [UInt8]) throws {
        guard let first = properties.first else { throw ArchiveError.corrupt("invalid Delta properties") }
        self.upstream = upstream
        self.distance = Int(first) + 1
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let got = try upstream.read(into: buffer, count: count)
        guard got > 0 else { return 0 }
        history.withUnsafeMutableBufferPointer { past in
            for index in 0..<got {
                let value = buffer[index] &+ past[(position &- distance) & 0xFF]
                buffer[index] = value
                past[position & 0xFF] = value
                position &+= 1
            }
        }
        return got
    }
}

/// BCJ2: x86 filter that keeps CALL and JMP targets in two side streams and uses a small
/// range coder to say which E8/E9/Jcc bytes were converted. Four inputs, one output.
final class BCJ2Source: ByteSource {
    private let main: BufferedReader
    private let call: BufferedReader
    private let jump: BufferedReader
    private let rangeInput: BufferedReader
    private var remaining: UInt64
    private var probabilities = [UInt16](repeating: 1 << 10, count: 258)
    private var range: UInt32 = 0xFFFF_FFFF
    private var code: UInt32 = 0
    private var started = false
    private var previousByte: UInt8 = 0
    private var outputPosition: UInt32 = 0
    /// Address bytes that didn't fit in the caller's buffer.
    private var pending: [UInt8] = []

    init(main: ByteSource, call: ByteSource, jump: ByteSource, range: ByteSource, unpackedSize: UInt64) {
        self.main = BufferedReader(main)
        self.call = BufferedReader(call, capacity: 16 * 1024)
        self.jump = BufferedReader(jump, capacity: 16 * 1024)
        self.rangeInput = BufferedReader(range, capacity: 16 * 1024)
        self.remaining = unpackedSize
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let want = Int(min(UInt64(count), remaining))
        guard want > 0 else { return 0 }
        if !started {
            started = true
            for _ in 0..<5 {
                let next = try rangeInput.readByte()
                code = (code << 8) | UInt32(next)
            }
        }
        var produced = 0
        while produced < want && !pending.isEmpty {
            buffer[produced] = pending.removeFirst()
            produced += 1
        }
        while produced < want {
            let value = try main.readByte()
            buffer[produced] = value
            produced += 1
            outputPosition = outputPosition &+ 1
            let isBranch = (value & 0xFE) == 0xE8 || (previousByte == 0x0F && (value & 0xF0) == 0x80)
            if !isBranch {
                previousByte = value
                continue
            }
            let index = value == 0xE8 ? Int(previousByte) : (value == 0xE9 ? 256 : 257)
            if range < (1 << 24) {
                let next = try rangeInput.readByte()
                range <<= 8
                code = (code << 8) | UInt32(next)
            }
            let probability = UInt32(probabilities[index])
            let bound = (range >> 11) &* probability
            if code < bound {
                range = bound
                probabilities[index] = UInt16(truncatingIfNeeded: probability &+ ((2_048 &- probability) >> 5))
                previousByte = value
                continue
            }
            range = range &- bound
            code = code &- bound
            probabilities[index] = UInt16(truncatingIfNeeded: probability &- (probability >> 5))

            let stream = value == 0xE8 ? call : jump
            var source: UInt32 = 0
            for _ in 0..<4 {
                let next = try stream.readByte()
                source = (source << 8) | UInt32(next)
            }
            let destination = source &- (outputPosition &+ 4)
            outputPosition = outputPosition &+ 4
            previousByte = UInt8(truncatingIfNeeded: destination >> 24)
            for shift in stride(from: 0, to: 32, by: 8) {
                let byte = UInt8(truncatingIfNeeded: destination >> UInt32(shift))
                if produced < want {
                    buffer[produced] = byte
                    produced += 1
                } else {
                    pending.append(byte)
                }
            }
        }
        remaining -= UInt64(produced)
        return produced
    }
}
