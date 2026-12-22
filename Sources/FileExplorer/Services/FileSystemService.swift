import Foundation

/// All disk access. Synchronous and free of UI types, so callers decide where it runs
/// (the model always hops to a background task). Throws `FileOpError`.
struct FileSystemService: Sendable {
    private static let itemKeys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
        .contentModificationDateKey, .creationDateKey, .isHiddenKey,
        // Fetched in the same bulk call as the rest; lets most files skip the compression check.
        .mayHaveExtendedAttributesKey
    ]
    /// Built once: `resourceValues(forKeys:)` takes a Set, and rebuilding it per entry
    /// was a measurable share of listing time in large folders.
    private static let itemKeySet = Set(itemKeys)
    private static let trashItemKeys: [URLResourceKey] = itemKeys + [.addedToDirectoryDateKey]
    private static let trashItemKeySet = Set(trashItemKeys)
    private static let symlinkTargetKeys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey]
    private static let sizeScanKeys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
    private static let sizeScanKeySet = Set(sizeScanKeys)
    /// "Name - Copy (3)" → "Name". Compiled once instead of per paste.
    private static let copySuffixPattern = try? NSRegularExpression(pattern: #"^(.*?)(?: - Copy(?: \((\d+)\))?)?$"#)

    private let trashStore: TrashMetadataStore
    private let homeDirectoryOverride: String?

    init(trashStore: TrashMetadataStore = .shared, homeDirectory: String? = nil) {
        self.trashStore = trashStore
        self.homeDirectoryOverride = homeDirectory
    }

    private var fm: FileManager { .default }

    // MARK: - Reading

    func readDirectory(_ path: String) throws -> [FileItem] {
        do {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            let isTrashDir = TrashMetadata.isTrashDirectory(path, homeDir: homeDirectory)
            let trashMeta = isTrashDir ? trashStore.readMetadata(in: path, homeDir: homeDirectory) : [:]
            let urls = try fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: isTrashDir ? Self.trashItemKeys : Self.itemKeys,
                options: []
            )
            // Asked once per folder: volumes that cannot hold compressed files cost nothing extra.
            let detectsStorage = Self.volumeSupportsCompression(directory)
            var items: [FileItem] = []
            items.reserveCapacity(urls.count)
            // An entry we can't stat (permission, race with deletion) is skipped, not fatal.
            for url in urls {
                let trashEntry = isTrashDir ? TrashMetadataStore.lookup(url.lastPathComponent, in: trashMeta) : nil
                if let item = try? makeItem(url, detectsStorage: detectsStorage, isTrashEntry: isTrashDir, trashEntry: trashEntry) {
                    items.append(item)
                }
            }
            return items
        } catch {
            throw FileOpError(wrapping: error)
        }
    }

    func fileItem(at path: String) throws -> FileItem {
        do {
            let url = URL(fileURLWithPath: path)
            let isTrashEntry = TrashMetadata.isTrashDirectory(PathUtils.parent(path), homeDir: homeDirectory)
            let trashEntry = isTrashEntry ? trashStore.metadata(forItemAt: path, homeDir: homeDirectory) : nil
            return try makeItem(url, isTrashEntry: isTrashEntry, trashEntry: trashEntry)
        } catch { throw FileOpError(wrapping: error) }
    }

    func makeItem(_ url: URL, detectsStorage: Bool = true, isTrashEntry: Bool = false,
                  trashEntry: TrashEntryMetadata? = nil) throws -> FileItem {
        let values = try url.resourceValues(forKeys: isTrashEntry ? Self.trashItemKeySet : Self.itemKeySet)
        let isLink = values.isSymbolicLink ?? false
        var isDirectory = values.isDirectory ?? false
        var size = Int64(values.fileSize ?? 0)
        if isLink, let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: Self.symlinkTargetKeys) {
            isDirectory = target.isDirectory ?? false
            size = Int64(target.fileSize ?? 0)
        }
        let diskName = url.lastPathComponent
        let name = TrashMetadata.sanitizedOriginalName(trashEntry?.originalName) ?? diskName
        let ext = isDirectory ? "" : (name as NSString).pathExtension.lowercased()
        let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        let deletedAt: TimeInterval? = isTrashEntry
            ? (values.addedToDirectoryDate?.timeIntervalSince1970 ?? trashEntry?.deletedAt)
            : nil
        return FileItem(
            name: name,
            path: url.path,
            isDirectory: isDirectory,
            isSymbolicLink: isLink,
            size: isDirectory ? 0 : size,
            modified: modified,
            created: values.creationDate?.timeIntervalSince1970 ?? modified,
            ext: ext,
            isHidden: name.hasPrefix(".") || (values.isHidden ?? false),
            kind: FileKinds.classify(isDirectory: isDirectory, ext: ext, name: name),
            storage: detectsStorage
                ? Self.storage(of: url, isDirectory: isDirectory, isLink: isLink,
                               mayHaveAttributes: values.mayHaveExtendedAttributes)
                : .plain,
            originalLocation: isTrashEntry ? trashEntry?.originalLocation : nil,
            deletedAt: deletedAt
        )
    }

    private static func volumeSupportsCompression(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeSupportsCompressionKey]))?.volumeSupportsCompression ?? false
    }

    /// Transparent compression state: one system call, and none at all for the many files
    /// without extended attributes (a compressed file or a marked folder always has one).
    private static func storage(of url: URL, isDirectory: Bool, isLink: Bool, mayHaveAttributes: Bool?) -> ItemStorage {
        guard !isLink, mayHaveAttributes != false else { return .plain }
        let isCompressed = url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return isDirectory ? TransparentCompression.isMarkedFolder(path) : TransparentCompression.isCompressedFile(path)
        }
        return isCompressed ? .compressed : .plain
    }

    // MARK: - Locations

    var homeDirectory: String { homeDirectoryOverride ?? NSHomeDirectory() }

    func quickLinks() -> [QuickLink] {
        var links = [QuickLink(name: "Home", path: homeDirectory, icon: .home)]
        let candidates: [(String, FileManager.SearchPathDirectory, QuickLinkIcon)] = [
            ("Desktop", .desktopDirectory, .desktop),
            ("Documents", .documentDirectory, .documents),
            ("Downloads", .downloadsDirectory, .downloads),
            ("Pictures", .picturesDirectory, .pictures),
            ("Music", .musicDirectory, .music),
            ("Videos", .moviesDirectory, .videos)
        ]
        for (name, dir, icon) in candidates {
            if let url = fm.urls(for: dir, in: .userDomainMask).first, exists(url.path) {
                links.append(QuickLink(name: name, path: url.path, icon: icon))
            }
        }
        return links
    }

    func drives() -> [DriveItem] {
        let keys: [URLResourceKey] = [
            .volumeNameKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeIsBrowsableKey,
            .volumeIsEjectableKey, .volumeIsRemovableKey,
            .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsRootFileSystemKey
        ]
        guard let urls = fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else {
            return []
        }
        let entries: [(url: URL, values: URLResourceValues)] = urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.volumeIsBrowsable ?? true else { return nil }
            return (url, v)
        }
        let nameCounts = Dictionary(grouping: entries) { $0.values.volumeName ?? $0.url.lastPathComponent }.mapValues(\.count)
        return entries.map { entry in
            let url = entry.url
            let v = entry.values
            let path = url.path
            let isRoot = (v.volumeIsRootFileSystem ?? false) || path == "/"
            let isEjectable = !isRoot && (
                (v.volumeIsEjectable ?? false) ||
                (v.volumeIsRemovable ?? false) ||
                (v.volumeIsLocal == false) ||
                (v.volumeIsInternal == false) ||
                path.hasPrefix("/Volumes/")
            )
            let rawName = v.volumeName ?? url.lastPathComponent
            let displayName = (!isRoot && (nameCounts[rawName] ?? 0) > 1) ? url.lastPathComponent : rawName
            return DriveItem(
                name: displayName,
                path: path,
                total: v.volumeTotalCapacity.map(Int64.init),
                free: v.volumeAvailableCapacityForImportantUsage,
                isEjectable: isEjectable,
                isRoot: isRoot
            )
        }
    }

    /// `lstat`-based, so a broken symlink still counts as existing.
    func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: - Creating & renaming

    /// "name", "name (2)", "name (3)", … — the first one that doesn't exist.
    func uniquePath(in parent: String, name: String) -> String {
        let first = PathUtils.join(parent, name)
        if !exists(first) { return first }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        for i in 2..<1000 {
            let candidate = PathUtils.join(parent, ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)")
            if !exists(candidate) { return candidate }
        }
        return PathUtils.join(parent, "\(stem) (\(UUID().uuidString.prefix(8)))" + (ext.isEmpty ? "" : ".\(ext)"))
    }

    /// Windows Explorer style copy naming in the same folder: "Name - Copy.ext", "Name - Copy (2).ext", etc.
    func uniqueCopyPath(in parent: String, name: String) -> String {
        let ns = name as NSString
        let ext = (name.hasPrefix(".") && !name.dropFirst().contains(".")) ? "" : ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension

        var base = stem
        if let regex = Self.copySuffixPattern,
           let match = regex.firstMatch(in: stem, range: NSRange(location: 0, length: stem.utf16.count)),
           let baseRange = Range(match.range(at: 1), in: stem), !baseRange.isEmpty {
            base = String(stem[baseRange])
        }

        let first = PathUtils.join(parent, ext.isEmpty ? "\(base) - Copy" : "\(base) - Copy.\(ext)")
        if !exists(first) { return first }

        for i in 2..<1000 {
            let candidate = PathUtils.join(parent, ext.isEmpty ? "\(base) - Copy (\(i))" : "\(base) - Copy (\(i)).\(ext)")
            if !exists(candidate) { return candidate }
        }
        return PathUtils.join(parent, "\(base) - Copy (\(UUID().uuidString.prefix(8)))" + (ext.isEmpty ? "" : ".\(ext)"))
    }

    func createFolder(in parent: String, name: String) throws -> FileItem {
        do {
            let target = uniquePath(in: parent, name: try Validation.fileName(name.isEmpty ? "New folder" : name))
            try fm.createDirectory(atPath: target, withIntermediateDirectories: false)
            return try fileItem(at: target)
        } catch { throw FileOpError(wrapping: error) }
    }

    func createTextFile(in parent: String, name: String) throws -> FileItem {
        do {
            let target = uniquePath(in: parent, name: try Validation.fileName(name.isEmpty ? "New Text Document.txt" : name))
            guard fm.createFile(atPath: target, contents: Data(), attributes: nil) else {
                throw FileOpError("Couldn't create the file.")
            }
            return try fileItem(at: target)
        } catch { throw FileOpError(wrapping: error) }
    }

    func rename(_ path: String, to newName: String) throws -> FileItem {
        do {
            let clean = try Validation.fileName(newName)
            let dest = PathUtils.join(PathUtils.parent(path), clean)
            if dest == path { return try fileItem(at: path) }
            let caseOnly = dest.lowercased() == path.lowercased()
            if exists(dest) && !caseOnly { throw FileOpError("An item named \"\(clean)\" already exists.") }
            if caseOnly {
                // Case-insensitive volumes treat a→A as "already exists"; go through a temp name.
                let temp = PathUtils.join(PathUtils.parent(path), ".fe-rename-\(UUID().uuidString)")
                try fm.moveItem(atPath: path, toPath: temp)
                do { try fm.moveItem(atPath: temp, toPath: dest) } catch {
                    try? fm.moveItem(atPath: temp, toPath: path)
                    throw error
                }
            } else {
                try fm.moveItem(atPath: path, toPath: dest)
            }
            return try fileItem(at: dest)
        } catch { throw FileOpError(wrapping: error) }
    }

    // MARK: - Trash

    struct TrashResult {
        var moves: [FileMove] = []
        var failed: [String] = []
    }

    /// Moves each item to the Trash independently; one failure doesn't abort the rest.
    /// `moves` records where each item went, so the delete can be undone.
    func trash(_ paths: [String]) -> TrashResult {
        var result = TrashResult()
        var recorded: [(trashPath: String, originalPath: String, deletedAt: TimeInterval)] = []
        let now = Date().timeIntervalSince1970
        for path in paths {
            var resulting: NSURL?
            do {
                try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &resulting)
                if let dest = (resulting as URL?)?.path {
                    result.moves.append(FileMove(from: path, to: dest))
                    recorded.append((trashPath: dest, originalPath: path, deletedAt: now))
                }
            } catch {
                result.failed.append(PathUtils.basename(path))
            }
        }
        trashStore.recordBatch(recorded)
        return result
    }

    struct TrashRestoreResult: Sendable {
        var restoredPaths: [String] = []
        var restoredParents: [String] = []
        var failed: [String] = []
    }

    /// Restores Trash items to their original locations and original names (Windows Explorer style).
    /// Recreates missing parent directories and picks a unique name on conflict instead of overwriting.
    func restoreFromTrash(_ paths: [String]) -> TrashRestoreResult {
        var result = TrashRestoreResult()
        var removedKeys: [String] = []
        var parents = Set<String>()
        let metaByDir = trashMetadataByDirectory(for: paths)
        for path in paths {
            let std = PathUtils.standardized(path)
            let dir = PathUtils.parent(std)
            let diskName = PathUtils.basename(std)
            let meta = metaByDir[dir].flatMap { TrashMetadataStore.lookup(diskName, in: $0) }
            let displayName = TrashMetadata.sanitizedOriginalName(meta?.originalName) ?? diskName
            guard let originalLocation = meta?.originalLocation, !originalLocation.isEmpty else {
                result.failed.append(displayName)
                continue
            }
            guard exists(std) else {
                result.failed.append(displayName)
                continue
            }
            do {
                if !isDirectory(originalLocation) {
                    try fm.createDirectory(atPath: originalLocation, withIntermediateDirectories: true)
                }
                var target = PathUtils.join(originalLocation, displayName)
                if exists(target) {
                    target = uniquePath(in: originalLocation, name: displayName)
                }
                try fm.moveItem(atPath: std, toPath: target)
                removedKeys.append(std)
                result.restoredPaths.append(target)
                parents.insert(originalLocation)
            } catch {
                result.failed.append(displayName)
            }
        }
        if !removedKeys.isEmpty { trashStore.remove(paths: removedKeys) }
        result.restoredParents = Array(parents)
        return result
    }

    struct EmptyTrashResult: Sendable {
        var removedCount: Int = 0
        var failed: [String] = []
    }

    func trashLocations() -> [URL] {
        var urls: [URL] = []
        if let homeTrash = try? fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            urls.append(homeTrash)
        } else {
            urls.append(URL(fileURLWithPath: PathUtils.trash(homeDir: homeDirectory), isDirectory: true))
        }
        let uid = String(getuid())
        if let volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) {
            for vol in volumes where vol.path != "/" {
                let volTrash = vol.appendingPathComponent(".Trashes", isDirectory: true).appendingPathComponent(uid, isDirectory: true)
                if isDirectory(volTrash.path) {
                    urls.append(volTrash)
                }
            }
        }
        return urls
    }

    func trashItemCount() -> Int {
        var count = 0
        for dir in trashLocations() {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            count += names.filter { $0 != ".DS_Store" }.count
        }
        return count
    }

    func emptyTrash(progress: (@Sendable (OpProgress) -> Void)? = nil) -> EmptyTrashResult {
        var targets: [URL] = []
        let dirs = trashLocations()
        for dir in dirs {
            guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) else { continue }
            for url in urls where url.lastPathComponent != ".DS_Store" {
                targets.append(url)
            }
        }
        let result = deleteURLsPermanently(targets, progress: progress)
        if result.failed.isEmpty {
            trashStore.removeAll(under: dirs.map(\.path))
        }
        return result
    }

    func deletePermanently(_ paths: [String], progress: (@Sendable (OpProgress) -> Void)? = nil) -> EmptyTrashResult {
        deleteURLsPermanently(paths.map { URL(fileURLWithPath: $0) }, progress: progress)
    }

    private func deleteURLsPermanently(_ targets: [URL], progress: (@Sendable (OpProgress) -> Void)? = nil) -> EmptyTrashResult {
        var result = EmptyTrashResult()
        var removedPaths: [String] = []
        let reporter = ProgressThrottle(progress)
        for (idx, url) in targets.enumerated() {
            if Task.isCancelled { break }
            let name = url.lastPathComponent
            reporter.report(OpProgress(op: .delete, done: idx, total: targets.count, name: name))
            do {
                try fm.removeItem(at: url)
                removedPaths.append(url.path)
                result.removedCount += 1
            } catch {
                result.failed.append(name)
            }
        }
        if !removedPaths.isEmpty { trashStore.remove(paths: removedPaths) }
        if !targets.isEmpty {
            reporter.report(OpProgress(op: .delete, done: targets.count, total: targets.count, name: ""))
        }
        return result
    }

    /// Puts items back where they came from (Undo of a delete or move). If the original
    /// path is taken again, the item is restored next to it under a unique name.
    func restore(_ moves: [FileMove]) throws {
        var removedFromTrash: [String] = []
        defer { if !removedFromTrash.isEmpty { trashStore.remove(paths: removedFromTrash) } }
        for m in moves {
            var target = m.from
            if exists(target) { target = uniquePath(in: PathUtils.parent(m.from), name: PathUtils.basename(m.from)) }
            do {
                try fm.moveItem(atPath: m.to, toPath: target)
                if TrashMetadata.isTrashDirectory(PathUtils.parent(m.to), homeDir: homeDirectory) {
                    removedFromTrash.append(m.to)
                }
            } catch { throw FileOpError(wrapping: error) }
        }
    }

    private func trashMetadataByDirectory(for paths: [String]) -> [String: [String: TrashEntryMetadata]] {
        var dirs = Set<String>()
        for path in paths {
            let parent = PathUtils.standardized(PathUtils.parent(path))
            if TrashMetadata.isTrashDirectory(parent, homeDir: homeDirectory) {
                dirs.insert(parent)
            }
        }
        var out: [String: [String: TrashEntryMetadata]] = [:]
        for dir in dirs {
            out[dir] = trashStore.readMetadata(in: dir, homeDir: homeDirectory)
        }
        return out
    }

    private func resolvedTransferName(for source: String, metaByDir: [String: [String: TrashEntryMetadata]]) -> String {
        let src = PathUtils.standardized(source)
        let dir = PathUtils.parent(src)
        let diskName = PathUtils.basename(src)
        if let dirMeta = metaByDir[dir],
           let entry = TrashMetadataStore.lookup(diskName, in: dirMeta),
           let originalName = TrashMetadata.sanitizedOriginalName(entry.originalName) {
            return originalName
        }
        return diskName
    }

    /// Whether two paths live on the same volume (drag-and-drop: same volume moves, else copies).
    func sameVolume(_ a: String, _ b: String) -> Bool {
        func id(_ p: String) -> NSObjectProtocol? {
            (try? URL(fileURLWithPath: p).resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier
        }
        guard let x = id(a), let y = id(b) else { return false }
        return x.isEqual(y)
    }

    // MARK: - Copy & move

    /// Names in `destination` that already exist among the sources.
    func conflicts(sources: [String], destination: String) -> [String] {
        let dest = PathUtils.standardized(destination)
        let metaByDir = trashMetadataByDirectory(for: sources)
        return sources.compactMap { src in
            let name = resolvedTransferName(for: src, metaByDir: metaByDir)
            if PathUtils.standardized(PathUtils.parent(src)) == dest { return nil }
            return exists(PathUtils.join(dest, name)) ? name : nil
        }
    }

    func transfer(_ op: OpKind, sources: [String], to destination: String, policy: ConflictPolicy,
                  progress: (@Sendable (OpProgress) -> Void)? = nil) throws -> TransferResult {
        precondition(op == .copy || op == .move)
        let dest = PathUtils.standardized(destination)
        let metaByDir = trashMetadataByDirectory(for: sources)
        let reporter = ProgressThrottle(progress)
        var moves: [FileMove] = []
        var removedFromTrash: [String] = []
        defer { if !removedFromTrash.isEmpty { trashStore.remove(paths: removedFromTrash) } }
        var done = 0
        for source in sources {
            if Task.isCancelled { break }
            let src = PathUtils.standardized(source)
            let name = resolvedTransferName(for: src, metaByDir: metaByDir)
            reporter.report(OpProgress(op: op, done: done, total: sources.count, name: name))
            let sameFolder = PathUtils.parent(src) == dest

            if op == .move && sameFolder { done += 1; continue }
            if PathUtils.isInside(dest, root: src) {
                throw FileOpError("Can't \(op == .move ? "move" : "copy") \"\(name)\" into itself.")
            }

            var target = PathUtils.join(dest, name)
            if exists(target) {
                switch policy {
                case .skip: done += 1; continue
                case .keepBoth:
                    target = (sameFolder && op == .copy) ? uniqueCopyPath(in: dest, name: name) : uniquePath(in: dest, name: name)
                case .replace:
                    if PathUtils.standardized(target) == src { done += 1; continue }
                    // Recoverable: the replaced item goes to the Trash, not into the void.
                    if !trash([target]).failed.isEmpty { throw FileOpError("Couldn't replace \"\(name)\".") }
                }
            }
            do {
                if op == .move {
                    try fm.moveItem(atPath: src, toPath: target)
                    if metaByDir[PathUtils.parent(src)] != nil { removedFromTrash.append(src) }
                } else {
                    try fm.copyItem(atPath: src, toPath: target)   // clonefile on APFS
                }
            } catch { throw FileOpError(wrapping: error) }
            moves.append(FileMove(from: src, to: target))
            done += 1
            reporter.report(OpProgress(op: op, done: done, total: sources.count, name: name))
        }
        return TransferResult(moves: moves)
    }

    // MARK: - Walking & search

    /// Depth-first walk below `root`, one directory listing at a time (`root`'s own listing
    /// first). Never follows symlinks and never enters app bundles, whose thousands of
    /// internal files are noise for the user. Stops when `visit` returns false, on task
    /// cancellation, or at `deadline`.
    /// - Returns: true when every folder down to `maxDepth` levels below `root` was listed.
    @discardableResult
    func walk(_ root: String, maxDepth: Int, deadline: Date,
              visit: (_ directory: String, _ children: [FileItem]) -> Bool) -> Bool {
        var stack: [(path: String, depth: Int)] = [(root, 0)]
        var complete = true
        while let (dir, depth) = stack.popLast() {
            if Task.isCancelled || Date() > deadline { return false }
            guard let children = try? readDirectory(dir) else { continue }
            guard visit(dir, children) else { return false }
            for child in children where child.opensAsFolder && !child.isSymbolicLink {
                if depth < maxDepth { stack.append((child.path, depth + 1)) } else { complete = false }
            }
        }
        return complete
    }

    /// Recursive name search, bounded by result count, depth and time; cancellable.
    func search(root: String, query: String, maxResults: Int = 500, maxDepth: Int = 8,
                timeLimit: TimeInterval = 8) -> [FileItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, maxResults > 0 else { return [] }
        var results: [FileItem] = []
        walk(root, maxDepth: maxDepth, deadline: Date().addingTimeInterval(timeLimit)) { _, children in
            for item in children where item.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                results.append(item)
                if results.count >= maxResults { return false }
            }
            return true
        }
        return results
    }

    // MARK: - Properties

    func properties(_ path: String) throws -> PropertyInfo {
        do {
            let url = URL(fileURLWithPath: path)
            let attrs = try fm.attributesOfItem(atPath: path)
            let isLink = (attrs[.type] as? FileAttributeType) == .typeSymbolicLink
            let target = isLink ? try? fm.destinationOfSymbolicLink(atPath: path) : nil
            let isTrashEntry = TrashMetadata.isTrashDirectory(PathUtils.parent(path), homeDir: homeDirectory)
            let trashEntry = isTrashEntry ? trashStore.metadata(forItemAt: path, homeDir: homeDirectory) : nil
            let item = try makeItem(url, isTrashEntry: isTrashEntry, trashEntry: trashEntry)
            let access = (try? url.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            return PropertyInfo(
                name: item.name, path: path, parent: PathUtils.parent(path),
                isDirectory: item.isDirectory, isSymbolicLink: isLink, symlinkTarget: target,
                size: item.size, created: item.created, modified: item.modified,
                accessed: access?.timeIntervalSince1970 ?? 0,
                mode: Self.modeString(perms, isDirectory: item.isDirectory, isLink: isLink),
                kind: item.kind, typeLabel: FileKinds.label(for: item),
                originalLocation: item.originalLocation,
                deletedAt: item.deletedAt
            )
        } catch { throw FileOpError(wrapping: error) }
    }

    static func modeString(_ mode: Int, isDirectory: Bool, isLink: Bool) -> String {
        func rwx(_ bits: Int) -> String {
            (bits & 4 != 0 ? "r" : "-") + (bits & 2 != 0 ? "w" : "-") + (bits & 1 != 0 ? "x" : "-")
        }
        return (isLink ? "l" : isDirectory ? "d" : "-") + rwx((mode >> 6) & 7) + rwx((mode >> 3) & 7) + rwx(mode & 7)
    }

    /// Recursive size; stops at `timeLimit` and reports `complete == false`.
    func folderSize(_ path: String, timeLimit: TimeInterval = 12) -> FolderSize {
        var result = FolderSize(size: 0, files: 0, folders: 0, complete: true)
        let deadline = Date().addingTimeInterval(timeLimit)
        guard let walker = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: Self.sizeScanKeys,
                                         options: [], errorHandler: { _, _ in true }) else { return result }
        for case let url as URL in walker {
            if Task.isCancelled || Date() > deadline { result.complete = false; break }
            guard let v = try? url.resourceValues(forKeys: Self.sizeScanKeySet) else { continue }
            if v.isSymbolicLink ?? false { continue }
            if v.isDirectory ?? false { result.folders += 1 }
            else { result.files += 1; result.size += Int64(v.fileSize ?? 0) }
        }
        return result
    }

    /// First chunk of a text file. Throws for binary content so the pane shows nothing.
    func readTextPreview(_ path: String, maxBytes: Int = 64 * 1024) throws -> String {
        let cap = min(max(1, maxBytes), 1024 * 1024)
        do {
            let url = URL(fileURLWithPath: path)
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: cap) ?? Data()
            if data.contains(0) {
                if url.pathExtension.lowercased() == "plist",
                   let fullData = try? Data(contentsOf: url, options: .mappedIfSafe),
                   let xml = PreviewSupport.plistXMLString(from: fullData, maxBytes: cap) {
                    return xml
                }
                throw FileOpError("Binary file")
            }
            return String(decoding: data, as: UTF8.self)
        } catch { throw FileOpError(wrapping: error) }
    }

    // MARK: - Archives

    /// Counts all items (files and folders) inside the given source paths.
    func countArchiveItems(in sources: [String]) -> Int {
        var count = 0
        for path in sources {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir) {
                count += 1
                if isDir.boolValue {
                    if let enumerator = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil, options: []) {
                        for _ in enumerator {
                            count += 1
                        }
                    }
                }
            }
        }
        return count
    }

    /// Zips the items (which must share a parent folder) into `destination`.
    func compressZip(
        _ sources: [String],
        into destination: String,
        handle: ProcessHandle? = nil,
        progress: (@Sendable (OpProgress) -> Void)? = nil
    ) throws -> FileItem {
        try compressArchive(
            sources,
            into: destination,
            format: .zip,
            level: .medium,
            handle: handle,
            progress: progress
        )
    }

    /// Compresses the items (which must share a parent folder) into `destination` using the chosen format and compression level.
    func compressArchive(
        _ sources: [String],
        into destination: String,
        archiveName: String? = nil,
        format: ArchiveFormat = .zip,
        level: CompressionLevel = .medium,
        handle: ProcessHandle? = nil,
        progress: (@Sendable (OpProgress) -> Void)? = nil
    ) throws -> FileItem {
        guard let first = sources.first else { throw FileOpError("Nothing to compress.") }
        let parent = PathUtils.parent(first)
        guard sources.allSatisfy({ PathUtils.parent($0) == parent }) else {
            throw FileOpError("Select items from a single folder to compress them.")
        }
        let totalItems = max(countArchiveItems(in: sources), 1)
        let names = sources.map(PathUtils.basename)

        let defaultStem = sources.count == 1 ? ((names[0] as NSString).deletingPathExtension) : "Archive"
        var stem = archiveName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if stem.isEmpty { stem = defaultStem.isEmpty ? "Archive" : defaultStem }
        for ext in [".tar.gz", ".tgz", ".zip", ".7z", ".tar"] {
            if stem.lowercased().hasSuffix(ext) {
                stem = String(stem.dropLast(ext.count))
                break
            }
        }
        if stem.isEmpty { stem = "Archive" }
        let outName = stem + format.extensionName
        let out = uniquePath(in: destination, name: outName)

        progress?(OpProgress(op: .compress, done: 0, total: totalItems, name: ""))

        /// Lines arrive on one pipe-reader thread at a time; the box only exists to satisfy `@Sendable`.
        final class Counter: @unchecked Sendable { var value = 0 }
        let entriesDone = Counter()
        let reporter = ProgressThrottle(progress)

        let binary: String
        let args: [String]
        let levelNum: Int
        switch level {
        case .low: levelNum = 1
        case .medium: levelNum = (format == .sevenZip ? 5 : 6)
        case .compact: levelNum = (format == .sevenZip ? 7 : 8)
        case .maximum: levelNum = 9
        }

        switch format {
        case .zip:
            binary = "/usr/bin/zip"
            args = ["-r", "-X", "-\(levelNum)", out] + names.map { "./" + $0 }
        case .tarGz:
            binary = "/usr/bin/tar"
            args = ["-czvf", out, "--options", "compression-level=\(levelNum)", "--"] + names
        case .sevenZip:
            binary = "/usr/bin/tar"
            args = ["--format=7zip", "-cvf", out, "--options", "compression-level=\(levelNum)", "--"] + names
        }

        let result: ProcessRunner.Output
        do {
            result = try ProcessRunner.runStreaming(
                binary,
                args,
                currentDirectory: parent,
                handle: handle
            ) { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                var entryPath: String?
                if trimmed.hasPrefix("adding:") {
                    let rest = trimmed.dropFirst("adding:".count).trimmingCharacters(in: .whitespaces)
                    entryPath = rest.components(separatedBy: " ").first?.trimmingCharacters(in: CharacterSet(charactersIn: "./")) ?? rest
                } else if trimmed.hasPrefix("a ") {
                    entryPath = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
                }

                if let entryPath, !entryPath.isEmpty {
                    entriesDone.value += 1
                    let displayName = PathUtils.basename(entryPath)
                    let nameToShow = displayName.isEmpty ? entryPath : displayName
                    reporter.report(OpProgress(op: .compress, done: min(entriesDone.value, totalItems),
                                               total: totalItems, name: nameToShow))
                }
            }
        } catch {
            try? fm.removeItem(atPath: out)
            throw error
        }

        if handle?.cancelled == true {
            try? fm.removeItem(atPath: out)
            throw FileOpError("Compression cancelled.")
        }

        guard result.status == 0 else {
            try? fm.removeItem(atPath: out)
            throw FileOpError(result.stderrText.isEmpty ? "Compression failed." : result.stderrText)
        }

        progress?(OpProgress(op: .compress, done: totalItems, total: totalItems, name: ""))
        return try fileItem(at: out)
    }

    // Extraction and browsing live in Archive/ (ArchiveService): one in-process engine for every format.
}
