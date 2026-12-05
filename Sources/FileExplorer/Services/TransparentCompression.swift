import Darwin
import Foundation
import zlib

/// Transparent ("in place") file compression: the macOS counterpart of NTFS compression.
///
/// A compressed file keeps its name, size and content for every app; the file system
/// (APFS / HFS+) stores the bytes compressed and decompresses them on read. This writes the
/// same on-disk format as `ditto --hfsCompression` and afsctool: zlib in 64 KiB blocks, kept
/// either inside the `com.apple.decmpfs` attribute (type 3) or in the resource fork (type 4).
/// Everything runs in this process; no external tool is involved.
///
/// Safety model: the original file is never modified. A replacement is built next to it,
/// read back through the file system and compared byte for byte, its metadata checked,
/// flushed to disk, and only then renamed over the original (an atomic step). Whenever a
/// file cannot be carried over exactly (hard links, access control lists, protected
/// attributes, ...) it is skipped and left as it was.
enum TransparentCompression {
    enum Action: Sendable {
        case compress
        case decompress
    }

    /// Why a file was left as it was. None of these is an error.
    enum SkipReason: Sendable, Equatable {
        case notRegularFile
        case alreadyInWantedState
        case empty
        case tooLarge
        case hardLinked
        case protected
        case cloudManaged
        case unsupportedVolume
        case hasResourceFork
        case hasAccessControlList
        case protectedAttributes
        case notCompressible
        case noSaving
    }

    enum FileOutcome: Sendable, Equatable {
        /// On-disk bytes before and after.
        case changed(bytesBefore: Int64, bytesAfter: Int64)
        case skipped(SkipReason)
        case failed(String)
        case cancelled
    }

    struct Summary: Sendable, Equatable {
        var changed = 0
        var skipped = 0
        var failed = 0
        var bytesBefore: Int64 = 0
        var bytesAfter: Int64 = 0
        /// File name and reason of the first failure, for the status message.
        var firstFailure: String?
        var wasCancelled = false

        var bytesSaved: Int64 { bytesBefore - bytesAfter }
    }

    // MARK: - Detection (used while listing folders)

    /// Attribute this app puts on a folder it compressed, so the folder can be shown as
    /// compressed. macOS itself has no "compressed folder" state.
    static let folderMarkerName = "com.fileexplorer.compressed"

    /// One `lstat`: is this file stored compressed by the file system?
    static func isCompressedFile(_ fileSystemPath: UnsafePointer<CChar>) -> Bool {
        var info = stat()
        return lstat(fileSystemPath, &info) == 0 && info.st_flags & Flags.compressed != 0
    }

