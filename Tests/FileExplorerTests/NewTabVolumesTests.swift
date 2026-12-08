import XCTest
@testable import FileExplorer

final class NewTabVolumesTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileExplorerNewTabTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testPrefsDefaultsAndDecodesMissingNewTabDrives() throws {
        let defaults = Prefs()
        XCTAssertEqual(defaults.newTabDrives, .all)

        let minimalJSON = Data("{\"showHidden\":true}".utf8)
        let decoded = try JSONDecoder().decode(Prefs.self, from: minimalJSON)
        XCTAssertEqual(decoded.newTabDrives, .all)
        XCTAssertTrue(decoded.showHidden)
    }

    func testPrefsPersistsNewTabDrivesOption() throws {
        let store = ResilientConfigStore<Prefs>(baseName: "config", directory: tempDir)
        for option in NewTabDrivesOption.allCases {
            var prefs = Prefs()
            prefs.newTabDrives = option
            store.saveSync(prefs)

            let loaded = store.loadWithOutcome(defaultValue: { Prefs() })
            XCTAssertEqual(loaded.value.newTabDrives, option)
        }
    }

    func testFilterDrivesForNewTabOptions() {
        let root = DriveItem(name: "Macintosh HD", path: "/", total: 500, free: 200, isEjectable: false, isRoot: true)
        let usb = DriveItem(name: "USB Drive", path: "/Volumes/USB Drive", total: 100, free: 50, isEjectable: true, isRoot: false)
        let dmg = DriveItem(name: "Installer", path: "/Volumes/Installer", total: 20, free: 0, isEjectable: true, isRoot: false)
        let all = [root, usb, dmg]

        XCTAssertEqual(ExplorerModel.filterDrives(all, for: .all), all)
        XCTAssertEqual(ExplorerModel.filterDrives(all, for: .mountedOnly), [usb, dmg])
        XCTAssertEqual(ExplorerModel.filterDrives(all, for: .hidden), [])
    }

    @MainActor
    func testExplorerModelUpdatesNewTabDrivesOption() {
        let prefsStore = ResilientPreferencesStore(directory: tempDir, baseName: "prefs")
        let prefs = AppPreferences(store: prefsStore)
        let folderViews = FolderViewStore(directory: tempDir, baseName: "folder-views")
        let model = ExplorerModel(prefs: prefs, folderViews: folderViews)

        XCTAssertEqual(model.newTabDrives, .all)

        model.setNewTabDrives(.mountedOnly)
        XCTAssertEqual(model.newTabDrives, .mountedOnly)
        XCTAssertEqual(prefs.value.newTabDrives, .mountedOnly)

        model.setNewTabDrives(.hidden)
        XCTAssertEqual(model.newTabDrives, .hidden)
        XCTAssertTrue(model.visibleNewTabDrives.isEmpty)
    }

    func testFileSystemServiceDrivesMarksRootNonEjectable() {
        let drives = FileSystemService().drives()
        if let root = drives.first(where: { $0.path == "/" }) {
            XCTAssertTrue(root.isRoot)
            XCTAssertFalse(root.isEjectable)
        }
        for drive in drives where drive.path.hasPrefix("/Volumes/") {
            XCTAssertFalse(drive.isRoot)
            XCTAssertTrue(drive.isEjectable)
        }
    }

    @MainActor
    func testSidebarContextMenuMatchesWindows11AndShowsEjectForMount() {
        let prefsStore = ResilientPreferencesStore(directory: tempDir, baseName: "prefs")
        let prefs = AppPreferences(store: prefsStore)
        let folderViews = FolderViewStore(directory: tempDir, baseName: "folder-views")
        let model = ExplorerModel(prefs: prefs, folderViews: folderViews)
        let builder = ContextMenuBuilder(model: model)

        let folderMenu = builder.sidebarMenu(for: tempDir.path)
        let folderTitles = folderMenu.items.map(\.title)
        XCTAssertNotNil(folderMenu.items.first?.view)
        XCTAssertTrue(folderTitles.contains("Open"))
        XCTAssertTrue(folderTitles.contains("Open in new tab"))
        XCTAssertTrue(folderTitles.contains("Open in new window"))
        XCTAssertTrue(folderTitles.contains("Compress…"))
        XCTAssertTrue(folderTitles.contains("Pin to Quick access"))
        XCTAssertTrue(folderTitles.contains("Pin to Category"))
        XCTAssertTrue(folderTitles.contains("Copy as path"))
        XCTAssertTrue(folderTitles.contains("Show in Finder"))
        XCTAssertTrue(folderTitles.contains("Open in Terminal"))
        XCTAssertTrue(folderTitles.contains("Properties"))
        XCTAssertFalse(folderTitles.contains("Eject"))

        let ejectableMenu = builder.sidebarMenu(for: "/Volumes/MountedDrive", isDrive: true, isEjectable: true)
        let ejectTitles = ejectableMenu.items.map(\.title)
        XCTAssertTrue(ejectTitles.contains("Eject"))
        XCTAssertTrue(ejectTitles.contains("Open in new tab"))
        XCTAssertTrue(ejectTitles.contains("Properties"))

        let rootMenu = builder.sidebarMenu(for: "/", isDrive: true, isEjectable: false)
        XCTAssertFalse(rootMenu.items.map(\.title).contains("Eject"))
    }

    @MainActor
    func testTrashQuickLinkPathAndContextMenu() {
        let home = "/Users/tester"
        let trashPath = PathUtils.trash(homeDir: home)
        XCTAssertEqual(trashPath, "/Users/tester/.Trash")
        XCTAssertTrue(PathUtils.isTrash(trashPath, homeDir: home))
        XCTAssertEqual(PathUtils.displayName(trashPath, homeDir: home), "Trash")
        XCTAssertEqual(PathUtils.segments(trashPath, homeDir: home).map(\.name), ["Home", "Trash"])

        let prefsStore = ResilientPreferencesStore(directory: tempDir, baseName: "prefs")
        let prefs = AppPreferences(store: prefsStore)
        let folderViews = FolderViewStore(directory: tempDir, baseName: "folder-views")
        let model = ExplorerModel(prefs: prefs, folderViews: folderViews)

        XCTAssertEqual(model.trashLink.name, "Trash")
        XCTAssertEqual(model.trashLink.icon, .trash)
        model.pin(model.trashPath)
        XCTAssertFalse(model.isPinned(model.trashPath))

        let trashMenu = ContextMenuBuilder(model: model).sidebarMenu(for: model.trashPath)
        let titles = trashMenu.items.map(\.title)
        XCTAssertTrue(titles.contains("Open"))
        XCTAssertTrue(titles.contains("Open in new tab"))
        XCTAssertTrue(titles.contains("Open in new window"))
        XCTAssertTrue(titles.contains("Empty Trash"))
        XCTAssertTrue(titles.contains("Properties"))

        let emptyItem = trashMenu.items.first { $0.title == "Empty Trash" }
        XCTAssertEqual(emptyItem?.isEnabled, !model.isTrashEmpty)
    }

    @MainActor
    func testDeletePermanentlyRemovesTemporaryFile() throws {
        let target = tempDir.appendingPathComponent("trash-target.txt")
        try Data("bye".utf8).write(to: target)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))

        let res = FileSystemService().deletePermanently([target.path])
        XCTAssertEqual(res.removedCount, 1)
        XCTAssertTrue(res.failed.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }
}
