import Foundation

/// Native viewer used in the Details pane for a selected file.
enum PreviewViewerKind: Equatable {
    /// Raster image (including animated GIF / WebP / APNG).
    case rasterImage
    /// SVG vector image.
    case svgImage
    /// PDF document (PDFKit).
    case pdf
    /// Video media (AVKit / AVFoundation).
    case video
    /// Audio media (AVFoundation).
    case audio
    /// Rich Text Format (.rtf).
    case richText
    /// Plain text, source code, CSV/TSV, or plist.
    case text
    /// Font file (.ttf, .otf, .ttc).
    case font
    /// Office, iWork, or 3D USDZ document previewed via Quick Look.
    case quickLookDocument
    /// Folders, apps, archives, executables, and unsupported binaries.
    case none
}

/// Pure classification and text-conversion helpers for the Details pane viewers.
enum PreviewSupport {
    private static let textExtensions: Set<String> = [
        "csv", "tsv", "plist", "strings", "xcconfig", "gitignore", "gitattributes",
        "gitmodules", "editorconfig", "lock", "sum", "mod", "nfo", "srt", "vtt",
        "sub", "tex", "bib", "rst", "adoc", "graphql", "gql", "proto", "prisma",
        "tf", "hcl", "entitlements", "storyboard", "xib", "pbxproj", "resolved"
    ]

    private static let textFilenames: Set<String> = [
        "makefile", "dockerfile", "gemfile", "podfile", "rakefile", "procfile",
        "brewfile", "readme", "license", "notice", "changelog", "authors",
        ".gitignore", ".gitattributes", ".gitmodules", ".editorconfig", ".env",
        ".zshrc", ".bashrc", ".bash_profile", ".zprofile", ".vimrc", ".gitconfig"
    ]

    private static let fontExtensions: Set<String> = ["ttf", "otf", "ttc"]
    private static let rasterExtensions: Set<String> = ["icns"]
    private static let audioExtensions: Set<String> = ["caf", "m4b"]
    private static let quickLookExtensions: Set<String> = [
        "doc", "docx", "odt", "pages",
        "xls", "xlsx", "ods", "numbers",
        "ppt", "pptx", "odp", "key",
        "usdz", "reality"
    ]

    static func viewerKind(for item: FileItem, isArchived: Bool = false) -> PreviewViewerKind {
        guard !item.isDirectory else { return .none }
        let ext = item.ext.lowercased()
        let lowerName = item.name.lowercased()

        // Entries inside archives have no URL on disk; only streamable text previews apply.
        if isArchived {
            return isTextPreviewable(ext: ext, lowerName: lowerName, kind: item.kind) ? .text : .none
        }

        switch item.kind {
        case .image:
            return ext == "svg" ? .svgImage : .rasterImage
        case .pdf:
            return .pdf
        case .video:
            return .video
        case .audio:
            return .audio
        case .text, .code:
            return .text
        case .font:
            return fontExtensions.contains(ext) ? .font : .none
        case .document:
            if ext == "rtf" { return .richText }
            return quickLookExtensions.contains(ext) ? .quickLookDocument : .none
        case .spreadsheet:
            if ext == "csv" || ext == "tsv" { return .text }
            return quickLookExtensions.contains(ext) ? .quickLookDocument : .none
        case .presentation:
            return quickLookExtensions.contains(ext) ? .quickLookDocument : .none
        case .file:
            if isTextPreviewable(ext: ext, lowerName: lowerName, kind: item.kind) { return .text }
            if rasterExtensions.contains(ext) { return .rasterImage }
            if audioExtensions.contains(ext) { return .audio }
            if quickLookExtensions.contains(ext) { return .quickLookDocument }
            return .none
        case .folder, .drive, .app, .archive, .diskImage, .executable:
            return .none
        }
    }

    static func isTextPreviewable(ext: String, lowerName: String, kind: FileKind) -> Bool {
        if kind == .text || kind == .code { return true }
        if textExtensions.contains(ext) { return true }
        if ext == "csv" || ext == "tsv" { return true }
        return textFilenames.contains(lowerName)
    }

    /// Converts binary or XML property list data into readable XML text (capped at `maxBytes`).
    static func plistXMLString(from data: Data, maxBytes: Int = 64 * 1024) -> String? {
        guard !data.isEmpty, data.count <= 512 * 1024 else { return nil }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let xmlData = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else {
            return nil
        }
        let clipped = xmlData.prefix(maxBytes)
        return String(decoding: clipped, as: UTF8.self)
    }
}
