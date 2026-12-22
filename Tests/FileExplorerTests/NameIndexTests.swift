import XCTest
@testable import FileExplorer

/// The in-memory name index against a small real folder tree.
final class NameIndexTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "FileExplorerIndex-" + UUID().uuidString
        let files = [
            "Reports/Quarterly Report.txt",
            "Reports/.secret/hidden report.txt",
            "Tool.app/Contents/report inside.txt",
            "notes.md"
        ]
        for file in files {
            let path = root + "/" + file
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data("x".utf8)))
        }
    }

    override func tearDownWithError() throws {
        NameIndex.shared.setEnabled(false, root: root)
        try? FileManager.default.removeItem(atPath: root)
    }

    func testFindsNamesIgnoringCaseAndLeavesOutHiddenItemsAndPackages() async throws {
        let index = NameIndex.shared
        index.setEnabled(false, root: root)
        index.setEnabled(true, root: root)

        // The first build runs in the background; wait for it (a few milliseconds here).
        var hits: [String]?
        for _ in 0..<250 {
            hits = index.search("REPORT", under: root)
            if hits != nil { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(Set(hits ?? []), [root + "/Reports", root + "/Reports/Quarterly Report.txt"])
        XCTAssertEqual(index.search("report", under: root + "/Reports"), [root + "/Reports/Quarterly Report.txt"])
        XCTAssertEqual(index.search("no such name", under: root), [])

        // Same query rules as the disk search: every word counts, and extensions filter.
        XCTAssertEqual(index.search("report quarterly", under: root), [root + "/Reports/Quarterly Report.txt"])
        XCTAssertEqual(index.search("ext:MD", under: root), [root + "/notes.md"])
        XCTAssertNil(index.search("report size:>1mb", under: root))

        // Outside the indexed tree, inside a folder it skips, or needing Unicode matching: not its job.
        XCTAssertNil(index.search("report", under: "/somewhere/else"))
        XCTAssertNil(index.search("report", under: root + "/Tool.app/Contents"))
        XCTAssertNil(index.search("réport", under: root))
    }

    func testUpdatingChangedFoldersGivesTheSameIndexAsAFullCrawl() throws {
        let files = FileManager.default
        func create(_ path: String) throws {
            try files.createDirectory(atPath: (root + "/" + path as NSString).deletingLastPathComponent,
                                      withIntermediateDirectories: true)
            XCTAssertTrue(files.createFile(atPath: root + "/" + path, contents: nil))
        }
        for path in ["A/one.txt", "A/deep/two.txt", "B/three.txt", "C/inner/four.txt", "swap/old.txt"] { try create(path) }
        let before = try XCTUnwrap(NameSnapshot.crawl(root: root))

        try create("A/deep/new.txt")
        try create("Fresh/sub/five.txt")
        try files.removeItem(atPath: root + "/B")
        try files.moveItem(atPath: root + "/C", toPath: root + "/Renamed")
        try create("Renamed/inner/added after rename.txt")
        // Another folder takes over a known name.
        try files.moveItem(atPath: root + "/swap", toPath: root + "/swapped away")
        try create("swap/new.txt")

        let changed: Set<String> = ["", "A/deep", "Fresh", "Fresh/sub", "Renamed/inner", "swap"]
        let updated = try XCTUnwrap(NameSnapshot.crawl(root: root, reusing: before, changedFolders: changed))
        let full = try XCTUnwrap(NameSnapshot.crawl(root: root))
        func paths(_ snapshot: NameSnapshot, in folder: String = "") throws -> Set<String> {
            Set(snapshot.subtree(of: try XCTUnwrap(snapshot.folder(at: folder))).map(snapshot.path(of:)))
        }
        XCTAssertEqual(try paths(updated), try paths(full))
        for folder in ["A", "A/deep", "Fresh", "Renamed", "Reports", "swap"] {
            let expected = try paths(full).filter { $0.hasPrefix(root + "/" + folder + "/") }
            XCTAssertEqual(try paths(updated, in: folder), expected, folder)
        }
        XCTAssertNil(updated.folder(at: "B"))
    }
}
