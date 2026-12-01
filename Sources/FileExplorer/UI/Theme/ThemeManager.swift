import AppKit

/// Applies the window theme and the light/dark choice to the whole app. AppKit views, which
/// cannot read the SwiftUI environment, take the active style from here.
@MainActor
enum ThemeManager {
    private(set) static var style = ThemeStyle.standard

    static func apply(theme: AppThemeID, appearance: AppAppearance) {
        style = ThemeStyle.style(for: theme)
        NSApp.appearance = nsAppearance(for: appearance)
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
