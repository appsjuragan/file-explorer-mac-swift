import Foundation

/// ZIP reader: central directory (with ZIP64), Stored / Deflate / LZMA entries, and both
/// password schemes found in the wild — the legacy PKWARE stream cipher and WinZip AES.
final class ZipArchiveReader: ArchiveReader {
    let kind = ArchiveKind.zip
    private(set) var entries: [ArchiveEntry] = []

    private struct Record {
        let localHeaderOffset: Int64
        let compressedSize: Int64
        let uncompressedSize: Int64
        let crc: UInt32
        let method: UInt16
        let flags: UInt16
        let dosTime: UInt16
        /// WinZip AES key strength (1 = 128, 2 = 192, 3 = 256 bits); 0 when AES isn't used.
        let aesStrength: UInt8
        /// 1 = AE-1 (CRC kept), 2 = AE-2 (CRC zeroed, the HMAC is the integrity check).
        let aesVersion: UInt8
        /// The real compression method of an AES entry.
        let aesMethod: UInt16
    }

    private enum Signature {
        static let endOfDirectory: UInt32 = 0x0605_4B50
        static let zip64Locator: UInt32 = 0x0706_4B50
        static let zip64EndOfDirectory: UInt32 = 0x0606_4B50
        static let centralHeader: UInt32 = 0x0201_4B50
        static let localHeader: UInt32 = 0x0403_4B50
    }

    private enum Flag {
        static let encrypted: UInt16 = 0x0001
        static let dataDescriptor: UInt16 = 0x0008
        static let strongEncryption: UInt16 = 0x0040
    }

    private enum Method {
        static let stored: UInt16 = 0
        static let deflate: UInt16 = 8
        static let deflate64: UInt16 = 9
        static let bzip2: UInt16 = 12
        static let lzma: UInt16 = 14
        static let zstandard: UInt16 = 93
        static let xz: UInt16 = 95
        static let ppmd: UInt16 = 98
        static let aes: UInt16 = 99
    }

    private enum ExtraField {
        static let zip64: UInt16 = 0x0001
        static let extendedTimestamp: UInt16 = 0x5455
        static let unicodePath: UInt16 = 0x7075
        static let aes: UInt16 = 0x9901
    }

    private static let endRecordSize = 22
    private static let maxCommentSize = 65_535
    private static let localHeaderSize = 30
    private static let unixHost: UInt16 = 3

    private let file: RandomAccessFile
    private var records: [Record] = []
    /// Bytes placed before the archive proper (self-extractor stub); added to every offset.
    private var offsetShift: Int64 = 0

    static func matches(signature: [UInt8]) -> Bool {
        signature.count >= 4 && signature[0] == 0x50 && signature[1] == 0x4B
            && ((signature[2] == 0x03 && signature[3] == 0x04) || (signature[2] == 0x05 && signature[3] == 0x06))
    }

    init(file: RandomAccessFile) throws {
        self.file = file
        try readDirectory()
    }

    // MARK: - Directory

