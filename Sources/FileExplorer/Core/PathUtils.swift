import Foundation

/// POSIX path helpers used for display and navigation (the real I/O is in the services).
enum PathUtils {
    /// Sentinel "path" for the virtual Home page. Never read from disk.
    static let home = "home://"
    /// Scheme prefix for mounted virtual Cloud Drives (`cloud://<mountID>/...`).
    static let cloudScheme = "cloud://"

    static func isCloud(_ path: String) -> Bool {
        path.hasPrefix(cloudScheme)
    }

    static func cloudRoot(mountID: String) -> String {
        "\(cloudScheme)\(mountID)"
    }

    static func cloudLocation(for path: String) -> CloudLocation? {
        guard isCloud(path) else { return nil }
        let rest = String(path.dropFirst(cloudScheme.count))
        guard !rest.isEmpty else { return nil }
        if let slash = rest.firstIndex(of: "/") {
            let mountID = String(rest[..<slash])
            let rel = String(rest[rest.index(after: slash)...])
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !mountID.isEmpty else { return nil }
            return CloudLocation(mountID: mountID, relativePath: rel)
        }
        return CloudLocation(mountID: rest, relativePath: "")
    }

    static func isCloudRoot(_ path: String) -> Bool {
        guard let loc = cloudLocation(for: path) else { return false }
        return loc.relativePath.isEmpty
    }

    static func trash(homeDir: String = NSHomeDirectory()) -> String {
        join(homeDir, ".Trash")
    }

    static func isTrash(_ path: String, homeDir: String = NSHomeDirectory()) -> Bool {
        !homeDir.isEmpty && standardized(path) == standardized(trash(homeDir: homeDir))
    }

    static func basename(_ path: String) -> String {
        if path == "/" { return "/" }
        if let loc = cloudLocation(for: path) {
            if loc.relativePath.isEmpty { return loc.mountID }
            if let idx = loc.relativePath.lastIndex(of: "/") {
                return String(loc.relativePath[loc.relativePath.index(after: idx)...])
            }
            return loc.relativePath
        }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        if let idx = trimmed.lastIndex(of: "/") { return String(trimmed[trimmed.index(after: idx)...]) }
        return trimmed
    }

    static func parent(_ path: String) -> String {
        if path == "/" { return "/" }
        if let loc = cloudLocation(for: path) {
            if loc.relativePath.isEmpty { return loc.rootPath }
            if let idx = loc.relativePath.lastIndex(of: "/") {
                let parentRel = String(loc.relativePath[..<idx])
                return parentRel.isEmpty ? loc.rootPath : "\(loc.rootPath)/\(parentRel)"
            }
            return loc.rootPath
        }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let idx = trimmed.lastIndex(of: "/") else { return "/" }
        let parent = String(trimmed[..<idx])
        return parent.isEmpty ? "/" : parent
    }

    static func join(_ base: String, _ name: String) -> String {
        if isCloud(base) {
            let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
            let cleanName = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return cleanName.isEmpty ? trimmed : "\(trimmed)/\(cleanName)"
        }
        return base == "/" ? "/" + name : base + "/" + name
    }

    /// True when `path` is `root` or inside it. Component-aware ("/a/bc" is not under "/a/b").
    static func isInside(_ path: String, root: String) -> Bool {
        if path == root { return true }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix)
    }

    /// Ancestor paths ordered from the volume root down to the immediate parent.
    /// E.g. "/Users/hy3-mac-013/sourcecode" -> ["/", "/Users", "/Users/hy3-mac-013"]
    static func ancestors(of path: String) -> [String] {
        guard path.hasPrefix("/"), path != "/" else { return [] }
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        var parts = trimmed.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return [] }
        parts.removeLast()
        var result: [String] = ["/"]
        var acc = ""
        for part in parts {
            acc += "/" + part
            if acc != "/" && !result.contains(acc) {
                result.append(acc)
            }
        }
        return result
    }

    static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Friendly label used in tabs.
    static func displayName(_ path: String, homeDir: String, cloudMounts: [CloudMount] = []) -> String {
        if path == home { return "Home" }
        if let loc = cloudLocation(for: path) {
            if loc.relativePath.isEmpty {
                return cloudMounts.first(where: { $0.id == loc.mountID })?.displayName ?? loc.mountID
            }
            return basename(path)
        }
        if path == "/" { return "Macintosh HD" }
        if !homeDir.isEmpty && path == homeDir { return "Home" }
        if isTrash(path, homeDir: homeDir) { return "Trash" }
        if path.hasPrefix("/Volumes/") {
            let rest = path.dropFirst("/Volumes/".count)
            if !rest.contains("/") { return String(rest) }
        }
        return basename(path)
    }

    struct Segment: Equatable, Identifiable {
        let name: String
        let path: String
        var id: String { path }
    }

    /// Breadcrumb segments; the home directory collapses into one "Home" crumb.
    static func segments(_ path: String, homeDir: String, cloudMounts: [CloudMount] = []) -> [Segment] {
        if path == home { return [Segment(name: "Home", path: home)] }
        if let loc = cloudLocation(for: path) {
            let rootName = cloudMounts.first(where: { $0.id == loc.mountID })?.displayName ?? loc.mountID
            var segs = [Segment(name: rootName, path: loc.rootPath)]
            if !loc.relativePath.isEmpty {
                var acc = loc.rootPath
                for part in loc.relativePath.split(separator: "/") {
                    acc += "/" + part
                    segs.append(Segment(name: String(part), path: acc))
                }
            }
            return segs
        }
        var segs = [Segment(name: "Macintosh HD", path: "/")]
        var acc = ""
        for part in path.split(separator: "/") {
            acc += "/" + part
            segs.append(Segment(name: String(part), path: acc))
        }
        if !homeDir.isEmpty && isInside(path, root: homeDir) {
            let homeParts = homeDir.split(separator: "/").count
            var collapsed = [Segment(name: "Home", path: homeDir)]
            if segs.count > homeParts + 1 {
                let trashPath = standardized(trash(homeDir: homeDir))
                collapsed += segs[(homeParts + 1)...].map { seg in
                    standardized(seg.path) == trashPath ? Segment(name: "Trash", path: seg.path) : seg
                }
            }
            return collapsed
        }
        return segs
    }

    /// Expands "~" and resolves relative input typed into the address bar.
    static func resolveTyped(_ input: String, homeDir: String, currentPath: String) -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return currentPath }
        if isCloud(text) {
            let trimmed = text.hasSuffix("/") && text.count > cloudScheme.count ? String(text.dropLast()) : text
            return trimmed
        }
        if isCloud(currentPath), !text.hasPrefix("/"), text != "~", !text.hasPrefix("~/") {
            return join(currentPath, text)
        }
        if text == "~" { return homeDir }
        if text.hasPrefix("~/") { return standardized(join(homeDir, String(text.dropFirst(2)))) }
        if text.hasPrefix("/") { return standardized(text) }
        let base = currentPath == home ? homeDir : currentPath
        return standardized(join(base, text))
    }
}
