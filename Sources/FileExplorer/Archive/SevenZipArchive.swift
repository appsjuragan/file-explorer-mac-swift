import Foundation

/// 7z reader. Supports the coders 7-Zip writes by default — LZMA, LZMA2, Copy, Deflate, the
/// BCJ / BCJ2 / ARM / ARM64 / Delta filters — plus AES-256 encryption of both content and
/// file names. Solid blocks are decoded as one stream and never buffered whole.
final class SevenZipArchiveReader: ArchiveReader {
    let kind = ArchiveKind.sevenZip
    private(set) var entries: [ArchiveEntry] = []

    // MARK: Model

    private struct Coder {
        let method: UInt64
        let inputCount: Int
        let outputCount: Int
        let properties: [UInt8]
        /// Index of this coder's first stream among all inputs / outputs of the folder.
        let firstInput: Int
        let firstOutput: Int
    }

    /// One compressed block ("folder" in 7z terms): a small graph of coders.
    private struct Folder {
        var coders: [Coder] = []
        /// `input` is fed by `output` of another coder.
        var bindPairs: [(input: Int, output: Int)] = []
        /// Coder inputs read straight from the archive file, in pack-stream order.
        var packedInputs: [Int] = []
        var unpackSizes: [UInt64] = []
        var crc: UInt32?
        var totalInputs = 0
        var totalOutputs = 0
        /// Files stored back to back in this block.
        var substreamSizes: [UInt64] = []
        var substreamCRCs: [UInt32?] = []
        var substreamCount = 1

        var isEncrypted: Bool { coders.contains { $0.method == Method.aes } }

        /// The one output no other coder consumes: the block's uncompressed data.
        func mainOutput() throws -> Int {
            let bound = Set(bindPairs.map { $0.output })
            let free = (0..<totalOutputs).filter { !bound.contains($0) }
            guard free.count == 1, free[0] < unpackSizes.count else { throw ArchiveError.corrupt("invalid 7z coder graph") }
            return free[0]
        }

        func mainUnpackSize() throws -> UInt64 {
            let index = try mainOutput()
            return unpackSizes[index]
        }
    }

    private struct StreamsInfo {
        var packPosition: UInt64 = 0
        var packSizes: [UInt64] = []
        var folders: [Folder] = []
        var hasSubstreamInfo = false
    }

    private struct FileRecord {
        /// Block holding the content, or -1 for folders and empty files.
        let folder: Int
        let size: UInt64
        let crc: UInt32?
    }

    private enum Property {
        static let end: UInt64 = 0x00
        static let header: UInt64 = 0x01
        static let archiveProperties: UInt64 = 0x02
        static let additionalStreams: UInt64 = 0x03
        static let mainStreams: UInt64 = 0x04
        static let filesInfo: UInt64 = 0x05
        static let packInfo: UInt64 = 0x06
        static let unpackInfo: UInt64 = 0x07
        static let substreamsInfo: UInt64 = 0x08
        static let size: UInt64 = 0x09
        static let crc: UInt64 = 0x0A
        static let folder: UInt64 = 0x0B
        static let codersUnpackSize: UInt64 = 0x0C
        static let numUnpackStreams: UInt64 = 0x0D
        static let emptyStream: UInt64 = 0x0E
        static let emptyFile: UInt64 = 0x0F
        static let names: UInt64 = 0x11
        static let modifiedTime: UInt64 = 0x14
        static let attributes: UInt64 = 0x15
        static let encodedHeader: UInt64 = 0x17
    }

    private enum Method {
        static let copy: UInt64 = 0x00
        static let delta: UInt64 = 0x03
        static let x86: UInt64 = 0x04
        static let arm: UInt64 = 0x07
        static let arm64: UInt64 = 0x0A
        static let lzma2: UInt64 = 0x21
        static let lzma: UInt64 = 0x03_0101
        static let bcjX86: UInt64 = 0x0303_0103
        static let bcj2: UInt64 = 0x0303_011B
        static let bcjARM: UInt64 = 0x0303_0501
        static let ppmd: UInt64 = 0x03_0401
        static let deflate: UInt64 = 0x04_0108
        static let deflate64: UInt64 = 0x04_0109
        static let bzip2: UInt64 = 0x04_0202
        static let aes: UInt64 = 0x06F1_0701
    }

