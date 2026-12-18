import AppKit
import CryptoKit
import Foundation
import Network
import Security

/// OAuth2 tokens persisted exclusively in the macOS Keychain.
struct CloudToken: Codable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var tokenType: String
    var clientID: String
    var clientSecret: String?

    var isExpiringSoon: Bool {
        expiresAt.timeIntervalSinceNow < 90
    }
}

enum CloudAuthError: LocalizedError {
    case invalidClientID
    case cancelled
    case timeout
    case stateMismatch
    case authorizationDenied(String)
    case tokenExchangeFailed(String)
    case missingRefreshToken
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidClientID:
            return "Please enter a valid OAuth Client ID."
        case .cancelled:
            return "Cloud sign-in was cancelled."
        case .timeout:
            return "Cloud sign-in timed out before completing."
        case .stateMismatch:
            return "OAuth state mismatch. Please try signing in again."
        case .authorizationDenied(let reason):
            return "Authorization denied: \(reason)"
        case .tokenExchangeFailed(let detail):
            return "Could not complete sign-in: \(detail)"
        case .missingRefreshToken:
            return "Session expired and no refresh token is available. Please reconnect the drive."
        case .network(let detail):
            return "Network error: \(detail)"
        }
    }
}

/// Keychain storage for per-mount OAuth2 tokens.
enum CloudKeychain {
    private static let service = "com.fileexplorer.cloud-drive"

