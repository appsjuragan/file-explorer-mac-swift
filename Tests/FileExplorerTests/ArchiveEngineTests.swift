import XCTest
@testable import FileExplorer

/// End-to-end checks of the built-in archive engine against real archives produced by the
/// reference tools (see ArchiveFixtures). Every format is listed and fully extracted, and
/// the bytes are compared with the known content.
final class ArchiveEngineTests: XCTestCase {
    private var workFolder = ""
    private let service = ArchiveService()

    override func setUpWithError() throws {
        workFolder = NSTemporaryDirectory() + "FileExplorerTests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: workFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: workFolder)
    }

    // MARK: Expected content

    /// The tree stored in every fixture: relative path → bytes.
    private static let expectedFiles: [String: [UInt8]] = [
        "hello.txt": Array(String(repeating: "Hello archive world\n", count: 50).utf8),
        "docs/readme.md": Array(("# Readme\n" + String(repeating: "lorem ipsum dolor sit amet ", count: 400)).utf8),
        "docs/deep/unicode-héllo-日本.txt": Array("unicode name\n".utf8),
        "empty.txt": [],
        "data.bin": (0..<20_000).map { UInt8(truncatingIfNeeded: $0 * 7 + $0 / 3) }
    ]

    // MARK: Helpers

    private func fixture(_ name: String) throws -> String {
        let encoded = try XCTUnwrap(ArchiveFixtures.base64[name], "missing fixture \(name)")
        let data = try XCTUnwrap(Data(base64Encoded: encoded), "invalid Base64 for \(name)")
        let path = workFolder + "/" + name
        try data.write(to: URL(fileURLWithPath: path))
        return path
    }

