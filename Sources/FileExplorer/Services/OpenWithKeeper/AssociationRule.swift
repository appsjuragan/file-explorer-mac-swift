import AppKit
import Foundation
import UniformTypeIdentifiers

/// A file extension and the app the user wants assigned as its macOS default.
/// When `isLocked` is true and the OpenWith Keeper service is enabled, the service
/// restores this association if another app overrides it.
struct AssociationRule: Codable, Identifiable, Equatable, Sendable {
    let fileExtension: String
    var appBundleID: String?
    var isLocked: Bool

    var id: String { fileExtension }
    var contentType: UTType? { UTType(filenameExtension: fileExtension) }

    /// Normalizes extensions typed by the user (for example `".PDF "` -> `"pdf"`).
    /// Returns `nil` for empty strings, paths, or multi-part names containing dots or slashes.
    static func normalizedExtension(from input: String) -> String? {
        var cleaned = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        guard !cleaned.isEmpty,
              !cleaned.contains("."),
              !cleaned.contains("/"),
              cleaned.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }
        return cleaned
    }
}

/// An application candidate ready to display in menus and pickers.
struct AppChoice: Identifiable, Equatable {
    let bundleID: String
    let name: String
    let icon: NSImage
    let url: URL

    var id: String { bundleID }

    static func == (lhs: AppChoice, rhs: AppChoice) -> Bool { lhs.bundleID == rhs.bundleID }
}

/// Request to permanently configure the default application for a file's extension.
struct OpenWithRequest: Identifiable, Equatable {
    let fileURL: URL?
    let fileExtension: String

    var id: String { (fileURL?.path ?? "") + "::" + fileExtension }
}

/// Prevents fight loops when two tools keep rewriting the same file association.
/// Caps automatic restores per rule to `maxRestores` within a sliding `window`.
struct RestoreLimiter: Sendable {
    let maxRestores: Int
    let window: TimeInterval
    private var history: [String: [Date]] = [:]

    init(maxRestores: Int = 3, window: TimeInterval = 600) {
        self.maxRestores = maxRestores
        self.window = window
    }

    mutating func shouldRestore(ruleID: String, now: Date = Date()) -> Bool {
        let cutoff = now.addingTimeInterval(-window)
        var recent = (history[ruleID] ?? []).filter { $0 >= cutoff }
        guard recent.count < maxRestores else {
            history[ruleID] = recent
            return false
        }
        recent.append(now)
        history[ruleID] = recent
        return true
    }

    mutating func reset(ruleID: String? = nil) {
        if let ruleID {
            history.removeValue(forKey: ruleID)
        } else {
            history.removeAll()
        }
    }
}