    private func readDirectory() throws {
        let tailSize = Int(min(file.size, Int64(Self.endRecordSize + Self.maxCommentSize)))
        guard tailSize >= Self.endRecordSize else { throw ArchiveError.notAnArchive }
        let tailOffset = file.size - Int64(tailSize)
        let tail = try file.bytes(at: tailOffset, count: tailSize)

        var endIndex = -1
        var candidate = tailSize - Self.endRecordSize
        while candidate >= 0 {
            if tail[candidate] == 0x50, try Bytes.uint32(tail, candidate) == Signature.endOfDirectory {
                let commentLength = Int(try Bytes.uint16(tail, candidate + 20))
                if candidate + Self.endRecordSize + commentLength <= tailSize {
                    endIndex = candidate
                    break
                }
            }
            candidate -= 1
        }
        guard endIndex >= 0 else { throw ArchiveError.corrupt("no ZIP directory found") }

        let endOffset = tailOffset + Int64(endIndex)
        var entryCount = UInt64(try Bytes.uint16(tail, endIndex + 10))
        var directorySize = UInt64(try Bytes.uint32(tail, endIndex + 12))
        var directoryOffset = UInt64(try Bytes.uint32(tail, endIndex + 16))
        var directoryEnd = endOffset

        // ZIP64: the real numbers live in a second record found through a locator.
        if endOffset >= 20, let locator = try? file.bytes(at: endOffset - 20, count: 20),
           try Bytes.uint32(locator, 0) == Signature.zip64Locator {
            let recordOffset = try Bytes.int64(Bytes.uint64(locator, 8))
            let record = try file.bytes(at: recordOffset, count: 56)
            guard try Bytes.uint32(record, 0) == Signature.zip64EndOfDirectory else {
                throw ArchiveError.corrupt("invalid ZIP64 directory")
            }
            entryCount = try Bytes.uint64(record, 32)
            directorySize = try Bytes.uint64(record, 40)
            directoryOffset = try Bytes.uint64(record, 48)
            directoryEnd = recordOffset
        }

        guard entryCount <= UInt64(ArchiveLimits.maxEntries) else { throw ArchiveError.limit("number of entries") }
        let size = try Bytes.int64(directorySize)
        var offset = try Bytes.int64(directoryOffset)
        guard size <= directoryEnd else { throw ArchiveError.corrupt("invalid ZIP directory") }
        // A stub in front of the archive shifts everything by the same amount.
        let shift = directoryEnd - size - offset
        if shift > 0 {
            offsetShift = shift
            offset += shift
        }
        guard offset >= 0, offset <= file.size - size else { throw ArchiveError.corrupt("invalid ZIP directory") }

        let reader = BufferedReader(try FileRangeSource(file: file, offset: offset, length: size))
        entries.reserveCapacity(Int(entryCount))
        records.reserveCapacity(Int(entryCount))
        var index: UInt64 = 0
        while index < entryCount {
            try readCentralHeader(reader)
            index += 1
        }
    }

