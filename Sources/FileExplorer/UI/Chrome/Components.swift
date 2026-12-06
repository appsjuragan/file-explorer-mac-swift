import AppKit
import SwiftUI

// MARK: - Window plumbing

/// Hands the hosting `NSWindow` to SwiftUI once the view is attached.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = AccessorView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AccessorView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [onWindow] in onWindow?(window) }
        }
    }
}

/// Keeps the standard traffic-light buttons vertically centered with the custom 38 pt tab strip.
final class TrafficLightAligner {
    private static var associationKey: UInt8 = 0
    private static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    private weak var window: NSWindow?
    private let centerFromTop: CGFloat
    private var tokens: [NSObjectProtocol] = []
    private var isAligning = false

    static func attach(to window: NSWindow, centerFromTop: CGFloat = 20) {
        if objc_getAssociatedObject(window, &associationKey) != nil { return }
        let aligner = TrafficLightAligner(window: window, centerFromTop: centerFromTop)
        objc_setAssociatedObject(window, &associationKey, aligner, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private init(window: NSWindow, centerFromTop: CGFloat) {
        self.window = window
        self.centerFromTop = centerFromTop

        let center = NotificationCenter.default
        for type in Self.buttonTypes {
            guard let button = window.standardWindowButton(type) else { continue }
            button.postsFrameChangedNotifications = true
            tokens.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: button, queue: .main) { [weak self] _ in
                self?.align()
            })
        }
        tokens.append(center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            self?.align()
        })
        tokens.append(center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
            self?.align()
        })

        align()
        DispatchQueue.main.async { [weak self] in self?.align() }
    }

    deinit {
        tokens.forEach(NotificationCenter.default.removeObserver)
    }

    private func align() {
        guard !isAligning, let window, !window.styleMask.contains(.fullScreen) else { return }
        isAligning = true
        defer { isAligning = false }

        for type in Self.buttonTypes {
            guard let button = window.standardWindowButton(type),
                  let container = button.superview else { continue }
            let targetY = container.isFlipped
                ? centerFromTop - button.frame.height / 2
                : container.bounds.height - centerFromTop - button.frame.height / 2
            if abs(button.frame.origin.y - targetY) > 0.5 {
                button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: targetY))
            }
        }
    }
}

/// Empty strip area that moves the window when dragged (the title bar is hidden).
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize":
                    window?.performMiniaturize(nil)
                case "None":
                    break
                default:
                    window?.performZoom(nil)
                }
                return
            }
            window?.performDrag(with: event)
        }
    }
}

// MARK: - Styling

/// Flat, hover-highlighted button used across the command and address bars.
struct FlatButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 7)
            .frame(minWidth: 28, minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: theme.controlRadius)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (hovering && isEnabled ? 0.08 : 0)))
            )
            .opacity(isEnabled ? 1 : 0.48)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14))
        }
        .buttonStyle(FlatButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}

struct BarSeparator: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 18).padding(.horizontal, 4)
    }
}

// MARK: - Pane resize handle

/// Thin draggable divider. `invert` is true for a pane that grows when dragged leftwards.
/// `onChange` reports the live width on every drag event; `onEnded` fires once on release,
/// which is where callers should persist the result.
struct ResizeHandle: View {
    let value: Double
    var invert = false
    let onChange: (Double) -> Void
    var onEnded: () -> Void = {}

    @State private var start: Double?

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.1))
            .frame(width: 1)
            .overlay(
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let origin = start ?? value
                                start = origin
                                onChange(origin + Double(invert ? -drag.translation.width : drag.translation.width))
                            }
                            .onEnded { _ in
                                start = nil
                                onEnded()
                            }
                    )
            )
    }
}

// MARK: - Overlays

struct Toast: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 12))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12)))
            .shadow(radius: 6, y: 2)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

struct ProgressCard: View {
    let progress: OpProgress
    var onCancel: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center) {
                Text("\(progress.op.verb) \(progress.total) item\(progress.total == 1 ? "" : "s")")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if let onCancel {
                    Button(action: onCancel) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Cancel")
                }
            }

            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))

            HStack(spacing: 6) {
                Text("\(progress.done) of \(progress.total)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                if !progress.name.isEmpty {
                    Text("•")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Text(progress.name)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }
        }
        .padding(12)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.12)))
        .shadow(radius: 8, y: 2)
    }
}

struct UpdateBanner: View {
    @ObservedObject var updates: UpdateController

    var body: some View {
        if let state = updates.state, let text = Self.text(for: state) {
            HStack(spacing: 10) {
                Image(systemName: Self.symbol(for: state))
                Text(text).font(.system(size: 12))
                if case .available(_, let url) = state {
                    Button("Download") { SystemActions.openWeb(url) }.controlSize(.small)
                }
                Button { updates.dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("Dismiss")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12)))
            .shadow(radius: 6, y: 2)
        }
    }

    private static func text(for state: UpdateState) -> String? {
        switch state {
        case .checking(let manual): return manual ? "Checking for updates…" : nil
        case .available(let version, _): return "Version \(version) is available."
        case .upToDate(let manual): return manual ? "You're up to date." : nil
        case .failed(let message, let manual): return manual ? "Update check failed: \(message)" : nil
        }
    }

    private static func symbol(for state: UpdateState) -> String {
        if case .available = state { return "arrow.down.circle" }
        if case .failed = state { return "exclamationmark.triangle" }
        return "checkmark.circle"
    }
}