    private static let signature: [UInt8] = [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]
    private static let signatureHeaderSize: Int64 = 32
    private static let maxCoders = 32
    private static let directoryAttribute: UInt32 = 0x10
    private static let unixExtensionAttribute: UInt32 = 0x8000

    private let file: RandomAccessFile
    private var streams = StreamsInfo()
    private var records: [FileRecord] = []
    /// Entry indices stored in each block, in stream order.
    private var folderFiles: [[Int]] = []
    /// Derived keys are expensive (2^19 SHA-256 rounds by default); every block of an archive
    /// normally shares one, so it is computed once.
    private var keyCache: [String: [UInt8]] = [:]
    private let keyCacheLock = NSLock()

    static func matches(signature bytes: [UInt8]) -> Bool {
        bytes.count >= signature.count && Array(bytes[0..<signature.count]) == signature
    }

    init(file: RandomAccessFile, password: String?) throws {
        self.file = file
        try readArchive(password: password)
    }

    // MARK: - Header

    private func readArchive(password: String?) throws {
        let start = try file.bytes(at: 0, count: Int(Self.signatureHeaderSize))
        guard Self.matches(signature: start) else { throw ArchiveError.notAnArchive }
        let startHeader = Array(start[12..<32])
        let startCRC = try Bytes.uint32(start, 8)
        guard Checksum.crc32(of: startHeader) == startCRC else { throw ArchiveError.corrupt("invalid 7z start header") }
        let nextOffset = try Bytes.int64(Bytes.uint64(start, 12))
        let nextSize = try Bytes.int64(Bytes.uint64(start, 20))
        let nextCRC = try Bytes.uint32(start, 28)
        guard nextSize > 0 else { return }                                  // empty archive
        guard nextSize <= Int64(ArchiveLimits.maxHeaderBytes) else { throw ArchiveError.limit("header size") }
        guard nextOffset <= file.size - Self.signatureHeaderSize else { throw ArchiveError.corrupt("invalid 7z header position") }

        var header = try file.bytes(at: Self.signatureHeaderSize + nextOffset, count: Int(nextSize))
        guard Checksum.crc32(of: header) == nextCRC else { throw ArchiveError.corrupt("7z header checksum mismatch") }

        var reader = HeaderReader(header)
        var identifier = try reader.number()
        var unwrapped = 0
        // The header is usually stored compressed, and encrypted when file names are protected.
        while identifier == Property.encodedHeader {
            unwrapped += 1
            guard unwrapped <= 4 else { throw ArchiveError.corrupt("invalid 7z header") }
            let packed = try readStreamsInfo(&reader)
            guard let folder = packed.folders.first else { throw ArchiveError.corrupt("invalid 7z header") }
            let size = try folder.mainUnpackSize()
            guard size <= UInt64(ArchiveLimits.maxHeaderBytes) else { throw ArchiveError.limit("header size") }
            do {
                let source = try makeFolderSource(packed, folderIndex: 0, password: password)
                header = try source.readBytes(Int(size))
                if let expected = folder.crc, Checksum.crc32(of: header) != expected {
                    throw ArchiveError.corrupt("7z header checksum mismatch")
                }
            } catch let error as ArchiveError {
                throw error.asPasswordFailure(ifEncrypted: folder.isEncrypted)
            }
            reader = HeaderReader(header)
            identifier = try reader.number()
        }
        guard identifier == Property.header else { throw ArchiveError.corrupt("invalid 7z header") }
        try readHeader(&reader)
    }

