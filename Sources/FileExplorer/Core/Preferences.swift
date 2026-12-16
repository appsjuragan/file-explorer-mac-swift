import Foundation

enum IconThemeID: String, Codable, CaseIterable, Identifiable {
    case windows = "windows"
    case windowsXP = "windowsXP"
    case mac = "mac"
    case ubuntu = "ubuntu"
    case custom = "custom"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .windows: return "Windows"
        case .windowsXP: return "Windows XP (Classic)"
        case .mac: return "Mac"
        case .ubuntu: return "Ubuntu"
        case .custom: return "Custom"
        }
    }

    static var builtInCases: [IconThemeID] {
        [.windows, .windowsXP, .mac, .ubuntu]
    }
}

/// Window theme: colors, gradients and corner shapes of the chrome and the file list.
enum AppThemeID: String, Codable, CaseIterable, Identifiable {
    case standard
    case windowsXP
    case windows7
    case windows10
    case windows11
    case gnome

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "Default"
        case .windowsXP: return "Windows XP"
        case .windows7: return "Windows 7 Aero"
        case .windows10: return "Windows 10"
        case .windows11: return "Windows 11"
        case .gnome: return "Ubuntu GNOME"
        }
    }

    /// Icon set that completes the look; `nil` leaves the user's icons alone.
    var matchingIconTheme: IconThemeID? {
        switch self {
        case .standard: return nil
        case .windowsXP: return .windowsXP
        case .windows7, .windows10, .windows11: return .windows
        case .gnome: return .ubuntu
        }
    }

    /// Only glass-capable themes (Windows 7 Aero and Windows 11) use transparency; classic themes stay solid.
    var supportsTransparency: Bool {
        switch self {
        case .windows7, .windows11: return true
        case .standard, .windowsXP, .windows10, .gnome: return false
        }
    }
}

/// Light/dark look of the whole app. `system` follows the macOS setting.
enum AppAppearance: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

/// Window glass / transparency intensity. `automatic` follows each theme's default.
enum AppTransparency: String, Codable, CaseIterable, Identifiable {
    case automatic
    case off
    case low
    case medium
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Default"
        case .off: return "Off"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    var symbol: String {
        switch self {
        case .automatic: return "sparkles"
        case .off: return "circle.slash"
        case .low: return "circle.bottomhalf.filled"
        case .medium: return "circle.lefthalf.filled"
        case .high: return "circle.dotted"
        }
    }
}

/// Which mounted drives and volumes appear on the New Tab (Home) page.
enum NewTabDrivesOption: String, Codable, CaseIterable, Identifiable {
    case all
    case mountedOnly
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All drives and volumes"
        case .mountedOnly: return "Mounted volumes only"
        case .hidden: return "Hide"
        }
    }

    var symbol: String {
        switch self {
        case .all: return "internaldrive"
        case .mountedOnly: return "externaldrive"
        case .hidden: return "eye.slash"
        }
    }
}

/// Remembers the user's active session across launches.
struct SavedSession: Codable, Equatable {
    var tabs: [Tab] = []
    var activeTabIndex: Int = 0
    var currentPath: String = PathUtils.home
    var viewMode: ViewMode = .details
    var previewOpen: Bool = false
    var navigationPaneOpen: Bool = true
    var sortKey: SortKey = .name
    var sortDirection: SortDirection = .ascending
    var groupBy: GroupKey = .none
    var treeExpandedPaths: [String] = []

    init(
        tabs: [Tab] = [],
        activeTabIndex: Int = 0,
        currentPath: String = PathUtils.home,
        viewMode: ViewMode = .details,
        previewOpen: Bool = false,
        navigationPaneOpen: Bool = true,
        sortKey: SortKey = .name,
        sortDirection: SortDirection = .ascending,
        groupBy: GroupKey = .none,
        treeExpandedPaths: [String] = []
    ) {
        self.tabs = tabs
        self.activeTabIndex = activeTabIndex
        self.currentPath = currentPath
        self.viewMode = viewMode
        self.previewOpen = previewOpen
        self.navigationPaneOpen = navigationPaneOpen
        self.sortKey = sortKey
        self.sortDirection = sortDirection
        self.groupBy = groupBy
        self.treeExpandedPaths = treeExpandedPaths
    }
}

/// What File Explorer takes over from Finder. Chosen in the "Replace Finder" panel and kept
/// while the user is switched back to Finder, so switching to File Explorer again restores
/// exactly this set.
struct TakeoverOptions: Equatable {
    /// "Show in Finder" in other apps and opened folders come to this app.
    var routesFileViewerRequests = false
    /// A mini browser appears beside other apps' Open and Save dialogs.
    var showsDialogCompanion = false
    /// Windows Finder opens by itself are moved into this app.
    var redirectsFinderWindows = false
    /// Finder is asked to quit while this app runs.
    var quitsFinderWhileRunning = false

    var isEmpty: Bool { self == TakeoverOptions() }
}

