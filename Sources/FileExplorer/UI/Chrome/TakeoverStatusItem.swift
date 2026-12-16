import AppKit

/// The menu bar item: shows at a glance who answers file requests and holds the switch back
/// to Finder (and to File Explorer again). Present only while something is taken over.
@MainActor
final class TakeoverStatusItem: NSObject, NSMenuDelegate {
    private var item: NSStatusItem?
    private var takeoverIsActive = true

    func update(isVisible: Bool, takeoverIsActive: Bool) {
        self.takeoverIsActive = takeoverIsActive
        if isVisible {
            if item == nil { item = makeItem() }
            refreshIcon()
        } else if let existing = item {
            NSStatusBar.system.removeStatusItem(existing)
            item = nil
        }
    }

    private func makeItem() -> NSStatusItem {
        let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        created.menu = menu
        return created
    }

    /// Filled folder: File Explorer answers. Outlined folder: Finder answers.
    private func refreshIcon() {
        let symbol = takeoverIsActive ? "folder.fill" : "folder"
        let description = takeoverIsActive ? "File Explorer is your file manager" : "Finder is your file manager"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        item?.button?.image = image
        item?.button?.toolTip = description
    }

    // MARK: Menu

    /// Rebuilt each time it opens, so it always states the present situation.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let state = NSMenuItem(title: takeoverIsActive ? "File Explorer is your file manager" : "Finder is your file manager",
                               action: nil, keyEquivalent: "")
        state.isEnabled = false
        menu.addItem(state)
        menu.addItem(entry(takeoverIsActive ? "Switch to Finder" : "Switch to File Explorer", #selector(toggleTakeover)))
        menu.addItem(.separator())
        menu.addItem(entry("New File Explorer Window", #selector(openNewWindow)))
        menu.addItem(entry("Mini Browser", #selector(showMiniBrowser)))
        menu.addItem(entry("Open Finder Window", #selector(openFinderWindow)))
        menu.addItem(.separator())
        menu.addItem(entry("Replace Finder…", #selector(showSetup)))
        let keeperToggle = entry("OpenWith Keeper Service", #selector(toggleOpenWithKeeper))
        keeperToggle.state = OpenWithKeeperService.shared.isEnabled ? .on : .off
        menu.addItem(keeperToggle)
        menu.addItem(entry("OpenWith Keeper Rules…", #selector(showOpenWithKeeper)))
        menu.addItem(.separator())
        menu.addItem(entry("Quit File Explorer", #selector(quit)))
    }

    private func entry(_ title: String, _ action: Selector) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = self
        return menuItem
    }

    @objc private func toggleTakeover() { FinderTakeover.shared.toggle() }

    @objc private func openNewWindow() {
        WindowRegistry.shared.openWindow?()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showMiniBrowser() { FinderTakeover.shared.showMiniBrowser() }

    @objc private func openFinderWindow() {
        FinderTakeover.shared.showInFinder([NSHomeDirectory()])
    }

    @objc private func showSetup() {
        WindowRegistry.shared.showSetup()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func toggleOpenWithKeeper() {
        OpenWithKeeperService.shared.toggleEnabled()
    }

    @objc private func showOpenWithKeeper() {
        WindowRegistry.shared.showOpenWithKeeper()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
