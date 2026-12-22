import XCTest
@testable import FileExplorer

final class PreviewSupportTests: XCTestCase {
    private func makeItem(name: String, ext: String, kind: FileKind, isDirectory: Bool = false) -> FileItem {
        FileItem(
            name: name,
            path: "/tmp/\(name)",
            isDirectory: isDirectory,
            isSymbolicLink: false,
            size: 1024,
            modified: 0,
            created: 0,
            ext: ext,
            isHidden: false,
            kind: kind
        )
    }

    func testViewerKindClassificationForCommonNativeTypes() {
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "photo.png", ext: "png", kind: .image)), .rasterImage)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "photo.heic", ext: "heic", kind: .image)), .rasterImage)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "icon.svg", ext: "svg", kind: .image)), .svgImage)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "app.icns", ext: "icns", kind: .file)), .rasterImage)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "manual.pdf", ext: "pdf", kind: .pdf)), .pdf)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "clip.mp4", ext: "mp4", kind: .video)), .video)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "song.m4a", ext: "m4a", kind: .audio)), .audio)
        XCTAssertEqual(FileKinds.classify(isDirectory: false, ext: "caf", name: "voice.caf"), .audio)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "notes.rtf", ext: "rtf", kind: .document)), .richText)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "table.csv", ext: "csv", kind: .spreadsheet)), .text)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "Info.plist", ext: "plist", kind: .file)), .text)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "Makefile", ext: "", kind: .file)), .text)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "font.ttf", ext: "ttf", kind: .font)), .font)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "deck.key", ext: "key", kind: .presentation)), .quickLookDocument)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "model.usdz", ext: "usdz", kind: .file)), .quickLookDocument)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "docs", ext: "", kind: .folder, isDirectory: true)), .none)
    }

    func testArchivedItemsOnlyAllowTextPreviews() {
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "photo.png", ext: "png", kind: .image), isArchived: true), .none)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "manual.pdf", ext: "pdf", kind: .pdf), isArchived: true), .none)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "README.md", ext: "md", kind: .text), isArchived: true), .text)
        XCTAssertEqual(PreviewSupport.viewerKind(for: makeItem(name: "data.csv", ext: "csv", kind: .spreadsheet), isArchived: true), .text)
    }

    func testBinaryPlistConvertsToXMLText() throws {
        let dict: [String: Any] = ["CFBundleName": "File Explorer", "LSMinimumSystemVersion": "13.0"]
        let binaryData = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        let xml = PreviewSupport.plistXMLString(from: binaryData)
        XCTAssertNotNil(xml)
        XCTAssertTrue(xml?.contains("<key>CFBundleName</key>") == true)
        XCTAssertTrue(xml?.contains("<string>File Explorer</string>") == true)
    }

    func testDurationAndDimensionsFormatting() {
        XCTAssertEqual(Formatting.duration(0), "0:00")
        XCTAssertEqual(Formatting.duration(5), "0:05")
        XCTAssertEqual(Formatting.duration(222), "3:42")
        XCTAssertEqual(Formatting.duration(3729), "1:02:09")
        XCTAssertEqual(Formatting.dimensions(width: 1920, height: 1080), "1920 × 1080")
    }
}