    static func isMarkedFolder(_ fileSystemPath: UnsafePointer<CChar>) -> Bool {
        getxattr(fileSystemPath, folderMarkerName, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    // MARK: - Running over a selection

    private static let maxWorkers = 6

    /// Compresses or decompresses every regular file under `roots` (folders are walked
    /// recursively, links are not followed). Blocks until done; call it off the main thread.
    static func run(_ action: Action, roots: [String], cancellation: ArchiveCancellation,
                    progress: (@Sendable (OpProgress) -> Void)?) -> Summary {
        let kind: OpKind = action == .compress ? .compress : .decompress
        let reporter = ProgressThrottle(progress)
        // Counted first (names only) so memory stays flat however large the tree is.
        let total = max(1, countFiles(in: roots, cancellation: cancellation))
        reporter.report(OpProgress(op: kind, done: 0, total: total, name: ""))

        let feeder = FileFeeder(roots: roots)
        let context = RunContext()
        let tally = Tally()
        let workers = max(1, min(ProcessInfo.processInfo.activeProcessorCount, maxWorkers))
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            let scratch = Scratch()
            while !cancellation.isCancelled, let path = feeder.next() {
                let outcome = rewriteFile(at: path, action: action, scratch: scratch, context: context,
                                          cancellation: cancellation)
                let name = (path as NSString).lastPathComponent
                let done = tally.record(outcome, name: name)
                reporter.report(OpProgress(op: kind, done: min(done, total - 1), total: total, name: name))
            }
        }

        context.restoreDirectoryTimes()
        var summary = tally.summary
        summary.wasCancelled = cancellation.isCancelled
        if !summary.wasCancelled { markFolders(under: roots, compressed: action == .compress) }
        reporter.report(OpProgress(op: kind, done: total, total: total, name: ""))
        return summary
    }

    /// Compresses or decompresses one file. Never throws: the result says what happened.
    static func rewriteFile(at path: String, action: Action, scratch: Scratch = Scratch(),
                            context: RunContext = RunContext(),
                            cancellation: ArchiveCancellation? = nil) -> FileOutcome {
        do {
            return try rewrite(path, action, scratch, context, cancellation)
        } catch let stop as Stop {
            switch stop {
            case .skip(let reason): return .skipped(reason)
            case .fail(let message): return .failed(message)
            case .cancelled: return .cancelled
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - On-disk format

    /// Layout of the decmpfs attribute and the zlib resource fork (little-endian unless noted).
    enum Layout {
        static let blockSize = 0x10000
        static let attributeName = "com.apple.decmpfs"
        static let resourceForkName = "com.apple.ResourceFork"
        /// 'cmpf'
        static let magic: UInt32 = 0x636D_7066
        static let typeInline: UInt32 = 3
        static let typeResourceFork: UInt32 = 4
        static let attributeHeaderSize = 16
        /// Largest decmpfs attribute the file system accepts (header included).
        static let maxAttributeSize = 3802
        /// Resource fork: 0x100 bytes of classic header, a 4-byte data length, then the block table.
        static let forkDataOffset = 0x100
        static let blockTableOffset = 0x104
        static let trailerSize = 50
        /// First byte of a block stored without compression.
        static let rawBlockMarker: UInt8 = 0xFF
        static let zlibLevel: Int32 = 5
        /// Compressed bytes are written to the fork in batches of about this size.
        static let flushThreshold = 1 << 20
        /// After this many blocks a file that has not shrunk below `worthwhilePercent` is abandoned.
        static let sampleBlocks = 4
        static let worthwhilePercent = 95
        static let allocationUnit: Int64 = 4096

        /// Resource map that closes the fork: one resource of type 'cmpf'.
        static let trailer: [UInt8] = {
            var bytes = [UInt8](repeating: 0, count: 24)
            bytes += [0x00, 0x1C, 0x00, 0x32, 0x00, 0x00]
            bytes += [0x63, 0x6D, 0x70, 0x66]
            bytes += [0x00, 0x00, 0x00, 0x0A]
            bytes += [0x00, 0x01, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00]
            bytes += [0x00, 0x00, 0x00, 0x00]
            return bytes
        }()

        static func blockCount(forSize size: Int64) -> Int {
            Int((size + Int64(blockSize) - 1) / Int64(blockSize))
        }

        /// The 16-byte header of the decmpfs attribute.
        static func attributeHeader(type: UInt32, uncompressedSize: UInt64) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: attributeHeaderSize)
            put(magic, littleEndianAt: 0, in: &bytes)
            put(type, littleEndianAt: 4, in: &bytes)
            put(UInt32(truncatingIfNeeded: uncompressedSize), littleEndianAt: 8, in: &bytes)
            put(UInt32(truncatingIfNeeded: uncompressedSize >> 32), littleEndianAt: 12, in: &bytes)
            return bytes
        }

        /// The first 0x104 bytes of the fork. `trailerOffset` is where the resource map starts.
        static func forkHeader(trailerOffset: Int) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: blockTableOffset)
            put(UInt32(forkDataOffset), bigEndianAt: 0, in: &bytes)
            put(UInt32(trailerOffset), bigEndianAt: 4, in: &bytes)
            put(UInt32(trailerOffset - forkDataOffset), bigEndianAt: 8, in: &bytes)
            put(UInt32(trailerSize), bigEndianAt: 12, in: &bytes)
            put(UInt32(trailerOffset - blockTableOffset), bigEndianAt: forkDataOffset, in: &bytes)
            return bytes
        }

        static func put(_ value: UInt32, littleEndianAt offset: Int, in bytes: inout [UInt8]) {
            bytes[offset] = UInt8(truncatingIfNeeded: value)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
            bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
            bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
        }

        static func put(_ value: UInt32, bigEndianAt offset: Int, in bytes: inout [UInt8]) {
            bytes[offset] = UInt8(truncatingIfNeeded: value >> 24)
            bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
            bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
            bytes[offset + 3] = UInt8(truncatingIfNeeded: value)
        }

        static func roundedToAllocation(_ bytes: Int64) -> Int64 {
            (bytes + allocationUnit - 1) / allocationUnit * allocationUnit
        }
    }

