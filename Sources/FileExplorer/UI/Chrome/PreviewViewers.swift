import AppKit
import AVFoundation
import AVKit
import Combine
import CoreText
import ImageIO
import PDFKit
import Quartz
import SwiftUI

// MARK: - Loaded payload & metadata

struct PreviewMediaFacts: Equatable {
    var pixelWidth: Int?
    var pixelHeight: Int?
    var duration: TimeInterval?
    var pageCount: Int?
    var fontName: String?
}

enum PreviewPayload {
    case image(NSImage, isAnimated: Bool)
    case pdf(PDFDocument)
    case video(AVPlayer, aspectRatio: CGFloat)
    case audio(AudioPreviewController, artwork: NSImage?, title: String?, artist: String?)
    case richText(NSAttributedString)
    case text(String, isTruncated: Bool)
    case font(NSFont, displayName: String)
    case quickLook(URL)

    /// Compact header mode gives tall/interactive viewers room without a large redundant icon.
    var usesCompactHeader: Bool {
        switch self {
        case .pdf, .richText, .text, .font, .quickLook:
            return true
        case .image, .video, .audio:
            return false
        }
    }

    /// Image and video viewers replace the static thumbnail in the header directly.
    var replacesHeaderArtwork: Bool {
        switch self {
        case .image, .video:
            return true
        case .pdf, .audio, .richText, .text, .font, .quickLook:
            return false
        }
    }

    @MainActor
    func tearDown() {
        switch self {
        case .video(let player, _):
            player.pause()
            player.replaceCurrentItem(with: nil)
        case .audio(let controller, _, _, _):
            controller.stop()
        case .image, .pdf, .richText, .text, .font, .quickLook:
            break
        }
    }
}

// MARK: - Loaders

@MainActor
enum PreviewLoader {
    /// Larger files are only shown downsampled, or as a Quick Look thumbnail.
    nonisolated private static let maxInMemoryImageBytes: Int64 = 25 * 1024 * 1024
    nonisolated private static let maxRichTextBytes = 2 * 1024 * 1024

    private enum LoadedImageBacking: Sendable {
        case cgImage(CGImage)
        case rawData(Data)
    }

    /// A picture, video or audio file, ready to show. `nil` when macOS can't read it.
    static func loadMedia(_ item: FileItem, maxPixels: CGFloat) async -> (payload: PreviewPayload, facts: PreviewMediaFacts)? {
        var facts = PreviewMediaFacts()
        let url = URL(fileURLWithPath: item.path)
        switch PreviewSupport.viewerKind(for: item) {
        case .rasterImage:
            guard let loaded = await loadRasterImage(path: item.path, fileSize: item.size, maxPixels: maxPixels) else { return nil }
            facts.pixelWidth = loaded.width
            facts.pixelHeight = loaded.height
            return (.image(loaded.image, isAnimated: loaded.isAnimated), facts)
        case .svgImage:
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            guard let image = await IconProvider.shared.thumbnail(for: item, points: maxPixels / scale, scale: scale) else { return nil }
            return (.image(image, isAnimated: false), facts)
        case .video:
            guard let media = await inspectMedia(path: item.path, includeVideoTrack: true, includeMetadata: false) else { return nil }
            facts.duration = media.duration
            facts.pixelWidth = media.dimensions.map { Int($0.width.rounded()) }
            facts.pixelHeight = media.dimensions.map { Int($0.height.rounded()) }
            let ratio = media.dimensions.map { $0.width / max(1, $0.height) } ?? (16.0 / 9.0)
            return (.video(AVPlayer(url: url), aspectRatio: ratio), facts)
        case .audio:
            guard let media = await inspectMedia(path: item.path, includeVideoTrack: false, includeMetadata: true) else { return nil }
            facts.duration = media.duration
            return (.audio(AudioPreviewController(url: url, duration: media.duration),
                           artwork: media.artwork, title: media.title, artist: media.artist), facts)
        default:
            return nil
        }
    }

