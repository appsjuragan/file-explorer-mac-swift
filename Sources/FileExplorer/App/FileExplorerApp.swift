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
    private static let directObjectKeyword: AEKeyword = 0x2D2D_2D2D

    private var isLaunchingAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        isLaunchingAtLogin = FinderReplacement.isLaunchingAtLogin
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleRevealEvent(_:withReplyEvent:)),
            forEventClass: Self.revealEventClass, andEventID: Self.revealEventID)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let prefs = AppPreferences.shared.value
        ThemeManager.apply(theme: prefs.theme, appearance: prefs.appearance, transparency: prefs.transparency)
        UpdateController.shared.checkOnLaunch()
        IconThemeManager.shared.ensureDefaultCustomTemplates()

        MemoryRelief.startMonitoring()
        NameIndex.shared.setEnabled(prefs.indexingEnabled, root: NSHomeDirectory())
        if prefs.quitFinderWhileRunning { FinderReplacement.quitFinder() }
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

    func applicationWillTerminate(_ notification: Notification) {
        WindowRegistry.shared.saveAllSessions()
        AppPreferences.shared.flush()
        FolderViewStore.shared.flush()
        // Never leave the Mac without a file manager and desktop.
        if AppPreferences.shared.value.quitFinderWhileRunning { FinderReplacement.relaunchFinderWhileQuitting() }
    }

    /// Finder "Open With", the Dock, `open -a`, opened folders and "Show in Finder" from other
    /// apps: a folder becomes a tab, a file opens its folder with the file selected.
    func application(_ application: NSApplication, open urls: [URL]) {
        WindowRegistry.shared.open(urls.filter(\.isFileURL).map(\.path))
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
        guard !paths.isEmpty else { return }
        WindowRegistry.shared.open(paths)
        NSApp.activate(ignoringOtherApps: true)
    }
}
