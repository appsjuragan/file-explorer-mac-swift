import AppKit
import SwiftUI

/// Visual tokens for one window theme. Views read these instead of hard-coding colors and
/// corner radii, so adding a theme means adding one `ThemeStyle` value below.
///
/// A style is fully determined by its `id` (theme + glass level), so equality is an identity
/// check. That keeps SwiftUI from re-rendering every `@Environment(\.theme)` reader when the
/// same style is handed down again. Resolved styles are cached by `ThemeManager`.
struct ThemeStyle: Equatable {
    /// How much of the chrome lets the desktop show through.
    enum GlassLevel: Hashable {
        case off
        case titleBarOnly
        case low
        case medium
        case high
    }

    struct ID: Hashable {
        let theme: AppThemeID
        let glass: GlassLevel
    }

    /// Vertical two-stop fill; a flat color is the same stop twice.
    struct Fill {
        let top: Color
        let bottom: Color
        /// Built once per fill instead of on every view update.
        let gradient: LinearGradient

        init(_ color: Color) {
            self.init(top: color, bottom: color)
        }

        init(top: Color, bottom: Color) {
            self.top = top
            self.bottom = bottom
            gradient = LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
        }

        func opacity(_ factor: Double) -> Fill {
            Fill(top: top.opacity(factor), bottom: bottom.opacity(factor))
        }
    }

    private(set) var id: ID

    // Chrome
    private(set) var accentColor: NSColor
    private(set) var titleBar: Fill
    /// Blurs the desktop behind the tab strip (Aero glass, Mica).
    private(set) var titleBarGlass: Bool
    /// Extends behind-window glass across the toolbar, panes, and status bar (Windows 7 Aero / Transparency levels).
    private(set) var chromeGlass: Bool
    /// Subtle top specular highlight on the Aero glass title bar.
    private(set) var titleBarSheen: Bool
    private(set) var glassMaterial: NSVisualEffectView.Material
    /// Text on the title bar; `nil` keeps the system label color.
    private(set) var titleBarText: Color?
    private(set) var activeTab: Color
    private(set) var toolbar: Fill
    private(set) var content: Color
    private(set) var sidebar: Color
    private(set) var statusBar: Fill
    private(set) var field: Color
    private(set) var border: Color

    var isTranslucent: Bool { titleBarGlass || chromeGlass }

    // Shapes
    private(set) var controlRadius: CGFloat
    private(set) var tabRadius: CGFloat
    private(set) var fieldRadius: CGFloat
    private(set) var itemRadius: CGFloat

    // File list selection (AppKit)
    private(set) var selectionFill: NSColor
    private(set) var selectionBorder: NSColor?
    /// `true` leaves the Details table's selection to AppKit, exactly as before themes existed.
    private(set) var usesSystemListSelection: Bool

    var accent: Color { Color(nsColor: accentColor) }

    /// Small radii shrink with the theme (square on Windows 10) but never grow past the design.
    func capped(_ radius: CGFloat) -> CGFloat { min(radius, controlRadius) }

    static func == (lhs: ThemeStyle, rhs: ThemeStyle) -> Bool { lhs.id == rhs.id }
}

// MARK: - Theme definitions

extension ThemeStyle {
    /// Opacity of each chrome surface when glass spans the whole window.
    private struct ChromeOpacity {
        let titleBar: Double
        let toolbar: Double
        let activeTab: Double
        let sidebar: Double
        let statusBar: Double
        let content: Double
        let field: Double

        static let low = ChromeOpacity(titleBar: 0.64, toolbar: 0.88, activeTab: 0.92, sidebar: 0.88,
                                       statusBar: 0.86, content: 0.96, field: 0.96)
        static let medium = ChromeOpacity(titleBar: 0.48, toolbar: 0.80, activeTab: 0.86, sidebar: 0.78,
                                          statusBar: 0.76, content: 0.92, field: 0.94)
        static let high = ChromeOpacity(titleBar: 0.30, toolbar: 0.62, activeTab: 0.72, sidebar: 0.60,
                                        statusBar: 0.58, content: 0.80, field: 0.86)
    }

