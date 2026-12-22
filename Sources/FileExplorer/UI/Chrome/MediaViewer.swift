import AppKit
import SwiftUI

/// The Gallery's viewer: one picture, video or audio file over the whole window, with a strip
/// of the others below. ← and → move through them, Esc closes.
struct MediaViewer: View {
    @ObservedObject var model: ExplorerModel
    let item: FileItem

    @State private var payload: PreviewPayload?
    @State private var pixelSize: CGSize?
    @State private var placeholder: NSImage?
    @State private var cannotShow = false

    private static let maxImagePixels: CGFloat = 4096

    var body: some View {
        VStack(spacing: 0) {
            topBar
            stage
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            MediaFilmstrip(model: model, item: item)
                .frame(height: 90)
                .background(Color(white: 0.12))
        }
        .background(Color(white: 0.2))
        .background(MediaViewerKeys(onStep: { model.stepViewer(by: $0) }, onClose: { model.closeViewer() }))
        .environment(\.colorScheme, .dark)
        .accessibilityAddTraits(.isModal)
        .task(id: item) { await load() }
        .onDisappear { payload?.tearDown() }
    }

    private var topBar: some View {
        ZStack {
            Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 90)                  // clear of the window buttons
            HStack {
                Spacer()
                Button { model.closeViewer() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close (Esc)")
                .accessibilityLabel("Close")
            }
            .padding(.trailing, 10)
        }
        .foregroundStyle(.white)
        .frame(height: 44)
    }

    @ViewBuilder
    private var stage: some View {
        switch payload {
        case .image(let image, isAnimated: true):
            NativeImageViewer(image: image, isAnimated: true, maxHeight: .infinity)
        case .image(let image, isAnimated: false):
            still(image)
        case .video(let player, let aspectRatio):
            NativeVideoPlayerView(player: player, aspectRatio: aspectRatio, maxHeight: .infinity)
        case .audio(let controller, let artwork, let title, let artist):
            VStack(spacing: 16) {
                Image(nsImage: artwork ?? IconProvider.shared.icon(for: item))
                    .resizable().scaledToFit().frame(maxWidth: 360, maxHeight: 360)
                NativeAudioPlayerView(controller: controller, title: title, artist: artist).frame(maxWidth: 440)
            }
        default:
            if cannotShow {
                VStack(spacing: 12) {
                    Image(nsImage: placeholder ?? IconProvider.shared.icon(for: item))
                        .resizable().scaledToFit().frame(maxWidth: 360, maxHeight: 360)
                    Text("This file can't be shown here.").font(.system(size: 13)).foregroundStyle(.secondary)
                    Button("Open in default app") {
                        if let error = SystemActions.open(item.path) { model.flash(error) }
                    }
                }
            } else if let placeholder {
                still(placeholder)
            } else {
                ProgressView()
            }
        }
    }

    /// Fills the stage, but doesn't blow a small picture up beyond its own size.
    private func still(_ image: NSImage) -> some View {
        Image(nsImage: image).resizable().scaledToFit()
            .border(Color.white.opacity(0.85), width: 1)
            .frame(maxWidth: pixelSize?.width ?? .infinity, maxHeight: pixelSize?.height ?? .infinity)
            .accessibilityLabel(item.name)
    }

    private func load() async {
        payload?.tearDown()
        payload = nil
        pixelSize = nil
        cannotShow = false
        placeholder = IconProvider.shared.cachedThumbnail(for: item, points: GridStyle.make(for: .gallery).icon)
        // Holding an arrow key moves on before this ends, so big files passed over are never opened.
        try? await Task.sleep(nanoseconds: 80_000_000)
        guard !Task.isCancelled else { return }

        let screen = model.window?.screen ?? NSScreen.main
        let screenPixels = max(screen?.frame.width ?? 0, screen?.frame.height ?? 0) * (screen?.backingScaleFactor ?? 2)
        let loaded = await PreviewLoader.loadMedia(item, maxPixels: min(screenPixels, Self.maxImagePixels))
        guard !Task.isCancelled else {
            loaded?.payload.tearDown()
            return
        }
        if let width = loaded?.facts.pixelWidth, let height = loaded?.facts.pixelHeight {
            pixelSize = CGSize(width: width, height: height)
        }
        payload = loaded?.payload
        cannotShow = loaded == nil
    }
}

