import AppKit
import SwiftUI

/// Left pane: Quick access, user categories, This PC (drives + cloud), and expandable folder tree.
///
/// Backed by a recycled `NSTableView` with pre-rasterized bitmap icons and a single tracking area,
/// keeping scrolling smooth even when thousands of folders are expanded.
struct NavigationPane: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel

    var body: some View {
        NavigationTreeView(model: model)
            .background(theme.sidebar)
    }
}

private struct NavigationTreeView: NSViewRepresentable {
    @ObservedObject var model: ExplorerModel

    func makeCoordinator() -> NavigationTreeController {
        NavigationTreeController(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.sync()
    }
}

// MARK: - Flattened Tree Model

private enum NavEntry {
    case sectionHeader(id: String, title: String, collapsed: Bool, kind: SectionKind)
    case categoryHeader(category: SidebarCategory, renaming: Bool)
    case newCategoryButton
    case node(NavNode)

    enum SectionKind { case quickAccess, thisPC }

    var height: CGFloat {
        switch self {
        case .sectionHeader, .categoryHeader: return 28
        case .newCategoryButton: return 24
        case .node: return 26
        }
    }

    var path: String? {
        if case .node(let node) = self { return node.path }
        return nil
    }

    var isTreeNode: Bool {
        if case .node(let node) = self {
            switch node.kind {
            case .folder, .drive, .cloudRoot, .cloudMount: return true
            case .quickLink, .categoryItem: return false
            }
        }
        return false
    }
}

private struct NavNode {
    enum Kind {
        case quickLink(QuickLink, unpinnable: Bool)
        case categoryItem(categoryID: String)
        case drive(DriveItem)
        case cloudRoot(CloudRoot)
        case cloudMount(CloudMount)
        case folder
    }

    let id: String
    let name: String
    let path: String
    let depth: Int
    let expandable: Bool
    let isExpanded: Bool
    let kind: Kind
    let detail: String?
    let tooltip: String
}

private struct NavStructureKey: Equatable {
    let quickAccessCollapsed: Bool
    let thisPCCollapsed: Bool
    let quickLinks: [QuickLink]
    let pinnedLinks: [QuickLink]
    let isTrashEmpty: Bool
    let categories: [SidebarCategory]
    let drives: [DriveItem]
    let cloudRoots: [CloudRoot]
    let cloudMounts: [CloudMount]
    let treeRevision: Int
    let renamingCategoryID: String?
}

// MARK: - Table View

@MainActor
private final class NavTableView: NSTableView {
    var onRowClick: ((Int) -> Void)?
    var contextMenuProvider: ((NSEvent) -> NSMenu?)?
    var onHoverRowChanged: ((Int?) -> Void)?
    var onDraggingExited: (() -> Void)?

    private var hoverTrackingArea: NSTrackingArea?
    private(set) var hoveredRow: Int?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(atWindowPoint: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredRow(nil)
    }

    func refreshHoverFromCurrentMouse() {
        guard let window, window.isKeyWindow else {
            setHoveredRow(nil)
            return
        }
        updateHover(atWindowPoint: window.mouseLocationOutsideOfEventStream)
    }

    private func updateHover(atWindowPoint windowPoint: NSPoint) {
        let local = convert(windowPoint, from: nil)
        guard visibleRect.contains(local) else {
            setHoveredRow(nil)
            return
        }
        let row = row(at: local)
        setHoveredRow(row >= 0 ? row : nil)
    }

    func setHoveredRow(_ newRow: Int?) {
        guard newRow != hoveredRow else { return }
        let oldRow = hoveredRow
        hoveredRow = newRow
        if let oldRow, let view = rowView(atRow: oldRow, makeIfNecessary: false) as? NavTableRowView {
            view.isHovered = false
        }
        if let newRow, let view = rowView(atRow: newRow, makeIfNecessary: false) as? NavTableRowView {
            view.isHovered = true
        }
        onHoverRowChanged?(newRow)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = hitTest(point)
        if hit is NSButton || hit is NSTextView || (hit as? NSTextField)?.isEditable == true {
            super.mouseDown(with: event)
            return
        }
        let clickedRow = row(at: point)
        if clickedRow >= 0 {
            onRowClick?(clickedRow)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?(event)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        onDraggingExited?()
    }
}

// MARK: - Row & Cell Views

private final class NavTableRowView: NSTableRowView {
    static let reuseID = NSUserInterfaceItemIdentifier("fe.nav.row")

