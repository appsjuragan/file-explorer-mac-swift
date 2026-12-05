import AppKit

/// Applies the window theme and the light/dark choice to the whole app. AppKit views, which
/// cannot read the SwiftUI environment, take the active style from here.
///
/// Styles are resolved once per theme + glass level and reused, so SwiftUI views and AppKit
/// lists all share the same value instead of rebuilding it on every update.
@MainActor
enum ThemeManager {
    private(set) static var style = ThemeStyle.standard

    /// At most one entry per theme and glass level (a few dozen small values).
    private static var resolvedStyles: [ThemeStyle.ID: ThemeStyle] = [:]

    static func resolvedStyle(for theme: AppThemeID, transparency: AppTransparency) -> ThemeStyle {
        let id = ThemeStyle.styleID(for: theme, transparency: transparency)
        if let cached = resolvedStyles[id] { return cached }
        let resolved = ThemeStyle.style(for: theme, transparency: transparency)
        resolvedStyles[id] = resolved
        return resolved
    }

    static func apply(theme: AppThemeID, appearance: AppAppearance, transparency: AppTransparency = .automatic) {
        style = resolvedStyle(for: theme, transparency: transparency)

        // Assigning the same appearance again still makes AppKit re-resolve every view.
        let target = nsAppearance(for: appearance)
        if NSApp.appearance?.name != target?.name {
            NSApp.appearance = target
        }
    }

    /// `nil` hands control back to the macOS setting.
    private static func nsAppearance(for appearance: AppAppearance) -> NSAppearance? {
        switch appearance {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}
