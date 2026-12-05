import Foundation

/// TAR reader (v7, ustar, GNU long names, pax extended headers), plain or gzip-compressed.
///
/// A plain `.tar` is random access: listing skips over file data and extraction jumps
/// straight to it. A `.tar.gz` is one compressed stream, so both are a single forward pass
/// through a 64 KiB window — nothing is unpacked to disk or held in memory to browse it.
final class TarArchiveReader: ArchiveReader {
    let kind: ArchiveKind
    private(set) var entries: [ArchiveEntry] = []

    private struct Record {
        /// Offset of the content in the (uncompressed) tar stream.
        let dataOffset: Int64
        let size: Int64
        /// Target of a symbolic link (links carry no content of their own).
        let linkTarget: String?
    }

    private static let blockSize = 512

    private let file: RandomAccessFile
    private let isCompressed: Bool
    private var records: [Record] = []

    /// True when the block has a valid tar header checksum.
    static func isHeader(_ block: [UInt8]) -> Bool {
        guard block.count >= blockSize else { return false }
        guard let stored = octal(block[148..<156]) else { return false }
        var sum: Int64 = 0
        for index in 0..<blockSize {
            sum += (index >= 148 && index < 156) ? 0x20 : Int64(block[index])
        }
        return sum == stored && sum != 0x20 * 8
    }

    init(file: RandomAccessFile, compressed: Bool) throws {
        self.file = file
        self.isCompressed = compressed
        self.kind = compressed ? .tarGz : .tar
        try readHeaders()
    }

    private func makeStream() throws -> ByteSource {
        let raw = try FileRangeSource(file: file, offset: 0, length: file.size)
        return isCompressed ? GzipSource(raw) : raw
    }

    // MARK: - Listing

    private func readHeaders() throws {
        let stream = try makeStream()
        var position: Int64 = 0
        var block = [UInt8](repeating: 0, count: Self.blockSize)
        var longName: String?
        var longLink: String?
        var paxPath: String?
        var paxLink: String?
        var paxSize: Int64?
        var paxModified: TimeInterval?
        var sawHeader = false

        while true {
            let got = try block.withUnsafeMutableBufferPointer { try stream.readUpTo(into: $0.baseAddress!, count: Self.blockSize) }
            if got < Self.blockSize { break }                       // end of stream
            position += Int64(Self.blockSize)
            if block.allSatisfy({ $0 == 0 }) { break }              // end-of-archive marker
            guard Self.isHeader(block) else {
                if sawHeader { throw ArchiveError.corrupt("invalid TAR header") }
                throw ArchiveError.notAnArchive
            }
            sawHeader = true

            let type = block[156]
            let isMetadata = type == UInt8(ascii: "L") || type == UInt8(ascii: "K")
                || type == UInt8(ascii: "x") || type == UInt8(ascii: "g")
            var size = Self.number(block[124..<136]) ?? 0
            // A pax "size" record replaces the header field of the entry it describes.
            if !isMetadata, let override = paxSize { size = override }
            guard size >= 0, size <= Int64.max - Int64(Self.blockSize) else { throw ArchiveError.corrupt("invalid TAR entry size") }
            let padded = (size + Int64(Self.blockSize - 1)) / Int64(Self.blockSize) * Int64(Self.blockSize)

            switch type {
            case UInt8(ascii: "L"), UInt8(ascii: "K"), UInt8(ascii: "x"), UInt8(ascii: "g"):
                // Metadata for the next entry: a long name, a long link target, or pax records.
                guard size <= Int64(ArchiveLimits.maxPathBytes) * 16 else { throw ArchiveError.limit("TAR metadata size") }
                let payload = try stream.readBytes(Int(size))
                try stream.skip(padded - size)
                position += padded
                if type == UInt8(ascii: "L") {
                    longName = Bytes.text(Bytes.untilNUL(payload[...]))
                } else if type == UInt8(ascii: "K") {
                    longLink = Bytes.text(Bytes.untilNUL(payload[...]))
                } else if type == UInt8(ascii: "x") {
                    for (key, value) in Self.paxRecords(payload) {
                        switch key {
                        case "path": paxPath = value
                        case "linkpath": paxLink = value
                        case "size": paxSize = Int64(value)
                        case "mtime": paxModified = TimeInterval(value)
                        default: break
                        }
                    }
                }
                continue
            default:
                break
            }

            var name = Bytes.text(Bytes.untilNUL(block[0..<100]))
            let isUstar = block[257] == 0x75 && block[258] == 0x73 && block[259] == 0x74 && block[260] == 0x61 && block[261] == 0x72
            if isUstar && block[262] == 0 {
                // POSIX ustar splits long paths into prefix + name (GNU uses that area differently).
                let prefix = Bytes.text(Bytes.untilNUL(block[345..<500]))
                if !prefix.isEmpty { name = prefix + "/" + name }
            }
            if let longName { name = longName }
            if let paxPath { name = paxPath }
            var linkTarget = Bytes.text(Bytes.untilNUL(block[157..<257]))
            if let longLink { linkTarget = longLink }
            if let paxLink { linkTarget = paxLink }
            var modified = TimeInterval(Self.number(block[136..<148]) ?? 0)
            if let paxModified { modified = paxModified }
            let mode = UInt16(truncatingIfNeeded: Self.number(block[100..<108]) ?? 0) & 0o777
            longName = nil
            longLink = nil
            paxPath = nil
            paxLink = nil
            paxSize = nil
            paxModified = nil

            let isDirectory = type == UInt8(ascii: "5") || name.hasSuffix("/")
            let isLink = type == UInt8(ascii: "2")
            let isFile = type == 0 || type == UInt8(ascii: "0") || type == UInt8(ascii: "7")
            while name.hasSuffix("/") { name.removeLast() }

            if (isDirectory || isLink || isFile) && !name.isEmpty {
                guard entries.count < ArchiveLimits.maxEntries else { throw ArchiveError.limit("number of entries") }
                entries.append(ArchiveEntry(
                    path: name, isDirectory: isDirectory, size: isFile && !isDirectory ? size : 0, modified: modified,
                    isEncrypted: false, isSymbolicLink: isLink, permissions: mode))
                records.append(Record(dataOffset: position, size: isFile && !isDirectory ? size : 0,
                                      linkTarget: isLink ? linkTarget : nil))
            }
            // Hard links, devices and FIFOs are not listed; their (usually empty) data is skipped.
            try stream.skip(size)
            position += padded
            // Some writers leave out the padding of the last entry; that isn't an error.
            do { try stream.skip(padded - size) } catch { break }
        }
        if !sawHeader && isCompressed { throw ArchiveError.notAnArchive }
    }

