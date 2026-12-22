import Foundation

// MARK: - Files

enum FileKind: String, Codable {
    case folder, drive, image, video, audio, document, pdf, spreadsheet, presentation
    case archive, code, text, executable, app, font, diskImage, file
}

/// A single file or directory entry. Value type, cheap to copy, no AppKit.
struct FileItem: Identifiable, Hashable {
    let name: String
    /// Absolute path.
    let path: String
    let isDirectory: Bool
    let isSymbolicLink: Bool
    /// Size in bytes (0 for directories).
    let size: Int64
    /// Seconds since 1970.
    let modified: TimeInterval
    let created: TimeInterval
    /// Lower-cased extension without the dot ("" for none / directories).
    let ext: String
    let isHidden: Bool
    let kind: FileKind
    /// How the bytes are stored; drives the Windows-style name colors.
    var storage: ItemStorage = .plain
    /// For direct Trash items: original parent directory before deletion.
    var originalLocation: String? = nil
    /// For direct Trash items: when the item was moved to the Trash (seconds since 1970).
    var deletedAt: TimeInterval? = nil

    var id: String { path }

    /// `.app` bundles are directories on disk but behave like files (they launch).
    var opensAsFolder: Bool { isDirectory && kind != .app }
}

// MARK: - Sidebar

enum QuickLinkIcon: String, Codable {
    case home, desktop, documents, downloads, pictures, music, videos, applications, trash

    var symbol: String {
        switch self {
        case .home: return "house"
        case .desktop: return "menubar.dock.rectangle"
        case .documents: return "doc.text"
        case .downloads: return "arrow.down.circle"
        case .pictures: return "photo"
        case .music: return "music.note"
        case .videos: return "film"
        case .applications: return "square.grid.2x2"
        case .trash: return "trash"
        }
    }
}

struct QuickLink: Codable, Hashable {
    var name: String
    var path: String
    var icon: QuickLinkIcon
}

struct DriveItem: Hashable {
    let name: String
    let path: String
    let total: Int64?
    let free: Int64?
    var isEjectable: Bool = false
    var isRoot: Bool = false
}

/// A user-made sidebar group holding folders or files of the user's choosing.
struct SidebarCategory: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var paths: [String]
    var collapsed: Bool
}

// MARK: - View settings

enum ViewMode: String, Codable, CaseIterable, Identifiable {
    case extraLarge = "extra-large", large, medium, small, list, details, tiles, gallery
    var id: String { rawValue }

    var title: String {
        switch self {
        case .extraLarge: return "Extra large icons"
        case .large: return "Large icons"
        case .medium: return "Medium icons"
        case .small: return "Small icons"
        case .list: return "List"
        case .details: return "Details"
        case .tiles: return "Tiles"
        case .gallery: return "Gallery"
        }
    }

    var symbol: String {
        switch self {
        case .extraLarge: return "square.grid.2x2.fill"
        case .large: return "square.grid.2x2"
        case .medium: return "square.grid.3x3"
        case .small: return "square.grid.3x3.fill"
        case .list: return "list.bullet"
        case .details: return "list.bullet.rectangle"
        case .tiles: return "rectangle.grid.1x2"
        case .gallery: return "photo.on.rectangle"
        }
    }

    /// Modes where opening a media file shows the in-window full viewer instead of an external app.
    var opensMediaInViewer: Bool {
        switch self {
        case .gallery, .extraLarge, .large, .medium, .small: return true
        case .list, .details, .tiles: return false
        }
    }
}

enum SortKey: String, Codable, CaseIterable, Identifiable {
    case name, modified, deleted, type, size, location
    var id: String { rawValue }
    var title: String { title(inTrash: false) }

    func title(inTrash: Bool) -> String {
        switch self {
        case .name: return "Name"
        case .modified: return "Date modified"
        case .deleted: return "Date deleted"
        case .type: return "Type"
        case .size: return "Size"
        case .location: return inTrash ? "Original location" : "Folder path"
        }
    }

    static func availableCases(isTrash: Bool) -> [SortKey] {
        isTrash ? [.name, .location, .deleted, .modified, .type, .size] : [.name, .modified, .type, .size, .location]
    }
}

enum SortDirection: String, Codable {
    case ascending, descending
    var toggled: SortDirection { self == .ascending ? .descending : .ascending }
}

