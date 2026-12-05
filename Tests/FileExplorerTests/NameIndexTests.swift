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

        // Outside the indexed tree, inside a folder it skips, or needing Unicode matching: not its job.
        XCTAssertNil(index.search("report", under: "/somewhere/else"))
        XCTAssertNil(index.search("report", under: root + "/Tool.app/Contents"))
        XCTAssertNil(index.search("réport", under: root))
    }
}
