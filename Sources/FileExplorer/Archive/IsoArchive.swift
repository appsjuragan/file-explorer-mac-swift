import Foundation

/// Disc image reader: UDF (1.02 – 2.01, the format of Windows installers and DVDs) and
/// ISO 9660 with the Rock Ridge and Joliet extensions (Linux images, data CDs).
///
/// Files in an image are stored uncompressed, so browsing and extraction are plain range
/// reads of the image file — nothing is mounted and no helper process is started.
final class IsoArchiveReader: ArchiveReader {
    let kind = ArchiveKind.iso
    private(set) var entries: [ArchiveEntry] = []

    private struct Extent {
        let offset: Int64
        let length: Int64
        /// False for sparse runs, which read as zeros.
        let isRecorded: Bool
    }

    private struct Record {
        var extents: [Extent]
        /// Content stored inside the file's own descriptor (small UDF files).
        var inline: [UInt8]?
        var size: Int64
    }

    private static let sectorSize = 2_048
    private static let systemArea: Int64 = 16 * 2_048

    private let file: RandomAccessFile
    private var records: [Record] = []

    /// True when the file carries an ISO 9660 or UDF volume recognition sequence.
    static func matches(file: RandomAccessFile) -> Bool {
        guard let sector = try? file.bytes(at: systemArea, count: 8) else { return false }
        let identifier = Array(sector[1..<6])
        return identifier == Array("CD001".utf8) || identifier == Array("BEA01".utf8) || identifier == Array("NSR02".utf8)
            || identifier == Array("NSR03".utf8)
    }

    init(file: RandomAccessFile) throws {
        self.file = file
        // UDF first: on bridge discs such as Windows installers the ISO 9660 side holds only a readme.
        do {
            try readUDF()
        } catch {
            entries = []
            records = []
        }
        if entries.isEmpty {
            records = []
            try readISO9660()
        }
    }

    private func sector(_ number: Int64) throws -> [UInt8] {
        try file.bytes(at: number * Int64(Self.sectorSize), count: Self.sectorSize)
    }

    private func addEntry(path: String, isDirectory: Bool, size: Int64, modified: TimeInterval,
                          isLink: Bool, permissions: UInt16, record: Record) throws -> Int {
        guard entries.count < ArchiveLimits.maxEntries else { throw ArchiveError.limit("number of entries") }
        entries.append(ArchiveEntry(path: path, isDirectory: isDirectory, size: isDirectory ? 0 : size, modified: modified,
                                    isEncrypted: false, isSymbolicLink: isLink, permissions: permissions))
        records.append(record)
        return entries.count - 1
    }

    private static func join(_ prefix: String, _ name: String) -> String {
        prefix.isEmpty ? name : prefix + "/" + name
    }

    // MARK: - ISO 9660

    private var isoBlockSize: Int64 = 2_048
    /// Bytes to skip before Rock Ridge fields in each record; nil when the image has none.
    private var rockRidgeSkip: Int?
    private var usesJoliet = false
    private var visitedDirectories = Set<Int64>()

    private struct SystemUseInfo {
        var name: [UInt8] = []
        var isRelocated = false
        var childLink: UInt32?
        var mode: UInt32?
    }

    private func readISO9660() throws {
        var primary: [UInt8]?
        var joliet: [UInt8]?
        for number in 16..<80 {
            guard let descriptor = try? sector(Int64(number)), Array(descriptor[1..<6]) == Array("CD001".utf8) else { break }
            let type = descriptor[0]
            if type == 255 { break }
            if type == 1 && primary == nil { primary = descriptor }
            // Joliet announces itself with one of three UCS-2 escape sequences.
            if type == 2 && joliet == nil && descriptor[88] == 0x25 && descriptor[89] == 0x2F
                && [0x40, 0x43, 0x45].contains(descriptor[90]) {
                joliet = descriptor
            }
        }
        guard let primaryDescriptor = primary else { throw ArchiveError.notAnArchive }
        let blockSize = Int64(try Bytes.uint16(primaryDescriptor, 128))
        guard blockSize >= 512, blockSize <= 65_536 else { throw ArchiveError.corrupt("invalid ISO block size") }
        isoBlockSize = blockSize

        var root = Array(primaryDescriptor[156..<190])
        rockRidgeSkip = try detectRockRidge(root: root)
        if rockRidgeSkip == nil, let jolietDescriptor = joliet {
            usesJoliet = true
            root = Array(jolietDescriptor[156..<190])
        }
        visitedDirectories = []
        let rootBlock = try Bytes.uint32(root, 2)
        let rootLength = try Bytes.uint32(root, 10)
        try walkISO(block: rootBlock, length: rootLength, prefix: "", depth: 0)
    }