/// Everything remembered between launches. Decoding tolerates missing keys so older
/// preference blobs keep working when fields are added.
struct Prefs: Codable, Equatable {
    var pinnedLinks: [QuickLink] = []
    var categories: [SidebarCategory] = []
    var previewOpen = false
    var navigationPaneOpen = true
    var quickAccessCollapsed = false
    var thisPCCollapsed = false
    var theme: AppThemeID = .standard
    var appearance: AppAppearance = .system
    var transparency: AppTransparency = .automatic
    var iconTheme: IconThemeID = .windows
    var customIconThemePath: String? = nil
    var previewWidth: Double = 300
    var sidebarWidth: Double = 240
    var groupBy: GroupKey = .none
    var columnWidths: [String: Double] = [:]
    var viewMode: ViewMode = .details
    var sortKey: SortKey = .name
    var sortDirection: SortDirection = .ascending
    var showHidden = false
    /// Most-recent first.
    var recents: [String] = []
    var restoreSession: Bool = true
    var newTabDrives: NewTabDrivesOption = .all
    var lastSession: SavedSession? = nil
    /// The first-run "Replace Finder" panel has been answered (applied or declined).
    var setupShown = false
    /// Stay running with no windows open (and start hidden at login), so the app is always ready.
    var keepRunningInBackground = false
    /// Quit Finder when this app starts; it is started again when this app quits.
    var quitFinderWhileRunning = false
    /// Keep an in-memory index of file names in the home folder for instant search.
    var indexingEnabled = false
    /// "Show in Finder" and opened folders are routed to this app (while not switched to Finder).
    var routesFileViewerRequests = false
    /// Show the mini browser beside other apps' Open and Save dialogs.
    var showsDialogCompanion = false
    /// Move windows that Finder opens by itself into this app.
    var redirectsFinderWindows = false
    /// The user switched back to Finder for now: every takeover option is suspended, not forgotten.
    var takeoverPaused = false
    /// Fallback install identifier if hardware UUID cannot be read.
    var donateFallbackId = ""
    /// Signed donation supporter entitlement validated via the secured backend key exchange.
    var donationLicense: StoredDonationLicense? = nil
    /// Whether the OpenWith Keeper background guard watches Launch Services to preserve locked defaults.
    var openWithKeeperEnabled = false
    /// File-extension default-app rules managed by OpenWith Keeper.
    var openWithRules: [AssociationRule] = []

    static let previewRange: ClosedRange<Double> = 220...720
    static let sidebarRange: ClosedRange<Double> = 160...520
    static let maxRecents = 30

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Prefs()
        pinnedLinks = try c.decodeIfPresent([QuickLink].self, forKey: .pinnedLinks) ?? d.pinnedLinks
        categories = try c.decodeIfPresent([SidebarCategory].self, forKey: .categories) ?? d.categories
        previewOpen = try c.decodeIfPresent(Bool.self, forKey: .previewOpen) ?? d.previewOpen
        navigationPaneOpen = try c.decodeIfPresent(Bool.self, forKey: .navigationPaneOpen) ?? d.navigationPaneOpen
        quickAccessCollapsed = try c.decodeIfPresent(Bool.self, forKey: .quickAccessCollapsed) ?? d.quickAccessCollapsed
        thisPCCollapsed = try c.decodeIfPresent(Bool.self, forKey: .thisPCCollapsed) ?? d.thisPCCollapsed
        theme = try c.decodeIfPresent(AppThemeID.self, forKey: .theme) ?? d.theme
        appearance = try c.decodeIfPresent(AppAppearance.self, forKey: .appearance) ?? d.appearance
        transparency = try c.decodeIfPresent(AppTransparency.self, forKey: .transparency) ?? d.transparency
        iconTheme = try c.decodeIfPresent(IconThemeID.self, forKey: .iconTheme) ?? d.iconTheme
        customIconThemePath = try c.decodeIfPresent(String.self, forKey: .customIconThemePath) ?? d.customIconThemePath
        previewWidth = try c.decodeIfPresent(Double.self, forKey: .previewWidth) ?? d.previewWidth
        sidebarWidth = try c.decodeIfPresent(Double.self, forKey: .sidebarWidth) ?? d.sidebarWidth
        groupBy = try c.decodeIfPresent(GroupKey.self, forKey: .groupBy) ?? d.groupBy
        columnWidths = try c.decodeIfPresent([String: Double].self, forKey: .columnWidths) ?? d.columnWidths
        viewMode = try c.decodeIfPresent(ViewMode.self, forKey: .viewMode) ?? d.viewMode
        sortKey = try c.decodeIfPresent(SortKey.self, forKey: .sortKey) ?? d.sortKey
        sortDirection = try c.decodeIfPresent(SortDirection.self, forKey: .sortDirection) ?? d.sortDirection
        showHidden = try c.decodeIfPresent(Bool.self, forKey: .showHidden) ?? d.showHidden
        recents = try c.decodeIfPresent([String].self, forKey: .recents) ?? d.recents
        restoreSession = try c.decodeIfPresent(Bool.self, forKey: .restoreSession) ?? d.restoreSession
        newTabDrives = try c.decodeIfPresent(NewTabDrivesOption.self, forKey: .newTabDrives) ?? d.newTabDrives
        lastSession = try c.decodeIfPresent(SavedSession.self, forKey: .lastSession) ?? d.lastSession
        setupShown = try c.decodeIfPresent(Bool.self, forKey: .setupShown) ?? d.setupShown
        keepRunningInBackground = try c.decodeIfPresent(Bool.self, forKey: .keepRunningInBackground) ?? d.keepRunningInBackground
        quitFinderWhileRunning = try c.decodeIfPresent(Bool.self, forKey: .quitFinderWhileRunning) ?? d.quitFinderWhileRunning
        indexingEnabled = try c.decodeIfPresent(Bool.self, forKey: .indexingEnabled) ?? d.indexingEnabled
        routesFileViewerRequests = try c.decodeIfPresent(Bool.self, forKey: .routesFileViewerRequests) ?? d.routesFileViewerRequests
        showsDialogCompanion = try c.decodeIfPresent(Bool.self, forKey: .showsDialogCompanion) ?? d.showsDialogCompanion
        redirectsFinderWindows = try c.decodeIfPresent(Bool.self, forKey: .redirectsFinderWindows) ?? d.redirectsFinderWindows
        takeoverPaused = try c.decodeIfPresent(Bool.self, forKey: .takeoverPaused) ?? d.takeoverPaused
        donateFallbackId = try c.decodeIfPresent(String.self, forKey: .donateFallbackId) ?? d.donateFallbackId
        donationLicense = try c.decodeIfPresent(StoredDonationLicense.self, forKey: .donationLicense) ?? d.donationLicense
        openWithKeeperEnabled = try c.decodeIfPresent(Bool.self, forKey: .openWithKeeperEnabled) ?? d.openWithKeeperEnabled
        openWithRules = try c.decodeIfPresent([AssociationRule].self, forKey: .openWithRules) ?? d.openWithRules
    }
}

