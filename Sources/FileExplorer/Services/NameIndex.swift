import CoreServices
import Darwin
import Foundation

/// In-memory index of file and folder names under the home folder, for instant search.
///
/// Built for Apple silicon's two kinds of cores and unified memory:
/// - All names live in one contiguous byte buffer plus three flat arrays (about 35 MB per
///   million items), so a search is a linear pass over memory the prefetcher handles well,
///   split across the performance cores. No per-item objects, no pointer chasing.
/// - Crawling uses plain `readdir` (names and types only, no per-file `stat`) on a
///   utility-priority queue, which macOS schedules on the efficiency cores.
/// - The disk is crawled in full once. After that macOS reports which folders changed
///   (FSEvents), and the next search reads only those again. Between searches the index only
///   notes changed folder names, and it does not update in Low Power Mode or when the Mac is hot.
///
/// Hidden items, `~/Library`, packages (apps, photo libraries) and build folders are left
/// out. Names are kept in memory only and never written to disk.
final class NameIndex: @unchecked Sendable {
    static let shared = NameIndex()

    /// Searches closer together than this share one update.
    private static let minRefreshInterval: TimeInterval = 5
    /// Safety net for changes FSEvents never reported (e.g. another volume mounted in the home folder).
    private static let maxCrawlAge: TimeInterval = 60 * 60
    /// More changed folders than this are cheaper to handle with a full crawl.
    private static let maxChangedFolders = 5_000
    private static let eventLatency: TimeInterval = 2
    private static let maxSearchWorkers = 8
    private static let maxQueryBytes = 255

    private let buildQueue = DispatchQueue(label: "fe.name-index", qos: .utility)
    private let eventQueue = DispatchQueue(label: "fe.name-index.events", qos: .utility)

    // Guarded by `lock`.
    private let lock = NSLock()
    private var snapshot: NameSnapshot?
    /// Bumped with every new snapshot.
    private var revision = 0
    private var root: String?
    /// Bumped whenever the index is switched off or released, so a running crawl stops.
    private var generation = 0
    /// `ProcessInfo.systemUptime` of the last full crawl and of the last update.
    private var crawledAt: TimeInterval = 0
    private var checkedAt: TimeInterval = 0
    private var events: FileEventStream?
    /// Folders, relative to `root`, whose listing changed since the last update.
    private var changedFolders: Set<String> = []
    private var needsFullCrawl = false

    private init() {}

    // MARK: - Switching on and off

    func setEnabled(_ enabled: Bool, root newRoot: String) {
        let wasEnabled = synchronized { () -> Bool in
            defer { root = enabled ? newRoot : nil }
            return root != nil
        }
        if !enabled { releaseMemory() }
        if enabled && !wasEnabled {
            buildQueue.async { [self] in refresh() }
        }
    }

    /// Frees the index (memory pressure). It stays enabled and is rebuilt by the next search.
    func releaseMemory() {
        // Stopping the stream can wait for its handler, which takes the lock: let go of it after unlocking.
        let stopped = synchronized { () -> FileEventStream? in
            defer { events = nil }
            snapshot = nil
            changedFolders = []
            generation += 1
            return events
        }
        withExtendedLifetime(stopped) {}
    }

    // MARK: - Searching

