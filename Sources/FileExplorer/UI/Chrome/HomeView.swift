import SwiftUI

/// The "Home" page, like Windows 11 Explorer's start view: Quick access tiles, then Recent / categories.
struct HomeView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel
    @State private var tab = "recent"
    @State private var recentItems: [FileItem] = []

    private var links: [QuickLink] { model.quickLinks + model.pinnedLinks + [model.trashLink] }
    private var drives: [DriveItem] { model.visibleNewTabDrives }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Quick access").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if !model.isDonationSupporter {
                        Button {
                            model.isDonatePresented = true
                        } label: {
                            Label("Support File Explorer", systemImage: "heart")
                                .font(.system(size: 11))
                                .foregroundStyle(theme.accent)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 8)
                        .help("Donate to remove reminders")
                    }
                    drivesOptionMenu(label: "New tab options", symbol: "slider.horizontal.3")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(links, id: \.path) { link in
                        Button { model.navigate(to: link.path) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: link.icon == .trash ? (model.isTrashEmpty ? "trash" : "trash.fill") : link.icon.symbol)
                                    .font(.system(size: 20))
                                    .foregroundStyle(theme.accent)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(link.name).font(.system(size: 12)).lineLimit(1)
                                    if link.icon == .trash {
                                        Text(model.isTrashEmpty ? "Empty" : "\(model.trashItemCount) item\(model.trashItemCount == 1 ? "" : "s")")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: theme.capped(8)).fill(Color.primary.opacity(0.05)))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Open") { model.navigate(to: link.path) }
                            Button("Open in new tab") { model.openInNewTab(link.path) }
                            Button("Open in new window") { WindowRegistry.shared.open([link.path]) }
                            if link.icon == .trash {
                                Divider()
                                Button("Empty Trash…") { model.emptyTrash() }.disabled(model.isTrashEmpty)
                            }
                            if link.path != PathUtils.home {
                                Divider()
                                Button("Copy as path") { model.copyPaths([link.path]) }
                                Button("Show in Finder") { model.revealInFinder(link.path) }
                                Button("Open in Terminal") { model.openTerminal(at: link.path) }
                                Divider()
                                Button("Properties") { model.showProperties(link.path) }
                            }
                        }
                    }
                }

                if model.newTabDrives != .hidden {
                    HStack {
                        Text("Drives & volumes").font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Button {
                            model.isCloudDrivePresented = true
                        } label: {
                            Label("Mount Cloud Drive", systemImage: "icloud")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                        .padding(.trailing, 8)
                        drivesOptionMenu(label: model.newTabDrives.title, symbol: nil)
                    }
                    if drives.isEmpty && model.mountedCloudDrives.isEmpty {
                        Text("No mounted drives or volumes.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], alignment: .leading, spacing: 10) {
                            ForEach(drives, id: \.path) { drive in
                                DriveTile(model: model, drive: drive)
                            }
                            ForEach(model.mountedCloudDrives) { mount in
                                CloudDriveTile(model: model, mount: mount)
                            }
                        }
                    }
                }

                Picker("", selection: $tab) {
                    Text("Recent").tag("recent")
                    ForEach(model.categories) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)

                if tab == "recent" {
                    list(of: recentItems, removable: true)
                    if !recentItems.isEmpty {
                        Button("Clear recent") { model.clearRecents() }.controlSize(.small)
                    }
                } else if let category = model.categories.first(where: { $0.id == tab }) {
                    CategoryItems(model: model, paths: category.paths)
                }
            }
            .padding(20)
        }
        .task(id: model.recents) { recentItems = await model.resolve(model.recents) }
    }

    private func drivesOptionMenu(label: String, symbol: String?) -> some View {
        Menu {
            Text("Drives & volumes in New Tab")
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
        } label: {
            if let symbol {
                Label(label, systemImage: symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Change which drives and volumes appear in New Tab")
    }

    @ViewBuilder
    private func list(of items: [FileItem], removable: Bool) -> some View {
        if items.isEmpty {
            Text("No recent items").font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            VStack(spacing: 0) {
                ForEach(items) { item in
                    HomeRow(model: model, item: item, removable: removable)
                }
            }
        }
    }
}

private struct CategoryItems: View {
    @ObservedObject var model: ExplorerModel
    let paths: [String]
    @State private var items: [FileItem] = []

    var body: some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                Text("Drag folders onto this category in the navigation pane.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(items) { HomeRow(model: model, item: $0, removable: false) }
        }
        .task(id: paths) { items = await model.resolve(paths) }
    }
}

private struct HomeRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel
    let item: FileItem
    let removable: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: IconProvider.shared.listIcon(for: item)).resizable().frame(width: 18, height: 18)
            Text(item.name).font(.system(size: 12)).lineLimit(1)
            Text(Formatting.abbreviatingHome(PathUtils.parent(item.path), home: model.homeDir))
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            Text(Formatting.dateTime(item.modified)).font(.system(size: 11)).foregroundStyle(.secondary)
            if removable {
                Button { model.removeRecent(item.path) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).opacity(hovering ? 0.8 : 0).help("Remove from Recent")
            }
        }
        .padding(.horizontal, 8).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: theme.capped(5)).fill(Color.primary.opacity(hovering ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { model.openItem(item) }
        .contextMenu {
            Button("Open") { model.openItem(item) }
            Button("Show in Finder") { model.revealInFinder(item.path) }
        }
    }
}

