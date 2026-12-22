import SwiftUI

/// Native Help window opened from Help › File Explorer Help (⌘?).
struct HelpView: View {
    @State private var selectedID: HelpTopic.ID? = HelpTopic.all.first?.id
    @State private var query = ""

    private var filteredTopics: [HelpTopic] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return HelpTopic.all }
        return HelpTopic.all.filter { $0.matches(trimmed) }
    }

    private var selectedTopic: HelpTopic {
        if let selectedID, let match = filteredTopics.first(where: { $0.id == selectedID }) {
            return match
        }
        return filteredTopics.first ?? HelpTopic.all[0]
    }

    var body: some View {
        NavigationSplitView {
            List(filteredTopics, selection: $selectedID) { topic in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(topic.title)
                            .font(.system(size: 13, weight: .medium))
                        Text(topic.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } icon: {
                    Image(systemName: topic.symbol)
                        .foregroundStyle(.tint)
                }
                .padding(.vertical, 2)
                .tag(topic.id)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
            .searchable(text: $query, placement: .sidebar, prompt: "Search Help")
        } detail: {
            if filteredTopics.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("No matching help topics")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HelpTopicDetail(topic: selectedTopic)
            }
        }
        .frame(minWidth: 700, minHeight: 480)
        .onChange(of: query) { _ in
            if let current = selectedID, !filteredTopics.contains(where: { $0.id == current }) {
                selectedID = filteredTopics.first?.id
            }
        }
    }
}

private struct HelpTopicDetail: View {
    let topic: HelpTopic

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Image(systemName: topic.symbol)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(topic.title)
                            .font(.title2.weight(.semibold))
                        Text(topic.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                ForEach(Array(topic.sections.enumerated()), id: \.offset) { _, section in
                    HelpSectionView(section: section)
                }
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

private struct HelpSectionView: View {
    let section: HelpSection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let heading = section.heading {
                Text(heading)
                    .font(.headline)
                    .padding(.top, 4)
            }
            ForEach(Array(section.blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let text):
                    Text(text)
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                case .bullets(let items):
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .top, spacing: 8) {
                                Text("•")
                                    .foregroundStyle(.secondary)
                                Text(item)
                                    .font(.system(size: 13))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                case .table(let rows):
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            HStack(alignment: .top, spacing: 12) {
                                Text(row.0)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .frame(width: 170, alignment: .leading)
                                Text(row.1)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(index.isMultiple(of: 2) ? Color.primary.opacity(0.035) : .clear)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.1), lineWidth: 1))
                case .note(let text):
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.tint)
                            .padding(.top, 1)
                        Text(text)
                            .font(.system(size: 12.5))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }
}

// MARK: - Content Model

private struct HelpTopic: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let keywords: String
    let sections: [HelpSection]

    func matches(_ query: String) -> Bool {
        let q = query.localizedLowercase
        if title.localizedLowercase.contains(q)
            || subtitle.localizedLowercase.contains(q)
            || keywords.localizedLowercase.contains(q) {
            return true
        }
        return sections.contains { section in
            if let h = section.heading, h.localizedLowercase.contains(q) { return true }
            return section.blocks.contains { block in
                switch block {
                case .paragraph(let s), .note(let s):
                    return s.localizedLowercase.contains(q)
                case .bullets(let items):
                    return items.contains { $0.localizedLowercase.contains(q) }
                case .table(let rows):
                    return rows.contains { $0.0.localizedLowercase.contains(q) || $0.1.localizedLowercase.contains(q) }
                }
            }
        }
    }
}

private struct HelpSection {
    let heading: String?
    let blocks: [HelpBlock]

    init(_ heading: String?, _ blocks: [HelpBlock]) {
        self.heading = heading
        self.blocks = blocks
    }

    init(_ blocks: [HelpBlock]) {
        self.heading = nil
        self.blocks = blocks
    }
}

