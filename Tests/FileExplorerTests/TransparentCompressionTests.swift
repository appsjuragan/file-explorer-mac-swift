import XCTest
@testable import FileExplorer

/// Round trips real files through the file system's transparent compression. These are
/// the tests that prove the on-disk format written by `TransparentCompression` is accepted
/// by the macOS they run on: every compressed file is read back through the system.
final class TransparentCompressionTests: XCTestCase {
    private var workFolder = ""
    private let sampleLine = "The quick brown fox jumps over the lazy dog. 0123456789\n"

    override func setUpWithError() throws {
        workFolder = NSTemporaryDirectory() + "FileExplorerCompression-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: workFolder, withIntermediateDirectories: true)
        let values = try URL(fileURLWithPath: workFolder).resourceValues(forKeys: [.volumeSupportsCompressionKey])
        try XCTSkipUnless(values.volumeSupportsCompression == true,
                          "The temporary folder is not on a volume with transparent compression.")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: workFolder)
    }

    // MARK: Format

    func testForkHeaderTrailerAndAttributeLayout() {
        let header = TransparentCompression.Layout.forkHeader(trailerOffset: 0x1234)
        XCTAssertEqual(header.count, 0x104)
        XCTAssertEqual(Array(header[0..<16]), [0, 0, 1, 0, 0, 0, 0x12, 0x34, 0, 0, 0x11, 0x34, 0, 0, 0, 0x32])
        XCTAssertEqual(Array(header[0x100..<0x104]), [0, 0, 0x11, 0x30])
        XCTAssertEqual(TransparentCompression.Layout.trailer.count, TransparentCompression.Layout.trailerSize)

        let attribute = TransparentCompression.Layout.attributeHeader(type: 4, uncompressedSize: 0x1_0000_0002)
        XCTAssertEqual(attribute, [0x66, 0x70, 0x6D, 0x63, 4, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0])
        XCTAssertEqual(TransparentCompression.Layout.blockCount(forSize: 1), 1)
        XCTAssertEqual(TransparentCompression.Layout.blockCount(forSize: 0x10000), 1)
        XCTAssertEqual(TransparentCompression.Layout.blockCount(forSize: 0x10001), 2)
    }

    // MARK: Round trips

    /// Several 64 KiB blocks, stored in the resource fork.
    func testLargeFileRoundTrip() throws {
        try assertRoundTrip(name: "large.txt", content: Data(String(repeating: sampleLine, count: 7000).utf8))
    }

    /// Small enough to live inside the attribute.
    func testSmallFileRoundTrip() throws {
        try assertRoundTrip(name: "small.txt", content: Data(String(repeating: "abc ", count: 200).utf8))
    }

    /// Too short for zlib to shrink: stored as is inside the attribute, which still frees its disk block.
    func testTinyFileRoundTrip() throws {
        try assertRoundTrip(name: "tiny.bin", content: Data([3, 141, 59, 26, 53, 58, 97, 93, 238, 46]))
    }

    func testRandomDataIsLeftUntouched() throws {
        var bytes = [UInt8](repeating: 0, count: 300_000)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        let path = try write("random.bin", Data(bytes))

        XCTAssertEqual(TransparentCompression.rewriteFile(at: path, action: .compress), .skipped(.notCompressible))
        XCTAssertFalse(isCompressed(path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data(bytes))
        XCTAssertEqual(try leftovers(), [])
    }

    func testMetadataSurvivesCompression() throws {
        let path = try write("notes.txt", Data(String(repeating: sampleLine, count: 2000).utf8))
        let modified = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified, .posixPermissions: 0o640], ofItemAtPath: path)
        let note = Array("kept".utf8)
        XCTAssertEqual(setxattr(path, "com.example.note", note, note.count, 0, 0), 0)

        guard case .changed = TransparentCompression.rewriteFile(at: path, action: .compress) else {
            return XCTFail("The file was not compressed.")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        XCTAssertEqual((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                       modified.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        var read = [UInt8](repeating: 0, count: 16)
        let length = getxattr(path, "com.example.note", &read, read.count, 0, 0)
        XCTAssertEqual(Array(read.prefix(max(0, length))), note)
    }

    func testFolderRunCompressesNestedFilesAndMarksFolders() throws {
        let tree = workFolder + "/tree"
        try FileManager.default.createDirectory(atPath: tree + "/deep", withIntermediateDirectories: true)
        let content = Data(String(repeating: sampleLine, count: 3000).utf8)
        _ = try write("tree/a.txt", content)
        _ = try write("tree/deep/b.txt", content)

        let compressed = TransparentCompression.run(.compress, roots: [tree], cancellation: ArchiveCancellation(), progress: nil)
        XCTAssertEqual(compressed.changed, 2)
        XCTAssertEqual(compressed.failed, 0)
        XCTAssertGreaterThan(compressed.bytesSaved, 0)

        let service = FileSystemService()
        XCTAssertEqual(try service.readDirectory(workFolder).first { $0.name == "tree" }?.storage, .compressed)
        let inside = try service.readDirectory(tree)
        XCTAssertEqual(inside.first { $0.name == "a.txt" }?.storage, .compressed)
        XCTAssertEqual(inside.first { $0.name == "deep" }?.storage, .compressed)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: tree + "/deep/b.txt")), content)

        let restored = TransparentCompression.run(.decompress, roots: [tree], cancellation: ArchiveCancellation(), progress: nil)
        XCTAssertEqual(restored.changed, 2)
        XCTAssertEqual(try service.readDirectory(tree).first { $0.name == "a.txt" }?.storage, .plain)
        XCTAssertEqual(try service.readDirectory(workFolder).first { $0.name == "tree" }?.storage, .plain)
    }

    // MARK: Helpers

    private func assertRoundTrip(name: String, content: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        let path = try write(name, content)
        let url = URL(fileURLWithPath: path)

        let compressed = TransparentCompression.rewriteFile(at: path, action: .compress)
        guard case .changed(let bytesBefore, let bytesAfter) = compressed else {
            return XCTFail("Compressing gave \(compressed)", file: file, line: line)
        }
        XCTAssertLessThan(bytesAfter, bytesBefore, file: file, line: line)
        XCTAssertTrue(isCompressed(path), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: url), content, file: file, line: line)
        XCTAssertEqual(TransparentCompression.rewriteFile(at: path, action: .compress),
                       .skipped(.alreadyInWantedState), file: file, line: line)

        let decompressed = TransparentCompression.rewriteFile(at: path, action: .decompress)
        guard case .changed = decompressed else {
            return XCTFail("Decompressing gave \(decompressed)", file: file, line: line)
        }
        XCTAssertFalse(isCompressed(path), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: url), content, file: file, line: line)
        XCTAssertEqual(try leftovers(), [], file: file, line: line)
    }

    /// Written and flushed, so the file has its disk blocks before it is measured.
    private func write(_ name: String, _ content: Data) throws -> String {
        let path = workFolder + "/" + name
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: nil))
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.write(contentsOf: content)
        try handle.synchronize()
        try handle.close()
        return path
    }

    private func isCompressed(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_flags & UInt32(UF_COMPRESSED) != 0
    }

    /// Temporary replacement files that should never outlive an operation.
    private func leftovers() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: workFolder).filter { $0.hasSuffix(".fe-rewrite") }
    }
}
