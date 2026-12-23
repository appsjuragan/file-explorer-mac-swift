import AppKit
import Combine

enum FocusTarget { case address, search }

struct FocusRequest: Equatable {
    let target: FocusTarget
    let serial: Int
}

struct PropertiesTarget: Identifiable {
    let id: String   // path
}

struct FileClipboard {
    enum Mode { case copy, cut }
    var paths: [String]
    var mode: Mode
}

/// State and behaviour of one Explorer window. Plays the role the Zustand store played in
/// the Electron build: views observe it, AppKit lists call into it, disk work runs off the
/// main thread through `background(_:)`.
@MainActor
final class ExplorerModel: ObservableObject, Identifiable {
    let id = UUID()
    let homeDir: String
    let prefs: AppPreferences
    let folderViews: FolderViewStore
    weak var window: NSWindow?

    private let fs: FileSystemService
    private let cloud: CloudService
    private let archives: ArchiveService
    private let donationService: DonationService
    private let windowRegistry: WindowRegistry
    private let watcher = DirectoryWatcher()
    private let trashWatcher = DirectoryWatcher()
    private var bag = Set<AnyCancellable>()
    private var started = false

    static let trashDidChangeNotification = Notification.Name("fe.trashDidChange")

    // MARK: Navigation
    @Published private(set) var tabs: [Tab]
    @Published private(set) var activeTabID: UUID
    @Published private(set) var currentPath = PathUtils.home
    /// Set while the tab shows the inside of an archive (read-only); nil in ordinary folders.
    @Published private(set) var archiveLocation: ArchiveLocation?

    // MARK: Contents
    @Published private(set) var items: [FileItem] = []
    @Published private(set) var sections: [ItemSection] = []
    /// Bumped whenever `sections` changes; AppKit lists reload only when it moves.
    @Published private(set) var listVersion = 0
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: FileOpError?
    private(set) var visibleItems: [FileItem] = []
    /// Path → index in `visibleItems`; turns selection lookups into O(selection) instead of O(folder).
    private var indexByPath: [String: Int] = [:]
    private var loadTask: Task<Void, Never>?
    private var layoutTask: Task<Void, Never>?

    // MARK: Sidebar data
    @Published private(set) var quickLinks: [QuickLink] = []
    @Published private(set) var trashItemCount = 0
    @Published private(set) var drives: [DriveItem] = []
    @Published private(set) var cloudRoots: [CloudRoot] = []
    @Published private(set) var cloudMounts: [CloudMount] = []
    @Published var renamingCategoryID: String?

    // MARK: Folder tree (Navigation pane)
    @Published var treeExpandedPaths: Set<String> = [] {
        didSet { treeRevision &+= 1 }
    }
    @Published var treeChildren: [String: [FileItem]] = [:] {
        didSet { treeRevision &+= 1 }
    }
    /// Bumped whenever the folder tree's shape changes. Tree rows compare this instead of
    /// observing the whole model, so unrelated updates leave the sidebar alone.
    private(set) var treeRevision = 0
    /// Bookkeeping only (no view shows it), so it is not published.
    private var treeLoadingPaths: Set<String> = []

    // MARK: Selection / clipboard / rename
    @Published private(set) var selection: Set<String> = [] {
        didSet {
            selectionDigestCache = nil
            selectionRevision &+= 1
        }
    }
    /// Bumped on every selection change, so the file lists can tell "selection unchanged"
    /// without walking a large selection on each unrelated update.
    private(set) var selectionRevision = 0
    /// The selection resolved once per selection or listing change. View bodies read it on
    /// every update; it used to be re-sorted and re-summed each time.
    private var selectionDigestCache: SelectionDigest?
    @Published private(set) var clipboard: FileClipboard?
    @Published private(set) var osClipboardHasFiles = false
    @Published private(set) var renamingPath: String?
    /// What the Gallery's viewer shows; `nil` while it is closed.
    @Published private(set) var viewedItem: FileItem?
    private var pendingRenamePath: String?
    private var pendingSelectPath: String?

    // MARK: Search
    @Published private(set) var searchQuery = ""
    @Published private(set) var isSearchResults = false
    private var searchTask: Task<Void, Never>?

    // MARK: Transient UI
    @Published var pendingCompression: PendingCompression?
    @Published var pendingTransfer: PendingTransfer?
    @Published var propertiesTarget: PropertiesTarget?
    @Published var hexViewerTarget: HexViewerTarget?
    @Published var passwordRequest: ArchivePasswordRequest?
    @Published var isSetupPresented = false
    @Published var isDonatePresented = false
    @Published var isOpenWithKeeperPresented = false
    @Published var isCloudDrivePresented = false
    @Published var permanentOpenWithRequest: OpenWithRequest?
    private var activeArchiveCancellation: ArchiveCancellation?
    @Published private(set) var operation: OpProgress?
    private var activeOperationHandle: ProcessHandle?
    @Published private(set) var undoStack: [UndoEntry] = []
    @Published private(set) var statusMessage: String?
    @Published private(set) var focusRequest: FocusRequest?
    @Published var isAddressEditing = false
    private var statusTask: Task<Void, Never>?
    private var focusSerial = 0
    private var pendingWindowFrame: NSRect?

    @MainActor
    init(prefs: AppPreferences? = nil, folderViews: FolderViewStore? = nil, fs: FileSystemService = FileSystemService(), cloud: CloudService = CloudService(),
         archives: ArchiveService = .shared, donationService: DonationService = .shared, windowRegistry: WindowRegistry? = nil) {
        let prefs = prefs ?? AppPreferences.shared
        let folderViews = folderViews ?? FolderViewStore.shared
        self.prefs = prefs
        self.folderViews = folderViews
        self.fs = fs
        self.cloud = cloud
        self.archives = archives
        self.donationService = donationService
        self.windowRegistry = windowRegistry ?? .shared
        self.homeDir = fs.homeDirectory

        var initialTabs: [Tab] = [Tab(path: PathUtils.home)]
        var initialActiveID: UUID = initialTabs[0].id
        var initialPath = PathUtils.home
        var initialTree: Set<String> = []

        if prefs.value.restoreSession, let session = prefs.value.lastSession, !session.tabs.isEmpty {
            let validTabs = session.tabs.filter {
                $0.path == PathUtils.home || fs.isDirectory($0.path) || archives.location(for: $0.path) != nil
            }
            if !validTabs.isEmpty {
                initialTabs = validTabs
                let targetIdx = min(max(0, session.activeTabIndex), validTabs.count - 1)
                initialActiveID = validTabs[targetIdx].id
                initialPath = validTabs[targetIdx].path
                initialTree = Set(session.treeExpandedPaths.filter { fs.isDirectory($0) })
            }
        }

        tabs = initialTabs
        activeTabID = initialActiveID
        currentPath = initialPath
        treeExpandedPaths = initialTree

        // Windows share preferences: forward changes, and re-sort when a list setting moves.
        // Only settings a view displays: session snapshots and column widths are saved on
        // every navigation / column drag and must not redraw every window.
        prefs.$value
            .map(\.displayedSettings)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &bag)
        prefs.$value
            .map { ItemOrdering.Settings(showHidden: $0.showHidden, sortKey: $0.sortKey,
                                         sortDirection: $0.sortDirection, groupBy: $0.groupBy,
                                         mediaOnly: $0.viewMode == .gallery) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                self.recompute(self.settings)
            }
            .store(in: &bag)
        folderViews.didChange
            .filter { [weak self] change in
                guard let self else { return false }
                return FolderViewStore.normalize(self.currentPath) == change.path
            }
            .sink { [weak self] change in
                guard let self else { return }
                self.objectWillChange.send()
                if change.orderingChanged {
                    self.recompute(self.settings)
                }
            }
            .store(in: &bag)

