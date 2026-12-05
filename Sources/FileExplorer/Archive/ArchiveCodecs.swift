import Foundation
import Compression
import CommonCrypto
import zlib

// Hardware-backed primitives. Everything here is a thin wrapper over a library that ships
// with macOS, so the app stays one binary with nothing to install:
//  - Compression.framework: Apple's hand-tuned DEFLATE decoder (NEON on Apple silicon, SSE/AVX on Intel).
//  - CommonCrypto: AES and SHA through the CPU's AES / SHA instructions (ARMv8 Crypto, AES-NI).
//  - libz: CRC-32 through the CPU's CRC / carry-less multiply instructions, and gzip framing.

// MARK: - CRC-32

enum Checksum {
    /// Continues a CRC-32 (IEEE) over `count` bytes.
    static func crc32(_ seed: UInt32, _ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt32 {
        var crc = uLong(seed)
        var cursor = bytes
        var left = count
        while left > 0 {
            let step = min(left, 1 << 30)
            crc = zlib.crc32(crc, cursor, uInt(step))
            cursor += step
            left -= step
        }
        return UInt32(truncatingIfNeeded: crc)
    }

    static func crc32(of bytes: [UInt8]) -> UInt32 {
        guard !bytes.isEmpty else { return 0 }
        return bytes.withUnsafeBufferPointer { crc32(0, $0.baseAddress!, $0.count) }
    }

    /// Byte-wise table for the legacy ZIP cipher, which runs CRC-32 one byte at a time.
    static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = (value & 1) != 0 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1 }
        return value
    }
}

// MARK: - DEFLATE (raw)

/// Raw DEFLATE decoder (ZIP method 8, 7z Deflate) on Compression.framework.
final class InflateSource: ByteSource {
    private static let inputCapacity = 64 * 1024

    private let upstream: ByteSource
    private let stream: UnsafeMutablePointer<compression_stream>
    private let input: UnsafeMutablePointer<UInt8>
    private var isReady = false
    private var upstreamEnded = false
    private var finished = false

    init(_ upstream: ByteSource) {
        self.upstream = upstream
        self.stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        self.input = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.inputCapacity)
    }

    deinit {
        if isReady { compression_stream_destroy(stream) }
        stream.deallocate()
        input.deallocate()
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        guard count > 0, !finished else { return 0 }
        if !isReady {
            guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                throw ArchiveError.io("Couldn't start the decompressor.")
            }
            stream.pointee.src_ptr = UnsafePointer(input)
            stream.pointee.src_size = 0
            isReady = true
        }
        stream.pointee.dst_ptr = buffer
        stream.pointee.dst_size = count
        while stream.pointee.dst_size == count {
            if stream.pointee.src_size == 0 && !upstreamEnded {
                let got = try upstream.read(into: input, count: Self.inputCapacity)
                if got <= 0 { upstreamEnded = true }
                stream.pointee.src_ptr = UnsafePointer(input)
                stream.pointee.src_size = max(got, 0)
            }
            let flags: Int32 = upstreamEnded ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let status = compression_stream_process(stream, flags)
            if status == COMPRESSION_STATUS_END {
                finished = true
                break
            }
            guard status == COMPRESSION_STATUS_OK else { throw ArchiveError.corrupt("compressed data is invalid") }
            if upstreamEnded && stream.pointee.src_size == 0 && stream.pointee.dst_size == count {
                throw ArchiveError.corrupt("compressed data is truncated")
            }
        }
        return count - stream.pointee.dst_size
    }
}

// MARK: - gzip

/// gzip decoder on libz, which validates the header and the CRC-32 trailer of each member
/// and reports exactly where a member ends, so concatenated members decode correctly.
final class GzipSource: ByteSource {
    private static let inputCapacity = 64 * 1024
    /// 15 window bits + 16 selects the gzip wrapper.
    private static let gzipWindowBits: Int32 = 15 + 16

