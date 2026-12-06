import AppKit

/// The one switch between "File Explorer answers" and "Finder answers".
///
/// The options chosen in the Replace Finder panel say what File Explorer takes over. This
/// type puts them into effect, suspends all of them when the user switches back to Finder,
/// and restores exactly the same set when they switch to File Explorer again.
///
/// Scope: the logged-in user only. Every setting is a per-user preference, every observer
/// lives in this app's process, and all of it stops while another user's session is on
/// screen (fast user switching). No helper, no administrator rights, no system file.
@MainActor
final class FinderTakeover: ObservableObject {
    static let shared = FinderTakeover()

    /// True while File Explorer answers; false while the user is switched back to Finder.
    @Published private(set) var isActive = true

    private let preferences = AppPreferences.shared
    private let dialogCompanion = FileDialogCompanion()
    private let finderRedirect = FinderWindowRedirect()
    private let statusItem = TakeoverStatusItem()
    private var sessionIsOnScreen = true
    private var sessionTokens: [NSObjectProtocol] = []
    private var isStarted = false

    /// The switch position is known from the first moment: a request from another app can
    /// arrive during launch, before `start()` has run.
    private init() {
        isActive = !preferences.value.takeoverPaused
    }

    var options: TakeoverOptions { preferences.value.takeoverOptions }
    /// Something is taken over, so there is something to switch.
    var isConfigured: Bool { !options.isEmpty }

    // MARK: - Lifecycle

    /// Once, at launch.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        adoptEarlierSetup()
        finderRedirect.onRedirect = { [weak self] paths in self?.openInFileExplorer(paths) }
        observeSessionChanges()
        if isActive && options.quitsFinderWhileRunning { FinderReplacement.quitFinder() }
        applyRuntimeState()
    }

    /// Versions before the switch existed stored "use File Explorer instead of Finder" only
    /// in the system setting. Keep honouring it.
    private func adoptEarlierSetup() {
        guard !preferences.value.takeoverPaused, FinderReplacement.isDefaultFileViewer else { return }
        preferences.value.routesFileViewerRequests = true
    }

    private func observeSessionChanges() {
        let center = NSWorkspace.shared.notificationCenter
        let changes: [(Notification.Name, Bool)] = [
            (NSWorkspace.sessionDidResignActiveNotification, false),
            (NSWorkspace.sessionDidBecomeActiveNotification, true)
        ]
        sessionTokens = changes.map { name, isOnScreen in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.sessionChanged(isOnScreen: isOnScreen) }
            }
        }
    }

    private func sessionChanged(isOnScreen: Bool) {
        sessionIsOnScreen = isOnScreen
        applyRuntimeState()
    }

    /// Starts or stops the live parts to match the switch, the options and the session.
    private func applyRuntimeState() {
        let isWorking = isActive && sessionIsOnScreen
        dialogCompanion.setEnabled(isWorking && options.showsDialogCompanion)
        finderRedirect.setEnabled(isWorking && options.redirectsFinderWindows)
        statusItem.update(isVisible: isConfigured, takeoverIsActive: isActive)
    }

    // MARK: - The switch

    /// Switches every chosen option on or off together. Returns what macOS refused, if anything.
    @discardableResult
    func setActive(_ active: Bool) async -> [String] {
        var problems: [String] = []
        preferences.value.takeoverPaused = !active
        preferences.flush()
        isActive = active

        if options.routesFileViewerRequests, FinderReplacement.isAvailable,
           FinderReplacement.isDefaultFileViewer != active,
           let problem = await FinderReplacement.setDefaultFileViewer(active) {
            problems.append(problem)
        }
        if options.quitsFinderWhileRunning {
            if active { FinderReplacement.quitFinder() } else { FinderReplacement.relaunchFinder() }
        }
        applyRuntimeState()
        return problems
    }

    /// For the menu bar and the app menu: flips the switch and reports problems in an alert.
    func toggle() {
        Task {
            let problems = await setActive(!isActive)
            guard !problems.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = isActive ? "Switched to File Explorer, with a problem" : "Switched to Finder, with a problem"
            alert.informativeText = problems.joined(separator: "\n\n")
            alert.runModal()
        }
    }

    /// Stores new choices from the Replace Finder panel and switches to File Explorer with
    /// them. An option that was on and is now off is undone, also while switched to Finder.
    func apply(_ newOptions: TakeoverOptions) async -> [String] {
        let previous = options
        var problems: [String] = []
        if previous.routesFileViewerRequests, !newOptions.routesFileViewerRequests, FinderReplacement.isAvailable,
           let problem = await FinderReplacement.setDefaultFileViewer(false) {
            problems.append(problem)
        }
        if previous.quitsFinderWhileRunning, !newOptions.quitsFinderWhileRunning { FinderReplacement.relaunchFinder() }
        preferences.value.takeoverOptions = newOptions
        problems += await setActive(true)
        return problems
    }

    // MARK: - Requests from other apps

    /// Every folder or file another app asks this app to show arrives here.
    ///
    /// While switched to Finder the request is handed on to Finder, so "Show in Finder" in
    /// apps that still remember File Explorer as the file viewer lands in Finder at once.
    /// `isExplicitUserChoice` marks requests the user made for this app in particular (a
    /// folder dropped on its Dock icon, "Open With" in Finder); those are always shown here.
    func show(_ requestedPaths: [String], isExplicitUserChoice: Bool) {
        var paths: [String] = []
        for path in requestedPaths where Self.isShowable(path) {
            if RevealBounceGuard.consume(path) {
                // Our own request to Finder came straight back: open the folder there instead.
                finderRedirect.ignoreNewWindowsBriefly()
                FinderReplacement.openInFinder(URL(fileURLWithPath: PathUtils.parent(path), isDirectory: true))
            } else {
                paths.append(path)
            }
        }
        guard !paths.isEmpty else { return }
        if isActive || isExplicitUserChoice {
            openInFileExplorer(paths)
        } else {
            FinderReplacement.showInFinder(paths)
        }
    }

    /// Paths named by other apps are untrusted input. They are only ever displayed, and only
    /// when they are absolute and exist.
    static func isShowable(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\0") && FileManager.default.fileExists(atPath: path)
    }

    func openInFileExplorer(_ paths: [String]) {
        WindowRegistry.shared.open(paths)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Finder itself, on the user's request from inside File Explorer. The redirect leaves
    /// the window this opens alone. With `selectingFolders`, a folder is selected in its
    /// parent like a file instead of being opened.
    func showInFinder(_ paths: [String], selectingFolders: Bool = false) {
        finderRedirect.ignoreNewWindowsBriefly()
        if selectingFolders {
            FinderReplacement.revealInFinder(paths)
        } else {
            FinderReplacement.showInFinder(paths)
        }
    }

    func showMiniBrowser() { dialogCompanion.showStandalone() }
}
