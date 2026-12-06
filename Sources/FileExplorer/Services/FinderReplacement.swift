import AppKit
import ServiceManagement
import UniformTypeIdentifiers

/// Everything that lets this app stand in for Finder. All of it is opt-in, per user and
/// reversible from the same panel; nothing needs administrator rights or a helper tool.
///
/// What macOS allows: other apps' "Show in Finder" and opened folders can be sent here, the
/// app can start at login and stay ready, and Finder can be quit while this app runs.
/// What it does not allow: the Finder icon in the Dock, the desktop icons and the Trash in
/// the Dock always belong to Finder.
@MainActor
enum FinderReplacement {
    private static let finderIdentifier = "com.apple.finder"
    private static let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true)
    /// Global preference AppKit reads to decide which app reveals files.
    private static let fileViewerKey = "NSFileViewer" as CFString
    private static let unavailableMessage =
        "This needs the built app (File Explorer.app). It is not available when running with \"swift run\"."

    // Apple event codes, spelled out as their four-character values.
    private static let openApplicationEventID: AEEventID = 0x6F61_7070        // 'oapp'
    private static let propertyDataKeyword: AEKeyword = 0x7072_6474           // 'prdt'
    private static let launchedAsLoginItemCode: OSType = 0x6C67_6974          // 'lgit'

    /// System integration needs a real, identified app bundle.
    private static var bundleIdentifier: String? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return Bundle.main.bundleIdentifier
    }

    static var isAvailable: Bool { bundleIdentifier != nil }

    // MARK: - Default file viewer

    static var isDefaultFileViewer: Bool {
        guard let identifier = bundleIdentifier else { return false }
        let value = CFPreferencesCopyValue(fileViewerKey, kCFPreferencesAnyApplication,
                                           kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return (value as? String) == identifier
    }

    /// Routes "Show in Finder" and opened folders to this app, or back to Finder.
    /// Returns a message when macOS refused part of the change. Other apps pick the change
    /// up when they next start; logging out and in applies it everywhere.
    static func setDefaultFileViewer(_ enabled: Bool) async -> String? {
        guard let identifier = bundleIdentifier else { return unavailableMessage }

        let viewer: CFString? = enabled ? identifier as CFString : nil
        CFPreferencesSetValue(fileViewerKey, viewer, kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser,
                                       kCFPreferencesAnyHost) else {
            return "macOS did not save the file viewer setting."
        }

        do {
            let handler = enabled ? Bundle.main.bundleURL : finderURL
            try await NSWorkspace.shared.setDefaultApplication(at: handler, toOpen: .folder)
            return nil
        } catch {
            return "\"Show in Finder\" was switched, but macOS did not change which app opens folders "
                + "(\(error.localizedDescription)). Moving the app to the Applications folder usually fixes this."
        }
    }

    // MARK: - Start at login

    static var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    /// Returns a message when macOS refused the change.
    static func setLaunchAtLogin(_ enabled: Bool) -> String? {
        guard isAvailable else { return unavailableMessage }
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled { try service.register() }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            return nil
        } catch {
            return "macOS did not change the login item (\(error.localizedDescription)). "
                + "It can be set in System Settings › General › Login Items."
        }
    }

    /// True while the app is being started by the login item rather than by the user.
    /// Only meaningful during launch.
    static var isLaunchingAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == openApplicationEventID else { return false }
        return event.paramDescriptor(forKeyword: propertyDataKeyword)?.enumCodeValue == launchedAsLoginItemCode
    }

    // MARK: - Finder itself

    /// Asks Finder to quit (a normal quit; macOS starts it again when something needs it).
    /// Desktop icons are drawn by Finder and disappear with it.
    static func quitFinder() {
        NSRunningApplication.runningApplications(withBundleIdentifier: finderIdentifier).forEach { $0.terminate() }
    }

    static func relaunchFinder() {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: finderIdentifier).isEmpty else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: finderURL, configuration: configuration, completionHandler: nil)
    }

    // MARK: - Showing things in Finder itself

    /// AppKit looks the file viewer up in the app's own defaults before the global ones, so
    /// pinning Finder there keeps this app's own "Show in Finder" going to Finder while the
    /// global setting points at this app. Call once at launch, before the first reveal.
    static func pinOwnFileViewerToFinder() {
        UserDefaults.standard.set(finderIdentifier, forKey: fileViewerKey as String)
    }

    /// True for a directory that is safe to hand to Finder as "open this". Packages (apps,
    /// bundles) are directories too, but Finder would launch them, so they count as files.
    static func isBrowsableFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return false
        }
        return !NSWorkspace.shared.isFilePackage(atPath: path)
    }

    /// Opens a folder window in Finder itself, whatever the default file viewer is.
    static func openInFinder(_ folder: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([folder], withApplicationAt: finderURL, configuration: configuration,
                                completionHandler: nil)
    }

    /// Selects items in a Finder window. Never opens them: a file another app named is only
    /// ever shown, not launched.
    static func revealInFinder(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        RevealBounceGuard.record(paths)
        NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
    }

    /// What Finder itself would do with a request to show these items: a folder opens, anything
    /// else is selected in the folder that holds it.
    static func showInFinder(_ paths: [String]) {
        let folders = paths.filter { isBrowsableFolder($0) }
        let others = paths.filter { !isBrowsableFolder($0) }
        folders.forEach { openInFinder(URL(fileURLWithPath: $0, isDirectory: true)) }
        revealInFinder(others)
    }

    /// For use while this app is quitting: a launch request made in-process could be dropped
    /// when the process exits, so a detached `open` (fixed arguments) brings Finder back.
    static func relaunchFinderWhileQuitting() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", "-b", finderIdentifier]
        try? process.run()
    }
}

/// Remembers what this app just asked Finder to show. If macOS hands such a request back to
/// this app (some other app or macOS version still treating it as the file viewer), it is
/// recognised here and not passed on a second time, so a request can never bounce in a loop.
@MainActor
enum RevealBounceGuard {
    /// Long enough for the round trip, short enough that a real request for the same item
    /// a moment later is still honoured.
    static let window: TimeInterval = 2
    private static var sentAt: [String: Date] = [:]

    static func record(_ paths: [String], now: Date = Date()) {
        sentAt = sentAt.filter { now.timeIntervalSince($0.value) < window }
        paths.forEach { sentAt[PathUtils.standardized($0)] = now }
    }

    /// True once for a path recorded within the window.
    static func consume(_ path: String, now: Date = Date()) -> Bool {
        guard let sent = sentAt.removeValue(forKey: PathUtils.standardized(path)) else { return false }
        return now.timeIntervalSince(sent) < window
    }

    static func reset() { sentAt = [:] }
}

/// Keeps the resident app small: drops rebuildable caches when it goes idle and when macOS
/// reports memory pressure.
@MainActor
enum MemoryRelief {
    private static var pressureSource: DispatchSourceMemoryPressure?

    static func startMonitoring() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            let isCritical = source.data.contains(.critical)
            Task { @MainActor in releaseCaches(includingSearchIndex: isCritical) }
        }
        source.resume()
        pressureSource = source
    }

    /// The search index is only dropped under critical pressure; it is rebuilt on the next search.
    static func releaseCaches(includingSearchIndex: Bool) {
        IconProvider.shared.releaseMemory()
        if includingSearchIndex { NameIndex.shared.releaseMemory() }
    }
}