    /// Paths of items inside `folder` that match `query` the way the disk search does: every
    /// word must appear in the name, and `.pdf`, `*.pdf` or `ext:pdf` filter by extension.
    /// `nil` when the index cannot answer: switched off, not built yet, `folder` not indexed,
    /// a size filter, or non-ASCII characters (those need Unicode-aware matching).
    func search(_ query: String, under folder: String, limit: Int = 500) -> [String]? {
        guard let current = synchronized({ snapshot }), limit > 0 else { return nil }
        let parsed = SearchQuery(query)
        guard !parsed.isEmpty, parsed.minSize == nil, parsed.maxSize == nil,
              query.utf8.count <= Self.maxQueryBytes,
              query.utf8.allSatisfy({ $0 < 0x80 && $0 != 0 }) else { return nil }
        guard let relative = Self.relativePath(folder, to: [current.root]),
              let folderItem = current.folder(at: relative) else { return nil }

        let pattern = NamePattern(words: parsed.nameNeedles, fileExtension: parsed.requiredExtension)
        let range = current.subtree(of: folderItem)
        guard !range.isEmpty else { return [] }
        let workers = min(ProcessInfo.processInfo.activeProcessorCount, Self.maxSearchWorkers, range.count)
        let share = (range.count + workers - 1) / workers
        let matches = concurrentMap(workers) { worker in
            let first = min(range.lowerBound + worker * share, range.upperBound)
            return current.matches(for: pattern, in: first..<min(first + share, range.upperBound), limit: limit)
        }
        let hits = matches.joined().prefix(limit)
        // An index that ran out of room can't rule anything out; the disk search can.
        if hits.isEmpty && current.isFull { return nil }
        return hits.map(current.path(of:))
    }

    // MARK: - Updating

    /// Brings the index up to date when it is missing or was not checked for a few seconds,
    /// and returns once that is done. True when a newer index is available afterwards.
    func rebuildIfStale() async -> Bool {
        guard isStale, Self.systemAllowsBackgroundWork else { return false }
        let before = synchronized { revision }
        return await withCheckedContinuation { continuation in
            buildQueue.async { [self] in
                refresh()
                // An update already queued ahead of this one may have done the work.
                continuation.resume(returning: synchronized { revision } != before)
            }
        }
    }

    private var isStale: Bool {
        synchronized {
            root != nil && (snapshot == nil || ProcessInfo.processInfo.systemUptime - checkedAt > Self.minRefreshInterval)
        }
    }

    /// Automatic updates wait while the Mac is saving energy or running hot.
    private static var systemAllowsBackgroundWork: Bool {
        let info = ProcessInfo.processInfo
        if info.isLowPowerModeEnabled { return false }
        return info.thermalState == .nominal || info.thermalState == .fair
    }

    /// Runs on `buildQueue` (one update at a time).
    private func refresh() {
        guard let (target, startedAt) = synchronized({ root.map { ($0, generation) } }) else { return }
        let stream = watchForChanges(in: target, startedAt: startedAt)
        stream?.flush()

        let now = ProcessInfo.processInfo.systemUptime
        let (previous, changed) = synchronized { () -> (NameSnapshot?, Set<String>) in
            let mustCrawl = needsFullCrawl || stream == nil || now - crawledAt > Self.maxCrawlAge
            defer { changedFolders = []; needsFullCrawl = false }
            return (mustCrawl ? nil : snapshot, changedFolders)
        }
        if previous != nil && changed.isEmpty {
            synchronized { checkedAt = now }
            return
        }

        let built = NameSnapshot.crawl(root: target, reusing: previous, changedFolders: changed) { [self] in
            synchronized { generation != startedAt }
        }
        guard let built else { return }
        synchronized {
            guard generation == startedAt, root == target else { return }
            snapshot = built
            revision += 1
            checkedAt = ProcessInfo.processInfo.systemUptime
            if previous == nil { crawledAt = checkedAt }
        }
    }

    /// The stream is started before the first crawl, so changes made during it are not missed.
    private func watchForChanges(in root: String, startedAt: Int) -> FileEventStream? {
        if let running = synchronized({ events }) { return running }
        // FSEvents reports resolved paths ("/private/var/…", "/System/Volumes/Data/…").
        let resolved = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        let spellings = [root, resolved, "/private" + root, "/System/Volumes/Data" + resolved]
        let stream = FileEventStream(path: root, latency: Self.eventLatency, flags: 0, queue: eventQueue,
                                     excluding: NameSnapshot.skippedAtRoot.map { root + "/" + $0 }) { [weak self] paths, flags in
            self?.noteChanges(paths, flags: flags, rootSpellings: spellings)
        }
        return synchronized {
            guard generation == startedAt else { return nil }
            events = stream
            return stream
        }
    }

