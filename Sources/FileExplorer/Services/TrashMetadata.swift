import Darwin
import Foundation

/// Persisted metadata for an item moved into the Trash by File Explorer.
struct TrashRecord: Codable, Equatable, Sendable {
    let originalName: String
    let originalLocation: String
    let deletedAt: TimeInterval
    let inode: UInt64?
    let device: UInt64?
}

/// Combined Trash metadata resolved from `.DS_Store` (`ptbN`/`ptbL`) and/or `TrashMetadataStore`.
struct TrashEntryMetadata: Equatable, Sendable {
    var originalName: String?
    var originalLocation: String?
    var deletedAt: TimeInterval?
}

/// Helpers for recognizing Trash folders and resolving original locations relative to a volume root.
enum TrashMetadata {
    /// Returns true when `path` is `~/.Trash` or `/Volumes/<vol>/.Trashes/<uid>`.
    static func isTrashDirectory(_ path: String, homeDir: String = NSHomeDirectory()) -> Bool {
        let std = PathUtils.standardized(path)
        if PathUtils.isTrash(std, homeDir: homeDir) { return true }
        return volumeRootForExternalTrash(std) != nil
    }

    /// Returns the mounted volume root for a Trash directory (`"/"` for `~/.Trash`,
    /// `"/Volumes/<name>"` for `/Volumes/<name>/.Trashes/<uid>`), or `nil` if not a Trash dir.
    static func volumeRoot(forTrashDirectory path: String, homeDir: String = NSHomeDirectory()) -> String? {
        let std = PathUtils.standardized(path)
        if PathUtils.isTrash(std, homeDir: homeDir) { return "/" }
        return volumeRootForExternalTrash(std)
    }

    /// Converts a `.DS_Store` `ptbL` value (parent folder relative to the volume root)
    /// into an absolute POSIX directory path.
    static func resolveOriginalLocation(_ ptbL: String, volumeRoot: String) -> String? {
        let trimmed = ptbL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.contains("\0") { return nil }
        if trimmed.isEmpty { return PathUtils.standardized(volumeRoot) }
        return PathUtils.standardized(PathUtils.join(volumeRoot, trimmed))
    }

    /// Validates a `.DS_Store` `ptbN` value so corrupt records can never inject path separators.
    static func sanitizedOriginalName(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw != ".", raw != "..",
              !raw.contains("/"), !raw.contains("\0") else { return nil }
        return raw
    }

    private static func volumeRootForExternalTrash(_ stdPath: String) -> String? {
        let parts = stdPath.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 4,
              parts[0] == "Volumes",
              parts[2] == ".Trashes",
              !parts[3].isEmpty,
              parts[3].allSatisfy(\.isNumber) else { return nil }
        return "/Volumes/\(parts[1])"
    }
}

/// Safe, bounds-checked reader for Apple `Bud1` `.DS_Store` files extracting Finder's
/// Put Back records (`ptbN` original filename and `ptbL` original parent directory).
enum DSStoreTrashParser {
    struct Record: Equatable, Sendable {
        var originalName: String?
        var originalLocation: String?
    }

    private static let maxVisitedNodes = 4_096
    private static let maxRecords = 200_000
    private static let maxStringCodeUnits = 4_096

