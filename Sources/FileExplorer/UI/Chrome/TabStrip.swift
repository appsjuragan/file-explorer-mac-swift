import SwiftUI

/// Windows 11 style tab row that doubles as the window's title bar.
struct TabStrip: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel
    let leadingInset: CGFloat
    @Namespace private var tabNamespace
    @StateObject private var dragController = TabDragController()

    private var bottomFlare: CGFloat { TabShape.flare(for: theme.tabRadius) }

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(model.tabs) { tab in
                TabButton(
                    model: model,
                    dragController: dragController,
                    tab: tab,
                    isActive: tab.id == model.activeTabID,
                    canClose: model.tabs.count > 1,
                    namespace: tabNamespace
                )
                .zIndex(dragController.draggingTabID == tab.id ? 2 : (tab.id == model.activeTabID ? 1 : 0))
                .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
            }
            IconButton(symbol: "plus", help: "New tab (⌘T)") {
                model.newTab()
            }
            .foregroundStyle(theme.titleBarText ?? Color.primary)
            .shadow(color: theme.titleBarSheen ? .black.opacity(0.55) : .clear, radius: 1.5, y: 0.5)
            .padding(.leading, 4)
            Spacer(minLength: 0)
            if !model.isDonationSupporter {
                DonateTitleBarButton(
                    titleBarText: theme.titleBarText,
                    hasSheen: theme.titleBarSheen
                ) {
                    model.isDonatePresented = true
                }
                .padding(.bottom, 4)
                .padding(.trailing, 4)
            }
        }
        .padding(.top, 6)
        .padding(.leading, leadingInset)
        .padding(.trailing, 8)
        .frame(height: 38, alignment: .bottom)
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: model.activeTabID)
        .animation(.easeOut(duration: 0.18), value: model.tabs.map(\.id))
        .background(WindowDragArea())
        .backgroundPreferenceValue(ActiveTabBoundsKey.self) { anchor in
            GeometryReader { proxy in
                let cutoutRect = anchor.map { proxy[$0] }
                ZStack(alignment: .bottom) {
                    theme.titleBar.gradient
                    if theme.titleBarSheen {
                        AeroTitleBarSheen()
                        Color.white.opacity(0.45).frame(height: 1)
                    }
                    if let rect = cutoutRect {
                        TabShape(radius: theme.tabRadius, flare: bottomFlare, roundBottom: false)
                            .fill(Color.black)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
            }
        }
        .background { if theme.titleBarGlass && !theme.chromeGlass { WindowGlass(material: theme.glassMaterial).ignoresSafeArea() } }
        .onDisappear { dragController.cancel() }
    }
}

