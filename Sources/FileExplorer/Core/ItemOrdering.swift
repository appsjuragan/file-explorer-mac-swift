import Foundation

/// Sorting, filtering and grouping of directory contents. Pure functions: easy to test
/// and safe to run off the main thread.
enum ItemOrdering {
    struct Settings: Equatable {
        var showHidden: Bool
        var sortKey: SortKey
        var sortDirection: SortDirection
        var groupBy: GroupKey
        /// Gallery view: only pictures, videos and audio files.
        var mediaOnly = false
        /// Quick access folders: always hide `.DS_Store` and `.localized`.
        var hideSystemMetadata = false
    }

    static let alwaysHiddenInQuickAccess: Set<String> = [".ds_store", ".localized"]

    /// Hidden filter + sort. Folders always come first, ties fall back to name order
    /// in both directions (stable, predictable output instead of on-disk order).
    static func visible(_ items: [FileItem], showHidden: Bool, sortKey: SortKey,
                        direction: SortDirection, mediaOnly: Bool = false,
                        hideSystemMetadata: Bool = false) -> [FileItem] {
        let filtered = items.filter {
            if hideSystemMetadata && alwaysHiddenInQuickAccess.contains($0.name.lowercased()) {
                return false
            }
            return (showHidden || !$0.isHidden) && (!mediaOnly || FileKinds.mediaKinds.contains($0.kind))
        }
        let sign = direction == .ascending ? 1 : -1
        return sortedInParallel(filtered) { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            var cmp = 0
            switch sortKey {
            case .name: cmp = compareNames(a, b)
            case .modified: cmp = threeWay(a.modified, b.modified)
            case .deleted: cmp = threeWay(a.deletedAt ?? a.modified, b.deletedAt ?? b.modified)
            case .size: cmp = threeWay(a.size, b.size)
            case .type:
                cmp = threeWay(a.kind.rawValue, b.kind.rawValue)       // ASCII identifiers: no Foundation round-trip
                if cmp == 0 { cmp = a.ext.compare(b.ext).rawValue }
                if cmp == 0 { cmp = compareNames(a, b) }
            case .location:
                let locA = a.originalLocation ?? PathUtils.parent(a.path)
                let locB = b.originalLocation ?? PathUtils.parent(b.path)
                cmp = locA.localizedStandardCompare(locB).rawValue
                if cmp == 0 { cmp = compareNames(a, b) }
            }
            if cmp != 0 { return cmp * sign < 0 }
            let nameCmp = compareNames(a, b)
            if nameCmp != 0 { return nameCmp < 0 }
            let delCmp = threeWay(a.deletedAt ?? a.modified, b.deletedAt ?? b.modified)
            if delCmp != 0 { return delCmp > 0 }
            return a.path.localizedStandardCompare(b.path).rawValue < 0
        }
    }

    /// Below this many items one core is quick enough.
    static let parallelSortMinimum = 4_000
    private static let maxSortRuns = 8

    /// Sorts equal runs at the same time, one per core, then merges them pairwise. Finder-style
    /// name comparison is slow, so in a folder with tens of thousands of files this is most of
    /// the time between opening the folder and seeing it.
    static func sortedInParallel(_ items: [FileItem], by precedes: (FileItem, FileItem) -> Bool) -> [FileItem] {
        guard items.count >= parallelSortMinimum else { return items.sorted(by: precedes) }
        let runCount = max(1, min(ProcessInfo.processInfo.activeProcessorCount, maxSortRuns))
        let share = (items.count + runCount - 1) / runCount
        var runs = concurrentMap(runCount) { run in
            items[min(run * share, items.count)..<min((run + 1) * share, items.count)].sorted(by: precedes)
        }
        while runs.count > 1 {
            let sorted = runs
            runs = concurrentMap((sorted.count + 1) / 2) { pair in
                let second = pair * 2 + 1
                return second < sorted.count ? merge(sorted[pair * 2], sorted[second], by: precedes) : sorted[pair * 2]
            }
        }
        return runs[0]
    }