    /// Reads `<trashDirectory>/.DS_Store` and returns Put Back metadata keyed by on-disk entry name.
    static func readTrashDirectory(_ trashDirectory: String, homeDir: String = NSHomeDirectory()) -> [String: Record] {
        let dsStorePath = PathUtils.join(trashDirectory, ".DS_Store")
        let volumeRoot = TrashMetadata.volumeRoot(forTrashDirectory: trashDirectory, homeDir: homeDir) ?? "/"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: dsStorePath), options: .mappedIfSafe) else {
            return [:]
        }
        return parse(data, volumeRoot: volumeRoot)
    }

    /// Parses raw `Bud1` `.DS_Store` bytes into Put Back records keyed by on-disk filename.
    /// Malformed or truncated input safely returns whatever valid records were read (or `[:]`).
    static func parse(_ data: Data, volumeRoot: String = "/") -> [String: Record] {
        let reader = BinaryReader(data)
        guard data.count >= 36,
              reader.readUInt32(at: 0) == 0x0000_0001,
              reader.readASCII(at: 4, count: 4) == "Bud1",
              let rootOffset = reader.readUInt32(at: 8),
              let rootSize = reader.readUInt32(at: 12),
              let rootOffsetCopy = reader.readUInt32(at: 16),
              rootOffset == rootOffsetCopy,
              rootSize >= 8 else { return [:] }

        let base = 4
        guard let rootStart = addChecked(base, Int(rootOffset)),
              rootStart < data.count,
              let numOffsets = reader.readUInt32(at: rootStart) else { return [:] }
        let offsetCount = Int(numOffsets)
        guard offsetCount > 0, offsetCount <= 65_536 else { return [:] }

        var pos = rootStart + 8 // skip numOffsets (4) + unknown (4)
        var offsets: [UInt32] = []
        offsets.reserveCapacity(offsetCount)
        for _ in 0..<offsetCount {
            guard let entry = reader.readUInt32(at: pos) else { return [:] }
            offsets.append(entry)
            pos += 4
        }

        let remainder = offsetCount % 256
        if remainder != 0 {
            pos += (256 - remainder) * 4
        }

        guard let numTOC = reader.readUInt32(at: pos) else { return [:] }
        pos += 4
        let tocCount = Int(numTOC)
        guard tocCount >= 0, tocCount <= 256 else { return [:] }

        var dsdbBlockID: Int?
        for _ in 0..<tocCount {
            guard let nameLen = reader.readUInt8(at: pos) else { return [:] }
            pos += 1
            guard let name = reader.readASCII(at: pos, count: Int(nameLen)) else { return [:] }
            pos += Int(nameLen)
            guard let blockID = reader.readUInt32(at: pos) else { return [:] }
            pos += 4
            if name == "DSDB" {
                dsdbBlockID = Int(blockID)
            }
        }

        guard let dsdbID = dsdbBlockID,
              let dsdbRange = blockRange(id: dsdbID, offsets: offsets, base: base, dataCount: data.count),
              dsdbRange.count >= 20,
              let rootNode = reader.readUInt32(at: dsdbRange.lowerBound) else { return [:] }

        var out: [String: Record] = [:]
        var visited = Set<Int>()
        var recordCount = 0

        func walk(nodeID: Int) {
            guard visited.count < maxVisitedNodes,
                  recordCount < maxRecords,
                  visited.insert(nodeID).inserted,
                  let range = blockRange(id: nodeID, offsets: offsets, base: base, dataCount: data.count),
                  range.count >= 8,
                  let nextOrRightChild = reader.readUInt32(at: range.lowerBound),
                  let countValue = reader.readUInt32(at: range.lowerBound + 4) else { return }

            let count = Int(countValue)
            guard count >= 0, count <= 100_000 else { return }
            var p = range.lowerBound + 8
            let end = range.upperBound

            for _ in 0..<count {
                guard recordCount < maxRecords else { return }
                if nextOrRightChild != 0 {
                    guard p + 4 <= end, let leftChild = reader.readUInt32(at: p) else { return }
                    p += 4
                    walk(nodeID: Int(leftChild))
                }
                guard let parsed = readRecord(reader: reader, at: &p, end: end) else { return }
                recordCount += 1
                if parsed.code == "ptbN", let name = TrashMetadata.sanitizedOriginalName(parsed.stringValue) {
                    out[parsed.filename, default: Record()].originalName = name
                } else if parsed.code == "ptbL", let loc = parsed.stringValue,
                          let resolved = TrashMetadata.resolveOriginalLocation(loc, volumeRoot: volumeRoot) {
                    out[parsed.filename, default: Record()].originalLocation = resolved
                }
            }

            if nextOrRightChild != 0 {
                walk(nodeID: Int(nextOrRightChild))
            }
        }

        walk(nodeID: Int(rootNode))
        return out
    }

    private struct RawRecord {
        let filename: String
        let code: String
        let stringValue: String?
    }

    private static func readRecord(reader: BinaryReader, at p: inout Int, end: Int) -> RawRecord? {
        guard p + 4 <= end, let nameLen = reader.readUInt32(at: p) else { return nil }
        let nUnits = Int(nameLen)
        guard nUnits >= 0, nUnits <= maxStringCodeUnits else { return nil }
        p += 4

        let nameBytes = nUnits * 2
        guard p + nameBytes + 8 <= end,
              let filename = reader.readUTF16BE(at: p, codeUnits: nUnits) else { return nil }
        p += nameBytes

        guard let code = reader.readASCII(at: p, count: 4),
              let dataType = reader.readASCII(at: p + 4, count: 4) else { return nil }
        p += 8

        var stringValue: String?
        switch dataType {
        case "bool":
            guard p + 1 <= end else { return nil }
            p += 1
        case "long", "shor", "type":
            guard p + 4 <= end else { return nil }
            p += 4
        case "comp", "dutc":
            guard p + 8 <= end else { return nil }
            p += 8
        case "ustr":
            guard p + 4 <= end, let ulen = reader.readUInt32(at: p) else { return nil }
            let uUnits = Int(ulen)
            guard uUnits >= 0, uUnits <= maxStringCodeUnits else { return nil }
            p += 4
            let uBytes = uUnits * 2
            guard p + uBytes <= end else { return nil }
            if code == "ptbN" || code == "ptbL" {
                stringValue = reader.readUTF16BE(at: p, codeUnits: uUnits)
            }
            p += uBytes
        case "blob":
            guard p + 4 <= end, let blen = reader.readUInt32(at: p) else { return nil }
            let bCount = Int(blen)
            guard bCount >= 0, bCount <= end - (p + 4) else { return nil }
            p += 4 + bCount
        default:
            return nil
        }

        return RawRecord(filename: filename, code: code, stringValue: stringValue)
    }

    private static func blockRange(id: Int, offsets: [UInt32], base: Int, dataCount: Int) -> Range<Int>? {
        guard id >= 0, id < offsets.count else { return nil }
        let addr = offsets[id]
        let shift = Int(addr & 0x1F)
        guard shift < 31 else { return nil }
        let size = 1 << shift
        guard let start = addChecked(base, Int(addr & ~0x1F)),
              start >= 0, size >= 0,
              start <= dataCount - size else { return nil }
        return start..<(start + size)
    }

    private static func addChecked(_ a: Int, _ b: Int) -> Int? {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? nil : sum
    }

    private struct BinaryReader {
        private let bytes: [UInt8]

        init(_ data: Data) {
            bytes = Array(data)
        }

        func readUInt8(at offset: Int) -> UInt8? {
            guard offset >= 0, offset < bytes.count else { return nil }
            return bytes[offset]
        }

        func readUInt32(at offset: Int) -> UInt32? {
            guard offset >= 0, offset <= bytes.count - 4 else { return nil }
            return (UInt32(bytes[offset]) << 24)
                | (UInt32(bytes[offset + 1]) << 16)
                | (UInt32(bytes[offset + 2]) << 8)
                | UInt32(bytes[offset + 3])
        }

        func readASCII(at offset: Int, count: Int) -> String? {
            guard offset >= 0, count >= 0, offset <= bytes.count - count else { return nil }
            return String(bytes: bytes[offset..<(offset + count)], encoding: .ascii)
        }

        func readUTF16BE(at offset: Int, codeUnits: Int) -> String? {
            let byteCount = codeUnits * 2
            guard offset >= 0, byteCount >= 0, offset <= bytes.count - byteCount else { return nil }
            return String(bytes: bytes[offset..<(offset + byteCount)], encoding: .utf16BigEndian)
        }
    }
}

