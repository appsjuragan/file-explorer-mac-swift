import SwiftUI

@main
struct FileExplorerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .commands { ExplorerCommands() }

        Window("File Explorer Help", id: "help") {
            HelpView()
        }
        .defaultSize(width: 820, height: 580)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    // The Finder "reveal" Apple event: class 'misc', id 'mvis', files in the direct object '----'.
    private static let revealEventClass: AEEventClass = 0x6D69_7363
    private static let revealEventID: AEEventID = 0x6D76_6973
    // The Finder "empty" Apple event: class 'fndr', id 'empt'.
    private static let finderEventClass: AEEventClass = 0x666E_6472
    private static let emptyTrashEventID: AEEventID = 0x656D_7074
    private static let directObjectKeyword: AEKeyword = 0x2D2D_2D2D
    private static let senderProcessKeyword: AEKeyword = 0x7370_6964        // 'spid'
    /// Requests from these come from the user picking this app in particular ("Open With",
    /// a folder dropped on the Dock icon), not from another app's "Show in Finder".
    private static let explicitChoiceSenders: Set<String> = ["com.apple.finder", "com.apple.dock"]

    private var isLaunchingAtLogin = false
    private var isReopening = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        isLaunchingAtLogin = FinderReplacement.isLaunchingAtLogin
        FinderReplacement.pinOwnFileViewerToFinder()
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleRevealEvent(_:withReplyEvent:)),
            forEventClass: Self.revealEventClass, andEventID: Self.revealEventID)
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleEmptyTrashEvent(_:withReplyEvent:)),
            forEventClass: Self.finderEventClass, andEventID: Self.emptyTrashEventID)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let prefs = AppPreferences.shared.value
        ThemeManager.apply(theme: prefs.theme, appearance: prefs.appearance, transparency: prefs.transparency)
        UpdateController.shared.checkOnLaunch()
        IconThemeManager.shared.ensureDefaultCustomTemplates()

        MemoryRelief.startMonitoring()
        NameIndex.shared.setEnabled(prefs.indexingEnabled, root: NSHomeDirectory())
        FinderTakeover.shared.start()
        OpenWithKeeperService.shared.start()
        // Started by the login item: stay out of the way until the user asks for a window.
        if prefs.keepRunningInBackground && (isLaunchingAtLogin || FinderReplacement.isLaunchingAtLogin) {
            DispatchQueue.main.async { NSApp.hide(nil) }
        }
    }

    /// With "stay ready in the background" on, closing the last window keeps the app (and its
    /// search index) alive, so the next window or "Show in Finder" request is instant.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        guard AppPreferences.shared.value.keepRunningInBackground else { return true }
        MemoryRelief.releaseCaches(includingSearchIndex: false)
        return false
    }

    /// Re-clicking the Dock icon after the last window was closed must bring back a single
    /// window (restoring the latest closed session), never duplicates.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if sender.isHidden { sender.unhide(nil) }
        let regularWindows = sender.windows.filter(Self.isRegularWindow)
        if regularWindows.contains(where: { $0.isVisible && !$0.isMiniaturized }) { return true }
        if let miniaturized = regularWindows.first(where: \.isMiniaturized) {
            sender.activate(ignoringOtherApps: true)
            miniaturized.deminiaturize(nil)
            return false
        }
        guard !isReopening else { return false }
        isReopening = true
        let startCount = WindowRegistry.shared.windowRegistrationCount
        sender.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            let hasWindow = sender.windows.contains { Self.isRegularWindow($0) && $0.isVisible && !$0.isMiniaturized }
            if !hasWindow && WindowRegistry.shared.windowRegistrationCount == startCount {
                WindowRegistry.shared.openWindow?()
            }
            // Retry once only if no window was created at all (not while the first window is still laying out).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                self.isReopening = false
                let hasAny = sender.windows.contains { Self.isRegularWindow($0) && $0.isVisible && !$0.isMiniaturized }
                if !hasAny && WindowRegistry.shared.windowRegistrationCount == startCount {
                    WindowRegistry.shared.openWindow?()
                }
            }
        }
        return false
    }

    /// True for normal app windows (main Explorer and Help windows), excluding panels,
    /// menu bar status item windows (`NSStatusBarWindow`), menus, and other system chrome.
    static func isRegularWindow(_ window: NSWindow) -> Bool {
        !(window is NSPanel) && window.level == .normal && window.canBecomeMain
    }

    func applicationWillTerminate(_ notification: Notification) {
        WindowRegistry.shared.saveAllSessions()
        AppPreferences.shared.flush()
        FolderViewStore.shared.flush()
        // Never leave the Mac without a file manager and desktop.
        if AppPreferences.shared.value.quitFinderWhileRunning { FinderReplacement.relaunchFinderWhileQuitting() }
    }

    /// True when the Apple event being handled was sent by Finder or the Dock.
    private var currentRequestIsExplicitUserChoice: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        guard let sender = event?.attributeDescriptor(forKeyword: Self.senderProcessKeyword)?.int32Value,
              let identifier = NSRunningApplication(processIdentifier: sender)?.bundleIdentifier else { return false }
        return Self.explicitChoiceSenders.contains(identifier)
    }

    /// Finder "Open With", the Dock, `open -a`, opened folders and "Show in Finder" from other
    /// apps: a folder becomes a tab, a file opens its folder with the file selected.
    func application(_ application: NSApplication, open urls: [URL]) {
        FinderTakeover.shared.show(urls.filter(\.isFileURL).map(\.path),
                                   isExplicitUserChoice: currentRequestIsExplicitUserChoice)
    }

    /// Some apps ask the file viewer to reveal items with the same Apple event they would
    /// send to Finder, instead of opening them.
    @objc private func handleRevealEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let target = event.paramDescriptor(forKeyword: Self.directObjectKeyword) else { return }
        var urls: [URL] = []
        let count = target.numberOfItems
        if count > 0 {
            for index in 1...count {
                if let url = target.atIndex(index)?.fileURLValue { urls.append(url) }
            }
        } else if let url = target.fileURLValue {
            urls.append(url)
        }
        let paths = urls.filter(\.isFileURL).map(\.path)
        FinderTakeover.shared.show(paths, isExplicitUserChoice: false)
    }

    /// Handles the Finder `empty` Apple event (`fndr`/`empt`) to empty the Trash.
    @objc private func handleEmptyTrashEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        WindowRegistry.shared.emptyTrash()
    }
}
