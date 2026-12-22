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
}
