import XCTest
@testable import FileExplorer

final class ConfigStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileExplorerConfigTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testResilientStoreSavesAndRecoversFromBackup1AndBackup2() throws {
        let store = ResilientConfigStore<Prefs>(baseName: "config", directory: tempDir)

        var first = Prefs()
        first.theme = .windows11
        first.viewMode = .large
        store.saveSync(first)

        var second = first
        second.theme = .windows7
        second.sortKey = .modified
        store.saveSync(second)

        XCTAssertTrue(FileManager.default.fileExists(atPath: store.primaryURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.backup1URL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.backup2URL.path))

        // Normal load reads primary.
        let normal = store.loadWithOutcome(defaultValue: { Prefs() })
        XCTAssertEqual(normal.source, .primary)
        XCTAssertEqual(normal.value, second)

        // Corrupt primary (truncated / bad checksum) -> recovers latest from backup1 and repairs primary.
        try Data("FECFG01\n0000000000000000\n{corrupt".utf8).write(to: store.primaryURL)
        let fromBak1 = store.loadWithOutcome(defaultValue: { Prefs() })
        XCTAssertEqual(fromBak1.source, .backup1)
        XCTAssertEqual(fromBak1.value, second)

        // Primary should now be repaired.
        let repaired = store.loadWithOutcome(defaultValue: { Prefs() })
        XCTAssertEqual(repaired.source, .primary)
        XCTAssertEqual(repaired.value, second)

        // Corrupt both primary and backup1 -> recovers previous valid generation from backup2.
        try Data("garbage-primary".utf8).write(to: store.primaryURL)
        try Data("garbage-bak1".utf8).write(to: store.backup1URL)
        let fromBak2 = store.loadWithOutcome(defaultValue: { Prefs() })
        XCTAssertEqual(fromBak2.source, .backup2)
        XCTAssertEqual(fromBak2.value, first)

        // Primary and backup1 should both be repaired after recovery.
        let repairedAfterBak2 = store.loadWithOutcome(defaultValue: { Prefs() })
        XCTAssertEqual(repairedAfterBak2.source, .primary)
        XCTAssertEqual(repairedAfterBak2.value, first)
    }

    func testResilientPreferencesMigratesFromUserDefaults() throws {
        let suiteName = "fe.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var legacy = Prefs()
        legacy.theme = .gnome
        legacy.showHidden = true
        let encoded = try JSONEncoder().encode(legacy)
        defaults.set(encoded, forKey: "fe.prefs.v1")

        let store = ResilientPreferencesStore(
            directory: tempDir,
            baseName: "config",
            legacyDefaults: defaults,
            legacyKey: "fe.prefs.v1"
        )
        let loaded = store.load()
        XCTAssertEqual(loaded, legacy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("config.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("config.bak1.json").path))
    }

    @MainActor
    func testFolderViewStorePersistsPerFolderAndRestoresInExplorerModel() throws {
        let prefsStore = ResilientPreferencesStore(directory: tempDir, baseName: "prefs")
        let prefs = AppPreferences(store: prefsStore)
        let folderViews = FolderViewStore(directory: tempDir, baseName: "folder-views")

        let folderA = tempDir.appendingPathComponent("FolderA").path
        let folderB = tempDir.appendingPathComponent("FolderB").path
        try FileManager.default.createDirectory(atPath: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: folderB, withIntermediateDirectories: true)

        let model = ExplorerModel(prefs: prefs, folderViews: folderViews)
        model.navigate(to: folderA)
        model.setViewMode(.large)
        model.setSort(.modified)
        model.setGroupBy(.type)

        model.navigate(to: folderB)
        XCTAssertEqual(model.viewMode, .details)
        XCTAssertEqual(model.sortKey, .name)
        XCTAssertEqual(model.groupBy, .none)

        model.setViewMode(.tiles)
        model.setSort(.size)

        // Switching back to FolderA restores FolderA's exact settings.
        model.navigate(to: folderA + "/")
        XCTAssertEqual(model.viewMode, .large)
        XCTAssertEqual(model.sortKey, .modified)
        XCTAssertEqual(model.sortDirection, .descending)
        XCTAssertEqual(model.groupBy, .type)

        folderViews.flush()

        // Reload from disk in a fresh FolderViewStore instance.
        let reloadedStore = FolderViewStore(directory: tempDir, baseName: "folder-views")
        let fallback = FolderViewConfig()
        XCTAssertEqual(reloadedStore.view(for: folderA, fallback: fallback),
                       FolderViewConfig(viewMode: .large, sortKey: .modified, sortDirection: .descending, groupBy: .type))
        XCTAssertEqual(reloadedStore.view(for: folderB, fallback: fallback),
                       FolderViewConfig(viewMode: .tiles, sortKey: .size, sortDirection: .descending, groupBy: .none))
    }

    /// The gallery lists fewer items than the other views, so entering or leaving it must lay the folder out again.
    @MainActor
    func testEnteringOrLeavingTheGalleryChangesWhatIsListed() {
        let folderViews = FolderViewStore(directory: tempDir, baseName: "gallery-views")
        var relayouts: [Bool] = []
        let subscription = folderViews.didChange.sink { relayouts.append($0.orderingChanged) }
        for mode in [ViewMode.gallery, .large, .tiles] {
            folderViews.update(path: "/tmp/photos", fallback: FolderViewConfig()) { $0.viewMode = mode }
        }
        subscription.cancel()
        XCTAssertEqual(relayouts, [true, true, false])
    }

    @MainActor
    func testManyFolderViewsSaveAndLookupAreFast() throws {
        let folderViews = FolderViewStore(directory: tempDir, baseName: "perf-views")
        let fallback = FolderViewConfig()

        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<500 {
            folderViews.update(path: "/tmp/folder-\(i)", fallback: fallback) { view in
                view.viewMode = i.isMultiple(of: 2) ? .large : .details
                view.sortKey = .modified
            }
        }
        folderViews.flush()
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        XCTAssertLessThan(elapsed, 1.0)
        let reloaded = FolderViewStore(directory: tempDir, baseName: "perf-views")
        XCTAssertEqual(reloaded.view(for: "/tmp/folder-42", fallback: fallback).viewMode, .large)
        XCTAssertEqual(reloaded.view(for: "/tmp/folder-43", fallback: fallback).viewMode, .details)
    }
}
