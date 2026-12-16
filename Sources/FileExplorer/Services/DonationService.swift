import CryptoKit
import Foundation
import IOKit

/// P-256 ECDSA signed entitlement payload returned by the donation backend.
struct DonationEntitlement: Codable, Equatable, Sendable {
    let valid: Bool
    let keyId: String
    let tier: String
    let deviceId: String
    let issuedAt: Int
    let recheckAt: Int
    let nonce: String
}

/// Locally stored signed license receipt; verified against the pinned root public key on every read.
struct StoredDonationLicense: Codable, Equatable, Sendable {
    let key: String
    let entitlement: DonationEntitlement
    let entitlementSignature: String
}

/// Result of a backend activation / validation call.
struct DonationActivationResult: Equatable, Sendable {
    let valid: Bool
    let message: String
    let license: StoredDonationLicense?
}

/// Active QRIS invoice created by the backend via QRIS.id Open API (or local sandbox).
struct QrisDonationSession: Decodable, Equatable, Sendable {
    let mode: String
    let sessionId: String
    let cliTrxNumber: String
    let qrisInvoiceId: String
    let qrisNmid: String
    let qrisRequestDate: String
    let qrisContent: String
    let amountIdr: Int
    let expiresAt: Int
    let emailMasked: String

    var isDemo: Bool { mode == "qris-demo" }
}

/// Result of checking QRIS payment status on the backend.
struct QrisStatusResult: Decodable, Equatable, Sendable {
    let status: String
    let paid: Bool
    let key: String?
    let keyPreview: String?
    let tier: String?
    let emailMasked: String?
    let paymentMethod: String?
    let customerName: String?
    let paidAt: String?
    let expiresAt: Int?
    let throttled: Bool?
    let message: String?
}

/// Supporter key returned when recalling via Email + PIN.
struct RecalledDonationKey: Decodable, Equatable, Identifiable, Sendable {
    let key: String
    let keyPreview: String
    let tier: String
    let amountIdr: Int
    let currency: String
    let createdAt: Int
    let devicesCount: Int
    let maxDevices: Int

    var id: String { key }
}

/// Performs authenticated ephemeral ECDH (P-256) + HKDF-SHA256 + AES-256-GCM key exchange
/// against `file-explorer-donate` and verifies ECDSA P-256 signatures using the pinned root key.
enum DonationCrypto {
    /// Pinned uncompressed X9.63 P-256 public key matching `file-explorer-donate`.
    static let defaultPinnedPublicKeyBase64 =
        "BP+6TdiL2WJnWh45hTs8ARGjRQeN3GHYMtvwdUVRaKVYnWwE/qgzCG/PHUn5haJEuXfo7sSJ60ATeNuRH8ghv9U="

    private static let hkdfInfo = Data("file-explorer-donate-v1".utf8)

    static func parsePublicKey(base64: String = defaultPinnedPublicKeyBase64) throws -> P256.Signing.PublicKey {
        guard let raw = Data(base64Encoded: base64) else {
            throw DonationError("Invalid pinned server public key.")
        }
        return try P256.Signing.PublicKey(x963Representation: raw)
    }

    static func base64UrlEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64UrlDecode(_ string: String) -> Data? {
        var s = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem != 0 { s += String(repeating: "=", count: 4 - rem) }
        return Data(base64Encoded: s)
    }

    static func handshakeTranscript(
        challengeId: String,
        clientEphemeralPubKey: String,
        serverEphemeralPubKey: String,
        clientNonce: String,
        serverNonce: String,
        expiresAt: Int
    ) -> Data {
        let joined = [
            "fe-donate-kex-v1",
            challengeId,
            clientEphemeralPubKey,
            serverEphemeralPubKey,
            clientNonce,
            serverNonce,
            String(expiresAt),
        ].joined(separator: "|")
        return Data(joined.utf8)
    }

    static func entitlementTranscript(_ e: DonationEntitlement) -> Data {
        let joined = [
            "fe-donate-entitlement-v1",
            e.valid ? "1" : "0",
            e.keyId,
            e.tier,
            e.deviceId,
            String(e.issuedAt),
            String(e.recheckAt),
            e.nonce,
        ].joined(separator: "|")
        return Data(joined.utf8)
    }

