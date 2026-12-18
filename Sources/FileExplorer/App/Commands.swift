import SwiftUI

/// Menu bar, laid out to match Windows Explorer's commands with their macOS key equivalents.
/// ⌥-arrows and Backspace are handled in the list's `keyDown` so text editing keeps them.
struct ExplorerCommands: Commands {
    @FocusedObject private var model: ExplorerModel?
    @ObservedObject private var openWithKeeper = OpenWithKeeperService.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "main") }.keyboardShortcut("n")
            Button("New Tab") { model?.newTab() }.keyboardShortcut("t").disabled(model == nil)
            Divider()
            Button("New Folder") { model?.createFolder() }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!canModify)
            Button("New Text Document") { model?.createTextFile() }.disabled(!canModify)
            Divider()
            Button("Open") { model?.openSelection() }.keyboardShortcut("o").disabled(!hasSelection)
            Button("Open With…") { model?.openWithSelection() }.disabled(!hasSelection)
            Button("Always Open With…") { model?.alwaysOpenWithSelection() }.disabled(!hasSingleFileSelection)
            Button("Show in Finder") { model?.revealInFinder() }.disabled(!hasSelection)
            Button("Open in Terminal") { model?.openTerminal() }.keyboardShortcut("t", modifiers: [.command, .option]).disabled(!canModify)
            Button(model?.isInArchive == true ? "Extract…" : "Extract All") { model?.extractSelection() }
                .keyboardShortcut("e", modifiers: [.command, .shift]).disabled(!inFolder)
            Button("Compress in Place") { model?.compressSelectionInPlace() }.disabled(!hasSelection || !canModify)
            Button("Decompress in Place") { model?.decompressSelectionInPlace() }.disabled(!hasSelection || !canModify)
            Divider()
            Button("Properties") { model?.showProperties() }.keyboardShortcut("i").disabled(model == nil)
            Divider()
            Button("Empty Trash…") { model?.emptyTrash() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(model?.isTrashEmpty ?? true)
            Divider()
            Button("Close Tab") { closeTab() }.keyboardShortcut("w").disabled(model == nil)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Rename") { model?.beginRename() }.disabled(model?.selection.count != 1 || !canModify)
            Button("Copy as Path") { model?.copyPaths() }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(!hasSelection)
            Divider()
            Button("Select None") { model?.selectNone() }.disabled(!hasSelection)
            Button("Invert Selection") { model?.invertSelection() }.disabled(model == nil)
        }

        CommandMenu("Go") {
            Button("Back") { model?.goBack() }.keyboardShortcut("[").disabled(!(model?.canGoBack ?? false))
            Button("Forward") { model?.goForward() }.keyboardShortcut("]").disabled(!(model?.canGoForward ?? false))
            Button("Up") { model?.goUp() }.keyboardShortcut(.upArrow).disabled(!(model?.canGoUp ?? false))
            Button("Home") { model?.goHome() }.keyboardShortcut("h", modifiers: [.command, .shift]).disabled(model == nil)
            Divider()
            Button("Address Bar") { model?.requestFocus(.address) }.keyboardShortcut("l").disabled(model == nil)
            Button("Search") { model?.requestFocus(.search) }.keyboardShortcut("f").disabled(model == nil)
            Divider()
            Button("Refresh") { model?.refresh() }.keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF5FunctionKey)!)), modifiers: []).disabled(model == nil)
        }

        CommandGroup(replacing: .sidebar) {
            ForEach(ViewMode.allCases) { mode in
                Button(mode.title) { model?.setViewMode(mode) }.disabled(model == nil)
            }
            Divider()
            Button("Navigation Pane") { model?.toggleNavigationPane() }.keyboardShortcut("b", modifiers: [.command, .option]).disabled(model == nil)
            Button("Details Pane") { model?.togglePreview() }.keyboardShortcut("p", modifiers: [.option, .shift]).disabled(model == nil)
            Button("Hidden Items") { model?.toggleShowHidden() }.keyboardShortcut(".", modifiers: [.command, .shift]).disabled(model == nil)
            Divider()
            Menu("Themes") {
                ForEach(AppThemeID.allCases) { theme in
                    Button((model?.theme == theme ? "✓ " : "    ") + theme.title) {
                        model?.setTheme(theme)
                    }
                }
                Divider()
                Menu("Appearance") {
                    ForEach(AppAppearance.allCases) { appearance in
                        Button((model?.appearance == appearance ? "✓ " : "    ") + appearance.title) {
                            model?.setAppearance(appearance)
                        }
                    }
                }
                Menu("Transparency") {
                    ForEach(AppTransparency.allCases) { transparency in
                        Button((model?.transparency == transparency ? "✓ " : "    ") + transparency.title) {
                            model?.setTransparency(transparency)
                        }
                    }
                }
                .disabled(!(model?.theme.supportsTransparency ?? false))
            }.disabled(model == nil)
            Menu("Icons") {
                ForEach(IconThemeID.builtInCases) { theme in
                    Button {
                        model?.setIconTheme(theme)
                    } label: {
                        if model?.iconTheme == theme {
                            Text("✓ " + theme.title)
                        } else {
                            Text("    " + theme.title)
                        }
                    }
                }
                if model?.iconTheme == .custom {
                    Button {
                        model?.setIconTheme(.custom)
                    } label: {
                        Text("✓ Custom (\(model?.customThemeName ?? "Custom"))")
                    }
                }
                Divider()
                Button("Choose Custom Icons Folder…") {
                    model?.chooseCustomIconTheme()
                }
                Button("Open Custom Icons Folder") {
                    model?.openCustomIconsFolder()
                }
            }
            Divider()
            Menu("New Tab Drives") {
                ForEach(NewTabDrivesOption.allCases) { option in
                    Button((model?.newTabDrives == option ? "✓ " : "    ") + option.title) {
                        model?.setNewTabDrives(option)
                    }
                }
            }.disabled(model == nil)
            Button(model?.restoreSession == true ? "✓ Restore Previous Session" : "    Restore Previous Session") {
                model?.toggleRestoreSession()
            }.disabled(model == nil)
        }

        CommandGroup(after: .appInfo) {
            Button(model?.isDonationSupporter == true ? "Supporter License…" : "Donate / Enter Key…") {
                model?.isDonatePresented = true
            }.disabled(model == nil)
            Divider()
            Button("Check for Updates…") { UpdateController.shared.check(manual: true) }
            Button("Replace Finder…") { WindowRegistry.shared.showSetup() }
            Button("Switch Between File Explorer and Finder") { FinderTakeover.shared.toggle() }
                .keyboardShortcut("f", modifiers: [.command, .control, .option])
            Button("Mini Browser") { FinderTakeover.shared.showMiniBrowser() }
            Button("Mount Cloud Drive…") { model?.isCloudDrivePresented = true }.disabled(model == nil)
            Divider()
            Toggle("OpenWith Keeper Service", isOn: keeperEnabledBinding)
            Button("OpenWith Keeper Rules…") { WindowRegistry.shared.showOpenWithKeeper() }
        }

        CommandGroup(replacing: .help) {
            Button("File Explorer Help") {
                openWindow(id: "help")
            }
            .keyboardShortcut("?", modifiers: [.command])
        }
    }

    private var hasSelection: Bool { !(model?.selection.isEmpty ?? true) }
    private var hasSingleFileSelection: Bool {
        guard let model, model.selection.count == 1, let first = model.selection.first,
              let item = model.item(at: first) else { return false }
        return !item.isDirectory && !model.isInArchive
    }
    private var keeperEnabledBinding: Binding<Bool> {
        Binding(get: { openWithKeeper.isEnabled }, set: { openWithKeeper.setEnabled($0) })
    }
    private var inFolder: Bool { model.map { !$0.isHome } ?? false }
    /// False on the Home page and inside archives, which are read-only.
    private var canModify: Bool { model?.canModifyContents ?? false }

    private func closeTab() {
        guard let model else { return }
        if model.tabs.count > 1 { model.closeTab(model.activeTabID) } else { model.window?.performClose(nil) }
    }
}