    static func save(_ token: CloudToken, for mountID: String) throws {
        let data = try JSONEncoder().encode(token)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: mountID
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw CloudAuthError.tokenExchangeFailed("Keychain save failed (status \(status))")
        }
    }

    static func load(for mountID: String) -> CloudToken? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: mountID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(CloudToken.self, from: data)
    }

    static func delete(for mountID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: mountID
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// OAuth 2.0 Authorization Code + PKCE flow with a local loopback HTTP callback server.
enum CloudOAuth {
    struct Profile: Sendable {
        let email: String
        let displayName: String
    }

    private struct ProviderConfig {
        let authEndpoint: String
        let tokenEndpoint: String
        let scopes: String
        let extraAuthParams: [String: String]
    }

    private static func config(for provider: CloudProvider) -> ProviderConfig? {
        switch provider {
        case .googledrive:
            return ProviderConfig(
                authEndpoint: "https://accounts.google.com/o/oauth2/v2/auth",
                tokenEndpoint: "https://oauth2.googleapis.com/token",
                scopes: "https://www.googleapis.com/auth/drive https://www.googleapis.com/auth/userinfo.email https://www.googleapis.com/auth/userinfo.profile",
                extraAuthParams: ["access_type": "offline", "prompt": "consent"]
            )
        case .onedrive:
            return ProviderConfig(
                authEndpoint: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
                tokenEndpoint: "https://login.microsoftonline.com/common/oauth2/v2.0/token",
                scopes: "Files.ReadWrite.All User.Read offline_access",
                extraAuthParams: ["prompt": "select_account"]
            )
        default:
            return nil
        }
    }

    static func authenticate(
        provider: CloudProvider,
        clientID: String,
        clientSecret: String?
    ) async throws -> (token: CloudToken, profile: Profile) {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, let cfg = config(for: provider) else {
            throw CloudAuthError.invalidClientID
        }
        let trimmedSecret = clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = (trimmedSecret?.isEmpty == false) ? trimmedSecret : nil

        let verifier = randomBase64URL(byteCount: 32)
        let challenge = sha256Base64URL(verifier)
        let expectedState = randomBase64URL(byteCount: 16)

        let server = try LoopbackCallbackServer()
        let port = try await server.start()
        defer { server.stop() }

        let redirectURI = "http://127.0.0.1:\(port)/callback"
        var components = URLComponents(string: cfg.authEndpoint)!
        var queryItems = [
            URLQueryItem(name: "client_id", value: trimmedID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: cfg.scopes),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: expectedState)
        ]
        for (k, v) in cfg.extraAuthParams {
            queryItems.append(URLQueryItem(name: k, value: v))
        }
        components.queryItems = queryItems
        guard let authURL = components.url else {
            throw CloudAuthError.invalidClientID
        }

        _ = await MainActor.run {
            NSWorkspace.shared.open(authURL)
        }

        let callbackParams = try await server.waitForCallback(timeoutSeconds: 180)
        if let err = callbackParams["error"] {
            let desc = callbackParams["error_description"] ?? err
            throw CloudAuthError.authorizationDenied(desc)
        }
        guard callbackParams["state"] == expectedState else {
            throw CloudAuthError.stateMismatch
        }
        guard let code = callbackParams["code"], !code.isEmpty else {
            throw CloudAuthError.authorizationDenied("Missing authorization code.")
        }

        let token = try await exchangeCode(
            cfg.tokenEndpoint,
            code: code,
            redirectURI: redirectURI,
            clientID: trimmedID,
            clientSecret: secret,
            codeVerifier: verifier
        )
        let profile = await fetchProfile(provider: provider, accessToken: token.accessToken)
        return (token, profile)
    }

    static func refreshIfNeeded(provider: CloudProvider, mountID: String) async throws -> CloudToken {
        guard let existing = CloudKeychain.load(for: mountID) else {
            throw CloudAuthError.missingRefreshToken
        }
        if !existing.isExpiringSoon {
            return existing
        }
        guard let refreshToken = existing.refreshToken, !refreshToken.isEmpty,
              let cfg = config(for: provider) else {
            throw CloudAuthError.missingRefreshToken
        }
        var params: [String: String] = [
            "client_id": existing.clientID,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken
        ]
        if let secret = existing.clientSecret, !secret.isEmpty {
            params["client_secret"] = secret
        }
        let refreshed = try await postTokenRequest(
            endpoint: cfg.tokenEndpoint,
            params: params,
            clientID: existing.clientID,
            clientSecret: existing.clientSecret,
            fallbackRefreshToken: refreshToken
        )
        try CloudKeychain.save(refreshed, for: mountID)
        return refreshed
    }

    // MARK: - Token Exchange

    private static func exchangeCode(
        _ endpoint: String,
        code: String,
        redirectURI: String,
        clientID: String,
        clientSecret: String?,
        codeVerifier: String
    ) async throws -> CloudToken {
        var params: [String: String] = [
            "client_id": clientID,
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "code_verifier": codeVerifier
        ]
        if let clientSecret {
            params["client_secret"] = clientSecret
        }
        return try await postTokenRequest(
            endpoint: endpoint,
            params: params,
            clientID: clientID,
            clientSecret: clientSecret,
            fallbackRefreshToken: nil
        )
    }

    private static func postTokenRequest(
        endpoint: String,
        params: [String: String],
        clientID: String,
        clientSecret: String?,
        fallbackRefreshToken: String?
    ) async throws -> CloudToken {
        guard let url = URL(string: endpoint) else {
            throw CloudAuthError.tokenExchangeFailed("Invalid token endpoint")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formEncode(params).data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudAuthError.tokenExchangeFailed("HTTP \(status)")
        }
        if let error = json["error"] as? String {
            let desc = (json["error_description"] as? String) ?? error
            throw CloudAuthError.tokenExchangeFailed(desc)
        }
        guard (200..<300).contains(status), let access = json["access_token"] as? String else {
            throw CloudAuthError.tokenExchangeFailed("HTTP \(status)")
        }
        let expiresIn = (json["expires_in"] as? Double) ?? Double(json["expires_in"] as? Int ?? 3600)
        let refresh = (json["refresh_token"] as? String) ?? fallbackRefreshToken
        let type = (json["token_type"] as? String) ?? "Bearer"
        return CloudToken(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: Date().addingTimeInterval(max(60, expiresIn)),
            tokenType: type,
            clientID: clientID,
            clientSecret: clientSecret
        )
    }

    private static func fetchProfile(provider: CloudProvider, accessToken: String) async -> Profile {
        let fallback = Profile(email: "", displayName: provider.displayName)
        let urlString: String = provider == .googledrive
            ? "https://www.googleapis.com/oauth2/v2/userinfo"
            : "https://graph.microsoft.com/v1.0/me?$select=displayName,mail,userPrincipalName"
        guard let url = URL(string: urlString) else { return fallback }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return fallback
        }
        if provider == .googledrive {
            let email = (json["email"] as? String) ?? ""
            let name = (json["name"] as? String) ?? ""
            let label = !email.isEmpty ? "Google Drive (\(email))" : (!name.isEmpty ? "Google Drive (\(name))" : "Google Drive")
            return Profile(email: email, displayName: label)
        } else {
            let email = (json["mail"] as? String) ?? (json["userPrincipalName"] as? String) ?? ""
            let name = (json["displayName"] as? String) ?? ""
            let suffix = !email.isEmpty ? email : name
            let label = !suffix.isEmpty ? "OneDrive (\(suffix))" : "OneDrive"
            return Profile(email: email, displayName: label)
        }
    }

    // MARK: - Helpers

    private static func formEncode(_ params: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URL(Data(bytes))
    }

    private static func sha256Base64URL(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return base64URL(Data(digest))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Local Loopback HTTP Callback Server

private final class LoopbackCallbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.fileexplorer.oauth-loopback")
    private var startContinuation: CheckedContinuation<UInt16, Error>?
    private var callbackContinuation: CheckedContinuation<[String: String], Error>?
    private var finished = false

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: params)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { cont in
            self.startContinuation = cont
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let port = self.listener.port?.rawValue {
                        self.startContinuation?.resume(returning: port)
                        self.startContinuation = nil
                    }
                case .failed(let error):
                    self.startContinuation?.resume(throwing: CloudAuthError.network(error.localizedDescription))
                    self.startContinuation = nil
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
        }
    }

    func waitForCallback(timeoutSeconds: UInt64) async throws -> [String: String] {
        try await withThrowingTaskGroup(of: [String: String].self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { cont in
                    self.queue.async {
                        if self.finished {
                            cont.resume(throwing: CloudAuthError.cancelled)
                        } else {
                            self.callbackContinuation = cont
                        }
                    }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                throw CloudAuthError.timeout
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    func stop() {
        queue.async {
            self.finished = true
            self.listener.cancel()
            if let cont = self.callbackContinuation {
                self.callbackContinuation = nil
                cont.resume(throwing: CloudAuthError.cancelled)
            }
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let requestText = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let firstLine = requestText.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let target = parts.count >= 2 ? String(parts[1]) : "/"

            guard target.hasPrefix("/callback") else {
                self.sendHTTP(connection, status: "404 Not Found", body: "Not found")
                return
            }

            var params: [String: String] = [:]
            if let comps = URLComponents(string: "http://127.0.0.1" + target) {
                for item in comps.queryItems ?? [] {
                    params[item.name] = item.value ?? ""
                }
            }

            let html = """
            <!doctype html>
            <html><head><meta charset="utf-8"><title>File Explorer</title>
            <style>body{font-family:-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;background:#f5f5f7;color:#1d1d1f;}
            .card{background:#fff;padding:28px 36px;border-radius:12px;box-shadow:0 4px 20px rgba(0,0,0,.08);text-align:center;}
            h2{margin:0 0 8px;}p{margin:0;color:#6e6e73;font-size:14px;}</style></head>
            <body><div class="card"><h2>Connected to File Explorer</h2><p>You can close this tab and return to File Explorer.</p></div></body></html>
            """
            self.sendHTTP(connection, status: "200 OK", body: html)

            self.finished = true
            if let cont = self.callbackContinuation {
                self.callbackContinuation = nil
                cont.resume(returning: params)
            }
        }
    }

    private func sendHTTP(_ connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(bodyData)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