    private let upstream: ByteSource
    private let stream: UnsafeMutablePointer<z_stream>
    private let input: UnsafeMutablePointer<UInt8>
    private var isReady = false
    private var upstreamEnded = false
    private var memberEnded = false
    private var finished = false

    init(_ upstream: ByteSource) {
        self.upstream = upstream
        // zlib keeps a pointer back to the stream, so it needs a stable heap address.
        let state = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        state.initialize(to: z_stream())
        self.stream = state
        self.input = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.inputCapacity)
    }

    deinit {
        if isReady { inflateEnd(stream) }
        stream.deinitialize(count: 1)
        stream.deallocate()
        input.deallocate()
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        guard count > 0, !finished else { return 0 }
        if !isReady {
            let status = inflateInit2_(stream, Self.gzipWindowBits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard status == Z_OK else { throw ArchiveError.io("Couldn't start the decompressor.") }
            isReady = true
        }
        let wanted = min(count, Int(Int32.max))
        stream.pointee.next_out = buffer
        stream.pointee.avail_out = uInt(wanted)
        while Int(stream.pointee.avail_out) == wanted {
            if stream.pointee.avail_in == 0 && !upstreamEnded {
                let got = try upstream.read(into: input, count: Self.inputCapacity)
                if got <= 0 { upstreamEnded = true }
                stream.pointee.next_in = input
                stream.pointee.avail_in = uInt(max(got, 0))
            }
            if memberEnded {
                // Another member may follow; anything else (padding, a signature) ends the stream.
                guard stream.pointee.avail_in > 0, stream.pointee.next_in.pointee == 0x1F,
                      inflateReset(stream) == Z_OK else {
                    finished = true
                    break
                }
                memberEnded = false
            }
            if stream.pointee.avail_in == 0 { throw ArchiveError.corrupt("compressed data is truncated") }
            let status = inflate(stream, Z_NO_FLUSH)
            if status == Z_STREAM_END {
                memberEnded = true
            } else if status != Z_OK && status != Z_BUF_ERROR {
                throw ArchiveError.corrupt("compressed data is invalid")
            }
        }
        return wanted - Int(stream.pointee.avail_out)
    }
}

// MARK: - AES

/// AES-CBC decryption without padding (7z, RAR5). Input must be whole 16-byte blocks.
final class AESCBCDecryptor {
    static let blockSize = 16
    private var cryptor: CCCryptorRef?

    init(key: [UInt8], iv: [UInt8]) throws {
        guard [16, 24, 32].contains(key.count), iv.count == Self.blockSize else {
            throw ArchiveError.corrupt("invalid encryption parameters")
        }
        var reference: CCCryptorRef?
        let status = CCCryptorCreate(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(0),
                                     key, key.count, iv, &reference)
        guard status == CCCryptorStatus(kCCSuccess), reference != nil else {
            throw ArchiveError.io("Couldn't start decryption.")
        }
        cryptor = reference
    }

    deinit {
        if let cryptor { CCCryptorRelease(cryptor) }
    }

    func decrypt(_ input: UnsafePointer<UInt8>, count: Int, into output: UnsafeMutablePointer<UInt8>) throws {
        guard count % Self.blockSize == 0 else { throw ArchiveError.corrupt("encrypted data is misaligned") }
        guard count > 0 else { return }
        var moved = 0
        let status = CCCryptorUpdate(cryptor, input, count, output, count, &moved)
        guard status == CCCryptorStatus(kCCSuccess), moved == count else {
            throw ArchiveError.corrupt("decryption failed")
        }
    }

    func decrypt(_ bytes: [UInt8]) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: bytes.count)
        guard !bytes.isEmpty else { return output }
        try bytes.withUnsafeBufferPointer { source in
            try output.withUnsafeMutableBufferPointer { target in
                try decrypt(source.baseAddress!, count: source.count, into: target.baseAddress!)
            }
        }
        return output
    }
}

/// Decrypts an AES-CBC stream whose length is a multiple of the block size.
final class AESCBCSource: ByteSource {
    private static let chunkSize = 64 * 1024

