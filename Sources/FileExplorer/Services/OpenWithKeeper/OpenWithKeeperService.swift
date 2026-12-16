import AppKit
import Foundation
import UniformTypeIdentifiers

/// Watches `~/Library/Preferences/com.apple.LaunchServices` for association changes,
/// debounces event bursts, and pairs them with a periodic safety check timer.
private final class LaunchServicesDirectoryMonitor: @unchecked Sendable {
    private static let debounceSeconds: TimeInterval = 2.0
    private static let safetyCheckInterval: TimeInterval = 15 * 60
    private static let safetyCheckLeeway: TimeInterval = 5 * 60

    private let directoryURL: URL
    private let queue = DispatchQueue(label: "com.fileexplorer.openwithkeeper.monitor", qos: .utility)
    private var directorySource: DispatchSourceFileSystemObject?
    private var safetyTimer: DispatchSourceTimer?
    private var debounceWorkItem: DispatchWorkItem?
    private var onTrigger: (@Sendable () -> Void)?

    init(directoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Preferences/com.apple.LaunchServices", isDirectory: true)) {
        self.directoryURL = directoryURL
    }

    deinit {
        stop()
    }

    func start(onTrigger: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.onTrigger = onTrigger
            self.attachDirectorySourceIfNeeded()
            self.startSafetyTimerIfNeeded()
        }
    }

    func stop() {
        let cancelWork: () -> Void = {
            self.onTrigger = nil
            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil
            self.directorySource?.cancel()
            self.directorySource = nil
            self.safetyTimer?.cancel()
            self.safetyTimer = nil
        }
        queue.sync(execute: cancelWork)
    }

    private func attachDirectorySourceIfNeeded() {
        guard directorySource == nil else { return }
        let fileDescriptor = open(directoryURL.path, O_EVTONLY)
        guard fileDescriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write, .rename, .delete, .extend],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            self?.scheduleDebouncedTrigger()
        }
        source.setCancelHandler {
            close(fileDescriptor)
        }
        source.resume()
        directorySource = source
    }

    private func startSafetyTimerIfNeeded() {
        guard safetyTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + Self.safetyCheckInterval,
            repeating: Self.safetyCheckInterval,
            leeway: .seconds(Int(Self.safetyCheckLeeway))
        )
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.attachDirectorySourceIfNeeded()
            self.onTrigger?()
        }
        timer.resume()
        safetyTimer = timer
    }

    private func scheduleDebouncedTrigger() {
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.onTrigger?()
        }
        debounceWorkItem = item
        queue.asyncAfter(deadline: .now() + Self.debounceSeconds, execute: item)
    }
}

/// Integrated OpenWith Keeper service: manages per-extension default applications
/// and, when enabled in the menu, watches Launch Services to restore locked rules.
@MainActor
final class OpenWithKeeperService: ObservableObject {
    static let shared = OpenWithKeeperService()

    private static let menuIconSize = NSSize(width: 16, height: 16)

    @Published private(set) var rules: [AssociationRule]
    @Published private(set) var isEnabled: Bool
    @Published var errorMessage: String?

    private let prefs: AppPreferences
    private let launchServices: LaunchServicesHandling
    private let monitor: LaunchServicesDirectoryMonitor
    private var limiter: RestoreLimiter

    init(
        prefs: AppPreferences? = nil,
        launchServices: LaunchServicesHandling = SystemLaunchServices(),
        limiter: RestoreLimiter = RestoreLimiter(),
        monitoredDirectoryURL: URL? = nil
    ) {
        let resolvedPrefs = prefs ?? AppPreferences.shared
        self.prefs = resolvedPrefs
        self.launchServices = launchServices
        self.limiter = limiter
        self.monitor = monitoredDirectoryURL.map(LaunchServicesDirectoryMonitor.init(directoryURL:))
            ?? LaunchServicesDirectoryMonitor()
        self.rules = resolvedPrefs.value.openWithRules.sorted { $0.fileExtension < $1.fileExtension }
        self.isEnabled = resolvedPrefs.value.openWithKeeperEnabled
    }