/// Thread-safe persistent metadata store for trashed items, backing up macOS `.DS_Store`
/// so original filenames, original locations, and deletion dates are always available
/// immediately after File Explorer moves items to the Trash.
final class TrashMetadataStore: @unchecked Sendable {
    static let shared = TrashMetadataStore()

    private let backing: ResilientConfigStore<[String: TrashRecord]>
    private let lock = NSLock()
    private var records: [String: TrashRecord]

    init(store: ResilientConfigStore<[String: TrashRecord]> = ResilientConfigStore(baseName: "trash-metadata")) {
        self.backing = store
        self.records = store.load(defaultValue: { [:] })
    }

    func record(trashPath: String, originalPath: String, deletedAt: TimeInterval = Date().timeIntervalSince1970) {
        recordBatch([(trashPath: trashPath, originalPath: originalPath, deletedAt: deletedAt)])
    }

    func recordBatch(_ entries: [(trashPath: String, originalPath: String, deletedAt: TimeInterval)]) {
        guard !entries.isEmpty else { return }
        var snapshot: [String: TrashRecord]?
        lock.lock()
        for entry in entries {
            let key = PathUtils.standardized(entry.trashPath)
            let origName = PathUtils.basename(entry.originalPath)
            let origLoc = PathUtils.standardized(PathUtils.parent(entry.originalPath))
            guard let safeName = TrashMetadata.sanitizedOriginalName(origName) else { continue }
            var st = stat()
            let hasStat = lstat(key, &st) == 0
            records[key] = TrashRecord(
                originalName: safeName,
                originalLocation: origLoc,
                deletedAt: entry.deletedAt,
                inode: hasStat ? UInt64(st.st_ino) : nil,
                device: hasStat ? UInt64(st.st_dev) : nil
            )
        }
        snapshot = records
        lock.unlock()
        if let snapshot { backing.saveAsync(snapshot) }
    }

    func remove(paths: [String]) {
        guard !paths.isEmpty else { return }
        var changed = false
        var snapshot: [String: TrashRecord]?
        lock.lock()
        for path in paths {
            let key = PathUtils.standardized(path)
            if records.removeValue(forKey: key) != nil { changed = true }
        }
        if changed { snapshot = records }
        lock.unlock()
        if let snapshot { backing.saveAsync(snapshot) }
    }

