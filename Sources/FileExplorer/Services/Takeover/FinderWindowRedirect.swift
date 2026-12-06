import AppKit
import ApplicationServices

/// The few things this app asks Finder over Apple events. macOS asks the user once whether
/// File Explorer may control Finder (Privacy & Security › Automation).
///
/// Security: both scripts are fixed text. The only value ever inserted is a window number
/// that Finder itself reported, as an integer. Nothing here launches Finder.
@MainActor
enum FinderScripting {
    struct Window: Equatable {
        let id: Int
        let folder: String
    }

    /// Finder's ordinary folder windows, front to back, and the single item selected in the
    /// front one. Windows that show no folder (Recents, AirDrop, searches) are not listed.
    struct WindowReport: Equatable {
        let frontSelection: String?
        let windows: [Window]
    }

    enum Permission {
        case granted, denied, notAskedYet, finderNotRunning
    }

    static let finderIdentifier = "com.apple.finder"
    private static let anyEvent: OSType = 0x2A2A_2A2A          // '****'
    private static let processNotFoundStatus: OSStatus = -600
    private static let wouldRequireConsentStatus: OSStatus = -1744

    /// First line: the selected item or nothing. Then one line per window: id, tab, folder.
    private static let reportScript = NSAppleScript(source: """
        with timeout of 3 seconds
            tell application id "com.apple.finder"
                set report to {""}
                try
                    set chosen to selection
                    if (count of chosen) is 1 then set item 1 of report to POSIX path of ((item 1 of chosen) as alias)
                end try
                repeat with aWindow in (get Finder windows)
                    try
                        set end of report to ((id of aWindow) as text) & tab & (POSIX path of ((target of aWindow) as alias))
                    end try
                end repeat
                return report
            end tell
        end timeout
        """)

    static var isFinderRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: finderIdentifier).isEmpty
    }

    static var finderProcessIdentifier: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: finderIdentifier).first?.processIdentifier
    }

    /// Whether this app may control Finder. With `askingUser`, macOS shows its consent
    /// prompt the first time; that prompt can stay up for a while, so the question is asked
    /// off the main thread. Finder has to be running for macOS to answer at all.
    static func permission(askingUser: Bool) async -> Permission {
        guard isFinderRunning else { return .finderNotRunning }
        // Copies for the background task; the constants themselves live on the main actor.
        let wildcard = Self.anyEvent
        let notFound = Self.processNotFoundStatus
        let needsConsent = Self.wouldRequireConsentStatus
        let identifier = Self.finderIdentifier
        return await Task.detached(priority: .userInitiated) {
            let target = NSAppleEventDescriptor(bundleIdentifier: identifier)
            let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, wildcard, wildcard, askingUser)
            switch status {
            case 0: return Permission.granted
            case notFound: return Permission.finderNotRunning
            case needsConsent: return Permission.notAskedYet
            default: return Permission.denied
            }
        }.value
    }

    /// Nil when Finder is not running, did not answer in time, or the user has not allowed it.
    /// Call only once `permission` reported `.granted`: the first Apple event to Finder would
    /// otherwise put up the consent prompt while the main thread waits for it.
    static func windowReport() -> WindowReport? {
        guard isFinderRunning, let script = reportScript else { return nil }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        guard errorInfo == nil, result.numberOfItems > 0 else { return nil }
        let lines = (1...result.numberOfItems).map { result.atIndex($0)?.stringValue ?? "" }
        return parseReport(lines)
    }

    /// Pure, so the format is covered by unit tests.
    static func parseReport(_ lines: [String]) -> WindowReport {
        let selection = lines.first.flatMap { $0.isEmpty ? nil : PathUtils.standardized($0) }
        let windows = lines.dropFirst().compactMap { line -> Window? in
            let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2, let id = Int(fields[0]), fields[1].hasPrefix("/") else { return nil }
            return Window(id: id, folder: PathUtils.standardized(String(fields[1])))
        }
        return WindowReport(frontSelection: selection, windows: windows)
    }

    static func closeWindows(withIDs ids: [Int]) {
        guard isFinderRunning, !ids.isEmpty else { return }
        let commands = ids.map { "close (every Finder window whose id is \($0))" }.joined(separator: "\n")
        let source = "with timeout of 3 seconds\ntell application id \"\(finderIdentifier)\"\n\(commands)\nend tell\nend timeout"
        var errorInfo: NSDictionary?
        _ = NSAppleScript(source: source)?.executeAndReturnError(&errorInfo)
    }
}

