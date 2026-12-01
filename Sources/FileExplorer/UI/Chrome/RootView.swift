import SwiftUI

/// One Explorer window: tab strip, command bar, address bar, panes, status bar.
struct RootView: View {
    @StateObject private var model = ExplorerModel()
    @ObservedObject private var updates = UpdateController.shared
    @State private var fullScreen = false

    private var prefs: Prefs { model.prefs.value }
    private var theme: ThemeStyle { ThemeStyle.style(for: model.theme) }

    var body: some View {
        VStack(spacing: 0) {
            TabStrip(model: model, leadingInset: fullScreen ? 8 : 78)
            VStack(spacing: 0) {
                CommandBar(model: model)
                AddressBar(model: model)
            }
            .background(theme.toolbar.gradient)
            Divider()
            HStack(spacing: 0) {
                if model.navigationPaneOpen {
                    NavigationPane(model: model).frame(width: prefs.sidebarWidth)
                    ResizeHandle(value: prefs.sidebarWidth) { model.setSidebarWidth($0) }
                }
                ContentArea(model: model).background(theme.content)
                if model.previewOpen {
                    ResizeHandle(value: prefs.previewWidth, invert: true) { model.setPreviewWidth($0) }
                    PreviewPane(model: model).frame(width: prefs.previewWidth)
                }
            }
            Divider()
            StatusBar(model: model).background(theme.statusBar.gradient)
        }
        .frame(minWidth: 640, minHeight: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(WindowAccessor { window in configure(window) })
        .overlay(alignment: .bottomTrailing) { overlays.padding(16) }
        .sheet(item: $model.pendingTransfer) { ConflictSheet(model: model, transfer: $0) }
        .sheet(item: $model.pendingCompression) { CompressionDialog(model: model, pending: $0) }
        .sheet(item: $model.propertiesTarget) { PropertiesSheet(model: model, path: $0.id) }
        .focusedSceneObject(model)
        .environment(\.theme, theme)
        .tint(theme.accent)
        .onAppear { model.start() }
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

    private func configure(_ window: NSWindow) {
        guard model.window !== window else { return }
        model.window = window
        window.tabbingMode = .disallowed
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        fullScreen = window.styleMask.contains(.fullScreen)
        WindowRegistry.shared.register(model)
    }
}
