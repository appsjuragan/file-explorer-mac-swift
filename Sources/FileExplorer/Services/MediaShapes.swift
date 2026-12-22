import Darwin
import Foundation
import ImageIO

/// Reads how tall pictures and videos are for their width, from file headers only.
enum MediaShapes {
    /// Height ÷ width by path. Files that don't tell, and audio, are left out.
    static func ratios(of items: [FileItem]) async -> [String: CGFloat] {
        let onDisk = items.filter { isDownloaded($0.path) }
        let images = onDisk.filter { $0.kind == .image }
        var sizes = await Task.detached(priority: .utility) {
            concurrentMap(images.count) { (images[$0].path, pixelSize(ofImageAt: images[$0].path)) }
        }.value
        await withTaskGroup(of: (String, CGSize?).self) { group in
            for video in onDisk where video.kind == .video {
                group.addTask {
                    (video.path, await PreviewLoader.inspectMedia(path: video.path, includeVideoTrack: true,
                                                                  includeMetadata: false)?.dimensions)
                }
            }
            for await size in group { sizes.append(size) }
        }
        var ratios: [String: CGFloat] = [:]
        for case let (path, size?) in sizes where size.width > 0 && size.height > 0 { ratios[path] = size.height / size.width }
        return ratios
    }

    /// Reading a cloud file that is not on this Mac would download it.
    private static func isDownloaded(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) == 0
    }

    private static func pixelSize(ofImageAt path: String) -> CGSize? {
        CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).flatMap { pixelSize(of: $0) }
    }

    /// Size as shown: photos taken in portrait store their pixels sideways.
    static func pixelSize(of source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
}