    /// BSD file flags, spelled out so the code does not depend on which SDK defines them.
    private enum Flags {
        /// UF_COMPRESSED
        static let compressed: UInt32 = 0x0000_0020
        /// Immutable, append-only, data-vault, restricted (SIP), no-unlink and dataless
        /// (cloud placeholder) files are never touched.
        static let untouchable: UInt32 = 0x0000_0002 | 0x0000_0004 | 0x0000_0080
            | 0x0002_0000 | 0x0004_0000 | 0x0008_0000 | 0x0010_0000 | 0x4000_0000
    }

    /// Attributes the system maintains itself. They cannot always be written by an app, so
    /// they are copied when possible and otherwise left to the system.
    private static let systemManagedAttributes: Set<String> = ["com.apple.provenance", "com.apple.macl"]
    private static let compressionAttributes: Set<String> = [Layout.attributeName, Layout.resourceForkName]
    private static let maxAttributeBytes = 64 << 20
    private static let temporarySuffix = ".fe-rewrite"
    private static let cloudFolders = ["/Library/Mobile Documents/", "/Library/CloudStorage/"]

    private enum Stop: Error {
        case skip(SkipReason)
        case fail(String)
        case cancelled
    }

    // MARK: - One file

    private static func rewrite(_ path: String, _ action: Action, _ scratch: Scratch, _ context: RunContext,
                                _ cancellation: ArchiveCancellation?) throws -> FileOutcome {
        // Cloud-synced files would be uploaded again, and the provider may undo the change.
        guard !cloudFolders.contains(where: { path.contains($0) }) else { throw Stop.skip(.cloudManaged) }

        let source = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else {
            if errno == ELOOP { throw Stop.skip(.notRegularFile) }
            throw Stop.fail(systemMessage("Cannot open the file"))
        }
        defer { close(source) }

        var info = stat()
        guard fstat(source, &info) == 0 else { throw Stop.fail(systemMessage("Cannot read file information")) }
        try checkEligibility(info, action: action, source: source, path: path, context: context)

        let directory = (path as NSString).deletingLastPathComponent
        context.rememberTimes(ofDirectory: directory)
        let replacementPath = directory + "/." + UUID().uuidString + temporarySuffix
        let replacement = open(replacementPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard replacement >= 0 else { throw Stop.fail(systemMessage("Cannot create a file in this folder")) }
        var committed = false
        defer {
            close(replacement)
            if !committed { unlink(replacementPath) }
        }

        let bytesBefore = Int64(info.st_blocks) * 512
        let bytesAfter: Int64
        let wantedFlags: UInt32
        switch action {
        case .compress:
            let stored = try writeCompressed(from: source, size: info.st_size, to: replacement,
                                             replacementPath: replacementPath, scratch: scratch,
                                             cancellation: cancellation)
            bytesAfter = Layout.roundedToAllocation(stored)
            guard bytesAfter < bytesBefore else { throw Stop.skip(.noSaving) }
            wantedFlags = info.st_flags | Flags.compressed
        case .decompress:
            try copyContent(from: source, to: replacement, size: info.st_size, scratch: scratch,
                            cancellation: cancellation)
            bytesAfter = Layout.roundedToAllocation(info.st_size)
            wantedFlags = info.st_flags & ~Flags.compressed
        }

        try applyMetadata(from: source, info: info, to: replacement, flags: wantedFlags)
        try verifyContent(source: source, replacementPath: replacementPath, size: info.st_size,
                          scratch: scratch, cancellation: cancellation)
        // Nothing replaces the original until the replacement is on disk.
        guard fsync(replacement) == 0 else { throw Stop.fail(systemMessage("Cannot flush the new file")) }
        try applyTimes(info, to: replacement)
        try verifyMetadata(original: info, source: source, replacement: replacement, wantedFlags: wantedFlags)
        try confirmUnchanged(path: path, source: source, info: info)

        guard rename(replacementPath, path) == 0 else { throw Stop.fail(systemMessage("Cannot replace the file")) }
        committed = true
        return .changed(bytesBefore: bytesBefore, bytesAfter: bytesAfter)
    }

    private static func checkEligibility(_ info: stat, action: Action, source: Int32, path: String,
                                         context: RunContext) throws {
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw Stop.skip(.notRegularFile) }
        // Replacing one name of a hard-linked file would split it from its other names.
        guard info.st_nlink == 1 else { throw Stop.skip(.hardLinked) }
        guard info.st_flags & Flags.untouchable == 0 else { throw Stop.skip(.protected) }

        let isCompressed = info.st_flags & Flags.compressed != 0
        switch action {
        case .compress:
            guard !isCompressed else { throw Stop.skip(.alreadyInWantedState) }
            guard info.st_size > 0, info.st_blocks > 0 else { throw Stop.skip(.empty) }
            // Offsets inside the resource fork are 32-bit.
            let blocks = Int64(Layout.blockCount(forSize: info.st_size))
            guard info.st_size + 0x13A + blocks * 9 <= Int64(UInt32.max) else { throw Stop.skip(.tooLarge) }
            guard context.volumeSupportsCompression(device: info.st_dev, path: path) else {
                throw Stop.skip(.unsupportedVolume)
            }
            // The compressed data lives in the resource fork, so an existing one cannot be kept.
            guard !hasAttribute(source, Layout.resourceForkName), !hasAttribute(source, Layout.attributeName) else {
                throw Stop.skip(.hasResourceFork)
            }
        case .decompress:
            guard isCompressed else { throw Stop.skip(.alreadyInWantedState) }
        }
        guard !hasAccessControlList(source) else { throw Stop.skip(.hasAccessControlList) }
    }