    /// Rock Ridge is present when the root's "." record starts its system-use area with "SP".
    private func detectRockRidge(root: [UInt8]) throws -> Int? {
        let block = Int64(try Bytes.uint32(root, 2))
        let length = min(Int(try Bytes.uint32(root, 10)), Self.sectorSize)
        guard length >= 34, let data = try? file.bytes(at: block * isoBlockSize, count: length) else { return nil }
        let recordLength = Int(data[0])
        let nameLength = Int(data[32])
        let start = 33 + nameLength + (nameLength % 2 == 0 ? 1 : 0)
        guard recordLength <= data.count, start + 7 <= recordLength else { return nil }
        guard data[start] == 0x53, data[start + 1] == 0x50, data[start + 4] == 0xBE, data[start + 5] == 0xEF else { return nil }
        return Int(data[start + 6])
    }

    /// Reads the System Use Sharing Protocol fields of one record, following continuation areas.
    private func readSystemUse(_ initial: [UInt8]) throws -> SystemUseInfo {
        var info = SystemUseInfo()
        var area: [UInt8]? = initial
        var hops = 0
        while let current = area, hops < 32 {
            hops += 1
            area = nil
            var continuation: (block: UInt32, offset: UInt32, length: UInt32)?
            var position = 0
            while position + 4 <= current.count {
                let length = Int(current[position + 2])
                guard length >= 4, position + length <= current.count else { break }
                let first = current[position]
                let second = current[position + 1]
                let body = Array(current[(position + 4)..<(position + length)])
                if first == 0x4E && second == 0x4D {                       // NM: alternate name
                    if let flags = body.first, (flags & 0x06) == 0 { info.name += body.dropFirst() }
                } else if first == 0x43 && second == 0x45 {                // CE: continuation area
                    if body.count >= 24 {
                        let nextBlock = try Bytes.uint32(body, 0)
                        let nextOffset = try Bytes.uint32(body, 8)
                        let nextLength = try Bytes.uint32(body, 16)
                        continuation = (block: nextBlock, offset: nextOffset, length: nextLength)
                    }
                } else if first == 0x52 && second == 0x45 {                // RE: relocated directory
                    info.isRelocated = true
                } else if first == 0x43 && second == 0x4C {                // CL: child link
                    if body.count >= 8 { info.childLink = try Bytes.uint32(body, 0) }
                } else if first == 0x50 && second == 0x58 {                // PX: POSIX attributes
                    if body.count >= 8 { info.mode = try Bytes.uint32(body, 0) }
                } else if first == 0x53 && second == 0x54 {                // ST: terminator
                    break
                }
                position += length
            }
            if let next = continuation, next.length > 0, next.length <= 8_192 {
                area = try file.bytes(at: Int64(next.block) * isoBlockSize + Int64(next.offset), count: Int(next.length))
            }
        }
        return info
    }