    var isHovered = false {
        didSet { if oldValue != isHovered { needsDisplay = true } }
    }
    var isCurrentPath = false {
        didSet { if oldValue != isCurrentPath { needsDisplay = true } }
    }
    var isDropTarget = false {
        didSet { if oldValue != isDropTarget { needsDisplay = true } }
    }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        isCurrentPath = false
        isDropTarget = false
    }

    override func drawBackground(in dirtyRect: NSRect) {
        let color: NSColor?
        if isDropTarget {
            color = ThemeManager.style.accentColor.withAlphaComponent(0.30)
        } else if isCurrentPath {
            color = ThemeManager.style.accentColor.withAlphaComponent(0.18)
        } else if isHovered {
            color = NSColor.labelColor.withAlphaComponent(0.07)
        } else {
            color = nil
        }

        guard let color else { return }
        let rect = bounds.insetBy(dx: 6, dy: 1)
        let radius = ThemeManager.style.capped(5)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        color.setFill()
        path.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}

private enum NavGlyphs {
    static let chevronRight: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        return NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
    }()

    static let chevronDown: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        return NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
    }()

    static let plusSymbol: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        return NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
    }()

    static let cloudBase: NSImage? = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        return NSImage(systemSymbolName: "cloud", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
    }()
}

private final class NavItemCellView: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("fe.nav.item")

    let chevronButton = NSButton()
    let iconView = NSImageView()
    let nameField = NSTextField(labelWithString: "")
    let detailField = NSTextField(labelWithString: "")
    private var leadingConstraint: NSLayoutConstraint!

    var onToggle: (() -> Void)?
    var tooltipText: String?
    private lazy var lazyToolTip = LazyToolTip(for: self) { [weak self] in self?.tooltipText }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id

        chevronButton.isBordered = false
        chevronButton.bezelStyle = .regularSquare
        chevronButton.title = ""
        chevronButton.imagePosition = .imageOnly
        chevronButton.contentTintColor = .secondaryLabelColor
        chevronButton.target = self
        chevronButton.action = #selector(togglePressed)

        iconView.imageScaling = .scaleProportionallyDown

        nameField.font = .systemFont(ofSize: 12)
        nameField.textColor = .labelColor
        nameField.lineBreakMode = .byTruncatingTail
        nameField.cell?.usesSingleLineMode = true
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailField.font = .systemFont(ofSize: 10)
        detailField.textColor = .tertiaryLabelColor
        detailField.lineBreakMode = .byTruncatingTail
        detailField.cell?.usesSingleLineMode = true
        detailField.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detailField.setContentHuggingPriority(.required, for: .horizontal)

        [chevronButton, iconView, nameField, detailField].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }

        leadingConstraint = chevronButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        NSLayoutConstraint.activate([
            leadingConstraint,
            chevronButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronButton.widthAnchor.constraint(equalToConstant: 14),
            chevronButton.heightAnchor.constraint(equalToConstant: 14),

            iconView.leadingAnchor.constraint(equalTo: chevronButton.trailingAnchor, constant: 4),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            nameField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            nameField.centerYAnchor.constraint(equalTo: centerYAnchor),

            detailField.leadingAnchor.constraint(greaterThanOrEqualTo: nameField.trailingAnchor, constant: 6),
            detailField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            detailField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        let nameTrailing = nameField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12)
        nameTrailing.priority = .defaultHigh
        nameTrailing.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        lazyToolTip.refresh()
    }

    func configure(node: NavNode, icon: NSImage?, tintColor: NSColor?, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        self.tooltipText = node.tooltip

        let desiredLeading = CGFloat(node.depth) * 12 + 10
        if leadingConstraint.constant != desiredLeading {
            leadingConstraint.constant = desiredLeading
        }

        chevronButton.isHidden = !node.expandable
        if node.expandable {
            chevronButton.image = node.isExpanded ? NavGlyphs.chevronDown : NavGlyphs.chevronRight
        }

        iconView.image = icon
        iconView.contentTintColor = tintColor

        if nameField.stringValue != node.name {
            nameField.stringValue = node.name
        }

        if let detail = node.detail, node.depth == 0 {
            detailField.isHidden = false
            if detailField.stringValue != detail { detailField.stringValue = detail }
        } else {
            detailField.isHidden = true
        }
    }

    @objc private func togglePressed() {
        onToggle?()
    }
}

