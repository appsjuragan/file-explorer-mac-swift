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
    @State private var stageSize: CGSize = .zero

    private static let maxImagePixels: CGFloat = 4096
    private static let minZoom: CGFloat = 1
    private static let maxZoom: CGFloat = 8
    private static let doubleClickZoom: CGFloat = 2

    var body: some View {
        VStack(spacing: 0) {
            topBar
            GeometryReader { geo in
                let currentStageSize = CGSize(width: max(0, geo.size.width - 48),
                                              height: max(0, geo.size.height - 16))
                let nav = navigationState
                ZStack {
                    stage(stageSize: currentStageSize)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    MediaViewerGestures(
                        interceptsPointer: isImageShown,
                        canZoom: isStillImageShown,
                        zoom: zoom,
                        dragOffset: dragOffset,
                        stageSize: currentStageSize,
                        baseImageSize: fittedImageSize(in: currentStageSize),
                        onSwipe: { model.stepViewer(by: $0) },
                        onTransformChange: { newZoom, newOffset in
                            zoom = newZoom
                            dragOffset = newOffset
                        },
                        onToggleZoom: {
                            toggleZoom(stageSize: currentStageSize)
                        }
                    )
                    ViewerNavButtons(
                        canPrevious: nav.canPrevious,
                        canNext: nav.canNext,
                        onPrevious: { model.stepViewer(by: -1) },
                        onNext: { model.stepViewer(by: 1) }
                    )
                }
                .onAppear { stageSize = currentStageSize }
                .onChange(of: currentStageSize) { newSize in
                    stageSize = newSize
                    dragOffset = clampedOffset(dragOffset, zoom: zoom, stageSize: newSize)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isStillImageShown && zoom > 1.001 {
                    Button { animateZoom(to: 1) } label: {
                        Text("\(Int((zoom * 100).rounded()))%")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.bordered)
                    .help("Reset zoom to fit (double-click)")
                    .padding(.trailing, 20)
                    .padding(.bottom, 12)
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
        .onChange(of: item) { _ in
            zoom = 1
            dragOffset = .zero
        }
    }

    private var isImageShown: Bool {
        if case .image = payload { return true }
        return false
    }

    private var isStillImageShown: Bool {
        if case .image(_, isAnimated: false) = payload { return true }
        return false
    }

    private var navigationState: (canPrevious: Bool, canNext: Bool) {
        let shown = model.viewerMediaItems
        guard let index = shown.firstIndex(where: { $0.path == item.path }) else { return (false, false) }
        return (index > 0, index < shown.count - 1)
    }

    private func fittedImageSize(in size: CGSize) -> CGSize {
        let natural: CGSize
        if let pixelSize, pixelSize.width > 0, pixelSize.height > 0 {
            natural = pixelSize
        } else if case .image(let img, _) = payload, img.size.width > 0, img.size.height > 0 {
            natural = img.size
        } else {
            return size
        }
        guard size.width > 0, size.height > 0 else { return natural }
        // Mirror still(_:): never scale a small image above its natural pixel size at 1x.
        let maxW = min(size.width, natural.width)
        let maxH = min(size.height, natural.height)
        let scale = min(maxW / natural.width, maxH / natural.height)
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }

    private func clampedOffset(_ offset: CGSize, zoom: CGFloat, stageSize: CGSize) -> CGSize {
        Self.clampOffset(offset, zoom: zoom, stageSize: stageSize, baseImageSize: fittedImageSize(in: stageSize))
    }

    fileprivate static func clampOffset(_ offset: CGSize, zoom: CGFloat, stageSize: CGSize, baseImageSize: CGSize) -> CGSize {
        guard zoom > 1.001, stageSize.width > 0, stageSize.height > 0 else { return .zero }
        let maxX = max(0, (baseImageSize.width * zoom - stageSize.width) / 2)
        let maxY = max(0, (baseImageSize.height * zoom - stageSize.height) / 2)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    private func toggleZoom(stageSize: CGSize) {
        if zoom > 1.001 {
            animateZoom(to: 1)
        } else {
            animateZoom(to: Self.doubleClickZoom)
        }
    }

    private func animateZoom(to value: CGFloat) {
        let target = min(max(value, Self.minZoom), Self.maxZoom)
        let targetOffset = clampedOffset(target == 1 ? .zero : dragOffset, zoom: target, stageSize: stageSize)
        withAnimation(.easeOut(duration: 0.16)) {
            zoom = target
            dragOffset = targetOffset
        }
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
    private func stage(stageSize: CGSize) -> some View {
        switch payload {
        case .image(let image, isAnimated: true):
            NativeImageViewer(image: image, isAnimated: true, maxHeight: .infinity)
        case .image(let image, isAnimated: false):
            still(image, zoomable: true)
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
                still(placeholder, zoomable: false)
            } else {
                ProgressView()
            }
        }
    }

    /// Fills the stage, but doesn't blow a small picture up beyond its own size.
    /// Pinch-zoom scales it; when zoomed the image can be dragged or scrolled around.
    private func still(_ image: NSImage, zoomable: Bool) -> some View {
        Image(nsImage: image).resizable().scaledToFit()
            .border(Color.white.opacity(0.85), width: 1)
            .frame(maxWidth: pixelSize?.width ?? .infinity, maxHeight: pixelSize?.height ?? .infinity)
            .scaleEffect(zoomable ? zoom : 1)
            .offset(zoomable ? dragOffset : .zero)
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

/// Touchpad and mouse gestures over the viewer stage: two-finger horizontal swipe moves to the
/// previous or next item (once per gesture, ignoring momentum), pinch zooms multiplicatively
/// (1x–8x) without lag, two-finger scroll or drag pans smoothly inside image bounds when zoomed,
/// and double-click / smart zoom toggles between fit and 2x.
private struct MediaViewerGestures: NSViewRepresentable {
    let interceptsPointer: Bool
    let canZoom: Bool
    let zoom: CGFloat
    let dragOffset: CGSize
    let stageSize: CGSize
    let baseImageSize: CGSize
    let onSwipe: (Int) -> Void
    let onTransformChange: (CGFloat, CGSize) -> Void
    let onToggleZoom: () -> Void

    func makeNSView(context: Context) -> GestureView {
        let view = GestureView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: GestureView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: GestureView) {
        view.interceptsPointer = interceptsPointer
        view.canZoom = canZoom
        view.stageSize = stageSize
        view.baseImageSize = baseImageSize
        view.onSwipe = onSwipe
        view.onTransformChange = onTransformChange
        view.onToggleZoom = onToggleZoom
        view.syncTransform(zoom: zoom, offset: dragOffset)
    }

    final class GestureView: NSView {
        private enum ScrollAxis { case undetermined, horizontal, vertical }

        var interceptsPointer = true
        var canZoom = true
        var stageSize: CGSize = .zero
        var baseImageSize: CGSize = .zero
        var onSwipe: ((Int) -> Void)?
        var onTransformChange: ((CGFloat, CGSize) -> Void)?
        var onToggleZoom: (() -> Void)?

        private var liveZoom: CGFloat = 1
        private var liveOffset: CGSize = .zero
        private var isGesturing = false
        private var swipeAccumulator: CGFloat = 0
        private var didSwipeInGesture = false
        private var scrollAxis: ScrollAxis = .undetermined
        private var lastDiscreteScrollTime: TimeInterval = 0
        private var lastDragPoint: NSPoint?
        private var scrollMonitor: Any?

        private static let minZoom: CGFloat = 1
        private static let maxZoom: CGFloat = 8
        private static let swipeThreshold: CGFloat = 45

        deinit {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, scrollMonitor == nil else { return }
            // Monitor scrollWheel at the window level so two-finger horizontal swipes navigate
            // even over AVPlayerView / audio controls instead of being captured as timeline scrubbing.
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.handleScrollWheel(event) else { return event }
                return nil
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil, let scrollMonitor {
                NSEvent.removeMonitor(scrollMonitor)
                self.scrollMonitor = nil
            }
        }

        func syncTransform(zoom: CGFloat, offset: CGSize) {
            guard !isGesturing else { return }
            liveZoom = zoom
            liveOffset = offset
        }

        /// Returns `true` when the scroll event was consumed (pan or horizontal swipe).
        private func handleScrollWheel(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return false }
            let local = convert(event.locationInWindow, from: nil)
            guard bounds.contains(local) else { return false }

            let isDiscrete = !event.hasPreciseScrollingDeltas
            let scale: CGFloat = isDiscrete ? 10 : 1
            let dx = event.scrollingDeltaX * scale
            let dy = event.scrollingDeltaY * scale

            // While zoomed in on a still image, two-finger scroll (including momentum) pans smoothly.
            if canZoom && liveZoom > 1.001 {
                let proposed = CGSize(width: liveOffset.width + dx, height: liveOffset.height + dy)
                let clamped = MediaViewer.clampOffset(proposed, zoom: liveZoom, stageSize: stageSize, baseImageSize: baseImageSize)
                if clamped != liveOffset {
                    liveOffset = clamped
                    onTransformChange?(liveZoom, clamped)
                }
                return true
            }

            if event.phase == .began {
                swipeAccumulator = 0
                didSwipeInGesture = false
                scrollAxis = .undetermined
            } else if isDiscrete && (event.timestamp - lastDiscreteScrollTime) > 0.25 {
                swipeAccumulator = 0
                didSwipeInGesture = false
                scrollAxis = .undetermined
            }
            if isDiscrete { lastDiscreteScrollTime = event.timestamp }

            // Swallow momentum frames of a horizontal swipe so flicks neither skip extra items
            // nor leak into AVPlayerView scrubbing after fingers lift.
            if !event.momentumPhase.isEmpty {
                let wasHorizontal = scrollAxis == .horizontal || didSwipeInGesture
                if event.momentumPhase == .ended || event.momentumPhase == .cancelled {
                    scrollAxis = .undetermined
                    didSwipeInGesture = false
                    swipeAccumulator = 0
                }
                return wasHorizontal
            }

            if scrollAxis == .undetermined {
                let adx = abs(event.scrollingDeltaX)
                let ady = abs(event.scrollingDeltaY)
                if adx > ady * 1.2 && adx >= (isDiscrete ? 0.1 : 1.0) {
                    scrollAxis = .horizontal
                } else if ady > adx * 1.2 && ady >= (isDiscrete ? 0.1 : 1.0) {
                    scrollAxis = .vertical
                } else if adx > ady {
                    // Prevent tiny initial horizontal wobble from triggering AVPlayerView scrubbing.
                    return true
                }
            }

            if scrollAxis == .vertical {
                if event.phase == .ended || event.phase == .cancelled {
                    scrollAxis = .undetermined
                }
                return false
            }

            if scrollAxis == .horizontal {
                if !didSwipeInGesture {
                    // AppKit scrollingDeltaX < 0 means content moves left (advance to next item).
                    swipeAccumulator += dx
                    if abs(swipeAccumulator) >= Self.swipeThreshold {
                        didSwipeInGesture = true
                        onSwipe?(swipeAccumulator < 0 ? 1 : -1)
                    }
                }
                if event.phase == .ended || event.phase == .cancelled {
                    swipeAccumulator = 0
                    // Keep didSwipeInGesture until any momentum phase finishes (or next .began).
                }
                return true
            }

            if event.phase == .ended || event.phase == .cancelled {
                swipeAccumulator = 0
                didSwipeInGesture = false
                scrollAxis = .undetermined
            }
            return false
        }

        override func magnify(with event: NSEvent) {
            guard canZoom else { return }
            switch event.phase {
            case .began:
                isGesturing = true
                applyMagnification(event.magnification)
            case .changed:
                isGesturing = true
                applyMagnification(event.magnification)
            case .ended, .cancelled:
                isGesturing = false
                if liveZoom < 1.02 {
                    liveZoom = 1
                    liveOffset = .zero
                    onTransformChange?(1, .zero)
                }
            default:
                break
            }
        }

        private func applyMagnification(_ magnification: CGFloat) {
            let oldZoom = liveZoom
            let raw = oldZoom * (1 + magnification)
            let newZoom = min(max(raw, Self.minZoom), Self.maxZoom)
            let scaledOffset: CGSize
            if newZoom <= 1.001 {
                scaledOffset = .zero
            } else {
                let ratio = oldZoom > 0 ? (newZoom / oldZoom) : 1
                let proposed = CGSize(width: liveOffset.width * ratio, height: liveOffset.height * ratio)
                scaledOffset = MediaViewer.clampOffset(proposed, zoom: newZoom, stageSize: stageSize, baseImageSize: baseImageSize)
            }
            liveZoom = newZoom
            liveOffset = scaledOffset
            onTransformChange?(newZoom, scaledOffset)
        }

        override func smartMagnify(with event: NSEvent) {
            guard canZoom else { return }
            onToggleZoom?()
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2, canZoom {
                lastDragPoint = nil
                onToggleZoom?()
                return
            }
            lastDragPoint = convert(event.locationInWindow, from: nil)
        }

        override func mouseDragged(with event: NSEvent) {
            guard canZoom, liveZoom > 1.001 else { return }
            let point = convert(event.locationInWindow, from: nil)
            if let last = lastDragPoint {
                isGesturing = true
                // AppKit NSView y grows upward; SwiftUI offset.height grows downward.
                let proposed = CGSize(width: liveOffset.width + (point.x - last.x),
                                      height: liveOffset.height - (point.y - last.y))
                let clamped = MediaViewer.clampOffset(proposed, zoom: liveZoom, stageSize: stageSize, baseImageSize: baseImageSize)
                liveOffset = clamped
                onTransformChange?(liveZoom, clamped)
            }
            lastDragPoint = point
        }

        override func mouseUp(with event: NSEvent) {
            lastDragPoint = nil
            isGesturing = false
        }

        override func otherMouseDown(with event: NSEvent) {
            guard canZoom else { return }
            onToggleZoom?()
        }

        override var acceptsFirstResponder: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard interceptsPointer, let superview else { return nil }
            return bounds.contains(convert(point, from: superview)) ? self : nil
        }
    }
}

/// Auto-hiding previous / next chevrons over the stage: they fade in when the mouse moves
/// and fade out after a moment of stillness, passing all other pointer events through.
private struct ViewerNavButtons: NSViewRepresentable {
    let canPrevious: Bool
    let canNext: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void

    func makeNSView(context: Context) -> NavButtonHost {
        NavButtonHost(canPrevious: canPrevious, canNext: canNext, onPrevious: onPrevious, onNext: onNext)
    }

    func updateNSView(_ view: NavButtonHost, context: Context) {
        view.onPrevious = onPrevious
        view.onNext = onNext
        view.updateAvailability(canPrevious: canPrevious, canNext: canNext)
    }

    @MainActor
    final class NavButtonHost: NSView {
        var onPrevious: (() -> Void)?
        var onNext: (() -> Void)?
        private let previousButton = NavButton(symbol: "chevron.left", help: "Previous (←)")
        private let nextButton = NavButton(symbol: "chevron.right", help: "Next (→)")
        private var hideTimer: Timer?

        init(canPrevious: Bool, canNext: Bool, onPrevious: (() -> Void)?, onNext: (() -> Void)?) {
            self.onPrevious = onPrevious
            self.onNext = onNext
            super.init(frame: .zero)
            addTrackingArea(NSTrackingArea(rect: .zero,
                                           options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self))
            previousButton.target = self
            previousButton.action = #selector(previousTapped)
            nextButton.target = self
            nextButton.action = #selector(nextTapped)
            addSubview(previousButton)
            addSubview(nextButton)
            NSLayoutConstraint.activate([
                previousButton.centerYAnchor.constraint(equalTo: centerYAnchor),
                previousButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                nextButton.centerYAnchor.constraint(equalTo: centerYAnchor),
                nextButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            ])
            updateAvailability(canPrevious: canPrevious, canNext: canNext)
            alphaValue = 0
        }

        required init?(coder: NSCoder) { fatalError("unsupported") }

        deinit { hideTimer?.invalidate() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                hideTimer?.invalidate()
                hideTimer = nil
            }
        }

        func updateAvailability(canPrevious: Bool, canNext: Bool) {
            previousButton.isHidden = !canPrevious
            nextButton.isHidden = !canNext
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !isHidden, alphaValue > 0.05 else { return nil }
            let local = convert(point, from: superview)
            if !previousButton.isHidden, previousButton.frame.contains(local) { return previousButton }
            if !nextButton.isHidden, nextButton.frame.contains(local) { return nextButton }
            return nil
        }

        override func mouseMoved(with event: NSEvent) { revealTemporarily() }
        override func mouseEntered(with event: NSEvent) { revealTemporarily() }
        override func mouseExited(with event: NSEvent) { hideNow() }

        private func revealTemporarily() {
            guard !previousButton.isHidden || !nextButton.isHidden else { return }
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
            self.appearance = NSAppearance(named: .darkAqua)
            self.image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?
                .withSymbolConfiguration(.init(pointSize: 22, weight: .bold))
            self.contentTintColor = .white
            self.wantsLayer = true
            self.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
            self.layer?.cornerRadius = 10
            self.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                widthAnchor.constraint(equalToConstant: 38),
                heightAnchor.constraint(equalToConstant: 38),
            ])
        }

        required init?(coder: NSCoder) { fatalError("unsupported") }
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