private enum HelpBlock {
    case paragraph(String)
    case bullets([String])
    case table([(String, String)])
    case note(String)
}

private extension HelpTopic {
    static let all: [HelpTopic] = [
        HelpTopic(
            id: "getting-started",
            title: "Getting Started",
            subtitle: "First run setup, permissions, and replacing Finder",
            symbol: "sparkles",
            keywords: "install first run setup welcome",
            sections: [
                HelpSection([
                    .paragraph("File Explorer is a tabbed file manager for macOS designed around the layout, menus, and shortcuts of Windows File Explorer."),
                    .paragraph("On your first launch, the setup panel offers six options:")
                ]),
                HelpSection("First Run Options", [
                    .table([
                        ("Use File Explorer instead of Finder", "On by default. Routes \"Show in Finder\" and opened folders from other apps to File Explorer."),
                        ("Start at login and stay ready in the background", "On by default. Starts hidden at login and stays running after closing the last window for instant reopening."),
                        ("Show a mini browser beside Open and Save dialogs", "On by default. A small File Explorer window stands next to the dialog in any app and sends it to the folder or file you pick."),
                        ("Bring folders that Finder opens into File Explorer", "On by default. Folder windows Finder opens by itself are shown in File Explorer instead."),
                        ("Index my home folder for instant search", "On by default. Keeps an in-memory file name index of your home folder."),
                        ("Quit Finder while File Explorer is running", "Off by default. Asks Finder to quit while File Explorer is open and relaunches Finder when you quit.")
                    ]),
                    .note("Nothing changes until you click Apply. After Apply, a second page lists the macOS permissions your choices need, brings up the system prompts and opens System Settings where a switch is still off. You can reopen this panel anytime from File Explorer › Replace Finder….")
                ])
            ]
        ),
        HelpTopic(
            id: "window-layout",
            title: "The Window",
            subtitle: "Tab strip, command bar, address bar, and panes",
            symbol: "macwindow",
            keywords: "chrome layout toolbar sidebar preview status bar",
            sections: [
                HelpSection("Areas from Top to Bottom", [
                    .table([
                        ("Tab strip", "One tab per folder. Doubles as the title bar: drag an empty area to move the window, or double-click to zoom."),
                        ("Command bar", "Quick actions for New, Cut, Copy, Paste, Rename, Share, Delete, Extract (in archives), Sort, View, Details pane, and More."),
                        ("Address bar", "Back, Forward, Up, and Refresh buttons, clickable path breadcrumbs (click empty space to type a path), and the Search field."),
                        ("Navigation pane (left)", "Quick access, your custom categories, and This PC (drives and cloud folders) with expandable folder trees."),
                        ("File list (center)", "Shows Home, Details table, or icon grid."),
                        ("Preview pane (right)", "Optional preview and metadata for the selected item."),
                        ("Status bar (bottom)", "Item count, selection count and size, and quick toggles for Details and Large icons.")
                    ]),
                    .note("Drag the thin dividers on either side of the file list to resize the Navigation and Preview panes.")
                ])
            ]
        ),
        HelpTopic(
            id: "browsing-tabs",
            title: "Browsing & Tabs",
            subtitle: "Navigating folders, breadcrumbs, tabs, and the sidebar",
            symbol: "folder",
            keywords: "navigate path breadcrumbs home pin category session",
            sections: [
                HelpSection("Navigating Folders", [
                    .bullets([
                        "Open a folder: Double-click it or press Return.",
                        "Back, Forward, Up: Use the arrow buttons in the address bar or ⌘[, ⌘], ⌘↑.",
                        "Jump to a parent: Click any folder segment in the address bar breadcrumbs.",
                        "Type a path: Click the empty space in the address bar (or press ⌘L), type a path (~ is supported), and press Return.",
                        "Home: Press ⇧⌘H or click Home in the Navigation pane to view recent items and pinned folders."
                    ])
                ]),
                HelpSection("Tabs & Sessions", [
                    .bullets([
                        "Press ⌘T or click + to open a new tab; press ⌘W to close the active tab.",
                        "Right-click a folder and choose Open in new tab.",
                        "Right-click any tab for Duplicate tab, Close tab, and Close other tabs.",
                        "Enable View › Restore Previous Session to reopen your tabs on next launch."
                    ])
                ]),
                HelpSection("Navigation Pane", [
                    .bullets([
                        "Click the disclosure arrow beside any folder to expand its tree in place.",
                        "Right-click a folder and choose Pin to Quick access to keep it at the top.",
                        "Click New category to create custom groups; drag folders onto a category title to add them, or right-click to rename or delete."
                    ])
                ])
            ]
        ),
        HelpTopic(
            id: "working-with-files",
            title: "Working with Files",
            subtitle: "Selecting, copying, renaming, deleting, and drag & drop",
            symbol: "doc.on.doc",
            keywords: "cut copy paste rename delete trash undo terminal properties conflict",
            sections: [
                HelpSection("Common Actions", [
                    .table([
                        ("Select items", "⌘-click, Shift-click, or ⌘A for all."),
                        ("Copy, Cut, Paste", "⌘C, ⌘X, ⌘V."),
                        ("Rename", "Press F2 or click the pencil button; Return confirms, Esc cancels."),
                        ("Delete", "Press Delete or click the trash button. Items move to the Trash."),
                        ("Undo", "Edit › Undo reverses copy, move, rename, and delete."),
                        ("New Folder / Text Document", "⇧⌘N for a folder, or use the New menu in the command bar."),
                        ("Open With / Terminal", "Right-click › Open With…, or press ⌥⌘T to open the current folder in Terminal."),
                        ("Copy as Path / Properties", "Press ⌥⌘C to copy paths, or ⌘I to view Properties.")
                    ])
                ]),
                HelpSection("Drag & Drop and Conflicts", [
                    .bullets([
                        "Drag and drop works between tabs, windows, Finder, and the Navigation pane.",
                        "Dragging on the same volume moves items; dragging to another volume copies them. Hold ⌥ to force a copy.",
                        "When a destination file already exists, a conflict dialog lets you Replace, Keep Both, or Skip (replaced files go to the Trash).",
                        "Long transfers display a progress card at the bottom right with a Cancel button."
                    ])
                ])
            ]
        ),
        HelpTopic(
            id: "views-sorting",
            title: "Views, Sorting & Grouping",
            subtitle: "Display modes, columns, grouping, and hidden items",
            symbol: "square.grid.2x2",
            keywords: "details list icons gallery media photos sort group hidden preview",
            sections: [
                HelpSection("Display Options", [
                    .bullets([
                        "View menu: Switch between Details, List, Small, Tiles, Medium, Large, and Extra large icons.",
                        "Gallery: Shows only the folder's pictures, videos, and audio files (with cover art). Other items are hidden, not removed; choose another view to see them.",
                        "Gallery viewer: Double-click a file to see it over the whole window. ← and → move to the previous and next file, Esc closes.",
                        "Sort menu: Sort by Name, Date modified, Type, or Size (Ascending or Descending). In Details view, click any column header.",
                        "Group by: Group items under headings by Type, Date modified, or Size.",
                        "Hidden items: Toggle with ⇧⌘. or View › Hidden Items.",
                        "Panes: Toggle Navigation Pane (⌥⌘B) and Details Pane (⌥⇧P) from the View menu."
                    ]),
                    .note("In Details view, drag column dividers to resize columns; widths are saved automatically.")
                ])
            ]
        ),
        HelpTopic(
            id: "searching",
            title: "Searching & Home Index",
            subtitle: "Instant home-folder search and full disk search",
            symbol: "magnifyingglass",
            keywords: "search index find query go to path",
            sections: [
                HelpSection("How Search Works", [
                    .bullets([
                        "Press ⌘F to focus the Search field, type your query, and press Return.",
                        "Searches cover the current folder and all subfolders. Clear the field to return to the folder.",
                        "Right-click any search result and choose Go to path to open its containing folder."
                    ])
                ]),
                HelpSection("Home-Folder Index", [
                    .paragraph("When \"Index my home folder for instant search\" is enabled, searches inside your home folder answer almost immediately."),
                    .bullets([
                        "Stored in memory only—never written to disk.",
                        "Excludes hidden items, ~/Library, app/package internals, and build folders.",
                        "Updates when you search, reading again only the folders macOS reports as changed.",
                        "Type several words in any order, or filter by type with .pdf or ext:pdf.",
                        "Queries on external drives, with hidden items shown, with size filters, or with accented characters fall back to regular disk search."
                    ])
                ])
            ]
        ),
        HelpTopic(
            id: "archives",
            title: "Archives",
            subtitle: "Browse, extract, and create ZIP, 7Z, RAR, TAR, and ISO files",
            symbol: "archivebox",
            keywords: "zip 7z rar tar gz iso extract password compress",
            sections: [
                HelpSection("Browsing & Extracting", [
                    .bullets([
                        "ZIP, 7Z, RAR, TAR, TAR.GZ, and ISO files open like folders—double-click one to browse it in the same window.",
                        "Double-click any file inside an archive to unpack it to a temporary location and open it.",
                        "Right-click › Extract… (or ⇧⌘E / Extract All) to unpack items to a folder you choose, or copy items inside an archive and paste them into a normal folder.",
                        "Password-protected archives prompt once per session and keep passwords in memory only."
                    ])
                ]),
                HelpSection("Creating & Limits", [
                    .bullets([
                        "Select files or folders, right-click › Compress…, and choose an archive format.",
                        "Archives are read-only while browsing; extract them first to make changes.",
                        "Legacy RAR4 archives can be listed, but only uncompressed entries can be extracted."
                    ])
                ])
            ]
        ),
        HelpTopic(
            id: "compress-in-place",
            title: "Compress in Place",
            subtitle: "Save disk space with transparent APFS/HFS+ compression",
            symbol: "arrow.down.right.and.arrow.up.left",
            keywords: "apfs transparent compression navy teal space",
            sections: [
                HelpSection("How to Use", [
                    .bullets([
                        "Compress: Select files or folders and choose File › Compress in Place (or right-click › Compress in place).",
                        "Decompress: Choose Decompress in Place to restore uncompressed storage.",
                        "Folders are compressed recursively, and a summary toast reports how many files shrank and how much space was saved."
                    ])
                ]),
                HelpSection("Name Colors", [
                    .table([
                        ("Navy (lighter blue in Dark mode)", "Stored compressed on disk, or an entry inside a compressing archive."),
                        ("Teal", "An archive entry that is password-protected.")
                    ])
                ]),
                HelpSection("Safety & Exclusions", [
                    .bullets([
                        "Each file is replaced only after its compressed copy is read back and verified against the original.",
                        "Incompressible files (photos, videos, archives), hard-linked files, cloud-synced folders (such as iCloud Drive), system-protected files, and files 4 GB or larger are safely left as is.",
                        "Works on Mac-formatted drives (APFS and Mac OS Extended), not on ExFAT, FAT, or network shares."
                    ])
                ])
            ]
        ),
        HelpTopic(
            id: "themes-icons",
            title: "Themes & Custom Icons",
            subtitle: "Visual themes, appearance, glass transparency, and SVG icons",
            symbol: "paintbrush",
            keywords: "theme dark light glass transparency icon svg windows xp 7 10 11 gnome",
            sections: [
                HelpSection("Themes & Appearance", [
                    .bullets([
                        "Themes: Standard (macOS), Windows XP, Windows 7, Windows 10, Windows 11, and GNOME.",
                        "Appearance: System, Light, or Dark.",
                        "Transparency: Automatic, Off, Low, Medium, or High (on themes that support glass).",
                        "Icons: Windows, Windows XP, Mac, Ubuntu, or Custom."
                    ])
                ]),
                HelpSection("Custom SVG Icons", [
                    .paragraph("Choose View › Icons › Choose Custom Icons Folder… and place SVG files named after what they replace (such as folder.svg, folder_open.svg, drive.svg, pdf.svg, image.svg, code.svg, or file.svg)."),
                    .paragraph("Files named after an extension (e.g. rust.svg) apply to that extension. SVG files over 1 MB are ignored.")
                ])
            ]
        ),
        HelpTopic(
            id: "replacing-finder",
            title: "Replacing Finder",
            subtitle: "Default file manager integration and macOS boundaries",
            symbol: "arrow.triangle.2.circlepath",
            keywords: "finder default login background quit dock trash switch toggle mini browser open save dialog permissions accessibility automation",
            sections: [
                HelpSection("Managing Finder Replacement", [
                    .paragraph("Open File Explorer › Replace Finder… to change any of the options and click Apply."),
                    .bullets([
                        "Use File Explorer instead of Finder: Routes \"Show in Finder\" and folder opens from other apps to File Explorer. Quit and reopen other apps (or log out and back in) for all apps to pick up the change.",
                        "Start at login and stay ready in the background: Keeps the app and search index ready so new windows open instantly.",
                        "Show a mini browser beside Open and Save dialogs: Needs the Accessibility permission. Click a folder or file and choose Go Here; the dialog moves there. Opening or saving stays your click in the dialog.",
                        "Bring folders that Finder opens into File Explorer: Needs permission to control Finder. Covers apps that talk to Finder directly, folders opened from the Dock or desktop, and the Finder icon in the Dock. Finder windows that were already open, and the Trash, stay in Finder.",
                        "Quit Finder while File Explorer is running: Quits Finder on launch and relaunches it when File Explorer quits."
                    ])
                ]),
                HelpSection("Switching Back to Finder", [
                    .paragraph("The folder icon in the menu bar holds the switch: Switch to Finder suspends everything File Explorer took over, and Switch to File Explorer restores exactly the same choices. The same switch is under File Explorer › Switch Between File Explorer and Finder (⌃⌥⌘F)."),
                    .bullets([
                        "Switching to Finder takes effect at once: requests that still reach File Explorer are handed on to Finder.",
                        "Switching to File Explorer reaches each app when it next starts, or at once for folders Finder opens when that option is on.",
                        "A filled folder icon means File Explorer answers; an outlined one means Finder does."
                    ])
                ]),
                HelpSection("Permissions", [
                    .paragraph("Replace Finder… › Permissions… lists every macOS permission your choices need, with its state and a button to its switch in System Settings. Request All brings up each system prompt in turn."),
                    .note("macOS grants permissions one at a time and only by your own hand; no app can switch them on for you.")
                ]),
                HelpSection("What macOS Does Not Allow", [
                    .bullets([
                        "Open and Save dialogs belong to macOS and cannot be replaced; the mini browser stands beside them.",
                        "The Trash icon in the Dock always opens Finder.",
                        "Desktop icons are drawn by Finder and disappear while Finder is quit.",
                        "Finder cannot be removed from macOS and will relaunch whenever a system service requires it.",
                        "Everything applies to your own login session only; other users of the Mac are not affected.",
                        "Inside File Explorer, File › Show in Finder still reveals items in Finder."
                    ])
                ])
            ]
        ),
        HelpTopic(
            id: "shortcuts",
            title: "Keyboard Shortcuts",
            subtitle: "Quick reference for all menu and navigation shortcuts",
            symbol: "keyboard",
            keywords: "hotkey keybinding keys command",
            sections: [
                HelpSection("Tabs & Windows", [
                    .table([
                        ("⌘N", "New Window"),
                        ("⌘T", "New Tab"),
                        ("⌘W", "Close Tab (or window if last tab)"),
                        ("⌘?", "File Explorer Help")
                    ])
                ]),
                HelpSection("Navigation", [
                    .table([
                        ("⌘[ / ⌘]", "Back / Forward"),
                        ("⌘↑", "Up one folder"),
                        ("⇧⌘H", "Go to Home"),
                        ("⌘L", "Focus Address Bar"),
                        ("⌘F", "Focus Search"),
                        ("F5", "Refresh")
                    ])
                ]),
                HelpSection("Files & Views", [
                    .table([
                        ("⇧⌘N", "New Folder"),
                        ("⌘O / Return", "Open selected item"),
                        ("F2", "Rename"),
                        ("Delete", "Move to Trash"),
                        ("⌘C / ⌘X / ⌘V", "Copy / Cut / Paste"),
                        ("⌥⌘C", "Copy as Path"),
                        ("⌘A", "Select All"),
                        ("⌘I", "Properties"),
                        ("⇧⌘E", "Extract / Extract All"),
                        ("⌥⌘T", "Open in Terminal"),
                        ("⌥⌘B", "Toggle Navigation Pane"),
                        ("⌥⇧P", "Toggle Details Pane"),
                        ("⇧⌘.", "Toggle Hidden Items")
                    ])
                ])
            ]
        ),
        HelpTopic(
            id: "privacy-permissions",
            title: "Privacy & Permissions",
            subtitle: "Full Disk Access, folder prompts, and local data",
            symbol: "lock.shield",
            keywords: "security privacy full disk access sandbox",
            sections: [
                HelpSection([
                    .bullets([
                        "File Explorer is not sandboxed so it can manage folders across your Mac. macOS still asks before granting access to Desktop, Documents, Downloads, external drives, and network volumes.",
                        "For protected system locations, grant Full Disk Access in System Settings › Privacy & Security.",
                        "Archive passwords and the home-folder search index stay strictly in memory and are never written to disk.",
                        "Preferences (theme, pinned folders, column widths, and open tabs) are stored locally on your Mac."
                    ])
                ])
            ]
        ),
        HelpTopic(
            id: "troubleshooting",
            title: "Troubleshooting",
            subtitle: "Solutions for common permissions, search, and archive issues",
            symbol: "wrench.and.screwdriver",
            keywords: "error permission denied finder desktop icons fe-rewrite rar4",
            sections: [
                HelpSection("Common Questions", [
                    .table([
                        ("Folder shows \"permission denied\"", "Grant Full Disk Access in System Settings › Privacy & Security, then click Try again."),
                        ("\"Show in Finder\" still opens Finder", "Ensure File Explorer is in /Applications, enable the option in Replace Finder…, check the menu bar switch is on File Explorer, and restart the calling app (or log out and back in). \"Bring folders that Finder opens into File Explorer\" covers apps that always talk to Finder."),
                        ("No mini browser beside a dialog", "Allow File Explorer under Privacy & Security › Accessibility (Replace Finder… › Permissions…) and keep \"stay ready in the background\" on. It appears from the next app switch."),
                        ("I want Finder back for a while", "Click the folder icon in the menu bar and choose Switch to Finder. Switch to File Explorer brings everything back."),
                        ("App does not start at login", "Check System Settings › General › Login Items; macOS may be waiting for approval."),
                        ("Desktop icons disappeared", "\"Quit Finder while File Explorer is running\" is enabled. Untick it in Replace Finder… or click Finder in the Dock."),
                        ("Compress in place says \"left as is\"", "The files could not shrink or are excluded (media, archives, iCloud Drive, hard links, ≥ 4 GB). Originals are untouched."),
                        ("Hidden .fe-rewrite file appeared", "Leftover from an interrupted compression. The original file next to it is intact and the .fe-rewrite file can be deleted."),
                        ("RAR file lists but won't extract", "It is an old-format compressed RAR4 archive, which is not yet supported for extraction.")
                    ])
                ])
            ]
        )
    ]
}