extension Prefs {
    /// The takeover choices as one value (stored flat so older preference files still decode).
    var takeoverOptions: TakeoverOptions {
        get {
            TakeoverOptions(routesFileViewerRequests: routesFileViewerRequests,
                            showsDialogCompanion: showsDialogCompanion,
                            redirectsFinderWindows: redirectsFinderWindows,
                            quitsFinderWhileRunning: quitFinderWhileRunning)
        }
        set {
            routesFileViewerRequests = newValue.routesFileViewerRequests
            showsDialogCompanion = newValue.showsDialogCompanion
            redirectsFinderWindows = newValue.redirectsFinderWindows
            quitFinderWhileRunning = newValue.quitsFinderWhileRunning
        }
    }
}

extension Prefs {
    /// The settings some view displays. Session snapshots and column widths are written
    /// often (every navigation, every column drag) and are read on demand by their owner,
    /// so a change to those alone should not redraw every window.
    var displayedSettings: Prefs {
        var copy = self
        copy.lastSession = nil
        copy.columnWidths = [:]
        return copy
    }

    static func clampedSidebarWidth(_ width: Double) -> Double {
        clamp(width, to: sidebarRange)
    }

    static func clampedPreviewWidth(_ width: Double) -> Double {
        clamp(width, to: previewRange)
    }

    private static func clamp(_ width: Double, to range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, width.rounded()))
    }
}

protocol PreferencesStoring {
    func load() -> Prefs
    func save(_ prefs: Prefs)
    func saveAsync(_ prefs: Prefs)
}

extension PreferencesStoring {
    func saveAsync(_ prefs: Prefs) {
        save(prefs)
    }
}

struct UserDefaultsPreferencesStore: PreferencesStoring {
    var defaults: UserDefaults = .standard
    var key = "fe.prefs.v1"

    func load() -> Prefs {
        guard let data = defaults.data(forKey: key),
              let prefs = try? JSONDecoder().decode(Prefs.self, from: data) else { return Prefs() }
        return prefs
    }

    func save(_ prefs: Prefs) {
        if let data = try? JSONEncoder().encode(prefs) { defaults.set(data, forKey: key) }
    }
}

/// One shared instance for all windows, so a pinned folder or a new category shows up
/// everywhere and windows never overwrite each other's settings. Saves are debounced and
/// encoded off the main thread with redundant backups.
@MainActor
final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()

    @Published var value: Prefs {
        didSet { if value != oldValue { scheduleSave() } }
    }

    private let store: PreferencesStoring
    private var saveTask: Task<Void, Never>?

    init(store: PreferencesStoring = ResilientPreferencesStore()) {
        self.store = store
        self.value = store.load()
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        store.save(value)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.store.saveAsync(self.value)
        }
    }
}