        watcher.onChange = { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadCurrentDirectorySilently()
            }
        }
        trashWatcher.onChange = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshTrashStatus()
                if self.isTrash { self.reloadCurrentDirectorySilently() }
            }
        }
    }

    deinit {
        watcher.stop()
        trashWatcher.stop()
    }

    // MARK: - Settings (backed by shared preferences + per-folder views)

    private var defaultFolderView: FolderViewConfig {
        FolderViewConfig(
            viewMode: prefs.value.viewMode,
            sortKey: prefs.value.sortKey,
            sortDirection: prefs.value.sortDirection,
            groupBy: prefs.value.groupBy
        )
    }

    var currentFolderView: FolderViewConfig {
        folderViews.view(for: currentPath, fallback: defaultFolderView)
    }

    var viewMode: ViewMode { currentFolderView.viewMode }
    var isGallery: Bool { viewMode == .gallery }
    var sortKey: SortKey { currentFolderView.sortKey }
    var sortDirection: SortDirection { currentFolderView.sortDirection }
    var groupBy: GroupKey { currentFolderView.groupBy }
    var showHidden: Bool { prefs.value.showHidden }
    var previewOpen: Bool { prefs.value.previewOpen }
    var navigationPaneOpen: Bool { prefs.value.navigationPaneOpen }
    var quickAccessCollapsed: Bool { prefs.value.quickAccessCollapsed }
    var thisPCCollapsed: Bool { prefs.value.thisPCCollapsed }
    var categories: [SidebarCategory] { prefs.value.categories }
    var pinnedLinks: [QuickLink] { prefs.value.pinnedLinks }
    var recents: [String] { prefs.value.recents }
    var theme: AppThemeID { prefs.value.theme }
    var appearance: AppAppearance { prefs.value.appearance }
    var transparency: AppTransparency { prefs.value.transparency }
    var iconTheme: IconThemeID { prefs.value.iconTheme }
    var newTabDrives: NewTabDrivesOption { prefs.value.newTabDrives }
    var customThemePath: String? { prefs.value.customIconThemePath }
    var customThemeName: String {
        guard let path = prefs.value.customIconThemePath, !path.isEmpty else { return "Custom" }
        return PathUtils.basename(path)
    }

    func toggleQuickAccess() { prefs.value.quickAccessCollapsed.toggle() }
    func toggleThisPC() { prefs.value.thisPCCollapsed.toggle() }

    func setNewTabDrives(_ option: NewTabDrivesOption) {
        guard prefs.value.newTabDrives != option else { return }
        prefs.value.newTabDrives = option
    }

    var visibleNewTabDrives: [DriveItem] {
        Self.filterDrives(drives, for: newTabDrives)
    }

    nonisolated static func filterDrives(_ drives: [DriveItem], for option: NewTabDrivesOption) -> [DriveItem] {
        switch option {
        case .all: return drives
        case .mountedOnly: return drives.filter { !$0.isRoot }
        case .hidden: return []
        }
    }

    /// App-wide: preferences are shared, so every open window switches together.
    /// A theme brings its matching icons along, unless the user runs a custom icon folder.
    func setTheme(_ theme: AppThemeID) {
        guard prefs.value.theme != theme else { return }
        prefs.value.theme = theme
        ThemeManager.apply(theme: theme, appearance: prefs.value.appearance, transparency: prefs.value.transparency)
        if let icons = theme.matchingIconTheme, prefs.value.iconTheme != .custom { setIconTheme(icons) }
    }

    func setAppearance(_ appearance: AppAppearance) {
        guard prefs.value.appearance != appearance else { return }
        prefs.value.appearance = appearance
        ThemeManager.apply(theme: prefs.value.theme, appearance: appearance, transparency: prefs.value.transparency)
    }

    func setTransparency(_ transparency: AppTransparency) {
        guard prefs.value.transparency != transparency else { return }
        prefs.value.transparency = transparency
        ThemeManager.apply(theme: prefs.value.theme, appearance: prefs.value.appearance, transparency: transparency)
    }

    func setIconTheme(_ theme: IconThemeID) {
        prefs.value.iconTheme = theme
        IconThemeManager.shared.setTheme(theme, customPath: prefs.value.customIconThemePath)
        IconProvider.shared.reloadTheme()
        listVersion += 1
        objectWillChange.send()
    }

    func chooseCustomIconTheme() {
        IconThemeManager.shared.chooseCustomFolder(window: window) { [weak self] path in
            guard let self, let path else { return }
            self.prefs.value.customIconThemePath = path
            self.setIconTheme(.custom)
        }
    }

    func openCustomIconsFolder() {
        IconThemeManager.shared.openCustomFolder()
    }

    // MARK: - Session Persistence

    var restoreSession: Bool {
        get { prefs.value.restoreSession }
        set {
            prefs.value.restoreSession = newValue
            if !newValue { prefs.value.lastSession = nil }
            objectWillChange.send()
        }
    }

    func toggleRestoreSession() {
        restoreSession.toggle()
        if restoreSession {
            saveSession()
        } else {
            prefs.value.lastSession = nil
            prefs.flush()
        }
    }

    func saveSession() {
        guard restoreSession else {
            prefs.value.lastSession = nil
            return
        }
        let activeIdx = tabs.firstIndex(where: { $0.id == activeTabID }) ?? 0
        let session = SavedSession(
            tabs: tabs,
            activeTabIndex: activeIdx,
            currentPath: currentPath,
            viewMode: viewMode,
            previewOpen: previewOpen,
            navigationPaneOpen: navigationPaneOpen,
            sortKey: sortKey,
            sortDirection: sortDirection,
            groupBy: groupBy,
            treeExpandedPaths: Array(treeExpandedPaths)
        )
        prefs.value.lastSession = session
        prefs.flush()
        folderViews.flush()
    }

    private var sessionSaveTask: Task<Void, Never>?
    func scheduleSessionSave() {
        guard restoreSession else { return }
        sessionSaveTask?.cancel()
        sessionSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            self.saveSession()
        }
    }

    private var isInQuickAccess: Bool {
        let std = PathUtils.standardized(currentPath)
        if PathUtils.isTrash(std, homeDir: homeDir) { return true }
        if quickLinks.contains(where: { $0.path != PathUtils.home && PathUtils.standardized($0.path) == std }) { return true }
        if pinnedLinks.contains(where: { PathUtils.standardized($0.path) == std }) { return true }
        return false
    }

    private var settings: ItemOrdering.Settings {
        let view = currentFolderView
        return ItemOrdering.Settings(showHidden: showHidden, sortKey: view.sortKey,
                                     sortDirection: view.sortDirection, groupBy: view.groupBy,
                                     mediaOnly: view.viewMode == .gallery,
                                     hideSystemMetadata: isInQuickAccess)
    }

    var isHome: Bool { currentPath == PathUtils.home }
    var trashPath: String { PathUtils.trash(homeDir: homeDir) }
    var isTrash: Bool { PathUtils.isTrash(currentPath, homeDir: homeDir) }
    var isTrashEmpty: Bool { trashItemCount == 0 }
    var trashLink: QuickLink { QuickLink(name: "Trash", path: trashPath, icon: .trash) }
    var activeTab: Tab { tabs.first { $0.id == activeTabID } ?? tabs[0] }
    /// Selected items in display order. Called from view bodies, so it must not scan the folder.
    var selectedItems: [FileItem] { selectionDigest.items }
    /// Selected items plus the totals the status and command bars show, computed in one pass.
    var selectionDigest: SelectionDigest {
        if let cached = selectionDigestCache { return cached }
        let resolved = SelectionDigest(items: selection.compactMap { indexByPath[$0] }.sorted().map { visibleItems[$0] })
        selectionDigestCache = resolved
        return resolved
    }
    /// The visible item at `path`, if any.
    func item(at path: String) -> FileItem? { indexByPath[path].map { visibleItems[$0] } }
    var isInArchive: Bool { archiveLocation != nil }
    var isInCloudDrive: Bool { PathUtils.isCloud(currentPath) }
    var mountedCloudDrives: [CloudMount] { cloudMounts.filter(\.isMounted) }
    var canPaste: Bool { !isHome && !isInArchive && !isTrash && (clipboard != nil || osClipboardHasFiles) }
    /// Commands that change the current folder (new, rename, delete, cut) need a real one.
    var canModifyContents: Bool { !isHome && !isInArchive && !isTrash }
    var canRestoreSelection: Bool { isTrash && selectedItems.contains { $0.originalLocation != nil } }
    var canRestoreAnyTrashItem: Bool { isTrash && items.contains { $0.originalLocation != nil } }

    private static let readOnlyArchiveMessage = "Archives are read-only. Extract the items to change them."
    private static let archivePreviewBytes = 64 * 1024

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        windowRegistry.register(self)
        refreshClipboardStatus()
        loadLocations()
        refreshTrashStatus()
        trashWatcher.watch(path: trashPath)

        let center = NotificationCenter.default
        center.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.refreshClipboardStatus()
                self?.refreshTrashStatus()
                self?.reloadCurrentDirectorySilently()
            }.store(in: &bag)
        center.publisher(for: Self.trashDidChangeNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.refreshTrashStatus()
                if self.isTrash { self.reloadCurrentDirectorySilently() }
            }.store(in: &bag)
        let ws = NSWorkspace.shared.notificationCenter
        ws.publisher(for: NSWorkspace.didMountNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.loadLocations()
                self.refreshTrashStatus()
                if self.currentPath == "/Volumes" { self.reloadCurrentDirectorySilently() }
            }.store(in: &bag)
        ws.publisher(for: NSWorkspace.didUnmountNotification)
            .sink { [weak self] note in
                guard let self else { return }
                if let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                    self.handleVolumeUnmounted(PathUtils.standardized(url.path))
                }
                self.loadLocations()
                self.refreshTrashStatus()
                if self.currentPath == "/Volumes" { self.reloadCurrentDirectorySilently() }
            }.store(in: &bag)

        if let detached = windowRegistry.takePendingDetachedTab() {
            let tab = detached.tab
            tabs = [tab]
            activeTabID = tab.id
            pendingWindowFrame = detached.targetFrame
            if let frame = pendingWindowFrame, let window {
                window.setFrame(frame, display: true)
                pendingWindowFrame = nil
            }
            show(tab.path)
        } else {
            var startPath = currentPath
            if let env = ProcessInfo.processInfo.environment["FE_START_DIR"], fs.isDirectory(env) { startPath = env }
            let pending = windowRegistry.takePending()
            if let first = pending.first { startPath = first.folder }
            navigate(to: startPath, replace: true, select: pending.first?.selecting)
            pending.dropFirst().forEach { newTab(path: $0.folder, select: $0.selecting) }
        }
        offerSetupOnFirstRun()
        if windowRegistry.takePendingSetup() { isSetupPresented = true }
        if windowRegistry.takePendingOpenWithKeeper() { isOpenWithKeeperPresented = true }

        for path in treeExpandedPaths {
            loadTreeChildren(for: path)
        }

        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                self?.saveSession()
                self?.archives.purgeTemporaryFiles(includingCurrent: true)
            }.store(in: &bag)
        // Files opened from archives in an earlier run that didn't exit cleanly.
        let archives = archives
        Task.detached(priority: .utility) { archives.purgeTemporaryFiles(includingCurrent: false) }
        recheckDonationLicenseIfDue()
    }

    private func loadLocations() {
        let fs = fs, cloud = cloud
        Task { [weak self] in
            let (links, drives, roots) = await Task.detached(priority: .utility) {
                (fs.quickLinks(), fs.drives(), cloud.scanRoots())
            }.value
            guard let self else { return }
            self.quickLinks = links.map { $0.icon == .home ? QuickLink(name: $0.name, path: PathUtils.home, icon: .home) : $0 }
            self.drives = drives
            self.cloudRoots = roots
            if self.isInQuickAccess && !self.items.isEmpty {
                self.recompute(self.settings)
            }
        }
        refreshCloudMounts()
    }

    // MARK: - Background helper

    private func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, FileOpError> {
        await Task.detached(priority: .userInitiated) {
            do { return .success(try work()) } catch { return .failure(FileOpError(wrapping: error)) }
        }.value
    }

    // MARK: - Loading

    func refresh() {
        if isSearchResults { runSearch() }
        else if let cloudLoc = PathUtils.cloudLocation(for: currentPath) { loadCloud(cloudLoc, forceRefresh: true) }
        else { load(currentPath) }
        reloadTreeBranch(for: currentPath)
        reloadTreeBranch(for: PathUtils.parent(currentPath))
    }

    /// Silently reloads the current directory when the filesystem watcher detects external changes.
    /// Does not show a progress spinner and preserves user selection if items still exist.
    func reloadCurrentDirectorySilently() {
        guard !isHome, !isSearchResults, fs.isDirectory(currentPath) else { return }
        let path = currentPath
        let fs = fs, settings = settings, shownItems = items
        Task { [weak self] in
            // Success with nil: nothing changed, so there is nothing to sort, index or redraw.
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Loaded?, FileOpError> in
                do {
                    let items = try fs.readDirectory(path)
                    guard items != shownItems else { return .success(nil) }
                    FileIndexWorker.shared.indexLoadedItems(items, in: path)          // also invalidates stale stats
                    return .success(Loaded.make(items, settings))
                } catch { return .failure(FileOpError(wrapping: error)) }
            }.value
            guard let self, !Task.isCancelled, self.currentPath == path, !self.isSearchResults else { return }
            switch result {
            case .success(let loaded):
                if let loaded {
                    self.apply(loaded)
                    self.reloadTreeBranch(for: path)
                }
            case .failure(let error):
                if !self.fs.isDirectory(path) {
                    self.fail(error)
                }
            }
        }
    }

    private func load(_ path: String) {
        loadTask?.cancel()
        if path == PathUtils.home {
            setLayout(.empty)
            isLoading = false; loadError = nil
            return
        }
        if let location = archives.location(for: path) {
            loadArchive(location, password: nil)
            return
        }
        if let cloudLoc = PathUtils.cloudLocation(for: path) {
            loadCloud(cloudLoc, forceRefresh: false)
            return
        }
        isLoading = true
        loadError = nil
        let fs = fs, settings = settings
        loadTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Loaded, FileOpError> in
                do {
                    let items = try fs.readDirectory(path)
                    FileIndexWorker.shared.indexLoadedItems(items, in: path)
                    return .success(Loaded.make(items, settings))
                } catch { return .failure(FileOpError(wrapping: error)) }
            }.value
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let loaded):
                self.apply(loaded)
            case .failure(let error): self.fail(error)
            }
        }
    }

    /// Lists a folder inside an archive. The archive is parsed by the built-in engine on a
    /// background thread; nothing is unpacked to disk.
    private func loadArchive(_ location: ArchiveLocation, password: String?) {
        isLoading = true
        loadError = nil
        let archives = archives, settings = settings
        loadTask = Task { [weak self] in
            let result = await Self.archiveWork { Loaded.make(try archives.list(location, password: password), settings) }
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let loaded):
                self.apply(loaded)
            case .failure(let error) where error.code == .passwordRequired || error.code == .wrongPassword:
                self.setLayout(.empty)
                self.isLoading = false
                self.askPassword(
                    for: location.archivePath, isRetry: password != nil,
                    onCancel: { [weak self] in self?.leaveArchive(location) },
                    retry: { [weak self] entered in self?.loadArchive(location, password: entered) })
            case .failure(let error):
                self.fail(FileOpError(error.message))
            }
        }
    }

    /// Runs archive work off the main thread and keeps the engine's typed error.
    private static func archiveWork<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, ArchiveError> {
        await Task.detached(priority: .userInitiated) { () -> Result<T, ArchiveError> in
            do {
                return .success(try work())
            } catch let error as ArchiveError {
                return .failure(error)
            } catch {
                return .failure(ArchiveError.io((error as NSError).localizedDescription))
            }
        }.value
    }

    /// Password prompt was dismissed while opening an archive: go back to where the user came from.
    private func leaveArchive(_ location: ArchiveLocation) {
        guard currentPath == location.path else { return }
        if canGoBack { goBack() } else { navigate(to: PathUtils.parent(location.archivePath), replace: true) }
    }

    /// Items plus their sorted/grouped layout, computed together off the main thread.
    private struct Loaded: Sendable {
        let items: [FileItem]
        let visible: [FileItem]
        let sections: [ItemSection]
        let indexByPath: [String: Int]
        /// The settings this layout was computed with.
        let settings: ItemOrdering.Settings?

        static let empty = Loaded(items: [], visible: [], sections: [], indexByPath: [:], settings: nil)

        static func make(_ items: [FileItem], _ s: ItemOrdering.Settings) -> Loaded {
            let visible = ItemOrdering.visible(items, showHidden: s.showHidden, sortKey: s.sortKey,
                                               direction: s.sortDirection, mediaOnly: s.mediaOnly,
                                               hideSystemMetadata: s.hideSystemMetadata)
            var index = [String: Int](minimumCapacity: visible.count)
            for (i, item) in visible.enumerated() { index[item.path] = i }
            return Loaded(items: items, visible: visible, sections: ItemOrdering.sections(visible, groupBy: s.groupBy),
                          indexByPath: index, settings: s)
        }
    }

    /// Folders up to this size are re-sorted inline (no visible lag); larger ones off the main thread.
    private static let inlineLayoutLimit = 2_000

    private func setLayout(_ loaded: Loaded) {
        layoutTask?.cancel()
        let viewedIndex = viewedItem.flatMap { viewed in
            viewerMediaItems.firstIndex(where: { $0.path == viewed.path })
        } ?? 0
        items = loaded.items
        visibleItems = loaded.visible
        sections = loaded.sections
        indexByPath = loaded.indexByPath
        selectionDigestCache = nil
        listVersion += 1
        // Items that left the view (deleted, or filtered out by the gallery or "hidden items")
        // must leave the selection too, or Delete would act on files the user can't see.
        let stillVisible = selection.filter { indexByPath[$0] != nil }
        if stillVisible.count != selection.count { selection = stillVisible }
        // A file deleted while it is being viewed gives way to the one after it.
        if let viewed = viewedItem {
            let media = viewerMediaItems
            if viewMode.opensMediaInViewer, !media.isEmpty {
                let next = media.first(where: { $0.path == viewed.path })
                    ?? media[min(viewedIndex, media.count - 1)]
                showInViewer(next)
            } else {
                closeViewer()
            }
        }
    }

    private func apply(_ loaded: Loaded) {
        setLayout(loaded)
        isLoading = false
        loadError = nil
        if isGallery, let requested = pendingRenamePath ?? pendingSelectPath, indexByPath[requested] == nil,
           loaded.items.contains(where: { $0.path == requested }) {
            flash("“\(PathUtils.basename(requested))” is in this folder, but the gallery shows only media files.")
        }
        if let pending = pendingRenamePath {
            pendingRenamePath = nil
            if indexByPath[pending] != nil {
                selection = [pending]
                renamingPath = pending
            }
        } else if let toSelect = pendingSelectPath {
            pendingSelectPath = nil
            if indexByPath[toSelect] != nil {
                selection = [toSelect]
            }
        }
        // Sort/group/hidden settings changed while this was loading: lay it out again.
        if loaded.settings != settings { recompute(settings) }
    }

    private func fail(_ error: FileOpError) {
        setLayout(.empty)
        isLoading = false
        loadError = error
    }

    private func recompute(_ s: ItemOrdering.Settings) {
        let items = items
        if items.count <= Self.inlineLayoutLimit {
            setLayout(Loaded.make(items, s))
            return
        }
        layoutTask?.cancel()
        layoutTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { Loaded.make(items, s) }.value
            guard let self, !Task.isCancelled else { return }
            self.setLayout(loaded)
        }
    }

    // MARK: - Navigation

    func navigate(to path: String, replace: Bool = false, select: String? = nil, syncTree: Bool = true) {
        pendingSelectPath = select
        updateActiveTab { tab in
            if replace { tab.history[tab.index] = path }
            else {
                tab.history = Array(tab.history.prefix(tab.index + 1)) + [path]
                tab.index = tab.history.count - 1
            }
        }
        show(path, select: select, syncTree: syncTree)
    }

    private func show(_ path: String, select: String? = nil, syncTree: Bool = true) {
        currentPath = path
        archiveLocation = path == PathUtils.home ? nil : archives.location(for: path)
        selection = select.map { [$0] } ?? []
        pendingSelectPath = select
        renamingPath = nil
        closeViewer()
        isAddressEditing = false
        cancelSearch(reload: false)
        load(path)
        if path == PathUtils.home || archiveLocation != nil || PathUtils.isCloud(path) {
            watcher.stop()                       // an archive or cloud drive doesn't use local FSEvents
        } else {
            watcher.watch(path: path)
        }
        // Inside an archive the tree follows the folder that holds the archive file.
        if syncTree {
            syncTreeToOpenedFolder(archiveLocation.map { PathUtils.parent($0.archivePath) } ?? path)
        }
        scheduleSessionSave()
    }

    /// From search results: opens the original folder location and selects the target file.
    func openOriginalLocation(for path: String) {
        let parent = PathUtils.parent(path)
        guard fs.isDirectory(parent) || archives.location(for: parent) != nil else { return }
        cancelSearch(reload: false)
        navigate(to: parent, select: path)
    }

    var canGoBack: Bool { activeTab.index > 0 }
    var canGoForward: Bool { activeTab.index < activeTab.history.count - 1 }
    var canGoUp: Bool { !isHome && currentPath != "/" && !PathUtils.isCloudRoot(currentPath) }

    func goBack() {
        guard canGoBack else { return }
        updateActiveTab { $0.index -= 1 }
        show(activeTab.path)
    }

    func goForward() {
        guard canGoForward else { return }
        updateActiveTab { $0.index += 1 }
        show(activeTab.path)
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: PathUtils.parent(currentPath))
    }

    func goHome() { navigate(to: PathUtils.home) }

    /// Address-bar submit: expands "~", rejects missing folders with a message.
    func navigateTyped(_ text: String) {
        let path = PathUtils.resolveTyped(text, homeDir: homeDir, currentPath: currentPath)
        if let cloudLoc = PathUtils.cloudLocation(for: path) {
            if let mount = cloudMounts.first(where: { $0.id == cloudLoc.mountID }) {
                if mount.isMounted { navigate(to: path) }
                else { flash("“\(mount.displayName)” is unmounted. Mount it from Cloud Drive first.") }
            } else {
                flash("Can't find cloud drive \"\(cloudLoc.mountID)\".")
            }
        }
        else if fs.isDirectory(path) { navigate(to: path) }
        else if archives.location(for: path) != nil { navigate(to: path) }      // an archive, or a folder inside one
        else if fs.exists(path) { navigate(to: PathUtils.parent(path)); selection = [path] }
        else { flash("Can't find \"\(PathUtils.basename(path))\". Check the spelling and try again.") }
        isAddressEditing = false
    }

    private func updateActiveTab(_ body: (inout Tab) -> Void) {
        guard let i = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        body(&tabs[i])
    }

    // MARK: - Tabs

    /// `select` highlights an item of the folder once it has loaded ("Show in Finder" requests).
    func newTab(path: String? = nil, select: String? = nil) {
        let tab = Tab(path: path ?? PathUtils.home)
        tabs.append(tab)
        activeTabID = tab.id
        show(tab.path, select: select)
        scheduleSessionSave()
    }

    /// Opens in the background, like a browser's middle-click.
    func openInNewTab(_ path: String) {
        tabs.append(Tab(path: path))
        scheduleSessionSave()
    }

    func duplicateActiveTab() { newTab(path: currentPath) }

    func closeTab(_ id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        if tabs.count == 1 { window?.performClose(nil); return }
        let wasActive = id == activeTabID
        tabs.remove(at: idx)
        if wasActive {
            let next = tabs[min(idx, tabs.count - 1)]
            activeTabID = next.id
            show(next.path)
        }
        scheduleSessionSave()
    }

    func closeOtherTabs(keeping id: UUID) {
        guard let keep = tabs.first(where: { $0.id == id }) else { return }
        tabs = [keep]
        if activeTabID != id { activeTabID = id; show(keep.path) }
        scheduleSessionSave()
    }

    func setActiveTab(_ id: UUID) {
        guard id != activeTabID, let tab = tabs.first(where: { $0.id == id }) else { return }
        activeTabID = id
        show(tab.path)
        scheduleSessionSave()
    }

    func takePendingWindowFrame() -> NSRect? {
        defer { pendingWindowFrame = nil }
        return pendingWindowFrame
    }

    /// Removes `id` from this window (when multiple tabs exist) and opens it in a new window.
    @discardableResult
    func popOutTab(_ id: UUID, dropScreenPoint: NSPoint? = nil) -> Bool {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == id }) else { return false }
        let detached = tabs.remove(at: idx)
        if activeTabID == id {
            let next = tabs[min(idx, tabs.count - 1)]
            activeTabID = next.id
            show(next.path)
        }
        scheduleSessionSave()
        let screenVisibleFrame: NSRect?
        if let dropScreenPoint {
            screenVisibleFrame = (NSScreen.screens.first { $0.frame.contains(dropScreenPoint) } ?? NSScreen.main)?.visibleFrame
        } else if let sourceFrame = window?.frame {
            screenVisibleFrame = (NSScreen.screens.first { $0.frame.intersects(sourceFrame) } ?? NSScreen.main)?.visibleFrame
        } else {
            screenVisibleFrame = nil
        }
        let targetFrame = Self.detachedWindowFrame(
            from: window?.frame,
            dropScreenPoint: dropScreenPoint,
            visibleFrame: screenVisibleFrame
        )
        windowRegistry.openDetachedTab(detached, targetFrame: targetFrame)
        return true
    }

    nonisolated static func isPointOutsideWindow(_ screenPoint: NSPoint, windowFrame: NSRect?) -> Bool {
        guard let windowFrame else { return false }
        return !windowFrame.contains(screenPoint)
    }

    nonisolated static func detachedWindowFrame(
        from sourceFrame: NSRect?,
        dropScreenPoint: NSPoint?,
        visibleFrame: NSRect? = nil
    ) -> NSRect? {
        let size = sourceFrame?.size ?? NSSize(width: 1180, height: 760)
        if let dropScreenPoint {
            let rawOrigin = NSPoint(
                x: dropScreenPoint.x - min(160, size.width * 0.25),
                y: dropScreenPoint.y + 19 - size.height
            )
            return clampWindowFrame(NSRect(origin: rawOrigin, size: size), to: visibleFrame)
        }
        guard let sourceFrame else { return nil }
        let cascadedOrigin = NSPoint(x: sourceFrame.origin.x + 28, y: sourceFrame.origin.y - 28)
        return clampWindowFrame(NSRect(origin: cascadedOrigin, size: size), to: visibleFrame)
    }

    private nonisolated static func clampWindowFrame(_ frame: NSRect, to visibleFrame: NSRect?) -> NSRect {
        guard let visibleFrame else { return frame }
        let width = min(frame.width, visibleFrame.width)
        let height = min(frame.height, visibleFrame.height)
        let x = min(max(frame.origin.x, visibleFrame.minX), visibleFrame.maxX - width)
        let y = min(max(frame.origin.y, visibleFrame.minY), visibleFrame.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - Selection

    func setSelection(_ paths: Set<String>) { if paths != selection { selection = paths } }
    func selectOne(_ path: String) { selection = [path] }
    func selectAll() { selection = Set(visibleItems.map(\.path)) }
    func selectNone() { selection = [] }
    func invertSelection() { selection = Set(visibleItems.map(\.path)).subtracting(selection) }

    /// Selection a context menu should act on: the clicked item joins the selection if it
    /// isn't already part of it (same rule as Explorer).
    func contextSelection(for path: String) -> [String] {
        if !selection.contains(path) { selection = [path] }
        return Array(selection)
    }

    // MARK: Type-ahead (icon views; the table has native type-select)
    private var typeBuffer = ""
    private var typeTime = Date.distantPast

    func typeAhead(_ characters: String) {
        guard !visibleItems.isEmpty else { return }
        let now = Date()
        let expired = now.timeIntervalSince(typeTime) > 0.8
        typeTime = now
        var cycle = false
        if expired { typeBuffer = characters }
        else if typeBuffer.lowercased() == characters.lowercased() { typeBuffer = characters; cycle = true }
        else { typeBuffer += characters }
        let needle = typeBuffer.lowercased()
        var current = -1
        if selection.count == 1, let selected = selection.first, let idx = indexByPath[selected] { current = idx }
        let start = cycle ? (current + 1 + visibleItems.count) % visibleItems.count : 0
        for k in 0..<visibleItems.count {
            let idx = (start + k) % visibleItems.count
            if visibleItems[idx].name.lowercased().hasPrefix(needle) { selection = [visibleItems[idx].path]; return }
        }
    }

    func selectFirst() { if let f = visibleItems.first { selection = [f.path] } }
    func selectLast() { if let l = visibleItems.last { selection = [l.path] } }

    // MARK: - Opening

    func openItem(_ item: FileItem) {
        if PathUtils.isCloud(item.path) {
            if item.opensAsFolder { navigate(to: item.path) }
            else if let loc = PathUtils.cloudLocation(for: item.path) { openCloudEntry(loc) }
            return
        }
        if isInArchive {
            // Folders open in place; a file is unpacked to a private temporary copy first.
            if item.opensAsFolder { navigate(to: item.path) } else { openArchiveEntry(item.path, password: nil) }
            return
        }
        recordRecent(item.path)
        if viewMode.opensMediaInViewer && !item.isDirectory && indexByPath[item.path] != nil && FileKinds.mediaKinds.contains(item.kind) {
            showInViewer(item)
            return
        }
        if item.opensAsFolder { navigate(to: item.path) }
        else if ArchiveService.isArchiveName(item.name) { navigate(to: item.path) }     // browse it like a folder
        else if let error = SystemActions.open(item.path) { flash(error) }
    }

    /// Opens a file that lives inside an archive: nested archives are browsed in this window,
    /// anything else goes to its default app.
    private func openArchiveEntry(_ path: String, password: String?) {
        guard let location = archives.location(for: path) else { return }
        let archives = archives
        isLoading = true
        Task { [weak self] in
            let result = await Self.archiveWork { try archives.materialize(location, password: password) }
            guard let self else { return }
            self.isLoading = false
            switch result {
            case .success(let copy):
                if ArchiveService.isArchiveName(PathUtils.basename(copy)) { self.navigate(to: copy) }
                else if let error = SystemActions.open(copy) { self.flash(error) }
            case .failure(let error) where error.code == .passwordRequired || error.code == .wrongPassword:
                self.askPassword(for: location.archivePath, isRetry: password != nil, onCancel: nil,
                                 retry: { [weak self] entered in self?.openArchiveEntry(path, password: entered) })
            case .failure(let error):
                self.flash(error.message)
            }
        }
    }

    func openSelection() {
        let chosen = selectedItems
        if let first = chosen.first, chosen.count == 1 || isGallery { openItem(first) }
        else { chosen.filter { !$0.isDirectory || $0.kind == .app }.forEach(openItem) }
    }

    // MARK: Media viewer

    /// Media files currently shown in display order (powers the viewer's filmstrip and ← / → stepping).
    var viewerMediaItems: [FileItem] {
        sections.flatMap(\.items).filter { !$0.isDirectory && FileKinds.mediaKinds.contains($0.kind) }
    }

    func showInViewer(_ item: FileItem) {
        if viewedItem != item { viewedItem = item }
        setSelection([item.path])
    }

    /// Moves to the next (1) or previous (-1) media file in the order the view shows them.
    func stepViewer(by offset: Int) {
        let shown = viewerMediaItems
        guard let viewed = viewedItem, let index = shown.firstIndex(where: { $0.path == viewed.path }),
              shown.indices.contains(index + offset) else { return }
        showInViewer(shown[index + offset])
    }

    func closeViewer() {
        if viewedItem != nil { viewedItem = nil }
    }

    func openPath(_ path: String) {
        if path == PathUtils.home || fs.isDirectory(path) {
            if let resolved = try? fs.fileItem(at: path) {
                openItem(resolved)
            } else {
                navigate(to: path)
            }
        } else if let resolved = try? fs.fileItem(at: path) {
            openItem(resolved)
        } else if let error = SystemActions.open(path) {
            flash(error)
        }
    }

    func resolvedItem(at path: String) -> FileItem? {
        item(at: path) ?? (try? fs.fileItem(at: path))
    }

    func openWithSelection() {
        guard let first = selection.first else { return }
        openWith(first)
    }

    func openWith(_ path: String) {
        guard !isInArchive else { flash("Extract the file first to choose an app for it."); return }
        Task { if let error = await SystemActions.openWith(path) { flash(error) } }
    }

    func openWithApplication(_ path: String, appURL: URL) {
        guard !isInArchive else { flash("Extract the file first to choose an app for it."); return }
        Task { if let error = await SystemActions.openWithApplication(path, appURL: appURL) { flash(error) } }
    }

    func alwaysOpenWithSelection() {
        guard let first = selection.first else { return }
        alwaysOpenWith(first)
    }

    func alwaysOpenWith(_ path: String) {
        guard !isInArchive else { flash("Extract the file first to choose an app for it."); return }
        if let request = OpenWithKeeperService.shared.makeRequest(forFileAt: path) {
            permanentOpenWithRequest = request
        } else if let error = OpenWithKeeperService.shared.errorMessage {
            OpenWithKeeperService.shared.errorMessage = nil
            flash(error)
        }
    }

    func revealInFinder(_ path: String? = nil) {
        // Finder can't show the inside of an archive; reveal the archive file instead.
        SystemActions.reveal(archiveLocation?.archivePath ?? path ?? selection.first ?? currentPath)
    }

    func openTerminal(at path: String? = nil) {
        guard !isInArchive else { flash("A terminal can't be opened inside an archive."); return }
        let target = path ?? currentPath
        SystemActions.openInTerminal(target == PathUtils.home ? homeDir : target)
    }

    func copyPaths(_ explicitPaths: [String]? = nil) {
        let paths = (explicitPaths ?? Array(selection)).sorted()
        SystemActions.copyText(paths.isEmpty ? currentPath : paths.joined(separator: "\n"))
        flash("Path copied")
    }

    func share(from view: NSView) {
        guard !isInArchive else { flash("Extract the items first to share them."); return }
        SystemActions.share(Array(selection), relativeTo: view)
    }

    // MARK: - Volumes / Eject

    func canEject(_ path: String) -> Bool {
        let std = PathUtils.standardized(path)
        return drives.first(where: { PathUtils.standardized($0.path) == std })?.isEjectable ?? false
    }

    func eject(_ path: String) {
        let target = PathUtils.standardized(path)
        guard canEject(target) else { return }
        let name = drives.first(where: { PathUtils.standardized($0.path) == target })?.name
            ?? PathUtils.displayName(target, homeDir: homeDir)

        let wasInside = PathUtils.isInside(currentPath, root: target)
        if wasInside {
            watcher.stop()
            loadTask?.cancel()
            searchTask?.cancel()
        }
        treeExpandedPaths = treeExpandedPaths.filter { !PathUtils.isInside($0, root: target) }
        for key in treeChildren.keys where PathUtils.isInside(key, root: target) {
            treeChildren.removeValue(forKey: key)
        }

        flash("Ejecting “\(name)”…")
        Task { [weak self] in
            let error = await SystemActions.eject(target)
            guard let self else { return }
            if let error {
                self.flash("Couldn't eject “\(name)”: \(error)")
                if wasInside { self.watcher.watch(path: self.currentPath) }
                return
            }
            self.flash("Ejected “\(name)”")
            self.handleVolumeUnmounted(target)
            self.loadLocations()
            if self.currentPath == "/Volumes" {
                self.reloadCurrentDirectorySilently()
            }
        }
    }

    private func handleVolumeUnmounted(_ volumePath: String) {
        var activeNeedsHome = false
        for i in tabs.indices {
            if PathUtils.isInside(tabs[i].path, root: volumePath) {
                tabs[i].history = [PathUtils.home]
                tabs[i].index = 0
                if tabs[i].id == activeTabID {
                    activeNeedsHome = true
                }
            }
        }
        if activeNeedsHome {
            show(PathUtils.home)
        } else {
            scheduleSessionSave()
        }
    }

    // MARK: - Clipboard

    func copySelection() {
        copy(paths: Array(selection))
    }

    func copy(paths: [String]) {
        guard !paths.isEmpty else { return }
        clipboard = FileClipboard(paths: paths, mode: .copy)
        if (isInArchive && paths.allSatisfy({ archives.location(for: $0) != nil })) || paths.allSatisfy({ PathUtils.isCloud($0) }) {
            // These items exist only inside an archive or cloud drive, so other apps can't paste them;
            // pasting into a folder of this app extracts or downloads them.
            SystemActions.clearPasteboard()
            osClipboardHasFiles = false
            flash(PathUtils.isCloud(paths[0]) ? "Copied. Paste into a local folder to download." : "Copied. Paste into a folder to extract.")
            return
        }
        osClipboardHasFiles = true
        SystemActions.writeFiles(paths)
    }

    func cutSelection() {
        cut(paths: Array(selection))
    }

    func cut(paths: [String]) {
        guard !paths.isEmpty else { return }
        guard !isInArchive else { flash(Self.readOnlyArchiveMessage); return }
        clipboard = FileClipboard(paths: paths, mode: .cut)
        osClipboardHasFiles = true
        // Other apps have no "cut"; pasting there behaves like a copy.
        SystemActions.writeFiles(paths)
    }

    func canPasteInto(_ destination: String) -> Bool {
        destination != PathUtils.home
            && !PathUtils.isTrash(destination, homeDir: homeDir)
            && archives.location(for: destination) == nil
            && (clipboard != nil || osClipboardHasFiles)
    }

    func paste(into destination: String? = nil) {
        let target = destination ?? currentPath
        guard target != PathUtils.home else { return }
        guard !PathUtils.isTrash(target, homeDir: homeDir) else { return }
        guard archives.location(for: target) == nil else { flash(Self.readOnlyArchiveMessage); return }
        // The OS pasteboard is the source of truth, so files copied in Finder paste here too.
        // Our own clipboard only upgrades a paste of our own cut to a move.
        let os = SystemActions.readFiles()
        let paths = os.isEmpty ? (clipboard?.paths ?? []) : os
        guard !paths.isEmpty else { return }
        let isOwn = clipboard.map { Set($0.paths) == Set(paths) } ?? false
        let isCut = isOwn && clipboard?.mode == .cut
        if paths.allSatisfy({ PathUtils.isCloud($0) }) || PathUtils.isCloud(target) {
            performCloudTransfer(paths, to: target)
            return
        }
        performTransfer(paths, to: target, op: isCut ? .move : .copy, clearCut: isCut)
    }

    func refreshClipboardStatus() { osClipboardHasFiles = !SystemActions.readFiles().isEmpty }

    // MARK: - Transfers

    /// What a drop should do: ⌃ (Ctrl) or ⌥ (Option) copies; otherwise a move on the same volume and a copy elsewhere.
    func dropOperation(sources: [String], destination: String, copyModifier: Bool) -> OpKind {
        if copyModifier { return .copy }
        guard let first = sources.first else { return .copy }
        return fs.sameVolume(first, destination) ? .move : .copy
    }

    func dropOperation(sources: [String], destination: String, optionDown: Bool) -> OpKind {
        dropOperation(sources: sources, destination: destination, copyModifier: optionDown)
    }

    /// False for drops that can't do anything (onto itself, move into the same folder).
    func canAccept(sources: [String], destination: String, op: OpKind) -> Bool {
        guard destination != PathUtils.home, !sources.isEmpty else { return false }
        guard archives.location(for: destination) == nil else { return false }      // archives are read-only
        let dest = PathUtils.standardized(destination)
        if PathUtils.isTrash(dest, homeDir: homeDir) {
            return !sources.contains { PathUtils.isInside($0, root: dest) }
        }
        for src in sources.map(PathUtils.standardized) {
            if PathUtils.isInside(dest, root: src) { return false }
            if op == .move && PathUtils.parent(src) == dest { return false }
        }
        return true
    }

    func performTransfer(_ sources: [String], to destination: String, op: OpKind, clearCut: Bool = false) {
        guard !sources.isEmpty, destination != PathUtils.home else { return }
        guard archives.location(for: destination) == nil else { flash(Self.readOnlyArchiveMessage); return }
        if PathUtils.isTrash(destination, homeDir: homeDir) {
            guard !sources.contains(where: { PathUtils.isInside($0, root: trashPath) }) else { return }
            delete(paths: sources)
            return
        }
        if let location = archives.location(for: sources[0]), !location.isRoot {
            // The sources live inside an archive: "copying" them means extracting.
            extractEntries(sources, to: destination)
            return
        }
        let conflicts = fs.conflicts(sources: sources, destination: destination)
        if conflicts.isEmpty {
            runTransfer(sources, destination, op, .keepBoth, clearCut)
        } else {
            pendingTransfer = PendingTransfer(sources: sources, destination: destination, op: op,
                                              conflicts: conflicts, clearCut: clearCut)
        }
    }

    /// `nil` cancels.
    func resolveConflict(_ policy: ConflictPolicy?) {
        guard let pending = pendingTransfer else { return }
        pendingTransfer = nil
        guard let policy else { return }
        runTransfer(pending.sources, pending.destination, pending.op, policy, pending.clearCut)
    }

    private func runTransfer(_ sources: [String], _ destination: String, _ op: OpKind,
                             _ policy: ConflictPolicy, _ clearCut: Bool) {
        let movedFromTrash = op == .move && sources.contains {
            TrashMetadata.isTrashDirectory(PathUtils.parent($0), homeDir: homeDir)
        }
        operation = OpProgress(op: op, done: 0, total: sources.count, name: "")
        let fs = fs
        let sink = progressSink()
        Task { [weak self] in
            let result = await self?.background { try fs.transfer(op, sources: sources, to: destination, policy: policy, progress: sink) }
            guard let self, let outcome = result else { return }
            self.operation = nil
            if clearCut { self.clipboard = nil; self.osClipboardHasFiles = false; SystemActions.clearPasteboard() }
            switch outcome {
            case .failure(let error): self.flash(error.message)
            case .success(let done) where !done.moves.isEmpty:
                self.record(op == .move ? .move(done.moves) : .copy(created: done.moves.map(\.to)))
            case .success: break
            }
            if movedFromTrash {
                self.refreshTrashStatus()
                NotificationCenter.default.post(name: Self.trashDidChangeNotification, object: nil)
            }
            self.refresh()
        }
    }

    private func progressSink() -> @Sendable (OpProgress) -> Void {
        { [weak self] progress in Task { @MainActor in self?.updateProgress(progress) } }
    }

    private func updateProgress(_ p: OpProgress) { if operation != nil { operation = p } }

    // MARK: - Undo

    private func record(_ entry: UndoEntry) { undoStack = Array((undoStack + [entry]).suffix(50)) }

    func undo() {
        guard let entry = undoStack.last else { flash("Nothing to undo"); return }
        undoStack.removeLast()
        let fs = fs
        Task { [weak self] in
            let result: Result<Void, FileOpError>? = await self?.background {
                switch entry {
                case .rename(let from, let to): _ = try fs.rename(to, to: PathUtils.basename(from))
                case .move(let moves): try fs.restore(moves.map { FileMove(from: $0.from, to: $0.to) })
                case .trash(let moves): try fs.restore(moves)
                case .copy(let created):
                    let r = fs.trash(created)
                    if !r.failed.isEmpty { throw FileOpError("Couldn't undo: \(r.failed.joined(separator: ", "))") }
                }
            }
            let hadTrashRestore: Bool
            if case .trash = entry { hadTrashRestore = true } else { hadTrashRestore = false }
            if case .failure(let error)? = result { self?.flash(error.message) }
            if hadTrashRestore || (self?.isTrash == true) {
                self?.refreshTrashStatus()
                NotificationCenter.default.post(name: Self.trashDidChangeNotification, object: nil)
            }
            self?.refresh()
        }
    }

    // MARK: - Rename / create / delete / Trash

    func refreshTrashStatus() {
        let fs = fs
        Task { [weak self] in
            let count = await Task.detached(priority: .utility) { fs.trashItemCount() }.value
            guard let self, self.trashItemCount != count else { return }
            self.trashItemCount = count
        }
    }

    func emptyTrash() {
        guard operation == nil else { return }
        let fs = fs
        Task { [weak self] in
            let count = await Task.detached(priority: .utility) { fs.trashItemCount() }.value
            guard let self else { return }
            self.trashItemCount = count
            guard count > 0 else {
                self.flash("The Trash is already empty.")
                return
            }
            let confirmed = SystemActions.confirm(
                title: "Empty the Trash?",
                message: "Are you sure you want to permanently erase the items in the Trash? You can't undo this action.",
                actionTitle: "Empty Trash"
            )
            guard confirmed else { return }
            self.operation = OpProgress(op: .delete, done: 0, total: count, name: "")
            let sink = self.progressSink()
            let outcome = await self.background { fs.emptyTrash(progress: sink) }
            self.operation = nil
            switch outcome {
            case .failure(let error):
                self.flash(error.message)
            case .success(let res):
                self.undoStack.removeAll {
                    if case .trash = $0 { return true }
                    return false
                }
                if !res.failed.isEmpty {
                    self.flash("Couldn't remove: \(res.failed.joined(separator: ", "))")
                } else {
                    self.flash("Emptied Trash")
                }
            }
            if self.isTrash { self.selection = [] }
            self.refreshTrashStatus()
            NotificationCenter.default.post(name: Self.trashDidChangeNotification, object: nil)
            self.refresh()
        }
    }

    func restoreSelectedFromTrash() {
        restoreFromTrash(paths: selectedItems.map(\.path))
    }

    func restoreAllFromTrash() {
        guard isTrash, !items.isEmpty else { return }
        let restorable = items.filter { $0.originalLocation != nil }.map(\.path)
        guard !restorable.isEmpty else {
            flash("No items have a known original location to restore.")
            return
        }
        guard SystemActions.confirm(
            title: "Restore all items from Trash?",
            message: "Are you sure you want to restore \(restorable.count) item\(restorable.count == 1 ? "" : "s") to their original locations?",
            actionTitle: "Restore All"
        ) else { return }
        restoreFromTrash(paths: restorable)
    }

    func restoreFromTrash(paths: [String]) {
        guard !paths.isEmpty, operation == nil else { return }
        let fs = fs
        Task { [weak self] in
            let result = await self?.background { fs.restoreFromTrash(paths) }
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.flash(error.message)
            case .success(let res):
                res.restoredParents.forEach {
                    FileIndexWorker.shared.invalidateFolderStats(for: $0)
                    self.reloadTreeBranch(for: $0)
                }
                if !res.failed.isEmpty {
                    self.flash("Couldn't restore: \(res.failed.joined(separator: ", "))")
                } else if res.restoredPaths.count == 1 {
                    self.flash("Restored “\(PathUtils.basename(res.restoredPaths[0]))”")
                } else if !res.restoredPaths.isEmpty {
                    self.flash("Restored \(res.restoredPaths.count) items")
                }
            case .none:
                break
            }
            self.selection.subtract(paths)
            self.refreshTrashStatus()
            NotificationCenter.default.post(name: Self.trashDidChangeNotification, object: nil)
            self.refresh()
        }
    }

    func beginRename(_ path: String? = nil) {
        guard let target = path ?? (selection.count == 1 ? selection.first : nil) else { return }
        guard !isInArchive else { flash(Self.readOnlyArchiveMessage); return }
        closeViewer()                              // the name is edited in the list
        selection = [target]
        renamingPath = target
    }

    func renameFolder(at path: String) {
        if indexByPath[path] != nil {
            beginRename(path)
            return
        }
        let currentName = PathUtils.basename(path)
        guard let newName = SystemActions.promptRename(currentName: currentName), newName != currentName else { return }
        performRename(path, to: newName)
    }

    func cancelRename() { renamingPath = nil }

    func commitRename(_ newName: String) {
        guard let target = renamingPath else { return }
        renamingPath = nil
        guard !newName.trimmingCharacters(in: .whitespaces).isEmpty, newName != PathUtils.basename(target) else { return }
        performRename(target, to: newName)
    }

    private func performRename(_ target: String, to newName: String) {
        if let cloudLoc = PathUtils.cloudLocation(for: target) {
            let parent = PathUtils.parent(target)
            Task { [weak self] in
                guard let self else { return }
                do {
                    let newPath = try await CloudMountService.shared.rename(location: cloudLoc, newName: newName)
                    if self.selection.contains(target) { self.selection = [newPath] }
                    self.reloadTreeBranch(for: parent)
                    self.refresh()
                } catch {
                    self.flash(error.localizedDescription)
                }
            }
            return
        }
        let fs = fs
        let parent = PathUtils.parent(target)
        Task { [weak self] in
            guard let result = await self?.background({ try fs.rename(target, to: newName) }), let self else { return }
            switch result {
            case .failure(let error): self.flash(error.message)
            case .success(let item):
                self.record(.rename(from: target, to: item.path))
                if self.selection.contains(target) { self.selection = [item.path] }
                FileIndexWorker.shared.removeEntry(at: target)
                FileIndexWorker.shared.invalidateFolderStats(for: parent)
                self.reloadTreeBranch(for: parent)
            }
            self.refresh()
        }
    }

    func createFolder() { create("New folder") { try $0.createFolder(in: $1, name: $2) } }
    func createTextFile() { create("New Text Document.txt") { try $0.createTextFile(in: $1, name: $2) } }

    private func create(_ name: String, _ make: @escaping @Sendable (FileSystemService, String, String) throws -> FileItem) {
        guard !isHome else { flash("Can't create items on the Home page"); return }
        guard !isInArchive else { flash(Self.readOnlyArchiveMessage); return }
        if let cloudLoc = PathUtils.cloudLocation(for: currentPath) {
            guard name == "New folder" else {
                flash("Only folders can be created directly in a Cloud Drive.")
                return
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    let item = try await CloudMountService.shared.createFolder(in: cloudLoc, name: name)
                    self.pendingRenamePath = item.path
                    self.refresh()
                } catch {
                    self.flash(error.localizedDescription)
                }
            }
            return
        }
        let fs = fs, dir = currentPath
        Task { [weak self] in
            guard let result = await self?.background({ try make(fs, dir, name) }) else { return }
            switch result {
            case .failure(let error): self?.flash(error.message)
            case .success(let item):
                self?.pendingRenamePath = item.path
                FileIndexWorker.shared.invalidateFolderStats(for: dir)
                self?.refresh()
            }
        }
    }

    func deleteSelection() {
        delete(paths: Array(selection))
    }

    func delete(paths: [String]) {
        guard !paths.isEmpty else { return }
        if paths.allSatisfy({ PathUtils.isCloud($0) }) {
            let subject = paths.count == 1 ? "“\(PathUtils.basename(paths[0]))”" : "\(paths.count) items"
            guard SystemActions.confirm(
                title: "Delete \(subject) from Cloud Drive?",
                message: "Items will be moved to your cloud trash or deleted.",
                actionTitle: "Delete"
            ) else { return }
            let locs = paths.compactMap(PathUtils.cloudLocation(for:))
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await CloudMountService.shared.delete(locations: locs)
                    self.selection.subtract(paths)
                    self.refresh()
                } catch {
                    self.flash(error.localizedDescription)
                }
            }
            return
        }
        guard !isInArchive || paths.allSatisfy({ archives.location(for: $0) == nil }) else {
            flash(Self.readOnlyArchiveMessage)
            return
        }
        let trashRoot = trashPath
        let insideTrash = paths.allSatisfy { PathUtils.isInside($0, root: trashRoot) }
        if insideTrash {
            let subject = paths.count == 1
                ? "“\(self.item(at: paths[0])?.name ?? PathUtils.basename(paths[0]))”"
                : "\(paths.count) items"
            guard SystemActions.confirm(
                title: "Delete \(subject) permanently?",
                message: "You can't undo this action.",
                actionTitle: "Delete Permanently"
            ) else { return }
            let fs = fs
            let parents = Set(paths.map(PathUtils.parent))
            operation = OpProgress(op: .delete, done: 0, total: paths.count, name: "")
            let sink = progressSink()
            Task { [weak self] in
                let result = await self?.background { fs.deletePermanently(paths, progress: sink) }
                guard let self else { return }
                self.operation = nil
                if case .success(let res) = result, !res.failed.isEmpty {
                    self.flash("Couldn't delete: \(res.failed.joined(separator: ", "))")
                } else if case .failure(let err) = result {
                    self.flash(err.message)
                }
                parents.forEach { self.reloadTreeBranch(for: $0) }
                self.selection.subtract(paths)
                self.refreshTrashStatus()
                NotificationCenter.default.post(name: Self.trashDidChangeNotification, object: nil)
                self.refresh()
            }
            return
        }
        let fs = fs
        let parents = Set(paths.map(PathUtils.parent))
        Task { [weak self] in
            guard let result = await self?.background({ fs.trash(paths) }), let self else { return }
            if case .success(let r) = result {
                if !r.moves.isEmpty { self.record(.trash(r.moves)) }
                if !r.failed.isEmpty { self.flash("Couldn't delete: \(r.failed.joined(separator: ", "))") }
                paths.forEach { FileIndexWorker.shared.removeEntry(at: $0) }
                parents.forEach {
                    FileIndexWorker.shared.invalidateFolderStats(for: $0)
                    self.reloadTreeBranch(for: $0)
                }
            }
            self.selection.subtract(paths)
            self.refreshTrashStatus()
            NotificationCenter.default.post(name: Self.trashDidChangeNotification, object: nil)
            self.refresh()
        }
    }

    // MARK: - Archives

    func cancelOperation() {
        activeOperationHandle?.cancel()
        activeOperationHandle = nil
        activeArchiveCancellation?.cancel()
        activeArchiveCancellation = nil
        operation = nil
        refresh()
    }

    // MARK: - Replacing Finder (first-run panel and its settings)

    /// Offered once, in the first window of the first launch.
    private static var setupWasOffered = false

    private func offerSetupOnFirstRun() {
        guard !prefs.value.setupShown, !Self.setupWasOffered else { return }
        Self.setupWasOffered = true
        isSetupPresented = true
    }

    /// "Not now": the panel stays reachable from the app menu and is not shown again by itself.
    func declineSetup() {
        prefs.value.setupShown = true
        isSetupPresented = false
    }

    /// Stores the panel's choices that are not about Finder (those go through `FinderTakeover`).
    func applyServiceSettings(keepRunningInBackground: Bool, indexingEnabled: Bool) {
        prefs.value.setupShown = true
        prefs.value.keepRunningInBackground = keepRunningInBackground
        prefs.value.indexingEnabled = indexingEnabled
        prefs.flush()
        NameIndex.shared.setEnabled(indexingEnabled, root: homeDir)
    }

    // MARK: - In-place (transparent) compression

    /// Stores the selected files compressed on disk; they stay usable by every app.
    func compressSelectionInPlace() {
        guard canModifyContents else { return }
        confirmStorageChange(.compress, items: selectedItems)
    }

    /// Stores the selected files uncompressed again.
    func decompressSelectionInPlace() {
        guard canModifyContents else { return }
        confirmStorageChange(.decompress, items: selectedItems)
    }

    func compressInPlace(paths: [String]) {
        let items = paths.compactMap { item(at: $0) ?? (try? fs.fileItem(at: $0)) }
        confirmStorageChange(.compress, items: items)
    }

    func decompressInPlace(paths: [String]) {
        let items = paths.compactMap { item(at: $0) ?? (try? fs.fileItem(at: $0)) }
        confirmStorageChange(.decompress, items: items)
    }

    private func confirmStorageChange(_ action: TransparentCompression.Action, items: [FileItem]) {
        guard operation == nil, !items.isEmpty else { return }
        let subject = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) items"
        let confirmed: Bool
        switch action {
        case .compress:
            confirmed = SystemActions.confirm(
                title: "Compress \(subject) in place?",
                message: "Files keep their names and open in every app as before; they only take less space on disk. "
                    + "Each file is replaced only after its compressed copy has been read back and matched against "
                    + "the original. Folders are compressed with everything inside them.",
                actionTitle: "Compress")
        case .decompress:
            confirmed = SystemActions.confirm(
                title: "Decompress \(subject)?",
                message: "The files are stored uncompressed again and take their full size on disk.",
                actionTitle: "Decompress")
        }
        if confirmed { runStorageChange(action, paths: items.map(\.path)) }
    }

    private func runStorageChange(_ action: TransparentCompression.Action, paths: [String]) {
        guard operation == nil else { return }
        let cancellation = ArchiveCancellation()
        activeArchiveCancellation = cancellation
        operation = OpProgress(op: action == .compress ? .compress : .decompress, done: 0, total: 1, name: "")
        let sink = progressSink()
        Task { [weak self] in
            let summary = await Task.detached(priority: .userInitiated) {
                TransparentCompression.run(action, roots: paths, cancellation: cancellation, progress: sink)
            }.value
            guard let self else { return }
            if self.activeArchiveCancellation === cancellation { self.activeArchiveCancellation = nil }
            // After a cancel the progress card is already gone (and may belong to a newer operation).
            if !summary.wasCancelled { self.operation = nil }
            self.flash(Self.storageChangeMessage(summary, action: action))
            for path in paths { FileIndexWorker.shared.invalidateFolderStats(for: path) }
            self.refresh()
        }
    }

    private static func storageChangeMessage(_ summary: TransparentCompression.Summary,
                                             action: TransparentCompression.Action) -> String {
        var parts: [String] = []
        if summary.wasCancelled { parts.append("Stopped.") }
        let files = "\(summary.changed) file\(summary.changed == 1 ? "" : "s")"
        switch action {
        case .compress where summary.changed > 0:
            parts.append("Compressed \(files), saved \(Formatting.bytes(summary.bytesSaved)).")
        case .compress:
            parts.append("Compressed \(files).")
        case .decompress:
            parts.append("Decompressed \(files).")
        }
        if summary.skipped > 0 { parts.append("\(summary.skipped) left as is.") }
        if summary.failed > 0 {
            parts.append("\(summary.failed) failed" + (summary.firstFailure.map { " (\($0))" } ?? "") + ".")
        }
        return parts.joined(separator: " ")
    }

    func compressSelection() {
        guard !isHome else { return }
        guard !isInArchive else { flash(Self.readOnlyArchiveMessage); return }
        compress(paths: Array(selection), destination: currentPath)
    }

    func compress(paths: [String], destination: String? = nil) {
        guard !paths.isEmpty else { return }
        let first = paths[0]
        let parent = PathUtils.parent(first)
        guard paths.allSatisfy({ PathUtils.parent($0) == parent }) else {
            flash("Select items from a single folder to compress them.")
            return
        }
        let defaultBase: String
        if paths.count == 1 {
            let base = PathUtils.basename(first)
            defaultBase = (base as NSString).deletingPathExtension
        } else {
            defaultBase = "Archive"
        }
        pendingCompression = PendingCompression(
            sources: paths,
            destination: destination ?? parent,
            baseName: defaultBase.isEmpty ? "Archive" : defaultBase,
            format: .zip,
            level: .medium
        )
    }

    func startCompression(
        sources: [String],
        destination: String,
        name: String,
        format: ArchiveFormat,
        level: CompressionLevel
    ) {
        guard !sources.isEmpty else { return }
        let handle = ProcessHandle()
        activeOperationHandle = handle
        operation = OpProgress(op: .compress, done: 0, total: sources.count, name: "")
        let fs = fs
        let sink = progressSink()
        Task { [weak self] in
            let result = await self?.background({
                try fs.compressArchive(
                    sources,
                    into: destination,
                    archiveName: name,
                    format: format,
                    level: level,
                    handle: handle,
                    progress: sink
                )
            })
            guard let self else { return }
            self.activeOperationHandle = nil
            self.operation = nil
            guard let outcome = result else { return }
            switch outcome {
            case .failure(let error):
                if error.message != "Compression cancelled." {
                    self.flash(error.message)
                }
            case .success(let item):
                self.selection = [item.path]
            }
            self.refresh()
        }
    }

    /// "Extract All": every selected archive goes into its own new folder next to it. Inside an
    /// archive, the selected items (or everything shown) go to a folder the user picks.
    func extractSelection() {
        if let location = archiveLocation {
            let chosen = selection.isEmpty ? (isGallery ? items : visibleItems).map(\.path) : Array(selection)
            guard !chosen.isEmpty else { flash("Nothing to extract"); return }
            let suggested = PathUtils.parent(location.archivePath)
            guard let destination = SystemActions.chooseFolder(startingAt: suggested, prompt: "Extract") else { return }
            extractEntries(chosen, to: destination)
            return
        }
        let chosen = selectedItems.filter { !$0.isDirectory && ArchiveService.isArchiveName($0.name) }.map(\.path)
        guard !chosen.isEmpty else { flash("Select a ZIP, 7Z, RAR, TAR, TAR.GZ or ISO file to extract"); return }
        extractArchives(chosen, into: currentPath)
    }

    private func extractArchives(_ archivePaths: [String], into destination: String) {
        guard let first = archivePaths.first else { return }
        let rest = Array(archivePaths.dropFirst())
        runExtraction(archivePath: first, innerPaths: nil, destination: destination, wrapInFolder: true, password: nil) { [weak self] in
            self?.extractArchives(rest, into: destination)
        }
    }

    /// Extracts items that live inside one archive into a real folder.
    private func extractEntries(_ paths: [String], to destination: String) {
        guard let first = paths.first, let location = archives.location(for: first) else { return }
        let inner = paths.compactMap { archives.location(for: $0) }
            .filter { $0.archivePath == location.archivePath && !$0.isRoot }
            .map(\.innerPath)
        guard !inner.isEmpty else { return }
        runExtraction(archivePath: location.archivePath, innerPaths: inner, destination: destination,
                      wrapInFolder: false, password: nil, finished: nil)
    }

    /// One extraction with progress, cancel, password prompt and undo. `finished` runs when
    /// this archive is done with, whatever the outcome, so a queue can move on.
    private func runExtraction(archivePath: String, innerPaths: [String]?, destination: String, wrapInFolder: Bool,
                               password: String?, finished: (@MainActor () -> Void)?) {
        let cancellation = ArchiveCancellation()
        activeArchiveCancellation = cancellation
        operation = OpProgress(op: .extract, done: 0, total: 1, name: PathUtils.basename(archivePath))
        let archives = archives
        let sink = progressSink()
        Task { [weak self] in
            let result = await Self.archiveWork {
                try archives.extract(archivePath: archivePath, innerPaths: innerPaths, to: destination, wrapInFolder: wrapInFolder,
                                     password: password, cancellation: cancellation, progress: sink)
            }
            guard let self else { return }
            if self.activeArchiveCancellation === cancellation { self.activeArchiveCancellation = nil }
            self.operation = nil
            switch result {
            case .success(let summary):
                if !summary.created.isEmpty { self.record(.copy(created: summary.created)) }
                if let first = summary.created.first, PathUtils.parent(first) == self.currentPath { self.pendingSelectPath = first }
                if summary.skipped > 0 {
                    self.flash("\(summary.skipped) item\(summary.skipped == 1 ? " was" : "s were") skipped for safety (unsafe path or link).")
                }
                FileIndexWorker.shared.invalidateFolderStats(for: destination)
                self.refresh()
                finished?()
            case .failure(let error) where error.code == .passwordRequired || error.code == .wrongPassword:
                self.askPassword(
                    for: archivePath, isRetry: password != nil,
                    onCancel: { finished?() },
                    retry: { [weak self] entered in
                        self?.runExtraction(archivePath: archivePath, innerPaths: innerPaths, destination: destination,
                                            wrapInFolder: wrapInFolder, password: entered, finished: finished)
                    })
            case .failure(let error):
                if error.code != .cancelled { self.flash(error.message) }
                self.refresh()
                finished?()
            }
        }
    }

    // MARK: Archive passwords

    private func askPassword(for archivePath: String, isRetry: Bool, onCancel: (@MainActor () -> Void)?,
                             retry: @escaping @MainActor (String) -> Void) {
        passwordRequest = ArchivePasswordRequest(archiveName: PathUtils.basename(archivePath), isRetry: isRetry,
                                                 onSubmit: retry, onCancel: onCancel)
    }

    /// Called by the password sheet. The password is handed to the engine and kept only in
    /// memory while the archive stays open; it is never written to preferences or logs.
    func submitArchivePassword(_ password: String) {
        guard let request = passwordRequest else { return }
        passwordRequest = nil
        guard !password.isEmpty else { request.onCancel?(); return }
        request.onSubmit(password)
    }

    func cancelArchivePassword() {
        guard let request = passwordRequest else { return }
        passwordRequest = nil
        request.onCancel?()
    }

    // MARK: - Search

    func setSearchQuery(_ query: String) {
        searchQuery = query
        searchTask?.cancel()
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            if isSearchResults { cancelSearch(reload: true) }
            return
        }
        // Search as you type, debounced (Windows Explorer behaviour).
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !Task.isCancelled { self?.runSearch() }
        }
    }

    func runSearch() {
        let query = searchQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !isHome else { return }
        watcher.stop()
        searchTask?.cancel()
        loadTask?.cancel()
        isSearchResults = true
        isLoading = true
        selection = []
        let root = currentPath, settings = settings
        if let location = archiveLocation {
            // The archive's index is already in memory, so searching it never touches the disk.
            let archives = archives
            searchTask = Task { [weak self] in
                let results = await Task.detached(priority: .userInitiated) { archives.search(location, query: query) }.value
                let loaded = Loaded.make(results, settings)
                guard let self, !Task.isCancelled else { return }
                self.apply(loaded)
            }
            return
        }
        let fs = fs
        // The name index holds no hidden items, so it only answers when they are not shown.
        let mayUseIndex = !showHidden
        searchTask = Task { [weak self] in
            var indexed: [FileItem]?
            if mayUseIndex { indexed = await Self.indexedSearch(root: root, query: query, fs: fs) }
            let results: [FileItem]
            if let indexed {
                results = indexed
            } else {
                results = await FileIndexWorker.shared.search(root: root, query: query)
            }
            guard let self, !Task.isCancelled else { return }
            self.apply(Loaded.make(results, settings))

            // The index is refreshed only when someone searches. If it was missing or had aged,
            // the answer above is shown at once and replaced when the rebuild is done.
            guard mayUseIndex, await NameIndex.shared.rebuildIfStale(), !Task.isCancelled else { return }
            guard let refreshed = await Self.indexedSearch(root: root, query: query, fs: fs), !Task.isCancelled else { return }
            self.apply(Loaded.make(refreshed, settings))
        }
    }

    /// `nil` when the index cannot answer for this folder or query.
    private static func indexedSearch(root: String, query: String, fs: FileSystemService) async -> [FileItem]? {
        await Task.detached(priority: .userInitiated) { () -> [FileItem]? in
            guard let paths = NameIndex.shared.search(query, under: root) else { return nil }
            // One stat per hit: items deleted since the index was built drop out here.
            return concurrentMap(paths.count) { try? fs.fileItem(at: paths[$0]) }.compactMap { $0 }
        }.value
    }

    func cancelSearch(reload: Bool) {
        searchTask?.cancel()
        let was = isSearchResults || !searchQuery.isEmpty
        searchQuery = ""
        isSearchResults = false
        if reload && was {
            load(currentPath)
            if currentPath != PathUtils.home && !isInArchive {
                watcher.watch(path: currentPath)
            }
        }
    }

    // MARK: - View settings

    func setViewMode(_ mode: ViewMode) {
        if isHome {
            // On Home the choice becomes the default for every folder, and a gallery hides
            // everything that isn't media.
            guard mode != .gallery else {
                flash("Open a folder first, then choose Gallery.")
                return
            }
            prefs.value.viewMode = mode
        } else {
            folderViews.update(path: currentPath, fallback: defaultFolderView) {
                $0.viewMode = mode
            }
        }
        scheduleSessionSave()
    }

    func setGroupBy(_ key: GroupKey) {
        if isHome {
            prefs.value.groupBy = key
        } else {
            folderViews.update(path: currentPath, fallback: defaultFolderView) {
                $0.groupBy = key
            }
        }
        scheduleSessionSave()
    }

    func toggleShowHidden() { prefs.value.showHidden.toggle() }

    func togglePreview() {
        prefs.value.previewOpen.toggle()
        scheduleSessionSave()
    }

    func toggleNavigationPane() {
        prefs.value.navigationPaneOpen.toggle()
        scheduleSessionSave()
    }

    func setSortDirection(_ direction: SortDirection) {
        if isHome {
            prefs.value.sortDirection = direction
        } else {
            folderViews.update(path: currentPath, fallback: defaultFolderView) {
                $0.sortDirection = direction
            }
        }
        scheduleSessionSave()
    }

    /// Same key flips direction; a new key starts with the useful default
    /// (newest / largest first for date and size).
    func setSort(_ key: SortKey) {
        if isHome {
            if prefs.value.sortKey == key { prefs.value.sortDirection = prefs.value.sortDirection.toggled }
            else {
                prefs.value.sortKey = key
                prefs.value.sortDirection = (key == .modified || key == .size) ? .descending : .ascending
            }
        } else {
            folderViews.update(path: currentPath, fallback: defaultFolderView) { view in
                if view.sortKey == key {
                    view.sortDirection = view.sortDirection.toggled
                } else {
                    view.sortKey = key
                    view.sortDirection = (key == .modified || key == .size) ? .descending : .ascending
                }
            }
        }
        scheduleSessionSave()
    }

    func setColumnWidth(_ column: String, _ width: Double) {
        prefs.value.columnWidths[column] = max(60, width.rounded())
    }

    func setPreviewWidth(_ width: Double) {
        prefs.value.previewWidth = Prefs.clampedPreviewWidth(width)
    }

    func setSidebarWidth(_ width: Double) {
        prefs.value.sidebarWidth = Prefs.clampedSidebarWidth(width)
    }

    // MARK: - Sidebar: pins, categories, recents

    func isPinned(_ path: String) -> Bool { pinnedLinks.contains { $0.path == path } }

    func pin(_ path: String, name: String? = nil) {
        guard !PathUtils.isTrash(path, homeDir: homeDir), !isPinned(path) else { return }
        prefs.value.pinnedLinks.append(QuickLink(name: name ?? PathUtils.basename(path), path: path, icon: .documents))
        if PathUtils.standardized(path) == PathUtils.standardized(currentPath) { recompute(settings) }
    }

    func unpin(_ path: String) {
        prefs.value.pinnedLinks.removeAll { $0.path == path }
        if PathUtils.standardized(path) == PathUtils.standardized(currentPath) { recompute(settings) }
    }

    @discardableResult
    func addCategory(name: String? = nil, paths: [String] = []) -> String {
        let id = "cat-\(UUID().uuidString.prefix(8))"
        let trimmed = name?.trimmingCharacters(in: .whitespaces) ?? ""
        prefs.value.categories.append(SidebarCategory(id: id, name: trimmed.isEmpty ? "New category" : trimmed,
                                                      paths: paths, collapsed: false))
        renamingCategoryID = id          // new categories open in rename mode, like a new folder
        return id
    }

    func renameCategory(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, let i = prefs.value.categories.firstIndex(where: { $0.id == id }) {
            prefs.value.categories[i].name = trimmed
        }
        renamingCategoryID = nil
    }

    func deleteCategory(_ id: String) {
        prefs.value.categories.removeAll { $0.id == id }
        if renamingCategoryID == id { renamingCategoryID = nil }
    }

    func toggleCategory(_ id: String) {
        if let i = prefs.value.categories.firstIndex(where: { $0.id == id }) { prefs.value.categories[i].collapsed.toggle() }
    }

    func addToCategory(_ id: String, paths: [String]) {
        guard let i = prefs.value.categories.firstIndex(where: { $0.id == id }) else { return }
        let existing = Set(prefs.value.categories[i].paths)
        prefs.value.categories[i].paths += paths.filter { !existing.contains($0) }
    }

    func removeFromCategory(_ id: String, path: String) {
        if let i = prefs.value.categories.firstIndex(where: { $0.id == id }) {
            prefs.value.categories[i].paths.removeAll { $0 == path }
        }
    }

    func recordRecent(_ path: String) {
        guard path != PathUtils.home else { return }
        // Items inside an archive aren't files on disk, so they can't be reopened from Recent.
        if let location = archives.location(for: path), !location.isRoot { return }
        prefs.value.recents = Array(([path] + prefs.value.recents.filter { $0 != path }).prefix(Prefs.maxRecents))
    }

    func removeRecent(_ path: String) { prefs.value.recents.removeAll { $0 == path } }
    func clearRecents() { prefs.value.recents = [] }

    /// Resolves stored paths to live items, dropping ones that no longer exist.
    func resolve(_ paths: [String]) async -> [FileItem] {
        let fs = fs
        return await Task.detached(priority: .utility) { paths.compactMap { try? fs.fileItem(at: $0) } }.value
    }

    // MARK: - Folder tree helpers

    func isTreeExpanded(_ path: String) -> Bool {
        treeExpandedPaths.contains(path)
    }

    func toggleTreeExpanded(_ path: String) {
        if treeExpandedPaths.contains(path) {
            treeExpandedPaths.remove(path)
        } else {
            expandTreeNode(path)
        }
        scheduleSessionSave()
    }

    func expandTreeNode(_ path: String) {
        treeExpandedPaths.insert(path)
        loadTreeChildren(for: path)
        scheduleSessionSave()
    }

    func loadTreeChildren(for path: String, forceReload: Bool = false) {
        guard forceReload || treeChildren[path] == nil else { return }
        guard !treeLoadingPaths.contains(path) else { return }
        treeLoadingPaths.insert(path)
        Task { [weak self] in
            guard let self else { return }
            let children = await self.childFolders(of: path)
            self.treeLoadingPaths.remove(path)
            self.treeChildren[path] = children
        }
    }

    func reloadTreeBranch(for path: String) {
        guard treeChildren[path] != nil || treeExpandedPaths.contains(path) else { return }
        loadTreeChildren(for: path, forceReload: true)
    }

    func syncTreeToOpenedFolder(_ path: String) {
        guard path != PathUtils.home, path.hasPrefix("/") else { return }
        let ancestors = PathUtils.ancestors(of: path)
        guard !ancestors.isEmpty else { return }

        let missing = ancestors.filter { treeChildren[$0] == nil }
        let needsExpand = ancestors.contains { !treeExpandedPaths.contains($0) }
        guard needsExpand || !missing.isEmpty else { return }

        if missing.isEmpty {
            treeExpandedPaths.formUnion(ancestors)
            return
        }

        let fs = fs
        let showHidden = showHidden
        Task { [weak self] in
            var loaded: [String: [FileItem]] = [:]
            await withTaskGroup(of: (String, [FileItem]).self) { group in
                for ancestor in missing {
                    group.addTask {
                        let children = Self.readChildFolders(of: ancestor, fs: fs, showHidden: showHidden)
                        return (ancestor, children)
                    }
                }
                for await (ancestor, children) in group {
                    loaded[ancestor] = children
                }
            }
            guard let self else { return }
            self.treeExpandedPaths.formUnion(ancestors)
            for (ancestor, children) in loaded {
                self.treeChildren[ancestor] = children
            }
        }
    }

    private nonisolated static func readChildFolders(of path: String, fs: FileSystemService, showHidden: Bool) -> [FileItem] {
        ((try? fs.readDirectory(path)) ?? [])
            .filter { $0.opensAsFolder && (showHidden || !$0.isHidden) }
            .sorted { ItemOrdering.compareNames($0, $1) < 0 }
    }

    /// Child folders for the navigation tree (respects showHidden, no app bundles).
    func childFolders(of path: String) async -> [FileItem] {
        if let cloudLoc = PathUtils.cloudLocation(for: path) {
            let items = (try? await CloudMountService.shared.list(location: cloudLoc, showHidden: showHidden)) ?? []
            return items
                .filter { $0.opensAsFolder }
                .sorted { ItemOrdering.compareNames($0, $1) < 0 }
        }
        let fs = fs
        let showHidden = showHidden
        return await Task.detached(priority: .utility) {
            Self.readChildFolders(of: path, fs: fs, showHidden: showHidden)
        }.value
    }

    // MARK: - Cloud

    private func loadCloud(_ location: CloudLocation, forceRefresh: Bool) {
        isLoading = true
        loadError = nil
        let settings = settings
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let items = try await CloudMountService.shared.list(
                    location: location,
                    showHidden: settings.showHidden,
                    forceRefresh: forceRefresh
                )
                guard !Task.isCancelled else { return }
                let loaded = Loaded.make(items, settings)
                self.apply(loaded)
                self.refreshCloudMounts()
            } catch {
                guard !Task.isCancelled else { return }
                self.fail(FileOpError(wrapping: error))
            }
        }
    }

    private func openCloudEntry(_ location: CloudLocation) {
        operation = OpProgress(op: .download, done: 0, total: 1, name: PathUtils.basename(location.fullPath))
        let sink = progressSink()
        Task { [weak self] in
            guard let self else { return }
            do {
                let localURL = try await CloudMountService.shared.downloadToCache(location: location, progress: sink)
                self.operation = nil
                if let error = SystemActions.open(localURL.path) { self.flash(error) }
            } catch {
                self.operation = nil
                self.flash(error.localizedDescription)
            }
        }
    }

    private func performCloudTransfer(_ sources: [String], to destination: String) {
        let sink = progressSink()
        if let destCloud = PathUtils.cloudLocation(for: destination) {
            let localSources = sources.filter { !PathUtils.isCloud($0) }
            guard !localSources.isEmpty else {
                flash("Copying directly between cloud drives is not supported yet.")
                return
            }
            operation = OpProgress(op: .copy, done: 0, total: localSources.count, name: "")
            Task { [weak self] in
                guard let self else { return }
                do {
                    let count = try await CloudMountService.shared.uploadFromLocal(localPaths: localSources, destination: destCloud, progress: sink)
                    self.operation = nil
                    self.flash("Uploaded \(count) item\(count == 1 ? "" : "s")")
                    if self.currentPath == destination { self.refresh() }
                } catch {
                    self.operation = nil
                    self.flash(error.localizedDescription)
                }
            }
        } else {
            let cloudSources = sources.compactMap(PathUtils.cloudLocation(for:))
            guard !cloudSources.isEmpty else { return }
            operation = OpProgress(op: .download, done: 0, total: cloudSources.count, name: "")
            Task { [weak self] in
                guard let self else { return }
                do {
                    let count = try await CloudMountService.shared.downloadToLocal(locations: cloudSources, destinationDir: destination, progress: sink)
                    self.operation = nil
                    self.flash("Downloaded \(count) item\(count == 1 ? "" : "s")")
                    if self.currentPath == destination { self.refresh() }
                } catch {
                    self.operation = nil
                    self.flash(error.localizedDescription)
                }
            }
        }
    }

    func refreshCloudMounts() {
        Task { [weak self] in
            let mounts = await CloudMountService.shared.allMounts()
            guard let self else { return }
            self.cloudMounts = mounts
        }
    }

    func connectCloudDrive(provider: CloudProvider, clientID: String, clientSecret: String?, customName: String?) async throws -> CloudMount {
        let mount = try await CloudMountService.shared.connect(
            provider: provider,
            clientID: clientID,
            clientSecret: clientSecret,
            customName: customName
        )
        refreshCloudMounts()
        return mount
    }

    func openCloudDrive(_ mount: CloudMount) {
        Task { [weak self] in
            if !mount.isMounted {
                await CloudMountService.shared.setMounted(mount.id, mounted: true)
            }
            guard let self else { return }
            self.refreshCloudMounts()
            self.navigate(to: mount.rootPath)
        }
    }

    func toggleCloudMount(_ mount: CloudMount) {
        let nextMounted = !mount.isMounted
        Task { [weak self] in
            await CloudMountService.shared.setMounted(mount.id, mounted: nextMounted)
            guard let self else { return }
            self.refreshCloudMounts()
            if !nextMounted, PathUtils.isInside(self.currentPath, root: mount.rootPath) {
                self.goHome()
            }
            self.flash(nextMounted ? "Mounted \(mount.displayName)" : "Unmounted \(mount.displayName)")
        }
    }

    func removeCloudMount(_ mount: CloudMount) {
        Task { [weak self] in
            await CloudMountService.shared.removeMount(mount.id)
            guard let self else { return }
            self.refreshCloudMounts()
            if PathUtils.isInside(self.currentPath, root: mount.rootPath) {
                self.goHome()
            }
            self.flash("Disconnected \(mount.displayName)")
        }
    }

    func cloudInfo(for path: String) -> CloudInfo? {
        if let loc = PathUtils.cloudLocation(for: path),
           let mount = cloudMounts.first(where: { $0.id == loc.mountID }) {
            return CloudInfo(
                provider: mount.provider,
                label: mount.displayName,
                root: mount.rootPath,
                relativePath: loc.relativePath,
                dataless: false
            )
        }
        return cloud.info(for: path, roots: cloudRoots)
    }

    func openCloudOnWeb(_ path: String) {
        if let loc = PathUtils.cloudLocation(for: path) {
            Task { [weak self] in
                if let url = await CloudMountService.shared.webURL(for: loc) {
                    SystemActions.openWeb(url)
                } else {
                    self?.flash("Web link is not available for this cloud item.")
                }
            }
            return
        }
        let isDir = fs.isDirectory(path)
        if let url = cloud.webURL(for: path, roots: cloudRoots, isDirectory: isDir) { SystemActions.openWeb(url) }
        else { flash("Not inside a Dropbox or OneDrive folder") }
    }

    func makeAvailableOffline(_ paths: [String]) {
        operation = OpProgress(op: .download, done: 0, total: 1, name: "")
        let cloud = cloud, sink = progressSink()
        Task { [weak self] in
            guard let result = await self?.background({ try cloud.makeAvailableOffline(paths, progress: sink) }), let self else { return }
            self.operation = nil
            switch result {
            case .failure(let error): self.flash(error.message)
            case .success(let n): self.flash("\(n) file\(n == 1 ? "" : "s") available offline")
            }
            self.refresh()
        }
    }

    // MARK: - Donation & Supporter Licensing

    var donationDeviceId: String {
        if prefs.value.donateFallbackId.isEmpty {
            prefs.value.donateFallbackId = UUID().uuidString
        }
        return DonationService.resolveDeviceId(fallbackId: prefs.value.donateFallbackId)
    }

    var storedDonationLicense: StoredDonationLicense? {
        prefs.value.donationLicense
    }

    var isDonationSupporter: Bool {
        DonationCrypto.verifyStoredLicense(
            prefs.value.donationLicense,
            deviceId: donationDeviceId,
            pinnedPublicKeyBase64: donationService.pinnedPublicKeyBase64
        )
    }

    var donationCheckoutURL: URL? {
        donationService.donatePageURL
    }

    func openDonateCheckout() {
        guard let url = donationService.donatePageURL else { return }
        SystemActions.openWeb(url)
    }

    func activateDonationKey(_ rawKey: String) async throws -> DonationActivationResult {
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.2.1"
        let result = try await donationService.activate(key: rawKey, deviceId: donationDeviceId, appVersion: appVersion)
        if result.valid, let license = result.license {
            prefs.value.donationLicense = license
            prefs.flush()
            flash("Thank you for supporting File Explorer!")
        }
        return result
    }

    func deactivateDonationKey() async throws -> String {
        guard let key = prefs.value.donationLicense?.key else {
            prefs.value.donationLicense = nil
            prefs.flush()
            return "No active key on this Mac."
        }
        let message = try await donationService.deactivate(key: key, deviceId: donationDeviceId)
        prefs.value.donationLicense = nil
        prefs.flush()
        flash(message)
        return message
    }

    func createQrisDonation(amountIdr: Int, email: String, pin: String) async throws -> QrisDonationSession {
        try await donationService.createQrisDonation(amountIdr: amountIdr, email: email, pin: pin)
    }

    func checkQrisDonationStatus(sessionId: String) async throws -> QrisStatusResult {
        try await donationService.checkQrisStatus(sessionId: sessionId)
    }

    func completeDemoQrisDonation(sessionId: String) async throws -> QrisStatusResult {
        try await donationService.completeDemoQris(sessionId: sessionId)
    }

    func recallDonationKeys(email: String, pin: String) async throws -> [RecalledDonationKey] {
        try await donationService.recallKeys(email: email, pin: pin, deviceId: donationDeviceId)
    }

    private func recheckDonationLicenseIfDue() {
        guard isDonationSupporter,
              let license = prefs.value.donationLicense,
              Int(Date().timeIntervalSince1970) >= license.entitlement.recheckAt else { return }
        let service = donationService
        let deviceId = donationDeviceId
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.2.1"
        Task { [weak self] in
            guard let result = try? await service.activate(key: license.key, deviceId: deviceId, appVersion: appVersion),
                  let self else { return }
            if result.valid, let refreshed = result.license {
                self.prefs.value.donationLicense = refreshed
                self.prefs.flush()
            } else if !result.valid {
                self.prefs.value.donationLicense = nil
                self.prefs.flush()
            }
        }
    }

    // MARK: - Misc UI

    func showProperties(_ path: String? = nil) {
        propertiesTarget = PropertiesTarget(id: path ?? selection.first ?? (isHome ? homeDir : currentPath))
    }

    func showHexViewer(_ path: String? = nil) {
        guard let target = path ?? selection.first else { return }
        hexViewerTarget = HexViewerTarget(id: target)
    }

    func requestFocus(_ target: FocusTarget) {
        closeViewer()                              // it covers the search and address fields
        focusSerial += 1
        focusRequest = FocusRequest(target: target, serial: focusSerial)
    }

    func flash(_ message: String) {
        statusMessage = message
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { self?.statusMessage = nil }
        }
    }

    /// Reading the properties pane/dialog needs the filesystem; exposed so views don't build services.
    func loadProperties(_ path: String) async -> PropertyInfo? {
        if let location = archives.location(for: path), !location.isRoot {
            let archives = archives
            return await Task.detached(priority: .userInitiated) { () -> PropertyInfo? in
                guard let item = archives.item(at: location) else { return nil }
                return PropertyInfo(
                    name: item.name, path: item.path, parent: PathUtils.parent(item.path),
                    isDirectory: item.isDirectory, isSymbolicLink: false, symlinkTarget: nil,
                    size: item.size, created: item.created, modified: item.modified, accessed: 0,
                    mode: item.isDirectory ? "dr-xr-xr-x" : "-r--r--r--",
                    kind: item.kind, typeLabel: FileKinds.label(for: item))
            }.value
        }
        let fs = fs
        if case .success(let info) = await background({ try fs.properties(path) }) { return info }
        return nil
    }

    func loadFolderSize(_ path: String) async -> FolderSize? {
        if let location = archives.location(for: path), !location.isRoot {
            let archives = archives
            return await Task.detached(priority: .utility) { archives.totals(location) }.value
        }
        let fs = fs
        return await Task.detached(priority: .utility) { fs.folderSize(path) }.value
    }

    func loadTextPreview(_ path: String) async -> String? {
        if let location = archives.location(for: path), !location.isRoot {
            // Streamed straight out of the archive into memory; encrypted or costly entries show no preview.
            let archives = archives
            let limit = Self.archivePreviewBytes
            let result = await Self.archiveWork { () -> String? in
                guard archives.canPreviewCheaply(location) else { return nil }
                let bytes = try archives.readPrefix(location, maxBytes: limit, password: nil)
                return bytes.contains(0) ? nil : String(decoding: bytes, as: UTF8.self)
            }
            if case .success(let text) = result { return text }
            return nil
        }
        let fs = fs
        if case .success(let text) = await background({ try fs.readTextPreview(path) }) { return text }
        return nil
    }
}