    private func readHeader(_ reader: inout HeaderReader) throws {
        var files: [ParsedFile] = []
        while true {
            let identifier = try reader.number()
            if identifier == Property.end { break }
            switch identifier {
            case Property.archiveProperties:
                while true {
                    let type = try reader.number()
                    if type == Property.end { break }
                    let length = try reader.count(limit: reader.remaining)
                    try reader.skip(length)
                }
            case Property.additionalStreams:
                _ = try readStreamsInfo(&reader)
            case Property.mainStreams:
                streams = try readStreamsInfo(&reader)
            case Property.filesInfo:
                files = try readFilesInfo(&reader)
            default:
                throw ArchiveError.corrupt("invalid 7z header")
            }
        }
        try buildEntries(files)
    }

    private func readStreamsInfo(_ reader: inout HeaderReader) throws -> StreamsInfo {
        var info = StreamsInfo()
        while true {
            let identifier = try reader.number()
            if identifier == Property.end { break }
            switch identifier {
            case Property.packInfo:
                info.packPosition = try reader.number()
                let count = try reader.count(limit: reader.remaining)
                while true {
                    let type = try reader.number()
                    if type == Property.end { break }
                    if type == Property.size {
                        info.packSizes = try (0..<count).map { _ in try reader.number() }
                    } else if type == Property.crc {
                        _ = try reader.digests(count)
                    } else {
                        throw ArchiveError.corrupt("invalid 7z pack info")
                    }
                }
            case Property.unpackInfo:
                guard try reader.number() == Property.folder else { throw ArchiveError.corrupt("invalid 7z folder info") }
                let count = try reader.count(limit: reader.remaining)
                guard try reader.byte() == 0 else { throw ArchiveError.unsupported("7z external folder data") }
                var folders: [Folder] = []
                folders.reserveCapacity(count)
                for _ in 0..<count { folders.append(try readFolder(&reader)) }
                guard try reader.number() == Property.codersUnpackSize else { throw ArchiveError.corrupt("invalid 7z folder info") }
                for index in 0..<count {
                    folders[index].unpackSizes = try (0..<folders[index].totalOutputs).map { _ in try reader.number() }
                }
                while true {
                    let type = try reader.number()
                    if type == Property.end { break }
                    guard type == Property.crc else { throw ArchiveError.corrupt("invalid 7z folder info") }
                    let digests = try reader.digests(count)
                    for index in 0..<count { folders[index].crc = digests[index] }
                }
                info.folders = folders
            case Property.substreamsInfo:
                try readSubstreamsInfo(&reader, &info)
            default:
                throw ArchiveError.corrupt("invalid 7z streams info")
            }
        }
        if !info.hasSubstreamInfo {
            // Without the section every block holds exactly one file.
            for index in 0..<info.folders.count {
                info.folders[index].substreamCount = 1
                info.folders[index].substreamSizes = [try info.folders[index].mainUnpackSize()]
                info.folders[index].substreamCRCs = [info.folders[index].crc]
            }
        }
        return info
    }

