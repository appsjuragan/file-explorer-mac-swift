import AVFoundation
import SwiftUI

/// Details pane: native file viewer (images, PDF, audio, video, RTF, text/code, fonts,
/// Quick Look documents) and key file metadata for the single selected item.
struct PreviewPane: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel

    @State private var thumbnail: NSImage?
    @State private var info: PropertyInfo?
    @State private var folderSize: FolderSize?
    @State private var payload: PreviewPayload?
    @State private var mediaFacts = PreviewMediaFacts()

    private var subject: String? {
        if model.selection.count == 1 { return model.selection.first }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let path = subject, let item = model.item(at: path) {
                    headerSection(item)
                    viewerSection
                    facts
                    Color.clear.frame(height: 0).task(id: path) { await load(item) }
                } else if model.selection.count > 1 {
                    Text("\(model.selection.count) items selected").font(.system(size: 13, weight: .semibold))
                } else {
                    Text("Select a file to see its details.").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.sidebar)
        .onChange(of: subject) { newSubject in
            if newSubject == nil {
                resetState()
            }
        }
        .onDisappear {
            resetState()
        }
    }

    // MARK: - Header & Viewer

    @ViewBuilder
    private func headerSection(_ item: FileItem) -> some View {
        if let payload, payload.replacesHeaderArtwork {
            VStack(spacing: 8) {
                primaryMediaHeader(payload)
                titleBlock(item, alignment: .center)
            }
            .frame(maxWidth: .infinity)
        } else if let payload, payload.usesCompactHeader {
            HStack(spacing: 10) {
                Image(nsImage: IconProvider.shared.icon(for: item))
                    .resizable().scaledToFit().frame(width: 36, height: 36)
                titleBlock(item, alignment: .leading)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if case .audio(_, let artwork, _, _) = payload {
            VStack(spacing: 8) {
                if let artwork {
                    Image(nsImage: artwork)
                        .resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 140)
                        .clipShape(RoundedRectangle(cornerRadius: theme.capped(6)))
                } else {
                    Image(nsImage: IconProvider.shared.icon(for: item))
                        .resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 96)
                }
                titleBlock(item, alignment: .center)
            }
            .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: 8) {
                Image(nsImage: thumbnail ?? IconProvider.shared.icon(for: item))
                    .resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 160)
                titleBlock(item, alignment: .center)
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func primaryMediaHeader(_ payload: PreviewPayload) -> some View {
        switch payload {
        case .image(let image, let isAnimated):
            NativeImageViewer(image: image, isAnimated: isAnimated)
        case .video(let player, let aspectRatio):
            NativeVideoPlayerView(player: player, aspectRatio: aspectRatio)
        default:
            EmptyView()
        }
    }

    private func titleBlock(_ item: FileItem, alignment: TextAlignment) -> some View {
        VStack(alignment: alignment == .center ? .center : .leading, spacing: 2) {
            Text(item.name)
                .font(.system(size: 13, weight: .semibold))
                .multilineTextAlignment(alignment)
                .textSelection(.enabled)
            Text(FileKinds.label(for: item))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var viewerSection: some View {
        if let payload {
            switch payload {
            case .image, .video:
                EmptyView()
            case .pdf(let document):
                NativePDFViewer(document: document)
            case .audio(let controller, _, let title, let artist):
                NativeAudioPlayerView(controller: controller, title: title, artist: artist)
            case .richText(let attributed):
                NativeRichTextViewer(attributedText: attributed)
            case .text(let text, let isTruncated):
                NativeTextViewer(text: text, isTruncated: isTruncated)
            case .font(let font, let displayName):
                NativeFontViewer(font: font, displayName: displayName)
            case .quickLook(let url):
                NativeQuickLookView(url: url)
            }
        }
    }

    // MARK: - Facts

    @ViewBuilder
    private var facts: some View {
        if let info {
            VStack(alignment: .leading, spacing: 6) {
                if let w = mediaFacts.pixelWidth, let h = mediaFacts.pixelHeight {
                    fact("Dimensions", Formatting.dimensions(width: w, height: h))
                }
                if let duration = mediaFacts.duration {
                    fact("Duration", Formatting.duration(duration))
                }
                if let pages = mediaFacts.pageCount {
                    fact("Pages", Formatting.grouped(Int64(pages)))
                }
                fact("Size", info.isDirectory ? folderText : Formatting.bytes(info.size))
                if let deletedAt = info.deletedAt {
                    fact("Date deleted", Formatting.dateTime(deletedAt))
                }
                fact("Date modified", Formatting.dateTime(info.modified))
                fact("Date created", Formatting.dateTime(info.created))
                if let originalLocation = info.originalLocation {
                    fact("Original location", Formatting.abbreviatingHome(originalLocation, home: model.homeDir))
                } else {
                    fact("Location", Formatting.abbreviatingHome(info.parent, home: model.homeDir))
                }
            }
        }
    }

    private var folderText: String {
        guard let folderSize else { return "Calculating…" }
        return Formatting.bytes(folderSize.size) + (folderSize.complete ? "" : "+")
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12)).textSelection(.enabled).lineLimit(3)
        }
    }

    // MARK: - Loading

    private func resetState() {
        payload?.tearDown()
        payload = nil
        thumbnail = nil
        info = nil
        folderSize = nil
        mediaFacts = PreviewMediaFacts()
    }

    private func load(_ item: FileItem) async {
        resetState()
        // Holding an arrow key moves on before this ends, so big files passed over are never opened.
        try? await Task.sleep(nanoseconds: 80_000_000)
        guard !Task.isCancelled else { return }
        info = await model.loadProperties(item.path)
        guard !Task.isCancelled else { return }

        if item.isDirectory {
            folderSize = await model.loadFolderSize(item.path)
            return
        }

        let isArchived = ArchiveService.shared.location(for: item.path) != nil
        let viewerKind = PreviewSupport.viewerKind(for: item, isArchived: isArchived)
        let scale = NSScreen.main?.backingScaleFactor ?? 2

        switch viewerKind {
        case .rasterImage:
            if let loaded = await PreviewLoader.loadRasterImage(path: item.path, fileSize: item.size) {
                guard !Task.isCancelled else { return }
                mediaFacts.pixelWidth = loaded.width
                mediaFacts.pixelHeight = loaded.height
                payload = .image(loaded.image, isAnimated: loaded.isAnimated)
            } else {
                thumbnail = await IconProvider.shared.thumbnail(for: item, points: 160, scale: scale)
            }

        case .svgImage:
            if let svgThumb = await IconProvider.shared.thumbnail(for: item, points: 360, scale: scale) {
                guard !Task.isCancelled else { return }
                payload = .image(svgThumb, isAnimated: false)
            }

        case .pdf:
            if let pdf = await PreviewLoader.loadPDF(path: item.path) {
                guard !Task.isCancelled else { return }
                mediaFacts.pageCount = pdf.pageCount
                payload = .pdf(pdf.document)
            } else {
                thumbnail = await IconProvider.shared.thumbnail(for: item, points: 160, scale: scale)
            }

        case .video:
            if let media = await PreviewLoader.inspectMedia(path: item.path, includeVideoTrack: true, includeMetadata: false) {
                guard !Task.isCancelled else { return }
                mediaFacts.duration = media.duration
                if let size = media.dimensions {
                    mediaFacts.pixelWidth = Int(size.width.rounded())
                    mediaFacts.pixelHeight = Int(size.height.rounded())
                }
                let player = AVPlayer(url: URL(fileURLWithPath: item.path))
                let ratio = media.dimensions.map { $0.width / max(1, $0.height) } ?? (16.0 / 9.0)
                payload = .video(player, aspectRatio: ratio)
            } else {
                thumbnail = await IconProvider.shared.thumbnail(for: item, points: 160, scale: scale)
            }

        case .audio:
            if let media = await PreviewLoader.inspectMedia(path: item.path, includeVideoTrack: false, includeMetadata: true) {
                guard !Task.isCancelled else { return }
                mediaFacts.duration = media.duration
                let controller = AudioPreviewController(url: URL(fileURLWithPath: item.path), duration: media.duration)
                payload = .audio(controller, artwork: media.artwork, title: media.title, artist: media.artist)
            }

        case .richText:
            if let attributed = await PreviewLoader.loadRichText(path: item.path) {
                guard !Task.isCancelled else { return }
                payload = .richText(attributed)
            }

        case .text:
            if let text = await model.loadTextPreview(item.path) {
                guard !Task.isCancelled else { return }
                payload = .text(text, isTruncated: text.utf8.count >= 64 * 1024)
            }

        case .font:
            if let loaded = await PreviewLoader.loadFont(path: item.path) {
                guard !Task.isCancelled else { return }
                mediaFacts.fontName = loaded.displayName
                payload = .font(loaded.font, displayName: loaded.displayName)
            }

        case .quickLookDocument:
            guard !Task.isCancelled else { return }
            payload = .quickLook(URL(fileURLWithPath: item.path))

        case .none:
            thumbnail = await IconProvider.shared.thumbnail(for: item, points: 160, scale: scale)
        }
    }
}
