import SwiftUI

/// One Explorer window: tab strip, command bar, address bar, panes, status bar.
struct RootView: View {
    @StateObject private var model = ExplorerModel()
    @ObservedObject private var updates = UpdateController.shared
    @State private var fullScreen = false
    @Environment(\.openWindow) private var openWindow
    /// Pane widths while a divider is being dragged. Kept local so a drag re-lays out this
    /// view only; the shared preference (which redraws every window) is written once, on release.
    @State private var draggedSidebarWidth: Double?
    @State private var draggedPreviewWidth: Double?

    private var prefs: Prefs { model.prefs.value }
    private var theme: ThemeStyle { ThemeManager.resolvedStyle(for: model.theme, transparency: model.transparency) }
    private var sidebarWidth: Double { draggedSidebarWidth ?? prefs.sidebarWidth }
    private var previewWidth: Double { draggedPreviewWidth ?? prefs.previewWidth }

    var body: some View {
        VStack(spacing: 0) {
            TabStrip(model: model, leadingInset: fullScreen ? 8 : 78)
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    CommandBar(model: model)
                    AddressBar(model: model)
                }
                .animation(.spring(response: 0.24, dampingFraction: 0.86), value: model.activeTabID)
                .background {
                    theme.toolbar.gradient
                }
                Divider()
                HStack(spacing: 0) {
                    if model.navigationPaneOpen {
                        NavigationPane(model: model).frame(width: sidebarWidth)
                        ResizeHandle(
                            value: sidebarWidth,
                            onChange: { draggedSidebarWidth = Prefs.clampedSidebarWidth($0) },
                            onEnded: commitSidebarWidth
                        )
                    }
                    ContentArea(model: model).background(theme.content)
                    if model.previewOpen {
                        ResizeHandle(
                            value: previewWidth,
                            invert: true,
                            onChange: { draggedPreviewWidth = Prefs.clampedPreviewWidth($0) },
                            onEnded: commitPreviewWidth
                        )
                        PreviewPane(model: model).frame(width: previewWidth)
                    }
                }
                Divider()
                StatusBar(model: model).background(theme.statusBar.gradient)
            }
            .background {
                if !theme.chromeGlass {
                    Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 640, minHeight: 420)
        .background {
            if theme.chromeGlass {
                WindowGlass(material: theme.glassMaterial).ignoresSafeArea()
            }
        }
        .background(WindowAccessor { window in configure(window) })
        .overlay {
            if let item = model.viewedItem { MediaViewer(model: model, item: item).ignoresSafeArea() }
        }
        .overlay(alignment: .bottomTrailing) { overlays.padding(16) }
        .sheet(item: $model.pendingTransfer) { ConflictSheet(model: model, transfer: $0) }
        .sheet(item: $model.pendingCompression) { CompressionDialog(model: model, pending: $0) }
        .sheet(item: $model.propertiesTarget) { PropertiesSheet(model: model, path: $0.id) }
        .sheet(item: $model.hexViewerTarget) { HexViewerSheet(path: $0.id) }
        .sheet(item: $model.passwordRequest) { ArchivePasswordSheet(model: model, request: $0) }
        .sheet(isPresented: $model.isSetupPresented) { FinderReplacementSheet(model: model) }
        .sheet(isPresented: $model.isDonatePresented) { DonateSheet(model: model) }
        .sheet(isPresented: $model.isOpenWithKeeperPresented) { OpenWithKeeperSheet(model: model) }
        .sheet(isPresented: $model.isCloudDrivePresented) { CloudDriveSheet(model: model) }
        .sheet(item: $model.permanentOpenWithRequest) { PermanentOpenWithSheet(model: model, request: $0) }
        .focusedSceneObject(model)
        .environment(\.theme, theme)
        .tint(theme.accent)
        .onAppear {
            WindowRegistry.shared.openWindow = { openWindow(id: "main") }
            model.start()
        }
        .onChange(of: theme.isTranslucent) { _ in syncWindowAppearance(model.window) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            if (note.object as? NSWindow) === model.window { fullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if (note.object as? NSWindow) === model.window { fullScreen = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if (note.object as? NSWindow) === model.window {
                WindowRegistry.shared.markActive(model)
                model.refreshClipboardStatus()
                model.reloadCurrentDirectorySilently()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if (note.object as? NSWindow) === model.window {
                model.saveSession()
            }
        }
    }

    private var overlays: some View {
        VStack(alignment: .trailing, spacing: 10) {
            UpdateBanner(updates: updates)
            if let progress = model.operation {
                ProgressCard(progress: progress, onCancel: { model.cancelOperation() })
            }
            if let message = model.statusMessage, model.operation == nil { Toast(message: message) }
        }
        .animation(.easeInOut(duration: 0.2), value: model.statusMessage)
    }

    private func commitSidebarWidth() {
        guard let width = draggedSidebarWidth else { return }
        model.setSidebarWidth(width)
        draggedSidebarWidth = nil
    }

    private func commitPreviewWidth() {
        guard let width = draggedPreviewWidth else { return }
        model.setPreviewWidth(width)
        draggedPreviewWidth = nil
    }

    private func configure(_ window: NSWindow) {
        guard model.window !== window else { return }
        model.window = window
        window.tabbingMode = .disallowed
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        if let frame = model.takePendingWindowFrame() {
            window.setFrame(frame, display: true)
        }
        TrafficLightAligner.attach(to: window)
        syncWindowAppearance(window)
        fullScreen = window.styleMask.contains(.fullScreen)
        WindowRegistry.shared.register(model)
    }

    private func syncWindowAppearance(_ window: NSWindow?) {
        guard let window else { return }
        if theme.isTranslucent {
            window.isOpaque = false
            window.backgroundColor = .clear
        } else {
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
        }
        window.invalidateShadow()
    }
}