    private func noteChanges(_ paths: [String], flags: [FSEventStreamEventFlags], rootSpellings: [String]) {
        let lostTrack = flags.contains { $0 & (FileEventStream.rescanFlags | FileEventStream.rootChangedFlag) != 0 }
        let folders = paths.compactMap { Self.relativePath($0, to: rootSpellings) }.filter(NameSnapshot.covers)
        synchronized {
            changedFolders.formUnion(folders)
            if lostTrack || changedFolders.count > Self.maxChangedFolders {
                needsFullCrawl = true
                changedFolders = []
            }
        }
    }

    /// `path` below the first of `roots` that holds it, without slashes at the ends ("" for the root itself).
    private static func relativePath(_ path: String, to roots: [String]) -> String? {
        for root in roots where PathUtils.isInside(path, root: root) {
            return path.dropFirst(root.count).split(separator: "/").joined(separator: "/")
        }
        return nil
    }

    private func synchronized<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

// MARK: - Pattern

/// What a name must contain, as lower-case ASCII bytes.
struct NamePattern {
    let words: [[UInt8]]
    /// ".pdf" for the extension "pdf"; empty when any extension will do.
    let suffix: [UInt8]

    init(words: [String], fileExtension: String?) {
        self.words = words.map { $0.utf8.map(Self.fold) }
        suffix = fileExtension.map { "." + $0 }.map { $0.utf8.map(Self.fold) } ?? []
    }

    /// ASCII upper case to lower case; every other byte unchanged.
    static func fold(_ byte: UInt8) -> UInt8 {
        byte &- 65 < 26 ? byte | 0x20 : byte
    }

    /// Whether the name at `start..<end` of `names` fits. Runs once per indexed item.
    func matches(_ names: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) -> Bool {
        if !suffix.isEmpty {
            guard end - start >= suffix.count, Self.contains(suffix, in: names, from: end - suffix.count, to: end) else { return false }
        }
        for word in words where !Self.contains(word, in: names, from: start, to: end) { return false }
        return true
    }

    private static func contains(_ word: [UInt8], in names: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) -> Bool {
        word.withUnsafeBufferPointer { word in
            guard let firstByte = word.first else { return true }
            let lastStart = end - word.count
            var position = start
            while position <= lastStart {
                if fold(names[position]) == firstByte {
                    var offset = 1
                    while offset < word.count && fold(names[position + offset]) == word[offset] { offset += 1 }
                    if offset == word.count { return true }
                }
                position += 1
            }
            return false
        }
    }
}

// MARK: - Snapshot

/// One finished crawl. Not changed afterwards, so searches read it without locking.
///
/// A folder's items are stored next to each other, and so is everything below it: the walk
/// finishes one folder's whole subtree before it starts the next. Searching a folder is
/// therefore a scan of one range.
struct NameSnapshot {
    /// The root folder's place in `parents`: it is not an item itself.
    static let rootItem: Int32 = -1
    private static let noItem: Int32 = -2
    private static let maxItems = 2_000_000
    private static let maxNameBytes = 96 << 20
    /// Folders that are listed but not entered.
    private static let packageSuffixes = [".app", ".framework", ".bundle", ".plugin", ".photoslibrary",
                                          ".musiclibrary", ".tvlibrary", ".xcarchive", ".lproj"]
    private static let skippedFolderNames: Set<String> = ["node_modules", "DerivedData", "__pycache__"]
    static let skippedAtRoot: Set<String> = ["Library"]

    let root: String
    /// Every name, each followed by a zero byte.
    private var names: [UInt8] = []
    /// Where each item's name starts in `names`.
    private var nameStarts: [UInt32] = []
    /// The folder holding each item.
    private var parents: [Int32] = []
    /// A folder's first item; `noItem` for files and empty folders.
    private var firstChildren: [Int32] = []
    private var firstRootChild = noItem
    /// The same folder in two crawls: a different one can turn up under an old name.
    private struct FolderKey: Hashable {
        let name: String
        let id: UInt64
    }

