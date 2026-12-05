import Foundation

/// A file or folder as shown when browsing an archive.
struct ArchiveNode: Sendable {
    let name: String
    /// Sanitised path inside the archive, "/"-separated; "" for the root.
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modified: TimeInterval
    /// Index into the reader's entries, or -1 for a folder the archive only implies.
    let entryIndex: Int
    let isEncrypted: Bool
    let isSymbolicLink: Bool
}

/// Folder tree built once from an archive's flat entry list, so opening any folder inside
/// it is a dictionary lookup instead of a scan.
///
/// This is also the security boundary for names: entries whose path is absolute, climbs
/// with ".." or contains NUL never get a node, so they can't be listed or extracted.
final class ArchiveIndex: @unchecked Sendable {
    private var nodes: [ArchiveNode] = []
    private var children: [[Int32]] = []
    private var indexByPath: [String: Int32] = [:]
    /// Entries left out because their path was unsafe or clashed with another entry.
    private(set) var skippedEntries = 0
    private(set) var fileCount = 0

    init(entries: [ArchiveEntry]) {
        nodes.reserveCapacity(entries.count + 1)
        children.reserveCapacity(entries.count + 1)
        indexByPath.reserveCapacity(entries.count + 1)
        appendNode(ArchiveNode(name: "", path: "", isDirectory: true, size: 0, modified: 0, entryIndex: -1,
                               isEncrypted: false, isSymbolicLink: false), parent: nil)
        for (entryIndex, entry) in entries.enumerated() {
            insert(entry, entryIndex: entryIndex)
        }
    }

    @discardableResult
    private func appendNode(_ node: ArchiveNode, parent: Int32?) -> Int32 {
        let identifier = Int32(nodes.count)
        nodes.append(node)
        children.append([])
        indexByPath[node.path] = identifier
        if let parent { children[Int(parent)].append(identifier) }
        return identifier
    }

    private func insert(_ entry: ArchiveEntry, entryIndex: Int) {
        guard let parts = ArchivePath.components(entry.path), nodes.count < Int(Int32.max) - parts.count else {
            skippedEntries += 1
            return
        }
        if parts.isEmpty { return }                       // the archive's own root ("./"), nothing to add
        var parent: Int32 = 0
        var path = ""
        for (depth, part) in parts.enumerated() {
            path = path.isEmpty ? part : path + "/" + part
            let isLast = depth == parts.count - 1
            if let existing = indexByPath[path] {
                let current = nodes[Int(existing)]
                if !isLast {
                    // A file can't also be a folder; drop the entry that claims otherwise.
                    guard current.isDirectory else {
                        skippedEntries += 1
                        return
                    }
                    parent = existing
                    continue
                }
                if current.isDirectory && entry.isDirectory {
                    // The folder was implied by an earlier path; now its own record arrived.
                    nodes[Int(existing)] = ArchiveNode(name: current.name, path: current.path, isDirectory: true, size: 0,
                                                       modified: ArchiveTime.sanitized(entry.modified), entryIndex: entryIndex,
                                                       isEncrypted: false, isSymbolicLink: false)
                } else if !current.isDirectory && !entry.isDirectory {
                    // Same file twice: the later record wins, as when an archive is updated in place.
                    nodes[Int(existing)] = makeNode(entry, name: part, path: path, entryIndex: entryIndex)
                } else {
                    skippedEntries += 1
                }
                return
            }
            if isLast {
                appendNode(makeNode(entry, name: part, path: path, entryIndex: entryIndex), parent: parent)
                if !entry.isDirectory { fileCount += 1 }
            } else {
                parent = appendNode(ArchiveNode(name: part, path: path, isDirectory: true, size: 0, modified: 0, entryIndex: -1,
                                                isEncrypted: false, isSymbolicLink: false), parent: parent)
            }
        }
    }

    private func makeNode(_ entry: ArchiveEntry, name: String, path: String, entryIndex: Int) -> ArchiveNode {
        ArchiveNode(name: name, path: path, isDirectory: entry.isDirectory, size: entry.isDirectory ? 0 : max(entry.size, 0),
                    modified: ArchiveTime.sanitized(entry.modified), entryIndex: entryIndex, isEncrypted: entry.isEncrypted,
                    isSymbolicLink: entry.isSymbolicLink)
    }

    // MARK: Queries

    func node(at path: String) -> ArchiveNode? {
        indexByPath[path].map { nodes[Int($0)] }
    }

    /// The direct children of a folder, or nil when `path` isn't a folder of the archive.
    func children(of path: String) -> [ArchiveNode]? {
        guard let identifier = indexByPath[path], nodes[Int(identifier)].isDirectory else { return nil }
        return children[Int(identifier)].map { nodes[Int($0)] }
    }

    /// Every node below `path` (and `path` itself unless it is the root), parents before children.
    func subtree(of path: String) -> [ArchiveNode] {
        guard let start = indexByPath[path] else { return [] }
        var result: [ArchiveNode] = []
        var stack: [Int32] = [start]
        while let identifier = stack.popLast() {
            let node = nodes[Int(identifier)]
            if !node.path.isEmpty { result.append(node) }
            stack.append(contentsOf: children[Int(identifier)].reversed())
        }
        return result
    }

    /// Case- and accent-insensitive name search below `path`.
    func search(under path: String, query: String, limit: Int) -> [ArchiveNode] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, limit > 0, let start = indexByPath[path] else { return [] }
        var result: [ArchiveNode] = []
        var stack: [Int32] = children[Int(start)].reversed()
        while let identifier = stack.popLast() {
            let node = nodes[Int(identifier)]
            if node.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                result.append(node)
                if result.count >= limit { break }
            }
            stack.append(contentsOf: children[Int(identifier)].reversed())
        }
        return result
    }

    /// Total size and item counts below a folder.
    func totals(under path: String) -> (size: Int64, files: Int, folders: Int) {
        var size: Int64 = 0
        var files = 0
        var folders = 0
        for node in subtree(of: path) where node.path != path {
            if node.isDirectory {
                folders += 1
            } else {
                files += 1
                size = size &+ node.size
            }
        }
        return (size, files, folders)
    }
}
