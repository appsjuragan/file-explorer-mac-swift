import AppKit
import UniformTypeIdentifiers

/// Abstraction over macOS Launch Services queries and default-application updates.
protocol LaunchServicesHandling: Sendable {
    func defaultAppURL(for contentType: UTType) -> URL?
    func candidateAppURLs(for contentType: UTType) -> [URL]
    func bundleID(ofAppAt appURL: URL) -> String?
    func appURL(forBundleID bundleID: String) -> URL?
    func setDefault(appURL: URL, for contentType: UTType) async throws
}

extension LaunchServicesHandling {
    func currentDefaultBundleID(for contentType: UTType) -> String? {
        defaultAppURL(for: contentType).flatMap { bundleID(ofAppAt: $0) }
    }
}

/// Live Launch Services backend backed by `NSWorkspace`.
struct SystemLaunchServices: LaunchServicesHandling {
    func defaultAppURL(for contentType: UTType) -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: contentType)
    }

    func candidateAppURLs(for contentType: UTType) -> [URL] {
        NSWorkspace.shared.urlsForApplications(toOpen: contentType)
    }

    func bundleID(ofAppAt appURL: URL) -> String? {
        Bundle(url: appURL)?.bundleIdentifier
    }

    func appURL(forBundleID bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    func setDefault(appURL: URL, for contentType: UTType) async throws {
        try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: contentType)
    }
}

/// Convenience namespace matching the original OpenWith Keeper Launch Services API.
enum LaunchServicesClient {
    private static let system = SystemLaunchServices()

    static func defaultAppURL(for contentType: UTType) -> URL? {
        system.defaultAppURL(for: contentType)
    }

    static func candidateAppURLs(for contentType: UTType) -> [URL] {
        system.candidateAppURLs(for: contentType)
    }

    static func bundleID(ofAppAt appURL: URL) -> String? {
        system.bundleID(ofAppAt: appURL)
    }

    static func appURL(forBundleID bundleID: String) -> URL? {
        system.appURL(forBundleID: bundleID)
    }

    static func currentDefaultBundleID(for contentType: UTType) -> String? {
        system.currentDefaultBundleID(for: contentType)
    }

    static func setDefault(appURL: URL, for contentType: UTType) async throws {
        try await system.setDefault(appURL: appURL, for: contentType)
    }
}