    private static func loadRasterImage(path: String, fileSize: Int64, maxPixels: CGFloat) async -> (image: NSImage, isAnimated: Bool, width: Int?, height: Int?)? {
        let result: (backing: LoadedImageBacking, isAnimated: Bool, width: Int?, height: Int?)? = await Task.detached(priority: .utility) {
            let url = URL(fileURLWithPath: path)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                guard fileSize <= maxInMemoryImageBytes,
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                return (.rawData(data), false, nil, nil)
            }

            let size = MediaShapes.pixelSize(of: source)
            let width = size.map { Int($0.width) }
            let height = size.map { Int($0.height) }

            let frameCount = CGImageSourceGetCount(source)
            if frameCount > 1 && fileSize <= maxInMemoryImageBytes,
               let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
                return (.rawData(data), true, width, height)
            }

            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return (.cgImage(cgImage), false, width ?? cgImage.width, height ?? cgImage.height)
            }

            guard fileSize <= maxInMemoryImageBytes,
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return (.rawData(data), false, width, height)
        }.value

        guard let result else { return nil }
        let image: NSImage?
        switch result.backing {
        case .cgImage(let cgImage):
            image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        case .rawData(let data):
            image = NSImage(data: data)
        }
        guard let image else { return nil }
        return (image, result.isAnimated, result.width, result.height)
    }

    static func loadPDF(path: String) async -> (document: PDFDocument, pageCount: Int)? {
        let data: Data? = await Task.detached(priority: .utility) {
            let url = URL(fileURLWithPath: path)
            return try? Data(contentsOf: url, options: .mappedIfSafe)
        }.value
        guard let data, let document = PDFDocument(data: data), document.pageCount > 0 else { return nil }
        return (document, document.pageCount)
    }

    struct MediaLoadResult {
        var isPlayable: Bool
        var duration: TimeInterval?
        var dimensions: CGSize?
        var artwork: NSImage?
        var title: String?
        var artist: String?
    }

    static func inspectMedia(path: String, includeVideoTrack: Bool, includeMetadata: Bool) async -> MediaLoadResult? {
        let url = URL(fileURLWithPath: path)
        let asset = AVURLAsset(url: url)
        do {
            let playable = try await asset.load(.isPlayable)
            guard playable else { return nil }

            let cmDuration = try await asset.load(.duration)
            let seconds = (cmDuration.isNumeric && cmDuration.seconds.isFinite && cmDuration.seconds > 0)
                ? cmDuration.seconds : nil

            var dimensions: CGSize?
            if includeVideoTrack {
                let tracks = try await asset.loadTracks(withMediaType: .video)
                if let track = tracks.first {
                    let natural = try await track.load(.naturalSize)
                    let transform = try await track.load(.preferredTransform)
                    let transformed = natural.applying(transform)
                    let w = abs(transformed.width)
                    let h = abs(transformed.height)
                    if w > 0 && h > 0 { dimensions = CGSize(width: w, height: h) }
                }
            }

            var artwork: NSImage?
            var title: String?
            var artist: String?
            if includeMetadata {
                let items = try await asset.load(.commonMetadata)
                for item in items {
                    switch item.commonKey {
                    case .commonKeyArtwork?:
                        if artwork == nil, let data = try? await item.load(.dataValue) {
                            artwork = NSImage(data: data)
                        }
                    case .commonKeyTitle?:
                        if title == nil {
                            title = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    case .commonKeyArtist?:
                        if artist == nil {
                            artist = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    default:
                        break
                    }
                }
            }

            return MediaLoadResult(
                isPlayable: true,
                duration: seconds,
                dimensions: dimensions,
                artwork: artwork,
                title: title?.isEmpty == true ? nil : title,
                artist: artist?.isEmpty == true ? nil : artist
            )
        } catch {
            return nil
        }
    }

    static func loadRichText(path: String) async -> NSAttributedString? {
        let data: Data? = await Task.detached(priority: .utility) {
            let url = URL(fileURLWithPath: path)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? Int, size <= maxRichTextBytes else { return nil }
            return try? Data(contentsOf: url, options: .mappedIfSafe)
        }.value
        guard let data else { return nil }
        return NSAttributedString(rtf: data, documentAttributes: nil)
    }

    static func loadFont(path: String) async -> (font: NSFont, displayName: String)? {
        let loaded: (cgFont: CGFont, descriptorName: String?)? = await Task.detached(priority: .utility) {
            let url = URL(fileURLWithPath: path)
            guard let provider = CGDataProvider(url: url as CFURL),
                  let cgFont = CGFont(provider) else { return nil }
            let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
            let descriptorName = descriptors?.first.flatMap {
                CTFontDescriptorCopyAttribute($0, kCTFontDisplayNameAttribute) as? String
            }
            return (cgFont, descriptorName)
        }.value
        guard let loaded else { return nil }
        let ctFont = CTFontCreateWithGraphicsFont(loaded.cgFont, 18, nil, nil)
        let nsFont = ctFont as NSFont
        let displayName = loaded.descriptorName ?? (loaded.cgFont.fullName as String?) ?? nsFont.displayName ?? PathUtils.basename(path)
        return (nsFont, displayName)
    }
}

// MARK: - Audio Controller

@MainActor
final class AudioPreviewController: ObservableObject {
    private let player: AVPlayer
    private var timeObserver: Any?
    private var endCancellable: AnyCancellable?

    @Published private(set) var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    let duration: TimeInterval

    init(url: URL, duration: TimeInterval?) {
        let item = AVPlayerItem(url: url)
        self.player = AVPlayer(playerItem: item)
        self.duration = max(0, duration ?? 0)

        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        self.timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in
                guard let self, seconds.isFinite else { return }
                self.currentTime = max(0, seconds)
            }
        }

        self.endCancellable = NotificationCenter.default
            .publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.isPlaying = false
                self.currentTime = 0
                self.player.seek(to: .zero)
            }
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if duration > 0 && currentTime >= duration - 0.1 {
                player.seek(to: .zero)
                currentTime = 0
            }
            player.play()
            isPlaying = true
        }
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, duration))
        currentTime = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player.pause()
        isPlaying = false
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
        endCancellable?.cancel()
        endCancellable = nil
        player.replaceCurrentItem(with: nil)
    }
}

