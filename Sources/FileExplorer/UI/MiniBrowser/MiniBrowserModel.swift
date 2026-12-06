import AppKit

/// State of the mini browser: a compact folder list that stands beside another app's Open
/// or Save dialog and sends that dialog to the folder or file picked here. Without a dialog
/// it works as a quick way into a File Explorer window.
@MainActor
final class MiniBrowserModel: ObservableObject {
    /// A shortcut shown above the list.
    struct Place: Identifiable, Hashable {
        let name: String
        let path: String
        let symbol: String
        var id: String { path }
    }

    @Published private(set) var currentPath: String
    @Published private(set) var items: [FileItem] = []
    @Published private(set) var places: [Place] = []
    @Published private(set) var selectedPath: String?
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?
    /// The kind of dialog the browser is attached to; nil when it stands alone.
    @Published private(set) var dialogKind: FileDialog.Kind?

    /// Asked to close by its own close button.
    var onClose: (() -> Void)?

    private let fileSystem: FileSystemService
    private let preferences: AppPreferences
    private var dialog: FileDialog?
    private var loadGeneration = 0
    private var hasLoaded = false

    init(fileSystem: FileSystemService = FileSystemService(), preferences: AppPreferences? = nil) {
        self.fileSystem = fileSystem
        self.preferences = preferences ?? .shared
        self.currentPath = fileSystem.homeDirectory
    }

    var folderName: String { PathUtils.displayName(currentPath, homeDir: fileSystem.homeDirectory) }
    var canGoUp: Bool { currentPath != "/" }

    var actionTitle: String { dialogKind == nil ? "Open in File Explorer" : "Go Here" }

    /// What the action button acts on: the selected item where that makes sense, otherwise
    /// the folder on show. A Save dialog can only be sent to a folder.
    var actionTarget: String {
        guard let selectedPath, let item = items.first(where: { $0.path == selectedPath }) else { return currentPath }
        return item.opensAsFolder || dialogKind != .save ? item.path : currentPath
    }

    // MARK: Showing and hiding

    /// Called again whenever the same dialog moves; only a different dialog reloads anything.
    func attach(to dialog: FileDialog) {
        let isSameDialog = self.dialog.map { CFEqual($0.element.raw, dialog.element.raw) } ?? false
        self.dialog = dialog
        guard !isSameDialog || dialogKind != dialog.kind else { return }
        dialogKind = dialog.kind
        prepareForDisplay()
    }

    func showStandalone() {
        dialog = nil
        dialogKind = nil
        prepareForDisplay()
    }

    /// Frees the listing while the browser is not on screen.
    func didHide() {
        dialog = nil
        dialogKind = nil
        items = []
        hasLoaded = false
        message = nil
    }

    func close() { onClose?() }

    private func prepareForDisplay() {
        refreshPlaces()
        // Start where the user is working in File Explorer, when there is such a place.
        if !hasLoaded { navigate(to: WindowRegistry.shared.openFolders.first ?? currentPath) }
    }

    // MARK: Browsing

    func navigate(to path: String) {
        loadGeneration += 1
        let generation = loadGeneration
        let fileSystem = self.fileSystem
        let showHidden = preferences.value.showHidden
        hasLoaded = true
        currentPath = path
        selectedPath = nil
        message = nil
        isLoading = true

        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[FileItem], FileOpError> in
                do {
                    let listing = try fileSystem.readDirectory(path)
                    return .success(ItemOrdering.visible(listing, showHidden: showHidden, sortKey: .name,
                                                         direction: .ascending))
                } catch {
                    return .failure(FileOpError(wrapping: error))
                }
            }.value
            // A newer navigation started while this folder was being read.
            guard generation == loadGeneration else { return }
            isLoading = false
            switch result {
            case .success(let listing):
                items = listing
            case .failure(let error):
                items = []
                message = error.message
            }
        }
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: PathUtils.parent(currentPath))
    }

    func select(_ item: FileItem) { selectedPath = item.path }

    /// Double click: a folder is entered; a file goes to the dialog, or opens when the
    /// browser stands alone.
    func activate(_ item: FileItem) {
        if item.opensAsFolder {
            navigate(to: item.path)
        } else if dialogKind == .open {
            send(item.path)
        } else if dialogKind == nil {
            message = SystemActions.open(item.path)
        }
    }

    func performAction() {
        if dialogKind == nil {
            FinderTakeover.shared.openInFileExplorer([actionTarget])
            close()
        } else {
            send(actionTarget)
        }
    }

    private func send(_ path: String) {
        guard let dialog else { return }
        message = nil
        Task { message = await FileDialogDriver.navigate(dialog, to: path) }
    }

    private func refreshPlaces() {
        var seen = Set<String>()
        let openFolders = WindowRegistry.shared.openFolders.map {
            Place(name: PathUtils.displayName($0, homeDir: fileSystem.homeDirectory), path: $0, symbol: "macwindow")
        }
        let quickLinks = fileSystem.quickLinks().map { Place(name: $0.name, path: $0.path, symbol: $0.icon.symbol) }
        let pinned = preferences.value.pinnedLinks.map { Place(name: $0.name, path: $0.path, symbol: "pin") }
        places = (openFolders + quickLinks + pinned).filter { seen.insert($0.path).inserted }
    }
}
