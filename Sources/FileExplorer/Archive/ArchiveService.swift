import Foundation

/// A place inside an archive: the archive file on disk plus a folder or file within it.
/// Shown to the user as one path, e.g. `/Users/me/Backup.zip/Photos/2024`.
struct ArchiveLocation: Equatable, Sendable {
    let archivePath: String
    /// "/"-separated path inside the archive; "" for its root.
    let innerPath: String

    var path: String { innerPath.isEmpty ? archivePath : archivePath + "/" + innerPath }
    var isRoot: Bool { innerPath.isEmpty }

    func appending(_ inner: String) -> String { archivePath + "/" + inner }
}

struct ArchiveExtractionSummary: Sendable {
    /// Top-level items created in the destination.
    let created: [String]
    let files: Int
    /// Entries left out: unsafe names, links pointing outside, duplicates.
    let skipped: Int
}

/// Front door of the built-in archive engine: decides what is browsable, keeps a small
/// cache of opened archives, and turns their contents into `FileItem`s for the UI.
///
/// Everything runs in-process on the caller's thread — no helper tools, no temporary
/// copies while browsing. Synchronous and UI-free, like `FileSystemService`.
final class ArchiveService: @unchecked Sendable {
    static let shared = ArchiveService()

    /// Archives kept open at once. Each holds only its entry index, not its data.
    private static let maxSessions = 4
    private static let streamedPreviewLimit: Int64 = 64 * 1024 * 1024
    private static let temporaryPrefix = "FileExplorer-Archive-"
    private static let extensions: Set<String> = ["zip", "7z", "rar", "tar", "tgz", "iso"]

    private final class Session {
        let file: RandomAccessFile
        let reader: ArchiveReader
        let index: ArchiveIndex
        /// Kept in memory only, for as long as the archive stays open; never written to disk.
        var password: String?
        var lastUsed = Date()

        init(file: RandomAccessFile, reader: ArchiveReader, index: ArchiveIndex, password: String?) {
            self.file = file
            self.reader = reader
            self.index = index
            self.password = password
        }
    }

    private let lock = NSLock()
    private let openLock = NSLock()
    private var sessions: [String: Session] = [:]
    private var materialized: [String: String] = [:]

    // MARK: - Recognition

    /// True when the name looks like an archive this engine can open.
    static func isArchiveName(_ name: String) -> Bool { isArchiveName(Substring(name)) }