    // MARK: - Content

    /// Writes the compressed form of `source` onto `replacement` (whose data fork stays empty).
    /// Returns the bytes it occupies in the resource fork, or 0 when it fits in the attribute.
    private static func writeCompressed(from source: Int32, size: Int64, to replacement: Int32,
                                        replacementPath: String, scratch: Scratch,
                                        cancellation: ArchiveCancellation?) throws -> Int64 {
        let blockCount = Layout.blockCount(forSize: size)
        var table = [UInt8](repeating: 0, count: 4 + blockCount * 8)
        Layout.put(UInt32(blockCount), littleEndianAt: 0, in: &table)

        let dataStart = Layout.blockTableOffset + table.count
        var forkLength = 0           // bytes already written to the fork
        var nextBlockOffset = dataStart
        var remaining = size
        var consumed = 0
        var emitted = 0
        scratch.pending.removeAll(keepingCapacity: true)

        for index in 0..<blockCount {
            if cancellation?.isCancelled == true { throw Stop.cancelled }
            let wanted = Int(min(Int64(Layout.blockSize), remaining))
            try readExactly(source, into: scratch.input, count: wanted)
            remaining -= Int64(wanted)

            var produced = uLongf(scratch.outputCapacity)
            guard compress2(scratch.output, &produced, scratch.input, uLong(wanted), Layout.zlibLevel) == Z_OK else {
                throw Stop.fail("A block could not be compressed.")
            }
            var blockLength = Int(produced)
            if blockLength > wanted {
                // Only a short last block may be stored as is. A full block that does not
                // shrink means the file is not worth compressing.
                guard wanted < Layout.blockSize else { throw Stop.skip(.notCompressible) }
                scratch.output[0] = Layout.rawBlockMarker
                memcpy(scratch.output + 1, scratch.input, wanted)
                blockLength = wanted + 1
            }

            if blockCount == 1, Layout.attributeHeaderSize + blockLength <= Layout.maxAttributeSize {
                var attribute = Layout.attributeHeader(type: Layout.typeInline, uncompressedSize: UInt64(size))
                attribute.append(contentsOf: UnsafeBufferPointer(start: scratch.output, count: blockLength))
                try setAttribute(replacement, Layout.attributeName, attribute, position: 0, options: XATTR_CREATE)
                return 0
            }

            consumed += wanted
            emitted += blockLength
            if index == Layout.sampleBlocks - 1, blockCount > Layout.sampleBlocks,
               emitted * 100 > consumed * Layout.worthwhilePercent {
                throw Stop.skip(.notCompressible)
            }

            if forkLength == 0 {
                // Creates the fork with room for the header and table, which are filled in last.
                try setAttribute(replacement, Layout.resourceForkName, [UInt8](repeating: 0, count: dataStart),
                                 position: 0, options: 0)
                forkLength = dataStart
            }
            Layout.put(UInt32(nextBlockOffset - Layout.blockTableOffset), littleEndianAt: 4 + index * 8, in: &table)
            Layout.put(UInt32(blockLength), littleEndianAt: 8 + index * 8, in: &table)
            scratch.pending.append(contentsOf: UnsafeBufferPointer(start: scratch.output, count: blockLength))
            nextBlockOffset += blockLength
            guard nextBlockOffset + Layout.trailerSize <= Int(UInt32.max) else { throw Stop.skip(.tooLarge) }

            if scratch.pending.count >= Layout.flushThreshold {
                try setAttribute(replacement, Layout.resourceForkName, scratch.pending, position: forkLength, options: 0)
                forkLength += scratch.pending.count
                scratch.pending.removeAll(keepingCapacity: true)
            }
        }

        scratch.pending.append(contentsOf: Layout.trailer)
        try setAttribute(replacement, Layout.resourceForkName, scratch.pending, position: forkLength, options: 0)
        scratch.pending.removeAll(keepingCapacity: true)

        var head = Layout.forkHeader(trailerOffset: nextBlockOffset)
        head.append(contentsOf: table)
        try setAttribute(replacement, Layout.resourceForkName, head, position: 0, options: 0)
        flushResourceFork(ofFileAt: replacementPath)

        let attribute = Layout.attributeHeader(type: Layout.typeResourceFork, uncompressedSize: UInt64(size))
        try setAttribute(replacement, Layout.attributeName, attribute, position: 0, options: XATTR_CREATE)
        return Int64(nextBlockOffset + Layout.trailerSize)
    }

