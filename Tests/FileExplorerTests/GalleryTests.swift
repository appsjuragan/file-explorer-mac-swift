import XCTest
@testable import FileExplorer

/// The list logic behind the Gallery view and large folders.
final class GalleryTests: XCTestCase {
    private func item(_ name: String, isDirectory: Bool = false, size: Int64 = 1) -> FileItem {
        let ext = (name as NSString).pathExtension.lowercased()
        return FileItem(name: name, path: "/tmp/" + name, isDirectory: isDirectory, isSymbolicLink: false, size: size,
                        modified: 0, created: 0, ext: ext, isHidden: name.hasPrefix("."),
                        kind: FileKinds.classify(isDirectory: isDirectory, ext: ext, name: name))
    }

    func testGalleryListsOnlyPicturesVideosAndAudio() {
        let folder = [item("Trip", isDirectory: true), item("b.mov"), item("a.HEIC"), item("song.flac"), item("book.m4b"),
                      item("notes.txt"), item("scan.pdf"), item("index.mts"), item(".hidden.png")]
        let shown = ItemOrdering.visible(folder, showHidden: false, sortKey: .name, direction: .ascending, mediaOnly: true)
        XCTAssertEqual(shown.map(\.name), ["a.HEIC", "b.mov", "book.m4b", "song.flac"])
        XCTAssertEqual(ItemOrdering.visible(folder, showHidden: true, sortKey: .name, direction: .ascending).count, folder.count)
    }

    func testQuickAccessAlwaysHidesDSStoreAndLocalized() {
        let folder = [item("Photos Library.photoslibrary", isDirectory: true),
                      item(".DS_Store"), item(".localized"), item(".env")]
        let normal = ItemOrdering.visible(folder, showHidden: true, sortKey: .name, direction: .ascending,
                                          hideSystemMetadata: false)
        XCTAssertEqual(normal.map(\.name), ["Photos Library.photoslibrary", ".DS_Store", ".env", ".localized"])

        let quickAccess = ItemOrdering.visible(folder, showHidden: true, sortKey: .name, direction: .ascending,
                                               hideSystemMetadata: true)
        XCTAssertEqual(quickAccess.map(\.name), ["Photos Library.photoslibrary", ".env"])
    }

    func testParallelSortMatchesTheStandardSort() {
        for count in [0, 1, ItemOrdering.parallelSortMinimum, ItemOrdering.parallelSortMinimum * 2 + 7] {
            // Sizes repeat, so this also checks that equal items keep their order.
            let items = (0..<count).map { item("f\($0)", size: Int64(($0 * 7_919) % 101)) }
            let bySize: (FileItem, FileItem) -> Bool = { $0.size < $1.size }
            XCTAssertEqual(ItemOrdering.sortedInParallel(items, by: bySize), items.sorted(by: bySize))
        }
    }

    func testOnlyChangedItemsAreRedrawnWhenNothingMoved() {
        func list(_ items: FileItem...) -> [ItemSection] { [ItemSection(label: "", items: items)] }
        let shown = list(item("a.png"), item("b.mp4"))
        XCTAssertEqual(ItemOrdering.changesInPlace(from: shown, to: shown), [])
        XCTAssertEqual(ItemOrdering.changesInPlace(from: shown, to: list(item("a.png"), item("b.mp4", size: 2))),
                       [item("b.mp4", size: 2)])
        XCTAssertNil(ItemOrdering.changesInPlace(from: shown, to: list(item("b.mp4"), item("a.png"))))
        XCTAssertNil(ItemOrdering.changesInPlace(from: shown, to: list(item("a.png"))))
        XCTAssertNil(ItemOrdering.changesInPlace(from: shown, to: [ItemSection(label: "Today", items: shown[0].items)]))
    }