private struct DriveTile: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel
    let drive: DriveItem
    @State private var hovering = false

    private var usage: (fraction: Double, summary: String)? {
        guard let total = drive.total, total > 0, let free = drive.free else { return nil }
        let used = max(0, total - free)
        let fraction = min(1, max(0, Double(used) / Double(total)))
        return (fraction, "\(Formatting.capacity(free)) free of \(Formatting.capacity(total))")
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: IconProvider.shared.icon(forVolume: drive.path))
                .resizable()
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(drive.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)

                if let usage {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.primary.opacity(0.12))
                            RoundedRectangle(cornerRadius: 2)
                                .fill(usage.fraction > 0.9 ? Color.red : theme.accent)
                                .frame(width: max(2, geo.size.width * usage.fraction))
                        }
                    }
                    .frame(height: 4)

                    Text(usage.summary)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(drive.path)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 0)

            if drive.isEjectable {
                Button {
                    model.eject(drive.path)
                } label: {
                    Image(systemName: "eject")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0.45)
                .help("Eject \(drive.name)")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: theme.capped(8)).fill(Color.primary.opacity(hovering ? 0.09 : 0.05)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.navigate(to: drive.path) }
        .contextMenu {
            Button("Open") { model.navigate(to: drive.path) }
            Button("Open in new tab") { model.openInNewTab(drive.path) }
            Button("Open in new window") { WindowRegistry.shared.open([drive.path]) }
            if drive.isEjectable {
                Divider()
                Button("Eject") { model.eject(drive.path) }
            }
            Divider()
            if !drive.isRoot {
                let pinned = model.isPinned(drive.path)
                Button(pinned ? "Unpin from Quick access" : "Pin to Quick access") {
                    pinned ? model.unpin(drive.path) : model.pin(drive.path, name: drive.name)
                }
            }
            Button("Copy as path") { SystemActions.copyText(drive.path) }
            Button("Show in Finder") { model.revealInFinder(drive.path) }
            Button("Open in Terminal") { model.openTerminal(at: drive.path) }
            Divider()
            Button("Properties") { model.showProperties(drive.path) }
        }
    }
}

private struct CloudDriveTile: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel
    let mount: CloudMount
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: mount.provider.symbol)
                .font(.system(size: 24))
                .foregroundStyle(theme.accent)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(mount.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(mount.accountEmail.isEmpty ? mount.provider.displayName : mount.accountEmail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                model.toggleCloudMount(mount)
            } label: {
                Image(systemName: "eject")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0.45)
            .help("Unmount \(mount.displayName)")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: theme.capped(8)).fill(Color.primary.opacity(hovering ? 0.09 : 0.05)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.openCloudDrive(mount) }
        .contextMenu {
            Button("Open") { model.openCloudDrive(mount) }
            Button("Open in new tab") { model.openInNewTab(mount.rootPath) }
            Button("Open on \(mount.provider.displayName)") { model.openCloudOnWeb(mount.rootPath) }
            Divider()
            Button("Unmount") { model.toggleCloudMount(mount) }
            Button("Disconnect…") { model.removeCloudMount(mount) }
        }
    }
}