    /// Plain copy; reading a compressed file already yields its original bytes.
    private static func copyContent(from source: Int32, to replacement: Int32, size: Int64, scratch: Scratch,
                                    cancellation: ArchiveCancellation?) throws {
        var copied: Int64 = 0
        while true {
            if cancellation?.isCancelled == true { throw Stop.cancelled }
            let count = try readUpTo(source, into: scratch.input, count: Layout.blockSize)
            if count == 0 { break }
            try writeAll(replacement, scratch.input, count: count)
            copied += Int64(count)
        }
        guard copied == size else { throw Stop.fail("The file changed while it was being read.") }
    }

    /// Reads the replacement back through the file system and compares it with the original.
    private static func verifyContent(source: Int32, replacementPath: String, size: Int64, scratch: Scratch,
                                      cancellation: ArchiveCancellation?) throws {
        guard lseek(source, 0, SEEK_SET) == 0 else { throw Stop.fail(systemMessage("Cannot re-read the file")) }
        let replacement = open(replacementPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard replacement >= 0 else { throw Stop.fail(systemMessage("Cannot read the new file back")) }
        defer { close(replacement) }

        var info = stat()
        guard fstat(replacement, &info) == 0, info.st_size == size else {
            throw Stop.fail("The new file does not have the original size.")
        }
        var compared: Int64 = 0
        while true {
            if cancellation?.isCancelled == true { throw Stop.cancelled }
            let fromSource = try readUpTo(source, into: scratch.input, count: Layout.blockSize)
            let fromReplacement = try readUpTo(replacement, into: scratch.check, count: Layout.blockSize)
            guard fromSource == fromReplacement, memcmp(scratch.input, scratch.check, fromSource) == 0 else {
                throw Stop.fail("The new file did not read back identically, so the original was kept.")
            }
            if fromSource == 0 { break }
            compared += Int64(fromSource)
        }
        guard compared == size else { throw Stop.fail("The file changed while it was being processed.") }
    }

    // MARK: - Metadata

    /// Extended attributes, owner, permissions and flags. Times are applied later because
    /// reading the replacement back changes its access time.
    private static func applyMetadata(from source: Int32, info: stat, to replacement: Int32, flags: UInt32) throws {
        try copyAttributes(from: source, to: replacement)
        // A new file can inherit an access control list from its folder; the original had none.
        guard !hasAccessControlList(replacement) else { throw Stop.skip(.hasAccessControlList) }

        var created = stat()
        guard fstat(replacement, &created) == 0 else { throw Stop.fail(systemMessage("Cannot read file information")) }
        if created.st_uid != info.st_uid || created.st_gid != info.st_gid {
            guard fchown(replacement, info.st_uid, info.st_gid) == 0 else { throw Stop.skip(.protectedAttributes) }
        }
        guard fchmod(replacement, info.st_mode & 0o7777) == 0 else {
            throw Stop.fail(systemMessage("Cannot set permissions"))
        }
        guard fchflags(replacement, flags) == 0 else { throw Stop.skip(.protected) }
    }

    private static func copyAttributes(from source: Int32, to replacement: Int32) throws {
        for name in try attributeNames(of: source) where !compressionAttributes.contains(name) {
            let size = fgetxattr(source, name, nil, 0, 0, 0)
            guard size >= 0, size <= maxAttributeBytes else { throw Stop.skip(.protectedAttributes) }
            var value = [UInt8](repeating: 0, count: size)
            let read = value.withUnsafeMutableBytes { fgetxattr(source, name, $0.baseAddress, size, 0, 0) }
            guard read == size else { throw Stop.fail("An attribute changed while it was being copied.") }
            let status = value.withUnsafeBytes { fsetxattr(replacement, name, $0.baseAddress, size, 0, 0) }
            if status != 0 && !systemManagedAttributes.contains(name) { throw Stop.skip(.protectedAttributes) }
        }
    }

    /// Names of the extended attributes as normally listed (compression attributes are hidden
    /// by the system once a file is flagged compressed).
    private static func attributeNames(of descriptor: Int32) throws -> [String] {
        let size = flistxattr(descriptor, nil, 0, 0)
        guard size > 0 else {
            if size < 0 && errno != ENOTSUP { throw Stop.fail(systemMessage("Cannot list attributes")) }
            return []
        }
        var buffer = [CChar](repeating: 0, count: size)
        let length = flistxattr(descriptor, &buffer, size, 0)
        guard length >= 0 else { throw Stop.fail(systemMessage("Cannot list attributes")) }

        var names: [String] = []
        var start = 0
        while start < length {
            var end = start
            while end < length && buffer[end] != 0 { end += 1 }
            names.append(String(decoding: buffer[start..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self))
            start = end + 1
        }
        return names
    }

    private static func applyTimes(_ info: stat, to replacement: Int32) throws {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_ACCTIME)
        // Packed in the order of the attribute bits: creation, modification, access.
        var times = (info.st_birthtimespec, info.st_mtimespec, info.st_atimespec)
        let size = MemoryLayout.size(ofValue: times)
        let status = withUnsafeMutablePointer(to: &times) { fsetattrlist(replacement, &attributes, $0, size, 0) }
        guard status == 0 else { throw Stop.fail(systemMessage("Cannot set dates")) }
    }

    /// The replacement must match the original in everything a user or app can see.
    private static func verifyMetadata(original: stat, source: Int32, replacement: Int32, wantedFlags: UInt32) throws {
        var now = stat()
        guard fstat(replacement, &now) == 0 else { throw Stop.fail(systemMessage("Cannot read file information")) }
        // A compressed file reports its original size; if the system rejected the format the flag is gone.
        guard now.st_flags == wantedFlags, now.st_size == original.st_size else {
            throw Stop.fail("The file system did not accept the new file.")
        }
        let sameOwner = now.st_uid == original.st_uid && now.st_gid == original.st_gid
        let samePermissions = (now.st_mode & 0o7777) == (original.st_mode & 0o7777)
        let sameDates = isSameTime(now.st_mtimespec, original.st_mtimespec)
            && isSameTime(now.st_birthtimespec, original.st_birthtimespec)
        guard sameOwner, samePermissions, sameDates else { throw Stop.skip(.protectedAttributes) }

        let ignored = compressionAttributes.union(systemManagedAttributes)
        let before = try Set(attributeNames(of: source)).subtracting(ignored)
        let after = try Set(attributeNames(of: replacement)).subtracting(ignored)
        guard before == after else { throw Stop.skip(.protectedAttributes) }
    }

    /// The original must still be the file that was read, untouched since.
    private static func confirmUnchanged(path: String, source: Int32, info: stat) throws {
        var now = stat()
        guard fstat(source, &now) == 0, now.st_size == info.st_size, isSameTime(now.st_mtimespec, info.st_mtimespec) else {
            throw Stop.fail("The file changed while it was being processed.")
        }
        var atPath = stat()
        guard lstat(path, &atPath) == 0, atPath.st_dev == info.st_dev, atPath.st_ino == info.st_ino else {
            throw Stop.fail("The file was replaced while it was being processed.")
        }
    }

    // MARK: - Small system helpers

    private static func isSameTime(_ a: timespec, _ b: timespec) -> Bool {
        a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec
    }

    private static func hasAttribute(_ descriptor: Int32, _ name: String) -> Bool {
        fgetxattr(descriptor, name, nil, 0, 0, XATTR_SHOWCOMPRESSION) >= 0
    }

    private static func hasAccessControlList(_ descriptor: Int32) -> Bool {
        guard let list = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return false }
        acl_free(UnsafeMutableRawPointer(list))
        return true
    }