/// Windows that exist, so the OS can hand a folder ("Open With", default handler) to the
/// one the user is looking at. Weak references: closing a window frees its model.
@MainActor
final class WindowRegistry {
    static let shared = WindowRegistry()

    private struct Box { weak var model: ExplorerModel? }
    private var boxes: [Box] = []
    private weak var active: ExplorerModel?
    private var pending: [OpenTarget] = []
    private var pendingDetachedTabs: [DetachedTabRequest] = []
    private var isSetupPending = false
    private var isOpenWithKeeperPending = false

    /// A folder to show, and optionally the item in it to select.
    struct OpenTarget {
        let folder: String
        let selecting: String?
    }

    /// A tab detached from an existing window to open in a new window.
    struct DetachedTabRequest {
        let tab: Tab
        let targetFrame: NSRect?
    }

    /// Opens a new window; set by the first window that appears. Needed when the app stays
    /// running with no windows and another app asks it to show a folder.
    var openWindow: (() -> Void)?
    private(set) var windowRegistrationCount = 0

    func register(_ model: ExplorerModel) {
        boxes.removeAll { $0.model == nil }
        boxes.append(Box(model: model))
        windowRegistrationCount += 1
        active = model
    }

    func markActive(_ model: ExplorerModel) { active = model }

    func saveAllSessions() {
        boxes.compactMap(\.model).forEach { $0.saveSession() }
    }