    private func readCentralHeader(_ reader: BufferedReader) throws {
        guard try reader.readUInt32() == Signature.centralHeader else { throw ArchiveError.corrupt("invalid ZIP directory entry") }
        let versionMadeBy = try reader.readUInt16()
        _ = try reader.readUInt16()                    // version needed
        let flags = try reader.readUInt16()
        let method = try reader.readUInt16()
        let dosTime = try reader.readUInt16()
        let dosDate = try reader.readUInt16()
        let crc = try reader.readUInt32()
        var compressedSize = UInt64(try reader.readUInt32())
        var uncompressedSize = UInt64(try reader.readUInt32())
        let nameLength = Int(try reader.readUInt16())
        let extraLength = Int(try reader.readUInt16())
        let commentLength = Int(try reader.readUInt16())
        _ = try reader.readUInt16()                    // disk number
        _ = try reader.readUInt16()                    // internal attributes
        let externalAttributes = try reader.readUInt32()
        var localOffset = UInt64(try reader.readUInt32())
        guard nameLength <= ArchiveLimits.maxPathBytes else { throw ArchiveError.limit("path length") }
        let nameBytes = try reader.readBytes(nameLength)
        let extra = try reader.readBytes(extraLength)
        try reader.skip(Int64(commentLength))

        var name = Bytes.text(nameBytes)
        var modified = ArchiveTime.dos(date: dosDate, time: dosTime)
        var aesStrength: UInt8 = 0
        var aesVersion: UInt8 = 0
        var aesMethod: UInt16 = 0

        var fields = ByteParser(extra)
        while fields.remaining >= 4 {
            let identifier = try fields.uint16()
            let length = Int(try fields.uint16())
            guard length <= fields.remaining else { break }
            var field = ByteParser(try fields.take(length))
            switch identifier {
            case ExtraField.zip64:
                // Only the fields whose 32-bit value is saturated are present, in this order.
                if uncompressedSize == 0xFFFF_FFFF, field.remaining >= 8 { uncompressedSize = try field.uint64() }
                if compressedSize == 0xFFFF_FFFF, field.remaining >= 8 { compressedSize = try field.uint64() }
                if localOffset == 0xFFFF_FFFF, field.remaining >= 8 { localOffset = try field.uint64() }
            case ExtraField.aes:
                if field.remaining >= 7 {
                    aesVersion = UInt8(truncatingIfNeeded: try field.uint16())
                    try field.skip(2)                  // vendor "AE"
                    aesStrength = try field.byte()
                    aesMethod = try field.uint16()
                }
            case ExtraField.unicodePath:
                if field.remaining > 5, try field.byte() == 1 {
                    try field.skip(4)                  // CRC of the legacy name
                    let unicode = try field.take(field.remaining)
                    if let decoded = String(bytes: unicode, encoding: .utf8), !decoded.isEmpty { name = decoded }
                }
            case ExtraField.extendedTimestamp:
                if field.remaining >= 5, (try field.byte() & 1) != 0 {
                    modified = TimeInterval(Int32(bitPattern: try field.uint32()))
                }
            default:
                break
            }
        }

        // Some Windows tools write backslashes; ZIP itself only knows "/".
        if !name.contains("/") && name.contains("\\") { name = name.replacingOccurrences(of: "\\", with: "/") }
        var isDirectory = name.hasSuffix("/") || (externalAttributes & 0x10) != 0
        while name.hasSuffix("/") { name.removeLast() }

        var permissions: UInt16 = 0
        var isLink = false
        if (versionMadeBy >> 8) == Self.unixHost {
            let mode = UInt16(truncatingIfNeeded: externalAttributes >> 16)
            permissions = mode & 0o777
            isLink = (mode & 0xF000) == 0xA000
            if (mode & 0xF000) == 0x4000 { isDirectory = true }
        }

        let unpackedSize = try Bytes.int64(uncompressedSize)
        entries.append(ArchiveEntry(
            path: name, isDirectory: isDirectory,
            size: isDirectory ? 0 : unpackedSize,
            modified: modified, isEncrypted: (flags & Flag.encrypted) != 0,
            isSymbolicLink: isLink, permissions: permissions))
        records.append(Record(
            localHeaderOffset: try Bytes.int64(localOffset), compressedSize: try Bytes.int64(compressedSize),
            uncompressedSize: unpackedSize, crc: crc, method: method, flags: flags,
            dosTime: dosTime, aesStrength: aesStrength, aesVersion: aesVersion, aesMethod: aesMethod))
    }

    // MARK: - Extraction

    func extract(_ wanted: Set<Int>, password: String?, consumer: ArchiveEntryConsumer) throws {
        // File order keeps reads sequential on spinning or network volumes.
        let order = wanted.filter { $0 >= 0 && $0 < records.count }
            .sorted { records[$0].localHeaderOffset < records[$1].localHeaderOffset }
        for index in order {
            if consumer.isCancelled { throw ArchiveError.cancelled }
            let entry = entries[index]
            guard try consumer.begin(entryIndex: index, entry: entry) else { continue }
            if !entry.isDirectory {
                do {
                    try extractContent(of: records[index], password: password, consumer: consumer)
                } catch let error as ArchiveError {
                    throw error.asPasswordFailure(ifEncrypted: entry.isEncrypted)
                }
            }
            try consumer.end(entryIndex: index, entry: entry)
        }
    }