    /// A numeric header field: octal text, or GNU base-256 when the top bit of the first byte is set.
    private static func number(_ field: ArraySlice<UInt8>) -> Int64? {
        guard let first = field.first else { return nil }
        if (first & 0x80) != 0 {
            var value: UInt64 = UInt64(first & 0x7F)
            for byte in field.dropFirst() {
                guard value <= (UInt64(Int64.max) >> 8) else { return nil }
                value = (value << 8) | UInt64(byte)
            }
            return Int64(value)
        }
        return octal(field)
    }

    private static func octal(_ field: ArraySlice<UInt8>) -> Int64? {
        var value: Int64 = 0
        var sawDigit = false
        for byte in field {
            if byte == 0x20 || byte == 0 {
                if sawDigit { break }
                continue
            }
            guard byte >= 0x30, byte <= 0x37 else { return nil }
            guard value <= (Int64.max >> 3) else { return nil }
            value = (value << 3) | Int64(byte - 0x30)
            sawDigit = true
        }
        return sawDigit ? value : 0
    }

    /// Parses pax records of the form "<length> <key>=<value>\n".
    private static func paxRecords(_ payload: [UInt8]) -> [(String, String)] {
        var result: [(String, String)] = []
        var index = 0
        while index < payload.count {
            guard let space = payload[index...].firstIndex(of: 0x20),
                  let length = Int(String(decoding: payload[index..<space], as: UTF8.self)),
                  length > 0, length <= payload.count - index, space + 1 <= index + length else { break }
            let record = payload[(space + 1)..<(index + length)]
            if let equals = record.firstIndex(of: 0x3D) {
                let key = String(decoding: record[record.startIndex..<equals], as: UTF8.self)
                var valueBytes = Array(record[(equals + 1)...])
                if valueBytes.last == 0x0A { valueBytes.removeLast() }
                result.append((key, Bytes.text(valueBytes)))
            }
            index += length
        }
        return result
    }

    // MARK: - Extraction

    func extract(_ wanted: Set<Int>, password: String?, consumer: ArchiveEntryConsumer) throws {
        let order = wanted.filter { $0 >= 0 && $0 < records.count }
            .sorted { records[$0].dataOffset < records[$1].dataOffset }
        guard !order.isEmpty else { return }
        let stream = try makeStream()
        var position: Int64 = 0
        for index in order {
            if consumer.isCancelled { throw ArchiveError.cancelled }
            let entry = entries[index]
            let record = records[index]
            guard try consumer.begin(entryIndex: index, entry: entry) else { continue }
            if let target = record.linkTarget {
                let bytes = Array(target.utf8)
                try bytes.withUnsafeBufferPointer { buffer in
                    if let base = buffer.baseAddress, buffer.count > 0 { try consumer.write(base, count: buffer.count) }
                }
            } else if record.size > 0 {
                guard record.dataOffset >= position else { throw ArchiveError.corrupt("overlapping TAR entries") }
                try stream.skip(record.dataOffset - position)
                try ByteSourceTools.pump(stream, size: record.size, expectedCRC: nil, to: consumer)
                position = record.dataOffset + record.size
            }
            try consumer.end(entryIndex: index, entry: entry)
        }
    }
}