    /// Called for every path component the UI asks about, so it rejects ordinary names
    /// (no extension, or one of the wrong length) without allocating.
    private static func isArchiveName(_ name: Substring) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ext = name[name.index(after: dot)...]
        guard ext.utf8.count >= 2, ext.utf8.count <= 4 else { return false }
        let lower = ext.lowercased()
        if lower == "gz" { return name[..<dot].lowercased().hasSuffix(".tar") }
        return extensions.contains(lower)
    }

    /// Splits a path that leads into an archive. Only components that look like archives are
    /// checked on disk, so ordinary folder paths cost nothing.
    func location(for path: String) -> ArchiveLocation? {
        guard path.hasPrefix("/"), path.contains(".") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        var current = ""
        for (index, part) in parts.enumerated() {
            current += "/" + part
            guard Self.isArchiveName(part) else { continue }
            var info = stat()
            guard stat(current, &info) == 0 else { return nil }      // follows links: a linked archive opens too
            if (info.st_mode & S_IFMT) == S_IFREG {
                let inner = parts[(index + 1)...].joined(separator: "/")
                return ArchiveLocation(archivePath: current, innerPath: inner)
            }
        }
        return nil
    }

    // MARK: - Sessions

    private func openSession(for archivePath: String, password: String?) throws -> Session {
        openLock.lock()
        defer { openLock.unlock() }

        let file = try RandomAccessFile(path: archivePath)
        lock.lock()
        let cached = sessions[archivePath]
        lock.unlock()
        if let cached, cached.file.size == file.size, cached.file.modified == file.modified {
            lock.lock()
            cached.lastUsed = Date()
            if let password, !password.isEmpty { cached.password = password }
            lock.unlock()
            return cached
        }

        let reader = try Self.makeReader(file, password: password)
        let session = Session(file: file, reader: reader, index: ArchiveIndex(entries: reader.entries),
                              password: (password?.isEmpty ?? true) ? nil : password)
        lock.lock()
        sessions[archivePath] = session
        if sessions.count > Self.maxSessions,
           let oldest = sessions.filter({ $0.key != archivePath }).min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            sessions.removeValue(forKey: oldest.key)
        }
        lock.unlock()
        return session
    }

    /// Picks a reader from the file's content; the extension only breaks ties.
    private static func makeReader(_ file: RandomAccessFile, password: String?) throws -> ArchiveReader {
        let head = try file.bytes(at: 0, count: Int(min(file.size, 512)))
        if SevenZipArchiveReader.matches(signature: head) { return try SevenZipArchiveReader(file: file, password: password) }
        if RarArchiveReader.matches(signature: head) { return try RarArchiveReader(file: file, password: password) }
        if ZipArchiveReader.matches(signature: head) { return try ZipArchiveReader(file: file) }
        if head.count >= 2, head[0] == 0x1F, head[1] == 0x8B { return try TarArchiveReader(file: file, compressed: true) }
        if IsoArchiveReader.matches(file: file) { return try IsoArchiveReader(file: file) }
        if TarArchiveReader.isHeader(head) { return try TarArchiveReader(file: file, compressed: false) }
        // Self-extracting ZIPs start with a program; the directory at the end still identifies them.
        if file.path.lowercased().hasSuffix(".zip") { return try ZipArchiveReader(file: file) }
        throw ArchiveError.notAnArchive
    }

    private func storedPassword(_ session: Session, _ provided: String?) -> String? {
        if let provided, !provided.isEmpty { return provided }
        lock.lock()
        defer { lock.unlock() }
        return session.password
    }

    private func remember(_ password: String?, in session: Session) {
        guard let password, !password.isEmpty else { return }
        lock.lock()
        session.password = password
        lock.unlock()
    }

    // MARK: - Browsing

    /// Lists a folder inside an archive as ordinary items.
    func list(_ location: ArchiveLocation, password: String?) throws -> [FileItem] {
        let session = try openSession(for: location.archivePath, password: password)
        guard let nodes = session.index.children(of: location.innerPath) else {
            throw ArchiveError(code: .io, message: "This folder doesn't exist in the archive.")
        }
        let compresses = session.reader.kind.compressesEntries
        return nodes.map { Self.makeItem($0, archivePath: location.archivePath, compressesEntries: compresses) }
    }

    func item(at location: ArchiveLocation) -> FileItem? {
        guard let session = try? openSession(for: location.archivePath, password: nil),
              let node = session.index.node(at: location.innerPath) else { return nil }
        return Self.makeItem(node, archivePath: location.archivePath,
                             compressesEntries: session.reader.kind.compressesEntries)
    }

    func search(_ location: ArchiveLocation, query: String, limit: Int = 500) -> [FileItem] {
        guard let session = try? openSession(for: location.archivePath, password: nil) else { return [] }
        return session.index.search(under: location.innerPath, query: query, limit: limit)
            .map {
                Self.makeItem($0, archivePath: location.archivePath,
                              compressesEntries: session.reader.kind.compressesEntries)
            }
    }

    func totals(_ location: ArchiveLocation) -> FolderSize? {
        guard let session = try? openSession(for: location.archivePath, password: nil) else { return nil }
        let totals = session.index.totals(under: location.innerPath)
        return FolderSize(size: totals.size, files: totals.files, folders: totals.folders, complete: true)
    }

    /// Whether a text preview can be read without decoding much unrelated data. Solid 7z / RAR
    /// blocks and .tar.gz streams must be decoded from their start, so only small ones qualify.
    func canPreviewCheaply(_ location: ArchiveLocation) -> Bool {
        guard let session = try? openSession(for: location.archivePath, password: nil) else { return false }
        switch session.reader.kind {
        case .zip, .tar, .iso: return true
        case .sevenZip, .rar, .tarGz: return session.file.size <= Self.streamedPreviewLimit
        }
    }

    private static func makeItem(_ node: ArchiveNode, archivePath: String, compressesEntries: Bool) -> FileItem {
        let ext = node.isDirectory ? "" : (node.name as NSString).pathExtension.lowercased()
        // Folders inside an archive are always browsable, even when named like an app bundle.
        let kind: FileKind = node.isDirectory ? .folder : FileKinds.classify(isDirectory: false, ext: ext, name: node.name)
        return FileItem(name: node.name, path: archivePath + "/" + node.path, isDirectory: node.isDirectory,
                        isSymbolicLink: false, size: node.size, modified: node.modified, created: node.modified,
                        ext: ext, isHidden: node.name.hasPrefix("."), kind: kind,
                        storage: storage(of: node, compressesEntries: compressesEntries))
    }

    private static func storage(of node: ArchiveNode, compressesEntries: Bool) -> ItemStorage {
        guard !node.isDirectory else { return .plain }
        if node.isEncrypted { return .compressedEncrypted }
        return compressesEntries ? .compressed : .plain
    }

    // MARK: - Reading content

    /// The first bytes of a file inside an archive (text preview). Nothing touches the disk.
    func readPrefix(_ location: ArchiveLocation, maxBytes: Int, password: String?) throws -> [UInt8] {
        let session = try openSession(for: location.archivePath, password: password)
        guard let node = session.index.node(at: location.innerPath), !node.isDirectory, node.entryIndex >= 0 else {
            throw ArchiveError(code: .io, message: "This file doesn't exist in the archive.")
        }
        let collector = PrefixCollector(limit: maxBytes)
        do {
            try session.reader.extract([node.entryIndex], password: storedPassword(session, password), consumer: collector)
        } catch let error as ArchiveError where error.code == .cancelled {
            // Expected: the collector stops the reader once it has enough.
        }
        remember(password, in: session)
        return collector.bytes
    }

    /// Extracts items into `destination`.
    /// - Parameters:
    ///   - innerPaths: items to extract; nil extracts the whole archive.
    ///   - wrapInFolder: put everything in a new folder named after the archive.
    func extract(archivePath: String, innerPaths: [String]?, to destination: String, wrapInFolder: Bool,
                 password: String?, cancellation: ArchiveCancellation?,
                 progress: (@Sendable (OpProgress) -> Void)?) throws -> ArchiveExtractionSummary {
        let session = try openSession(for: archivePath, password: password)
        let fileSystem = FileSystemService()
        var created: [String] = []
        var root = destination

        do {
            if wrapInFolder {
                var stem = PathUtils.basename(archivePath)
                for suffix in [".tar.gz", ".tgz", ".zip", ".7z", ".rar", ".tar", ".iso"] where stem.lowercased().hasSuffix(suffix) {
                    stem = String(stem.dropLast(suffix.count))
                    break
                }
                root = fileSystem.uniquePath(in: destination, name: try Validation.fileName(stem.isEmpty ? "Extracted" : stem))
                try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false)
                created.append(root)
            }

            // Each selected item keeps its own name in the destination; a clash gets "name (2)".
            var roots: [ArchiveNode] = []
            if let innerPaths {
                roots = innerPaths.compactMap { session.index.node(at: $0) }
            } else {
                roots = session.index.children(of: "") ?? []
            }
            var targets: [Int: ArchiveExtractionTarget] = [:]
            var wanted = Set<Int>()
            var fileTotal = 0
            var takenNames = Set<String>()
            for selected in roots {
                var topName = selected.name
                if !wrapInFolder {
                    var candidate = PathUtils.basename(fileSystem.uniquePath(in: root, name: topName))
                    var attempt = 2
                    while takenNames.contains(candidate) {
                        candidate = "\(topName) (\(attempt))"
                        attempt += 1
                    }
                    topName = candidate
                    created.append(PathUtils.join(root, topName))
                }
                takenNames.insert(topName)
                for node in session.index.subtree(of: selected.path) {
                    if !node.isDirectory { fileTotal += 1 }
                    guard node.entryIndex >= 0 else { continue }
                    targets[node.entryIndex] = ArchiveExtractionTarget(archivePath: node.path, rootLength: selected.path.count, topName: topName)
                    wanted.insert(node.entryIndex)
                }
            }

            let reporter = ProgressThrottle(progress)
            let total = max(fileTotal, 1)
            /// Runs on the extracting thread only.
            final class Counter { var value = 0 }
            let started = Counter()
            let consumer = DiskExtractionConsumer(
                root: root, targets: targets, quarantine: DiskExtractionConsumer.quarantineValue(of: archivePath),
                cancellation: cancellation,
                onFileStarted: { name in
                    reporter.report(OpProgress(op: .extract, done: min(started.value, total - 1), total: total, name: name))
                    started.value += 1
                })
            reporter.report(OpProgress(op: .extract, done: 0, total: total, name: ""))
            do {
                try session.reader.extract(wanted, password: storedPassword(session, password), consumer: consumer)
            } catch {
                consumer.closeCurrent(discard: true)
                throw error
            }
            consumer.finish()
            remember(password, in: session)
            reporter.report(OpProgress(op: .extract, done: total, total: total, name: ""))
            return ArchiveExtractionSummary(created: created, files: consumer.filesWritten,
                                            skipped: consumer.skipped + session.index.skippedEntries)
        } catch {
            // Leave nothing half-extracted behind. Only items this call created are removed.
            for path in created { try? FileManager.default.removeItem(atPath: path) }
            if let known = error as? ArchiveError { throw known }
            throw ArchiveError.io((error as NSError).localizedDescription)
        }
    }

    // MARK: - Opening a file from an archive

    private var temporaryRoot: String {
        NSTemporaryDirectory() + Self.temporaryPrefix + String(ProcessInfo.processInfo.processIdentifier)
    }

    /// Extracts one file to a private temporary folder so another app can open it, and
    /// returns its path. Repeated calls reuse the same copy while the archive is unchanged.
    func materialize(_ location: ArchiveLocation, password: String?) throws -> String {
        let session = try openSession(for: location.archivePath, password: password)
        let cacheKey = "\(location.path)|\(session.file.size)|\(session.file.modified)"
        lock.lock()
        let existing = materialized[cacheKey]
        lock.unlock()
        if let existing, FileManager.default.fileExists(atPath: existing) { return existing }

        let folder = temporaryRoot + "/" + UUID().uuidString
        // Owner-only: the content may be private, and /tmp-style folders are shared.
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        _ = chmod(temporaryRoot, mode_t(0o700))
        do {
            let summary = try extract(archivePath: location.archivePath, innerPaths: [location.innerPath], to: folder,
                                      wrapInFolder: false, password: password, cancellation: nil, progress: nil)
            guard let path = summary.created.first, FileManager.default.fileExists(atPath: path) else {
                throw ArchiveError(code: .io, message: "Couldn't open this item from the archive.")
            }
            lock.lock()
            materialized[cacheKey] = path
            lock.unlock()
            return path
        } catch {
            try? FileManager.default.removeItem(atPath: folder)
            throw error
        }
    }

    /// Removes this run's temporary copies, and those left by runs that are no longer alive.
    func purgeTemporaryFiles(includingCurrent: Bool) {
        lock.lock()
        if includingCurrent { materialized.removeAll() }
        lock.unlock()
        let base = NSTemporaryDirectory()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base) else { return }
        let ownIdentifier = ProcessInfo.processInfo.processIdentifier
        for name in names where name.hasPrefix(Self.temporaryPrefix) {
            guard let identifier = Int32(name.dropFirst(Self.temporaryPrefix.count)) else { continue }
            let isOwn = identifier == ownIdentifier
            // Signal 0 only asks whether the process exists.
            let isAlive = kill(identifier, 0) == 0 || errno == EPERM
            if (isOwn && includingCurrent) || (!isOwn && !isAlive) {
                try? FileManager.default.removeItem(atPath: base + name)
            }
        }
    }
}
