import AppKit
import SwiftUI

/// Visual tokens for one window theme. Views read these instead of hard-coding colors and
/// corner radii, so adding a theme means adding one `ThemeStyle` value below.
struct ThemeStyle {
    /// Vertical two-stop fill; a flat color is the same stop twice.
    struct Fill {
        let top: Color
        let bottom: Color

        init(_ color: Color) {
            top = color
            bottom = color
        }

        init(top: Color, bottom: Color) {
            self.top = top
            self.bottom = bottom
        }

        var gradient: LinearGradient {
            LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
        }
    }

    // Chrome
    let accentColor: NSColor
    let titleBar: Fill
    /// Blurs the desktop behind the tab strip (Aero glass, Mica).
    let titleBarGlass: Bool
    /// Text on the title bar; `nil` keeps the system label color.
    let titleBarText: Color?
    let activeTab: Color
    let toolbar: Fill
    let content: Color
    let sidebar: Color
    let statusBar: Fill
    let field: Color
    let border: Color

    // Shapes
    let controlRadius: CGFloat
    let tabRadius: CGFloat
    let fieldRadius: CGFloat
    let itemRadius: CGFloat

    // File list selection (AppKit)
    let selectionFill: NSColor
    let selectionBorder: NSColor?
    /// `true` leaves the Details table's selection to AppKit, exactly as before themes existed.
    let usesSystemListSelection: Bool

    var accent: Color { Color(nsColor: accentColor) }

    /// Small radii shrink with the theme (square on Windows 10) but never grow past the design.
    func capped(_ radius: CGFloat) -> CGFloat { min(radius, controlRadius) }
}

// MARK: - Theme definitions

extension ThemeStyle {
    static func style(for theme: AppThemeID) -> ThemeStyle {
        switch theme {
        case .standard: return .standard
        case .windowsXP: return .windowsXP
        case .windows7: return .windows7
        case .windows10: return .windows10
        case .windows11: return .windows11
        case .gnome: return .gnome
        }
    }

    /// The look the app shipped with: system colors only.
    static let standard = ThemeStyle(
        accentColor: .controlAccentColor,
        titleBar: Fill(Color.primary.opacity(0.04)),
        titleBarGlass: false,
        titleBarText: nil,
        activeTab: Color(nsColor: .controlBackgroundColor),
        toolbar: Fill(.clear),
        content: .clear,
        sidebar: Color.primary.opacity(0.03),
        statusBar: Fill(.clear),
        field: Color(nsColor: .textBackgroundColor),
        border: Color.primary.opacity(0.15),
        controlRadius: 5, tabRadius: 7, fieldRadius: 6, itemRadius: 6,
        selectionFill: NSColor.controlAccentColor.withAlphaComponent(0.22),
        selectionBorder: nil,
        usesSystemListSelection: true
    )

    /// Luna: blue title bar, beige toolbars, pale blue task pane.
    static let windowsXP = ThemeStyle(
        accentColor: .themed(light: 0x316AC5, dark: 0x5B8FE0),
        titleBar: Fill(top: tone(0x2B80F5, 0x1F5FC0), bottom: tone(0x0A4FD6, 0x0A3A9E)),
        titleBarGlass: false,
        titleBarText: .white,
        activeTab: tone(0xF5F4EA, 0x45433A),
        toolbar: Fill(top: tone(0xF5F4EA, 0x45433A), bottom: tone(0xECE9D8, 0x3A382F)),
        content: tone(0xFFFFFF, 0x1F1F1F),
        sidebar: tone(0xD6DFF7, 0x262E45),
        statusBar: Fill(tone(0xECE9D8, 0x3A382F)),
        field: tone(0xFFFFFF, 0x1A1A1A),
        border: tone(0x7F9DB9, 0x55657A),
        controlRadius: 3, tabRadius: 4, fieldRadius: 0, itemRadius: 2,
        selectionFill: .themed(light: 0x316AC5, dark: 0x5B8FE0, alpha: 0.25),
        selectionBorder: .themed(light: 0x316AC5, dark: 0x5B8FE0),
        usesSystemListSelection: false
    )

    /// Aero: translucent glass title bar, soft blue gradients, outlined selection.
    static let windows7 = ThemeStyle(
        accentColor: .themed(light: 0x3399FF, dark: 0x5AAEFF),
        titleBar: Fill(top: tone(0xDCEAF8, 0x4A607A, alpha: 0.7), bottom: tone(0xB7D0EA, 0x2C3B4E, alpha: 0.7)),
        titleBarGlass: true,
        titleBarText: nil,
        activeTab: tone(0xFFFFFF, 0x3A4350, alpha: 0.85),
        toolbar: Fill(top: tone(0xFBFDFF, 0x3A4350), bottom: tone(0xDCE7F5, 0x2A313B)),
        content: tone(0xFFFFFF, 0x1E2126),
        sidebar: tone(0xFAFCFE, 0x23272D),
        statusBar: Fill(top: tone(0xF2F7FC, 0x2E3540), bottom: tone(0xDFE9F5, 0x262C35)),
        field: tone(0xFFFFFF, 0x1A1D21),
        border: tone(0xA7B7CC, 0x4B5666),
        controlRadius: 3, tabRadius: 4, fieldRadius: 2, itemRadius: 3,
        selectionFill: .themed(light: 0x3399FF, dark: 0x5AAEFF, alpha: 0.22),
        selectionBorder: .themed(light: 0x7DA2CE, dark: 0x5A8CC8),
        usesSystemListSelection: false
    )