    private static func setAttribute(_ descriptor: Int32, _ name: String, _ bytes: [UInt8], position: Int,
                                     options: Int32) throws {
        let status = bytes.withUnsafeBytes {
            fsetxattr(descriptor, name, $0.baseAddress, $0.count, UInt32(position), options)
        }
        guard status == 0 else { throw Stop.fail(systemMessage("Cannot write compressed data")) }
    }

    /// The resource fork is its own stream; flush it too before the file is put in place.
    /// Must run before the file is flagged compressed, which hides the fork.
    private static func flushResourceFork(ofFileAt path: String) {
        let fork = open(path + "/..namedfork/rsrc", O_RDONLY | O_CLOEXEC)
        guard fork >= 0 else { return }
        fsync(fork)
        close(fork)
    }

    private static func readExactly(_ descriptor: Int32, into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws {
        guard try readUpTo(descriptor, into: buffer, count: count) == count else {
            throw Stop.fail("The file changed while it was being read.")
        }
    }

    /// Reads until `count` bytes or the end of the file; returns the bytes read.
    private static func readUpTo(_ descriptor: Int32, into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        var filled = 0
        while filled < count {
            let got = read(descriptor, buffer + filled, count - filled)
            if got > 0 {
                filled += got
            } else if got == 0 {
                break
            } else if errno != EINTR {
                throw Stop.fail(systemMessage("Cannot read the file"))
            }
        }
        return filled
    }

    private static func writeAll(_ descriptor: Int32, _ buffer: UnsafeMutablePointer<UInt8>, count: Int) throws {
        var written = 0
        while written < count {
            let put = write(descriptor, buffer + written, count - written)
            if put > 0 {
                written += put
            } else if put == 0 || errno != EINTR {
                throw Stop.fail(systemMessage("Cannot write the new file"))
            }
        }
    }

    /// "<what>: <system reason>". Never includes a path.
    private static func systemMessage(_ what: String) -> String {
        "\(what): \(String(cString: strerror(errno)))."
    }

    // MARK: - Folder markers

    private static func markFolders(under roots: [String], compressed: Bool) {
        for root in roots {
            var info = stat()
            guard lstat(root, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { continue }
            setMarker(onFolder: root, compressed: compressed)
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
            let keySet = Set(keys)
            guard let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: root, isDirectory: true), includingPropertiesForKeys: keys,
                options: [], errorHandler: { _, _ in true }) else { continue }
            while let url = enumerator.nextObject() as? URL {
                let values = try? url.resourceValues(forKeys: keySet)
                if values?.isDirectory == true, values?.isSymbolicLink != true {
                    setMarker(onFolder: url.path, compressed: compressed)
                }
            }
        }
    }