    private static func merge(_ a: [FileItem], _ b: [FileItem], by precedes: (FileItem, FileItem) -> Bool) -> [FileItem] {
        var merged: [FileItem] = []
        merged.reserveCapacity(a.count + b.count)
        var i = 0, j = 0
        while i < a.count && j < b.count {
            if precedes(b[j], a[i]) { merged.append(b[j]); j += 1 } else { merged.append(a[i]); i += 1 }
        }
        merged.append(contentsOf: a[i...])
        merged.append(contentsOf: b[j...])
        return merged
    }

    /// Finder/Explorer-style natural order: "file2" < "file10", case-insensitive.
    static func compareNames(_ a: FileItem, _ b: FileItem) -> Int {
        a.name.localizedStandardCompare(b.name).rawValue
    }

    private static func threeWay<T: Comparable>(_ a: T, _ b: T) -> Int {
        a < b ? -1 : (a > b ? 1 : 0)
    }

    static func sections(_ visible: [FileItem], groupBy: GroupKey, now: Date = Date(),
                         calendar: Calendar = .current) -> [ItemSection] {
        guard groupBy != .none else { return [ItemSection(label: "", items: visible)] }
        // Calendar math once per layout, not once per item.
        let startOfToday = calendar.startOfDay(for: now).timeIntervalSince1970
        var buckets: [String: [FileItem]] = [:]
        var order: [String] = []
        for item in visible {
            let label = groupLabel(item, key: groupBy, startOfToday: startOfToday)
            if buckets[label] == nil { order.append(label) }
            buckets[label, default: []].append(item)
        }
        return order.map { ItemSection(label: $0, items: buckets[$0] ?? []) }
    }

    /// Items whose details changed while every item kept its place; `nil` when the list itself
    /// differs (something was added, removed, renamed or moved) and must be laid out again.
    static func changesInPlace(from old: [ItemSection], to new: [ItemSection]) -> [FileItem]? {
        guard old.count == new.count else { return nil }
        var changed: [FileItem] = []
        for (before, after) in zip(old, new) {
            guard before.label == after.label, before.items.count == after.items.count else { return nil }
            for (oldItem, newItem) in zip(before.items, after.items) where oldItem != newItem {
                guard oldItem.path == newItem.path else { return nil }
                changed.append(newItem)
            }
        }
        return changed
    }

    static func groupLabel(_ item: FileItem, key: GroupKey, now: Date, calendar: Calendar) -> String {
        groupLabel(item, key: key, startOfToday: calendar.startOfDay(for: now).timeIntervalSince1970)
    }

    private static func groupLabel(_ item: FileItem, key: GroupKey, startOfToday: TimeInterval) -> String {
        switch key {
        case .none: return ""
        case .name:
            // Only the first character matters; don't upper-case the whole name.
            guard let c = item.name.first.flatMap({ String($0).uppercased().first }), c.isASCII, c.isLetter else { return "#" }
            return String(c)
        case .type: return item.isDirectory ? "Folders" : FileKinds.label(for: item)
        case .size: return sizeGroup(item.size, isDirectory: item.isDirectory)
        case .modified: return modifiedGroup(item.modified, startOfToday: startOfToday)
        }
    }

    static func sizeGroup(_ size: Int64, isDirectory: Bool) -> String {
        if isDirectory { return "Folders" }
        if size == 0 { return "Empty" }
        if size < 16 * 1024 { return "Tiny (0–16 KB)" }
        if size < 1024 * 1024 { return "Small (16 KB–1 MB)" }
        if size < 128 * 1024 * 1024 { return "Medium (1–128 MB)" }
        if size < 1024 * 1024 * 1024 { return "Large (128 MB–1 GB)" }
        return "Huge (> 1 GB)"
    }

    static func modifiedGroup(_ epoch: TimeInterval, now: Date, calendar: Calendar) -> String {
        modifiedGroup(epoch, startOfToday: calendar.startOfDay(for: now).timeIntervalSince1970)
    }

    private static func modifiedGroup(_ epoch: TimeInterval, startOfToday: TimeInterval) -> String {
        let day: TimeInterval = 86_400
        if epoch >= startOfToday { return "Today" }
        if epoch >= startOfToday - day { return "Yesterday" }
        if epoch >= startOfToday - 7 * day { return "Earlier this week" }
        if epoch >= startOfToday - 30 * day { return "Earlier this month" }
        if epoch >= startOfToday - 365 * day { return "Earlier this year" }
        return "A long time ago"
    }
}