private final class NavSectionCellView: NSTableCellView, NSTextFieldDelegate {
    static let id = NSUserInterfaceItemIdentifier("fe.nav.section")

    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private var iconLeadingConstraint: NSLayoutConstraint!

    var onCommitRename: ((String) -> Void)?
    var onCancelRename: (() -> Void)?
    private var isRenaming = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .secondaryLabelColor

        titleField.font = .systemFont(ofSize: 11, weight: .semibold)
        titleField.textColor = .secondaryLabelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.delegate = self

        [iconView, titleField].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }

        iconLeadingConstraint = iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12)
        NSLayoutConstraint.activate([
            iconLeadingConstraint,
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            titleField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configureHeader(title: String, collapsed: Bool, renaming: Bool, onCommit: ((String) -> Void)? = nil, onCancel: (() -> Void)? = nil) {
        self.onCommitRename = onCommit
        self.onCancelRename = onCancel
        iconLeadingConstraint.constant = 12
        iconView.image = collapsed ? NavGlyphs.chevronRight : NavGlyphs.chevronDown
        titleField.font = .systemFont(ofSize: 11, weight: .semibold)

        if renaming {
            titleField.isEditable = true
            titleField.isSelectable = true
            titleField.isBezeled = true
            titleField.bezelStyle = .roundedBezel
            titleField.drawsBackground = true
            titleField.textColor = .labelColor
            if !isRenaming {
                titleField.stringValue = title
                isRenaming = true
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isRenaming else { return }
                    self.window?.makeFirstResponder(self.titleField)
                    self.titleField.currentEditor()?.selectAll(nil)
                }
            }
        } else {
            isRenaming = false
            titleField.isEditable = false
            titleField.isSelectable = false
            titleField.isBezeled = false
            titleField.drawsBackground = false
            titleField.textColor = .secondaryLabelColor
            if titleField.stringValue != title { titleField.stringValue = title }
        }
    }

    func configureNewCategoryButton() {
        isRenaming = false
        onCommitRename = nil
        onCancelRename = nil
        iconLeadingConstraint.constant = 16
        iconView.image = NavGlyphs.plusSymbol
        titleField.isEditable = false
        titleField.isBezeled = false
        titleField.drawsBackground = false
        titleField.font = .systemFont(ofSize: 11)
        titleField.textColor = .secondaryLabelColor
        titleField.stringValue = "New category"
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            isRenaming = false
            onCommitRename?(titleField.stringValue)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            isRenaming = false
            onCancelRename?()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard isRenaming else { return }
        isRenaming = false
        onCommitRename?(titleField.stringValue)
    }
}

// MARK: - Controller