    private static func setMarker(onFolder path: String, compressed: Bool) {
        if compressed {
            var value: UInt8 = 1
            _ = setxattr(path, folderMarkerName, &value, 1, 0, XATTR_NOFOLLOW)
        } else {
            _ = removexattr(path, folderMarkerName, XATTR_NOFOLLOW)
        }
    }

    // MARK: - Shared state of one run

    private static func countFiles(in roots: [String], cancellation: ArchiveCancellation) -> Int {
        let feeder = FileFeeder(roots: roots)
        var count = 0
        while !cancellation.isCancelled, feeder.next() != nil { count += 1 }
        return count
    }

    /// Per-worker buffers, allocated once and reused for every file.
    final class Scratch {
        let input: UnsafeMutablePointer<UInt8>
        let output: UnsafeMutablePointer<UInt8>
        let check: UnsafeMutablePointer<UInt8>
        /// Room for zlib's worst case on one block, and for a raw block with its marker.
        let outputCapacity = Layout.blockSize + 1024
        /// Compressed blocks waiting to be written to the fork.
        var pending: [UInt8] = []

        init() {
            input = .allocate(capacity: Layout.blockSize)
            output = .allocate(capacity: Layout.blockSize + 1024)
            check = .allocate(capacity: Layout.blockSize)
            pending.reserveCapacity(Layout.flushThreshold + Layout.blockSize + 1024)
        }