    private func readFolder(_ reader: inout HeaderReader) throws -> Folder {
        var folder = Folder()
        let coderCount = try reader.count(limit: Self.maxCoders)
        guard coderCount >= 1 else { throw ArchiveError.corrupt("invalid 7z coder count") }
        for _ in 0..<coderCount {
            let flags = try reader.byte()
            guard (flags & 0xC0) == 0 else { throw ArchiveError.unsupported("This 7z coder layout") }
            let identifierSize = Int(flags & 0x0F)
            guard identifierSize <= 8 else { throw ArchiveError.corrupt("invalid 7z coder") }
            var method: UInt64 = 0
            for byte in try reader.take(identifierSize) { method = (method << 8) | UInt64(byte) }
            var inputCount = 1
            var outputCount = 1
            if (flags & 0x10) != 0 {
                inputCount = try reader.count(limit: Self.maxCoders)
                outputCount = try reader.count(limit: Self.maxCoders)
            }
            var properties: [UInt8] = []
            if (flags & 0x20) != 0 {
                let length = try reader.count(limit: reader.remaining)
                properties = try reader.take(length)
            }
            folder.coders.append(Coder(method: method, inputCount: inputCount, outputCount: outputCount, properties: properties,
                                       firstInput: folder.totalInputs, firstOutput: folder.totalOutputs))
            folder.totalInputs += inputCount
            folder.totalOutputs += outputCount
        }
        guard folder.totalOutputs >= 1 else { throw ArchiveError.corrupt("invalid 7z coder graph") }
        for _ in 0..<(folder.totalOutputs - 1) {
            let input = try reader.count(limit: folder.totalInputs)
            let output = try reader.count(limit: folder.totalOutputs)
            folder.bindPairs.append((input: input, output: output))
        }
        let packedCount = folder.totalInputs - folder.bindPairs.count
        guard packedCount >= 1 else { throw ArchiveError.corrupt("invalid 7z coder graph") }
        if packedCount == 1 {
            let bound = Set(folder.bindPairs.map { $0.input })
            guard let free = (0..<folder.totalInputs).first(where: { !bound.contains($0) }) else {
                throw ArchiveError.corrupt("invalid 7z coder graph")
            }
            folder.packedInputs = [free]
        } else {
            for _ in 0..<packedCount { folder.packedInputs.append(try reader.count(limit: folder.totalInputs)) }
        }
        return folder
    }

    private func readSubstreamsInfo(_ reader: inout HeaderReader, _ info: inout StreamsInfo) throws {
        info.hasSubstreamInfo = true
        let folderCount = info.folders.count
        var type = try reader.number()
        if type == Property.numUnpackStreams {
            var totalStreams = 0
            for index in 0..<folderCount {
                let count = try reader.count(limit: ArchiveLimits.maxEntries)
                totalStreams += count
                guard totalStreams <= ArchiveLimits.maxEntries else { throw ArchiveError.limit("number of entries") }
                info.folders[index].substreamCount = count
            }
            type = try reader.number()
        }
        if type == Property.size {
            for index in 0..<folderCount {
                let count = info.folders[index].substreamCount
                guard count > 0 else { continue }
                let total = try info.folders[index].mainUnpackSize()
                var sizes: [UInt64] = []
                sizes.reserveCapacity(count)
                var used: UInt64 = 0
                for _ in 0..<(count - 1) {
                    let size = try reader.number()
                    let (sum, overflow) = used.addingReportingOverflow(size)
                    guard !overflow, sum <= total else { throw ArchiveError.corrupt("invalid 7z file sizes") }
                    used = sum
                    sizes.append(size)
                }
                sizes.append(total - used)                                   // the last size is implied
                info.folders[index].substreamSizes = sizes
            }
            type = try reader.number()
        } else {
            for index in 0..<folderCount {
                let count = info.folders[index].substreamCount
                if count == 1 {
                    info.folders[index].substreamSizes = [try info.folders[index].mainUnpackSize()]
                } else if count > 1 {
                    throw ArchiveError.corrupt("missing 7z file sizes")
                }
            }
        }
        for index in 0..<folderCount {
            info.folders[index].substreamCRCs = [UInt32?](repeating: nil, count: info.folders[index].substreamCount)
        }
        while type != Property.end {
            guard type == Property.crc else { throw ArchiveError.corrupt("invalid 7z substream info") }
            // Checksums are listed only for files that don't already inherit their block's CRC.
            var pending: [(folder: Int, stream: Int)] = []
            for index in 0..<folderCount {
                let count = info.folders[index].substreamCount
                if count == 1 && info.folders[index].crc != nil { continue }
                for stream in 0..<count { pending.append((folder: index, stream: stream)) }
            }
            let digests = try reader.digests(pending.count)
            for (position, target) in pending.enumerated() {
                info.folders[target.folder].substreamCRCs[target.stream] = digests[position]
            }
            type = try reader.number()
        }
        for index in 0..<folderCount where info.folders[index].substreamCount == 1 {
            if let crc = info.folders[index].crc { info.folders[index].substreamCRCs = [crc] }
        }
    }