    private func walkISO(block: UInt32, length: UInt32, prefix: String, depth: Int) throws {
        guard depth <= ArchiveLimits.maxDirectoryDepth else { return }
        guard visitedDirectories.insert(Int64(block)).inserted else { return }       // loop protection
        guard Int(length) <= ArchiveLimits.maxDirectoryBytes else { throw ArchiveError.limit("directory size") }
        let directory = try file.bytes(at: Int64(block) * isoBlockSize, count: Int(length))
        var position = 0
        /// Index of the entry whose remaining extents are still arriving (files over 4 GiB).
        var multiExtentEntry: Int?

        while position < directory.count {
            let recordLength = Int(directory[position])
            if recordLength == 0 {
                // Records never cross a sector; the rest of this one is padding.
                position = (position / Self.sectorSize + 1) * Self.sectorSize
                continue
            }
            guard recordLength >= 34, position + recordLength <= directory.count else { break }
            let base = position
            position += recordLength
            let nameLength = Int(directory[base + 32])
            guard 33 + nameLength <= recordLength else { break }
            let rawName = Array(directory[(base + 33)..<(base + 33 + nameLength)])
            if rawName == [0] || rawName == [1] { continue }                         // "." and ".."

            let flags = directory[base + 25]
            var extent = try Bytes.uint32(directory, base + 2)
            var size = Int64(try Bytes.uint32(directory, base + 10))
            var isDirectory = (flags & 0x02) != 0
            let continues = (flags & 0x80) != 0

            if let index = multiExtentEntry {
                records[index].extents.append(Extent(offset: Int64(extent) * isoBlockSize, length: size, isRecorded: true))
                records[index].size += size
                let old = entries[index]
                entries[index] = ArchiveEntry(path: old.path, isDirectory: false, size: records[index].size, modified: old.modified,
                                              isEncrypted: false, isSymbolicLink: false, permissions: old.permissions)
                if !continues { multiExtentEntry = nil }
                continue
            }

            var name: String
            if usesJoliet {
                name = String(bytes: rawName, encoding: .utf16BigEndian) ?? Bytes.text(rawName)
            } else {
                name = String(bytes: rawName, encoding: .isoLatin1) ?? Bytes.text(rawName)
            }
            var usedAlternateName = false
            var isLink = false
            var permissions: UInt16 = 0
            if let skip = rockRidgeSkip {
                let start = base + 33 + nameLength + (nameLength % 2 == 0 ? 1 : 0) + skip
                if start < base + recordLength {
                    let info = try readSystemUse(Array(directory[start..<(base + recordLength)]))
                    if info.isRelocated { continue }
                    if !info.name.isEmpty {
                        name = Bytes.text(info.name)
                        usedAlternateName = true
                    }
                    if let child = info.childLink {
                        // A deep directory moved elsewhere on the disc: follow the link to its real location.
                        let dot = try file.bytes(at: Int64(child) * isoBlockSize, count: 34)
                        extent = child
                        size = Int64(try Bytes.uint32(dot, 10))
                        isDirectory = true
                    }
                    if let mode = info.mode {
                        permissions = UInt16(truncatingIfNeeded: mode) & 0o777
                        isLink = (mode & 0xF000) == 0xA000
                    }
                }
            }
            if !usedAlternateName {
                // Plain ISO names end in ";<version>" and keep a trailing dot when there is no extension.
                if let semicolon = name.lastIndex(of: ";") { name = String(name[..<semicolon]) }
                if name.hasSuffix(".") { name.removeLast() }
            }
            guard !name.isEmpty else { continue }

            let modified = Self.isoTimestamp(directory, at: base + 18)
            let path = Self.join(prefix, name)
            let record = Record(extents: isDirectory || isLink ? [] : [Extent(offset: Int64(extent) * isoBlockSize, length: size, isRecorded: true)],
                                inline: nil, size: isDirectory || isLink ? 0 : size)
            let index = try addEntry(path: path, isDirectory: isDirectory, size: isLink ? 0 : size, modified: modified,
                                     isLink: isLink, permissions: permissions, record: record)
            if isDirectory {
                try walkISO(block: extent, length: UInt32(truncatingIfNeeded: size), prefix: path, depth: depth + 1)
            } else if continues && !isLink {
                multiExtentEntry = index
            }
        }
    }

    /// 7-byte recording time: years since 1900, month, day, hour, minute, second, zone in 15-minute steps.
    private static func isoTimestamp(_ bytes: [UInt8], at offset: Int) -> TimeInterval {
        guard offset + 7 <= bytes.count, bytes[offset + 1] != 0 else { return 0 }
        let utc = ArchiveTime.unix(year: 1_900 + Int(bytes[offset]), month: Int(bytes[offset + 1]), day: Int(bytes[offset + 2]),
                                   hour: Int(bytes[offset + 3]), minute: Int(bytes[offset + 4]), second: Int(bytes[offset + 5]))
        let zone = Int(Int8(bitPattern: bytes[offset + 6]))
        return utc - TimeInterval(zone * 15 * 60)
    }

    // MARK: - UDF

