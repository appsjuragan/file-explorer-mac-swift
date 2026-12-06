import XCTest
@testable import FileExplorer

/// The parts of the Finder takeover that are plain logic. What macOS itself does with the
/// system calls (file viewer routing, Accessibility, Finder scripting) has to be tried on a Mac.
/// Each test runs on the main actor, like the code under test (set-up stays as XCTest declares it).
final class FinderTakeoverTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileExplorerTakeoverTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: Preferences

    @MainActor func testTakeoverOptionsRoundTripThroughPreferences() throws {
        var prefs = Prefs()
        XCTAssertTrue(prefs.takeoverOptions.isEmpty)

        let options = TakeoverOptions(routesFileViewerRequests: true, showsDialogCompanion: true,
                                      redirectsFinderWindows: false, quitsFinderWhileRunning: true)
        prefs.takeoverOptions = options
        prefs.takeoverPaused = true

        let decoded = try JSONDecoder().decode(Prefs.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(decoded.takeoverOptions, options)
        XCTAssertTrue(decoded.takeoverPaused)
        XCTAssertTrue(decoded.quitFinderWhileRunning)
    }

    @MainActor func testPreferencesFromBeforeTheSwitchStillDecode() throws {
        let older = Data(#"{"quitFinderWhileRunning":true,"setupShown":true}"#.utf8)
        let prefs = try JSONDecoder().decode(Prefs.self, from: older)
        XCTAssertFalse(prefs.takeoverPaused)
        XCTAssertFalse(prefs.showsDialogCompanion)
        XCTAssertTrue(prefs.takeoverOptions.quitsFinderWhileRunning)
    }

    // MARK: Requests from other apps

    @MainActor func testOnlyExistingAbsolutePathsAreShown() {
        XCTAssertTrue(FinderTakeover.isShowable(tempDir.path))
        XCTAssertFalse(FinderTakeover.isShowable("relative/path"))
        XCTAssertFalse(FinderTakeover.isShowable(tempDir.path + "/missing"))
        XCTAssertFalse(FinderTakeover.isShowable(tempDir.path + "\0/etc"))
    }

    @MainActor func testBounceGuardRecognisesItsOwnRequestOnce() {
        RevealBounceGuard.reset()
        let now = Date()
        RevealBounceGuard.record(["/tmp/report.pdf"], now: now)
        XCTAssertTrue(RevealBounceGuard.consume("/tmp/report.pdf", now: now.addingTimeInterval(0.5)))
        XCTAssertFalse(RevealBounceGuard.consume("/tmp/report.pdf", now: now.addingTimeInterval(0.6)))
    }

    @MainActor func testBounceGuardForgetsOldRequests() {
        RevealBounceGuard.reset()
        let now = Date()
        RevealBounceGuard.record(["/tmp/report.pdf"], now: now)
        let later = now.addingTimeInterval(RevealBounceGuard.window + 1)
        XCTAssertFalse(RevealBounceGuard.consume("/tmp/report.pdf", now: later))
    }

    @MainActor func testPackagesAreNotHandedToFinderAsFolders() throws {
        let folder = tempDir.appendingPathComponent("Plain", isDirectory: true)
        let app = tempDir.appendingPathComponent("Tool.app", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)

        XCTAssertTrue(FinderReplacement.isBrowsableFolder(folder.path))
        XCTAssertFalse(FinderReplacement.isBrowsableFolder(app.path), "Finder would launch an app handed to it as a folder")
        XCTAssertFalse(FinderReplacement.isBrowsableFolder(tempDir.path + "/missing"))
    }

    // MARK: Finder windows

    @MainActor func testFinderReportIsParsed() {
        let report = FinderScripting.parseReport([
            "/Users/me/Downloads/report.pdf",
            "412\t/Users/me/Downloads/",
            "97\t/Volumes/Data/With\tTab/",
            "not a window line",
            "x\t/Users/me"
        ])
        XCTAssertEqual(report.frontSelection, "/Users/me/Downloads/report.pdf")
        XCTAssertEqual(report.windows, [
            FinderScripting.Window(id: 412, folder: "/Users/me/Downloads"),
            FinderScripting.Window(id: 97, folder: "/Volumes/Data/With\tTab")
        ])
    }

    @MainActor func testFinderReportWithoutSelectionOrWindows() {
        let report = FinderScripting.parseReport([""])
        XCTAssertNil(report.frontSelection)
        XCTAssertTrue(report.windows.isEmpty)
    }

    @MainActor func testRevealedItemIsUsedOnlyForTheFrontWindowThatHoldsIt() {
        let front = FinderScripting.Window(id: 1, folder: "/Users/me/Downloads")
        let back = FinderScripting.Window(id: 2, folder: "/Users/me/Documents")
        let selection = "/Users/me/Downloads/report.pdf"

        XCTAssertEqual(FinderWindowRedirect.target(for: front, frontWindow: front, frontSelection: selection), selection)
        XCTAssertEqual(FinderWindowRedirect.target(for: back, frontWindow: front, frontSelection: selection), back.folder)
        XCTAssertEqual(FinderWindowRedirect.target(for: front, frontWindow: front, frontSelection: "/elsewhere/file"),
                       front.folder)
        XCTAssertEqual(FinderWindowRedirect.target(for: front, frontWindow: front, frontSelection: nil), front.folder)
    }

    @MainActor func testTrashStaysInFinder() {
        XCTAssertTrue(FinderWindowRedirect.isRedirectable(tempDir.path))
        XCTAssertFalse(FinderWindowRedirect.isRedirectable(NSHomeDirectory() + "/.Trash"))
        XCTAssertFalse(FinderWindowRedirect.isRedirectable("/Volumes/Data/.Trashes/501"))
        XCTAssertFalse(FinderWindowRedirect.isRedirectable(tempDir.path + "/missing"))
    }

    // MARK: Open and Save dialogs

    @MainActor func testOnlySystemFilePanelsCountAsDialogs() {
        XCTAssertEqual(FileDialog.Kind(identifier: "open-panel"), .open)
        XCTAssertEqual(FileDialog.Kind(identifier: "save-panel"), .save)
        XCTAssertNil(FileDialog.Kind(identifier: "preferences-window"))
        XCTAssertNil(FileDialog.Kind(identifier: nil))
    }

    @MainActor func testPathsTypedIntoADialogCannotCarryKeyPresses() {
        XCTAssertTrue(FileDialogDriver.isSafeToType("/Users/me/My Documents/Résumé"))
        XCTAssertFalse(FileDialogDriver.isSafeToType("Documents"))
        XCTAssertFalse(FileDialogDriver.isSafeToType("/Users/me/evil\nname"))
        XCTAssertFalse(FileDialogDriver.isSafeToType("/Users/me/evil\u{1B}name"))
    }

    @MainActor func testAccessibilityFrameIsFlippedIntoAppKitCoordinates() {
        let frame = ScreenGeometry.appKitFrame(fromAccessibility: CGRect(x: 100, y: 50, width: 800, height: 600),
                                               mainDisplayHeight: 1000)
        XCTAssertEqual(frame, CGRect(x: 100, y: 350, width: 800, height: 600))
    }

    @MainActor func testMiniBrowserStandsRightOfTheDialogWhenThereIsRoom() {
        let visible = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let dialog = CGRect(x: 300, y: 300, width: 800, height: 500)
        let frame = MiniBrowserPlacement.frame(beside: dialog, within: visible, width: 288, heightRange: 320...620)
        XCTAssertEqual(frame, CGRect(x: 1108, y: 300, width: 288, height: 500))
    }

    @MainActor func testMiniBrowserMovesLeftWhenTheRightSideIsFull() {
        let visible = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let dialog = CGRect(x: 700, y: 300, width: 850, height: 500)
        let frame = MiniBrowserPlacement.frame(beside: dialog, within: visible, width: 288, heightRange: 320...620)
        XCTAssertEqual(frame.maxX, dialog.minX - MiniBrowserPlacement.gap)
    }

    @MainActor func testMiniBrowserStaysOnScreenBesideAFullWidthDialog() {
        let visible = CGRect(x: 0, y: 25, width: 1280, height: 700)
        let dialog = CGRect(x: 0, y: 25, width: 1280, height: 900)
        let frame = MiniBrowserPlacement.frame(beside: dialog, within: visible, width: 288, heightRange: 320...620)
        XCTAssertTrue(visible.contains(frame))
        XCTAssertEqual(frame.height, 620)
    }

    @MainActor func testMiniBrowserFitsAScreenShorterThanItsSmallestHeight() {
        let visible = CGRect(x: 0, y: 0, width: 800, height: 300)
        let dialog = CGRect(x: 100, y: 50, width: 400, height: 200)
        let frame = MiniBrowserPlacement.frame(beside: dialog, within: visible, width: 288, heightRange: 320...620)
        XCTAssertEqual(frame.height, 300)
        XCTAssertTrue(visible.contains(frame))
    }

    // MARK: Permissions

    @MainActor func testPermissionsFollowTheChosenOptions() {
        XCTAssertEqual(SystemPermissions.relevant(to: TakeoverOptions(), startsAtLogin: false), [.fullDiskAccess])

        var options = TakeoverOptions()
        options.showsDialogCompanion = true
        XCTAssertEqual(SystemPermissions.relevant(to: options, startsAtLogin: true),
                       [.accessibility, .fullDiskAccess, .loginItem])

        options.redirectsFinderWindows = true
        XCTAssertEqual(SystemPermissions.relevant(to: options, startsAtLogin: false),
                       [.accessibility, .finderAutomation, .fullDiskAccess])
    }

    @MainActor func testOnlyFullDiskAccessIsOptional() {
        XCTAssertEqual(SystemPermission.allCases.filter(\.isOptional), [.fullDiskAccess])
    }
}
