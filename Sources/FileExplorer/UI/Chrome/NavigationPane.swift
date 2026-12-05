import SwiftUI

/// Left pane: Quick access, user categories, This PC (drives + cloud), lazy folder tree synced with opened folder.
struct NavigationPane: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel

    private var systemLinks: [QuickLink] { model.quickLinks }

    private var treeContext: NavigationTreeContext {
        NavigationTreeContext(
            currentPath: model.currentPath,
            treeRevision: model.treeRevision,
            iconRevision: IconProvider.shared.themeRevision,
            pinnedPaths: model.pinnedLinks.map(\.path)
        )
    }

    var body: some View {
        let context = treeContext
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    CollapsibleSectionHeader(
                        title: "Quick access",
                        collapsed: model.quickAccessCollapsed,
                        onToggle: { withAnimation(.easeInOut(duration: 0.15)) { model.toggleQuickAccess() } }
                    )
                    if !model.quickAccessCollapsed {
                        ForEach(systemLinks, id: \.path) { link in
                            QuickLinkNode(model: model, context: context, link: link, unpinnable: false)
                        }
                        ForEach(model.pinnedLinks, id: \.path) { link in
                            QuickLinkNode(model: model, context: context, link: link, unpinnable: true)
                        }
                    }

                    ForEach(model.categories) { category in
                        CategorySection(model: model, category: category)
                    }
                    Button { _ = model.addCategory() } label: {
                        Label("New category", systemImage: "plus").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).padding(.leading, 10).padding(.top, 4)

                    CollapsibleSectionHeader(
                        title: "This PC",
                        collapsed: model.thisPCCollapsed,
                        onToggle: { withAnimation(.easeInOut(duration: 0.15)) { model.toggleThisPC() } }
                    )
                    if !model.thisPCCollapsed {
                        ForEach(model.drives, id: \.path) { drive in
                            DriveTreeNode(model: model, context: context, drive: drive, detail: capacity(drive))
                        }
                        ForEach(model.cloudRoots, id: \.root) { root in
                            CloudRootNode(model: model, context: context, root: root)
                        }
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 6)
            }
            .background(theme.sidebar)
            .onAppear {
                scrollToOpenedFolder(model.currentPath, proxy: proxy)
            }
            .onChange(of: model.currentPath) { newPath in
                scrollToOpenedFolder(newPath, proxy: proxy)
            }
        }
    }

    private func scrollToOpenedFolder(_ path: String, proxy: ScrollViewProxy) {
        guard path != PathUtils.home else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(path, anchor: .center)
            }
        }
    }

    private func capacity(_ drive: DriveItem) -> String? {
        guard let total = drive.total, let free = drive.free else { return nil }
        return "\(Formatting.capacity(free)) free of \(Formatting.capacity(total))"
    }
}

/// Everything a tree row draws that is not its own item. Tree rows hold the model as a plain
/// reference (for actions) and this value (for drawing), so when the model publishes
/// something the tree does not show (selection, status text, copy progress) SwiftUI sees
/// unchanged inputs and skips every row instead of rebuilding the whole tree.
private struct NavigationTreeContext: Equatable {
    let currentPath: String
    /// Changes when a folder is expanded, collapsed, or its children are (re)loaded.
    let treeRevision: Int
    /// Changes when the icon theme does.
    let iconRevision: Int
    let pinnedPaths: [String]
}

/// Children of an expanded tree node.
private struct TreeChildren: View {
    let model: ExplorerModel
    let context: NavigationTreeContext
    let children: [FileItem]
    let depth: Int

    var body: some View {
        ForEach(children) { child in
            FolderTreeNode(model: model, context: context, item: child, depth: depth)
        }
    }
}

