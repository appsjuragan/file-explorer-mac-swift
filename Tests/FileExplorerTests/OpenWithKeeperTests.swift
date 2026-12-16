import UniformTypeIdentifiers
import XCTest
@testable import FileExplorer

private final class MockLaunchServices: LaunchServicesHandling, @unchecked Sendable {
    private let lock = NSLock()
    var defaultsByType: [String: URL] = [:]
    var candidatesByType: [String: [URL]] = [:]
    var bundleIDsByURL: [URL: String] = [:]
    var setDefaultCalls: [(url: URL, type: UTType)] = []

    func defaultAppURL(for contentType: UTType) -> URL? {
        lock.withLock { defaultsByType[contentType.identifier] }
    }

    func candidateAppURLs(for contentType: UTType) -> [URL] {
        lock.withLock { candidatesByType[contentType.identifier] ?? [] }
    }

    func bundleID(ofAppAt appURL: URL) -> String? {
        lock.withLock { bundleIDsByURL[appURL] }
    }

    func appURL(forBundleID bundleID: String) -> URL? {
        lock.withLock { bundleIDsByURL.first { $0.value == bundleID }?.key }
    }

    func setDefault(appURL: URL, for contentType: UTType) async throws {
        lock.withLock {
            defaultsByType[contentType.identifier] = appURL
            setDefaultCalls.append((appURL, contentType))
        }
    }
}

final class OpenWithKeeperTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenWithKeeperTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testNormalizedExtension() {
        XCTAssertEqual(AssociationRule.normalizedExtension(from: "pdf"), "pdf")
        XCTAssertEqual(AssociationRule.normalizedExtension(from: "  .PDF  "), "pdf")
        XCTAssertEqual(AssociationRule.normalizedExtension(from: "..md"), "md")
        XCTAssertNil(AssociationRule.normalizedExtension(from: ""))
        XCTAssertNil(AssociationRule.normalizedExtension(from: "."))
        XCTAssertNil(AssociationRule.normalizedExtension(from: "tar.gz"))
        XCTAssertNil(AssociationRule.normalizedExtension(from: "foo/bar"))
        XCTAssertNil(AssociationRule.normalizedExtension(from: "a b"))
    }

    func testRestoreLimiterCapsAndRecovers() {
        var limiter = RestoreLimiter(maxRestores: 3, window: 600)
        let t0 = Date(timeIntervalSince1970: 1_000)

        XCTAssertTrue(limiter.shouldRestore(ruleID: "pdf", now: t0))
        XCTAssertTrue(limiter.shouldRestore(ruleID: "pdf", now: t0.addingTimeInterval(10)))
        XCTAssertTrue(limiter.shouldRestore(ruleID: "pdf", now: t0.addingTimeInterval(20)))
        XCTAssertFalse(limiter.shouldRestore(ruleID: "pdf", now: t0.addingTimeInterval(30)))
        XCTAssertTrue(limiter.shouldRestore(ruleID: "txt", now: t0.addingTimeInterval(30)))

        // Past the 600-second sliding window from t0, restoring is allowed again.
        XCTAssertTrue(limiter.shouldRestore(ruleID: "pdf", now: t0.addingTimeInterval(601)))
    }

    func testPreferencesPersistence() throws {
        let store = ResilientPreferencesStore(directory: tempDir, baseName: "prefs")
        var prefs = Prefs()
        prefs.openWithKeeperEnabled = true
        prefs.openWithRules = [
            AssociationRule(fileExtension: "md", appBundleID: "com.example.Editor", isLocked: true),
            AssociationRule(fileExtension: "pdf", appBundleID: nil, isLocked: false)
        ]
        store.save(prefs)

        let loaded = store.load()
        XCTAssertTrue(loaded.openWithKeeperEnabled)
        XCTAssertEqual(loaded.openWithRules, prefs.openWithRules)
    }

    @MainActor
    func testToggleServiceAddAssignRestoreAndContextMenu() async throws {
        let prefsStore = ResilientPreferencesStore(directory: tempDir, baseName: "prefs")
        let prefs = AppPreferences(store: prefsStore)
        let folderViews = FolderViewStore(directory: tempDir, baseName: "folder-views")
        let ls = MockLaunchServices()

        let appA = URL(fileURLWithPath: "/Applications/AppA.app")
        let appB = URL(fileURLWithPath: "/Applications/AppB.app")
        let txtType = UTType.plainText.identifier
        ls.bundleIDsByURL[appA] = "com.example.appA"
        ls.bundleIDsByURL[appB] = "com.example.appB"
        ls.defaultsByType[txtType] = appB
        ls.candidatesByType[txtType] = [appA, appB, appA]

        let keeper = OpenWithKeeperService(
            prefs: prefs,
            launchServices: ls,
            limiter: RestoreLimiter(maxRestores: 3, window: 600),
            monitoredDirectoryURL: tempDir
        )

        XCTAssertFalse(keeper.isEnabled)
        keeper.toggleEnabled()
        XCTAssertTrue(keeper.isEnabled)
        XCTAssertTrue(prefs.value.openWithKeeperEnabled)

        let choiceA = AppChoice(bundleID: "com.example.appA", name: "AppA", icon: NSImage(), url: appA)
        let assignError = await keeper.assign(choiceA, toExtension: "txt", keep: true)
        XCTAssertNil(assignError)
        XCTAssertEqual(keeper.rules, [AssociationRule(fileExtension: "txt", appBundleID: "com.example.appA", isLocked: true)])

        // Simulate another app stealing the default for .txt.
        ls.defaultsByType[txtType] = appB
        await keeper.restoreLockedRules()
        XCTAssertEqual(ls.defaultsByType[txtType], appA)

        // When toggled OFF, restoreLockedRules does not rewrite drifted associations.
        keeper.setEnabled(false)
        XCTAssertFalse(prefs.value.openWithKeeperEnabled)
        ls.defaultsByType[txtType] = appB
        await keeper.restoreLockedRules()
        XCTAssertEqual(ls.defaultsByType[txtType], appB)

        // Refreshing updates unlocked rules without overwriting locked ones.
        let unlocked = keeper.addRule(forExtension: "md")
        XCTAssertEqual(unlocked?.isLocked, false)
        ls.defaultsByType[txtType] = appA
        keeper.refreshFromSystem()
        XCTAssertEqual(keeper.rules.first { $0.fileExtension == "txt" }?.appBundleID, "com.example.appA")

        // Verify file request validation & ContextMenuBuilder "Open with" submenu.
        let sampleFile = tempDir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: sampleFile)
        XCTAssertEqual(keeper.makeRequest(forFileAt: sampleFile.path)?.fileExtension, "txt")

        let noExtFile = tempDir.appendingPathComponent("README")
        try Data("hi".utf8).write(to: noExtFile)
        XCTAssertNil(keeper.makeRequest(forFileAt: noExtFile.path))
        XCTAssertNotNil(keeper.errorMessage)

        let model = ExplorerModel(prefs: prefs, folderViews: folderViews)
        model.navigate(to: tempDir.path, replace: true)
        try await Task.sleep(nanoseconds: 150_000_000)
        let menu = ContextMenuBuilder(model: model, shouldShowDonateReminder: { false }).menu(for: sampleFile.path)
        let openWithItem = menu.items.first { $0.title == "Open with" }
        XCTAssertNotNil(openWithItem?.submenu)
        let subTitles = openWithItem?.submenu?.items.map(\.title) ?? []
        XCTAssertTrue(subTitles.contains("Other…"))
        XCTAssertTrue(subTitles.contains("Always Open With…"))
    }
}