    private struct ParsedFile {
        var name = ""
        var hasStream = true
        var isEmptyFile = false
        var attributes: UInt32?
        var modified: TimeInterval = 0
    }

    private func readFilesInfo(_ reader: inout HeaderReader) throws -> [ParsedFile] {
        let count = try reader.count(limit: min(ArchiveLimits.maxEntries, reader.remaining))
        var files = [ParsedFile](repeating: ParsedFile(), count: count)
        var emptyStreamCount = 0
        while true {
            let type = try reader.number()
            if type == Property.end { break }
            let size = try reader.count(limit: reader.remaining)
            let end = reader.position + size
            switch type {
            case Property.emptyStream:
                let flags = try reader.bits(count)
                emptyStreamCount = 0
                for index in 0..<count where flags[index] {
                    files[index].hasStream = false
                    emptyStreamCount += 1
                }
            case Property.emptyFile:
                let flags = try reader.bits(emptyStreamCount)
                var position = 0
                for index in 0..<count where !files[index].hasStream && position < flags.count {
                    files[index].isEmptyFile = flags[position]
                    position += 1
                }
            case Property.names:
                guard try reader.byte() == 0 else { throw ArchiveError.unsupported("7z external file names") }
                let raw = try reader.take(end - reader.position)
                var index = 0
                var start = 0
                var cursor = 0
                // UTF-16LE strings, each ending in a zero code unit.
                while cursor + 1 < raw.count && index < count {
                    if raw[cursor] == 0 && raw[cursor + 1] == 0 {
                        files[index].name = String(bytes: raw[start..<cursor], encoding: .utf16LittleEndian) ?? ""
                        index += 1
                        start = cursor + 2
                    }
                    cursor += 2
                }
            case Property.modifiedTime:
                let defined = try reader.optionalBits(count)
                guard try reader.byte() == 0 else { throw ArchiveError.unsupported("7z external timestamps") }
                for index in 0..<count where defined[index] {
                    files[index].modified = ArchiveTime.windowsFileTime(try reader.uint64())
                }
            case Property.attributes:
                let defined = try reader.optionalBits(count)
                guard try reader.byte() == 0 else { throw ArchiveError.unsupported("7z external attributes") }
                for index in 0..<count where defined[index] {
                    files[index].attributes = try reader.uint32()
                }
            default:
                break                                                        // creation/access times, padding, …
            }
            try reader.seek(end)
        }
        return files
    }

    private func buildEntries(_ files: [ParsedFile]) throws {
        folderFiles = [[Int]](repeating: [], count: streams.folders.count)
        entries.reserveCapacity(files.count)
        records.reserveCapacity(files.count)
        var folderIndex = 0
        var streamIndex = 0
        for parsed in files {
            var isDirectory = !parsed.hasStream && !parsed.isEmptyFile
            var permissions: UInt16 = 0
            var isLink = false
            if let attributes = parsed.attributes {
                if (attributes & Self.directoryAttribute) != 0 { isDirectory = true }
                if (attributes & Self.unixExtensionAttribute) != 0 {
                    let mode = UInt16(truncatingIfNeeded: attributes >> 16)
                    permissions = mode & 0o777
                    isLink = (mode & 0xF000) == 0xA000
                }
            }
            var record = FileRecord(folder: -1, size: 0, crc: nil)
            var isEncrypted = false
            if parsed.hasStream {
                while folderIndex < streams.folders.count && streamIndex >= streams.folders[folderIndex].substreamCount {
                    folderIndex += 1
                    streamIndex = 0
                }
                guard folderIndex < streams.folders.count else { throw ArchiveError.corrupt("7z file without data") }
                let folder = streams.folders[folderIndex]
                guard streamIndex < folder.substreamSizes.count, streamIndex < folder.substreamCRCs.count else {
                    throw ArchiveError.corrupt("7z file without data")
                }
                record = FileRecord(folder: folderIndex, size: folder.substreamSizes[streamIndex], crc: folder.substreamCRCs[streamIndex])
                isEncrypted = folder.isEncrypted
                folderFiles[folderIndex].append(entries.count)
                streamIndex += 1
            }
            let size = try Bytes.int64(record.size)
            entries.append(ArchiveEntry(
                path: parsed.name.replacingOccurrences(of: "\\", with: "/"), isDirectory: isDirectory,
                size: isDirectory ? 0 : size, modified: parsed.modified,
                isEncrypted: isEncrypted, isSymbolicLink: isLink && !isDirectory, permissions: permissions))
            records.append(record)
        }
    }