    private let upstream: ByteSource
    private let decryptor: AESCBCDecryptor
    private let cipherText: UnsafeMutablePointer<UInt8>
    private let plainText: UnsafeMutablePointer<UInt8>
    private var plainStart = 0
    private var plainEnd = 0

    init(_ upstream: ByteSource, key: [UInt8], iv: [UInt8]) throws {
        self.upstream = upstream
        self.decryptor = try AESCBCDecryptor(key: key, iv: iv)
        self.cipherText = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.chunkSize)
        self.plainText = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.chunkSize)
    }

    deinit {
        // Don't leave decrypted content behind in freed memory.
        plainText.update(repeating: 0, count: Self.chunkSize)
        cipherText.deallocate()
        plainText.deallocate()
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        guard count > 0 else { return 0 }
        if plainStart == plainEnd {
            let got = try upstream.readUpTo(into: cipherText, count: Self.chunkSize)
            let whole = got - got % AESCBCDecryptor.blockSize
            guard whole > 0 else { return 0 }
            try decryptor.decrypt(UnsafePointer(cipherText), count: whole, into: plainText)
            plainStart = 0
            plainEnd = whole
        }
        let take = min(count, plainEnd - plainStart)
        buffer.update(from: plainText + plainStart, count: take)
        plainStart += take
        return take
    }
}

/// AES in counter mode with the little-endian counter WinZip uses. CommonCrypto's own CTR
/// mode counts big-endian, so the key stream is produced with hardware AES-ECB in batches.
final class AESLittleEndianCounter {
    private static let batchBlocks = 256
    private static let blockSize = 16

    private var cryptor: CCCryptorRef?
    private var counter: UInt64 = 1
    private let counters: UnsafeMutablePointer<UInt8>
    private let keyStream: UnsafeMutablePointer<UInt8>
    private var keyStreamPosition = 0
    private var keyStreamCount = 0

    init(key: [UInt8]) throws {
        counters = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.batchBlocks * Self.blockSize)
        keyStream = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.batchBlocks * Self.blockSize)
        var reference: CCCryptorRef?
        let status = CCCryptorCreate(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                                     key, key.count, nil, &reference)
        guard status == CCCryptorStatus(kCCSuccess), reference != nil else {
            throw ArchiveError.io("Couldn't start decryption.")
        }
        cryptor = reference
    }

    deinit {
        if let cryptor { CCCryptorRelease(cryptor) }
        keyStream.update(repeating: 0, count: Self.batchBlocks * Self.blockSize)
        counters.deallocate()
        keyStream.deallocate()
    }

    /// XORs the key stream over `count` bytes in place.
    func apply(to data: UnsafeMutablePointer<UInt8>, count: Int) throws {
        var done = 0
        while done < count {
            if keyStreamPosition == keyStreamCount { try refill() }
            let take = min(count - done, keyStreamCount - keyStreamPosition)
            for index in 0..<take {
                data[done + index] ^= keyStream[keyStreamPosition + index]
            }
            keyStreamPosition += take
            done += take
        }
    }

    private func refill() throws {
        let total = Self.batchBlocks * Self.blockSize
        counters.update(repeating: 0, count: total)
        for block in 0..<Self.batchBlocks {
            var value = counter
            for index in 0..<8 {
                counters[block * Self.blockSize + index] = UInt8(truncatingIfNeeded: value)
                value >>= 8
            }
            counter &+= 1
        }
        var moved = 0
        let status = CCCryptorUpdate(cryptor, counters, total, keyStream, total, &moved)
        guard status == CCCryptorStatus(kCCSuccess), moved == total else {
            throw ArchiveError.corrupt("decryption failed")
        }
        keyStreamPosition = 0
        keyStreamCount = total
    }
}

// MARK: - Hashes and key derivation

/// Incremental HMAC-SHA1 (WinZip AES authentication code).
final class HMACSHA1 {
    private var context = CCHmacContext()

