import Foundation

/// RAR reader.
///
/// - RAR 5 (the format WinRAR has written by default since 2017): full support — listing,
///   decompression, solid archives, filters, AES-256 for content and for file names.
/// - RAR 4 and older: listing, and extraction of entries stored without compression. Their
///   compression scheme (and its PPMd / VM filter variants) is a different algorithm that
///   isn't implemented; such entries report a clear "not supported" error.
final class RarArchiveReader: ArchiveReader {
    let kind = ArchiveKind.rar
    private(set) var entries: [ArchiveEntry] = []

    private struct Encryption {
        let log2Rounds: Int
        let salt: [UInt8]
        let iv: [UInt8]
        /// 8 bytes that let a wrong password be rejected before any data is read.
        let check: [UInt8]?
        /// CRCs are stored as keyed MACs so they don't reveal anything about the content.
        let usesKeyedChecksums: Bool
    }

    private struct Record {
        var dataOffset: Int64 = 0
        var packedSize: Int64 = 0
        var unpackedSize: Int64 = 0
        var crc: UInt32?
        /// 0 = stored; anything else needs the decompressor.
        var method = 0
        var isSolid = false
        var dictionarySize: UInt64 = 0
        var encryption: Encryption?
        var linkTarget: String?
        /// Why this entry can't be extracted (older format, split across volumes, …).
        var unsupported: String?
        /// First entry of the solid chain this one belongs to.
        var chainStart = -1
    }

    private struct DerivedKeys {
        let key: [UInt8]
        let hashKey: [UInt8]
        let check: [UInt8]
    }

    private enum HeaderType {
        static let main: UInt64 = 1
        static let file: UInt64 = 2
        static let service: UInt64 = 3
        static let encryption: UInt64 = 4
        static let end: UInt64 = 5
    }

    private enum HeaderFlag {
        static let hasExtraArea: UInt64 = 0x01
        static let hasData: UInt64 = 0x02
        static let splitBefore: UInt64 = 0x08
        static let splitAfter: UInt64 = 0x10
    }

    private enum FileFlag {
        static let directory: UInt64 = 0x01
        static let hasTime: UInt64 = 0x02
        static let hasCRC: UInt64 = 0x04
        static let unknownSize: UInt64 = 0x08
    }

    private enum ExtraRecord {
        static let encryption: UInt64 = 0x01
        static let redirection: UInt64 = 0x05
    }