    private struct UDFPartition {
        let start: Int64
        let length: Int64
    }

    private struct UDFNode {
        var fileType: UInt8 = 0
        var size: Int64 = 0
        var extents: [Extent] = []
        var inline: [UInt8]?
        var modified: TimeInterval = 0
    }

    private enum UDFTag {
        static let anchor: UInt16 = 2
        static let partition: UInt16 = 5
        static let logicalVolume: UInt16 = 6
        static let terminator: UInt16 = 8
        static let fileSet: UInt16 = 256
        static let fileIdentifier: UInt16 = 257
        static let allocationExtent: UInt16 = 258
        static let fileEntry: UInt16 = 261
        static let extendedFileEntry: UInt16 = 266
    }

    /// Partition reference number → physical partition (nil for map types this reader doesn't handle).
    private var udfPartitions: [UDFPartition?] = []
    private var visitedNodes = Set<Int64>()

    private func readUDF() throws {
        let anchor = try sector(256)
        guard try Bytes.uint16(anchor, 0) == UDFTag.anchor else { throw ArchiveError.notAnArchive }
        let sequenceLength = Int(try Bytes.uint32(anchor, 16))
        let sequenceStart = Int64(try Bytes.uint32(anchor, 20))

        var physical: [UInt16: UDFPartition] = [:]
        var logicalVolume: [UInt8]?
        for index in 0..<min(sequenceLength / Self.sectorSize, 64) {
            let descriptor = try sector(sequenceStart + Int64(index))
            let tag = try Bytes.uint16(descriptor, 0)
            if tag == UDFTag.partition {
                let number = try Bytes.uint16(descriptor, 22)
                let start = try Bytes.uint32(descriptor, 188)
                let length = try Bytes.uint32(descriptor, 192)
                physical[number] = UDFPartition(start: Int64(start), length: Int64(length))
            } else if tag == UDFTag.logicalVolume && logicalVolume == nil {
                logicalVolume = descriptor
            } else if tag == UDFTag.terminator {
                break
            }
        }
        guard let volume = logicalVolume else { throw ArchiveError.notAnArchive }
        guard try Bytes.uint32(volume, 212) == UInt32(Self.sectorSize) else {
            throw ArchiveError.unsupported("This UDF block size")
        }

        udfPartitions = []
        let mapCount = Int(try Bytes.uint32(volume, 268))
        var position = 440
        for _ in 0..<min(mapCount, 16) {
            guard position + 6 <= volume.count else { break }
            let type = volume[position]
            let length = Int(volume[position + 1])
            guard length >= 6, position + length <= volume.count else { break }
            // Type 1 maps straight onto a physical partition. Virtual, sparable and metadata maps are not handled.
            if type == 1 {
                let number = try Bytes.uint16(volume, position + 4)
                udfPartitions.append(physical[number])
            } else {
                udfPartitions.append(nil)
            }
            position += length
        }

        let fileSetBlock = try Bytes.uint32(volume, 252)
        let fileSetPartition = try Bytes.uint16(volume, 256)
        let fileSetAddress = try udfAddress(partition: fileSetPartition, block: fileSetBlock)
        let fileSet = try file.bytes(at: fileSetAddress, count: Self.sectorSize)
        guard try Bytes.uint16(fileSet, 0) == UDFTag.fileSet else { throw ArchiveError.corrupt("invalid UDF file set") }
        visitedNodes = []
        let rootPartition = try Bytes.uint16(fileSet, 408)
        let rootBlock = try Bytes.uint32(fileSet, 404)
        try walkUDF(partition: rootPartition, block: rootBlock, prefix: "", depth: 0)
    }

    private func udfAddress(partition: UInt16, block: UInt32) throws -> Int64 {
        guard Int(partition) < udfPartitions.count, let map = udfPartitions[Int(partition)] else {
            throw ArchiveError.unsupported("This UDF partition type")
        }
        guard Int64(block) < map.length else { throw ArchiveError.corrupt("UDF block outside its partition") }
        return (map.start + Int64(block)) * Int64(Self.sectorSize)
    }