    /// Flat and square, with the outlined pale-blue selection.
    static let windows10 = ThemeStyle(
        accentColor: .themed(light: 0x0078D7, dark: 0x4BA3E8),
        titleBar: Fill(tone(0xFFFFFF, 0x1F1F1F)),
        titleBarGlass: false,
        titleBarText: nil,
        activeTab: tone(0xF5F6F7, 0x2B2B2B),
        toolbar: Fill(tone(0xF5F6F7, 0x2B2B2B)),
        content: tone(0xFFFFFF, 0x202020),
        sidebar: tone(0xFFFFFF, 0x202020),
        statusBar: Fill(tone(0xFFFFFF, 0x202020)),
        field: tone(0xFFFFFF, 0x1F1F1F),
        border: tone(0xD9D9D9, 0x434343),
        controlRadius: 0, tabRadius: 0, fieldRadius: 0, itemRadius: 0,
        selectionFill: .themed(light: 0x0078D7, dark: 0x4BA3E8, alpha: 0.2),
        selectionBorder: .themed(light: 0x99D1FF, dark: 0x4BA3E8),
        usesSystemListSelection: false
    )

    /// Fluent: Mica-like tab strip, rounded corners, soft selection.
    static let windows11 = ThemeStyle(
        accentColor: .themed(light: 0x0067C0, dark: 0x4CC2FF),
        titleBar: Fill(tone(0xEAEEF3, 0x1C1C1C, alpha: 0.75)),
        titleBarGlass: true,
        titleBarText: nil,
        activeTab: tone(0xF9F9F9, 0x2B2B2B),
        toolbar: Fill(tone(0xF9F9F9, 0x2B2B2B)),
        content: tone(0xFFFFFF, 0x191919),
        sidebar: tone(0xFFFFFF, 0x191919),
        statusBar: Fill(tone(0xFFFFFF, 0x191919)),
        field: tone(0xFFFFFF, 0x1F1F1F),
        border: tone(0xD1D1D1, 0x3D3D3D),
        controlRadius: 4, tabRadius: 8, fieldRadius: 4, itemRadius: 4,
        selectionFill: .themed(light: 0x0067C0, dark: 0x4CC2FF, alpha: 0.18),
        selectionBorder: nil,
        usesSystemListSelection: false
    )

    /// Ubuntu's GNOME (Yaru): grey header bar, orange accent, generous rounding.
    static let gnome = ThemeStyle(
        accentColor: .themed(light: 0xE95420, dark: 0xE95420),
        titleBar: Fill(tone(0xEBEBEB, 0x303030)),
        titleBarGlass: false,
        titleBarText: nil,
        activeTab: tone(0xDADADA, 0x454545),
        toolbar: Fill(tone(0xEBEBEB, 0x303030)),
        content: tone(0xFFFFFF, 0x1E1E1E),
        sidebar: tone(0xFAFAFA, 0x2B2B2B),
        statusBar: Fill(tone(0xFFFFFF, 0x1E1E1E)),
        field: tone(0xFFFFFF, 0x3A3A3A),
        border: tone(0xCFCFCF, 0x454545),
        controlRadius: 6, tabRadius: 6, fieldRadius: 8, itemRadius: 6,
        selectionFill: .themed(light: 0xE95420, dark: 0xE95420, alpha: 0.22),
        selectionBorder: nil,
        usesSystemListSelection: false
    )

    private static func tone(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1) -> Color {
        Color(nsColor: .themed(light: light, dark: dark, alpha: alpha))
    }
}

// MARK: - Color helpers

extension NSColor {
    /// A color that resolves per appearance, so every theme has a light and a dark variant.
    static func themed(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(rgb: isDark ? dark : light, alpha: alpha)
        }
    }

    convenience init(rgb: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255,
                  alpha: alpha)
    }
}

// MARK: - SwiftUI plumbing

private struct ThemeStyleKey: EnvironmentKey {
    static let defaultValue = ThemeStyle.standard
}

extension EnvironmentValues {
    var theme: ThemeStyle {
        get { self[ThemeStyleKey.self] }
        set { self[ThemeStyleKey.self] = newValue }
    }
}

/// Behind-window blur for glass title bars.
struct WindowGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