    static func verifyRawSignature(
        publicKey: P256.Signing.PublicKey,
        message: Data,
        signatureBase64Url: String
    ) -> Bool {
        guard let sigData = base64UrlDecode(signatureBase64Url),
              let sig = try? P256.Signing.ECDSASignature(rawRepresentation: sigData) else {
            return false
        }
        return publicKey.isValidSignature(sig, for: message)
    }

    static func verifyStoredLicense(
        _ stored: StoredDonationLicense?,
        deviceId: String,
        pinnedPublicKeyBase64: String = defaultPinnedPublicKeyBase64
    ) -> Bool {
        guard let stored, stored.entitlement.valid, stored.entitlement.deviceId == deviceId else {
            return false
        }
        guard let pubKey = try? parsePublicKey(base64: pinnedPublicKeyBase64) else {
            return false
        }
        return verifyRawSignature(
            publicKey: pubKey,
            message: entitlementTranscript(stored.entitlement),
            signatureBase64Url: stored.entitlementSignature
        )
    }

    static func deriveSessionKey(
        clientPrivateKey: P256.KeyAgreement.PrivateKey,
        serverPublicKeyBase64Url: String,
        clientNonce: Data,
        serverNonce: Data
    ) throws -> SymmetricKey {
        guard let serverPubData = base64UrlDecode(serverPublicKeyBase64Url) else {
            throw DonationError("Malformed server ephemeral key.")
        }
        let serverPubKey = try P256.KeyAgreement.PublicKey(x963Representation: serverPubData)
        let sharedSecret = try clientPrivateKey.sharedSecretFromKeyAgreement(with: serverPubKey)
        var salt = Data()
        salt.append(clientNonce)
        salt.append(serverNonce)
        return sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: hkdfInfo,
            outputByteCount: 32
        )
    }

    static func encrypt<T: Encodable>(
        _ value: T,
        sessionKey: SymmetricKey,
        aad: String
    ) throws -> EncryptedBoxPayload {
        let plaintext = try JSONEncoder().encode(value)
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plaintext, using: sessionKey, nonce: nonce, authenticating: Data(aad.utf8))
        return EncryptedBoxPayload(
            iv: base64UrlEncode(Data(sealed.nonce)),
            ciphertext: base64UrlEncode(sealed.ciphertext),
            tag: base64UrlEncode(sealed.tag)
        )
    }

    static func decrypt<T: Decodable>(
        _ box: EncryptedBoxPayload,
        as type: T.Type,
        sessionKey: SymmetricKey,
        aad: String
    ) throws -> T {
        guard let iv = base64UrlDecode(box.iv),
              let ct = base64UrlDecode(box.ciphertext),
              let tag = base64UrlDecode(box.tag) else {
            throw DonationError("Malformed encrypted server response.")
        }
        let nonce = try AES.GCM.Nonce(data: iv)
        let sealed = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
        let plain = try AES.GCM.open(sealed, using: sessionKey, authenticating: Data(aad.utf8))
        return try JSONDecoder().decode(T.self, from: plain)
    }

    static func randomBytes(_ count: Int) -> Data {
        var data = Data(count: count)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        return data
    }
}

struct EncryptedBoxPayload: Codable, Sendable {
    let iv: String
    let ciphertext: String
    let tag: String
}

struct DonationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Client for the `file-explorer-donate` secured key-exchange & license backend.
final class DonationService: Sendable {
    static let shared = DonationService()

    static var defaultEndpoint: String {
        if let env = ProcessInfo.processInfo.environment["FE_DONATE_URL"], !env.trimmingCharacters(in: .whitespaces).isEmpty {
            return env.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/$", with: "", options: .regularExpression)
        }
        return "https://mac-file-explorer.kaga.my.id"
    }

    let endpoint: String
    let pinnedPublicKeyBase64: String
    private let session: URLSession

    init(
        endpoint: String = DonationService.defaultEndpoint,
        pinnedPublicKeyBase64: String = DonationCrypto.defaultPinnedPublicKeyBase64,
        session: URLSession = .shared
    ) {
        self.endpoint = endpoint.replacingOccurrences(of: "/$", with: "", options: .regularExpression)
        self.pinnedPublicKeyBase64 = pinnedPublicKeyBase64
        self.session = session
    }

    var donatePageURL: URL? {
        URL(string: endpoint + "/donate")
    }