// MARK: - Viewer Views

struct NativeImageViewer: View {
    @Environment(\.theme) private var theme
    let image: NSImage
    let isAnimated: Bool
    var maxHeight: CGFloat = 260

    var body: some View {
        Group {
            if isAnimated {
                AnimatedNSImageView(image: image)
            } else {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: maxHeight)
        .background(
            RoundedRectangle(cornerRadius: theme.capped(6))
                .fill(Color.primary.opacity(0.04))
        )
        .clipShape(RoundedRectangle(cornerRadius: theme.capped(6)))
        .overlay(
            RoundedRectangle(cornerRadius: theme.capped(6))
                .stroke(theme.border.opacity(0.5), lineWidth: 1)
        )
    }
}

private struct AnimatedNSImageView: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.animates = true
        view.imageScaling = .scaleProportionallyDown
        view.imageAlignment = .alignCenter
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.image = image
        return view
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        if nsView.image !== image {
            nsView.image = image
        }
        nsView.animates = true
    }
}

struct NativePDFViewer: View {
    @Environment(\.theme) private var theme
    let document: PDFDocument
    @State private var currentPage = 1
    @State private var pageNavigationRequest: Int?

    private var pageCount: Int { max(1, document.pageCount) }

    var body: some View {
        VStack(spacing: 6) {
            PDFKitView(
                document: document,
                currentPage: $currentPage,
                pageNavigationRequest: $pageNavigationRequest
            )
            .frame(height: 360)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: theme.capped(6)))
            .overlay(
                RoundedRectangle(cornerRadius: theme.capped(6))
                    .stroke(theme.border.opacity(0.6), lineWidth: 1)
            )

            if pageCount > 1 {
                HStack(spacing: 10) {
                    Button {
                        pageNavigationRequest = max(1, currentPage - 1)
                    } label: {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .disabled(currentPage <= 1)

                    Text("Page \(currentPage) of \(pageCount)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    Button {
                        pageNavigationRequest = min(pageCount, currentPage + 1)
                    } label: {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .disabled(currentPage >= pageCount)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument
    @Binding var currentPage: Int
    @Binding var pageNavigationRequest: Int?

    func makeCoordinator() -> Coordinator { Coordinator(currentPage: $currentPage) }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = .clear
        view.document = document
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document !== document {
            nsView.document = document
            nsView.goToFirstPage(nil)
        }
        if let target = pageNavigationRequest,
           let page = nsView.document?.page(at: target - 1) {
            nsView.go(to: page)
            DispatchQueue.main.async { pageNavigationRequest = nil }
        }
    }

    @MainActor
    final class Coordinator {
        private var currentPage: Binding<Int>
        private var cancellable: AnyCancellable?

        init(currentPage: Binding<Int>) {
            self.currentPage = currentPage
        }

        func attach(to view: PDFView) {
            cancellable = NotificationCenter.default
                .publisher(for: .PDFViewPageChanged, object: view)
                .receive(on: RunLoop.main)
                .sink { [weak self, weak view] _ in
                    guard let self, let view,
                          let page = view.currentPage,
                          let doc = view.document else { return }
                    let idx = doc.index(for: page)
                    if idx != NSNotFound {
                        self.currentPage.wrappedValue = idx + 1
                    }
                }
        }
    }
}

struct NativeVideoPlayerView: View {
    @Environment(\.theme) private var theme
    let player: AVPlayer
    let aspectRatio: CGFloat
    var maxHeight: CGFloat = 260

    private var boundedAspectRatio: CGFloat {
        min(max(aspectRatio, 0.5), 3.0)
    }

    var body: some View {
        AVKitPlayerRepresentable(player: player)
            .aspectRatio(boundedAspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity, minHeight: 150, maxHeight: maxHeight)
            .background(Color.black.opacity(0.9))
            .clipShape(RoundedRectangle(cornerRadius: theme.capped(6)))
            .overlay(
                RoundedRectangle(cornerRadius: theme.capped(6))
                    .stroke(theme.border.opacity(0.6), lineWidth: 1)
            )
    }
}

private struct AVKitPlayerRepresentable: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}

struct NativeAudioPlayerView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var controller: AudioPreviewController
    let title: String?
    let artist: String?

    @State private var isScrubbing = false
    @State private var scrubValue: TimeInterval = 0

    private var displayedTime: TimeInterval {
        isScrubbing ? scrubValue : controller.currentTime
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if title != nil || artist != nil {
                VStack(alignment: .leading, spacing: 1) {
                    if let title {
                        Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    }
                    if let artist {
                        Text(artist).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    controller.togglePlayPause()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(theme.accent.opacity(0.18)))
                        .foregroundStyle(theme.accent)
                }
                .buttonStyle(.plain)
                .help(controller.isPlaying ? "Pause" : "Play")

                VStack(spacing: 2) {
                    if controller.duration > 0 {
                        Slider(
                            value: Binding(
                                get: { displayedTime },
                                set: { scrubValue = $0 }
                            ),
                            in: 0...controller.duration,
                            onEditingChanged: { editing in
                                if editing {
                                    scrubValue = controller.currentTime
                                    isScrubbing = true
                                } else {
                                    controller.seek(to: scrubValue)
                                    isScrubbing = false
                                }
                            }
                        )
                        .controlSize(.small)
                    }

                    HStack {
                        Text(Formatting.duration(displayedTime))
                        Spacer()
                        Text(Formatting.duration(controller.duration))
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: theme.capped(6))
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.capped(6))
                .stroke(theme.border.opacity(0.5), lineWidth: 1)
        )
    }
}

struct NativeRichTextViewer: View {
    @Environment(\.theme) private var theme
    let attributedText: NSAttributedString

