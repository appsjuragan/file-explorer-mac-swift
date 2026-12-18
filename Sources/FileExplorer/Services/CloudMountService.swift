import Foundation

enum CloudMountError: LocalizedError {
    case mountNotFound
    case notMounted
    case itemNotFound(String)
    case invalidResponse(String)
    case apiError(Int, String)
    case unsupportedOperation(String)

    var errorDescription: String? {
        switch self {
        case .mountNotFound: return "Cloud drive not found."
        case .notMounted: return "This cloud drive is unmounted. Mount it first."
        case .itemNotFound(let name): return "Could not find \"\(name)\" on the cloud drive."
        case .invalidResponse(let detail): return "Unexpected response from cloud provider: \(detail)"
        case .apiError(let code, let msg): return "Cloud API error (\(code)): \(msg)"
        case .unsupportedOperation(let msg): return msg
        }
    }
}

/// Manages mounted Google Drive and OneDrive accounts and performs remote file operations.
actor CloudMountService {
    static let shared = CloudMountService()

    struct ClientDefaults: Codable, Equatable, Sendable {
        var googleClientID: String = ""
        var googleClientSecret: String = ""
        var oneDriveClientID: String = ""
    }

    private struct RemoteItem: Sendable {
        let id: String
        let name: String
        let isDirectory: Bool
        let size: Int64
        let modified: TimeInterval
        let created: TimeInterval
        let mimeType: String
        let webURL: String?
    }

    private let mountStore: ResilientConfigStore<[CloudMount]>
    private let clientStore: ResilientConfigStore<ClientDefaults>
    private var cachedMounts: [CloudMount]
    private var cachedClients: ClientDefaults
    /// mountID -> (relativePath -> RemoteItem)
    private var itemCache: [String: [String: RemoteItem]] = [:]
    /// mountID -> (folderRelativePath -> [RemoteItem])
    private var dirCache: [String: [String: [RemoteItem]]] = [:]

    private static let isoFormatterWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    init(directory: URL = ResilientConfigStore<[CloudMount]>.defaultDirectory) {
        let mStore = ResilientConfigStore<[CloudMount]>(baseName: "cloud-mounts", directory: directory)
        let cStore = ResilientConfigStore<ClientDefaults>(baseName: "cloud-clients", directory: directory)
        self.mountStore = mStore
        self.clientStore = cStore
        self.cachedMounts = mStore.load(defaultValue: { [] })
        self.cachedClients = cStore.load(defaultValue: { ClientDefaults() })
    }

    // MARK: - Mount Configuration

    func allMounts() -> [CloudMount] { cachedMounts }

    func mountedMounts() -> [CloudMount] { cachedMounts.filter(\.isMounted) }

    func mount(for id: String) -> CloudMount? { cachedMounts.first(where: { $0.id == id }) }

    func clientDefaults() -> ClientDefaults { cachedClients }

    func saveClientDefaults(_ defaults: ClientDefaults) {
        cachedClients = defaults
        clientStore.saveAsync(defaults)
    }

    func connect(
        provider: CloudProvider,
        clientID: String,
        clientSecret: String?,
        customName: String?
    ) async throws -> CloudMount {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
        let (token, profile) = try await CloudOAuth.authenticate(
            provider: provider,
            clientID: trimmedID,
            clientSecret: trimmedSecret
        )
        let mountID = "\(provider.idPrefix)-\(UUID().uuidString.prefix(8).lowercased())"
        try CloudKeychain.save(token, for: mountID)

        var defaults = cachedClients
        if provider == .googledrive {
            defaults.googleClientID = trimmedID
            defaults.googleClientSecret = trimmedSecret ?? ""
        } else if provider == .onedrive {
            defaults.oneDriveClientID = trimmedID
        }
        saveClientDefaults(defaults)

        let label: String
        if let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            label = custom
        } else {
            label = profile.displayName
        }

        let newMount = CloudMount(
            id: mountID,
            provider: provider,
            displayName: label,
            accountEmail: profile.email,
            clientID: trimmedID,
            isMounted: true,
            addedAt: Date(),
            lastSyncedAt: Date()
        )
        cachedMounts.append(newMount)
        mountStore.saveAsync(cachedMounts)
        return newMount
    }

    func setMounted(_ mountID: String, mounted: Bool) {
        guard let idx = cachedMounts.firstIndex(where: { $0.id == mountID }) else { return }
        cachedMounts[idx].isMounted = mounted
        if !mounted {
            invalidateCache(mountID: mountID)
        }
        mountStore.saveAsync(cachedMounts)
    }

    func removeMount(_ mountID: String) {
        cachedMounts.removeAll { $0.id == mountID }
        invalidateCache(mountID: mountID)
        CloudKeychain.delete(for: mountID)
        mountStore.saveAsync(cachedMounts)
    }

    func invalidateCache(mountID: String? = nil) {
        if let mountID {
            itemCache[mountID] = nil
            dirCache[mountID] = nil
        } else {
            itemCache.removeAll()
            dirCache.removeAll()
        }
    }

    // MARK: - Directory Listing

    func list(location: CloudLocation, showHidden: Bool, forceRefresh: Bool = false) async throws -> [FileItem] {
        let m = try requireMounted(location.mountID)
        if forceRefresh {
            dirCache[m.id]?[location.relativePath] = nil
        }
        let remoteItems: [RemoteItem]
        if let cached = dirCache[m.id]?[location.relativePath], !forceRefresh {
            remoteItems = cached
        } else {
            remoteItems = try await fetchChildren(mount: m, relativePath: location.relativePath)
            dirCache[m.id, default: [:]][location.relativePath] = remoteItems
            for item in remoteItems {
                let childRel = location.relativePath.isEmpty ? item.name : "\(location.relativePath)/\(item.name)"
                itemCache[m.id, default: [:]][childRel] = item
            }
            if let idx = cachedMounts.firstIndex(where: { $0.id == m.id }) {
                cachedMounts[idx].lastSyncedAt = Date()
            }
        }

        return remoteItems.compactMap { item in
            let hidden = item.name.hasPrefix(".")
            if !showHidden && hidden { return nil }
            let childPath = PathUtils.join(location.fullPath, item.name)
            let ext = item.isDirectory ? "" : Self.fileExtension(for: item)
            let kind = FileKinds.classify(isDirectory: item.isDirectory, ext: ext, name: item.name)
            return FileItem(
                name: item.name,
                path: childPath,
                isDirectory: item.isDirectory,
                isSymbolicLink: false,
                size: item.isDirectory ? 0 : item.size,
                modified: item.modified,
                created: item.created,
                ext: ext,
                isHidden: hidden,
                kind: kind
            )
        }
    }

    // MARK: - Open / Download / Upload

    func downloadToCache(
        location: CloudLocation,
        progress: (@Sendable (OpProgress) -> Void)? = nil
    ) async throws -> URL {
        let m = try requireMounted(location.mountID)
        let item = try await resolveItem(mount: m, relativePath: location.relativePath)
        guard !item.isDirectory else {
            throw CloudMountError.unsupportedOperation("Cannot open a folder as a file.")
        }

        let cacheBase = Self.cacheDirectory.appendingPathComponent(m.id, isDirectory: true)
        let exportInfo = Self.googleExportInfo(mimeType: item.mimeType)
        var targetName = item.name
        if let exportInfo, !targetName.lowercased().hasSuffix(".\(exportInfo.ext)") {
            targetName += ".\(exportInfo.ext)"
        }
        let parentRel = PathUtils.parent(location.relativePath)
        let folderURL = parentRel.isEmpty || parentRel == "/"
            ? cacheBase
            : cacheBase.appendingPathComponent(parentRel, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let localURL = folderURL.appendingPathComponent(targetName)

        progress?(OpProgress(op: .download, done: 0, total: 1, name: targetName))
        let data = try await downloadBytes(mount: m, item: item, exportMimeType: exportInfo?.mime)
        try data.write(to: localURL, options: .atomic)
        progress?(OpProgress(op: .download, done: 1, total: 1, name: targetName))
        return localURL
    }

    func downloadToLocal(
        locations: [CloudLocation],
        destinationDir: String,
        progress: (@Sendable (OpProgress) -> Void)? = nil
    ) async throws -> Int {
        var count = 0
        let total = max(1, locations.count)
        for (idx, loc) in locations.enumerated() {
            try Task.checkCancellation()
            let m = try requireMounted(loc.mountID)
            let item = try await resolveItem(mount: m, relativePath: loc.relativePath)
            let destPath = PathUtils.join(destinationDir, item.name)
            progress?(OpProgress(op: .download, done: idx, total: total, name: item.name))
            count += try await downloadRecursive(mount: m, item: item, relativePath: loc.relativePath, localPath: destPath)
        }
        progress?(OpProgress(op: .download, done: total, total: total, name: ""))
        return count
    }

    private func downloadRecursive(
        mount: CloudMount,
        item: RemoteItem,
        relativePath: String,
        localPath: String
    ) async throws -> Int {
        try Task.checkCancellation()
        if item.isDirectory {
            try FileManager.default.createDirectory(atPath: localPath, withIntermediateDirectories: true)
            let children = try await fetchChildren(mount: mount, relativePath: relativePath)
            var count = 0
            for child in children {
                let childRel = relativePath.isEmpty ? child.name : "\(relativePath)/\(child.name)"
                let childLocal = PathUtils.join(localPath, child.name)
                count += try await downloadRecursive(mount: mount, item: child, relativePath: childRel, localPath: childLocal)
            }
            return count
        } else {
            let exportInfo = Self.googleExportInfo(mimeType: item.mimeType)
            var targetPath = localPath
            if let exportInfo, !targetPath.lowercased().hasSuffix(".\(exportInfo.ext)") {
                targetPath += ".\(exportInfo.ext)"
            }
            let data = try await downloadBytes(mount: mount, item: item, exportMimeType: exportInfo?.mime)
            try data.write(to: URL(fileURLWithPath: targetPath), options: .atomic)
            return 1
        }
    }

    func uploadFromLocal(
        localPaths: [String],
        destination: CloudLocation,
        progress: (@Sendable (OpProgress) -> Void)? = nil
    ) async throws -> Int {
        let m = try requireMounted(destination.mountID)
        let parentID = try await resolveFolderID(mount: m, relativePath: destination.relativePath)
        var count = 0
        let total = max(1, localPaths.count)
        for (idx, localPath) in localPaths.enumerated() {
            try Task.checkCancellation()
            let name = PathUtils.basename(localPath)
            progress?(OpProgress(op: .copy, done: idx, total: total, name: name))
            count += try await uploadRecursive(mount: m, localPath: localPath, parentID: parentID, parentRel: destination.relativePath)
        }
        invalidateCache(mountID: m.id)
        progress?(OpProgress(op: .copy, done: total, total: total, name: ""))
        return count
    }

    private func uploadRecursive(
        mount: CloudMount,
        localPath: String,
        parentID: String,
        parentRel: String
    ) async throws -> Int {
        try Task.checkCancellation()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localPath, isDirectory: &isDir) else { return 0 }
        let name = PathUtils.basename(localPath)
        if isDir.boolValue {
            let folderItem = try await createRemoteFolder(mount: mount, parentID: parentID, name: name)
            let childRel = parentRel.isEmpty ? name : "\(parentRel)/\(name)"
            let children = (try? FileManager.default.contentsOfDirectory(atPath: localPath)) ?? []
            var count = 1
            for child in children where !child.hasPrefix(".") {
                count += try await uploadRecursive(
                    mount: mount,
                    localPath: PathUtils.join(localPath, child),
                    parentID: folderItem.id,
                    parentRel: childRel
                )
            }
            return count
        } else {
            let data = try Data(contentsOf: URL(fileURLWithPath: localPath))
            try await uploadFileBytes(mount: mount, parentID: parentID, name: name, data: data)
            return 1
        }
    }

    // MARK: - Mutations (Create Folder, Rename, Delete, Web URL)

    func createFolder(in parent: CloudLocation, name: String) async throws -> FileItem {
        let m = try requireMounted(parent.mountID)
        let parentID = try await resolveFolderID(mount: m, relativePath: parent.relativePath)
        let created = try await createRemoteFolder(mount: m, parentID: parentID, name: name)
        dirCache[m.id]?[parent.relativePath] = nil
        let newPath = PathUtils.join(parent.fullPath, created.name)
        let childRel = parent.relativePath.isEmpty ? created.name : "\(parent.relativePath)/\(created.name)"
        itemCache[m.id, default: [:]][childRel] = created
        return FileItem(
            name: created.name,
            path: newPath,
            isDirectory: true,
            isSymbolicLink: false,
            size: 0,
            modified: created.modified,
            created: created.created,
            ext: "",
            isHidden: created.name.hasPrefix("."),
            kind: .folder
        )
    }

    func rename(location: CloudLocation, newName: String) async throws -> String {
        let m = try requireMounted(location.mountID)
        let item = try await resolveItem(mount: m, relativePath: location.relativePath)
        let token = try await CloudOAuth.refreshIfNeeded(provider: m.provider, mountID: m.id)

        switch m.provider {
        case .googledrive:
            let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(Self.encodeSegment(item.id))")!
            let body = try JSONSerialization.data(withJSONObject: ["name": newName])
            _ = try await authorizedRequest(url: url, method: "PATCH", token: token.accessToken, body: body, contentType: "application/json")
        case .onedrive:
            let url = URL(string: "https://graph.microsoft.com/v1.0/me/drive/items/\(Self.encodeSegment(item.id))")!
            let body = try JSONSerialization.data(withJSONObject: ["name": newName])
            _ = try await authorizedRequest(url: url, method: "PATCH", token: token.accessToken, body: body, contentType: "application/json")
        default:
            throw CloudMountError.unsupportedOperation("Unsupported provider.")
        }

        invalidateCache(mountID: m.id)
        return PathUtils.join(PathUtils.parent(location.fullPath), newName)
    }

    func delete(locations: [CloudLocation]) async throws {
        for loc in locations {
            let m = try requireMounted(loc.mountID)
            let item = try await resolveItem(mount: m, relativePath: loc.relativePath)
            let token = try await CloudOAuth.refreshIfNeeded(provider: m.provider, mountID: m.id)
            switch m.provider {
            case .googledrive:
                let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(Self.encodeSegment(item.id))")!
                let body = try JSONSerialization.data(withJSONObject: ["trashed": true])
                _ = try await authorizedRequest(url: url, method: "PATCH", token: token.accessToken, body: body, contentType: "application/json")
            case .onedrive:
                let url = URL(string: "https://graph.microsoft.com/v1.0/me/drive/items/\(Self.encodeSegment(item.id))")!
                _ = try await authorizedRequest(url: url, method: "DELETE", token: token.accessToken, body: nil, contentType: nil)
            default:
                throw CloudMountError.unsupportedOperation("Unsupported provider.")
            }
            invalidateCache(mountID: m.id)
        }
    }

    func webURL(for location: CloudLocation) async -> URL? {
        guard let m = mount(for: location.mountID), m.isMounted else { return nil }
        if location.relativePath.isEmpty {
            return m.provider == .googledrive
                ? URL(string: "https://drive.google.com/drive/my-drive")
                : URL(string: "https://onedrive.live.com/")
        }
        if let item = try? await resolveItem(mount: m, relativePath: location.relativePath),
           let link = item.webURL, let url = URL(string: link) {
            return url
        }
        return m.provider == .googledrive
            ? URL(string: "https://drive.google.com/drive/my-drive")
            : URL(string: "https://onedrive.live.com/")
    }

    func purgeCache() {
        try? FileManager.default.removeItem(at: Self.cacheDirectory)
    }

    private static var cacheDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("FileExplorer-CloudCache", isDirectory: true)
    }

    // MARK: - Provider API Implementations

    private func requireMounted(_ mountID: String) throws -> CloudMount {
        guard let m = mount(for: mountID) else { throw CloudMountError.mountNotFound }
        guard m.isMounted else { throw CloudMountError.notMounted }
        return m
    }

    private func resolveFolderID(mount: CloudMount, relativePath: String) async throws -> String {
        if relativePath.isEmpty {
            return mount.provider == .googledrive ? "root" : "root"
        }
        let item = try await resolveItem(mount: mount, relativePath: relativePath)
        return item.id
    }

    private func resolveItem(mount: CloudMount, relativePath: String) async throws -> RemoteItem {
        if let cached = itemCache[mount.id]?[relativePath] {
            return cached
        }
        let parentRel = PathUtils.parent(relativePath) == relativePath ? "" : {
            let p = relativePath
            if let idx = p.lastIndex(of: "/") { return String(p[..<idx]) }
            return ""
        }()
        let children = try await fetchChildren(mount: mount, relativePath: parentRel)
        dirCache[mount.id, default: [:]][parentRel] = children
        for child in children {
            let childRel = parentRel.isEmpty ? child.name : "\(parentRel)/\(child.name)"
            itemCache[mount.id, default: [:]][childRel] = child
        }
        if let found = itemCache[mount.id]?[relativePath] {
            return found
        }
        throw CloudMountError.itemNotFound(PathUtils.basename(relativePath))
    }

    private func fetchChildren(mount: CloudMount, relativePath: String) async throws -> [RemoteItem] {
        let token = try await CloudOAuth.refreshIfNeeded(provider: mount.provider, mountID: mount.id)
        switch mount.provider {
        case .googledrive:
            let folderID = relativePath.isEmpty ? "root" : try await resolveGoogleFolderID(mount: mount, relativePath: relativePath, token: token.accessToken)
            return try await fetchGoogleChildren(folderID: folderID, accessToken: token.accessToken)
        case .onedrive:
            return try await fetchOneDriveChildren(relativePath: relativePath, accessToken: token.accessToken)
        default:
            throw CloudMountError.unsupportedOperation("Unsupported provider.")
        }
    }

    private func resolveGoogleFolderID(mount: CloudMount, relativePath: String, token: String) async throws -> String {
        if let cached = itemCache[mount.id]?[relativePath] {
            return cached.id
        }
        var currentID = "root"
        var accRel = ""
        for part in relativePath.split(separator: "/").map(String.init) {
            accRel = accRel.isEmpty ? part : "\(accRel)/\(part)"
            if let cached = itemCache[mount.id]?[accRel] {
                currentID = cached.id
                continue
            }
            let escaped = part.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            let q = "'\(currentID)' in parents and name = '\(escaped)' and trashed = false"
            var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            comps.queryItems = [
                URLQueryItem(name: "q", value: q),
                URLQueryItem(name: "fields", value: "files(id,name,mimeType,size,modifiedTime,createdTime,webViewLink)"),
                URLQueryItem(name: "pageSize", value: "10")
            ]
            let data = try await authorizedRequest(url: comps.url!, method: "GET", token: token, body: nil, contentType: nil)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let files = json["files"] as? [[String: Any]],
                  let first = files.first,
                  let item = parseGoogleItem(first) else {
                throw CloudMountError.itemNotFound(part)
            }
            itemCache[mount.id, default: [:]][accRel] = item
            currentID = item.id
        }
        return currentID
    }

    private func fetchGoogleChildren(folderID: String, accessToken: String) async throws -> [RemoteItem] {
        var out: [RemoteItem] = []
        var pageToken: String? = nil
        repeat {
            var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            var items = [
                URLQueryItem(name: "q", value: "'\(folderID)' in parents and trashed = false"),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,modifiedTime,createdTime,webViewLink)"),
                URLQueryItem(name: "pageSize", value: "1000")
            ]
            if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            comps.queryItems = items
            let data = try await authorizedRequest(url: comps.url!, method: "GET", token: accessToken, body: nil, contentType: nil)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let files = json["files"] as? [[String: Any]] else {
                throw CloudMountError.invalidResponse("Google Drive files list")
            }
            out.append(contentsOf: files.compactMap(parseGoogleItem))
            pageToken = json["nextPageToken"] as? String
        } while pageToken != nil
        return out
    }

    private func fetchOneDriveChildren(relativePath: String, accessToken: String) async throws -> [RemoteItem] {
        let baseURL: String
        if relativePath.isEmpty {
            baseURL = "https://graph.microsoft.com/v1.0/me/drive/root/children?$top=1000&$select=id,name,size,folder,file,createdDateTime,lastModifiedDateTime,webUrl"
        } else {
            let encoded = CloudService.encodePath(relativePath)
            baseURL = "https://graph.microsoft.com/v1.0/me/drive/root:/\(encoded):/children?$top=1000&$select=id,name,size,folder,file,createdDateTime,lastModifiedDateTime,webUrl"
        }
        var out: [RemoteItem] = []
        var nextURL: String? = baseURL
        while let current = nextURL, let url = URL(string: current) {
            let data = try await authorizedRequest(url: url, method: "GET", token: accessToken, body: nil, contentType: nil)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let values = json["value"] as? [[String: Any]] else {
                throw CloudMountError.invalidResponse("OneDrive children list")
            }
            out.append(contentsOf: values.compactMap(parseOneDriveItem))
            nextURL = json["@odata.nextLink"] as? String
        }
        return out
    }

    private func downloadBytes(mount: CloudMount, item: RemoteItem, exportMimeType: String?) async throws -> Data {
        let token = try await CloudOAuth.refreshIfNeeded(provider: mount.provider, mountID: mount.id)
        let url: URL
        switch mount.provider {
        case .googledrive:
            if let exportMimeType {
                var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(Self.encodeSegment(item.id))/export")!
                comps.queryItems = [URLQueryItem(name: "mimeType", value: exportMimeType)]
                url = comps.url!
            } else {
                url = URL(string: "https://www.googleapis.com/drive/v3/files/\(Self.encodeSegment(item.id))?alt=media")!
            }
        case .onedrive:
            url = URL(string: "https://graph.microsoft.com/v1.0/me/drive/items/\(Self.encodeSegment(item.id))/content")!
        default:
            throw CloudMountError.unsupportedOperation("Unsupported provider.")
        }
        return try await authorizedRequest(url: url, method: "GET", token: token.accessToken, body: nil, contentType: nil)
    }

    private func createRemoteFolder(mount: CloudMount, parentID: String, name: String) async throws -> RemoteItem {
        let token = try await CloudOAuth.refreshIfNeeded(provider: mount.provider, mountID: mount.id)
        switch mount.provider {
        case .googledrive:
            let url = URL(string: "https://www.googleapis.com/drive/v3/files?fields=id,name,mimeType,size,modifiedTime,createdTime,webViewLink")!
            let meta: [String: Any] = [
                "name": name,
                "mimeType": "application/vnd.google-apps.folder",
                "parents": [parentID]
            ]
            let body = try JSONSerialization.data(withJSONObject: meta)
            let data = try await authorizedRequest(url: url, method: "POST", token: token.accessToken, body: body, contentType: "application/json")
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let item = parseGoogleItem(json) else {
                throw CloudMountError.invalidResponse("Create folder")
            }
            return item
        case .onedrive:
            let url = parentID == "root"
                ? URL(string: "https://graph.microsoft.com/v1.0/me/drive/root/children")!
                : URL(string: "https://graph.microsoft.com/v1.0/me/drive/items/\(Self.encodeSegment(parentID))/children")!
            let meta: [String: Any] = [
                "name": name,
                "folder": [String: Any](),
                "@microsoft.graph.conflictBehavior": "rename"
            ]
            let body = try JSONSerialization.data(withJSONObject: meta)
            let data = try await authorizedRequest(url: url, method: "POST", token: token.accessToken, body: body, contentType: "application/json")
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let item = parseOneDriveItem(json) else {
                throw CloudMountError.invalidResponse("Create folder")
            }
            return item
        default:
            throw CloudMountError.unsupportedOperation("Unsupported provider.")
        }
    }

    private func uploadFileBytes(mount: CloudMount, parentID: String, name: String, data: Data) async throws {
        let token = try await CloudOAuth.refreshIfNeeded(provider: mount.provider, mountID: mount.id)
        switch mount.provider {
        case .googledrive:
            let boundary = "FileExplorer-\(UUID().uuidString)"
            let meta: [String: Any] = ["name": name, "parents": [parentID]]
            let metaData = try JSONSerialization.data(withJSONObject: meta)
            var body = Data()
            body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
            body.append(metaData)
            body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart")!
            _ = try await authorizedRequest(
                url: url,
                method: "POST",
                token: token.accessToken,
                body: body,
                contentType: "multipart/related; boundary=\(boundary)"
            )
        case .onedrive:
            let encodedName = CloudService.encode(name)
            let url = parentID == "root"
                ? URL(string: "https://graph.microsoft.com/v1.0/me/drive/root:/\(encodedName):/content")!
                : URL(string: "https://graph.microsoft.com/v1.0/me/drive/items/\(Self.encodeSegment(parentID)):/\(encodedName):/content")!
            _ = try await authorizedRequest(
                url: url,
                method: "PUT",
                token: token.accessToken,
                body: data,
                contentType: "application/octet-stream"
            )
        default:
            throw CloudMountError.unsupportedOperation("Unsupported provider.")
        }
    }

    // MARK: - HTTP & Parsing Helpers

    private func authorizedRequest(
        url: URL,
        method: String,
        token: String,
        body: Data?,
        contentType: String?
    ) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        req.httpBody = body
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let msg = Self.extractAPIErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: status)
            throw CloudMountError.apiError(status, msg)
        }
        return data
    }

    private static func extractAPIErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = json["error"] as? [String: Any], let msg = err["message"] as? String { return msg }
        if let msg = json["error_description"] as? String { return msg }
        if let msg = json["message"] as? String { return msg }
        return nil
    }

    private func parseGoogleItem(_ json: [String: Any]) -> RemoteItem? {
        guard let id = json["id"] as? String, let name = json["name"] as? String else { return nil }
        let mime = (json["mimeType"] as? String) ?? "application/octet-stream"
        let isDir = mime == "application/vnd.google-apps.folder"
        let size = Int64((json["size"] as? String) ?? "") ?? (json["size"] as? Int64) ?? 0
        let mod = Self.parseDate(json["modifiedTime"] as? String)
        let cre = Self.parseDate(json["createdTime"] as? String)
        let web = json["webViewLink"] as? String
        return RemoteItem(id: id, name: name, isDirectory: isDir, size: size, modified: mod, created: cre, mimeType: mime, webURL: web)
    }

    private func parseOneDriveItem(_ json: [String: Any]) -> RemoteItem? {
        guard let id = json["id"] as? String, let name = json["name"] as? String else { return nil }
        let isDir = json["folder"] != nil
        let size = (json["size"] as? Int64) ?? Int64(json["size"] as? Int ?? 0)
        let mod = Self.parseDate(json["lastModifiedDateTime"] as? String)
        let cre = Self.parseDate(json["createdDateTime"] as? String)
        let fileObj = json["file"] as? [String: Any]
        let mime = (fileObj?["mimeType"] as? String) ?? (isDir ? "inode/directory" : "application/octet-stream")
        let web = json["webUrl"] as? String
        return RemoteItem(id: id, name: name, isDirectory: isDir, size: size, modified: mod, created: cre, mimeType: mime, webURL: web)
    }

    private static func parseDate(_ raw: String?) -> TimeInterval {
        guard let raw else { return 0 }
        if let d = isoFormatterWithFrac.date(from: raw) { return d.timeIntervalSince1970 }
        if let d = isoFormatter.date(from: raw) { return d.timeIntervalSince1970 }
        return 0
    }

    private static func encodeSegment(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s
    }

    private static func googleExportInfo(mimeType: String) -> (mime: String, ext: String)? {
        switch mimeType {
        case "application/vnd.google-apps.document":
            return ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "docx")
        case "application/vnd.google-apps.spreadsheet":
            return ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "xlsx")
        case "application/vnd.google-apps.presentation":
            return ("application/vnd.openxmlformats-officedocument.presentationml.presentation", "pptx")
        case "application/vnd.google-apps.drawing":
            return ("image/png", "png")
        default:
            if mimeType.hasPrefix("application/vnd.google-apps.") && mimeType != "application/vnd.google-apps.folder" {
                return ("application/pdf", "pdf")
            }
            return nil
        }
    }

    private static func fileExtension(for item: RemoteItem) -> String {
        if let export = googleExportInfo(mimeType: item.mimeType) {
            return export.ext
        }
        let ext = URL(fileURLWithPath: item.name).pathExtension.lowercased()
        return ext
    }
}