    /// Stable, privacy-preserving device ID derived from the Mac's hardware UUID (SHA-256).
    static func resolveDeviceId(fallbackId: String) -> String {
        let raw = hardwarePlatformUUID() ?? fallbackId
        let digest = SHA256.hash(data: Data(("fe-donate-dev:" + raw).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func hardwarePlatformUUID() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return IORegistryEntryCreateCFProperty(entry, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }

    /// Validates and activates a donation key with the backend over an authenticated ECDH+AES-GCM session.
    func activate(key: String, deviceId: String, appVersion: String) async throws -> DonationActivationResult {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalizedKey.isEmpty else {
            throw DonationError("Enter your donation key.")
        }

        let resp: ActivateDecryptedResponse = try await postEncrypted(path: "/api/v1/license/activate", deviceId: deviceId) {
            ActivateRequestPayload(challengeId: $0, key: normalizedKey, deviceId: deviceId, appVersion: appVersion)
        }

        guard resp.valid, let sig = resp.entitlementSignature else {
            return DonationActivationResult(valid: false, message: resp.message ?? "Key validation failed.", license: nil)
        }

        let stored = StoredDonationLicense(key: normalizedKey, entitlement: resp.entitlement, entitlementSignature: sig)
        guard DonationCrypto.verifyStoredLicense(stored, deviceId: deviceId, pinnedPublicKeyBase64: pinnedPublicKeyBase64) else {
            throw DonationError("Server entitlement signature verification failed.")
        }

        return DonationActivationResult(
            valid: true,
            message: resp.message ?? "Thank you for supporting File Explorer!",
            license: stored
        )
    }

    /// Deactivates a key on this Mac over an authenticated ECDH+AES-GCM session.
    func deactivate(key: String, deviceId: String) async throws -> String {
        let resp: DeactivateDecryptedResponse = try await postEncrypted(path: "/api/v1/license/deactivate", deviceId: deviceId) {
            DeactivateRequestPayload(challengeId: $0, key: key, deviceId: deviceId)
        }
        return resp.message ?? "Key deactivated on this Mac."
    }

    /// Creates a QRIS dynamic invoice in the backend (which communicates with QRIS.id).
    func createQrisDonation(amountIdr: Int, email: String, pin: String) async throws -> QrisDonationSession {
        let req = QrisCheckoutRequest(
            amountIdr: amountIdr,
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            pin: pin.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        return try await postJSON(path: "/api/v1/donations/qris/checkout", body: req)
    }

    /// Checks whether a QRIS invoice has been paid; when paid, returns the issued key directly.
    func checkQrisStatus(sessionId: String) async throws -> QrisStatusResult {
        try await postJSON(path: "/api/v1/donations/qris/status", body: QrisStatusRequest(sessionId: sessionId))
    }

    /// Completes a sandbox QRIS payment in demo mode and returns the issued key directly.
    func completeDemoQris(sessionId: String) async throws -> QrisStatusResult {
        try await postJSON(path: "/api/v1/donations/qris/demo-complete", body: QrisStatusRequest(sessionId: sessionId))
    }

    /// Recalls supporter keys matching Email + PIN over an authenticated ECDH+AES-GCM channel.
    func recallKeys(email: String, pin: String, deviceId: String) async throws -> [RecalledDonationKey] {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        let resp: RecallDecryptedResponse = try await postEncrypted(path: "/api/v1/donations/recall-secure", deviceId: deviceId) {
            RecallRequestPayload(challengeId: $0, deviceId: deviceId, email: cleanEmail, pin: cleanPin)
        }
        guard resp.valid else {
            throw DonationError(resp.message ?? "No matching supporter key found for that email and PIN.")
        }
        return resp.keys
    }

    private func postEncrypted<ReqPayload: Encodable, RespPayload: Decodable>(
        path: String,
        deviceId: String,
        buildPayload: (String) -> ReqPayload
    ) async throws -> RespPayload {
        let kex = try await establishSession(deviceId: deviceId)
        let reqPayload = buildPayload(kex.challengeId)
        let encryptedReq = try DonationCrypto.encrypt(reqPayload, sessionKey: kex.sessionKey, aad: kex.challengeId)
        let envelope = EncryptedEnvelopeRequest(
            challengeId: kex.challengeId,
            iv: encryptedReq.iv,
            ciphertext: encryptedReq.ciphertext,
            tag: encryptedReq.tag
        )
        let encryptedResp: EncryptedBoxPayload = try await postJSON(path: path, body: envelope)
        return try DonationCrypto.decrypt(
            encryptedResp,
            as: RespPayload.self,
            sessionKey: kex.sessionKey,
            aad: "\(kex.challengeId):resp"
        )
    }

    private func establishSession(deviceId: String) async throws -> (challengeId: String, sessionKey: SymmetricKey) {
        let clientPriv = P256.KeyAgreement.PrivateKey()
        let clientPub = DonationCrypto.base64UrlEncode(clientPriv.publicKey.x963Representation)
        let clientNonceData = DonationCrypto.randomBytes(16)
        let clientNonce = DonationCrypto.base64UrlEncode(clientNonceData)

        let initReq = ExchangeInitRequest(clientEphemeralPubKey: clientPub, deviceId: deviceId, clientNonce: clientNonce)
        let initResp: ExchangeInitResponse = try await postJSON(path: "/api/v1/exchange/init", body: initReq)

        let pinnedKey = try DonationCrypto.parsePublicKey(base64: pinnedPublicKeyBase64)
        let transcript = DonationCrypto.handshakeTranscript(
            challengeId: initResp.challengeId,
            clientEphemeralPubKey: clientPub,
            serverEphemeralPubKey: initResp.serverEphemeralPubKey,
            clientNonce: clientNonce,
            serverNonce: initResp.serverNonce,
            expiresAt: initResp.expiresAt
        )
        guard DonationCrypto.verifyRawSignature(
            publicKey: pinnedKey,
            message: transcript,
            signatureBase64Url: initResp.handshakeSignature
        ) else {
            throw DonationError("Secured key exchange signature failed. Check your connection or backend.")
        }

        guard let serverNonceData = DonationCrypto.base64UrlDecode(initResp.serverNonce) else {
            throw DonationError("Invalid server nonce.")
        }
        let sessionKey = try DonationCrypto.deriveSessionKey(
            clientPrivateKey: clientPriv,
            serverPublicKeyBase64Url: initResp.serverEphemeralPubKey,
            clientNonce: clientNonceData,
            serverNonce: serverNonceData
        )
        return (initResp.challengeId, sessionKey)
    }

    private func postJSON<Req: Encodable, Resp: Decodable>(path: String, body: Req) async throws -> Resp {
        guard let url = URL(string: endpoint + path) else {
            throw DonationError("Invalid backend endpoint URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw DonationError("Could not reach donation validation server (\(endpoint)).")
        }
        guard let http = response as? HTTPURLResponse else {
            throw DonationError("Unexpected server response.")
        }
        if !(200...299).contains(http.statusCode) {
            if let errObj = try? JSONDecoder().decode(ServerErrorBody.self, from: data) {
                throw DonationError(errObj.error)
            }
            throw DonationError("Server returned status \(http.statusCode).")
        }
        return try JSONDecoder().decode(Resp.self, from: data)
    }
}

private struct ExchangeInitRequest: Encodable {
    let clientEphemeralPubKey: String
    let deviceId: String
    let clientNonce: String
}

private struct ExchangeInitResponse: Decodable {
    let challengeId: String
    let serverEphemeralPubKey: String
    let serverNonce: String
    let expiresAt: Int
    let handshakeSignature: String
}

private struct ActivateRequestPayload: Encodable {
    let challengeId: String
    let key: String
    let deviceId: String
    let appVersion: String
}

private struct DeactivateRequestPayload: Encodable {
    let challengeId: String
    let key: String
    let deviceId: String
}

private struct EncryptedEnvelopeRequest: Encodable {
    let challengeId: String
    let iv: String
    let ciphertext: String
    let tag: String
}

private struct ActivateDecryptedResponse: Decodable {
    let valid: Bool
    let message: String?
    let entitlement: DonationEntitlement
    let entitlementSignature: String?
}

private struct DeactivateDecryptedResponse: Decodable {
    let deactivated: Bool
    let remainingDevices: Int?
    let message: String?
}

private struct QrisCheckoutRequest: Encodable {
    let amountIdr: Int
    let email: String
    let pin: String
}

private struct QrisStatusRequest: Encodable {
    let sessionId: String
}

private struct RecallRequestPayload: Encodable {
    let challengeId: String
    let deviceId: String
    let email: String
    let pin: String
}

private struct RecallDecryptedResponse: Decodable {
    let valid: Bool
    let keys: [RecalledDonationKey]
    let message: String?
}

private struct ServerErrorBody: Decodable {
    let error: String
}
