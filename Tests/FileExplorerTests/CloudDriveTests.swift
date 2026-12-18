import XCTest
@testable import FileExplorer

final class CloudDriveTests: XCTestCase {
    func testCloudPathParsingAndOperations() {
        let root = "cloud://gdrive-12345678"
        XCTAssertTrue(PathUtils.isCloud(root))
        XCTAssertTrue(PathUtils.isCloudRoot(root))
        XCTAssertEqual(PathUtils.cloudLocation(for: root), CloudLocation(mountID: "gdrive-12345678", relativePath: ""))

        let sub = PathUtils.join(root, "Documents")
        XCTAssertEqual(sub, "cloud://gdrive-12345678/Documents")
        XCTAssertFalse(PathUtils.isCloudRoot(sub))
        XCTAssertEqual(PathUtils.parent(sub), root)
        XCTAssertEqual(PathUtils.parent(root), root)
        XCTAssertEqual(PathUtils.basename(sub), "Documents")

        let file = PathUtils.join(sub, "Report.pdf")
        XCTAssertEqual(file, "cloud://gdrive-12345678/Documents/Report.pdf")
        XCTAssertEqual(PathUtils.parent(file), sub)
        XCTAssertEqual(PathUtils.basename(file), "Report.pdf")

        XCTAssertEqual(PathUtils.resolveTyped("Reports", homeDir: "/Users/test", currentPath: sub), "cloud://gdrive-12345678/Documents/Reports")
        XCTAssertEqual(PathUtils.resolveTyped("cloud://onedrive-abcd/", homeDir: "/Users/test", currentPath: "/"), "cloud://onedrive-abcd")
    }

    func testCloudSegmentsAndDisplayName() {
        let mount = CloudMount(
            id: "onedrive-9988",
            provider: .onedrive,
            displayName: "Work OneDrive",
            accountEmail: "user@example.com",
            clientID: "client-id",
            isMounted: true,
            addedAt: Date(),
            lastSyncedAt: nil
        )
        let path = "cloud://onedrive-9988/Projects/2026"
        XCTAssertEqual(PathUtils.displayName(mount.rootPath, homeDir: "/Users/test", cloudMounts: [mount]), "Work OneDrive")
        XCTAssertEqual(PathUtils.displayName(path, homeDir: "/Users/test", cloudMounts: [mount]), "2026")

        let segs = PathUtils.segments(path, homeDir: "/Users/test", cloudMounts: [mount])
        XCTAssertEqual(segs.map(\.name), ["Work OneDrive", "Projects", "2026"])
        XCTAssertEqual(segs.map(\.path), ["cloud://onedrive-9988", "cloud://onedrive-9988/Projects", "cloud://onedrive-9988/Projects/2026"])
    }

    func testMountableProviders() {
        XCTAssertEqual(CloudProvider.mountableProviders, [.googledrive, .onedrive])
        XCTAssertTrue(CloudProvider.googledrive.supportsWebLink)
        XCTAssertTrue(CloudProvider.onedrive.supportsWebLink)
    }

    func testCloudMountServiceClientDefaultsAndEmptyMounts() async {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fe-cloud-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let service = CloudMountService(directory: tmp)
        let initial = await service.allMounts()
        XCTAssertTrue(initial.isEmpty)

        await service.saveClientDefaults(.init(googleClientID: "g-id", googleClientSecret: "g-sec", oneDriveClientID: "od-id"))
        let loaded = await service.clientDefaults()
        XCTAssertEqual(loaded.googleClientID, "g-id")
        XCTAssertEqual(loaded.oneDriveClientID, "od-id")
    }
}