        deinit {
            input.deallocate()
            output.deallocate()
            check.deallocate()
        }
    }

    /// What workers share: which volumes can hold compressed files, and the dates of the
    /// folders they touch (replacing a file changes its folder's "Date modified").
    final class RunContext: @unchecked Sendable {
        private let lock = NSLock()
        private var volumeSupport: [dev_t: Bool] = [:]
        private var folderTimes: [String: [timespec]] = [:]

        func volumeSupportsCompression(device: dev_t, path: String) -> Bool {
            lock.lock()
            let known = volumeSupport[device]
            lock.unlock()
            if let known { return known }

            let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeSupportsCompressionKey])
            let supported = values?.volumeSupportsCompression ?? false
            lock.lock()
            volumeSupport[device] = supported
            lock.unlock()
            return supported
        }

        func rememberTimes(ofDirectory path: String) {
            lock.lock()
            defer { lock.unlock() }
            guard folderTimes[path] == nil else { return }
            var info = stat()
            guard lstat(path, &info) == 0 else { return }
            folderTimes[path] = [info.st_atimespec, info.st_mtimespec]
        }

        func restoreDirectoryTimes() {
            lock.lock()
            let recorded = folderTimes
            folderTimes.removeAll()
            lock.unlock()
            for (path, times) in recorded {
                _ = utimensat(AT_FDCWD, path, times, AT_SYMLINK_NOFOLLOW)
            }
        }
    }

    /// Hands out the regular files under the roots one at a time, to any thread.
    ///
    /// Each folder is listed completely before its files are handed out, so replacing files
    /// while walking can neither repeat nor miss entries. Memory is one folder's listing
    /// plus the folders still to visit, never the whole tree.
    private final class FileFeeder: @unchecked Sendable {
        private let lock = NSLock()
        private var remainingRoots: ArraySlice<String>
        private var pendingFolders: [String] = []
        private var pendingFiles: [String] = []
        private static let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        private static let keySet = Set(keys)

        init(roots: [String]) {
            remainingRoots = roots[...]
        }

        func next() -> String? {
            lock.lock()
            defer { lock.unlock() }
            while true {
                if let file = pendingFiles.popLast() { return file }
                if let folder = pendingFolders.popLast() {
                    list(folder)
                    continue
                }
                guard let root = remainingRoots.popFirst() else { return nil }
                var info = stat()
                guard lstat(root, &info) == 0 else { continue }
                let type = info.st_mode & S_IFMT
                if type == S_IFREG { return root }
                if type == S_IFDIR { pendingFolders.append(root) }
            }
        }

        /// Links are never followed; leftovers of an interrupted run are not treated as files.
        private func list(_ folder: String) {
            let url = URL(fileURLWithPath: folder, isDirectory: true)
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: Self.keys, options: []) else { return }
            for child in children {
                guard let values = try? child.resourceValues(forKeys: Self.keySet),
                      values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    pendingFolders.append(child.path)
                } else if values.isRegularFile == true,
                          !child.lastPathComponent.hasSuffix(TransparentCompression.temporarySuffix) {
                    pendingFiles.append(child.path)
                }
            }
        }
    }

    private final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var totals = Summary()
        private var processed = 0

        /// Returns how many files have been handled so far.
        func record(_ outcome: FileOutcome, name: String) -> Int {
            lock.lock()
            defer { lock.unlock() }
            processed += 1
            switch outcome {
            case .changed(let bytesBefore, let bytesAfter):
                totals.changed += 1
                totals.bytesBefore += bytesBefore
                totals.bytesAfter += bytesAfter
            case .skipped:
                totals.skipped += 1
            case .failed(let message):
                totals.failed += 1
                if totals.firstFailure == nil { totals.firstFailure = "\(name): \(message)" }
            case .cancelled:
                break
            }
            return processed
        }

        var summary: Summary {
            lock.lock()
            defer { lock.unlock() }
            return totals
        }
    }
}