    // MARK: - Decoding

    /// Builds the decoder chain of one block, ending in a stream of its uncompressed bytes.
    private func makeFolderSource(_ info: StreamsInfo, folderIndex: Int, password: String?) throws -> ByteSource {
        let folder = info.folders[folderIndex]
        var firstPackStream = 0
        for index in 0..<folderIndex { firstPackStream += info.folders[index].packedInputs.count }
        guard firstPackStream + folder.packedInputs.count <= info.packSizes.count else {
            throw ArchiveError.corrupt("invalid 7z pack streams")
        }
        var offset = try Bytes.sum(Self.signatureHeaderSize, Bytes.int64(info.packPosition))
        for index in 0..<firstPackStream { offset = try Bytes.sum(offset, Bytes.int64(info.packSizes[index])) }
        var ranges: [(offset: Int64, length: Int64)] = []
        for slot in 0..<folder.packedInputs.count {
            let length = try Bytes.int64(info.packSizes[firstPackStream + slot])
            ranges.append((offset: offset, length: length))
            offset = try Bytes.sum(offset, length)
        }
        let output = try folder.mainOutput()
        return try makeCoderSource(folder, output: output, ranges: ranges, password: password, depth: 0)
    }

    private func makeCoderSource(_ folder: Folder, output: Int, ranges: [(offset: Int64, length: Int64)],
                                 password: String?, depth: Int) throws -> ByteSource {
        guard depth < Self.maxCoders, output < folder.unpackSizes.count,
              let coder = folder.coders.first(where: { output >= $0.firstOutput && output < $0.firstOutput + $0.outputCount }) else {
            throw ArchiveError.corrupt("invalid 7z coder graph")
        }
        var inputs: [ByteSource] = []
        for input in coder.firstInput..<(coder.firstInput + coder.inputCount) {
            if let pair = folder.bindPairs.first(where: { $0.input == input }) {
                inputs.append(try makeCoderSource(folder, output: pair.output, ranges: ranges, password: password, depth: depth + 1))
            } else if let slot = folder.packedInputs.firstIndex(of: input), slot < ranges.count {
                inputs.append(try FileRangeSource(file: file, offset: ranges[slot].offset, length: ranges[slot].length))
            } else {
                throw ArchiveError.corrupt("invalid 7z coder graph")
            }
        }
        guard let first = inputs.first else { throw ArchiveError.corrupt("invalid 7z coder graph") }
        let unpackSize = folder.unpackSizes[output]
        let limit = try Bytes.int64(unpackSize)

        switch coder.method {
        case Method.copy:
            return LimitedSource(first, limit: limit)
        case Method.lzma:
            return try LZMASource(first, properties: coder.properties, unpackedSize: unpackSize)
        case Method.lzma2:
            return try LZMA2Source(first, properties: coder.properties, unpackedSize: unpackSize)
        case Method.deflate:
            return LimitedSource(InflateSource(first), limit: limit)
        case Method.aes:
            return LimitedSource(try makeDecryptor(first, properties: coder.properties, password: password), limit: limit)
        case Method.bcjX86, Method.x86:
            return LimitedSource(BranchFilterSource(first, converter: X86BranchConverter()), limit: limit)
        case Method.arm64:
            return LimitedSource(BranchFilterSource(first, converter: ARM64BranchConverter()), limit: limit)
        case Method.bcjARM, Method.arm:
            return LimitedSource(BranchFilterSource(first, converter: ARMBranchConverter()), limit: limit)
        case Method.delta:
            return LimitedSource(try DeltaSource(first, properties: coder.properties), limit: limit)
        case Method.bcj2:
            guard inputs.count == 4 else { throw ArchiveError.corrupt("invalid BCJ2 coder") }
            return BCJ2Source(main: inputs[0], call: inputs[1], jump: inputs[2], range: inputs[3], unpackedSize: unpackSize)
        case Method.ppmd:
            throw ArchiveError.unsupported("PPMd compression in 7z")
        case Method.bzip2:
            throw ArchiveError.unsupported("BZip2 compression in 7z")
        case Method.deflate64:
            throw ArchiveError.unsupported("Deflate64 compression in 7z")
        default:
            throw ArchiveError.unsupported("This 7z compression method (\(String(coder.method, radix: 16)))")
        }
    }