    /// Starts the background monitor if the service is currently enabled.
    func start() {
        refreshFromSystem()
        syncMonitoringState(runImmediateRestore: isEnabled)
    }

    /// Enables or disables the OpenWith Keeper guard service and persists the choice.
    func setEnabled(_ enabled: Bool) {
        if prefs.value.openWithKeeperEnabled != enabled {
            prefs.value.openWithKeeperEnabled = enabled
            prefs.flush()
        }
        isEnabled = enabled
        syncMonitoringState(runImmediateRestore: enabled)
    }

    func toggleEnabled() {
        setEnabled(!isEnabled)
    }

    private func syncMonitoringState(runImmediateRestore: Bool) {
        if isEnabled {
            monitor.start { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.restoreLockedRules()
                }
            }
            if runImmediateRestore {
                Task { await restoreLockedRules() }
            }
        } else {
            monitor.stop()
        }
    }

    // MARK: - Rule management

    /// Unlocked rules follow whatever macOS currently says; locked rules keep the user's choice.
    func refreshFromSystem() {
        var updated = rules
        for index in updated.indices where !updated[index].isLocked {
            guard let contentType = updated[index].contentType else { continue }
            updated[index].appBundleID = launchServices.currentDefaultBundleID(for: contentType)
        }
        if updated != rules {
            store(updated)
        }
        isEnabled = prefs.value.openWithKeeperEnabled
    }

    @discardableResult
    func addRule(forExtension input: String) -> AssociationRule? {
        guard let fileExtension = AssociationRule.normalizedExtension(from: input) else {
            errorMessage = "“\(input)” is not a file extension. Try something like pdf or md."
            return nil
        }
        if let existing = rules.first(where: { $0.fileExtension == fileExtension }) {
            return existing
        }
        guard let contentType = UTType(filenameExtension: fileExtension) else {
            errorMessage = "macOS does not recognise .\(fileExtension)."
            return nil
        }
        let currentApp = launchServices.currentDefaultBundleID(for: contentType)
        let newRule = AssociationRule(fileExtension: fileExtension, appBundleID: currentApp, isLocked: false)
        store((rules + [newRule]).sorted { $0.fileExtension < $1.fileExtension })
        return newRule
    }

    func remove(_ rule: AssociationRule) {
        limiter.reset(ruleID: rule.id)
        store(rules.filter { $0.id != rule.id })
    }

    func setLocked(_ isLocked: Bool, for rule: AssociationRule) {
        update(rule) { $0.isLocked = isLocked && $0.appBundleID != nil }
        limiter.reset(ruleID: rule.id)
        if isLocked, rule.appBundleID != nil, isEnabled {
            Task { await restoreLockedRules() }
        }
    }

    /// Makes `app` the default for the extension, adds/updates the rule, and optionally keeps it.
    @discardableResult
    func assign(_ app: AppChoice, toExtension fileExtension: String, keep: Bool? = nil) async -> String? {
        guard let normalized = AssociationRule.normalizedExtension(from: fileExtension) else {
            let msg = "“\(fileExtension)” is not a valid file extension."
            errorMessage = msg
            return msg
        }
        guard let contentType = UTType(filenameExtension: normalized) else {
            let msg = "macOS does not recognise .\(normalized)."
            errorMessage = msg
            return msg
        }
        do {
            try await launchServices.setDefault(appURL: app.url, for: contentType)
            var updated = rules.filter { $0.fileExtension != normalized }
            let wasLocked = rules.first { $0.fileExtension == normalized }?.isLocked ?? false
            updated.append(
                AssociationRule(
                    fileExtension: normalized,
                    appBundleID: app.bundleID,
                    isLocked: keep ?? wasLocked
                )
            )
            limiter.reset(ruleID: normalized)
            store(updated.sorted { $0.fileExtension < $1.fileExtension })
            return nil
        } catch {
            let msg = "macOS did not change the app for .\(normalized): \(error.localizedDescription)"
            errorMessage = msg
            return msg
        }
    }

    /// Checks every locked rule and restores any whose Launch Services default drifted.
    func restoreLockedRules() async {
        guard isEnabled else { return }
        let lockedRules = rules.filter(\.isLocked)
        for rule in lockedRules {
            guard let wantedBundleID = rule.appBundleID,
                  let contentType = rule.contentType else { continue }
            guard launchServices.currentDefaultBundleID(for: contentType) != wantedBundleID else { continue }
            guard limiter.shouldRestore(ruleID: rule.id) else { continue }
            guard let wantedAppURL = launchServices.appURL(forBundleID: wantedBundleID) else { continue }
            try? await launchServices.setDefault(appURL: wantedAppURL, for: contentType)
        }
    }

    // MARK: - App lookup & picker

    func suggestedApps(forExtension fileExtension: String) -> [AppChoice] {
        guard let normalized = AssociationRule.normalizedExtension(from: fileExtension),
              let contentType = UTType(filenameExtension: normalized) else { return [] }
        return suggestedApps(forContentType: contentType)
    }

    func openWithChoices(forFileAt path: String) -> (defaultBundleID: String?, choices: [AppChoice]) {
        let url = URL(fileURLWithPath: path)
        let contentType = resolvedContentType(for: url)
        guard let contentType else { return (nil, []) }
        let defaultID = launchServices.currentDefaultBundleID(for: contentType)
        return (defaultID, suggestedApps(forContentType: contentType))
    }

    func appChoice(forBundleID bundleID: String?) -> AppChoice? {
        bundleID.flatMap { launchServices.appURL(forBundleID: $0) }.flatMap(makeChoice(appURL:))
    }

    /// Shows the standard open panel so the user can pick any installed application.
    func chooseAnyApp(title: String = "Choose an Application") -> AppChoice? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let appURL = panel.url else { return nil }
        guard let choice = makeChoice(appURL: appURL) else {
            errorMessage = "That item is not an app that can be used."
            return nil
        }
        return choice
    }

    /// Creates an OpenWithRequest for a file path when it has a valid file extension.
    func makeRequest(forFileAt path: String) -> OpenWithRequest? {
        let url = URL(fileURLWithPath: path)
        guard let ext = AssociationRule.normalizedExtension(from: url.pathExtension) else {
            errorMessage = "“\(url.lastPathComponent)” has no file extension, so there is no file type to assign."
            return nil
        }
        return OpenWithRequest(fileURL: url, fileExtension: ext)
    }

    // MARK: - Helpers

    private func suggestedApps(forContentType contentType: UTType) -> [AppChoice] {
        let choices = launchServices.candidateAppURLs(for: contentType).compactMap(makeChoice(appURL:))
        var seenBundleIDs = Set<String>()
        return choices
            .filter { seenBundleIDs.insert($0.bundleID).inserted }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func resolvedContentType(for url: URL) -> UTType? {
        if let ext = AssociationRule.normalizedExtension(from: url.pathExtension),
           let type = UTType(filenameExtension: ext) {
            return type
        }
        return (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
    }

    private func makeChoice(appURL: URL) -> AppChoice? {
        guard let bundleID = launchServices.bundleID(ofAppAt: appURL) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = Self.menuIconSize
        let name = FileManager.default.displayName(atPath: appURL.path).replacingOccurrences(of: ".app", with: "")
        return AppChoice(bundleID: bundleID, name: name, icon: icon, url: appURL)
    }

    private func update(_ rule: AssociationRule, change: (inout AssociationRule) -> Void) {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        var updated = rules
        change(&updated[index])
        store(updated)
    }

    private func store(_ newRules: [AssociationRule]) {
        rules = newRules
        prefs.value.openWithRules = newRules
        prefs.flush()
    }
}
