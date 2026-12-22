import SwiftUI

/// Windows 11 Explorer command bar: New · Cut Copy Paste Rename Share Delete · Sort · View · Details · More.
struct CommandBar: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel

    private var hasSelection: Bool { !model.selection.isEmpty }
    private var hasSingle: Bool { model.selection.count == 1 }
    private var inFolder: Bool { !model.isHome }
    /// False on the Home page and inside archives, which are read-only.
    private var canModify: Bool { model.canModifyContents }
    private var canExtract: Bool {
        model.isInArchive || model.selectionDigest.containsArchiveFile
    }

    var body: some View {
        HStack(spacing: 2) {
            newMenu
            BarSeparator()
            IconButton(symbol: "scissors", help: "Cut (⌘X)") { model.cutSelection() }.disabled(!hasSelection || !canModify)
            IconButton(symbol: "doc.on.doc", help: "Copy (⌘C)") { model.copySelection() }.disabled(!hasSelection)
            IconButton(symbol: "doc.on.clipboard", help: "Paste (⌘V)") { model.paste() }.disabled(!model.canPaste)
            IconButton(symbol: "pencil", help: "Rename (F2)") { model.beginRename() }.disabled(!hasSingle || !canModify)
            IconButton(symbol: "square.and.arrow.up", help: "Share") {
                if let view = model.window?.contentView { model.share(from: view) }
            }.disabled(!hasSelection || model.isInArchive)
            IconButton(symbol: "trash", help: model.isTrash ? "Delete permanently (Del)" : "Delete (Del)") { model.deleteSelection() }
                .disabled(!hasSelection || model.isInArchive)
            if model.isTrash {
                BarSeparator()
                Button { model.restoreSelectedFromTrash() } label: {
                    Label("Restore", systemImage: "arrow.uturn.backward").font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .disabled(!model.canRestoreSelection)
                .help("Restore selected items to their original locations")
                Button { model.emptyTrash() } label: {
                    Label("Empty Trash", systemImage: "trash").font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .disabled(model.isTrashEmpty)
                .help("Permanently remove all items in the Trash (⇧⌘⌫)")
            }
            if model.isInArchive {
                BarSeparator()
                Button { model.extractSelection() } label: {
                    Label(hasSelection ? "Extract selected…" : "Extract all…", systemImage: "arrow.up.bin").font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .help("Extract to a folder you choose")
            }
            BarSeparator()
            sortMenu
            viewMenu
            cloudDriveMenu
            Spacer(minLength: 0)
            IconButton(symbol: "sidebar.right", help: "Details pane (⌥⇧P)") { model.togglePreview() }
                .background(model.previewOpen ? theme.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: theme.controlRadius))
            moreMenu
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .background(WindowDragArea())
    }

    private var newMenu: some View {
        Menu {
            Button { model.createFolder() } label: { Label("Folder", systemImage: "folder.badge.plus") }
            Button { model.createTextFile() } label: { Label("Text Document", systemImage: "doc.badge.plus") }
        } label: {
            Label("New", systemImage: "plus.circle").font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .fixedSize()
        .disabled(!canModify || model.isSearchResults)
        .help("New")
    }

    private var sortMenu: some View {
        Menu {
            ForEach(SortKey.availableCases(isTrash: model.isTrash)) { key in
                Button { if model.sortKey != key { model.setSort(key) } } label: {
                    if model.sortKey == key { Label(key.title(inTrash: model.isTrash), systemImage: "checkmark") }
                    else { Text(key.title(inTrash: model.isTrash)) }
                }
            }
            Divider()
            Button { model.setSortDirection(.ascending) } label: {
                if model.sortDirection == .ascending { Label("Ascending", systemImage: "checkmark") } else { Text("Ascending") }
            }
            Button { model.setSortDirection(.descending) } label: {
                if model.sortDirection == .descending { Label("Descending", systemImage: "checkmark") } else { Text("Descending") }
            }
            Divider()
            Menu("Group by") {
                ForEach(GroupKey.allCases) { key in
                    Button { model.setGroupBy(key) } label: {
                        if model.groupBy == key { Label(key.title, systemImage: "checkmark") } else { Text(key.title) }
                    }
                }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down").font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .fixedSize()
        .disabled(!inFolder)
        .help("Sort and group")
    }

    private var viewMenu: some View {
        Menu {
            ForEach(ViewMode.allCases) { mode in
                Button { model.setViewMode(mode) } label: {
                    if model.viewMode == mode { Label(mode.title, systemImage: "checkmark") } else { Label(mode.title, systemImage: mode.symbol) }
                }
            }
            Divider()
            Button { model.toggleNavigationPane() } label: {
                Label("Navigation pane", systemImage: model.navigationPaneOpen ? "checkmark" : "sidebar.left")
            }
            Button { model.togglePreview() } label: {
                Label("Details pane", systemImage: model.previewOpen ? "checkmark" : "sidebar.right")
            }
            Button { model.toggleShowHidden() } label: {
                Label("Hidden items", systemImage: model.showHidden ? "checkmark" : "eye")
            }
            Divider()
            Menu("Themes") {
                ForEach(AppThemeID.allCases) { theme in
                    Button { model.setTheme(theme) } label: {
                        if model.theme == theme { Label(theme.title, systemImage: "checkmark") } else { Text(theme.title) }
                    }
                }
                Divider()
                Menu("Appearance") {
                    ForEach(AppAppearance.allCases) { appearance in
                        Button { model.setAppearance(appearance) } label: {
                            Label(appearance.title, systemImage: model.appearance == appearance ? "checkmark" : appearance.symbol)
                        }
                    }
                }
                Menu("Transparency") {
                    ForEach(AppTransparency.allCases) { transparency in
                        Button { model.setTransparency(transparency) } label: {
                            Label(transparency.title, systemImage: model.transparency == transparency ? "checkmark" : transparency.symbol)
                        }
                    }
                }
                .disabled(!model.theme.supportsTransparency)
            }
            Menu("Icons") {
                ForEach(IconThemeID.builtInCases) { theme in
                    Button {
                        model.setIconTheme(theme)
                    } label: {
                        if model.iconTheme == theme {
                            Label(theme.title, systemImage: "checkmark")
                        } else {
                            Text(theme.title)
                        }
                    }
                }
                if model.iconTheme == .custom {
                    Button {
                        model.setIconTheme(.custom)
                    } label: {
                        Label("Custom (\(model.customThemeName))", systemImage: "checkmark")
                    }
                }
                Divider()
                Button {
                    model.chooseCustomIconTheme()
                } label: {
                    Label("Choose Custom Icons Folder…", systemImage: "folder.badge.gearshape")
                }
                Button {
                    model.openCustomIconsFolder()
                } label: {
                    Label("Open Custom Icons Folder", systemImage: "arrow.up.forward.square")
                }
            }
            Divider()
            Menu("New tab drives") {
                ForEach(NewTabDrivesOption.allCases) { option in
                    Button {
                        model.setNewTabDrives(option)
                    } label: {
                        if model.newTabDrives == option {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Label(option.title, systemImage: option.symbol)
                        }
                    }
                }
            }
            Button {
                model.toggleRestoreSession()
            } label: {
                if model.restoreSession {
                    Label("Restore previous session", systemImage: "checkmark")
                } else {
                    Text("Restore previous session")
                }
            }
        } label: {
            Label("View", systemImage: model.viewMode.symbol).font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .fixedSize()
        .help("View")
    }

    private var cloudDriveMenu: some View {
        Menu {
            Button {
                model.isCloudDrivePresented = true
            } label: {
                Label("Mount Cloud Drive…", systemImage: "plus.circle")
            }
            if !model.cloudMounts.isEmpty {
                Divider()
                ForEach(model.cloudMounts) { mount in
                    Button {
                        model.openCloudDrive(mount)
                    } label: {
                        Label(
                            mount.isMounted ? mount.displayName : "\(mount.displayName) (Unmounted)",
                            systemImage: mount.provider.symbol
                        )
                    }
                }
                Divider()
                Menu("Unmount") {
                    ForEach(model.mountedCloudDrives) { mount in
                        Button(mount.displayName) {
                            model.toggleCloudMount(mount)
                        }
                    }
                }
                .disabled(model.mountedCloudDrives.isEmpty)
            }
            Divider()
            Button {
                model.isCloudDrivePresented = true
            } label: {
                Label("Manage Cloud Drives…", systemImage: "gearshape")
            }
        } label: {
            Label("Cloud Drive", systemImage: "icloud").font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .fixedSize()
        .help("Mount and manage Google Drive & OneDrive")
    }

    private var moreMenu: some View {
        Menu {
            Button("Select all") { model.selectAll() }
            Button("Select none") { model.selectNone() }
            Button("Invert selection") { model.invertSelection() }
            Divider()
            Button("Compress…") { model.compressSelection() }.disabled(!hasSelection || model.isInArchive)
            Button("Compress in place") { model.compressSelectionInPlace() }.disabled(!hasSelection || !canModify)
            Button("Decompress in place") { model.decompressSelectionInPlace() }.disabled(!hasSelection || !canModify)
            Button(model.isInArchive ? "Extract…" : "Extract all") { model.extractSelection() }.disabled(!canExtract)
            Divider()
            Button("Open in Terminal") { model.openTerminal() }.disabled(model.isHome || model.isInArchive)
            Button("Properties") { model.showProperties() }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("See more")
    }
}