// MARK: - Keys

/// Arrow keys and Esc for the viewer, wherever the focus is: a video player that was clicked
/// would otherwise use the arrows to seek.
private struct MediaViewerKeys: NSViewRepresentable {
    let onStep: (Int) -> Void
    let onClose: () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onStep = onStep
        view.onClose = onClose
    }

    final class KeyView: NSView {
        var onStep: ((Int) -> Void)?
        var onClose: (() -> Void)?
        private var monitor: Any?
        private weak var previousResponder: NSResponder?

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, monitor == nil else { return }
            // Keys typed now must not reach the file list behind the viewer.
            previousResponder = window.firstResponder
            window.makeFirstResponder(self)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, self.handle(event) else { return event }
                return nil
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            guard newWindow == nil, let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
            // Not when the viewer closed because a text field is being used now.
            if let window, !(window.firstResponder is NSText), let previousResponder { window.makeFirstResponder(previousResponder) }
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return false }
            switch event.keyCode {
            case 123: onStep?(-1)                          // ←
            case 124: onStep?(1)                           // →
            case 53: onClose?()                            // Esc
            default: return false
            }
            return true
        }
    }
}

// MARK: - Filmstrip

/// The row of thumbnails under the viewer: the gallery's recycled cells in one horizontal line.
private struct MediaFilmstrip: NSViewRepresentable {
    @ObservedObject var model: ExplorerModel
    let item: FileItem

    func makeCoordinator() -> Controller { Controller(model: model) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.sync(to: item) }

    @MainActor
    final class Controller: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        let scroll = NSScrollView()
        private let model: ExplorerModel
        private let collection = NSCollectionView()
        private let style = GridStyle.filmstrip
        private var items: [FileItem] = []
        private var lastVersion = -1

        init(model: ExplorerModel) {
            self.model = model
            super.init()
            let layout = NSCollectionViewFlowLayout()
            layout.scrollDirection = .horizontal
            layout.itemSize = style.cell
            layout.minimumLineSpacing = style.columnGap
            layout.sectionInset = NSEdgeInsets(top: style.inset, left: style.inset, bottom: style.inset, right: style.inset)
            collection.collectionViewLayout = layout
            collection.dataSource = self
            collection.delegate = self
            collection.isSelectable = true
            collection.allowsEmptySelection = false
            collection.backgroundColors = [.clear]
            collection.register(GridCell.self, forItemWithIdentifier: GridCell.id)
            scroll.appearance = NSAppearance(named: .darkAqua)
            scroll.drawsBackground = false
            scroll.hasHorizontalScroller = true
            scroll.documentView = collection
        }

        func sync(to item: FileItem) {
            let isFirstShow = lastVersion == -1
            if model.listVersion != lastVersion {
                lastVersion = model.listVersion
                items = model.viewerMediaItems
                collection.reloadData()
            }
            guard let index = items.firstIndex(where: { $0.path == item.path }) else { return }
            let target: Set<IndexPath> = [IndexPath(item: index, section: 0)]
            guard collection.selectionIndexPaths != target else { return }
            collection.selectionIndexPaths = target
            guard isFirstShow else {
                collection.scrollToItems(at: target, scrollPosition: .centeredHorizontally)
                return
            }
            // The strip has no size yet; scroll once it has been laid out.
            DispatchQueue.main.async { [collection] in
                collection.scrollToItems(at: target, scrollPosition: .centeredHorizontally)
            }
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

        func collectionView(_ collectionView: NSCollectionView,
                            itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            guard let cell = collectionView.makeItem(withIdentifier: GridCell.id, for: indexPath) as? GridCell else {
                return NSCollectionViewItem()
            }
            cell.configure(item: items[indexPath.item], style: style, scale: collectionView.window?.backingScaleFactor ?? 2)
            return cell
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            if let index = indexPaths.first?.item { model.showInViewer(items[index]) }
        }
    }
}