private struct ActiveTabBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct TabButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var model: ExplorerModel
    @ObservedObject var dragController: TabDragController
    let tab: Tab
    let isActive: Bool
    let canClose: Bool
    let namespace: Namespace.ID

    @State private var hovering = false

    private var title: String { PathUtils.displayName(tab.path, homeDir: model.homeDir, cloudMounts: model.cloudMounts) }
    private var symbolName: String { Self.symbolName(for: tab.path, homeDir: model.homeDir) }
    private var bottomFlare: CGFloat { TabShape.flare(for: theme.tabRadius) }
    private var isBeingDragged: Bool { dragController.draggingTabID == tab.id }

    private static func symbolName(for path: String, homeDir: String) -> String {
        if path == PathUtils.home { return "house" }
        if PathUtils.isTrash(path, homeDir: homeDir) { return "trash" }
        if PathUtils.isCloud(path) { return "icloud" }
        return "folder"
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbolName)
                .font(.system(size: 12))
                .foregroundStyle(isActive ? Color.primary.opacity(0.75) : (theme.titleBarText ?? Color.primary).opacity(0.88))
            Text(title)
                .font(.system(size: 12, weight: isActive || theme.titleBarSheen ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if canClose {
                Button {
                    model.closeTab(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovering || isActive ? 0.8 : 0)
                .help("Close tab (⌘W)")
            }
        }
        .foregroundStyle(isActive ? Color.primary : (theme.titleBarText ?? Color.primary))
        .shadow(color: !isActive && theme.titleBarSheen ? .black.opacity(0.55) : .clear, radius: 1.5, y: 0.5)
        .padding(.horizontal, 10)
        .frame(minWidth: 110, maxWidth: 220, minHeight: 32, maxHeight: 32)
        .background {
            if isActive {
                ZStack {
                    TabShape(radius: theme.tabRadius, flare: bottomFlare, roundBottom: false)
                        .fill(theme.activeTab)
                        .anchorPreference(key: ActiveTabBoundsKey.self, value: .bounds) { $0 }
                    TabTopBorderShape(radius: theme.tabRadius, flare: bottomFlare)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                }
                .matchedGeometryEffect(id: "activeTab", in: namespace)
            } else {
                RoundedRectangle(cornerRadius: theme.tabRadius)
                    .fill(Color.primary.opacity(hovering ? 0.06 : 0))
            }
        }
        .contentShape(Rectangle())
        .scaleEffect(isBeingDragged ? (dragController.isOutsideWindow ? 0.90 : 0.95) : 1.0)
        .opacity(isBeingDragged ? (dragController.isOutsideWindow ? 0.25 : 0.45) : 1.0)
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isBeingDragged)
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: dragController.isOutsideWindow)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .onTapGesture {
            model.setActiveTab(tab.id)
        }
        .gesture(
            DragGesture(minimumDistance: canClose ? 8 : 100_000, coordinateSpace: .global)
                .onChanged { _ in
                    guard canClose else { return }
                    dragController.beginOrUpdate(
                        tab: tab,
                        title: title,
                        symbolName: symbolName,
                        theme: theme,
                        screenPoint: NSEvent.mouseLocation,
                        windowFrame: model.window?.frame
                    )
                }
                .onEnded { _ in
                    guard canClose, dragController.draggingTabID == tab.id else { return }
                    let screenPoint = NSEvent.mouseLocation
                    let outside = ExplorerModel.isPointOutsideWindow(screenPoint, windowFrame: model.window?.frame)
                    dragController.finishDrag(droppedOutside: outside)
                    if outside {
                        model.popOutTab(tab.id, dropScreenPoint: screenPoint)
                    }
                }
        )
        .onDisappear {
            if dragController.draggingTabID == tab.id {
                dragController.cancel()
            }
        }
        .contextMenu {
            Button("Open in new window") {
                model.popOutTab(tab.id)
            }.disabled(!canClose)
            Divider()
            Button("Duplicate tab") {
                model.setActiveTab(tab.id)
                model.duplicateActiveTab()
            }
            Divider()
            Button("Close tab") {
                model.closeTab(tab.id)
            }.disabled(!canClose)
            Button("Close other tabs") {
                model.closeOtherTabs(keeping: tab.id)
            }.disabled(!canClose)
        }
    }
}

private struct DonateTitleBarButton: View {
    let titleBarText: Color?
    let hasSheen: Bool
    let action: () -> Void

    @State private var hovering = false

    private var fillOpacity: Double {
        if titleBarText == .white {
            return hovering ? 0.24 : 0.16
        }
        return hovering ? 0.12 : 0.06
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 10))
                Text("Donate")
                    .font(.system(size: 11, weight: .medium))
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(
                Capsule()
                    .fill((titleBarText ?? Color.primary).opacity(fillOpacity))
            )
            .overlay(
                Capsule()
                    .stroke((titleBarText ?? Color.primary).opacity(hovering ? 0.28 : 0.16), lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(titleBarText ?? Color.primary)
        .shadow(color: hasSheen ? .black.opacity(0.45) : .clear, radius: 1, y: 0.5)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .help("Support File Explorer — donate to remove reminders")
    }
}

