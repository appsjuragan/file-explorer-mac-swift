import CryptoKit
import XCTest
@testable import FileExplorer

final class DonateTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileExplorerDonateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testPinnedPublicKeyParsesAndTamperedLicenseFailsVerification() throws {
        let priv = P256.Signing.PrivateKey()
        let pubBase64 = priv.publicKey.x963Representation.base64EncodedString()
        let entitlement = DonationEntitlement(
            valid: true,
            keyId: "FE-DONATE-••••-••••-••••-1234",
            tier: "supporter",
            deviceId: "device-abc",
            issuedAt: 1_700_000_000,
            recheckAt: 1_700_600_000,
            nonce: "nonce123"
        )
        let sig = try priv.signature(for: DonationCrypto.entitlementTranscript(entitlement))
        let stored = StoredDonationLicense(
            key: "FE-DONATE-1111-2222-3333-1234",
            entitlement: entitlement,
            entitlementSignature: DonationCrypto.base64UrlEncode(sig.rawRepresentation)
        )

        XCTAssertTrue(DonationCrypto.verifyStoredLicense(stored, deviceId: "device-abc", pinnedPublicKeyBase64: pubBase64))
        XCTAssertFalse(DonationCrypto.verifyStoredLicense(stored, deviceId: "other-device", pinnedPublicKeyBase64: pubBase64))

        let forged = StoredDonationLicense(
            key: stored.key,
            entitlement: DonationEntitlement(
                valid: true, keyId: "FORGED", tier: "patron",
                deviceId: "device-abc", issuedAt: 1_700_000_000, recheckAt: 1_700_600_000, nonce: "nonce123"
            ),
            entitlementSignature: stored.entitlementSignature
        )
        XCTAssertFalse(DonationCrypto.verifyStoredLicense(forged, deviceId: "device-abc", pinnedPublicKeyBase64: pubBase64))
    }

    @MainActor
    func testContextMenuShowsReminderBeforeActivationAndHidesWhenSupported() throws {
        let prefsStore = ResilientPreferencesStore(directory: tempDir, baseName: "prefs")
        let prefs = AppPreferences(store: prefsStore)
        let folderViews = FolderViewStore(directory: tempDir, baseName: "folder-views")

        let priv = P256.Signing.PrivateKey()
        let pubBase64 = priv.publicKey.x963Representation.base64EncodedString()
        let service = DonationService(endpoint: "http://127.0.0.1:33343", pinnedPublicKeyBase64: pubBase64)
        let model = ExplorerModel(prefs: prefs, folderViews: folderViews, donationService: service)

        XCTAssertFalse(model.isDonationSupporter)

        let reminderMenu = ContextMenuBuilder(model: model, shouldShowDonateReminder: { true }).sidebarMenu(for: tempDir.path)
        XCTAssertTrue(reminderMenu.items.map(\.title).contains("Support File Explorer — Remove Reminders…"))

        let suppressedByRoll = ContextMenuBuilder(model: model, shouldShowDonateReminder: { false }).sidebarMenu(for: tempDir.path)
        XCTAssertFalse(suppressedByRoll.items.map(\.title).contains("Support File Explorer — Remove Reminders…"))

        // Sign valid entitlement matching model's deviceId
        let entitlement = DonationEntitlement(
            valid: true, keyId: "FE-DONATE-••••-••••-••••-ABCD", tier: "supporter",
            deviceId: model.donationDeviceId, issuedAt: 1_700_000_000, recheckAt: 1_900_000_000, nonce: "n1"
        )
        let sig = try priv.signature(for: DonationCrypto.entitlementTranscript(entitlement))
        prefs.value.donationLicense = StoredDonationLicense(
            key: "FE-DONATE-AAAA-BBBB-CCCC-ABCD",
            entitlement: entitlement,
            entitlementSignature: DonationCrypto.base64UrlEncode(sig.rawRepresentation)
        )

        XCTAssertTrue(model.isDonationSupporter)
        let cleanMenu = ContextMenuBuilder(model: model, shouldShowDonateReminder: { true }).sidebarMenu(for: tempDir.path)
        XCTAssertFalse(cleanMenu.items.map(\.title).contains("Support File Explorer — Remove Reminders…"))
    }

    func testQrisAndRecallCodableModelsDecode() throws {
        let sessionJSON = Data("""
        {
          "mode": "qris",
          "sessionId": "qris_123",
          "cliTrxNumber": "FEABC",
          "qrisInvoiceId": "413255111",
          "qrisNmid": "ID1020021181745",
          "qrisRequestDate": "2026-12-16 12:00:00",
          "qrisContent": "000201010212",
          "amountIdr": 25000,
          "expiresAt": 1797400000,
          "emailMasked": "us***@example.com"
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(QrisDonationSession.self, from: sessionJSON)
        XCTAssertEqual(decoded.qrisInvoiceId, "413255111")
        XCTAssertEqual(decoded.amountIdr, 25_000)
        XCTAssertFalse(decoded.isDemo)
    }
}
