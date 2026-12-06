import AppKit
import SwiftUI

/// Where the mini browser goes relative to the dialog it serves. Pure geometry in AppKit
/// screen coordinates, so it is covered by unit tests.
enum MiniBrowserPlacement {
    static let gap: CGFloat = 8

    /// Right of the dialog when there is room, otherwise left of it, otherwise against the
    /// right edge of the screen. Top edges line up; the panel always stays on screen.
    static func frame(beside dialog: CGRect, within visible: CGRect, width: CGFloat,
                      heightRange: ClosedRange<CGFloat>) -> CGRect {
        let tallest = min(heightRange.upperBound, visible.height)
        let height = min(max(dialog.height, min(heightRange.lowerBound, tallest)), tallest)

        var x = dialog.maxX + gap
        if x + width > visible.maxX {
            let leftOfDialog = dialog.minX - gap - width
            x = leftOfDialog >= visible.minX ? leftOfDialog : visible.maxX - width
        }
        let y = min(max(dialog.maxY - height, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Top-right corner of the screen, for the browser on its own.
    static func standaloneFrame(within visible: CGRect, width: CGFloat, height: CGFloat) -> CGRect {
        let fittedHeight = min(height, visible.height - 2 * gap)
        return CGRect(x: visible.maxX - width - gap, y: visible.maxY - fittedHeight - gap,
                      width: width, height: fittedHeight)
    }
}

/// A floating panel that can be clicked without activating File Explorer and without taking
/// the keyboard: the dialog beside it keeps focus the whole time.
final class MiniBrowserPanel: NSPanel {
    static let width: CGFloat = 288
    static let heightRange: ClosedRange<CGFloat> = 320...620
    static let standaloneHeight: CGFloat = 460

    init(model: MiniBrowserModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.standaloneHeight),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = FirstClickHostingView(rootView: MiniBrowserView(model: model))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Clicks reach the controls although the panel is never the key window.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows the mini browser beside whichever Open or Save dialog is in front, in any app, and
/// takes it away when the dialog goes. Works in the user's own session with the
/// Accessibility permission; without it nothing is observed and nothing is shown.
@MainActor
final class FileDialogCompanion {
    private let watcher = FileDialogWatcher()
    private let model = MiniBrowserModel()
    private lazy var panel = MiniBrowserPanel(model: model)
    private var isStandalone = false
    private var isShown = false

    init() {
        watcher.onChange = { [weak self] dialog in self?.dialogChanged(dialog) }
        model.onClose = { [weak self] in self?.hide() }
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            watcher.start()
        } else if watcher.isRunning {
            watcher.stop()
            hide()
        }
    }

    /// The browser on its own, as a quick way to a folder.
    func showStandalone() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        isStandalone = true
        model.showStandalone()
        show(at: MiniBrowserPlacement.standaloneFrame(within: screen.visibleFrame, width: MiniBrowserPanel.width,
                                                      height: MiniBrowserPanel.standaloneHeight))
    }

    /// Called for every change of the dialog in front, including each step of a window drag.
    private func dialogChanged(_ dialog: FileDialog?) {
        guard let dialog, let frame = panelFrame(beside: dialog) else {
            // A browser the user opened on its own stays until they close it.
            if !isStandalone { hide() }
            return
        }
        isStandalone = false
        model.attach(to: dialog)
        show(at: frame)
    }

    private func show(at frame: CGRect) {
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        guard !isShown else { return }
        isShown = true
        panel.orderFrontRegardless()
    }

    private func hide() {
        guard isShown else { return }
        isShown = false
        isStandalone = false
        panel.orderOut(nil)
        model.didHide()
    }

    private func panelFrame(beside dialog: FileDialog) -> CGRect? {
        // The main display is the one whose frame starts at the origin.
        guard let accessibilityFrame = dialog.element.frame, let mainDisplay = NSScreen.screens.first else { return nil }
        let dialogFrame = ScreenGeometry.appKitFrame(fromAccessibility: accessibilityFrame,
                                                     mainDisplayHeight: mainDisplay.frame.height)
        let screen = NSScreen.screens.first { $0.frame.intersects(dialogFrame) } ?? mainDisplay
        return MiniBrowserPlacement.frame(beside: dialogFrame, within: screen.visibleFrame,
                                          width: MiniBrowserPanel.width, heightRange: MiniBrowserPanel.heightRange)
    }
}