    /// File numbers of the folders that were entered.
    private var folderIDs: [Int32: UInt64] = [:]

    private init(root: String) { self.root = root }

    var count: Int { nameStarts.count }
    var isFull: Bool { count >= Self.maxItems || names.count >= Self.maxNameBytes }

    // MARK: Building

    /// Depth-first walk with `readdir`. Folders of `previous` that are not in `changedFolders`
    /// are copied from it instead of being read again. Stops quietly at the size limits.
    /// `nil` when cancelled.
    static func crawl(root: String, reusing previous: NameSnapshot? = nil, changedFolders: Set<String> = [],
                      isCancelled: () -> Bool = { false }) -> NameSnapshot? {
        var built = NameSnapshot(root: root)
        built.reserveCapacity(items: previous.map { $0.count + 1_024 } ?? 1 << 17, bytes: previous?.names.count ?? 4 << 20)
        // Changed folders the previous crawl did not hold are new; their parent changed as well.
        let changed = Set(changedFolders.compactMap { previous?.folder(at: $0) })

        /// Folders still to list, with the same folder's place in `previous`.
        var pending: [(item: Int32, old: Int32?)] = [(rootItem, previous == nil ? nil : rootItem)]
        while let (folder, old) = pending.popLast(), !built.isFull {
            if isCancelled() { return nil }
            if let previous, let old, !changed.contains(old) {
                built.copyItems(of: old, in: previous, into: folder) { pending.append(($0, $1)) }
            } else {
                // shortcut: a folder renamed away and back with changes made in between keeps its old
                // listing until the next full crawl, compare folder dates if that is ever noticed.
                let known = old.flatMap { previous?.subfolders(of: $0) } ?? [:]
                built.readItems(into: folder) { pending.append(($0, known[$1])) }
            }
        }
        return built
    }

    private mutating func reserveCapacity(items: Int, bytes: Int) {
        names.reserveCapacity(bytes)
        nameStarts.reserveCapacity(items)
        parents.reserveCapacity(items)
        firstChildren.reserveCapacity(items)
    }

    /// `found` gets each folder to enter, and what identifies it.
    private mutating func readItems(into folder: Int32, found: (Int32, FolderKey) -> Void) {
        guard let stream = opendir(folder == Self.rootItem ? root : path(of: Int(folder))) else { return }
        defer { closedir(stream) }
        while !isFull, let entry = readdir(stream) {
            let type = Int32(entry.pointee.d_type)
            // Links are neither listed nor followed, so the walk cannot loop.
            guard type == DT_REG || type == DT_DIR else { continue }
            let length = Int(entry.pointee.d_namlen)
            guard length > 0 else { continue }
            withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                tuple.withMemoryRebound(to: UInt8.self, capacity: length) { start in
                    let name = UnsafeBufferPointer(start: start, count: length)
                    // Hidden items, and the "." and ".." entries.
                    guard name[0] != 0x2E else { return }
                    let item = append(name, in: folder)
                    guard type == DT_DIR else { return }
                    let folderName = String(decoding: name, as: UTF8.self)
                    if Self.shouldEnter(folderName, isAtRoot: folder == Self.rootItem) {
                        let id = UInt64(entry.pointee.d_ino)
                        folderIDs[item] = id
                        found(item, FolderKey(name: folderName, id: id))
                    }
                }
            }
        }
    }

    /// `found` gets each folder to enter: its place here, and in `previous`.
    private mutating func copyItems(of old: Int32, in previous: NameSnapshot, into folder: Int32,
                                    found: (Int32, Int32) -> Void) {
        for child in previous.children(of: old) {
            let item = append(previous.names[previous.nameRange(of: child)], in: folder)
            if let id = previous.folderIDs[Int32(child)] {
                folderIDs[item] = id
                found(item, Int32(child))
            }
        }
    }