    /// The standard theme has clear bars, so its glass tint is a fraction of the window color.
    private static let standardBarTintFactor = 0.45
    private static let titleBarOnlyOpacity = 0.65

    /// Builds the style for a theme and transparency choice. Views should not call this per
    /// update; `ThemeManager.resolvedStyle(for:transparency:)` returns the cached value.
    static func style(for theme: AppThemeID, transparency: AppTransparency = .automatic) -> ThemeStyle {
        let glass = effectiveGlassLevel(for: theme, transparency: transparency)
        return baseStyle(for: theme).applying(glass)
    }

    static func styleID(for theme: AppThemeID, transparency: AppTransparency) -> ID {
        ID(theme: theme, glass: effectiveGlassLevel(for: theme, transparency: transparency))
    }

    private static func baseStyle(for theme: AppThemeID) -> ThemeStyle {
        switch theme {
        case .standard: return .standard
        case .windowsXP: return .windowsXP
        case .windows7: return .windows7
        case .windows10: return .windows10
        case .windows11: return .windows11
        case .gnome: return .gnome
        }
    }

    private static func effectiveGlassLevel(for theme: AppThemeID, transparency: AppTransparency) -> GlassLevel {
        guard theme.supportsTransparency else { return .off }
        switch transparency {
        case .off: return .off
        case .low: return .low
        case .medium: return .medium
        case .high: return .high
        case .automatic:
            switch theme {
            case .windows7: return .medium
            case .windows11: return .titleBarOnly
            case .standard, .windowsXP, .windows10, .gnome: return .off
            }
        }
    }

    /// Returns this base style with the glass level applied. Only the tokens that differ
    /// between levels are touched; everything else is carried over as is.
    private func applying(_ glass: GlassLevel) -> ThemeStyle {
        var style = self
        style.id = ID(theme: id.theme, glass: glass)
        style.titleBarGlass = glass != .off
        style.chromeGlass = false
        style.titleBarSheen = false
        style.glassMaterial = .underWindowBackground

        switch glass {
        case .off:
            break
        case .titleBarOnly:
            style.titleBar = titleBar.opacity(Self.titleBarOnlyOpacity)
        case .low:
            style.applyChromeGlass(.low)
        case .medium:
            style.applyChromeGlass(.medium)
        case .high:
            style.applyChromeGlass(.high)
        }
        return style
    }

    private mutating func applyChromeGlass(_ opacity: ChromeOpacity) {
        let isStandard = id.theme == .standard
        chromeGlass = true
        titleBarSheen = id.theme == .windows7
        glassMaterial = .popover
        titleBar = titleBar.opacity(opacity.titleBar)
        activeTab = activeTab.opacity(opacity.activeTab)
        sidebar = sidebar.opacity(opacity.sidebar)
        field = field.opacity(opacity.field)

        if isStandard {
            let window = Color(nsColor: .windowBackgroundColor)
            content = window.opacity(opacity.content)
            toolbar = Fill(window.opacity(opacity.toolbar * Self.standardBarTintFactor))
            statusBar = Fill(window.opacity(opacity.statusBar * Self.standardBarTintFactor))
        } else {
            content = content.opacity(opacity.content)
            toolbar = toolbar.opacity(opacity.toolbar)
            statusBar = statusBar.opacity(opacity.statusBar)
            activeTab = toolbar.top
        }
    }