    func removeAll(under trashDirectories: [String]) {
        guard !trashDirectories.isEmpty else { return }
        let roots = trashDirectories.map(PathUtils.standardized)
        var changed = false
        var snapshot: [String: TrashRecord]?
        lock.lock()
        for key in Array(records.keys) {
            if roots.contains(where: { PathUtils.isInside(key, root: $0) }) {
                records.removeValue(forKey: key)
                changed = true
            }
        }
        if changed { snapshot = records }
        lock.unlock()
        if let snapshot { backing.saveAsync(snapshot) }
    }

    func storedRecord(for trashPath: String) -> TrashRecord? {
        let key = PathUtils.standardized(trashPath)
        let candidate: TrashRecord?
        lock.lock()
        candidate = records[key]
        lock.unlock()
        guard let candidate, Self.matchesDiskIdentity(candidate, at: key) else { return nil }
        return candidate
    }

    /// Loads combined metadata for every entry in `trashDirectory`, keyed by on-disk filename,
    /// preferring Finder's authoritative `.DS_Store` values and falling back to non-stale local records.
    func readMetadata(in trashDirectory: String, homeDir: String = NSHomeDirectory()) -> [String: TrashEntryMetadata] {
        let dir = PathUtils.standardized(trashDirectory)
        let dsRecords = DSStoreTrashParser.readTrashDirectory(dir, homeDir: homeDir)

        var localSnapshot: [String: TrashRecord] = [:]
        lock.lock()
        for (key, value) in records where PathUtils.parent(key) == dir {
            localSnapshot[key] = value
        }
        lock.unlock()

        var merged: [String: TrashEntryMetadata] = [:]
        merged.reserveCapacity(max(dsRecords.count, localSnapshot.count))

        for (diskName, ds) in dsRecords {
            merged[diskName] = TrashEntryMetadata(
                originalName: ds.originalName,
                originalLocation: ds.originalLocation,
                deletedAt: nil
            )
        }

        for (key, rec) in localSnapshot {
            guard Self.matchesDiskIdentity(rec, at: key) else { continue }
            let diskName = PathUtils.basename(key)
            let matchedKey = Self.lookupKey(diskName, in: merged) ?? diskName
            var entry = merged[matchedKey] ?? TrashEntryMetadata()
            if entry.originalName == nil { entry.originalName = rec.originalName }
            if entry.originalLocation == nil { entry.originalLocation = rec.originalLocation }
            if entry.deletedAt == nil { entry.deletedAt = rec.deletedAt }
            merged[matchedKey] = entry
        }

        return merged
    }

    /// Resolves metadata for a single direct child of a Trash directory.
    func metadata(forItemAt path: String, homeDir: String = NSHomeDirectory()) -> TrashEntryMetadata? {
        let std = PathUtils.standardized(path)
        let dir = PathUtils.parent(std)
        guard TrashMetadata.isTrashDirectory(dir, homeDir: homeDir) else { return nil }
        let dsRecords = DSStoreTrashParser.readTrashDirectory(dir, homeDir: homeDir)
        let diskName = PathUtils.basename(std)
        let ds = Self.lookup(diskName, in: dsRecords)
        let rec = storedRecord(for: std)
        guard ds != nil || rec != nil else { return nil }
        return TrashEntryMetadata(
            originalName: ds?.originalName ?? rec?.originalName,
            originalLocation: ds?.originalLocation ?? rec?.originalLocation,
            deletedAt: rec?.deletedAt
        )
    }

    /// Looks up `diskName` with NFC fallback because macOS may store NFD/NFC variants in `.DS_Store`.
    static func lookup<T>(_ diskName: String, in map: [String: T]) -> T? {
        guard let key = lookupKey(diskName, in: map) else { return nil }
        return map[key]
    }

    private static func lookupKey<T>(_ diskName: String, in map: [String: T]) -> String? {
        if map[diskName] != nil { return diskName }
        let nfc = diskName.precomposedStringWithCanonicalMapping
        if nfc != diskName, map[nfc] != nil { return nfc }
        let nfd = diskName.decomposedStringWithCanonicalMapping
        if nfd != diskName, map[nfd] != nil { return nfd }
        return map.keys.first { $0.precomposedStringWithCanonicalMapping == nfc }
    }

    func waitForPendingWrites() {
        backing.waitForPendingWrites()
    }

    private static func matchesDiskIdentity(_ record: TrashRecord, at path: String) -> Bool {
        guard let expectedInode = record.inode else { return true }
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        if UInt64(st.st_ino) != expectedInode { return false }
        if let expectedDevice = record.device, UInt64(st.st_dev) != expectedDevice { return false }
        return true
    }
}