/// Moves folder windows that Finder opens by itself into File Explorer: a "Show in Finder"
/// from an app that talks to Finder directly, a folder opened from the Dock or the desktop,
/// the Finder icon in the Dock. Finder windows that were already open are left alone, and so
/// are the ones File Explorer asked for itself.
@MainActor
final class FinderWindowRedirect {
    /// Called with the folders (or the selected item) to show instead.
    var onRedirect: (([String]) -> Void)?

    /// Finder opens the window first and selects the item a moment later.
    private static let checkDelays: [UInt64] = [250_000_000, 900_000_000]
    /// Finder may have to start first, so its window can take a few seconds to appear.
    private static let ownRequestGrace: TimeInterval = 4

    private var knownWindowIDs = Set<Int>()
    private var ignoreNewWindowsUntil = Date.distantPast
    private var workspaceTokens: [NSObjectProtocol] = []
    private var windowObserver: AXNotificationObserver?
    private var isEnabled = false
    /// The user allowed this app to control Finder. Until then Finder is never messaged.
    private var isAuthorized = false

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled { start() } else { stop() }
    }

    /// File Explorer is about to ask Finder for a window on the user's behalf.
    func ignoreNewWindowsBriefly() {
        ignoreNewWindowsUntil = Date().addingTimeInterval(Self.ownRequestGrace)
    }

    private func start() {
        let center = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification]
        workspaceTokens = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard application?.bundleIdentifier == FinderScripting.finderIdentifier else { return }
                let didLaunch = notification.name == NSWorkspace.didLaunchApplicationNotification
                Task { @MainActor in self?.finderCameForward(didLaunch: didLaunch) }
            }
        }
        observeFinderWindows()
        Task { await authorizeIfAllowed() }
    }

    private func stop() {
        workspaceTokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceTokens = []
        windowObserver = nil
        knownWindowIDs = []
        isAuthorized = false
    }

    /// Never prompts: the permission is asked for in the setup panel. Once it is there, the
    /// windows that are open at that moment are noted and stay where they are.
    private func authorizeIfAllowed() async {
        guard isEnabled, !isAuthorized, await FinderScripting.permission(askingUser: false) == .granted,
              isEnabled else { return }
        isAuthorized = true
        knownWindowIDs = Set(FinderScripting.windowReport()?.windows.map(\.id) ?? [])
    }

    private func finderCameForward(didLaunch: Bool) {
        if didLaunch || windowObserver == nil { observeFinderWindows() }
        guard isAuthorized else {
            Task { await authorizeIfAllowed() }
            return
        }
        scheduleChecks()
    }

    /// With the Accessibility permission, windows opened while Finder is already in front
    /// (a folder double-clicked on the desktop) are noticed too. Without it, the redirect
    /// still works whenever Finder comes forward.
    private func observeFinderWindows() {
        windowObserver = nil
        guard AccessibilityPermission.isGranted, let finder = FinderScripting.finderProcessIdentifier else { return }
        let observer = AXNotificationObserver(processIdentifier: finder) { [weak self] in
            self?.scheduleChecks()
        }
        observer?.observe(AXName.windowCreated, on: AXElement.application(finder))
        windowObserver = observer
    }

    private func scheduleChecks() {
        for delay in Self.checkDelays {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                self?.redirectNewWindows()
            }
        }
    }

    private func redirectNewWindows() {
        guard isEnabled, isAuthorized, let report = FinderScripting.windowReport() else { return }
        let newWindows = report.windows.filter { !knownWindowIDs.contains($0.id) }
        knownWindowIDs = Set(report.windows.map(\.id))
        guard Date() >= ignoreNewWindowsUntil else { return }

        let redirected = newWindows.filter { Self.isRedirectable($0.folder) }
        guard !redirected.isEmpty else { return }
        let targets = redirected.map { window in
            Self.target(for: window, frontWindow: report.windows.first, frontSelection: report.frontSelection)
        }
        FinderScripting.closeWindows(withIDs: redirected.map(\.id))
        knownWindowIDs.subtract(redirected.map(\.id))
        onRedirect?(targets)
    }

    /// The selected item when Finder revealed one in this window, otherwise the folder.
    static func target(for window: FinderScripting.Window, frontWindow: FinderScripting.Window?,
                       frontSelection: String?) -> String {
        guard window == frontWindow, let selection = frontSelection,
              PathUtils.parent(selection) == window.folder else { return window.folder }
        return selection
    }

    /// The Trash stays in Finder: only Finder can empty it and put items back.
    static func isRedirectable(_ folder: String) -> Bool {
        let components = folder.split(separator: "/")
        guard folder.hasPrefix("/"), !components.contains(".Trash"), !components.contains(".Trashes") else { return false }
        return FinderReplacement.isBrowsableFolder(folder)
    }
}