    private func extractContent(of record: Record, password: String?, consumer: ArchiveEntryConsumer) throws {
        let headerOffset = try Bytes.sum(record.localHeaderOffset, offsetShift)
        let header = try file.bytes(at: headerOffset, count: Self.localHeaderSize)
        guard try Bytes.uint32(header, 0) == Signature.localHeader else { throw ArchiveError.corrupt("invalid ZIP entry header") }
        let nameLength = Int64(try Bytes.uint16(header, 26))
        let extraLength = Int64(try Bytes.uint16(header, 28))
        let dataOffset = try Bytes.sum(headerOffset, Int64(Self.localHeaderSize) + nameLength + extraLength)

        var source: ByteSource = try FileRangeSource(file: file, offset: dataOffset, length: record.compressedSize)
        var method = record.method
        var expectedCRC: UInt32? = record.crc
        var authenticated: WinZipAESSource?

        if (record.flags & Flag.encrypted) != 0 {
            guard (record.flags & Flag.strongEncryption) == 0 else { throw ArchiveError.unsupported("PKWARE strong encryption") }
            guard let password, !password.isEmpty else { throw ArchiveError.passwordRequired }
            let secret = Array(password.utf8)
            if method == Method.aes {
                let aes = try WinZipAESSource(source, totalSize: record.compressedSize, strength: record.aesStrength, password: secret)
                authenticated = aes
                source = aes
                method = record.aesMethod
                if record.aesVersion == 2 { expectedCRC = nil }
            } else {
                // The header's last byte repeats part of the CRC (or of the time when sizes trail the data).
                let usesTime = (record.flags & Flag.dataDescriptor) != 0
                let check = usesTime ? UInt8(truncatingIfNeeded: record.dosTime >> 8) : UInt8(truncatingIfNeeded: record.crc >> 24)
                source = try ZipCryptoSource(source, password: secret, checkByte: check)
            }
        }

        let size = record.uncompressedSize
        switch method {
        case Method.stored:
            break
        case Method.deflate:
            source = InflateSource(source)
        case Method.lzma:
            // 2 bytes encoder version, 2 bytes property size, then the properties themselves.
            let prefix = try source.readBytes(4)
            let properties = try source.readBytes(Int(try Bytes.uint16(prefix, 2)))
            source = try LZMASource(source, properties: properties, unpackedSize: UInt64(size))
        case Method.deflate64: throw ArchiveError.unsupported("Deflate64 compression")
        case Method.bzip2: throw ArchiveError.unsupported("BZip2 compression in ZIP")
        case Method.zstandard: throw ArchiveError.unsupported("Zstandard compression in ZIP")
        case Method.xz: throw ArchiveError.unsupported("XZ compression in ZIP")
        case Method.ppmd: throw ArchiveError.unsupported("PPMd compression in ZIP")
        default: throw ArchiveError.unsupported("ZIP compression method \(method)")
        }

        try ByteSourceTools.pump(source, size: size, expectedCRC: expectedCRC, to: consumer)
        try authenticated?.verifyAuthenticationCode()
    }
}

// MARK: - Legacy ZIP encryption

/// The original PKWARE stream cipher ("ZipCrypto"). Weak by today's standards but still
/// what most tools write by default, so it has to be readable.
final class ZipCryptoSource: ByteSource {
    private static let headerLength = 12

    private let upstream: ByteSource
    private var key0: UInt32 = 0x1234_5678
    private var key1: UInt32 = 0x2345_6789
    private var key2: UInt32 = 0x3456_7890

    init(_ upstream: ByteSource, password: [UInt8], checkByte: UInt8) throws {
        self.upstream = upstream
        for byte in password { updateKeys(byte) }
        var header = try upstream.readBytes(Self.headerLength)
        header.withUnsafeMutableBufferPointer { decrypt($0.baseAddress!, count: Self.headerLength) }
        guard header[Self.headerLength - 1] == checkByte else { throw ArchiveError.wrongPassword }
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let got = try upstream.read(into: buffer, count: count)
        if got > 0 { decrypt(buffer, count: got) }
        return got
    }

    private func updateKeys(_ plain: UInt8) {
        let table = Checksum.table
        key0 = table[Int((key0 ^ UInt32(plain)) & 0xFF)] ^ (key0 >> 8)
        key1 = (key1 &+ (key0 & 0xFF)) &* 134_775_813 &+ 1
        key2 = table[Int((key2 ^ (key1 >> 24)) & 0xFF)] ^ (key2 >> 8)
    }