enum GroupKey: String, Codable, CaseIterable, Identifiable {
    case none, name, modified, type, size
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "(None)"
        case .name: return "Name"
        case .modified: return "Date modified"
        case .type: return "Type"
        case .size: return "Size"
        }
    }
}

struct ItemSection: Identifiable {
    let label: String
    let items: [FileItem]
    var id: String { label }
}

// MARK: - Operations

enum ConflictPolicy: String {
    case replace, skip, keepBoth
}

enum ArchiveFormat: String, CaseIterable, Identifiable, Codable {
    case zip
    case tarGz = "tar.gz"
    case sevenZip = "7z"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .tarGz: return "TAR.GZ"
        case .sevenZip: return "7Z"
        }
    }

    var extensionName: String {
        switch self {
        case .zip: return ".zip"
        case .tarGz: return ".tar.gz"
        case .sevenZip: return ".7z"
        }
    }
}

enum CompressionLevel: String, CaseIterable, Identifiable, Codable {
    case low
    case medium
    case compact
    case maximum

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .compact: return "Compact"
        case .maximum: return "Maximum"
        }
    }
}

struct PendingCompression: Identifiable {
    let id = UUID()
    let sources: [String]
    let destination: String
    var baseName: String
    var format: ArchiveFormat = .zip
    var level: CompressionLevel = .medium
}

enum OpKind: String {
    case copy, move, download, compress, extract, decompress, delete

    var verb: String {
        switch self {
        case .copy: return "Copying"
        case .move: return "Moving"
        case .download: return "Downloading"
        case .compress: return "Compressing"
        case .extract: return "Extracting"
        case .decompress: return "Decompressing"
        case .delete: return "Deleting"
        }
    }
}

/// How an item's bytes are stored. Like Windows Explorer, the file lists show compressed
/// items in one color and compressed, password-protected items in another.
enum ItemStorage: UInt8, Hashable, Sendable {
    case plain
    /// Stored compressed: transparently by the file system, or as an entry of a compressing archive.
    case compressed
    /// An archive entry that is compressed and password-protected.
    case compressedEncrypted
}

struct OpProgress: Equatable {
    var op: OpKind
    var done: Int
    var total: Int
    var name: String
}

struct FileMove: Equatable {
    let from: String
    let to: String
}

struct TransferResult: Equatable {
    var moves: [FileMove]
}

/// A transfer waiting on the user to choose a conflict policy.
struct PendingTransfer: Identifiable {
    let id = UUID()
    let sources: [String]
    let destination: String
    let op: OpKind
    let conflicts: [String]
    let clearCut: Bool
}

/// A password the archive engine needs before it can continue. Shown as a sheet.
/// The typed password travels through `onSubmit` only; this value never stores it.
struct ArchivePasswordRequest: Identifiable {
    let id = UUID()
    let archiveName: String
    /// True when a password was already tried and rejected.
    let isRetry: Bool
    let onSubmit: @MainActor (String) -> Void
    let onCancel: (@MainActor () -> Void)?
}

/// A reversible operation for Undo (⌘Z, like Ctrl+Z in Windows Explorer).
enum UndoEntry {
    case rename(from: String, to: String)
    case move([FileMove])
    case copy(created: [String])
    case trash([FileMove])
}

// MARK: - Properties

struct PropertyInfo {
    let name: String
    let path: String
    let parent: String
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let symlinkTarget: String?
    let size: Int64
    let created: TimeInterval
    let modified: TimeInterval
    let accessed: TimeInterval
    /// "drwxr-xr-x"
    let mode: String
    let kind: FileKind
    let typeLabel: String
    /// For direct Trash items: original parent directory before deletion.
    var originalLocation: String? = nil
    /// For direct Trash items: when the item was moved to the Trash (seconds since 1970).
    var deletedAt: TimeInterval? = nil
}

struct FolderSize: Equatable {
    var size: Int64
    var files: Int
    var folders: Int
    var complete: Bool
}

// MARK: - Cloud

enum CloudProvider: String, Codable, CaseIterable, Identifiable {
    case dropbox, onedrive, googledrive, icloud, box, other

    var id: String { rawValue }

    static var mountableProviders: [CloudProvider] { [.googledrive, .onedrive] }

    var supportsWebLink: Bool { self == .dropbox || self == .onedrive || self == .googledrive }

    var displayName: String {
        switch self {
        case .dropbox: return "Dropbox"
        case .onedrive: return "OneDrive"
        case .googledrive: return "Google Drive"
        case .icloud: return "iCloud Drive"
        case .box: return "Box"
        case .other: return "the web"
        }
    }