    private static let signature5: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]
    private static let signature4: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00]
    private static let maxHeaderSize = 2 * 1024 * 1024
    private static let unixHost: UInt64 = 1

    private let file: RandomAccessFile
    private var records: [Record] = []
    /// Unpacked bytes in each solid chain, keyed by the chain's first entry.
    private var chainSizes: [Int: UInt64] = [:]
    private var keyCache: [String: DerivedKeys] = [:]
    private let keyCacheLock = NSLock()

    static func matches(signature bytes: [UInt8]) -> Bool {
        bytes.count >= signature4.count && Array(bytes[0..<signature4.count]) == signature4
            || bytes.count >= signature5.count && Array(bytes[0..<signature5.count]) == signature5
    }

    init(file: RandomAccessFile, password: String?) throws {
        self.file = file
        let start = try file.bytes(at: 0, count: Int(min(file.size, 8)))
        if start == Self.signature5 {
            try readRAR5(password: password)
        } else if start.count >= Self.signature4.count, Array(start[0..<Self.signature4.count]) == Self.signature4 {
            try readRAR4()
        } else {
            throw ArchiveError.notAnArchive
        }
        linkSolidChains()
    }

    // MARK: - RAR 5 headers

    /// Variable-length integer: 7 bits per byte, least significant group first.
    private static func vint(_ parser: inout ByteParser) throws -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<10 {
            let byte = try parser.byte()
            value |= UInt64(byte & 0x7F) << UInt64(7 * index)
            if (byte & 0x80) == 0 { return value }
        }
        throw ArchiveError.corrupt("invalid RAR header number")
    }

    private static func size(_ parser: inout ByteParser) throws -> Int64 {
        try Bytes.int64(vint(&parser))
    }

    private func readRAR5(password: String?) throws {
        var position = Int64(Self.signature5.count)
        var headerKey: [UInt8]?

        while position < file.size {
            let raw: [UInt8]
            let consumed: Int64
            if let key = headerKey {
                // Encrypted headers: a 16-byte IV, then the header padded to whole AES blocks.
                let block = AESCBCDecryptor.blockSize
                guard file.size - position >= Int64(2 * block) else { break }
                let iv = try file.bytes(at: position, count: block)
                let decryptor = try AESCBCDecryptor(key: key, iv: iv)
                var plain = try decryptor.decrypt(try file.bytes(at: position + Int64(block), count: block))
                var probe = ByteParser(plain)
                _ = try probe.uint32()
                let headerSize = try Self.vint(&probe)
                guard headerSize <= UInt64(Self.maxHeaderSize) else { throw ArchiveError.wrongPassword }
                let total = probe.position + Int(headerSize)
                let padded = (total + block - 1) / block * block
                if padded > block {
                    plain += try decryptor.decrypt(try file.bytes(at: position + Int64(2 * block), count: padded - block))
                }
                raw = Array(plain[0..<total])
                consumed = Int64(block + padded)
            } else {
                let available = Int(min(Int64(7), file.size - position))
                guard available == 7 else { break }
                var probe = ByteParser(try file.bytes(at: position, count: available))
                _ = try probe.uint32()
                let headerSize = try Self.vint(&probe)
                guard headerSize <= UInt64(Self.maxHeaderSize) else { throw ArchiveError.limit("header size") }
                let total = probe.position + Int(headerSize)
                raw = try file.bytes(at: position, count: total)
                consumed = Int64(total)
            }
            guard raw.count >= 7 else { throw ArchiveError.corrupt("invalid RAR header") }
            let storedCRC = try Bytes.uint32(raw, 0)
            guard Checksum.crc32(of: Array(raw[4...])) == storedCRC else {
                throw headerKey != nil ? ArchiveError.wrongPassword : ArchiveError.corrupt("RAR header checksum mismatch")
            }

            var parser = ByteParser(raw, position: 4)
            _ = try Self.vint(&parser)                                      // header size, already used
            let type = try Self.vint(&parser)
            let flags = try Self.vint(&parser)
            var extraSize = 0
            if (flags & HeaderFlag.hasExtraArea) != 0 { extraSize = Int(try Self.size(&parser)) }
            var dataSize: Int64 = 0
            if (flags & HeaderFlag.hasData) != 0 { dataSize = try Self.size(&parser) }
            let dataOffset = try Bytes.sum(position, consumed)
            position = try Bytes.sum(dataOffset, dataSize)

            if type == HeaderType.encryption {
                headerKey = try readEncryptionHeader(&parser, password: password)
            } else if type == HeaderType.file {
                guard extraSize <= raw.count else { throw ArchiveError.corrupt("invalid RAR header") }
                let extra = Array(raw[(raw.count - extraSize)...])
                try readFileHeader(&parser, flags: flags, extra: extra, dataOffset: dataOffset, dataSize: dataSize)
            } else if type == HeaderType.end {
                break
            }
            // Main and service headers (comments, recovery data, quick-open index) carry nothing needed here.
        }
    }

    /// Archive-wide encryption header: every header after it is encrypted.
    private func readEncryptionHeader(_ parser: inout ByteParser, password: String?) throws -> [UInt8] {
        let version = try Self.vint(&parser)
        let flags = try Self.vint(&parser)
        let log2Rounds = Int(try parser.byte())
        let salt = try parser.take(16)
        guard version == 0 else { throw ArchiveError.unsupported("This RAR encryption version") }
        guard let password, !password.isEmpty else { throw ArchiveError.passwordRequired }
        let keys = try deriveKeys(password: password, salt: salt, log2Rounds: log2Rounds)
        if (flags & 1) != 0 {
            let check = try parser.take(8)
            guard KeyDerivation.constantTimeEquals(check, keys.check) else { throw ArchiveError.wrongPassword }
        }
        return keys.key
    }

    private func readFileHeader(_ parser: inout ByteParser, flags: UInt64, extra: [UInt8],
                                dataOffset: Int64, dataSize: Int64) throws {
        let fileFlags = try Self.vint(&parser)
        let unpackedSize = try Self.size(&parser)
        let attributes = try Self.vint(&parser)
        var modified: TimeInterval = 0
        if (fileFlags & FileFlag.hasTime) != 0 { modified = TimeInterval(try parser.uint32()) }
        var crc: UInt32?
        if (fileFlags & FileFlag.hasCRC) != 0 { crc = try parser.uint32() }
        let compression = try Self.vint(&parser)
        let host = try Self.vint(&parser)
        let nameLength = Int(try Self.size(&parser))
        guard nameLength <= ArchiveLimits.maxPathBytes else { throw ArchiveError.limit("path length") }
        let name = Bytes.text(try parser.take(nameLength))
        let isDirectory = (fileFlags & FileFlag.directory) != 0

        var record = Record()
        record.dataOffset = dataOffset
        record.packedSize = dataSize
        record.unpackedSize = unpackedSize
        record.crc = crc
        record.method = Int((compression >> 7) & 7)
        record.isSolid = (compression & 0x40) != 0
        record.dictionarySize = UInt64(0x2_0000) << ((compression >> 10) & 0x0F)
        if (compression & 0x3F) != 0 && record.method != 0 {
            record.unsupported = "This RAR compression version"
        }
        if (flags & (HeaderFlag.splitBefore | HeaderFlag.splitAfter)) != 0 {
            record.unsupported = "Multi-volume RAR archives"
        }
        if (fileFlags & FileFlag.unknownSize) != 0 && !isDirectory {
            record.unsupported = "RAR entries without a stored size"
        }

        var isLink = false
        var fields = ByteParser(extra)
        while fields.remaining > 0 {
            let size = Int(try Self.size(&fields))
            guard size > 0, size <= fields.remaining else { break }
            let end = fields.position + size
            let type = try Self.vint(&fields)
            if type == ExtraRecord.encryption {
                let version = try Self.vint(&fields)
                let encryptionFlags = try Self.vint(&fields)
                let log2Rounds = Int(try fields.byte())
                let salt = try fields.take(16)
                let iv = try fields.take(16)
                var check: [UInt8]?
                if (encryptionFlags & 1) != 0 {
                    let stored = try fields.take(12)                         // 8 check bytes + 4 bytes of their own checksum
                    check = Array(stored.prefix(8))
                }
                if version != 0 { record.unsupported = "This RAR encryption version" }
                record.encryption = Encryption(log2Rounds: log2Rounds, salt: salt, iv: iv, check: check,
                                               usesKeyedChecksums: (encryptionFlags & 2) != 0)
            } else if type == ExtraRecord.redirection {
                let kind = try Self.vint(&fields)
                _ = try Self.vint(&fields)                                  // flags
                let length = Int(try Self.size(&fields))
                guard length <= ArchiveLimits.maxPathBytes else { throw ArchiveError.limit("path length") }
                let target = Bytes.text(try fields.take(length))
                if kind >= 1 && kind <= 3 {
                    isLink = true                                           // symbolic link or junction
                    record.linkTarget = target
                } else {
                    record.unsupported = "RAR hard links and file references"
                }
            }
            try fields.seek(end)
        }

        var permissions: UInt16 = 0
        if host == Self.unixHost { permissions = UInt16(truncatingIfNeeded: attributes) & 0o777 }
        try append(ArchiveEntry(path: name, isDirectory: isDirectory, size: isDirectory || isLink ? 0 : unpackedSize,
                                modified: modified, isEncrypted: record.encryption != nil,
                                isSymbolicLink: isLink, permissions: permissions), record)
    }

    private func append(_ entry: ArchiveEntry, _ record: Record) throws {
        guard entries.count < ArchiveLimits.maxEntries else { throw ArchiveError.limit("number of entries") }
        entries.append(entry)
        records.append(record)
    }

    /// Marks which entries share a dictionary. A solid entry continues the chain of the
    /// previous compressed entry; anything else starts a new one.
    private func linkSolidChains() {
        var previous = -1
        for index in 0..<records.count {
            let record = records[index]
            guard !entries[index].isDirectory, !entries[index].isSymbolicLink, record.method != 0,
                  record.unsupported == nil else { continue }
            let start = (record.isSolid && previous >= 0) ? records[previous].chainStart : index
            records[index].chainStart = start
            let (sum, overflow) = (chainSizes[start] ?? 0).addingReportingOverflow(UInt64(max(record.unpackedSize, 0)))
            chainSizes[start] = overflow ? UInt64.max : sum
            previous = index
        }
    }

    // MARK: - RAR 4 headers

    private enum LegacyType {
        static let main: UInt8 = 0x73
        static let file: UInt8 = 0x74
        static let end: UInt8 = 0x7B
    }

    private enum LegacyFlag {
        static let encryptedHeaders: UInt16 = 0x0080       // main header
        static let splitBefore: UInt16 = 0x0001
        static let splitAfter: UInt16 = 0x0002
        static let encrypted: UInt16 = 0x0004
        static let directoryMask: UInt16 = 0x00E0
        static let largeSizes: UInt16 = 0x0100
        static let unicodeName: UInt16 = 0x0200
        static let hasAddedSize: UInt16 = 0x8000
    }

    private static let legacyStoredMethod: UInt8 = 0x30
    private static let legacyHeaderBase = 7
    private static let legacyFileFields = 25

    private func readRAR4() throws {
        var position = Int64(Self.signature4.count)
        while position + Int64(Self.legacyHeaderBase) <= file.size {
            let base = try file.bytes(at: position, count: Self.legacyHeaderBase)
            let type = base[2]
            let flags = try Bytes.uint16(base, 3)
            let headerSize = Int(try Bytes.uint16(base, 5))
            guard headerSize >= Self.legacyHeaderBase else { throw ArchiveError.corrupt("invalid RAR header") }
            let header = try file.bytes(at: position, count: headerSize)
            var next = try Bytes.sum(position, Int64(headerSize))

            if type == LegacyType.main {
                if (flags & LegacyFlag.encryptedHeaders) != 0 {
                    throw ArchiveError.unsupported("Encrypted file names in RAR 4 archives")
                }
            } else if type == LegacyType.file {
                guard headerSize >= Self.legacyHeaderBase + Self.legacyFileFields else { throw ArchiveError.corrupt("invalid RAR header") }
                var parser = ByteParser(header, position: Self.legacyHeaderBase)
                var packedSize = UInt64(try parser.uint32())
                var unpackedSize = UInt64(try parser.uint32())
                let host = try parser.byte()
                let crc = try parser.uint32()
                let dosTime = try parser.uint16()
                let dosDate = try parser.uint16()
                _ = try parser.byte()                                       // version needed to extract
                let method = try parser.byte()
                let nameLength = Int(try parser.uint16())
                let attributes = try parser.uint32()
                if (flags & LegacyFlag.largeSizes) != 0 {
                    let packedHigh = try parser.uint32()
                    let unpackedHigh = try parser.uint32()
                    packedSize |= UInt64(packedHigh) << 32
                    unpackedSize |= UInt64(unpackedHigh) << 32
                }
                let nameField = try parser.take(nameLength)
                let name = (flags & LegacyFlag.unicodeName) != 0 ? Self.decodeLegacyName(nameField) : Bytes.text(nameField)
                let isDirectory = (flags & LegacyFlag.directoryMask) == LegacyFlag.directoryMask

                var record = Record()
                record.dataOffset = next
                record.packedSize = try Bytes.int64(packedSize)
                record.unpackedSize = try Bytes.int64(unpackedSize)
                record.crc = crc
                record.method = 0
                if method != Self.legacyStoredMethod && !isDirectory {
                    record.unsupported = "Compressed entries in RAR 4 archives"
                } else if (flags & LegacyFlag.encrypted) != 0 {
                    record.unsupported = "Encrypted RAR 4 archives"
                } else if (flags & (LegacyFlag.splitBefore | LegacyFlag.splitAfter)) != 0 {
                    record.unsupported = "Multi-volume RAR archives"
                }
                let isUnix = host == 3
                let mode = UInt16(truncatingIfNeeded: attributes)
                let isLink = isUnix && (mode & 0xF000) == 0xA000
                if isLink { record.unsupported = "Symbolic links in RAR 4 archives" }
                try append(ArchiveEntry(
                    path: name.replacingOccurrences(of: "\\", with: "/"), isDirectory: isDirectory,
                    size: isDirectory ? 0 : record.unpackedSize, modified: ArchiveTime.dos(date: dosDate, time: dosTime),
                    isEncrypted: (flags & LegacyFlag.encrypted) != 0, isSymbolicLink: false,
                    permissions: isUnix ? mode & 0o777 : 0), record)
                next = try Bytes.sum(next, record.packedSize)
            } else if type == LegacyType.end {
                break
            } else if (flags & LegacyFlag.hasAddedSize) != 0, headerSize >= Self.legacyHeaderBase + 4 {
                let addedSize = try Bytes.uint32(header, Self.legacyHeaderBase)
                next = try Bytes.sum(next, Int64(addedSize))
            }
            guard next > position else { throw ArchiveError.corrupt("invalid RAR header") }
            position = next
        }
    }

    /// RAR 4 stores Unicode names as the legacy name, a zero byte, then a compact encoding
    /// in which 2-bit opcodes say how each character is formed.
    private static func decodeLegacyName(_ field: [UInt8]) -> String {
        guard let separator = field.firstIndex(of: 0) else { return Bytes.text(field) }
        let legacy = Array(field[0..<separator])
        let encoded = Array(field[(separator + 1)...])
        guard encoded.count > 1 else { return Bytes.text(legacy) }
        var units: [UInt16] = []
        let highByte = UInt16(encoded[0]) << 8
        var position = 1
        var flags: UInt8 = 0
        var flagBits = 0
        while position < encoded.count && units.count < ArchiveLimits.maxPathBytes {
            if flagBits == 0 {
                flags = encoded[position]
                position += 1
                flagBits = 8
            }
            let opcode = flags >> 6
            flags <<= 2
            flagBits -= 2
            switch opcode {
            case 0:
                guard position < encoded.count else { break }
                units.append(UInt16(encoded[position]))
                position += 1
            case 1:
                guard position < encoded.count else { break }
                units.append(UInt16(encoded[position]) | highByte)
                position += 1
            case 2:
                guard position + 1 < encoded.count else { position = encoded.count; break }
                units.append(UInt16(encoded[position]) | (UInt16(encoded[position + 1]) << 8))
                position += 2
            default:
                guard position < encoded.count else { break }
                var length = Int(encoded[position])
                position += 1
                if (length & 0x80) != 0 {
                    guard position < encoded.count else { break }
                    let correction = encoded[position]
                    position += 1
                    length = (length & 0x7F) + 2
                    while length > 0 && units.count < legacy.count {
                        units.append(UInt16(legacy[units.count] &+ correction) | highByte)
                        length -= 1
                    }
                } else {
                    length += 2
                    while length > 0 && units.count < legacy.count {
                        units.append(UInt16(legacy[units.count]))
                        length -= 1
                    }
                }
            }
        }
        let decoded = String(decoding: units, as: UTF16.self)
        return decoded.isEmpty ? Bytes.text(legacy) : decoded
    }

    // MARK: - Keys

    /// RAR 5 keys: PBKDF2-HMAC-SHA256. The content key uses 2^n rounds; the checksum key and
    /// the password check continue the same chain for 16 and 32 more rounds.
    private func deriveKeys(password: String, salt: [UInt8], log2Rounds: Int) throws -> DerivedKeys {
        guard log2Rounds >= 0, log2Rounds <= ArchiveLimits.maxKeyDerivationLog2 else {
            throw ArchiveError.limit("key derivation cost")
        }
        let cacheKey = "\(log2Rounds):\(salt.map { String($0, radix: 16) }.joined(separator: ".")):\(password)"
        keyCacheLock.lock()
        let cached = keyCache[cacheKey]
        keyCacheLock.unlock()
        if let cached { return cached }

        let secret = Array(password.utf8)
        let rounds = UInt32(1) << UInt32(log2Rounds)
        let key = try KeyDerivation.pbkdf2(password: secret, salt: salt, rounds: rounds, function: .hmacSHA256, keyLength: 32)
        let hashKey = try KeyDerivation.pbkdf2(password: secret, salt: salt, rounds: rounds + 16, function: .hmacSHA256, keyLength: 32)
        let checkSource = try KeyDerivation.pbkdf2(password: secret, salt: salt, rounds: rounds + 32, function: .hmacSHA256, keyLength: 32)
        var check = [UInt8](repeating: 0, count: 8)
        for index in 0..<checkSource.count { check[index % 8] ^= checkSource[index] }
        let keys = DerivedKeys(key: key, hashKey: hashKey, check: check)
        keyCacheLock.lock()
        keyCache[cacheKey] = keys
        keyCacheLock.unlock()
        return keys
    }

    // MARK: - Extraction

    func extract(_ wanted: Set<Int>, password: String?, consumer: ArchiveEntryConsumer) throws {
        var unpacker: Rar5Unpacker?
        var unpackerChain = -1
        /// Next entry the unpacker expects within its chain.
        var unpackerNext = -1

        for index in wanted.filter({ $0 >= 0 && $0 < records.count }).sorted() {
            if consumer.isCancelled { throw ArchiveError.cancelled }
            let entry = entries[index]
            let record = records[index]
            if let reason = record.unsupported, !entry.isDirectory { throw ArchiveError.unsupported(reason) }
            guard try consumer.begin(entryIndex: index, entry: entry) else { continue }

            if entry.isSymbolicLink {
                let target = Array((record.linkTarget ?? "").utf8)
                try target.withUnsafeBufferPointer { buffer in
                    if let base = buffer.baseAddress, buffer.count > 0 { try consumer.write(base, count: buffer.count) }
                }
            } else if !entry.isDirectory {
                do {
                    if record.method == 0 {
                        try extractStored(record, password: password, consumer: consumer)
                    } else {
                        // A solid chain is one stream: decode every earlier member first.
                        if unpackerChain != record.chainStart || unpackerNext > index || unpacker == nil {
                            let capacity = min(maxDictionary(inChain: record.chainStart), chainSizes[record.chainStart] ?? 0)
                            unpacker = try Rar5Unpacker(capacity: max(capacity, 1))
                            unpackerChain = record.chainStart
                            unpackerNext = record.chainStart
                        }
                        guard let active = unpacker else { throw ArchiveError.corrupt("RAR decoder unavailable") }
                        var member = unpackerNext
                        while member <= index {
                            if records[member].chainStart == record.chainStart {
                                if consumer.isCancelled { throw ArchiveError.cancelled }
                                try extractCompressed(records[member], with: active, password: password,
                                                      consumer: member == index ? consumer : nil)
                            }
                            member += 1
                        }
                        unpackerNext = index + 1
                    }
                } catch let error as ArchiveError {
                    unpacker = nil                                           // its state is no longer trustworthy
                    throw error.asPasswordFailure(ifEncrypted: record.encryption != nil)
                }
            }
            try consumer.end(entryIndex: index, entry: entry)
        }
    }

    private func maxDictionary(inChain start: Int) -> UInt64 {
        var result: UInt64 = 0
        var index = max(start, 0)
        while index < records.count {
            if records[index].chainStart == start { result = max(result, records[index].dictionarySize) }
            index += 1
        }
        return result
    }

    /// The packed bytes of an entry, decrypted when needed, plus the key for keyed checksums.
    private func packedSource(_ record: Record, password: String?) throws -> (source: ByteSource, hashKey: [UInt8]?) {
        guard let encryption = record.encryption else {
            return (try FileRangeSource(file: file, offset: record.dataOffset, length: record.packedSize), nil)
        }
        guard let password, !password.isEmpty else { throw ArchiveError.passwordRequired }
        let keys = try deriveKeys(password: password, salt: encryption.salt, log2Rounds: encryption.log2Rounds)
        if let check = encryption.check, !KeyDerivation.constantTimeEquals(check, keys.check) {
            throw ArchiveError.wrongPassword
        }
        let block = Int64(AESCBCDecryptor.blockSize)
        let raw = try FileRangeSource(file: file, offset: record.dataOffset, length: record.packedSize / block * block)
        let source = try AESCBCSource(raw, key: keys.key, iv: encryption.iv)
        return (source, encryption.usesKeyedChecksums ? keys.hashKey : nil)
    }

    private func verify(_ crc: UInt32, against record: Record, hashKey: [UInt8]?) throws {
        guard let expected = record.crc else { return }
        var actual = crc
        if let hashKey {
            // Keyed variant: HMAC-SHA256 of the CRC, folded to 32 bits.
            let message: [UInt8] = [UInt8(truncatingIfNeeded: crc), UInt8(truncatingIfNeeded: crc >> 8),
                                    UInt8(truncatingIfNeeded: crc >> 16), UInt8(truncatingIfNeeded: crc >> 24)]
            let digest = KeyDerivation.hmacSHA256(key: hashKey, message: message)
            actual = 0
            for index in 0..<digest.count { actual ^= UInt32(digest[index]) << UInt32((index & 3) * 8) }
        }
        guard actual == expected else { throw ArchiveError.corrupt("checksum mismatch") }
    }

    private func extractStored(_ record: Record, password: String?, consumer: ArchiveEntryConsumer) throws {
        let packed = try packedSource(record, password: password)
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: ByteSourceTools.chunkSize)
        defer { buffer.deallocate() }
        var left = record.unpackedSize
        var crc: UInt32 = 0
        while left > 0 {
            if consumer.isCancelled { throw ArchiveError.cancelled }
            let got = try packed.source.read(into: buffer, count: Int(min(Int64(ByteSourceTools.chunkSize), left)))
            guard got > 0 else { throw ArchiveError.corrupt("unexpected end of data") }
            crc = Checksum.crc32(crc, buffer, got)
            try consumer.write(buffer, count: got)
            left -= Int64(got)
        }
        try verify(crc, against: record, hashKey: packed.hashKey)
    }

    /// Runs one chain member through the decompressor. With no consumer the output is
    /// decoded only to advance the shared dictionary.
    private func extractCompressed(_ record: Record, with unpacker: Rar5Unpacker, password: String?,
                                   consumer: ArchiveEntryConsumer?) throws {
        guard record.packedSize > 0 else {
            // Empty files have no compressed stream at all.
            guard record.unpackedSize == 0 else { throw ArchiveError.corrupt("compressed data is missing") }
            return
        }
        let packed = try packedSource(record, password: password)
        var left = record.unpackedSize
        var crc: UInt32 = 0
        try unpacker.unpack(packed.source, unpackedSize: UInt64(max(record.unpackedSize, 0)), isSolid: record.isSolid) { bytes, count in
            let take = Int(min(Int64(count), left))
            guard take > 0 else { return }
            left -= Int64(take)
            guard let consumer else { return }
            if consumer.isCancelled { throw ArchiveError.cancelled }
            crc = Checksum.crc32(crc, bytes, take)
            try consumer.write(bytes, count: take)
        }
        guard left == 0 else { throw ArchiveError.corrupt("compressed data ended early") }
        if consumer != nil { try verify(crc, against: record, hashKey: packed.hashKey) }
    }
}