    /// Reads a (extended) file entry: type, size, timestamps and where the content lives.
    private func readUDFNode(partition: UInt16, block: UInt32) throws -> UDFNode {
        let address = try udfAddress(partition: partition, block: block)
        let descriptor = try file.bytes(at: address, count: Self.sectorSize)
        let tag = try Bytes.uint16(descriptor, 0)
        let attributesLength: Int
        let descriptorsLength: Int
        let base: Int
        let timeOffset: Int
        if tag == UDFTag.fileEntry {
            attributesLength = Int(try Bytes.uint32(descriptor, 168))
            descriptorsLength = Int(try Bytes.uint32(descriptor, 172))
            base = 176
            timeOffset = 84
        } else if tag == UDFTag.extendedFileEntry {
            attributesLength = Int(try Bytes.uint32(descriptor, 208))
            descriptorsLength = Int(try Bytes.uint32(descriptor, 212))
            base = 216
            timeOffset = 92
        } else {
            throw ArchiveError.corrupt("invalid UDF file entry")
        }
        var node = UDFNode()
        node.fileType = descriptor[16 + 11]
        node.size = try Bytes.int64(Bytes.uint64(descriptor, 56))
        node.modified = Self.udfTimestamp(descriptor, at: timeOffset)
        let allocationType = try Bytes.uint16(descriptor, 16 + 18) & 7
        let start = base + attributesLength
        guard start <= descriptor.count, descriptorsLength <= descriptor.count - start else {
            throw ArchiveError.corrupt("invalid UDF file entry")
        }
        var descriptors = Array(descriptor[start..<(start + descriptorsLength)])

        if allocationType == 3 {
            // The content sits right here, inside the descriptor.
            node.inline = Array(descriptors.prefix(Int(min(node.size, Int64(descriptors.count)))))
            return node
        }
        let step: Int
        switch allocationType {
        case 0: step = 8            // short_ad: length, block
        case 1: step = 16           // long_ad: length, block, partition, implementation use
        default: throw ArchiveError.unsupported("This UDF allocation type")
        }
        var position = 0
        var guardCount = 0
        while position + step <= descriptors.count && guardCount < 1_000_000 {
            guardCount += 1
            let raw = try Bytes.uint32(descriptors, position)
            let extentType = raw >> 30
            let length = Int64(raw & 0x3FFF_FFFF)
            let extentBlock = try Bytes.uint32(descriptors, position + 4)
            var extentPartition = partition
            if step == 16 { extentPartition = try Bytes.uint16(descriptors, position + 8) }
            position += step
            if length == 0 { break }
            if extentType == 3 {
                // The list continues in another block.
                let moreAddress = try udfAddress(partition: extentPartition, block: extentBlock)
                let more = try file.bytes(at: moreAddress, count: Self.sectorSize)
                guard try Bytes.uint16(more, 0) == UDFTag.allocationExtent else { break }
                let moreLength = Int(try Bytes.uint32(more, 20))
                guard moreLength <= more.count - 24 else { break }
                descriptors = Array(more[24..<(24 + moreLength)])
                position = 0
                continue
            }
            if extentType == 0 {
                let extentAddress = try udfAddress(partition: extentPartition, block: extentBlock)
                node.extents.append(Extent(offset: extentAddress, length: length, isRecorded: true))
            } else {
                node.extents.append(Extent(offset: 0, length: length, isRecorded: false))
            }
        }
        return node
    }

