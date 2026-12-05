import Darwin
import Foundation

/// In-memory index of file and folder names under the home folder, for instant search.
///
/// Built for Apple silicon's two kinds of cores and unified memory:
/// - All names live in one contiguous byte buffer plus two flat arrays (about 30 MB per
///   million items), so a search is a linear pass over memory the prefetcher handles well,
///   split across the performance cores. No per-item objects, no pointer chasing.
/// - Crawling uses plain `readdir` (names and types only, no per-file `stat`) on a
///   utility-priority queue, which macOS schedules on the efficiency cores.
/// - The index does no background work of its own: it is rebuilt when a search finds it has
///   aged, never on a timer, and not at all in Low Power Mode or when the Mac is hot.
///
/// Hidden items, `~/Library`, packages (apps, photo libraries) and build folders are left
/// out. Names are kept in memory only and never written to disk.
final class NameIndex: @unchecked Sendable {
    static let shared = NameIndex()

    /// One finished crawl. Immutable, so searches read it without locking.
    private struct Snapshot {
        let root: String
        /// Every name, each followed by a zero byte.
        let names: [UInt8]
        /// Where each item's name starts in `names`.
        let nameStarts: [UInt32]
        /// Index of the folder holding each item; -1 for items directly in `root`.
        let parents: [Int32]
        /// `ProcessInfo.systemUptime` when the crawl finished.
        let builtAt: TimeInterval
    }

    private static let maxItems = 2_000_000
    private static let maxNameBytes = 96 << 20
    /// A search older than this triggers a rebuild.
    private static let maxAge: TimeInterval = 60
    private static let maxSearchWorkers = 8
    private static let maxQueryBytes = 255
    /// Folders that are listed but not entered.
    private static let packageSuffixes = [".app", ".framework", ".bundle", ".plugin", ".photoslibrary",
                                          ".musiclibrary", ".tvlibrary", ".xcarchive", ".lproj"]
    private static let skippedFolderNames: Set<String> = ["node_modules", "DerivedData", "__pycache__"]
    private static let skippedAtRoot: Set<String> = ["Library"]

    private let lock = NSLock()
    private let buildQueue = DispatchQueue(label: "fe.name-index", qos: .utility)
    private var snapshot: Snapshot?
    private var root: String?
    /// Bumped whenever the index is switched off or released, so a running crawl stops.
    private var generation = 0

    private init() {}

    // MARK: - Switching on and off

    func setEnabled(_ enabled: Bool, root newRoot: String) {
        lock.lock()
        let wasEnabled = root != nil
        if enabled {
            root = newRoot
        } else {
            root = nil
            snapshot = nil
            generation += 1
        }
        lock.unlock()
        if enabled && !wasEnabled {
            buildQueue.async { [self] in _ = rebuild(onlyIfStale: true) }
        }
    }

    /// Frees the index (memory pressure). It stays enabled and is rebuilt by the next search.
    func releaseMemory() {
        lock.lock()
        snapshot = nil
        generation += 1
        lock.unlock()
    }

    // MARK: - Searching

    /// Paths of items whose name contains `query` (ASCII case-insensitive), inside `folder`.
    /// `nil` when the index cannot answer: switched off, not built yet, `folder` outside the
    /// indexed tree, or a query with non-ASCII characters (those need Unicode-aware matching,
    /// which the regular disk search does).
    func search(_ query: String, under folder: String, limit: Int = 500) -> [String]? {
        lock.lock()
        let current = snapshot
        lock.unlock()
        guard let current, limit > 0 else { return nil }

        let isRoot = folder == current.root
        guard isRoot || folder.hasPrefix(current.root + "/") else { return nil }
        // Inside a folder the index left out (hidden, a package, a build folder) it knows nothing.
        guard isRoot || Self.isCovered(folder, root: current.root) else { return nil }

        let needle = Array(query.utf8)
        guard !needle.isEmpty, needle.count <= Self.maxQueryBytes,
              needle.allSatisfy({ $0 < 0x80 && $0 != 0 }) else { return nil }
        let folded = needle.map(Self.fold)

        let matches = Self.matchingItems(in: current, needle: folded, limitPerWorker: limit * 4)
        let prefix = folder + "/"
        var paths: [String] = []
        for item in matches {
            let path = Self.path(of: item, in: current)
            if isRoot || path.hasPrefix(prefix) {
                paths.append(path)
                if paths.count >= limit { break }
            }
        }
        return paths
    }