private struct CollapsibleSectionHeader: View {
    @Environment(\.theme) private var theme
    let title: String
    let collapsed: Bool
    let onToggle: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 4) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)

                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)
            }
            .padding(.leading, 6)
            .padding(.trailing, 6)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .background(
                RoundedRectangle(cornerRadius: theme.capped(4))
                    .fill(Color.primary.opacity(hovering ? 0.05 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Row

private struct NavRow: View {
    @Environment(\.theme) private var theme
    /// Used for actions only; the row does not observe it.
    let model: ExplorerModel
    let name: String
    let path: String
    var image: NSImage?
    var symbol: String?
    let depth: Int
    var selected = false
    var detail: String?
    var expandable = false
    var expanded = false
    var onToggle: () -> Void = {}

    @State private var hovering = false
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 4) {
            if expandable {
                Button(action: onToggle) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            } else {
                Color.clear.frame(width: 14, height: 14)
            }

            HStack(spacing: 6) {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: symbol ?? "folder")
                        .foregroundStyle(theme.accent)
                        .frame(width: 16, height: 16)
                }

                Text(name)
                    .font(.system(size: 12))
                    .lineLimit(1)

                Spacer(minLength: 0)

                if let detail, depth == 0 {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { model.navigate(to: path) }
        }
        .padding(.leading, CGFloat(depth) * 12 + 4)
        .padding(.trailing, 6)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: theme.capped(5))
                .fill(dropTargeted ? theme.accent.opacity(0.3)
                      : selected ? theme.accent.opacity(0.18)
                      : Color.primary.opacity(hovering ? 0.07 : 0))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(detail.map { "\(name) — \($0)" } ?? path)
        .dropDestination(for: URL.self, action: { urls, _ in drop(urls) }, isTargeted: { dropTargeted = $0 })
    }

    @MainActor
    private func drop(_ urls: [URL]) -> Bool {
        let sources = urls.filter(\.isFileURL).map(\.path)
        guard !sources.isEmpty else { return false }
        let isCopy = DropHelper.isCopyModifier()
        let op = model.dropOperation(sources: sources, destination: path, copyModifier: isCopy)
        guard model.canAccept(sources: sources, destination: path, op: op) else { return false }
        model.performTransfer(sources, to: path, op: op)
        return true
    }
}

// MARK: - Drive Tree Node (This PC)

private struct DriveTreeNode: View {
    let model: ExplorerModel
    let context: NavigationTreeContext
    let drive: DriveItem
    let detail: String?

    var body: some View {
        let path = drive.path
        let isExpanded = model.isTreeExpanded(path)
        let children = model.treeChildren[path]
        VStack(alignment: .leading, spacing: 0) {
            NavRow(
                model: model,
                name: drive.name,
                path: path,
                image: IconProvider.shared.icon(forVolume: path),
                symbol: nil,
                depth: 0,
                selected: context.currentPath == path,
                detail: detail,
                expandable: children?.isEmpty != true,
                expanded: isExpanded,
                onToggle: { model.toggleTreeExpanded(path) }
            )
            .id(path)
            .contextMenu {
                Button("Open in new tab") { model.openInNewTab(path) }
                Button("Open in new window") { WindowRegistry.shared.open([path]) }
                Divider()
                Button("Copy path") { SystemActions.copyText(path) }
                Button("Open in Terminal") { SystemActions.openInTerminal(path) }
            }

            if isExpanded, let children {
                TreeChildren(model: model, context: context, children: children, depth: 1)
            }
        }
        .onAppear {
            if isExpanded && children == nil {
                model.loadTreeChildren(for: path)
            }
        }
    }
}

// MARK: - Folder Tree Node (Recursive)

private struct FolderTreeNode: View {
    let model: ExplorerModel
    let context: NavigationTreeContext
    let item: FileItem
    let depth: Int

    var body: some View {
        let path = item.path
        let isExpanded = model.isTreeExpanded(path)
        let children = model.treeChildren[path]
        VStack(alignment: .leading, spacing: 0) {
            NavRow(
                model: model,
                name: item.name,
                path: path,
                image: isExpanded ? IconProvider.shared.folderOpenIcon : IconProvider.shared.folderIcon,
                symbol: nil,
                depth: depth,
                selected: context.currentPath == path,
                expandable: children?.isEmpty != true,
                expanded: isExpanded,
                onToggle: { model.toggleTreeExpanded(path) }
            )
            .id(path)
            .contextMenu {
                Button("Open in new tab") { model.openInNewTab(path) }
                Button("Open in new window") { WindowRegistry.shared.open([path]) }
                Divider()
                if !context.pinnedPaths.contains(path) && path != PathUtils.home {
                    Button("Pin to Quick access") { model.pin(path) }
                }
                Divider()
                Button("Copy path") { SystemActions.copyText(path) }
                Button("Open in Terminal") { SystemActions.openInTerminal(path) }
            }

            if isExpanded, let children {
                TreeChildren(model: model, context: context, children: children, depth: depth + 1)
            }
        }
        .onAppear {
            if isExpanded && children == nil {
                model.loadTreeChildren(for: path)
            }
        }
    }
}

// MARK: - Quick Link Node

private struct QuickLinkNode: View {
    let model: ExplorerModel
    let context: NavigationTreeContext
    let link: QuickLink
    let unpinnable: Bool

