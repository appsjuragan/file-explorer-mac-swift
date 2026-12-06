import AppKit
import ApplicationServices

/// An Open or Save dialog shown by another app.
struct FileDialog {
    enum Kind: Equatable {
        case open, save

        /// macOS labels its own file panels with these identifiers in every app, sandboxed or not.
        init?(identifier: String?) {
            switch identifier {
            case "open-panel": self = .open
            case "save-panel": self = .save
            default: return nil
            }
        }
    }

    let element: AXElement
    let kind: Kind
    let processIdentifier: pid_t
}

enum FileDialogLocator {
    /// The file dialog that has the keyboard in the given app, if any.
    ///
    /// Privacy: a window without one of the system's file-panel identifiers is not looked
    /// into any further, so nothing is ever read from an app's own windows or sheets.
    static func focusedDialog(inProcess processIdentifier: pid_t) -> FileDialog? {
        let application = AXElement.application(processIdentifier)
        guard let focused = application.element(AXName.focusedWindow) else { return nil }

        var candidates = [focused]
        // While "Go to Folder" is open the app reports that sheet as focused; the dialog is its parent.
        if let parent = focused.element(AXName.parent) { candidates.append(parent) }
        // A Save dialog attached to a document window is a sheet on that window.
        candidates += focused.children.filter { $0.role == AXName.sheetRole }

        for candidate in candidates {
            if let kind = FileDialog.Kind(identifier: candidate.identifier) {
                return FileDialog(element: candidate, kind: kind, processIdentifier: processIdentifier)
            }
        }
        return nil
    }
}

/// Steers a file dialog to a folder or file the way a person would: "Go to Folder" (⇧⌘G),
/// the path, Return. It never confirms the dialog itself; opening or saving stays a click
/// the user makes.
@MainActor
enum FileDialogDriver {
    private static let pathFieldIdentifier = "PathTextField"
    private static let pollInterval: UInt64 = 30_000_000
    /// About one second in total.
    private static let pollLimit = 34
    private static let settleDelay: UInt64 = 60_000_000
    private static let keyG: CGKeyCode = 0x05
    private static let keyReturn: CGKeyCode = 0x24

    static let unavailableMessage = "This dialog didn't open “Go to Folder”. Drag the item into the dialog instead."
    static let interruptedMessage = "The dialog lost focus, so nothing was changed."

    /// Returns a message when the dialog could not be moved.
    static func navigate(_ dialog: FileDialog, to path: String) async -> String? {
        guard isSafeToType(path) else { return "That location can't be opened in a dialog." }
        guard dialogHasKeyboard(dialog) else { return interruptedMessage }

        postKey(keyG, flags: [.maskCommand, .maskShift])
        guard let pathField = await waitForPathField(of: dialog) else { return unavailableMessage }
        guard pathField.setValue(path) else { return unavailableMessage }

        try? await Task.sleep(nanoseconds: settleDelay)
        // Return is only pressed while the path field of this very dialog still has the
        // keyboard. If the user switched away in the meantime, the key would land elsewhere.
        guard focusedPathField(of: dialog) != nil else { return interruptedMessage }
        postKey(keyReturn)
        return nil
    }

    /// Paths arrive from the file system, but they end up in another app's text field:
    /// only absolute paths without control characters (a line break would act as Return).
    static func isSafeToType(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func dialogHasKeyboard(_ dialog: FileDialog) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == dialog.processIdentifier
            && FileDialogLocator.focusedDialog(inProcess: dialog.processIdentifier) != nil
    }

    private static func focusedPathField(of dialog: FileDialog) -> AXElement? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == dialog.processIdentifier,
              let focused = AXElement.application(dialog.processIdentifier).element(AXName.focusedElement),
              focused.identifier == pathFieldIdentifier else { return nil }
        return focused
    }

    private static func waitForPathField(of dialog: FileDialog) async -> AXElement? {
        for _ in 0..<pollLimit {
            if let field = focusedPathField(of: dialog) { return field }
            try? await Task.sleep(nanoseconds: pollInterval)
        }
        return nil
    }

    /// Explicit flags: modifier keys the user happens to hold do not leak into the key press.
    private static func postKey(_ key: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .hidSystemState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }
}

/// Follows the frontmost app and reports the file dialog that has the keyboard there.
/// One Accessibility observer at a time, on the frontmost app only; no polling.
@MainActor
final class FileDialogWatcher {
    /// Called with the dialog in front, or nil when there is none.
    var onChange: ((FileDialog?) -> Void)?

    private static let coalescingDelay: UInt64 = 40_000_000
    private static let applicationNotifications = [AXName.focusedWindowChanged, AXName.windowCreated, AXName.sheetCreated]
    private static let dialogNotifications = [AXName.windowMoved, AXName.windowResized, AXName.elementDestroyed]

    private var observer: AXNotificationObserver?
    private var observedProcess: pid_t?
    private var activationToken: NSObjectProtocol?
    private var isRefreshScheduled = false

    var isRunning: Bool { activationToken != nil }

    func start() {
        guard activationToken == nil else { return }
        activationToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let processIdentifier = application?.processIdentifier
            Task { @MainActor in self?.attach(toProcess: processIdentifier) }
        }
        attach(toProcess: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

    func stop() {
        if let token = activationToken { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        activationToken = nil
        observer = nil
        observedProcess = nil
        onChange?(nil)
    }

    /// The permission is checked on every app switch, so the watcher starts working as soon
    /// as the user grants it; no restart and no timer needed.
    private func attach(toProcess processIdentifier: pid_t?) {
        observer = nil
        observedProcess = nil
        guard AccessibilityPermission.isGranted, let processIdentifier,
              processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            onChange?(nil)
            return
        }
        let created = AXNotificationObserver(processIdentifier: processIdentifier) { [weak self] in
            self?.scheduleRefresh()
        }
        if let created {
            let application = AXElement.application(processIdentifier)
            Self.applicationNotifications.forEach { created.observe($0, on: application) }
        }
        observer = created
        observedProcess = processIdentifier
        refresh()
    }

    /// Moving a window sends a burst of notifications; one refresh answers all of them.
    private func scheduleRefresh() {
        guard !isRefreshScheduled else { return }
        isRefreshScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.coalescingDelay)
            self?.isRefreshScheduled = false
            self?.refresh()
        }
    }

    private func refresh() {
        guard let processIdentifier = observedProcess,
              let dialog = FileDialogLocator.focusedDialog(inProcess: processIdentifier) else {
            onChange?(nil)
            return
        }
        // Follow the dialog itself from here on: its moves, resizes and its closing.
        Self.dialogNotifications.forEach { observer?.observe($0, on: dialog.element) }
        onChange?(dialog)
    }
}