    var body: some View {
        RichTextScrollView(attributedText: attributedText)
            .frame(height: 280)
            .background(
                RoundedRectangle(cornerRadius: theme.capped(6))
                    .fill(Color.primary.opacity(0.04))
            )
            .clipShape(RoundedRectangle(cornerRadius: theme.capped(6)))
            .overlay(
                RoundedRectangle(cornerRadius: theme.capped(6))
                    .stroke(theme.border.opacity(0.5), lineWidth: 1)
            )
    }
}

private struct RichTextScrollView: NSViewRepresentable {
    let attributedText: NSAttributedString

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.usesAdaptiveColorMappingForDarkAppearance = true
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textStorage?.setAttributedString(attributedText)

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        if textView.attributedString() != attributedText {
            textView.textStorage?.setAttributedString(attributedText)
        }
    }
}

struct NativeFontViewer: View {
    @Environment(\.theme) private var theme
    let font: NSFont
    let displayName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(displayName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("Aa Bb Cc Dd Ee Ff Gg")
                .font(Font(sized(20)))
            Text("0123456789 !@#$%&*()")
                .font(Font(sized(15)))
            Text("The quick brown fox jumps over the lazy dog.")
                .font(Font(sized(14)))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: theme.capped(6))
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.capped(6))
                .stroke(theme.border.opacity(0.5), lineWidth: 1)
        )
    }

    private func sized(_ points: CGFloat) -> NSFont {
        NSFont(descriptor: font.fontDescriptor, size: points) ?? font
    }
}

struct NativeTextViewer: View {
    @Environment(\.theme) private var theme
    let text: String
    let isTruncated: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if text.isEmpty {
                Text("Empty file")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: theme.capped(6))
                            .fill(Color.primary.opacity(0.05))
                    )
            } else {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: theme.capped(6))
                            .fill(Color.primary.opacity(0.05))
                    )
                if isTruncated {
                    Text("Showing first 64 KB")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct NativeQuickLookView: View {
    @Environment(\.theme) private var theme
    let url: URL

    var body: some View {
        QuickLookRepresentable(url: url)
            .frame(height: 300)
            .clipShape(RoundedRectangle(cornerRadius: theme.capped(6)))
            .overlay(
                RoundedRectangle(cornerRadius: theme.capped(6))
                    .stroke(theme.border.opacity(0.5), lineWidth: 1)
            )
    }
}

private struct QuickLookRepresentable: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var currentURL: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 280, height: 300), style: .compact) ?? QLPreviewView()
        view.autostarts = true
        view.shouldCloseWithWindow = false
        context.coordinator.currentURL = url
        view.previewItem = url as QLPreviewItem
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        if context.coordinator.currentURL != url {
            context.coordinator.currentURL = url
            nsView.previewItem = url as QLPreviewItem
        }
    }

    static func dismantleNSView(_ nsView: QLPreviewView, coordinator: Coordinator) {
        nsView.close()
        coordinator.currentURL = nil
    }
}