    func takePending() -> [OpenTarget] {
        defer { pending = [] }
        return pending
    }

    func openDetachedTab(_ tab: Tab, targetFrame: NSRect? = nil) {
        pendingDetachedTabs.append(DetachedTabRequest(tab: tab, targetFrame: targetFrame))
        openWindow?()
    }

    func takePendingDetachedTab() -> DetachedTabRequest? {
        guard !pendingDetachedTabs.isEmpty else { return nil }
        return pendingDetachedTabs.removeFirst()
    }

    /// Folders on show in the windows' active tabs, the active window first. Archives and
    /// the Home page are not folders on disk and are left out.
    var openFolders: [String] {
        var seen = Set<String>()
        return ([active] + boxes.map(\.model)).compactMap { $0 }
            .filter { $0.archiveLocation == nil && $0.currentPath != PathUtils.home }
            .map(\.currentPath)
            .filter { seen.insert($0).inserted }
    }

    /// Shows the Replace Finder panel in the active window, opening a window when there is none.
    func showSetup() {
        presentInActiveWindow(setPending: { isSetupPending = true }) { $0.isSetupPresented = true }
    }

    /// Shows the OpenWith Keeper rules panel in the active window, opening a window when there is none.
    func showOpenWithKeeper() {
        presentInActiveWindow(setPending: { isOpenWithKeeperPending = true }) { $0.isOpenWithKeeperPresented = true }
    }

