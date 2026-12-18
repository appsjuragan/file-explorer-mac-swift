import XCTest
@testable import FileExplorer

final class TabPopOutTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileExplorerTabPopOutTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    @MainActor
    private func makeModel(
        prefs: AppPreferences? = nil,
        registry: WindowRegistry = WindowRegistry()
    ) -> (model: ExplorerModel, prefs: AppPreferences, folderViews: FolderViewStore, registry: WindowRegistry) {
        let prefs = prefs ?? AppPreferences(store: ResilientPreferencesStore(directory: tempDir, baseName: "prefs"))
        let folderViews = FolderViewStore(directory: tempDir, baseName: "folder-views")
        let model = ExplorerModel(prefs: prefs, folderViews: folderViews, windowRegistry: registry)
        return (model, prefs, folderViews, registry)
    }

    @MainActor
    func testPopOutFailsWhenOnlyOneTabExists() {
        let (model, _, _, registry) = makeModel()
        var openedCount = 0
        registry.openWindow = { openedCount += 1 }

        XCTAssertEqual(model.tabs.count, 1)
        XCTAssertFalse(model.popOutTab(model.activeTabID))
        XCTAssertEqual(model.tabs.count, 1)
        XCTAssertEqual(openedCount, 0)
        XCTAssertNil(registry.takePendingDetachedTab())
    }

    @MainActor
    func testPopOutActiveTabPreservesHistoryAndIgnoresRestoredSessionTabs() throws {
        let folderA = tempDir.appendingPathComponent("FolderA").path
        let folderB = tempDir.appendingPathComponent("FolderB").path
        let folderC = tempDir.appendingPathComponent("FolderC").path
        try FileManager.default.createDirectory(atPath: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: folderB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: folderC, withIntermediateDirectories: true)

        let (source, prefs, folderViews, registry) = makeModel()
        var openWindowCalls = 0
        registry.openWindow = { openWindowCalls += 1 }

        source.navigate(to: folderA, replace: true)
        source.newTab(path: folderB)
        source.navigate(to: folderC)
        let poppedTabID = source.activeTabID
        XCTAssertEqual(source.tabs.count, 2)
        XCTAssertEqual(source.activeTab.history, [folderB, folderC])

        // Persist a multi-tab session to confirm the popped-out window does not restore other tabs.
        source.saveSession()
        XCTAssertTrue(prefs.value.restoreSession)
        XCTAssertEqual(prefs.value.lastSession?.tabs.count, 2)

        XCTAssertTrue(source.popOutTab(poppedTabID))
        XCTAssertEqual(openWindowCalls, 1)
        XCTAssertEqual(source.tabs.count, 1)
        XCTAssertEqual(source.currentPath, folderA)

        let detachedWindowModel = ExplorerModel(prefs: prefs, folderViews: folderViews, windowRegistry: registry)
        detachedWindowModel.start()

        XCTAssertEqual(detachedWindowModel.tabs.count, 1)
        XCTAssertEqual(detachedWindowModel.activeTabID, poppedTabID)
        XCTAssertEqual(detachedWindowModel.currentPath, folderC)
        XCTAssertEqual(detachedWindowModel.activeTab.history, [folderB, folderC])
        XCTAssertTrue(detachedWindowModel.canGoBack)
        XCTAssertFalse(detachedWindowModel.canGoForward)

        detachedWindowModel.goBack()
        XCTAssertEqual(detachedWindowModel.currentPath, folderB)
    }

    @MainActor
    func testPopOutInactiveTabKeepsSourceActiveTabUnchanged() throws {
        let folderA = tempDir.appendingPathComponent("Alpha").path
        let folderB = tempDir.appendingPathComponent("Beta").path
        try FileManager.default.createDirectory(atPath: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: folderB, withIntermediateDirectories: true)

        let (source, prefs, folderViews, registry) = makeModel()
        var openWindowCalls = 0
        registry.openWindow = { openWindowCalls += 1 }

        source.navigate(to: folderA, replace: true)
        let firstTabID = source.activeTabID
        source.newTab(path: folderB)
        let secondTabID = source.activeTabID
        XCTAssertEqual(source.currentPath, folderB)

        XCTAssertTrue(source.popOutTab(firstTabID))
        XCTAssertEqual(openWindowCalls, 1)
        XCTAssertEqual(source.tabs.map(\.id), [secondTabID])
        XCTAssertEqual(source.activeTabID, secondTabID)
        XCTAssertEqual(source.currentPath, folderB)

        let poppedWindowModel = ExplorerModel(prefs: prefs, folderViews: folderViews, windowRegistry: registry)
        poppedWindowModel.start()
        XCTAssertEqual(poppedWindowModel.tabs.map(\.id), [firstTabID])
        XCTAssertEqual(poppedWindowModel.currentPath, folderA)
    }

    func testIsPointOutsideWindowDetectsBoundary() {
        let frame = NSRect(x: 100, y: 100, width: 800, height: 600)

        XCTAssertFalse(ExplorerModel.isPointOutsideWindow(NSPoint(x: 500, y: 400), windowFrame: frame))
        XCTAssertFalse(ExplorerModel.isPointOutsideWindow(NSPoint(x: 100, y: 100), windowFrame: frame))
        XCTAssertTrue(ExplorerModel.isPointOutsideWindow(NSPoint(x: 500, y: 705), windowFrame: frame))
        XCTAssertTrue(ExplorerModel.isPointOutsideWindow(NSPoint(x: 500, y: 95), windowFrame: frame))
        XCTAssertTrue(ExplorerModel.isPointOutsideWindow(NSPoint(x: 95, y: 400), windowFrame: frame))
        XCTAssertTrue(ExplorerModel.isPointOutsideWindow(NSPoint(x: 905, y: 400), windowFrame: frame))
        XCTAssertFalse(ExplorerModel.isPointOutsideWindow(NSPoint(x: 500, y: 95), windowFrame: nil))
    }

    func testDetachedWindowFramePositionsAtDropPointAndClampsToScreen() {
        let visible = NSRect(x: 0, y: 0, width: 1920, height: 1055)
        let source = NSRect(x: 200, y: 200, width: 1000, height: 700)

        let dropped = ExplorerModel.detachedWindowFrame(
            from: source,
            dropScreenPoint: NSPoint(x: 1200, y: 800),
            visibleFrame: visible
        )
        XCTAssertEqual(dropped?.size, source.size)
        XCTAssertEqual(dropped?.origin.x, 1040)
        XCTAssertEqual(dropped?.origin.y, 119)

        // Drop near top-right corner clamps within visibleFrame.
        let clamped = ExplorerModel.detachedWindowFrame(
            from: source,
            dropScreenPoint: NSPoint(x: 1900, y: 1050),
            visibleFrame: visible
        )
        XCTAssertNotNil(clamped)
        XCTAssertLessThanOrEqual(clamped!.maxX, visible.maxX)
        XCTAssertLessThanOrEqual(clamped!.maxY, visible.maxY)
        XCTAssertGreaterThanOrEqual(clamped!.minX, visible.minX)
        XCTAssertGreaterThanOrEqual(clamped!.minY, visible.minY)

        // Context-menu pop-out without drop point cascades from source window.
        let cascaded = ExplorerModel.detachedWindowFrame(
            from: source,
            dropScreenPoint: nil,
            visibleFrame: visible
        )
        XCTAssertEqual(cascaded, NSRect(x: 228, y: 172, width: 1000, height: 700))
    }
}