    /// Rebuilds the index when it is missing or has aged, and returns once that is done.
    /// True when a newer index is available afterwards; false when nothing changed (fresh,
    /// switched off, or the Mac should not be loaded right now).
    func rebuildIfStale() async -> Bool {
        guard isStale, Self.systemAllowsBackgroundWork else { return false }
        let before = builtAt
        return await withCheckedContinuation { continuation in
            buildQueue.async { [self] in
                // A crawl already queued ahead of this one may have done the work.
                _ = rebuild(onlyIfStale: true)
                let after = builtAt
                continuation.resume(returning: after != nil && after != before)
            }
        }
    }

    private var builtAt: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return snapshot?.builtAt
    }

    private var isStale: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard root != nil else { return false }
        guard let snapshot else { return true }
        return ProcessInfo.processInfo.systemUptime - snapshot.builtAt > Self.maxAge
    }

    /// Automatic rebuilds wait while the Mac is saving energy or running hot.
    private static var systemAllowsBackgroundWork: Bool {
        let info = ProcessInfo.processInfo
        if info.isLowPowerModeEnabled { return false }
        return info.thermalState == .nominal || info.thermalState == .fair
    }

    // MARK: - Building

    /// Runs on `buildQueue` (one crawl at a time). Returns true when a new index was stored.
    private func rebuild(onlyIfStale: Bool) -> Bool {
        if onlyIfStale && !isStale { return false }
        lock.lock()
        let target = root
        let startedAt = generation
        lock.unlock()
        guard let target else { return false }

        let built = Self.crawl(root: target) { [self] in
            lock.lock()
            defer { lock.unlock() }
            return generation != startedAt
        }
        guard let built else { return false }

        lock.lock()
        defer { lock.unlock() }
        guard generation == startedAt, root == target else { return false }
        snapshot = built
        return true
    }

    /// Depth-first walk with `readdir`. Stops quietly at the size limits: a partial index
    /// still answers, and the regular search covers what it missed.
    private static func crawl(root: String, isCancelled: () -> Bool) -> Snapshot? {
        var names: [UInt8] = []
        var nameStarts: [UInt32] = []
        var parents: [Int32] = []
        names.reserveCapacity(4 << 20)
        nameStarts.reserveCapacity(1 << 17)
        parents.reserveCapacity(1 << 17)

        var pending: [(path: String, item: Int32)] = [(root, -1)]
        var isFull = false
        while !isFull, let folder = pending.popLast() {
            if isCancelled() { return nil }
            guard let stream = opendir(folder.path) else { continue }
            defer { closedir(stream) }

            while let entry = readdir(stream) {
                let type = Int32(entry.pointee.d_type)
                // Links are neither listed nor followed, so the walk cannot loop.
                guard type == DT_REG || type == DT_DIR else { continue }
                let length = Int(entry.pointee.d_namlen)
                guard length > 0 else { continue }

                var folderName: String?
                let isListed = withUnsafePointer(to: &entry.pointee.d_name) { tuple -> Bool in
                    tuple.withMemoryRebound(to: UInt8.self, capacity: length) { name -> Bool in
                        // Hidden items, and the "." and ".." entries.
                        guard name[0] != 0x2E else { return false }
                        let bytes = UnsafeBufferPointer(start: name, count: length)
                        nameStarts.append(UInt32(names.count))
                        names.append(contentsOf: bytes)
                        names.append(0)
                        if type == DT_DIR { folderName = String(decoding: bytes, as: UTF8.self) }
                        return true
                    }
                }
                guard isListed else { continue }
                parents.append(folder.item)

                if let folderName, shouldEnter(folderName, isAtRoot: folder.item == -1) {
                    pending.append((folder.path + "/" + folderName, Int32(nameStarts.count - 1)))
                }
                if nameStarts.count >= maxItems || names.count >= maxNameBytes {
                    isFull = true
                    break
                }
            }
        }
        return Snapshot(root: root, names: names, nameStarts: nameStarts, parents: parents,
                        builtAt: ProcessInfo.processInfo.systemUptime)
    }

    private static func shouldEnter(_ name: String, isAtRoot: Bool) -> Bool {
        if isAtRoot && skippedAtRoot.contains(name) { return false }
        if skippedFolderNames.contains(name) { return false }
        return !packageSuffixes.contains { name.hasSuffix($0) }
    }

    /// True when every folder between `root` and `folder` is one the crawl enters.
    private static func isCovered(_ folder: String, root: String) -> Bool {
        let relative = folder.dropFirst(root.count + 1)
        var isAtRoot = true
        for component in relative.split(separator: "/") {
            let name = String(component)
            if name.hasPrefix(".") || !shouldEnter(name, isAtRoot: isAtRoot) { return false }
            isAtRoot = false
        }
        return true
    }

    // MARK: - Scanning

    /// ASCII upper case to lower case; every other byte unchanged.
    private static func fold(_ byte: UInt8) -> UInt8 {
        byte &- 65 < 26 ? byte | 0x20 : byte
    }

    /// Item indexes whose name contains `needle`, in index order. The items are split into
    /// equal ranges, one per core.
    private static func matchingItems(in snapshot: Snapshot, needle: [UInt8], limitPerWorker: Int) -> [Int] {
        let itemCount = snapshot.nameStarts.count
        guard itemCount > 0 else { return [] }
        let workers = max(1, min(ProcessInfo.processInfo.activeProcessorCount, maxSearchWorkers, itemCount))
        let share = (itemCount + workers - 1) / workers
        var found = [[Int]](repeating: [], count: workers)

        found.withUnsafeMutableBufferPointer { buffer in
            // Each worker writes only its own slot.
            let results = buffer
            snapshot.names.withUnsafeBufferPointer { names in
                snapshot.nameStarts.withUnsafeBufferPointer { starts in
                    needle.withUnsafeBufferPointer { pattern in
                        DispatchQueue.concurrentPerform(iterations: workers) { worker in
                            let first = worker * share
                            let end = min(itemCount, first + share)
                            var hits: [Int] = []
                            var item = first
                            while item < end {
                                let nameStart = Int(starts[item])
                                // The name ends one byte before the next one starts (its zero byte).
                                let nameEnd = (item + 1 < itemCount ? Int(starts[item + 1]) : names.count) - 1
                                if contains(names, from: nameStart, to: nameEnd, pattern) {
                                    hits.append(item)
                                    if hits.count >= limitPerWorker { break }
                                }
                                item += 1
                            }
                            results[worker] = hits
                        }
                    }
                }
            }
        }
        return found.flatMap { $0 }
    }

    private static func contains(_ names: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int,
                                 _ pattern: UnsafeBufferPointer<UInt8>) -> Bool {
        let length = pattern.count
        guard end - start >= length else { return false }
        let firstByte = pattern[0]
        let lastStart = end - length
        var position = start
        while position <= lastStart {
            if fold(names[position]) == firstByte {
                var offset = 1
                while offset < length && fold(names[position + offset]) == pattern[offset] { offset += 1 }
                if offset == length { return true }
            }
            position += 1
        }
        return false
    }

    private static func path(of item: Int, in snapshot: Snapshot) -> String {
        var components: [String] = []
        var current = item
        while current >= 0 {
            let start = Int(snapshot.nameStarts[current])
            let end = (current + 1 < snapshot.nameStarts.count ? Int(snapshot.nameStarts[current + 1]) : snapshot.names.count) - 1
            components.append(String(decoding: snapshot.names[start..<end], as: UTF8.self))
            current = Int(snapshot.parents[current])
        }
        return snapshot.root + "/" + components.reversed().joined(separator: "/")
    }
}