    private func decrypt(_ bytes: UnsafeMutablePointer<UInt8>, count: Int) {
        var k0 = key0
        var k1 = key1
        var k2 = key2
        Checksum.table.withUnsafeBufferPointer { table in
            for index in 0..<count {
                let mixed = (k2 | 2) & 0xFFFF
                let plain = bytes[index] ^ UInt8(truncatingIfNeeded: (mixed &* (mixed ^ 1)) >> 8)
                bytes[index] = plain
                k0 = table[Int((k0 ^ UInt32(plain)) & 0xFF)] ^ (k0 >> 8)
                k1 = (k1 &+ (k0 & 0xFF)) &* 134_775_813 &+ 1
                k2 = table[Int((k2 ^ (k1 >> 24)) & 0xFF)] ^ (k2 >> 8)
            }
        }
        key0 = k0
        key1 = k1
        key2 = k2
    }
}

// MARK: - WinZip AES

/// WinZip AES (AE-1 / AE-2): PBKDF2-HMAC-SHA1 key derivation, AES-CTR content and an
/// HMAC-SHA1 authentication code. Layout: salt, 2-byte password check, data, 10-byte code.
final class WinZipAESSource: ByteSource {
    private static let authenticationCodeLength = 10
    private static let verifierLength = 2
    private static let keyDerivationRounds: UInt32 = 1_000

    private let upstream: ByteSource
    private let cipher: AESLittleEndianCounter
    private let authenticator: HMACSHA1
    private var remainingCipherText: Int64

    init(_ upstream: ByteSource, totalSize: Int64, strength: UInt8, password: [UInt8]) throws {
        let keyLength: Int
        switch strength {
        case 1: keyLength = 16
        case 2: keyLength = 24
        case 3: keyLength = 32
        default: throw ArchiveError.unsupported("This AES key size")
        }
        let saltLength = keyLength / 2
        let overhead = Int64(saltLength + Self.verifierLength + Self.authenticationCodeLength)
        guard totalSize >= overhead else { throw ArchiveError.corrupt("encrypted entry is too short") }
        let salt = try upstream.readBytes(saltLength)
        let verifier = try upstream.readBytes(Self.verifierLength)
        let derived = try KeyDerivation.pbkdf2(password: password, salt: salt, rounds: Self.keyDerivationRounds,
                                               function: .hmacSHA1, keyLength: 2 * keyLength + Self.verifierLength)
        guard KeyDerivation.constantTimeEquals(Array(derived[(2 * keyLength)...]), verifier) else {
            throw ArchiveError.wrongPassword
        }
        self.cipher = try AESLittleEndianCounter(key: Array(derived[0..<keyLength]))
        self.authenticator = HMACSHA1(key: Array(derived[keyLength..<(2 * keyLength)]))
        self.remainingCipherText = totalSize - overhead
        self.upstream = upstream
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let want = Int(min(Int64(count), remainingCipherText))
        guard want > 0 else { return 0 }
        let got = try upstream.read(into: buffer, count: want)
        guard got > 0 else { throw ArchiveError.corrupt("unexpected end of data") }
        // Authenticate the cipher text, then decrypt in place.
        authenticator.update(UnsafePointer(buffer), count: got)
        try cipher.apply(to: buffer, count: got)
        remainingCipherText -= Int64(got)
        return got
    }

    /// Call after the content was read: compares the stored HMAC with the computed one.
    func verifyAuthenticationCode() throws {
        if remainingCipherText > 0 {
            let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: ByteSourceTools.chunkSize)
            defer { scratch.deallocate() }
            while remainingCipherText > 0 {
                _ = try read(into: scratch, count: ByteSourceTools.chunkSize)
            }
        }
        let stored = try upstream.readBytes(Self.authenticationCodeLength)
        let computed = Array(authenticator.finish().prefix(Self.authenticationCodeLength))
        guard KeyDerivation.constantTimeEquals(stored, computed) else {
            throw ArchiveError.corrupt("authentication failed")
        }
    }
}