    var body: some View {
        let path = link.path
        let isFolder = path != PathUtils.home
        let isExpanded = isFolder && model.isTreeExpanded(path)
        let children = isFolder ? model.treeChildren[path] : nil
        VStack(alignment: .leading, spacing: 0) {
            NavRow(
                model: model,
                name: link.name,
                path: path,
                image: IconProvider.shared.quickLinkIcon(link),
                symbol: nil,
                depth: 0,
                selected: context.currentPath == path,
                expandable: isFolder && children?.isEmpty != true,
                expanded: isExpanded,
                onToggle: { model.toggleTreeExpanded(path) }
            )
            .id("qa:" + path)
            .contextMenu {
                Button("Open in new tab") { model.openInNewTab(path) }
                Button("Open in new window") { WindowRegistry.shared.open([path]) }
                Divider()
                if unpinnable {
                    Button("Unpin from Quick access") { model.unpin(path) }
                } else if !context.pinnedPaths.contains(path) && path != PathUtils.home {
                    Button("Pin to Quick access") { model.pin(path) }
                }
                if isFolder {
                    Divider()
                    Button("Copy path") { SystemActions.copyText(path) }
                    Button("Open in Terminal") { SystemActions.openInTerminal(path) }
                }
            }

            if isExpanded, let children {
                TreeChildren(model: model, context: context, children: children, depth: 1)
            }
        }
        .onAppear {
            if isExpanded && children == nil {
                model.loadTreeChildren(for: path)
            }
        }
    }
}

// MARK: - Cloud Root Node

private struct CloudRootNode: View {
    let model: ExplorerModel
    let context: NavigationTreeContext
    let root: CloudRoot

    var body: some View {
        let path = root.root
        let isExpanded = model.isTreeExpanded(path)
        let children = model.treeChildren[path]
        VStack(alignment: .leading, spacing: 0) {
            NavRow(
                model: model,
                name: root.label,
                path: path,
                image: nil,
                symbol: "cloud",
                depth: 0,
                selected: context.currentPath == path,
                expandable: children?.isEmpty != true,
                expanded: isExpanded,
                onToggle: { model.toggleTreeExpanded(path) }
            )
            .id("cloud:" + path)
            .contextMenu {
                Button("Open in new tab") { model.openInNewTab(path) }
                Button("Open in new window") { WindowRegistry.shared.open([path]) }
                Divider()
                if !context.pinnedPaths.contains(path) {
                    Button("Pin to Quick access") { model.pin(path) }
                }
                Divider()
                Button("Copy path") { SystemActions.copyText(path) }
                Button("Open in Terminal") { SystemActions.openInTerminal(path) }
            }

            if isExpanded, let children {
                TreeChildren(model: model, context: context, children: children, depth: 1)
            }
        }
        .onAppear {
            if isExpanded && children == nil {
                model.loadTreeChildren(for: path)
            }
        }
    }
}

// MARK: - Category

private struct CategorySection: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel
    let category: SidebarCategory

    @State private var name = ""
    @State private var dropTargeted = false
    @FocusState private var nameFocused: Bool

    private var renaming: Bool { model.renamingCategoryID == category.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button { model.toggleCategory(category.id) } label: {
                    Image(systemName: category.collapsed ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain).frame(width: 14)

                if renaming {
                    TextField("Category", text: $name)
                        .textFieldStyle(.roundedBorder).font(.system(size: 11))
                        .focused($nameFocused)
                        .onSubmit(commit)
                        .onExitCommand { model.renamingCategoryID = nil }
                        .onAppear { name = category.name; nameFocused = true }
                } else {
                    Text(category.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 6).padding(.top, 10).padding(.bottom, 2)
            .background(RoundedRectangle(cornerRadius: theme.capped(5)).fill(dropTargeted ? theme.accent.opacity(0.25) : .clear))
            .contextMenu {
                Button("Rename") { model.renamingCategoryID = category.id }
                Button("Delete category", role: .destructive) { model.deleteCategory(category.id) }
            }
            .dropDestination(for: URL.self, action: { urls, _ in
                let paths = urls.filter(\.isFileURL).map(\.path)
                guard !paths.isEmpty else { return false }
                model.addToCategory(category.id, paths: paths)
                return true
            }, isTargeted: { dropTargeted = $0 })

            if !category.collapsed {
                ForEach(category.paths, id: \.self) { path in
                    NavRow(model: model, name: PathUtils.basename(path), path: path, image: IconProvider.shared.folderIcon,
                           symbol: nil, depth: 0, selected: model.currentPath == path)
                        .contextMenu {
                            Button("Remove from category") { model.removeFromCategory(category.id, path: path) }
                        }
                }
            }
        }
    }

    private func commit() {
        model.renameCategory(category.id, to: name)
        model.renamingCategoryID = nil
    }
}