    init(key: [UInt8]) {
        CCHmacInit(&context, CCHmacAlgorithm(kCCHmacAlgSHA1), key, key.count)
    }

    func update(_ bytes: UnsafePointer<UInt8>, count: Int) {
        CCHmacUpdate(&context, bytes, count)
    }

    func finish() -> [UInt8] {
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        CCHmacFinal(&context, &mac)
        return mac
    }
}

enum KeyDerivation {
    enum PseudoRandomFunction {
        case hmacSHA1, hmacSHA256
    }

    /// PBKDF2 (WinZip AES: HMAC-SHA1, RAR5: HMAC-SHA256).
    static func pbkdf2(password: [UInt8], salt: [UInt8], rounds: UInt32,
                       function: PseudoRandomFunction, keyLength: Int) throws -> [UInt8] {
        guard !password.isEmpty, rounds > 0, keyLength > 0 else { throw ArchiveError.passwordRequired }
        let algorithm = function == .hmacSHA1 ? kCCPRFHmacAlgSHA1 : kCCPRFHmacAlgSHA256
        var derived = [UInt8](repeating: 0, count: keyLength)
        let status: Int32 = password.withUnsafeBufferPointer { raw -> Int32 in
            raw.withMemoryRebound(to: CChar.self) { chars -> Int32 in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), chars.baseAddress, chars.count,
                                     salt, salt.count, CCPseudoRandomAlgorithm(algorithm), rounds,
                                     &derived, keyLength)
            }
        }
        guard status == Int32(kCCSuccess) else { throw ArchiveError.io("Couldn't derive the decryption key.") }
        return derived
    }

    /// 7z key: SHA-256 over 2^n repetitions of salt + UTF-16LE password + 64-bit counter.
    static func sevenZip(password: [UInt8], salt: [UInt8], log2Rounds: Int) throws -> [UInt8] {
        let keyLength = Int(CC_SHA256_DIGEST_LENGTH)
        if log2Rounds == 0x3F {
            // Special value: the key is the salt and password themselves, zero padded.
            var key = Array((salt + password).prefix(keyLength))
            key += [UInt8](repeating: 0, count: keyLength - key.count)
            return key
        }
        guard log2Rounds >= 0, log2Rounds <= ArchiveLimits.maxKeyDerivationLog2 else {
            throw ArchiveError.limit("key derivation cost")
        }
        let prefix = salt + password
        let unit = prefix.count + 8
        let batch = 512
        var block = [UInt8](repeating: 0, count: unit * batch)
        for index in 0..<batch {
            block.replaceSubrange((index * unit)..<(index * unit + prefix.count), with: prefix)
        }
        var context = CC_SHA256_CTX()
        CC_SHA256_Init(&context)
        let rounds = UInt64(1) << UInt64(log2Rounds)
        var counter: UInt64 = 0
        while counter < rounds {
            let units = Int(min(UInt64(batch), rounds - counter))
            block.withUnsafeMutableBufferPointer { buffer in
                for index in 0..<units {
                    var value = counter + UInt64(index)
                    let base = index * unit + prefix.count
                    for byte in 0..<8 {
                        buffer[base + byte] = UInt8(truncatingIfNeeded: value)
                        value >>= 8
                    }
                }
                _ = CC_SHA256_Update(&context, buffer.baseAddress, CC_LONG(units * unit))
            }
            counter += UInt64(units)
        }
        var digest = [UInt8](repeating: 0, count: keyLength)
        _ = CC_SHA256_Final(&digest, &context)
        return digest
    }

    /// One-shot HMAC-SHA256 (RAR5 keyed checksums).
    static func hmacSHA256(key: [UInt8], message: [UInt8]) -> [UInt8] {
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA256), key, key.count, message, message.count, &mac)
        return mac
    }

    /// Constant-time comparison for password check values and authentication codes.
    static func constantTimeEquals(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in 0..<lhs.count { difference |= lhs[index] ^ rhs[index] }
        return difference == 0
    }
}