@MainActor
private final class NavigationTreeController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let model: ExplorerModel
    let scrollView = NSScrollView()
    private let tableView = NavTableView()

    private var entries: [NavEntry] = []
    private var lastStructure: NavStructureKey?
    private var lastIconRevision = -1
    private var lastCurrentPath = ""
    private var lastTheme: AppThemeID?
    private var pendingScrollPath: String?
    private var suppressNextScrollSync = false
    private var dropTargetRow: Int?
    private var boundsObserver: NSObjectProtocol?

    init(model: ExplorerModel) {
        self.model = model
        super.init()

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("nav"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowSizeStyle = .custom
        tableView.intercellSpacing = .zero
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.style = .plain
        tableView.focusRingType = .none
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: false)

        tableView.onRowClick = { [weak self] row in self?.handleRowClick(row) }
        tableView.contextMenuProvider = { [weak self] event in self?.contextMenu(for: event) }
        tableView.onDraggingExited = { [weak self] in self?.setDropTargetRow(nil) }

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.contentView.postsBoundsChangedNotifications = true

        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tableView.refreshHoverFromCurrentMouse()
            }
        }

        if model.currentPath != PathUtils.home {
            pendingScrollPath = model.currentPath
        }
        sync()
    }

    deinit {
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
    }

    // MARK: Sync

    func sync() {
        let structure = NavStructureKey(
            quickAccessCollapsed: model.quickAccessCollapsed,
            thisPCCollapsed: model.thisPCCollapsed,
            quickLinks: model.quickLinks,
            pinnedLinks: model.pinnedLinks,
            isTrashEmpty: model.isTrashEmpty,
            categories: model.categories,
            drives: model.drives,
            cloudRoots: model.cloudRoots,
            cloudMounts: model.mountedCloudDrives,
            treeRevision: model.treeRevision,
            renamingCategoryID: model.renamingCategoryID
        )

        let iconRev = IconProvider.shared.themeRevision
        let theme = model.theme
        let pathChanged = model.currentPath != lastCurrentPath
        if pathChanged {
            lastCurrentPath = model.currentPath
            if suppressNextScrollSync {
                suppressNextScrollSync = false
                pendingScrollPath = nil
            } else if model.currentPath != PathUtils.home {
                pendingScrollPath = model.currentPath
            } else {
                pendingScrollPath = nil
            }
        }

        let structureChanged = structure != lastStructure
        let appearanceChanged = iconRev != lastIconRevision || theme != lastTheme

        if structureChanged || appearanceChanged {
            if structureChanged {
                lastStructure = structure
                entries = buildEntries()
            }
            lastIconRevision = iconRev
            lastTheme = theme
            tableView.reloadData()
        } else if pathChanged {
            updateVisibleSelectionHighlight()
        }

        performPendingScrollIfReady()
    }

    private func buildEntries() -> [NavEntry] {
        var result: [NavEntry] = []
        result.reserveCapacity(64)

        result.append(.sectionHeader(id: "sec:qa", title: "Quick access", collapsed: model.quickAccessCollapsed, kind: .quickAccess))
        if !model.quickAccessCollapsed {
            for link in model.quickLinks {
                appendQuickLink(link, unpinnable: false, to: &result)
            }
            for link in model.pinnedLinks {
                appendQuickLink(link, unpinnable: true, to: &result)
            }
            appendQuickLink(model.trashLink, unpinnable: false, to: &result)
        }

        for category in model.categories {
            result.append(.categoryHeader(category: category, renaming: model.renamingCategoryID == category.id))
            if !category.collapsed {
                for path in category.paths {
                    let name = PathUtils.basename(path)
                    let node = NavNode(
                        id: "cat:\(category.id):\(path)",
                        name: name,
                        path: path,
                        depth: 0,
                        expandable: false,
                        isExpanded: false,
                        kind: .categoryItem(categoryID: category.id),
                        detail: nil,
                        tooltip: path
                    )
                    result.append(.node(node))
                }
            }
        }

        result.append(.newCategoryButton)

        result.append(.sectionHeader(id: "sec:pc", title: "This PC", collapsed: model.thisPCCollapsed, kind: .thisPC))
        if !model.thisPCCollapsed {
            for drive in model.drives {
                let path = drive.path
                let isExpanded = model.isTreeExpanded(path)
                let children = model.treeChildren[path]
                let detail = capacity(drive)
                let tooltip = detail.map { "\(drive.name) — \($0)" } ?? path
                let node = NavNode(
                    id: path,
                    name: drive.name,
                    path: path,
                    depth: 0,
                    expandable: children?.isEmpty != true,
                    isExpanded: isExpanded,
                    kind: .drive(drive),
                    detail: detail,
                    tooltip: tooltip
                )
                result.append(.node(node))
                if isExpanded {
                    appendChildren(of: path, depth: 1, children: children, to: &result)
                }
            }

            for root in model.cloudRoots {
                let path = root.root
                let isExpanded = model.isTreeExpanded(path)
                let children = model.treeChildren[path]
                let node = NavNode(
                    id: "cloud:" + path,
                    name: root.label,
                    path: path,
                    depth: 0,
                    expandable: children?.isEmpty != true,
                    isExpanded: isExpanded,
                    kind: .cloudRoot(root),
                    detail: nil,
                    tooltip: path
                )
                result.append(.node(node))
                if isExpanded {
                    appendChildren(of: path, depth: 1, children: children, to: &result)
                }
            }

            for mount in model.mountedCloudDrives {
                let path = mount.rootPath
                let isExpanded = model.isTreeExpanded(path)
                let children = model.treeChildren[path]
                let node = NavNode(
                    id: "cloudmount:" + mount.id,
                    name: mount.displayName,
                    path: path,
                    depth: 0,
                    expandable: children?.isEmpty != true,
                    isExpanded: isExpanded,
                    kind: .cloudMount(mount),
                    detail: nil,
                    tooltip: mount.accountEmail.isEmpty ? mount.displayName : "\(mount.displayName) — \(mount.accountEmail)"
                )
                result.append(.node(node))
                if isExpanded {
                    appendChildren(of: path, depth: 1, children: children, to: &result)
                }
            }
        }

        return result
    }

    private func appendQuickLink(_ link: QuickLink, unpinnable: Bool, to result: inout [NavEntry]) {
        let path = link.path
        let isTrash = link.icon == .trash
        let isFolder = path != PathUtils.home && !isTrash
        let isExpanded = isFolder && model.isTreeExpanded(path)
        let children = isFolder ? model.treeChildren[path] : nil
        let trashDetail: String? = isTrash ? (model.isTrashEmpty ? nil : "\(model.trashItemCount)") : nil
        let trashTooltip: String = isTrash
            ? (model.isTrashEmpty ? "Trash — Empty" : "Trash — \(model.trashItemCount) item\(model.trashItemCount == 1 ? "" : "s")")
            : path
        let node = NavNode(
            id: "qa:" + path,
            name: link.name,
            path: path,
            depth: 0,
            expandable: isFolder && children?.isEmpty != true,
            isExpanded: isExpanded,
            kind: .quickLink(link, unpinnable: unpinnable),
            detail: trashDetail,
            tooltip: trashTooltip
        )
        result.append(.node(node))
        if isExpanded {
            appendChildren(of: path, depth: 1, children: children, to: &result)
        }
    }

    private func appendChildren(of path: String, depth: Int, children: [FileItem]?, to result: inout [NavEntry]) {
        guard depth < 64 else { return }
        guard let children else {
            model.loadTreeChildren(for: path)
            return
        }
        for child in children {
            let childPath = child.path
            let isExpanded = model.isTreeExpanded(childPath)
            let grandChildren = model.treeChildren[childPath]
            let node = NavNode(
                id: childPath,
                name: child.name,
                path: childPath,
                depth: depth,
                expandable: grandChildren?.isEmpty != true,
                isExpanded: isExpanded,
                kind: .folder,
                detail: nil,
                tooltip: childPath
            )
            result.append(.node(node))
            if isExpanded {
                appendChildren(of: childPath, depth: depth + 1, children: grandChildren, to: &result)
            }
        }
    }

    private func capacity(_ drive: DriveItem) -> String? {
        guard let total = drive.total, let free = drive.free else { return nil }
        return "\(Formatting.capacity(free)) free of \(Formatting.capacity(total))"
    }

    private func updateVisibleSelectionHighlight() {
        let range = tableView.rows(in: tableView.visibleRect)
        guard range.length > 0 else { return }
        let current = model.currentPath
        for row in range.location..<(range.location + range.length) {
            guard row < entries.count,
                  let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) as? NavTableRowView else { continue }
            rowView.isCurrentPath = entries[row].path == current
        }
    }

    private func performPendingScrollIfReady() {
        guard let target = pendingScrollPath else { return }
        // Prefer the folder/drive/cloud tree node; fall back to Quick access / category item.
        let matchIndex = entries.firstIndex(where: { $0.isTreeNode && $0.path == target })
            ?? entries.firstIndex(where: { $0.path == target })
        guard let row = matchIndex else { return }
        pendingScrollPath = nil

        let rowRect = tableView.rect(ofRow: row)
        let visible = scrollView.contentView.documentVisibleRect
        if !visible.contains(rowRect) {
            let targetY = max(0, rowRect.midY - visible.height / 2)
            let maxScrollY = max(0, tableView.bounds.height - visible.height)
            let clampedY = min(targetY, maxScrollY)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: clampedY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    // MARK: NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    // MARK: NSTableViewDelegate

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        entries[row].height
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = (tableView.makeView(withIdentifier: NavTableRowView.reuseID, owner: self) as? NavTableRowView)
            ?? NavTableRowView()
        view.identifier = NavTableRowView.reuseID
        view.isHovered = (row == self.tableView.hoveredRow)
        view.isCurrentPath = entries[row].path == model.currentPath
        view.isDropTarget = (row == dropTargetRow)
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        switch entry {
        case .sectionHeader(_, let title, let collapsed, _):
            let cell = makeSectionCell()
            cell.configureHeader(title: title, collapsed: collapsed, renaming: false)
            return cell

        case .categoryHeader(let category, let renaming):
            let cell = makeSectionCell()
            cell.configureHeader(
                title: category.name,
                collapsed: category.collapsed,
                renaming: renaming,
                onCommit: { [weak self] newName in
                    guard let self else { return }
                    self.model.renameCategory(category.id, to: newName)
                    self.model.renamingCategoryID = nil
                },
                onCancel: { [weak self] in
                    self?.model.renamingCategoryID = nil
                }
            )
            return cell

        case .newCategoryButton:
            let cell = makeSectionCell()
            cell.configureNewCategoryButton()
            return cell

        case .node(let node):
            let cell = makeItemCell()
            let (icon, tint) = iconAndTint(for: node)
            cell.configure(node: node, icon: icon, tintColor: tint) { [weak self] in
                self?.model.toggleTreeExpanded(node.path)
            }
            return cell
        }
    }

    private func makeSectionCell() -> NavSectionCellView {
        if let reused = tableView.makeView(withIdentifier: NavSectionCellView.id, owner: self) as? NavSectionCellView {
            return reused
        }
        return NavSectionCellView()
    }

    private func makeItemCell() -> NavItemCellView {
        if let reused = tableView.makeView(withIdentifier: NavItemCellView.id, owner: self) as? NavItemCellView {
            return reused
        }
        return NavItemCellView()
    }

    private func iconAndTint(for node: NavNode) -> (NSImage?, NSColor?) {
        let icons = IconProvider.shared
        switch node.kind {
        case .quickLink(let link, _):
            if link.icon == .trash {
                return (icons.listSized(icons.trashIcon(isEmpty: model.isTrashEmpty)), nil)
            }
            return (icons.listSized(icons.quickLinkIcon(link)), nil)
        case .categoryItem:
            return (icons.listSized(icons.folderIcon), nil)
        case .drive(let drive):
            return (icons.listSized(icons.icon(forVolume: drive.path)), nil)
        case .cloudRoot, .cloudMount:
            return (NavGlyphs.cloudBase, ThemeManager.style.accentColor)
        case .folder:
            let vector = node.isExpanded ? icons.folderOpenIcon : icons.folderIcon
            return (icons.listSized(vector), nil)
        }
    }

    // MARK: Interaction & Context Menu

    private func handleRowClick(_ row: Int) {
        guard row >= 0, row < entries.count else { return }
        switch entries[row] {
        case .sectionHeader(_, _, _, let kind):
            switch kind {
            case .quickAccess: model.toggleQuickAccess()
            case .thisPC: model.toggleThisPC()
            }
        case .categoryHeader(let category, let renaming):
            if !renaming {
                model.toggleCategory(category.id)
            }
        case .newCategoryButton:
            _ = model.addCategory()
        case .node(let node):
            switch node.kind {
            case .quickLink, .categoryItem:
                // Stay on the clicked Quick access / category row instead of expanding and jumping to the drive tree.
                pendingScrollPath = nil
                if node.path != model.currentPath {
                    suppressNextScrollSync = true
                }
                model.navigate(to: node.path, syncTree: false)
            default:
                model.navigate(to: node.path)
            }
        }
    }

    private func contextMenu(for event: NSEvent) -> NSMenu? {
        let point = tableView.convert(event.locationInWindow, from: nil)
        let row = tableView.row(at: point)
        guard row >= 0, row < entries.count else { return nil }

        let menu = NSMenu()
        switch entries[row] {
        case .sectionHeader, .newCategoryButton:
            return nil

        case .categoryHeader(let category, _):
            menu.addItem(ClosureMenuItem("Rename", symbol: "pencil") { [weak self] in
                self?.model.renamingCategoryID = category.id
            })
            menu.addItem(ClosureMenuItem("Delete category", symbol: "trash") { [weak self] in
                self?.model.deleteCategory(category.id)
            })
            return menu

        case .node(let node):
            let path = node.path
            let builder = ContextMenuBuilder(model: model)
            switch node.kind {
            case .categoryItem(let categoryID):
                let menu = builder.sidebarMenu(for: path)
                menu.insertItem(.separator(), at: 0)
                menu.insertItem(ClosureMenuItem("Remove from category", symbol: "minus.circle") { [weak self] in
                    self?.model.removeFromCategory(categoryID, path: path)
                }, at: 0)
                return menu

            case .quickLink(_, let unpinnable):
                return builder.sidebarMenu(for: path, unpinnableQuickLink: unpinnable)

            case .drive(let drive):
                return builder.sidebarMenu(for: path, isDrive: true, isEjectable: drive.isEjectable)

            case .cloudRoot, .folder:
                return builder.sidebarMenu(for: path)

            case .cloudMount(let mount):
                let menu = NSMenu()
                menu.addItem(ClosureMenuItem("Open", symbol: "folder") { self.model.navigate(to: path) })
                menu.addItem(ClosureMenuItem("Open in new tab", symbol: "plus.rectangle.on.rectangle") { self.model.openInNewTab(path) })
                menu.addItem(ClosureMenuItem("Open on \(mount.provider.displayName)", symbol: "cloud") { self.model.openCloudOnWeb(path) })
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem("Unmount", symbol: "eject") { self.model.toggleCloudMount(mount) })
                menu.addItem(ClosureMenuItem("Disconnect…", symbol: "trash") { self.model.removeCloudMount(mount) })
                return menu
            }
        }
    }

    // MARK: Drag & Drop

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard dropOperation == .on, row >= 0, row < entries.count else {
            setDropTargetRow(nil)
            return []
        }
        let sources = DropHelper.paths(from: info)
        guard !sources.isEmpty else {
            setDropTargetRow(nil)
            return []
        }

        switch entries[row] {
        case .categoryHeader:
            setDropTargetRow(row)
            return .copy

        case .node(let node):
            guard node.path != PathUtils.home else {
                setDropTargetRow(nil)
                return []
            }
            if PathUtils.isTrash(node.path, homeDir: model.homeDir) {
                let canTrash = !sources.contains { PathUtils.isInside($0, root: node.path) }
                setDropTargetRow(canTrash ? row : nil)
                return canTrash ? .move : []
            }
            let isCopy = DropHelper.isCopyModifier(info: info)
            let op = model.dropOperation(sources: sources, destination: node.path, copyModifier: isCopy)
            guard model.canAccept(sources: sources, destination: node.path, op: op) else {
                setDropTargetRow(nil)
                return []
            }
            setDropTargetRow(row)
            return DropHelper.operation(op)

        case .sectionHeader, .newCategoryButton:
            setDropTargetRow(nil)
            return []
        }
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        defer { setDropTargetRow(nil) }
        guard row >= 0, row < entries.count else { return false }
        let sources = DropHelper.paths(from: info)
        guard !sources.isEmpty else { return false }

        switch entries[row] {
        case .categoryHeader(let category, _):
            model.addToCategory(category.id, paths: sources)
            return true

        case .node(let node):
            guard node.path != PathUtils.home else { return false }
            if PathUtils.isTrash(node.path, homeDir: model.homeDir) {
                guard !sources.contains(where: { PathUtils.isInside($0, root: node.path) }) else { return false }
                model.delete(paths: sources)
                return true
            }
            let isCopy = DropHelper.isCopyModifier(info: info)
            let op = model.dropOperation(sources: sources, destination: node.path, copyModifier: isCopy)
            guard model.canAccept(sources: sources, destination: node.path, op: op) else { return false }
            model.performTransfer(sources, to: node.path, op: op)
            return true

        case .sectionHeader, .newCategoryButton:
            return false
        }
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        setDropTargetRow(nil)
    }

    private func setDropTargetRow(_ newRow: Int?) {
        guard newRow != dropTargetRow else { return }
        let oldRow = dropTargetRow
        dropTargetRow = newRow
        if let oldRow, let view = tableView.rowView(atRow: oldRow, makeIfNecessary: false) as? NavTableRowView {
            view.isDropTarget = false
        }
        if let newRow, let view = tableView.rowView(atRow: newRow, makeIfNecessary: false) as? NavTableRowView {
            view.isDropTarget = true
        }
    }
}
