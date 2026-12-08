import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Native icons and Quick Look thumbnails behind small bounded caches.
///
/// Memory strategy: type icons are cached per extension (not per file), thumbnails live in an
/// `NSCache` with a byte budget, and only images/videos/PDFs ask Quick Look for a thumbnail.
@MainActor
final class IconProvider {
    static let shared = IconProvider()

    private let typeIcons = NSCache<NSString, NSImage>()
    private let pathIcons = NSCache<NSString, NSImage>()
    private let thumbnails = NSCache<NSString, NSImage>()
    /// List-row bitmaps keyed by their source icon. Keys are weak, so an entry goes away
    /// with the icon it was made from (about 4 KB each while alive).
    private let listBitmaps = NSMapTable<NSImage, NSImage>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: [.strongMemory])

    /// Changes whenever the icon theme does; views that cache icons compare it.
    private(set) var themeRevision = 0

    /// Matches the icon size of Details rows and the Home lists.
    private static let listIconPoints: CGFloat = 18
    private static let listIconScale: CGFloat = 2
    private static let maxListBitmaps = 1024

    private init() {
        typeIcons.countLimit = 256
        pathIcons.countLimit = 256
        thumbnails.totalCostLimit = 48 * 1024 * 1024
    }

    /// The icon as a fixed-size bitmap, for list rows that always draw it at that size.
    ///
    /// Theme icons are SVG. A vector image is rendered again every time a recycled row is
    /// drawn; the bitmap is rendered once and then only copied. Larger views (icon grid,
    /// preview) keep using the vector image so they stay sharp at any size.
    func listSized(_ icon: NSImage) -> NSImage {
        if let hit = listBitmaps.object(forKey: icon) { return hit }
        guard let bitmap = IconRasterizer.bitmap(of: icon, points: Self.listIconPoints,
                                                 scale: Self.listIconScale) else { return icon }
        // Weak-key tables drop dead entries lazily; this keeps the worst case to a few MB.
        if listBitmaps.count >= Self.maxListBitmaps { listBitmaps.removeAllObjects() }
        listBitmaps.setObject(bitmap, forKey: icon)
        return bitmap
    }

    func listIcon(for item: FileItem) -> NSImage {
        listSized(icon(for: item))
    }

    /// Icon for a type or app. Shared instances: never mutate their `size`.
    func icon(for item: FileItem) -> NSImage {
        // Apps carry their own artwork; everything else shares a per-extension icon.
        if item.kind == .app || item.isSymbolicLink {
            return cached(pathIcons, key: item.path) { NSWorkspace.shared.icon(forFile: item.path) }
        }
        if item.isDirectory { return folderIcon }
        let key = "ext:" + item.ext + ":" + item.kind.rawValue
        return cached(typeIcons, key: key) {
            IconThemeManager.shared.fileIcon(forExtension: item.ext, kind: item.kind)
        }
    }

    var folderIcon: NSImage {
        cached(typeIcons, key: "dir_closed") { IconThemeManager.shared.folderIcon(isOpen: false) }
    }

    var folderOpenIcon: NSImage {
        cached(typeIcons, key: "dir_open") { IconThemeManager.shared.folderIcon(isOpen: true) }
    }

    func icon(forVolume path: String) -> NSImage {
        cached(pathIcons, key: "vol:" + path) { IconThemeManager.shared.driveIcon() }
    }

    func quickLinkIcon(_ link: QuickLink) -> NSImage {
        cached(pathIcons, key: "ql:" + link.name) {
            IconThemeManager.shared.quickLinkIcon(name: link.name, icon: link.icon)
        }
    }

    func trashIcon(isEmpty: Bool) -> NSImage {
        cached(pathIcons, key: isEmpty ? "trash:empty" : "trash:full") {
            IconThemeManager.shared.trashIcon(isEmpty: isEmpty)
        }
    }

    /// Drops what can be rebuilt on demand (thumbnails, list bitmaps). Called when the app
    /// goes idle in the background and when macOS reports memory pressure.
    func releaseMemory() {
        thumbnails.removeAllObjects()
        listBitmaps.removeAllObjects()
    }

    func reloadTheme() {
        typeIcons.removeAllObjects()
        pathIcons.removeAllObjects()
        listBitmaps.removeAllObjects()
        IconThemeManager.shared.clearCache()
        themeRevision &+= 1
    }

    private func cached(_ cache: NSCache<NSString, NSImage>, key: String, make: () -> NSImage) -> NSImage {
        if let hit = cache.object(forKey: key as NSString) { return hit }
        let image = make()
        cache.setObject(image, forKey: key as NSString)
        return image
    }

    // MARK: Thumbnails

    /// Callback flavour for recycled collection cells; returns a request to cancel on reuse.
    /// Returns nil (and calls nothing) when the kind doesn't warrant a thumbnail.
    @discardableResult
    func thumbnail(for item: FileItem, points: CGFloat, scale: CGFloat,
                   completion: @escaping @MainActor (NSImage) -> Void) -> QLThumbnailGenerator.Request? {
        guard FileKinds.thumbnailKinds.contains(item.kind), !item.isDirectory else { return nil }
        // Items inside an archive have no file for Quick Look to read; they keep their type icon.
        guard ArchiveService.shared.location(for: item.path) == nil else { return nil }
        let key = Self.key(item, points) as NSString
        if let hit = thumbnails.object(forKey: key) {
            completion(hit)
            return nil
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: item.path), size: CGSize(width: points, height: points),
            scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let rep else { return }
            let image = rep.nsImage
            Task { @MainActor in
                self?.thumbnails.setObject(image, forKey: key, cost: Int(points * points * scale * scale * 4))
                completion(image)
            }
        }
        return request
    }

    func cancel(_ request: QLThumbnailGenerator.Request?) {
        if let request { QLThumbnailGenerator.shared.cancel(request) }
    }

    /// Async flavour for SwiftUI (`.task`), which cancels with the view.
    func thumbnail(for item: FileItem, points: CGFloat, scale: CGFloat) async -> NSImage? {
        guard FileKinds.thumbnailKinds.contains(item.kind), !item.isDirectory else { return nil }
        // Items inside an archive have no file for Quick Look to read; they keep their type icon.
        guard ArchiveService.shared.location(for: item.path) == nil else { return nil }
        let key = Self.key(item, points) as NSString
        if let hit = thumbnails.object(forKey: key) { return hit }
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: item.path), size: CGSize(width: points, height: points),
            scale: scale, representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        let image = rep.nsImage
        thumbnails.setObject(image, forKey: key, cost: Int(points * points * scale * scale * 4))
        return image
    }

    private static func key(_ item: FileItem, _ points: CGFloat) -> String {
        "\(item.path)|\(Int(points))|\(Int(item.modified))"
    }
}

/// Renders an image into a fixed-size bitmap.
enum IconRasterizer {
    /// `nil` when the bitmap cannot be created; callers fall back to the original image.
    static func bitmap(of image: NSImage, points: CGFloat, scale: CGFloat) -> NSImage? {
        let pixels = Int((points * scale).rounded())
        guard pixels > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high

        // The context is sized in pixels, so the image is drawn across the whole pixel rect
        // and the point size is declared on the result (which makes it a 2x image).
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        guard let rendered = context.makeImage() else { return nil }
        return NSImage(cgImage: rendered, size: NSSize(width: points, height: points))
    }
}
