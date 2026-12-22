import Foundation
import XCTest
@testable import FileExplorer

final class TrashHandlingTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fe-trash-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        tempDir = tempDir.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeTrashHarness() -> (home: URL, trash: URL, store: TrashMetadataStore, fs: FileSystemService) {
        let home = tempDir.appendingPathComponent("home", isDirectory: true)
        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let metaDir = tempDir.appendingPathComponent("meta", isDirectory: true)
        let config = ResilientConfigStore<[String: TrashRecord]>(baseName: "trash-metadata", directory: metaDir)
        let store = TrashMetadataStore(store: config)
        let fs = FileSystemService(trashStore: store, homeDirectory: home.path)
        return (home, trash, store, fs)
    }

    // MARK: - Minimal Bud1 .DS_Store builder for tests

    private struct DSRecordSpec {
        let filename: String
        let code: String
        let type: String
        let payload: Data

        static func ustr(_ filename: String, code: String, value: String) -> DSRecordSpec {
            let utf16 = value.utf16
            var data = Data()
            appendUInt32(UInt32(utf16.count), to: &data)
            for unit in utf16 {
                data.append(UInt8((unit >> 8) & 0xFF))
                data.append(UInt8(unit & 0xFF))
            }
            return DSRecordSpec(filename: filename, code: code, type: "ustr", payload: data)
        }

        static func bool(_ filename: String, code: String, value: Bool) -> DSRecordSpec {
            DSRecordSpec(filename: filename, code: code, type: "bool", payload: Data([value ? 1 : 0]))
        }

        static func long(_ filename: String, code: String, value: UInt32) -> DSRecordSpec {
            var data = Data()
            appendUInt32(value, to: &data)
            return DSRecordSpec(filename: filename, code: code, type: "long", payload: data)
        }

        static func blob(_ filename: String, code: String, bytes: Data) -> DSRecordSpec {
            var data = Data()
            appendUInt32(UInt32(bytes.count), to: &data)
            data.append(bytes)
            return DSRecordSpec(filename: filename, code: code, type: "blob", payload: data)
        }

        func encoded() -> Data {
            var out = Data()
            let units = filename.utf16
            appendUInt32(UInt32(units.count), to: &out)
            for unit in units {
                out.append(UInt8((unit >> 8) & 0xFF))
                out.append(UInt8(unit & 0xFF))
            }
            out.append(contentsOf: code.utf8.prefix(4))
            out.append(contentsOf: type.utf8.prefix(4))
            out.append(payload)
            return out
        }
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private func buildDSStore(blocks: [[DSRecordSpec]], internalRoot: (children: [UInt32], separator: DSRecordSpec)? = nil) -> Data {
        // Block 0 = root directory metadata (placeholder), Block 1 = DSDB, Blocks 2... = node blocks
        var body = Data()
        var blockAddresses: [UInt32] = []

        func appendBlock(_ raw: Data) -> Int {
            let blockSizePower = max(5, Int(ceil(log2(Double(max(raw.count, 32))))))
            let paddedSize = 1 << blockSizePower
            while (body.count + 32) % paddedSize != 0 { body.append(0) }
            let offset = UInt32(body.count + 32)
            body.append(raw)
            body.append(Data(repeating: 0, count: paddedSize - raw.count))
            blockAddresses.append((offset & ~0x1F) | UInt32(blockSizePower))
            return blockAddresses.count - 1
        }

        // DSDB block (id 0) will be patched after node blocks are written
        let dsdbIndex = appendBlock(Data(repeating: 0, count: 20))

        var nodeIDs: [UInt32] = []
        for leafRecords in blocks {
            var leaf = Data()
            Self.appendUInt32(0, to: &leaf)
            Self.appendUInt32(UInt32(leafRecords.count), to: &leaf)
            for rec in leafRecords { leaf.append(rec.encoded()) }
            nodeIDs.append(UInt32(appendBlock(leaf)))
        }

        let rootNodeID: UInt32
        if let internalRoot {
            var node = Data()
            Self.appendUInt32(internalRoot.children[1], to: &node)
            Self.appendUInt32(1, to: &node)
            Self.appendUInt32(internalRoot.children[0], to: &node)
            node.append(internalRoot.separator.encoded())
            rootNodeID = UInt32(appendBlock(node))
        } else {
            rootNodeID = nodeIDs[0]
        }

        // Patch DSDB
        var dsdb = Data()
        Self.appendUInt32(rootNodeID, to: &dsdb)
        Self.appendUInt32(internalRoot == nil ? 0 : 1, to: &dsdb)
        Self.appendUInt32(UInt32(blocks.flatMap { $0 }.count + (internalRoot == nil ? 0 : 1)), to: &dsdb)
        Self.appendUInt32(UInt32(nodeIDs.count + (internalRoot == nil ? 0 : 1)), to: &dsdb)
        Self.appendUInt32(0x1000, to: &dsdb)
        let dsdbStart = Int(blockAddresses[dsdbIndex] & ~0x1F) - 32
        body.replaceSubrange(dsdbStart..<(dsdbStart + 20), with: dsdb)

        // Root directory block appended at end
        let rootOffset = UInt32(body.count + 32)
        var rootBlock = Data()
        Self.appendUInt32(UInt32(blockAddresses.count), to: &rootBlock)
        Self.appendUInt32(0, to: &rootBlock)
        for addr in blockAddresses { Self.appendUInt32(addr, to: &rootBlock) }
        let rem = blockAddresses.count % 256
        if rem != 0 {
            rootBlock.append(Data(repeating: 0, count: (256 - rem) * 4))
        }
        Self.appendUInt32(1, to: &rootBlock)
        rootBlock.append(UInt8(4))
        rootBlock.append(contentsOf: "DSDB".utf8)
        Self.appendUInt32(UInt32(dsdbIndex), to: &rootBlock)
        body.append(rootBlock)

        var file = Data()
        Self.appendUInt32(1, to: &file)
        file.append(contentsOf: "Bud1".utf8)
        Self.appendUInt32(rootOffset, to: &file)
        Self.appendUInt32(UInt32(rootBlock.count), to: &file)
        Self.appendUInt32(rootOffset, to: &file)
        file.append(Data(repeating: 0, count: 16))
        file.append(body)
        return file
    }

    // MARK: - Parser & helper tests

    func testDSStoreParserExtractsOriginalNameAndLocation() {
        let data = buildDSStore(blocks: [[
            .long("core 08-29-33-704", code: "Iloc", value: 42),
            .ustr("core 08-29-33-704", code: "ptbL", value: "Users/tester/sourcecode/wasmguard/"),
            .ustr("core 08-29-33-704", code: "ptbN", value: "core"),
            .bool("caf\u{00E9} 08-29-33-705.txt", code: "fwi0", value: true),
            .blob("caf\u{00E9} 08-29-33-705.txt", code: "bwsp", bytes: Data([1, 2, 3, 4])),
            .ustr("caf\u{00E9} 08-29-33-705.txt", code: "ptbL", value: "Users/tester/Documents/"),
            .ustr("caf\u{00E9} 08-29-33-705.txt", code: "ptbN", value: "caf\u{00E9}.txt"),
            .ustr("bad-name", code: "ptbN", value: "../escape"),
            .ustr("bad-name", code: "ptbL", value: "Users/tester/Documents/")
        ]])

        let parsed = DSStoreTrashParser.parse(data, volumeRoot: "/")
        XCTAssertEqual(parsed["core 08-29-33-704"]?.originalName, "core")
        XCTAssertEqual(parsed["core 08-29-33-704"]?.originalLocation, "/Users/tester/sourcecode/wasmguard")
        XCTAssertEqual(parsed["caf\u{00E9} 08-29-33-705.txt"]?.originalName, "caf\u{00E9}.txt")
        XCTAssertEqual(parsed["caf\u{00E9} 08-29-33-705.txt"]?.originalLocation, "/Users/tester/Documents")
        XCTAssertNil(parsed["bad-name"]?.originalName)
        XCTAssertEqual(parsed["bad-name"]?.originalLocation, "/Users/tester/Documents")
    }

    func testDSStoreParserHandlesMultiLevelTreeAndExternalVolume() {
        let data = buildDSStore(
            blocks: [
                [.ustr("alpha 08-29-33-001", code: "ptbL", value: "Projects/a/"),
                 .ustr("alpha 08-29-33-001", code: "ptbN", value: "alpha")],
                [.ustr("gamma 08-29-33-003", code: "ptbL", value: "Projects/c/"),
                 .ustr("gamma 08-29-33-003", code: "ptbN", value: "gamma")]
            ],
            internalRoot: (
                children: [1, 2],
                separator: .ustr("beta 08-29-33-002", code: "ptbN", value: "beta")
            )
        )

        let parsed = DSStoreTrashParser.parse(data, volumeRoot: "/Volumes/Data")
        XCTAssertEqual(parsed["alpha 08-29-33-001"]?.originalName, "alpha")
        XCTAssertEqual(parsed["alpha 08-29-33-001"]?.originalLocation, "/Volumes/Data/Projects/a")
        XCTAssertEqual(parsed["beta 08-29-33-002"]?.originalName, "beta")
        XCTAssertEqual(parsed["gamma 08-29-33-003"]?.originalName, "gamma")
        XCTAssertEqual(parsed["gamma 08-29-33-003"]?.originalLocation, "/Volumes/Data/Projects/c")
    }

    func testDSStoreParserRejectsTruncatedAndCorruptData() {
        XCTAssertTrue(DSStoreTrashParser.parse(Data()).isEmpty)
        XCTAssertTrue(DSStoreTrashParser.parse(Data("not a ds store file at all".utf8)).isEmpty)
        var valid = buildDSStore(blocks: [[.ustr("x", code: "ptbN", value: "orig")]])
        valid = valid.prefix(40)
        XCTAssertTrue(DSStoreTrashParser.parse(valid).isEmpty)
    }

    func testTrashDirectoryRecognition() {
        XCTAssertTrue(TrashMetadata.isTrashDirectory("/Users/tester/.Trash", homeDir: "/Users/tester"))
        XCTAssertFalse(TrashMetadata.isTrashDirectory("/Users/tester/.Trash/folder", homeDir: "/Users/tester"))
        XCTAssertTrue(TrashMetadata.isTrashDirectory("/Volumes/USB/.Trashes/501", homeDir: "/Users/tester"))
        XCTAssertEqual(TrashMetadata.volumeRoot(forTrashDirectory: "/Volumes/USB/.Trashes/501", homeDir: "/Users/tester"), "/Volumes/USB")
        XCTAssertEqual(TrashMetadata.volumeRoot(forTrashDirectory: "/Users/tester/.Trash", homeDir: "/Users/tester"), "/")
        XCTAssertFalse(TrashMetadata.isTrashDirectory("/Volumes/USB/.Trashes/501/sub", homeDir: "/Users/tester"))
    }

    // MARK: - Trash reading, sorting, restoring, and transferring

    func testReadDirectoryUsesOriginalNamesAndKeepsUniquePaths() throws {
        let (home, trash, store, fs) = makeTrashHarness()
        let first = trash.appendingPathComponent("core", isDirectory: true)
        let second = trash.appendingPathComponent("core 08-29-33-704", isDirectory: true)
        let doc = trash.appendingPathComponent("README.md 08-29-33-700.md")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try Data("# hi".utf8).write(to: doc)

        let dsData = buildDSStore(blocks: [[
            .ustr("core", code: "ptbL", value: "Users/tester/a/"),
            .ustr("core", code: "ptbN", value: "core"),
            .ustr("core 08-29-33-704", code: "ptbL", value: "Users/tester/b/"),
            .ustr("core 08-29-33-704", code: "ptbN", value: "core"),
            .ustr("README.md 08-29-33-700.md", code: "ptbL", value: "Users/tester/docs/"),
            .ustr("README.md 08-29-33-700.md", code: "ptbN", value: "README.md")
        ]])
        try dsData.write(to: trash.appendingPathComponent(".DS_Store"))

        // Also test local store fallback for an entry missing from .DS_Store
        let fallback = trash.appendingPathComponent("notes.txt 09-00-00-001.txt")
        try Data("local".utf8).write(to: fallback)
        store.record(trashPath: fallback.path, originalPath: home.appendingPathComponent("Desktop/notes.txt").path, deletedAt: 1_700_000_000)

        // Ensure stale local record doesn't override .DS_Store
        store.record(trashPath: second.path, originalPath: "/stale/path/wrongname", deletedAt: 1_600_000_000)

        let items = try fs.readDirectory(trash.path).filter { !$0.isHidden }
        XCTAssertEqual(items.count, 4)

        let byDiskName = Dictionary(uniqueKeysWithValues: items.map { (PathUtils.basename($0.path), $0) })
        XCTAssertEqual(byDiskName[first.lastPathComponent]?.name, "core")
        XCTAssertEqual(byDiskName[first.lastPathComponent]?.originalLocation, "/Users/tester/a")
        XCTAssertEqual(byDiskName[second.lastPathComponent]?.name, "core")
        XCTAssertEqual(byDiskName[second.lastPathComponent]?.originalLocation, "/Users/tester/b")
        XCTAssertEqual(byDiskName[doc.lastPathComponent]?.name, "README.md")
        XCTAssertEqual(byDiskName[doc.lastPathComponent]?.ext, "md")
        XCTAssertEqual(byDiskName[doc.lastPathComponent]?.originalLocation, "/Users/tester/docs")
        XCTAssertEqual(byDiskName[fallback.lastPathComponent]?.name, "notes.txt")
        XCTAssertEqual(byDiskName[fallback.lastPathComponent]?.originalLocation, home.appendingPathComponent("Desktop").path)
        XCTAssertNotNil(byDiskName[fallback.lastPathComponent]?.deletedAt)

        // Properties also reflect original name and location
        let prop = try fs.properties(doc.path)
        XCTAssertEqual(prop.name, "README.md")
        XCTAssertEqual(prop.originalLocation, "/Users/tester/docs")

        // Search matches original name
        let found = fs.search(root: trash.path, query: "notes")
        XCTAssertEqual(found.map { PathUtils.basename($0.path) }, [fallback.lastPathComponent])
    }

    func testLocalRecordInodeMismatchIsIgnored() throws {
        let (_, trash, store, fs) = makeTrashHarness()
        let file = trash.appendingPathComponent("old.txt")
        try Data("v1".utf8).write(to: file)
        store.record(trashPath: file.path, originalPath: "/Users/tester/old-folder/old.txt", deletedAt: 100)

        // Move the original aside (keeping its inode allocated) and create a brand-new file at the same path.
        let displaced = trash.appendingPathComponent("displaced.txt")
        try FileManager.default.moveItem(at: file, to: displaced)
        try Data("v2-new-file".utf8).write(to: file)

        let items = try fs.readDirectory(trash.path)
        let entry = try XCTUnwrap(items.first { PathUtils.basename($0.path) == file.lastPathComponent })
        XCTAssertNil(store.storedRecord(for: file.path))
        XCTAssertNil(entry.originalLocation)
    }

    func testItemOrderingByOriginalLocationAndDateDeleted() {
        let a = FileItem(
            name: "core", path: "/Users/t/.Trash/core 08-00-00-001",
            isDirectory: true, isSymbolicLink: false, size: 0,
            modified: 100, created: 100, ext: "", isHidden: false, kind: .folder,
            originalLocation: "/Users/t/zeta", deletedAt: 500
        )
        let b = FileItem(
            name: "core", path: "/Users/t/.Trash/core",
            isDirectory: true, isSymbolicLink: false, size: 0,
            modified: 200, created: 200, ext: "", isHidden: false, kind: .folder,
            originalLocation: "/Users/t/alpha", deletedAt: 300
        )

        let byLocation = ItemOrdering.visible([a, b], showHidden: false, sortKey: .location, direction: .ascending)
        XCTAssertEqual(byLocation.map(\.path), [b.path, a.path])

        let byDeletedDesc = ItemOrdering.visible([a, b], showHidden: false, sortKey: .deleted, direction: .descending)
        XCTAssertEqual(byDeletedDesc.map(\.path), [a.path, b.path])

        // Tie-breaker for duplicate original names is deterministic (newer deletedAt first)
        let byName = ItemOrdering.visible([b, a], showHidden: false, sortKey: .name, direction: .ascending)
        XCTAssertEqual(byName.map(\.path), [a.path, b.path])
    }

    func testRestoreFromTrashRecreatesParentAndHandlesCollisions() throws {
        let (home, trash, store, fs) = makeTrashHarness()
        let missingParent = home.appendingPathComponent("deleted-dir", isDirectory: true)
        let existingParent = home.appendingPathComponent("existing-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: existingParent, withIntermediateDirectories: true)
        let existingFile = existingParent.appendingPathComponent("report.txt")
        try Data("new".utf8).write(to: existingFile)

        let item1 = trash.appendingPathComponent("loader 08-29-33-709", isDirectory: true)
        try FileManager.default.createDirectory(at: item1, withIntermediateDirectories: true)
        store.record(trashPath: item1.path, originalPath: missingParent.appendingPathComponent("loader").path)

        let item2 = trash.appendingPathComponent("report.txt 08-29-33-710.txt")
        try Data("old".utf8).write(to: item2)
        store.record(trashPath: item2.path, originalPath: existingFile.path)

        let orphan = trash.appendingPathComponent("mystery.bin")
        try Data("?".utf8).write(to: orphan)

        let result = fs.restoreFromTrash([item1.path, item2.path, orphan.path])
        XCTAssertEqual(result.failed, ["mystery.bin"])
        XCTAssertEqual(result.restoredPaths.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: missingParent.appendingPathComponent("loader").path))
        XCTAssertEqual(try Data(contentsOf: existingFile), Data("new".utf8))
        let renamedCopy = existingParent.appendingPathComponent("report (2).txt")
        XCTAssertEqual(try Data(contentsOf: renamedCopy), Data("old".utf8))
        XCTAssertNil(store.storedRecord(for: item1.path))
        XCTAssertNil(store.storedRecord(for: item2.path))
    }

    func testTransferOutOfTrashUsesOriginalName() throws {
        let (home, trash, store, fs) = makeTrashHarness()
        let dest = home.appendingPathComponent("Desktop", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let item = trash.appendingPathComponent("README.md 08-29-33-700.md")
        try Data("hello".utf8).write(to: item)
        store.record(trashPath: item.path, originalPath: "/Users/tester/src/README.md")

        let existing = dest.appendingPathComponent("README.md")
        try Data("existing".utf8).write(to: existing)
        XCTAssertEqual(fs.conflicts(sources: [item.path], destination: dest.path), ["README.md"])

        try FileManager.default.removeItem(at: existing)
        let transfer = try fs.transfer(.move, sources: [item.path], to: dest.path, policy: .keepBoth)
        XCTAssertEqual(transfer.moves, [FileMove(from: item.path, to: dest.appendingPathComponent("README.md").path)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("README.md").path))
        XCTAssertNil(store.storedRecord(for: item.path))
    }

    @MainActor
    func testSortKeyLabelsInTrash() {
        XCTAssertEqual(SortKey.location.title(inTrash: false), "Folder path")
        XCTAssertEqual(SortKey.location.title(inTrash: true), "Original location")
        XCTAssertEqual(SortKey.deleted.title(inTrash: true), "Date deleted")
        XCTAssertFalse(SortKey.availableCases(isTrash: false).contains(.deleted))
        XCTAssertTrue(SortKey.availableCases(isTrash: true).contains(.deleted))
    }
}