    func testPicturesGoToTheShortestColumn() {
        // Two columns of 100: the tall first picture sends the next two to the second column.
        let geometry = MasonryGeometry(ratios: [[2, 0.5, 0.5, 1]], width: 230, minColumnWidth: 100, gap: 10, inset: 10, headerHeight: 0)
        XCTAssertEqual(geometry.frames, [[
            CGRect(x: 10, y: 10, width: 100, height: 200), CGRect(x: 120, y: 10, width: 100, height: 50),
            CGRect(x: 120, y: 70, width: 100, height: 50), CGRect(x: 120, y: 130, width: 100, height: 100)
        ]])
        XCTAssertEqual(geometry.height, 240)
        XCTAssertEqual(geometry.verticalNeighbor(section: 0, item: 1, below: true)?.item, 2)
        XCTAssertNil(geometry.verticalNeighbor(section: 0, item: 0, below: true))
    }

    func testMasonryHandlesGroupsExtremeShapesAndNarrowWindows() {
        let geometry = MasonryGeometry(ratios: [[50], [], [0.001]], width: 60, minColumnWidth: 100, gap: 10, inset: 10, headerHeight: 30)
        XCTAssertEqual(geometry.frames[0][0], CGRect(x: 10, y: 40, width: 40, height: 80))
        XCTAssertEqual(geometry.frames[2][0].height, 16)
        XCTAssertEqual(geometry.headers.map(\.minY), [0, 130, 180])
        XCTAssertEqual(geometry.verticalNeighbor(section: 2, item: 0, below: false)?.section, 0)
        XCTAssertEqual(MasonryGeometry(ratios: [], width: 0, minColumnWidth: 100, gap: 10, inset: 10, headerHeight: 0).height, 0)
    }

    @MainActor
    func testOpeningAFileInTheGalleryShowsTheViewerAndStepsThroughMediaOnly() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Gallery-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let photos = folder.appendingPathComponent("photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["a.png", "b.txt", "c.mp4"] { try Data().write(to: photos.appendingPathComponent(name)) }

        let model = ExplorerModel(prefs: AppPreferences(store: ResilientPreferencesStore(directory: folder, baseName: "prefs")),
                                  folderViews: FolderViewStore(directory: folder, baseName: "views"))
        model.navigate(to: photos.path)
        model.setViewMode(.gallery)
        for _ in 0..<250 where model.visibleItems.count != 2 { try await Task.sleep(nanoseconds: 20_000_000) }

        model.openItem(try XCTUnwrap(model.visibleItems.first))
        XCTAssertEqual(model.viewedItem?.name, "a.png")
        model.stepViewer(by: -1)
        XCTAssertEqual(model.viewedItem?.name, "a.png")
        model.stepViewer(by: 1)
        XCTAssertEqual(model.viewedItem?.name, "c.mp4")
        XCTAssertEqual(model.selection, Set(model.visibleItems.suffix(1).map(\.path)))
        model.setViewMode(.details)
        XCTAssertNil(model.viewedItem)
    }

    @MainActor
    func testIconModesOpenMediaInViewerAndStepThroughMediaOnly() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("IconViewer-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mixed = folder.appendingPathComponent("mixed")
        try FileManager.default.createDirectory(at: mixed, withIntermediateDirectories: true)
        for name in ["a.png", "b.txt", "c.mp4"] { try Data().write(to: mixed.appendingPathComponent(name)) }

        let model = ExplorerModel(prefs: AppPreferences(store: ResilientPreferencesStore(directory: folder, baseName: "prefs")),
                                  folderViews: FolderViewStore(directory: folder, baseName: "views"))
        model.navigate(to: mixed.path)
        model.setViewMode(.large)
        for _ in 0..<250 where model.visibleItems.count != 3 { try await Task.sleep(nanoseconds: 20_000_000) }

        XCTAssertEqual(model.viewerMediaItems.map(\.name), ["a.png", "c.mp4"])
        model.openItem(try XCTUnwrap(model.visibleItems.first(where: { $0.name == "a.png" })))
        XCTAssertEqual(model.viewedItem?.name, "a.png")
        model.stepViewer(by: 1)
        XCTAssertEqual(model.viewedItem?.name, "c.mp4")
        model.setViewMode(.details)
        XCTAssertNil(model.viewedItem)
    }
}