    /// The look the app shipped with: system colors only.
    static let standard = ThemeStyle(
        id: ID(theme: .standard, glass: .off),
        accentColor: .controlAccentColor,
        titleBar: Fill(Color.primary.opacity(0.04)),
        titleBarGlass: false,
        chromeGlass: false,
        titleBarSheen: false,
        glassMaterial: .underWindowBackground,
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
        id: ID(theme: .windowsXP, glass: .off),
        accentColor: .themed(light: 0x316AC5, dark: 0x5B8FE0),
        titleBar: Fill(top: tone(0x2B80F5, 0x1F5FC0), bottom: tone(0x0A4FD6, 0x0A3A9E)),
        titleBarGlass: false,
        chromeGlass: false,
        titleBarSheen: false,
        glassMaterial: .underWindowBackground,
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

    /// Aero: translucent glass frame, crystal blue gradients, glossy sheen, outlined selection.
    private static let windows7Top = tone(0xF5F9FE, 0x2F3B4A)
    static let windows7 = ThemeStyle(
        id: ID(theme: .windows7, glass: .off),
        accentColor: .themed(light: 0x0052B4, dark: 0x6BB8FF),
        titleBar: Fill(top: tone(0x62B2F6, 0x3B78B8), bottom: tone(0x2A7AD2, 0x1D4A82)),
        titleBarGlass: true,
        chromeGlass: true,
        titleBarSheen: true,
        glassMaterial: .popover,
        titleBarText: .white,
        activeTab: windows7Top,
        toolbar: Fill(top: windows7Top, bottom: tone(0xE1ECF8, 0x222B37)),
        content: tone(0xFFFFFF, 0x1B2027),
        sidebar: tone(0xF2F7FD, 0x212934),
        statusBar: Fill(top: tone(0xEFF6FD, 0x262F3C), bottom: tone(0xDCEAF8, 0x1E2630)),
        field: tone(0xFFFFFF, 0x181E26),
        border: tone(0x5B7EA3, 0x4E6885),
        controlRadius: 3, tabRadius: 4, fieldRadius: 2, itemRadius: 3,
        selectionFill: .themed(light: 0x3399FF, dark: 0x5AAEFF, alpha: 0.22),
        selectionBorder: .themed(light: 0x7DA2CE, dark: 0x5A8CC8),
        usesSystemListSelection: false
    )

    /// Flat and square, with the outlined pale-blue selection.
    static let windows10 = ThemeStyle(
        id: ID(theme: .windows10, glass: .off),
        accentColor: .themed(light: 0x0078D7, dark: 0x4BA3E8),
        titleBar: Fill(tone(0xFFFFFF, 0x1F1F1F)),
        titleBarGlass: false,
        chromeGlass: false,
        titleBarSheen: false,
        glassMaterial: .underWindowBackground,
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
        id: ID(theme: .windows11, glass: .off),
        accentColor: .themed(light: 0x0067C0, dark: 0x4CC2FF),
        titleBar: Fill(tone(0xEAEEF3, 0x1C1C1C)),
        titleBarGlass: true,
        chromeGlass: false,
        titleBarSheen: false,
        glassMaterial: .underWindowBackground,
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
        id: ID(theme: .gnome, glass: .off),
        accentColor: .themed(light: 0xE95420, dark: 0xE95420),
        titleBar: Fill(tone(0xEBEBEB, 0x303030)),
        titleBarGlass: false,
        chromeGlass: false,
        titleBarSheen: false,
        glassMaterial: .underWindowBackground,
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

// MARK: - Storage colors

extension ItemStorage {
    /// Name color in the file lists; `nil` keeps the normal label color.
    var nameColor: NSColor? {
        switch self {
        case .plain: return nil
        case .compressed: return StorageColors.compressed
        case .compressedEncrypted: return StorageColors.compressedEncrypted
        }
    }
}

/// Navy and teal on light backgrounds. Dark mode uses lighter tints of the same hues,
/// because navy on a dark list cannot be read. Built once and shared by every cell.
private enum StorageColors {
    static let compressed = NSColor.themed(light: 0x000080, dark: 0x8EB0FF)
    static let compressedEncrypted = NSColor.themed(light: 0x008080, dark: 0x4FD1C5)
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

/// Behind-window blur for glass chrome.
struct WindowGlass: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.state != state { nsView.state = state }
    }
}