    private func walkUDF(partition: UInt16, block: UInt32, prefix: String, depth: Int) throws {
        guard depth <= ArchiveLimits.maxDirectoryDepth else { return }
        let key = (Int64(partition) << 32) | Int64(block)
        guard visitedNodes.insert(key).inserted else { return }
        let node = try readUDFNode(partition: partition, block: block)
        guard node.size <= Int64(ArchiveLimits.maxDirectoryBytes) else { throw ArchiveError.limit("directory size") }
        let directory = try contents(of: Record(extents: node.extents, inline: node.inline, size: node.size))

        var position = 0
        while position + 38 <= directory.count {
            guard try Bytes.uint16(directory, position) == UDFTag.fileIdentifier else { break }
            let characteristics = directory[position + 18]
            let identifierLength = Int(directory[position + 19])
            let childBlock = try Bytes.uint32(directory, position + 24)
            let childPartition = try Bytes.uint16(directory, position + 28)
            let implementationLength = Int(try Bytes.uint16(directory, position + 36))
            let nameStart = position + 38 + implementationLength
            guard nameStart + identifierLength <= directory.count else { break }
            let rawName = Array(directory[nameStart..<(nameStart + identifierLength)])
            position += (38 + implementationLength + identifierLength + 3) & ~3
            if (characteristics & 0x0C) != 0 || rawName.isEmpty { continue }        // deleted, or the parent link

            // OSTA compressed Unicode: 8 = one byte per character, 16 = UTF-16 big endian.
            let name: String
            if rawName[0] == 16 {
                name = String(bytes: rawName.dropFirst(), encoding: .utf16BigEndian) ?? ""
            } else {
                name = String(bytes: rawName.dropFirst(), encoding: .isoLatin1) ?? ""
            }
            guard !name.isEmpty else { continue }
            let path = Self.join(prefix, name)

            if (characteristics & 0x02) != 0 {
                _ = try addEntry(path: path, isDirectory: true, size: 0, modified: 0, isLink: false, permissions: 0,
                                 record: Record(extents: [], inline: nil, size: 0))
                try walkUDF(partition: childPartition, block: childBlock, prefix: path, depth: depth + 1)
            } else {
                let child = try readUDFNode(partition: childPartition, block: childBlock)
                let isLink = child.fileType == 12
                _ = try addEntry(path: path, isDirectory: false, size: isLink ? 0 : child.size, modified: child.modified,
                                 isLink: isLink, permissions: 0,
                                 record: Record(extents: isLink ? [] : child.extents, inline: isLink ? nil : child.inline,
                                                size: isLink ? 0 : child.size))
            }
        }
    }

    /// 12-byte UDF timestamp: zone, year, month, day, hour, minute, second, fractions.
    private static func udfTimestamp(_ bytes: [UInt8], at offset: Int) -> TimeInterval {
        guard offset + 12 <= bytes.count else { return 0 }
        let zoneWord = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        let year = Int(Int16(bitPattern: UInt16(bytes[offset + 2]) | (UInt16(bytes[offset + 3]) << 8)))
        guard year > 0 else { return 0 }
        let utc = ArchiveTime.unix(year: year, month: Int(bytes[offset + 4]), day: Int(bytes[offset + 5]),
                                   hour: Int(bytes[offset + 6]), minute: Int(bytes[offset + 7]), second: Int(bytes[offset + 8]))
        // Low 12 bits: signed minutes from UTC; -2047 means "not specified".
        var zone = Int(zoneWord & 0x0FFF)
        if zone >= 0x0800 { zone -= 0x1000 }
        if (zoneWord >> 12) != 1 || zone == -2_047 { zone = 0 }
        return utc - TimeInterval(zone * 60)
    }

    // MARK: - Content

    private func source(for record: Record) throws -> ByteSource {
        if let inline = record.inline { return MemorySource(inline) }
        var parts: [ByteSource] = []
        parts.reserveCapacity(record.extents.count)
        for extent in record.extents {
            if extent.isRecorded {
                parts.append(try FileRangeSource(file: file, offset: extent.offset, length: extent.length))
            } else {
                parts.append(ZeroSource(length: extent.length))
            }
        }
        return LimitedSource(ConcatenatedSource(parts), limit: record.size)
    }

    /// Whole content in memory; only used for directories, whose size is capped by the caller.
    private func contents(of record: Record) throws -> [UInt8] {
        if let inline = record.inline { return inline }
        let stream = try source(for: record)
        return try stream.readBytes(Int(record.size))
    }

    func extract(_ wanted: Set<Int>, password: String?, consumer: ArchiveEntryConsumer) throws {
        for index in wanted.filter({ $0 >= 0 && $0 < records.count }).sorted() {
            if consumer.isCancelled { throw ArchiveError.cancelled }
            let entry = entries[index]
            guard try consumer.begin(entryIndex: index, entry: entry) else { continue }
            if !entry.isDirectory && entry.size > 0 {
                try ByteSourceTools.pump(try source(for: records[index]), size: records[index].size, expectedCRC: nil, to: consumer)
            }
            try consumer.end(entryIndex: index, entry: entry)
        }
    }
}