    /// Decompresses a gzip fixture with the engine's own gzip decoder (disc images are stored gzipped).
    private func gunzippedFixture(_ name: String, as outputName: String) throws -> String {
        let compressed = try RandomAccessFile(path: fixture(name))
        let source = GzipSource(try FileRangeSource(file: compressed, offset: 0, length: compressed.size))
        var output = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64 * 1024)
        defer { buffer.deallocate() }
        while true {
            let count = try source.read(into: buffer, count: 64 * 1024)
            if count == 0 { break }
            output.append(buffer, count: count)
        }
        let path = workFolder + "/" + outputName
        try output.write(to: URL(fileURLWithPath: path))
        return path
    }

    /// Lists the archive, extracts all of it, and compares every expected file byte for byte.
    private func assertRoundTrip(_ archivePath: String, password: String? = nil,
                                 file: StaticString = #filePath, line: UInt = #line) throws {
        let root = ArchiveLocation(archivePath: archivePath, innerPath: "")
        let names = Set(try service.list(root, password: password).map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["hello.txt", "docs", "empty.txt", "data.bin"]), "top level was \(names.sorted())", file: file, line: line)
        let nested = try service.list(ArchiveLocation(archivePath: archivePath, innerPath: "docs/deep"), password: password)
        XCTAssertEqual(nested.map(\.name), ["unicode-héllo-日本.txt"], file: file, line: line)

        let destination = workFolder + "/out-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
        let summary = try service.extract(archivePath: archivePath, innerPaths: nil, to: destination, wrapInFolder: true,
                                          password: password, cancellation: nil, progress: nil)
        let folder = try XCTUnwrap(summary.created.first, file: file, line: line)
        for (relativePath, expected) in Self.expectedFiles {
            let data = try Data(contentsOf: URL(fileURLWithPath: folder + "/" + relativePath))
            XCTAssertEqual([UInt8](data), expected, "content of \(relativePath)", file: file, line: line)
        }
        XCTAssertEqual(summary.files, Self.expectedFiles.count, file: file, line: line)
    }

    private func assertFailure(_ code: ArchiveError.Code, file: StaticString = #filePath, line: UInt = #line,
                               _ work: () throws -> Void) {
        do {
            try work()
            XCTFail("expected an error", file: file, line: line)
        } catch let error as ArchiveError {
            XCTAssertEqual(error.code, code, error.message, file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    // MARK: ZIP

    func testZipDeflate() throws {
        try assertRoundTrip(fixture("plain.zip"))
    }

    func testZipLegacyEncryption() throws {
        try assertRoundTrip(fixture("zipcrypto.zip"), password: "secret")
    }

    func testZipAES256() throws {
        try assertRoundTrip(fixture("aes256.zip"), password: "secret")
    }

    func testZipPasswordErrors() throws {
        let path = try fixture("aes256.zip")
        let destination = workFolder + "/denied"
        try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
        assertFailure(.passwordRequired) {
            _ = try service.extract(archivePath: path, innerPaths: nil, to: destination, wrapInFolder: true,
                                    password: nil, cancellation: nil, progress: nil)
        }
        assertFailure(.wrongPassword) {
            _ = try service.extract(archivePath: path, innerPaths: nil, to: destination, wrapInFolder: true,
                                    password: "not-it", cancellation: nil, progress: nil)
        }
        // A failed extraction leaves nothing behind.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination), [])
    }

    /// Entries that try to leave the destination ("zip slip") are never listed or written.
    func testZipSlipIsRefused() throws {
        let path = try fixture("slip.zip")
        let names = try service.list(ArchiveLocation(archivePath: path, innerPath: ""), password: nil).map(\.name).sorted()
        XCTAssertEqual(names, ["abs.txt", "ok.txt"])          // "/abs.txt" is made relative; the ".." ones are dropped
        let destination = workFolder + "/slip-out"
        try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
        let summary = try service.extract(archivePath: path, innerPaths: nil, to: destination, wrapInFolder: true,
                                          password: nil, cancellation: nil, progress: nil)
        XCTAssertEqual(summary.skipped, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workFolder + "/evil.txt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination + "/evil.txt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination + "/evil2.txt"))
    }

    // MARK: TAR

    func testTarGzip() throws {
        try assertRoundTrip(fixture("ustar.tar.gz"))
        try assertRoundTrip(fixture("pax.tar.gz"))
    }

    func testPlainTar() throws {
        try assertRoundTrip(gunzippedFixture("ustar.tar.gz", as: "plain.tar"))
    }

    // MARK: 7z

    func testSevenZipLZMA2() throws {
        try assertRoundTrip(fixture("lzma2.7z"))
    }

    func testSevenZipLZMA() throws {
        try assertRoundTrip(fixture("lzma.7z"))
    }

    func testSevenZipEncryptedHeaders() throws {
        let path = try fixture("enc-headers.7z")
        let root = ArchiveLocation(archivePath: path, innerPath: "")
        assertFailure(.passwordRequired) { _ = try service.list(root, password: nil) }
        assertFailure(.wrongPassword) { _ = try service.list(root, password: "wrong") }
        try assertRoundTrip(path, password: "pässw0rd")
    }

    // MARK: RAR

    func testRar5() throws {
        try assertRoundTrip(fixture("r5.rar"))
    }

    func testRar5Solid() throws {
        try assertRoundTrip(fixture("r5-solid.rar"))
    }

    func testRar5EncryptedContent() throws {
        try assertRoundTrip(fixture("r5-enc.rar"), password: "secret")
    }

    func testRar5EncryptedHeaders() throws {
        let path = try fixture("r5-enc-headers.rar")
        let root = ArchiveLocation(archivePath: path, innerPath: "")
        assertFailure(.passwordRequired) { _ = try service.list(root, password: nil) }
        assertFailure(.wrongPassword) { _ = try service.list(root, password: "wrong") }
        try assertRoundTrip(path, password: "secret")
    }

    /// RAR 4: listing (including the compact Unicode names) and stored entries.
    func testLegacyRarStoredEntries() throws {
        let path = try fixture("legacy4.rar")
        let root = ArchiveLocation(archivePath: path, innerPath: "")
        XCTAssertEqual(try service.list(root, password: nil).map(\.name).sorted(), ["dir", "plain.txt"])
        let inner = try service.list(ArchiveLocation(archivePath: path, innerPath: "dir"), password: nil)
        XCTAssertEqual(inner.map(\.name), ["héllo-日本.txt"])
        let bytes = try service.readPrefix(ArchiveLocation(archivePath: path, innerPath: "plain.txt"), maxBytes: 1_024, password: nil)
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), String(repeating: "hello rar4 stored\n", count: 10))
    }

    // MARK: Disc images

    func testIso9660WithRockRidgeAndJoliet() throws {
        try assertRoundTrip(gunzippedFixture("jr.iso.gz", as: "jr.iso"))
    }

    func testUDF() throws {
        // The generator stores this tree's names in UDF without the non-Latin characters,
        // so only the plain files are compared here.
        let path = try gunzippedFixture("udf.iso.gz", as: "udf.iso")
        let bytes = try service.readPrefix(ArchiveLocation(archivePath: path, innerPath: "hello.txt"), maxBytes: 4_096, password: nil)
        XCTAssertEqual(bytes, Self.expectedFiles["hello.txt"])
        let data = try service.readPrefix(ArchiveLocation(archivePath: path, innerPath: "data.bin"), maxBytes: 64_000, password: nil)
        XCTAssertEqual(data, Self.expectedFiles["data.bin"])
    }

    // MARK: Browsing and safety rules

    func testLocationSplitsArchiveAndInnerPath() throws {
        let path = try fixture("plain.zip")
        XCTAssertEqual(service.location(for: path), ArchiveLocation(archivePath: path, innerPath: ""))
        XCTAssertEqual(service.location(for: path + "/docs/deep"), ArchiveLocation(archivePath: path, innerPath: "docs/deep"))
        XCTAssertNil(service.location(for: workFolder))
        XCTAssertNil(service.location(for: workFolder + "/missing.zip/inside"))
    }

    func testSelectedItemsExtractIntoDestination() throws {
        let path = try fixture("plain.zip")
        let destination = workFolder + "/picked"
        try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
        let summary = try service.extract(archivePath: path, innerPaths: ["docs/deep", "hello.txt"], to: destination,
                                          wrapInFolder: false, password: nil, cancellation: nil, progress: nil)
        XCTAssertEqual(Set(summary.created), [destination + "/deep", destination + "/hello.txt"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination + "/deep/unicode-héllo-日本.txt"))
        // Extracting again keeps both copies instead of overwriting.
        let again = try service.extract(archivePath: path, innerPaths: ["hello.txt"], to: destination,
                                        wrapInFolder: false, password: nil, cancellation: nil, progress: nil)
        XCTAssertEqual(again.created, [destination + "/hello (2).txt"])
    }

    func testPathSanitising() {
        XCTAssertEqual(ArchivePath.components("a/b/c.txt"), ["a", "b", "c.txt"])
        XCTAssertEqual(ArchivePath.components("/abs/./x"), ["abs", "x"])
        XCTAssertEqual(ArchivePath.components("C:/Users/x"), ["Users", "x"])
        XCTAssertNil(ArchivePath.components("../x"))
        XCTAssertNil(ArchivePath.components("a/../../x"))
        XCTAssertEqual(ArchivePath.components("./"), [])
    }

    func testSymbolicLinksMustStayInside() {
        XCTAssertTrue(DiskExtractionConsumer.linkStaysInside(linkPath: "a/b/link", target: "../c/file"))
        XCTAssertTrue(DiskExtractionConsumer.linkStaysInside(linkPath: "link", target: "docs/readme.md"))
        XCTAssertFalse(DiskExtractionConsumer.linkStaysInside(linkPath: "a/link", target: "../../outside"))
        XCTAssertFalse(DiskExtractionConsumer.linkStaysInside(linkPath: "a/link", target: "/etc/passwd"))
    }

    func testArchiveNamesAreRecognised() {
        for name in ["a.zip", "A.7Z", "b.rar", "c.tar", "d.tar.gz", "e.tgz", "f.iso"] {
            XCTAssertTrue(ArchiveService.isArchiveName(name), name)
        }
        for name in ["notes.txt", "photo.gz", "archive", "movie.mp4"] {
            XCTAssertFalse(ArchiveService.isArchiveName(name), name)
        }
    }
}