    /// 7z AES: AES-256-CBC with a key stretched from the UTF-16 password by iterated SHA-256.
    private func makeDecryptor(_ upstream: ByteSource, properties: [UInt8], password: String?) throws -> ByteSource {
        guard let password, !password.isEmpty else { throw ArchiveError.passwordRequired }
        var parser = ByteParser(properties)
        let first = try parser.byte()
        let log2Rounds = Int(first & 0x3F)
        var salt: [UInt8] = []
        var iv: [UInt8] = []
        if (first & 0xC0) != 0 {
            let second = try parser.byte()
            let saltSize = Int((first >> 7) & 1) + Int(second >> 4)
            let ivSize = Int((first >> 6) & 1) + Int(second & 0x0F)
            salt = try parser.take(saltSize)
            iv = try parser.take(ivSize)
        }
        guard iv.count <= AESCBCDecryptor.blockSize else { throw ArchiveError.corrupt("invalid 7z encryption properties") }
        iv += [UInt8](repeating: 0, count: AESCBCDecryptor.blockSize - iv.count)

        var secret: [UInt8] = []
        secret.reserveCapacity(password.utf16.count * 2)
        for unit in password.utf16 {
            secret.append(UInt8(truncatingIfNeeded: unit))
            secret.append(UInt8(truncatingIfNeeded: unit >> 8))
        }
        // The cache key never leaves this object; it only tells two derivations apart.
        let cacheKey = "\(log2Rounds):\(salt.map { String($0, radix: 16) }.joined(separator: ".")):\(password)"
        keyCacheLock.lock()
        let cached = keyCache[cacheKey]
        keyCacheLock.unlock()
        let key: [UInt8]
        if let cached {
            key = cached
        } else {
            key = try KeyDerivation.sevenZip(password: secret, salt: salt, log2Rounds: log2Rounds)
            keyCacheLock.lock()
            keyCache[cacheKey] = key
            keyCacheLock.unlock()
        }
        return try AESCBCSource(upstream, key: key, iv: iv)
    }

    // MARK: - Extraction

