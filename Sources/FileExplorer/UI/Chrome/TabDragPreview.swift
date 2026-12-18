import AppKit
import SwiftUI

/// Drives the floating tab preview panel and drag animation when tearing a tab out of a window.
@MainActor
final class TabDragController: ObservableObject {
    struct Payload: Equatable {
        let tabID: UUID
        let title: String
        let symbolName: String
        let theme: ThemeStyle
    }

    private static let panelSize = NSSize(width: 248, height: 84)

    @Published private(set) var draggingTabID: UUID?
    @Published private(set) var isOutsideWindow = false
    @Published private(set) var payload: Payload?
    @Published private(set) var isPresented = false

    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    deinit {
        hideTask?.cancel()
        if let panel {
            Task { @MainActor in panel.orderOut(nil) }
        }
    }

    func beginOrUpdate(
        tab: Tab,
        title: String,
        symbolName: String,
        theme: ThemeStyle,
        screenPoint: NSPoint,
        windowFrame: NSRect?
    ) {
        hideTask?.cancel()
        hideTask = nil

        let outside = ExplorerModel.isPointOutsideWindow(screenPoint, windowFrame: windowFrame)
        let nextPayload = Payload(tabID: tab.id, title: title, symbolName: symbolName, theme: theme)
        let isStarting = draggingTabID != tab.id

        if isStarting {
            draggingTabID = tab.id
            payload = nextPayload
            isOutsideWindow = outside
            isPresented = false

            let panel = ensurePanel()
            positionPanel(panel, around: screenPoint)
            panel.orderFrontRegardless()
            withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
                isPresented = true
            }
        } else {
            if payload != nextPayload { payload = nextPayload }
            if let panel {
                positionPanel(panel, around: screenPoint)
            }
            if isOutsideWindow != outside {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
                    isOutsideWindow = outside
                }
            }
        }
    }

    func finishDrag(droppedOutside: Bool) {
        draggingTabID = nil
        isOutsideWindow = false
        hideTask?.cancel()

        if droppedOutside {
            isPresented = false
            panel?.orderOut(nil)
            return
        }

        withAnimation(.easeOut(duration: 0.14)) {
            isPresented = false
        }
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self, !self.isPresented else { return }
            self.panel?.orderOut(nil)
        }
    }

    func cancel() {
        hideTask?.cancel()
        hideTask = nil
        draggingTabID = nil
        isOutsideWindow = false
        isPresented = false
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: TabDragPreviewOverlay(controller: self))
        self.panel = panel
        return panel
    }

    private func positionPanel(_ panel: NSPanel, around screenPoint: NSPoint) {
        let origin = NSPoint(
            x: screenPoint.x - Self.panelSize.width / 2,
            y: screenPoint.y - Self.panelSize.height / 2
        )
        panel.setFrameOrigin(origin)
    }
}

private struct TabDragPreviewOverlay: View {
    @ObservedObject var controller: TabDragController

    var body: some View {
        ZStack {
            if let payload = controller.payload {
                HStack(spacing: 7) {
                    Image(systemName: payload.symbolName)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.primary.opacity(0.75))
                    Text(payload.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if controller.isOutsideWindow {
                        Image(systemName: "macwindow.badge.plus")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(payload.theme.accent)
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                }
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minWidth: 120, maxWidth: 212)
                .background(
                    RoundedRectangle(cornerRadius: max(6, payload.theme.tabRadius))
                        .fill(payload.theme.activeTab)
                        .shadow(
                            color: .black.opacity(controller.isOutsideWindow ? 0.28 : 0.2),
                            radius: controller.isOutsideWindow ? 12 : 8,
                            y: controller.isOutsideWindow ? 6 : 4
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: max(6, payload.theme.tabRadius))
                        .stroke(
                            controller.isOutsideWindow ? payload.theme.accent.opacity(0.75) : Color.primary.opacity(0.14),
                            lineWidth: controller.isOutsideWindow ? 1.5 : 1
                        )
                )
                .scaleEffect(controller.isPresented ? (controller.isOutsideWindow ? 1.05 : 1.0) : 0.88)
                .opacity(controller.isPresented ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