    private mutating func append<Name: Collection>(_ name: Name, in folder: Int32) -> Int32 where Name.Element == UInt8 {
        let item = Int32(count)
        nameStarts.append(UInt32(names.count))
        names.append(contentsOf: name)
        names.append(0)
        parents.append(folder)
        firstChildren.append(Self.noItem)
        if folder == Self.rootItem {
            if firstRootChild == Self.noItem { firstRootChild = item }
        } else if firstChildren[Int(folder)] == Self.noItem {
            firstChildren[Int(folder)] = item
        }
        return item
    }

    private static func shouldEnter(_ name: String, isAtRoot: Bool) -> Bool {
        if isAtRoot && skippedAtRoot.contains(name) { return false }
        if skippedFolderNames.contains(name) { return false }
        return !packageSuffixes.contains { name.hasSuffix($0) }
    }

    /// True when the crawl enters every folder on the way to `relativePath`, and that folder itself.
    static func covers(_ relativePath: String) -> Bool {
        relativePath.split(separator: "/").enumerated().allSatisfy { depth, name in
            !name.hasPrefix(".") && shouldEnter(String(name), isAtRoot: depth == 0)
        }
    }

    // MARK: Reading

    private func nameRange(of item: Int) -> Range<Int> {
        // The name ends one byte before the next one starts (its zero byte).
        Int(nameStarts[item])..<(item + 1 < count ? Int(nameStarts[item + 1]) : names.count) - 1
    }

    private func name(of item: Int) -> String { String(decoding: names[nameRange(of: item)], as: UTF8.self) }

    func path(of item: Int) -> String {
        var components: [String] = []
        var current = Int32(item)
        while current >= 0 {
            components.append(name(of: Int(current)))
            current = parents[Int(current)]
        }
        return root + "/" + components.reversed().joined(separator: "/")
    }

    private func children(of folder: Int32) -> Range<Int> {
        let first = folder == Self.rootItem ? firstRootChild : firstChildren[Int(folder)]
        guard first != Self.noItem else { return 0..<0 }
        var end = Int(first)
        while end < count && parents[end] == folder { end += 1 }
        return Int(first)..<end
    }

    private func subfolders(of folder: Int32) -> [FolderKey: Int32] {
        var found: [FolderKey: Int32] = [:]
        for child in children(of: folder) {
            if let id = folderIDs[Int32(child)] { found[FolderKey(name: name(of: child), id: id)] = Int32(child) }
        }
        return found
    }

    /// The indexed folder at a path relative to the root; `nil` when the crawl did not enter it.
    func folder(at relativePath: String) -> Int32? {
        var folder = Self.rootItem
        for component in relativePath.split(separator: "/") {
            guard let next = children(of: folder).first(where: { folderIDs[Int32($0)] != nil && name(of: $0) == component }) else {
                return nil
            }
            folder = Int32(next)
        }
        return folder
    }

    /// Every item below `folder`.
    func subtree(of folder: Int32) -> Range<Int> {
        guard folder != Self.rootItem else { return 0..<count }
        let first = children(of: folder).lowerBound
        guard !children(of: folder).isEmpty else { return 0..<0 }
        // Items below the folder come first, all others after them: find where that flips.
        var low = first, high = count
        while low < high {
            let middle = (low + high) / 2
            if isItem(middle, below: folder) { low = middle + 1 } else { high = middle }
        }
        return first..<low
    }

    private func isItem(_ item: Int, below folder: Int32) -> Bool {
        var current = parents[item]
        // An item always comes after the folder that holds it.
        while current > folder { current = parents[Int(current)] }
        return current == folder
    }

    func matches(for pattern: NamePattern, in range: Range<Int>, limit: Int) -> [Int] {
        var hits: [Int] = []
        names.withUnsafeBufferPointer { names in
            nameStarts.withUnsafeBufferPointer { starts in
                for item in range {
                    let end = (item + 1 < starts.count ? Int(starts[item + 1]) : names.count) - 1
                    guard pattern.matches(names, from: Int(starts[item]), to: end) else { continue }
                    hits.append(item)
                    if hits.count >= limit { break }
                }
            }
        }
        return hits
    }
}
