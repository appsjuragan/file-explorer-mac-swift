import AppKit
import ServiceManagement

/// The macOS permissions File Explorer can use, what each one is for, and where the user
/// switches it on. macOS has no way to grant several permissions in one step and no app can
/// switch one on for the user; what this type does is bring every system prompt and the
/// right page of System Settings up front, in one place, right after setup.
enum SystemPermission: String, CaseIterable, Identifiable {
    case accessibility
    case finderAutomation
    case fullDiskAccess
    case loginItem

    enum Status: Equatable {
        case granted
        case notGranted
        /// macOS could not say right now (for example Finder is not running).
        case unknown
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .finderAutomation: return "Automation: Finder"
        case .fullDiskAccess: return "Full Disk Access"
        case .loginItem: return "Open at Login"
        }
    }

    var purpose: String {
        switch self {
        case .accessibility:
            return "Lets the mini browser appear beside Open and Save dialogs and move them to a folder. "
                + "Listed as “Device Control and Data Access” on macOS 27."
        case .finderAutomation:
            return "Lets File Explorer take over the folder windows Finder opens."
        case .fullDiskAccess:
            return "Optional. Shows every folder without macOS asking again for Desktop, Documents, Downloads and drives."
        case .loginItem:
            return "Starts File Explorer when you log in, so it is ready for other apps."
        }
    }

    /// File Explorer works without it; macOS then asks folder by folder instead.
    var isOptional: Bool { self == .fullDiskAccess }

    /// The page of System Settings where the user switches this permission on.
    fileprivate var settingsAddress: String {
        switch self {
        case .accessibility: return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .finderAutomation: return "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        case .fullDiskAccess: return "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        case .loginItem: return "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        }
    }
}

@MainActor
enum SystemPermissions {
    private static let privacyAddress = "x-apple.systempreferences:com.apple.preference.security?Privacy"
    /// Readable only with Full Disk Access. It is opened and closed, never read.
    private static let protectedProbePath = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"

    /// The permissions the chosen options need, in the order they are worth granting.
    static func relevant(to options: TakeoverOptions, startsAtLogin: Bool) -> [SystemPermission] {
        var permissions: [SystemPermission] = []
        if options.showsDialogCompanion || options.redirectsFinderWindows { permissions.append(.accessibility) }
        if options.redirectsFinderWindows { permissions.append(.finderAutomation) }
        permissions.append(.fullDiskAccess)
        if startsAtLogin { permissions.append(.loginItem) }
        return permissions
    }

    static func status(of permission: SystemPermission) async -> SystemPermission.Status {
        switch permission {
        case .accessibility:
            return AccessibilityPermission.isGranted ? .granted : .notGranted
        case .finderAutomation:
            return status(from: await FinderScripting.permission(askingUser: false))
        case .fullDiskAccess:
            return hasFullDiskAccess ? .granted : .notGranted
        case .loginItem:
            return SMAppService.mainApp.status == .enabled ? .granted : .notGranted
        }
    }

    /// Brings up the system's own prompt where macOS has one, and makes sure the app is
    /// listed on the matching page of System Settings where it has not.
    static func request(_ permission: SystemPermission) async {
        switch permission {
        case .accessibility:
            AccessibilityPermission.request()
        case .finderAutomation:
            _ = await FinderScripting.permission(askingUser: true)
        case .fullDiskAccess:
            // Touching a protected file is what puts the app on the Full Disk Access list.
            _ = hasFullDiskAccess
        case .loginItem:
            break
        }
    }

    static func missing(among permissions: [SystemPermission]) async -> [SystemPermission] {
        var missing: [SystemPermission] = []
        for permission in permissions {
            if await status(of: permission) != .granted { missing.append(permission) }
        }
        return missing
    }

    /// Everything at once: each missing permission is requested, then System Settings opens
    /// on the first page that still needs a switch from the user.
    static func requestAll(_ permissions: [SystemPermission]) async {
        for permission in await missing(among: permissions) { await request(permission) }
        if let first = await missing(among: permissions).first { openSettings(for: first) }
    }

    static func openSettings(for permission: SystemPermission) {
        if permission == .loginItem {
            SMAppService.openSystemSettingsLoginItems()
        } else {
            open(permission.settingsAddress)
        }
    }

    static func openPrivacySettings() { open(privacyAddress) }

    private static var hasFullDiskAccess: Bool {
        guard let handle = FileHandle(forReadingAtPath: protectedProbePath) else { return false }
        try? handle.close()
        return true
    }

    private static func status(from permission: FinderScripting.Permission) -> SystemPermission.Status {
        switch permission {
        case .granted: return .granted
        case .denied, .notAskedYet: return .notGranted
        case .finderNotRunning: return .unknown
        }
    }

    /// Fixed addresses from this file only; nothing typed or received is ever opened here.
    private static func open(_ address: String) {
        guard let url = URL(string: address) else { return }
        NSWorkspace.shared.open(url)
    }
}
