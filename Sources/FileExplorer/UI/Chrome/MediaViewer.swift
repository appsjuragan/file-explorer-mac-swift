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
    @State private var zoom: CGFloat = 1
    @State private var dragOffset: CGSize = .zero

    private static let maxImagePixels: CGFloat = 4096

    var body: some View {
        VStack(spacing: 0) {
            topBar
            stage
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if isImageShown {
                        MediaViewerGestures(
                            zoom: $zoom,
                            dragOffset: $dragOffset,
                            onSwipe: { model.stepViewer(by: $0) },
                            onZoomDelta: { delta in animateZoom(to: clampZoom(zoom + delta)) },
                            onResetZoom: { animateZoom(to: 1) })
                    }
                }
                .overlay {
                    if isImageShown {
                        ViewerNavButtons(onPrevious: { model.stepViewer(by: -1) },
                                         onNext: { model.stepViewer(by: 1) })
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if isImageShown && zoom != 1 {
                        Button { animateZoom(to: 1) } label: {
                            Text("100%").font(.system(size: 11, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 5)
                        }
                        .buttonStyle(.bordered)
                        .padding(10)
                    }
                }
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
        .onChange(of: item) { _ in animateZoom(to: 1) }
    }

    private var isImageShown: Bool {
        if case .image = payload { return true }
        return false
    }

    private func clampZoom(_ value: CGFloat) -> CGFloat { min(max(value, 1), 8) }

    private func animateZoom(to value: CGFloat) {
        withAnimation(.easeOut(duration: 0.15)) { zoom = value }
        if value == 1 { withAnimation(.easeOut(duration: 0.15)) { dragOffset = .zero } }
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
    /// Pinch-zoom scales it; when zoomed the image can be dragged around.
    private func still(_ image: NSImage) -> some View {
        Image(nsImage: image).resizable().scaledToFit()
            .scaleEffect(zoom)
            .offset(dragOffset)
            .border(Color.white.opacity(0.85), width: 1)
            .frame(maxWidth: pixelSize?.width ?? .infinity, maxHeight: pixelSize?.height ?? .infinity)
            .clipShape(Rectangle())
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

// MARK: - Gestures

/// Touchpad gestures over the image stage: two-finger horizontal swipe moves to the previous
/// or next picture, pinch zooms in and out, and a two-finger tap (or double click) resets.
/// SwiftUI's own gesture modifiers don't cover scroll-wheel swipes, so this watches raw events.
private struct MediaViewerGestures: NSViewRepresentable {
    @Binding var zoom: CGFloat
    @Binding var dragOffset: CGSize
    let onSwipe: (Int) -> Void
    let onZoomDelta: (CGFloat) -> Void
    let onResetZoom: () -> Void

    func makeNSView(context: Context) -> GestureView {
        let view = GestureView()
        view.onSwipe = onSwipe
        view.onZoomDelta = onZoomDelta
        view.onResetZoom = onResetZoom
        return view
    }

    func updateNSView(_ view: GestureView, context: Context) {
        view.onSwipe = onSwipe
        view.onZoomDelta = onZoomDelta
        view.onResetZoom = onResetZoom
        view.zoom = zoom
        view.dragOffset = $dragOffset
    }

    final class GestureView: NSView {
        var onSwipe: ((Int) -> Void)?
        var onZoomDelta: ((CGFloat) -> Void)?
        var onResetZoom: (() -> Void)?
        var zoom: CGFloat = 1
        var dragOffset: Binding<CGSize>?
        private var swipeAccumulator: CGFloat = 0
        private var lastDragPoint: NSPoint?

        override func scrollWheel(with event: NSEvent) {
            // Precise deltas = trackpad; also accept horizontal wheel swipes from mice.
            let horizontal = event.isDirectionInvertedFromDevice
                ? -event.scrollingDeltaX : event.scrollingDeltaX
            if event.phase == .began { swipeAccumulator = 0 }
            if event.momentumPhase == .began { swipeAccumulator = 0 }
            // While zoomed in, two-finger scrolling pans the picture instead of navigating.
            if zoom > 1 {
                guard var offset = dragOffset?.wrappedValue else { return }
                offset.width += horizontal
                offset.height -= event.scrollingDeltaY
                dragOffset?.wrappedValue = offset
                return
            }
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
                swipeAccumulator += horizontal
                // Only step once the swipe is decisive, then lock until the gesture ends.
                if abs(swipeAccumulator) > 40 {
                    onSwipe?(swipeAccumulator < 0 ? 1 : -1)
                    swipeAccumulator = -1_000_000
                }
            }
        }

        override func magnify(with event: NSEvent) {
            switch event.phase {
            case .began, .changed:
                let newZoom = zoom + event.magnification * 4
                if newZoom < 1 { onResetZoom?() } else { onZoomDelta?(event.magnification * 4) }
            case .ended:
                if event.magnification < 0.02 { onResetZoom?() }
            default:
                break
            }
        }

        override func smartMagnify(with event: NSEvent) { onResetZoom?() }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { onResetZoom?() }
            lastDragPoint = convert(event.locationInWindow, from: nil)
        }

        override func mouseDragged(with event: NSEvent) {
            guard zoom > 1, let binding = dragOffset else { return }
            let point = convert(event.locationInWindow, from: nil)
            if let last = lastDragPoint {
                binding.wrappedValue = CGSize(width: binding.wrappedValue.width + point.x - last.x,
                                              height: binding.wrappedValue.height + point.y - last.y)
            }
            lastDragPoint = point
        }

        override func mouseUp(with event: NSEvent) { lastDragPoint = nil }

        override func otherMouseDown(with event: NSEvent) { onResetZoom?() }

        override var acceptsFirstResponder: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { self }
    }
}

/// Auto-hiding previous / next chevrons over the image stage: they fade in when the mouse
/// moves over the viewer and fade out after a moment of stillness, like Quick Look.
private struct ViewerNavButtons: NSViewRepresentable {
    let onPrevious: () -> Void
    let onNext: () -> Void

    func makeNSView(context: Context) -> NavButtonHost { NavButtonHost(onPrevious: onPrevious, onNext: onNext) }
    func updateNSView(_ view: NavButtonHost, context: Context) {
        view.onPrevious = onPrevious
        view.onNext = onNext
    }

    @MainActor
    final class NavButtonHost: NSView {
        var onPrevious: (() -> Void)?
        var onNext: (() -> Void)?
        private let previousButton = NavButton(symbol: "chevron.left", help: "Previous (←)")
        private let nextButton = NavButton(symbol: "chevron.right", help: "Next (→)")
        private var hideTimer: Timer?

        init(onPrevious: (() -> Void)?, onNext: (() -> Void)?) {
            self.onPrevious = onPrevious
            self.onNext = onNext
            super.init(frame: .zero)
            addTrackingArea(NSTrackingArea(rect: .zero,
                                           options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self))
            for button in [previousButton, nextButton] {
                button.target = self
                button.action = button === previousButton ? #selector(previousTapped) : #selector(nextTapped)
                button.translatesAutoresizingMaskIntoConstraints = false
                addSubview(button)
                NSLayoutConstraint.activate([
                    button.centerYAnchor.constraint(equalTo: centerYAnchor),
                    button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                ])
            }
            NSLayoutConstraint.activate([
                nextButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            ])
            alphaValue = 0
        }

        required init?(coder: NSCoder) { fatalError("unsupported") }

        override func mouseMoved(with event: NSEvent) { revealTemporarily() }
        override func mouseEntered(with event: NSEvent) { revealTemporarily() }
        override func mouseExited(with event: NSEvent) { hideNow() }

        private func revealTemporarily() {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                animator().alphaValue = 1
            }
            hideTimer?.invalidate()
            hideTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
                DispatchQueue.main.async { self?.hideNow() }
            }
        }

        private func hideNow() {
            guard !previousButton.isHighlighted, !nextButton.isHighlighted else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                animator().alphaValue = 0
            }
        }

        @objc private func previousTapped() { onPrevious?() }
        @objc private func nextTapped() { onNext?() }
    }

    @MainActor
    final class NavButton: NSButton {
        init(symbol: String, help: String) {
            super.init(frame: .zero)
            self.toolTip = help
            self.isBordered = false
            self.bezelStyle = .regularSquare
            self.image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?
                .withSymbolConfiguration(.init(pointSize: 22, weight: .bold))
            self.contentTintColor = .white
            self.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
            self.layer?.cornerRadius = 10
            self.wantsLayer = true
            self.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 38), heightAnchor.constraint(equalToConstant: 38)])
        }

        required init?(coder: NSCoder) { fatalError("unsupported") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            let dark = NSAppearance(named: .darkAqua)
            window.appearance = window.appearance ?? dark
        }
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
