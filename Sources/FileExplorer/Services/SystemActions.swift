import AppKit
import UniformTypeIdentifiers

/// Thin wrappers over AppKit services (Workspace, Pasteboard, Sharing). Kept in one place
/// so the model stays testable and every OS call site is easy to audit.
@MainActor
enum SystemActions {
    // MARK: Opening

    /// Returns an error message when the file couldn't be opened.
    static func open(_ path: String) -> String? {
        NSWorkspace.shared.open(URL(fileURLWithPath: path)) ? nil : "Couldn't open \"\(PathUtils.basename(path))\"."
    }

    /// "Show in Finder": always Finder itself, also while this app answers other apps'
    /// "Show in Finder" requests.
    static func reveal(_ path: String) {
        FinderTakeover.shared.showInFinder([path], selectingFolders: true)
    }

    static func openInTerminal(_ directory: String) {
        let ws = NSWorkspace.shared
        guard let terminal = ws.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        ws.open([URL(fileURLWithPath: directory, isDirectory: true)], withApplicationAt: terminal,
                configuration: NSWorkspace.OpenConfiguration())
    }

    /// "Open with…": the user picks an application in a standard panel.
    static func openWith(_ path: String) async -> String? {
        let panel = NSOpenPanel()
        panel.title = "Choose an application to open the file"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let app = panel.url else { return nil }
        return await openWithApplication(path, appURL: app)
    }

    static func openWithApplication(_ path: String, appURL: URL) async -> String? {
        do {
            try await NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: appURL,
                                              configuration: NSWorkspace.OpenConfiguration())
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Standard folder picker (destination for "Extract"). Returns nil when cancelled.
    static func chooseFolder(startingAt directory: String, prompt: String) -> String? {
        let panel = NSOpenPanel()
        panel.title = "Choose a destination folder"
        panel.prompt = prompt
        panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }

    /// App-modal confirmation; true when the user chose the action.
    static func confirm(title: String, message: String, actionTitle: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: actionTitle)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Modal rename prompt used when renaming a folder from the navigation pane.
    static func promptRename(currentName: String) -> String? {
        let alert = NSAlert()
        alert.messageText = "Rename “\(currentName)”"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = currentName
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        field.selectText(nil)

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func openWeb(_ url: URL) { NSWorkspace.shared.open(url) }

    static func openFullDiskAccessSettings() { SystemPermissions.openSettings(for: .fullDiskAccess) }

    /// Unmounts and ejects a mounted volume. Returns an error message on failure.
    nonisolated static func eject(_ path: String) async -> String? {
        await Task.detached(priority: .userInitiated) {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: path))
                return nil
            } catch {
                return (error as NSError).localizedDescription
            }
        }.value
    }

    // MARK: Pasteboard (files)

    /// File URLs on the general pasteboard: Finder and other apps can paste them.
    static func writeFiles(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
    }

    static func readFiles() -> [String] {
        let urls = NSPasteboard.general.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.map(\.path) ?? []
    }

    static func clearPasteboard() { NSPasteboard.general.clearContents() }

    static func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // MARK: Sharing

    static func sharingServices(for paths: [String]) -> [NSSharingService] {
        NSSharingService.sharingServices(forItems: paths.map { URL(fileURLWithPath: $0) })
    }

    static func share(_ paths: [String], relativeTo view: NSView) {
        guard !paths.isEmpty else { return }
        NSSharingServicePicker(items: paths.map { URL(fileURLWithPath: $0) })
            .show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }
}