    func extract(_ wanted: Set<Int>, password: String?, consumer: ArchiveEntryConsumer) throws {
        var wantedByFolder: [Int: Set<Int>] = [:]
        for index in wanted.sorted() where index >= 0 && index < records.count {
            let folder = records[index].folder
            if folder < 0 {
                // Folders and empty files have no data stream.
                if consumer.isCancelled { throw ArchiveError.cancelled }
                if try consumer.begin(entryIndex: index, entry: entries[index]) {
                    try consumer.end(entryIndex: index, entry: entries[index])
                }
            } else {
                wantedByFolder[folder, default: []].insert(index)
            }
        }
        for folderIndex in wantedByFolder.keys.sorted() {
            guard let targets = wantedByFolder[folderIndex], let last = targets.max() else { continue }
            let folder = streams.folders[folderIndex]
            do {
                let source = try makeFolderSource(streams, folderIndex: folderIndex, password: password)
                // A solid block is one stream: files before the wanted ones are decoded and dropped.
                for index in folderFiles[folderIndex] {
                    if index > last { break }
                    if consumer.isCancelled { throw ArchiveError.cancelled }
                    let record = records[index]
                    let size = try Bytes.int64(record.size)
                    if targets.contains(index), try consumer.begin(entryIndex: index, entry: entries[index]) {
                        try ByteSourceTools.pump(source, size: size, expectedCRC: record.crc, to: consumer)
                        try consumer.end(entryIndex: index, entry: entries[index])
                    } else {
                        try source.skip(size)
                    }
                }
            } catch let error as ArchiveError {
                throw error.asPasswordFailure(ifEncrypted: folder.isEncrypted)
            }
        }
    }
}

// MARK: - Header reader

/// Cursor over a 7z header with its variable-length numbers and bit vectors.
private struct HeaderReader {
    private var parser: ByteParser

    init(_ bytes: [UInt8]) { parser = ByteParser(bytes) }

    var remaining: Int { parser.remaining }
    var position: Int { parser.position }

    mutating func byte() throws -> UInt8 { try parser.byte() }
    mutating func uint32() throws -> UInt32 { try parser.uint32() }
    mutating func uint64() throws -> UInt64 { try parser.uint64() }
    mutating func take(_ count: Int) throws -> [UInt8] { try parser.take(count) }
    mutating func skip(_ count: Int) throws { try parser.skip(count) }
    mutating func seek(_ target: Int) throws { try parser.seek(target) }

    /// 7z number: the count of leading one bits in the first byte says how many bytes follow.
    mutating func number() throws -> UInt64 {
        let first = try parser.byte()
        var mask: UInt8 = 0x80
        var value: UInt64 = 0
        for index in 0..<8 {
            if (first & mask) == 0 {
                let high = UInt64(first & (mask &- 1))
                return value | (high << UInt64(8 * index))
            }
            let next = try parser.byte()
            value |= UInt64(next) << UInt64(8 * index)
            mask >>= 1
        }
        return value
    }

    /// A number used as a count or size, rejected when it exceeds `limit`.
    mutating func count(limit: Int) throws -> Int {
        let value = try number()
        guard value <= UInt64(max(limit, 0)) else { throw ArchiveError.corrupt("7z header value out of range") }
        return Int(value)
    }

    /// Bit vector, most significant bit first.
    mutating func bits(_ count: Int) throws -> [Bool] {
        guard count >= 0, count <= parser.remaining * 8 else { throw ArchiveError.corrupt("7z header is truncated") }
        var result: [Bool] = []
        result.reserveCapacity(count)
        var current: UInt8 = 0
        var mask: UInt8 = 0
        for _ in 0..<count {
            if mask == 0 {
                current = try parser.byte()
                mask = 0x80
            }
            result.append((current & mask) != 0)
            mask >>= 1
        }
        return result
    }

    /// "All defined" byte, or else an explicit bit vector.
    mutating func optionalBits(_ count: Int) throws -> [Bool] {
        if try parser.byte() != 0 {
            guard count >= 0, count <= ArchiveLimits.maxEntries else { throw ArchiveError.limit("number of entries") }
            return [Bool](repeating: true, count: count)
        }
        return try bits(count)
    }

    mutating func digests(_ count: Int) throws -> [UInt32?] {
        let defined = try optionalBits(count)
        var result: [UInt32?] = []
        result.reserveCapacity(count)
        for isDefined in defined {
            if isDefined {
                result.append(try parser.uint32())
            } else {
                result.append(nil)
            }
        }
        return result
    }
}
