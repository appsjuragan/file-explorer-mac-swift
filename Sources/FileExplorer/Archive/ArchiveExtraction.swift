import Foundation

/// POSIX `write`, reachable from types that declare their own `write` method.
private func writeToDescriptor(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
    write(descriptor, bytes, count)
}

/// Thread-safe flag that lets the UI stop a running extraction.
final class ArchiveCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

/// Where one archive entry lands on disk, relative to the extraction folder.
struct ArchiveExtractionTarget {
    /// The entry's path inside the archive.
    let archivePath: String
    /// Characters of `archivePath` replaced by `topName` (the selected item's own path).
    let rootLength: Int
    /// Name the selected item gets in the destination (may differ to avoid a clash).
    let topName: String

    var relativePath: String { topName + String(archivePath.dropFirst(rootLength)) }
}

/// Writes extracted entries to disk.
///
/// Safety rules (OWASP path traversal / "zip slip", symlink escape, Gatekeeper):
///  - paths come from `ArchiveIndex`, which already refused absolute and ".." names;
///  - files are created with O_EXCL | O_NOFOLLOW and never overwrite anything;
///  - every folder on the way is checked to be a real directory, not a link;
///  - symbolic links are created last, and only when they point inside the extracted tree;
///  - only the execute bit of stored permissions is honoured (no setuid, no world-writable);
///  - the archive's quarantine flag is copied to everything extracted from it.
final class DiskExtractionConsumer: ArchiveEntryConsumer {
    private static let quarantineAttribute = "com.apple.quarantine"

    private let root: String
    private let targets: [Int: ArchiveExtractionTarget]
    private let cancellation: ArchiveCancellation?
    private let quarantine: [UInt8]?
    private let onFileStarted: ((String) -> Void)?

    private var verifiedDirectories = Set<String>()
    private var descriptor: Int32 = -1
    private var currentPath: String?
    private var linkTarget: [UInt8]?
    private var deferredLinks: [(path: String, relativePath: String, target: String)] = []
    private(set) var filesWritten = 0
    private(set) var skipped = 0

    /// - Parameters:
    ///   - root: existing folder everything is written under.
    ///   - quarantine: value of the archive's `com.apple.quarantine` attribute, if it has one.
    init(root: String, targets: [Int: ArchiveExtractionTarget], quarantine: [UInt8]?,
         cancellation: ArchiveCancellation?, onFileStarted: ((String) -> Void)?) {
        self.root = root
        self.targets = targets
        self.quarantine = quarantine
        self.cancellation = cancellation
        self.onFileStarted = onFileStarted
        verifiedDirectories.insert(root)
    }

    deinit { closeCurrent(discard: true) }

    var isCancelled: Bool { cancellation?.isCancelled ?? false }

    /// The quarantine attribute of a file, so extracted items inherit it.
    static func quarantineValue(of path: String) -> [UInt8]? {
        let size = getxattr(path, quarantineAttribute, nil, 0, 0, 0)
        guard size > 0, size <= 4_096 else { return nil }
        var value = [UInt8](repeating: 0, count: size)
        let read = value.withUnsafeMutableBytes { getxattr(path, quarantineAttribute, $0.baseAddress, size, 0, 0) }
        return read == size ? value : nil
    }

    // MARK: ArchiveEntryConsumer