    var symbol: String {
        switch self {
        case .googledrive: return "externaldrive.badge.icloud"
        case .onedrive: return "icloud"
        case .icloud: return "icloud.fill"
        case .dropbox: return "shippingbox"
        case .box: return "cube.box"
        case .other: return "cloud"
        }
    }

    var idPrefix: String {
        switch self {
        case .googledrive: return "gdrive"
        case .onedrive: return "onedrive"
        default: return rawValue
        }
    }
}

struct CloudRoot: Hashable {
    let provider: CloudProvider
    let root: String
    let label: String
}

struct CloudInfo: Hashable {
    let provider: CloudProvider
    let label: String
    let root: String
    /// POSIX path inside the root; "" for the root itself.
    let relativePath: String
    /// True when the contents are a placeholder that is not downloaded yet.
    let dataless: Bool
}

/// A user-configured Cloud Drive mount (Google Drive or OneDrive) backed by OAuth2 + REST API.
struct CloudMount: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var provider: CloudProvider
    var displayName: String
    var accountEmail: String
    var clientID: String
    var isMounted: Bool
    var addedAt: Date
    var lastSyncedAt: Date?

    var rootPath: String { PathUtils.cloudRoot(mountID: id) }
}

/// Parsed `cloud://<mountID>/<relativePath>` location.
struct CloudLocation: Hashable, Sendable {
    let mountID: String
    let relativePath: String

    var rootPath: String { PathUtils.cloudRoot(mountID: mountID) }
    var fullPath: String {
        relativePath.isEmpty ? rootPath : "\(rootPath)/\(relativePath)"
    }
}

// MARK: - Tabs & updates

struct Tab: Identifiable, Equatable, Codable {
    let id: UUID
    var history: [String]
    var index: Int

    init(path: String) {
        id = UUID()
        history = [path]
        index = 0
    }

    init(id: UUID = UUID(), history: [String], index: Int) {
        self.id = id
        self.history = history
        self.index = index
    }

    var path: String {
        guard index >= 0 && index < history.count else { return history.last ?? PathUtils.home }
        return history[index]
    }
}

enum UpdateState: Equatable {
    case checking(manual: Bool)
    case available(version: String, url: URL)
    case upToDate(manual: Bool)
    case failed(message: String, manual: Bool)
}

// MARK: - Errors

/// One error type for every file operation. Carries enough to let the UI offer
/// the Full Disk Access shortcut without parsing messages.
struct FileOpError: LocalizedError, Equatable {
    let message: String
    let isPermissionDenied: Bool

    var errorDescription: String? { message }

    init(_ message: String, permissionDenied: Bool = false) {
        self.message = message
        self.isPermissionDenied = permissionDenied
    }

    init(wrapping error: Error) {
        if let known = error as? FileOpError {
            self = known
            return
        }
        let ns = error as NSError
        self.init(ns.localizedDescription, permissionDenied: FileOpError.isPermission(ns))
    }

    private static func isPermission(_ error: NSError) -> Bool {
        let cocoa: Set<Int> = [
            CocoaError.fileReadNoPermission.rawValue,
            CocoaError.fileWriteNoPermission.rawValue
        ]
        if error.domain == NSCocoaErrorDomain && cocoa.contains(error.code) { return true }
        if error.domain == NSPOSIXErrorDomain && (error.code == Int(EPERM) || error.code == Int(EACCES)) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermission(underlying)
        }
        return false
    }
}

/// What the chrome shows about the current selection, derived once per selection change.
struct SelectionDigest {
    /// Selected items in display order.
    let items: [FileItem]
    let fileCount: Int
    /// Total size of the selected files (folders are not measured).
    let fileBytes: Int64
    /// `true` when at least one selected file can be opened as an archive.
    let containsArchiveFile: Bool

    init(items: [FileItem]) {
        var fileCount = 0
        var fileBytes: Int64 = 0
        var containsArchiveFile = false
        for item in items where !item.isDirectory {
            fileCount += 1
            fileBytes = fileBytes.addingReportingOverflow(item.size).partialValue
            if !containsArchiveFile && ArchiveService.isArchiveName(item.name) { containsArchiveFile = true }
        }
        self.items = items
        self.fileCount = fileCount
        self.fileBytes = fileBytes
        self.containsArchiveFile = containsArchiveFile
    }
}