/// Tab silhouette: rounded on top, softly flared at the bottom when active so it joins the toolbar below.
private struct TabShape: Shape {
    static func flare(for tabRadius: CGFloat) -> CGFloat {
        tabRadius > 0 ? min(8, max(6, tabRadius)) : 0
    }

    let radius: CGFloat
    let flare: CGFloat
    let roundBottom: Bool

    func path(in rect: CGRect) -> Path {
        if roundBottom {
            return RoundedRectangle(cornerRadius: radius).path(in: rect)
        }
        var path = Self.topArchPath(in: rect, radius: radius, flare: flare)
        path.closeSubpath()
        return path
    }

    static func topArchPath(in rect: CGRect, radius: CGFloat, flare: CGFloat) -> Path {
        let r = max(0, min(radius, min(rect.width / 2, rect.height / 2)))
        let f = max(0, min(flare, rect.height / 2))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX - f, y: rect.maxY))
        if f > 0 {
            path.addQuadCurve(
                to: CGPoint(x: rect.minX, y: rect.maxY - f),
                control: CGPoint(x: rect.minX, y: rect.maxY)
            )
        }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        if r > 0 {
            path.addArc(
                center: CGPoint(x: rect.minX + r, y: rect.minY + r),
                radius: r,
                startAngle: .degrees(180),
                endAngle: .degrees(270),
                clockwise: false
            )
        }
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        if r > 0 {
            path.addArc(
                center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
                radius: r,
                startAngle: .degrees(270),
                endAngle: .degrees(0),
                clockwise: false
            )
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - f))
        if f > 0 {
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX + f, y: rect.maxY),
                control: CGPoint(x: rect.maxX, y: rect.maxY)
            )
        }
        return path
    }
}

/// Border on left, top, and right edges (including bottom flare), leaving the bottom open to blend with the toolbar.
private struct TabTopBorderShape: Shape {
    let radius: CGFloat
    let flare: CGFloat

    func path(in rect: CGRect) -> Path {
        let insetRect = CGRect(
            x: rect.minX + 0.5,
            y: rect.minY + 0.5,
            width: max(0, rect.width - 1),
            height: max(0, rect.height - 1)
        )
        return TabShape.topArchPath(in: insetRect, radius: max(0, radius - 0.5), flare: flare)
    }
}

/// Windows 7 Aero specular glass sheen: glossy top bevel, crisp inner highlight, and diagonal light streaks.
private struct AeroTitleBarSheen: View {
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(0.45), location: 0.0),
                    .init(color: .white.opacity(0.18), location: 0.45),
                    .init(color: .white.opacity(0.02), location: 0.52),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            Canvas { ctx, size in
                let streaks: [(x: CGFloat, w: CGFloat, alpha: Double)] = [
                    (size.width * 0.22, 54, 0.16),
                    (size.width * 0.30, 22, 0.11),
                    (size.width * 0.64, 64, 0.14),
                    (size.width * 0.72, 26, 0.09)
                ]
                for streak in streaks {
                    var p = Path()
                    let slant: CGFloat = size.height * 0.85
                    p.move(to: CGPoint(x: streak.x, y: 0))
                    p.addLine(to: CGPoint(x: streak.x + streak.w, y: 0))
                    p.addLine(to: CGPoint(x: streak.x + streak.w - slant, y: size.height))
                    p.addLine(to: CGPoint(x: streak.x - slant, y: size.height))
                    p.closeSubpath()
                    ctx.fill(
                        p,
                        with: .linearGradient(
                            Gradient(colors: [.white.opacity(streak.alpha), .white.opacity(streak.alpha * 0.15)]),
                            startPoint: CGPoint(x: streak.x, y: 0),
                            endPoint: CGPoint(x: streak.x - slant, y: size.height)
                        )
                    )
                }
            }
            .allowsHitTesting(false)
            Color.white.opacity(0.65).frame(height: 1)
        }
        .allowsHitTesting(false)
    }
}