    func takePendingSetup() -> Bool {
        defer { isSetupPending = false }
        return isSetupPending
    }

    func takePendingOpenWithKeeper() -> Bool {
        defer { isOpenWithKeeperPending = false }
        return isOpenWithKeeperPending
    }

    private func presentInActiveWindow(setPending: () -> Void, present: (ExplorerModel) -> Void) {
        guard let target = active ?? boxes.compactMap(\.model).last else {
            setPending()
            openWindow?()
            return
        }
        present(target)
        target.window?.makeKeyAndOrderFront(nil)
    }

    /// Triggers Empty Trash in the active window (or opens one if none is open).
    func emptyTrash() {
        if let target = active ?? boxes.compactMap(\.model).last {
            target.window?.makeKeyAndOrderFront(nil)
            target.emptyTrash()
            return
        }
        Task {
            let fs = FileSystemService()
            let count = await Task.detached(priority: .utility) { fs.trashItemCount() }.value
            guard count > 0 else { return }
            guard SystemActions.confirm(
                title: "Empty the Trash?",
                message: "Are you sure you want to permanently erase the items in the Trash? You can't undo this action.",
                actionTitle: "Empty Trash"
            ) else { return }
            _ = await Task.detached(priority: .userInitiated) { fs.emptyTrash() }.value
            NotificationCenter.default.post(name: ExplorerModel.trashDidChangeNotification, object: nil)
        }
    }

    /// Opens each path in a new tab (a file opens its folder). Before any window exists,
    /// the first window picks them up in `start()`.
    func open(_ paths: [String]) {
        let targets = paths.map { path -> OpenTarget in
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            let isFile = exists && !isDir.boolValue
            // Archives open like folders; any other file opens the folder that holds it, with
            // the file selected (this is how "Show in Finder" from another app arrives).
            if isFile && !ArchiveService.isArchiveName(PathUtils.basename(path)) {
                return OpenTarget(folder: PathUtils.parent(path), selecting: path)
            }
            return OpenTarget(folder: path, selecting: nil)
        }
        guard let target = active ?? boxes.compactMap(\.model).last else {
            pending += targets
            openWindow?()
            return
        }
        targets.forEach { target.newTab(path: $0.folder, select: $0.selecting) }
        target.window?.makeKeyAndOrderFront(nil)
    }
}