    func begin(entryIndex: Int, entry: ArchiveEntry) throws -> Bool {
        guard let target = targets[entryIndex] else { return false }
        let relativePath = target.relativePath
        let path = root + "/" + relativePath
        if entry.isDirectory {
            try ensureDirectory(path)
            return true
        }
        try ensureDirectory(PathUtils.parent(path))
        if entry.isSymbolicLink {
            linkTarget = []
            currentPath = path
            return true
        }
        onFileStarted?(PathUtils.basename(path))
        let handle = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o644))
        if handle < 0 {
            if errno == EEXIST {
                skipped += 1                              // the archive lists the same path twice
                return false
            }
            throw ArchiveError.io(Self.describe(errno, action: "create", path: path))
        }
        descriptor = handle
        currentPath = path
        return true
    }

    func write(_ bytes: UnsafePointer<UInt8>, count: Int) throws {
        if linkTarget != nil {
            guard (linkTarget?.count ?? 0) + count <= ArchiveLimits.maxLinkTargetBytes else {
                throw ArchiveError.limit("link target length")
            }
            linkTarget?.append(contentsOf: UnsafeBufferPointer(start: bytes, count: count))
            return
        }
        guard descriptor >= 0 else { return }
        var done = 0
        while done < count {
            let written = writeToDescriptor(descriptor, bytes + done, count - done)
            if written < 0 {
                if errno == EINTR { continue }
                throw ArchiveError.io(Self.describe(errno, action: "write", path: currentPath ?? root))
            }
            done += written
        }
    }

    func end(entryIndex: Int, entry: ArchiveEntry) throws {
        if let bytes = linkTarget, let path = currentPath, let target = targets[entryIndex] {
            linkTarget = nil
            currentPath = nil
            deferredLinks.append((path: path, relativePath: target.relativePath, target: Bytes.text(bytes)))
            return
        }
        if entry.isDirectory {
            if let target = targets[entryIndex] { applyQuarantine(path: root + "/" + target.relativePath) }
            return
        }
        guard descriptor >= 0 else { return }
        if (entry.permissions & 0o111) != 0 { fchmod(descriptor, mode_t(0o755)) }
        if let quarantine {
            _ = quarantine.withUnsafeBytes { fsetxattr(descriptor, Self.quarantineAttribute, $0.baseAddress, $0.count, 0, 0) }
        }
        let modified = ArchiveTime.sanitized(entry.modified)
        if modified > 0 {
            let seconds = modified.rounded(.down)
            let stamp = timeval(tv_sec: Int(seconds), tv_usec: Int32((modified - seconds) * 1_000_000))
            var times = [stamp, stamp]
            futimes(descriptor, &times)
        }
        closeCurrent(discard: false)
        filesWritten += 1
    }

    /// Creates the symbolic links collected during extraction. Call once, after the reader is done.
    func finish() {
        closeCurrent(discard: true)
        for link in deferredLinks {
            guard Self.linkStaysInside(linkPath: link.relativePath, target: link.target) else {
                skipped += 1
                continue
            }
            if symlink(link.target, link.path) != 0 { skipped += 1 }
        }
        deferredLinks.removeAll()
    }

    /// Closes the file being written; removes it when the entry didn't complete.
    func closeCurrent(discard: Bool) {
        if descriptor >= 0 {
            close(descriptor)
            descriptor = -1
            if discard, let path = currentPath { unlink(path) }
        }
        currentPath = nil
        linkTarget = nil
    }

    // MARK: Helpers

    /// Creates `path` and its missing parents below `root`, refusing to pass through anything
    /// that isn't a real directory.
    private func ensureDirectory(_ path: String) throws {
        if verifiedDirectories.contains(path) { return }
        guard PathUtils.isInside(path, root: root) else { throw ArchiveError.corrupt("unsafe path") }
        let parent = PathUtils.parent(path)
        if parent != path { try ensureDirectory(parent) }
        var info = stat()
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else { throw ArchiveError.corrupt("a file blocks the folder \(PathUtils.basename(path))") }
        } else if mkdir(path, mode_t(0o755)) != 0 && errno != EEXIST {
            throw ArchiveError.io(Self.describe(errno, action: "create", path: path))
        } else {
            applyQuarantine(path: path)
        }
        // Bounded: one entry per folder actually created or checked.
        if verifiedDirectories.count < 100_000 { verifiedDirectories.insert(path) }
    }

    private func applyQuarantine(path: String) {
        guard let quarantine else { return }
        _ = quarantine.withUnsafeBytes { setxattr(path, Self.quarantineAttribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
    }

    /// True when a relative link, resolved from its own folder, never leaves the extraction root.
    static func linkStaysInside(linkPath: String, target: String) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.utf8.contains(0) else { return false }
        var stack = linkPath.split(separator: "/").dropLast().map(String.init)
        for part in target.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !stack.isEmpty else { return false }
                stack.removeLast()
            } else {
                stack.append(String(part))
            }
        }
        return true
    }

    private static func describe(_ code: Int32, action: String, path: String) -> String {
        let name = PathUtils.basename(path)
        switch code {
        case ENOSPC, EDQUOT: return "There isn't enough free space to extract \"\(name)\"."
        case EACCES, EPERM, EROFS: return "You don't have permission to \(action) \"\(name)\" here."
        case ENAMETOOLONG: return "The path of \"\(name)\" is too long for this disk."
        default: return "Couldn't \(action) \"\(name)\"."
        }
    }
}

/// Keeps the first bytes of one entry in memory (text previews) and then stops the reader.
final class PrefixCollector: ArchiveEntryConsumer {
    private let limit: Int
    private(set) var bytes: [UInt8] = []
    private var reachedLimit = false

    init(limit: Int) {
        self.limit = max(limit, 0)
        bytes.reserveCapacity(min(self.limit, 64 * 1024))
    }

    /// Reports "cancelled" once enough was read, which ends the extraction early.
    var isCancelled: Bool { reachedLimit }

    func begin(entryIndex: Int, entry: ArchiveEntry) throws -> Bool { true }

    func write(_ chunk: UnsafePointer<UInt8>, count: Int) throws {
        let take = min(count, limit - bytes.count)
        if take > 0 { bytes.append(contentsOf: UnsafeBufferPointer(start: chunk, count: take)) }
        if bytes.count >= limit { reachedLimit = true }
    }

    func end(entryIndex: Int, entry: ArchiveEntry) throws {}
}
