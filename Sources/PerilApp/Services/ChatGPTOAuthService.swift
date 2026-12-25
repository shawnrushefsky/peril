import AppKit
import CryptoKit
import Foundation
import Network

/// Persisted OAuth 2.0 session for "Sign in with ChatGPT" plan-usage integration.
public struct ChatGPTOAuthSession: Codable, Sendable, Equatable {
    /// Dynamically issued client ID returned by OpenAI (`oaiapp_...`), reused on subsequent refreshes & re-auth.
    public var clientId: String
    /// Stable per-Mac host identifier (`urn:uuid:...`) sent as `ext_agent_host_id`.
    public var hostId: String
    public var accessToken: String
    public var refreshToken: String
    public var expiresAtEpoch: TimeInterval
    public var accountEmail: String?
    public var accountName: String?
    public var planType: String?
    /// Discovered OAuth token endpoint (persisted so refreshes always hit OpenAI's authoritative endpoint).
    public var tokenEndpoint: String?

    public init(
        clientId: String,
        hostId: String,
        accessToken: String,
        refreshToken: String,
        expiresAtEpoch: TimeInterval,
        accountEmail: String? = nil,
        accountName: String? = nil,
        planType: String? = nil,
        tokenEndpoint: String? = nil
    ) {
        self.clientId = clientId
        self.hostId = hostId
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAtEpoch = expiresAtEpoch
        self.accountEmail = accountEmail
        self.accountName = accountName
        self.planType = planType
        self.tokenEndpoint = tokenEndpoint
    }

    public var isSignedIn: Bool {
        !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func isAccessTokenExpired(now: TimeInterval = Date().timeIntervalSince1970, skewSeconds: TimeInterval = 300) -> Bool {
        if accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return now + skewSeconds >= expiresAtEpoch
    }

    public var displayIdentity: String {
        var base: String
        if let name = accountName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
           let email = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty,
           name.lowercased() != email.lowercased() {
            base = "\(name) (\(email))"
        } else if let email = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
            base = email
        } else if let name = accountName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            base = name
        } else {
            base = "ChatGPT Account"
        }

        if let plan = planType?.trimmingCharacters(in: .whitespacesAndNewlines), !plan.isEmpty {
            let formatted = plan.prefix(1).uppercased() + plan.dropFirst()
            return "\(base) · \(formatted)"
        }
        return base
    }
}

public enum ChatGPTOAuthError: LocalizedError, Sendable {
    case listenerFailed(String)
    case browserOpenFailed
    case cancelled
    case timedOut
    case stateMismatch
    case authorizationDenied(String)
    case missingAuthorizationCode
    case tokenExchangeFailed(Int, String)
    case notSignedIn
    case missingRefreshToken

    public var errorDescription: String? {
        switch self {
        case .listenerFailed(let msg):
            return "Could not start local OAuth callback listener: \(msg)"
        case .browserOpenFailed:
            return "Could not open your web browser for ChatGPT sign-in."
        case .cancelled:
            return "ChatGPT sign-in was cancelled."
        case .timedOut:
            return "ChatGPT sign-in timed out waiting for the browser callback. Please try again."
        case .stateMismatch:
            return "OAuth security state mismatch — please try signing in again."
        case .authorizationDenied(let detail):
            return "ChatGPT sign-in was not authorized: \(detail)"
        case .missingAuthorizationCode:
            return "ChatGPT callback did not include an authorization code."
        case .tokenExchangeFailed(let code, let detail):
            return code > 0
                ? "ChatGPT token exchange failed (HTTP \(code)): \(detail)"
                : "ChatGPT token exchange failed: \(detail)"
        case .notSignedIn:
            return "Not signed in to ChatGPT. Open Settings → AI Judge & STT → ChatGPT and click Sign in with ChatGPT."
        case .missingRefreshToken:
            return "Your ChatGPT session expired and has no refresh token. Please sign in with ChatGPT again."
        }
    }
}

/// Implements OpenAI's official "Sign in with ChatGPT" OAuth 2.0 + PKCE + Dynamic Client Registration flow
/// for locally hosted / open-source apps using ChatGPT plan quotas (`chatgpt.tokens.use.direct`).
public final class ChatGPTOAuthService: Sendable {
    public static let discoveryEndpoint = "https://auth.openai.com/.well-known/openid-configuration"
    public static let authorizeEndpoint = "https://auth.openai.com/api/accounts/authorize"
    public static let tokenEndpoint = "https://auth.openai.com/api/accounts/oauth/token"
    public static let apiResource = "https://api.openai.com/v1"
    public static let callbackPath = "/auth/callback"
    public static let dynamicClientId = "dynamic_agent_client"
    public static let defaultScopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.waitsForConnectivity = false
            self.session = URLSession(configuration: cfg)
        }
    }

    // MARK: - OIDC Discovery

    public struct OIDCEndpoints: Sendable, Equatable {
        public let authorizationEndpoint: String
        public let tokenEndpoint: String
    }

    /// Queries OpenAI's live `.well-known/openid-configuration` so Peril always hits OpenAI's authoritative endpoints.
    public func discoverEndpoints() async -> OIDCEndpoints {
        guard let url = URL(string: Self.discoveryEndpoint) else {
            return OIDCEndpoints(authorizationEndpoint: Self.authorizeEndpoint, tokenEndpoint: Self.tokenEndpoint)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        if let (data, resp) = try? await session.data(for: req),
           let http = resp as? HTTPURLResponse,
           (200..<300).contains(http.statusCode),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let authEP = (json["authorization_endpoint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let tokEP = (json["token_endpoint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return OIDCEndpoints(
                authorizationEndpoint: (authEP?.isEmpty == false ? authEP! : Self.authorizeEndpoint),
                tokenEndpoint: (tokEP?.isEmpty == false ? tokEP! : Self.tokenEndpoint)
            )
        }
        return OIDCEndpoints(authorizationEndpoint: Self.authorizeEndpoint, tokenEndpoint: Self.tokenEndpoint)
    }

    // MARK: - PKCE & URL Builders (Pure / Testable)

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func generateRandomURLSafeToken(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: max(16, byteCount))
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    public static func generateCodeVerifier() -> String {
        generateRandomURLSafeToken(byteCount: 32)
    }

    public static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    public static func buildAuthorizeURL(
        authorizationEndpoint: String = ChatGPTOAuthService.authorizeEndpoint,
        existingClientId: String?,
        hostId: String,
        sendHostId: Bool = false,
        redirectURI: String,
        codeChallenge: String,
        state: String,
        nonce: String,
        appName: String = "Peril"
    ) -> URL {
        let trimmedClient = existingClientId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isFirstRegistration = trimmedClient.isEmpty || trimmedClient == dynamicClientId
        let effectiveClientId = isFirstRegistration ? dynamicClientId : trimmedClient

        var pairs: [(String, String)] = [
            ("client_id", effectiveClientId),
            ("response_type", "code"),
            ("redirect_uri", redirectURI),
            ("scope", defaultScopes),
            ("resource", apiResource),
            ("state", state),
            ("nonce", nonce),
            ("code_challenge_method", "S256"),
            ("code_challenge", codeChallenge)
        ]
        // Per OpenAI's official @siwc/local SDK (`sendHostId` defaults to false):
        // only include `ext_agent_host_id` when explicitly opted in.
        if sendHostId && !hostId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pairs.append(("ext_agent_host_id", hostId))
        }
        if isFirstRegistration {
            pairs.append(("agent_name_hint", appName))
        }

        var components = URLComponents(string: authorizationEndpoint) ?? URLComponents(string: authorizeEndpoint)!
        components.percentEncodedQuery = formURLSearchParamsString(pairs)
        return components.url!
    }

    /// Encodes key/value pairs identically to WHATWG `URLSearchParams` (`application/x-www-form-urlencoded`):
    /// spaces become `+`, unreserved `[A-Za-z0-9-._*]` stay unescaped, everything else is uppercase `%XX`.
    public static func formURLSearchParamsString(_ params: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        func encode(_ s: String) -> String {
            s.split(separator: " ", omittingEmptySubsequences: false)
                .map { part in
                    String(part).addingPercentEncoding(withAllowedCharacters: allowed) ?? String(part)
                }
                .joined(separator: "+")
        }
        return params.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }

    /// Resolves the dynamically issued `oaiapp_...` client ID from callback query parameters (falling back to existing or dynamic).
    public static func extractIssuedClientId(
        from callbackParams: [String: String],
        existingClientId: String?
    ) -> String {
        let preferredKeys = ["client_id", "issued_client_id", "dynamic_client_id", "app_id"]
        for key in preferredKeys {
            if let v = callbackParams[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !v.isEmpty, v != dynamicClientId {
                return v
            }
        }
        // Fallback: scan any callback parameter value beginning with OpenAI's `oaiapp_` prefix
        for (_, rawVal) in callbackParams {
            let v = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.hasPrefix("oaiapp_") {
                return v
            }
        }
        if let existing = existingClientId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty, existing != dynamicClientId {
            return existing
        }
        return dynamicClientId
    }

    public static func formURLEncodedBody(_ params: [(String, String)]) -> Data {
        Data(formURLSearchParamsString(params).utf8)
    }

    /// Parses the HTTP request target line (e.g. `GET /auth/callback?code=abc&state=xyz HTTP/1.1`)
    /// using `application/x-www-form-urlencoded` query decoding (`+` -> space, `%XX` decoded) matching `URLSearchParams`.
    public static func parseCallbackHTTPRequest(_ rawHTTP: String) -> (path: String, params: [String: String])? {
        guard let firstLine = rawHTTP.components(separatedBy: "\r\n").first ?? rawHTTP.components(separatedBy: "\n").first else {
            return nil
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let target = String(parts[1])
        let splitTarget = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(splitTarget[0])
        var dict: [String: String] = [:]
        if splitTarget.count == 2 {
            let rawQuery = String(splitTarget[1])
            for pair in rawQuery.split(separator: "&", omittingEmptySubsequences: true) {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let rawKey = String(kv[0]).replacingOccurrences(of: "+", with: " ")
                let key = rawKey.removingPercentEncoding ?? rawKey
                let rawVal = kv.count == 2 ? String(kv[1]).replacingOccurrences(of: "+", with: " ") : ""
                let val = rawVal.removingPercentEncoding ?? rawVal
                if !key.isEmpty {
                    dict[key] = val
                }
            }
        }
        return (path, dict)
    }

    /// Extracts user email, name, and ChatGPT plan tier from an OIDC `id_token` JWT payload (without signature verification, purely for UI display).
    public static func parseIDTokenClaims(_ idToken: String?) -> (email: String?, name: String?, planType: String?) {
        guard let token = idToken else { return (nil, nil, nil) }
        let segments = token.split(separator: ".")
        guard segments.count >= 2 else { return (nil, nil, nil) }

        var payloadB64 = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = payloadB64.count % 4
        if remainder > 0 {
            payloadB64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: payloadB64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil, nil)
        }

        let email = json["email"] as? String
        let name = (json["name"] as? String) ?? (json["given_name"] as? String)
        var planType: String?
        if let authObj = json["https://api.openai.com/auth"] as? [String: Any] {
            planType = authObj["chatgpt_plan_type"] as? String
        }
        if planType == nil {
            planType = json["chatgpt_plan_type"] as? String
        }
        return (email, name, planType)
    }

    // MARK: - Interactive Browser OAuth Flow

    /// Launches a local `127.0.0.1` loopback listener, discovers OpenAI's live OIDC endpoints,
    /// opens the ChatGPT sign-in page in the default browser, completes the PKCE token exchange BEFORE
    /// replying to the browser tab (so the browser never shows a false success!), and returns the session.
    public func signIn(
        existingClientId: String?,
        hostId: String,
        timeoutSeconds: TimeInterval = 180,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> ChatGPTOAuthSession {
        let endpoints = await discoverEndpoints()
        let verifier = Self.generateCodeVerifier()
        let challenge = Self.codeChallenge(for: verifier)
        let state = Self.generateRandomURLSafeToken(byteCount: 32)
        let nonce = Self.generateRandomURLSafeToken(byteCount: 32)

        let loopback = try LoopbackOAuthServer()
        let port = try await loopback.start()
        defer { loopback.stop() }

        let redirectURI = "http://127.0.0.1:\(port)\(Self.callbackPath)"
        let authorizeURL = Self.buildAuthorizeURL(
            authorizationEndpoint: endpoints.authorizationEndpoint,
            existingClientId: existingClientId,
            hostId: hostId,
            sendHostId: false,
            redirectURI: redirectURI,
            codeChallenge: challenge,
            state: state,
            nonce: nonce
        )

        let opened = await MainActor.run {
            NSWorkspace.shared.open(authorizeURL)
        }
        guard opened else {
            throw ChatGPTOAuthError.browserOpenFailed
        }
        onStatus?("Waiting for ChatGPT approval in your browser...")

        let callback = try await loopback.waitForCallback(expectedPath: Self.callbackPath, timeoutSeconds: timeoutSeconds)
        let callbackParams = callback.params

        if let err = callbackParams["error"], !err.isEmpty {
            let desc = callbackParams["error_description"] ?? err
            callback.respond(false, "Sign-In Not Completed", "ChatGPT sign-in was cancelled or declined (\(desc)). You can close this tab.")
            throw ChatGPTOAuthError.authorizationDenied(desc)
        }
        guard callbackParams["state"] == state else {
            callback.respond(false, "Sign-In Security Mismatch", "OAuth state did not match this login attempt. Return to PERIL! and click Sign in with ChatGPT again.")
            throw ChatGPTOAuthError.stateMismatch
        }
        guard let code = callbackParams["code"], !code.isEmpty else {
            callback.respond(false, "Missing Authorization Code", "OpenAI did not return an authorization code. Return to PERIL! and try again.")
            throw ChatGPTOAuthError.missingAuthorizationCode
        }

        let issuedClientId = Self.extractIssuedClientId(from: callbackParams, existingClientId: existingClientId)
        onStatus?("Received ChatGPT callback — exchanging authorization code for tokens...")

        do {
            let session = try await exchangeAuthorizationCode(
                code: code,
                clientId: issuedClientId,
                hostId: hostId,
                codeVerifier: verifier,
                redirectURI: redirectURI,
                tokenEndpoint: endpoints.tokenEndpoint
            )
            callback.respond(
                true,
                "Signed In to PERIL!",
                "Connected as \(session.displayIdentity). You can close this tab and return to the studio."
            )
            // Wait briefly so the browser finishes reading the HTTP 200 HTML response before closing the listener!
            try? await Task.sleep(for: .milliseconds(250))
            await MainActor.run {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            return session
        } catch {
            let keyList = callbackParams.keys.sorted().joined(separator: ", ")
            let scopeNote = callbackParams["scope"].map { ", scope=\($0)" } ?? ""
            let diag = "[endpoint=\(endpoints.tokenEndpoint), client_id=\(issuedClientId.prefix(16)), redirect_uri=\(redirectURI), code_len=\(code.count), keys=\(keyList)\(scopeNote)]"
            let fullMessage: String
            let finalError: Error
            if case ChatGPTOAuthError.tokenExchangeFailed(let status, let detail) = error {
                let isInvalidGrant = status == 400 && detail.lowercased().contains("invalid_grant")
                let friendlyHint = isInvalidGrant
                    ? "OpenAI rejected the token exchange (invalid_grant). Sign in with ChatGPT plan usage requires an eligible paid ChatGPT Plus or Pro plan — ChatGPT Free plans are not supported. Try Ollama/LM Studio (free & local), Baseten CLI, Gemini, or an API key instead."
                    : "\(detail) \(diag)"
                fullMessage = isInvalidGrant ? friendlyHint : "HTTP \(status): \(friendlyHint)"
                finalError = ChatGPTOAuthError.tokenExchangeFailed(status, friendlyHint)
            } else {
                let merged = "\(error.localizedDescription) \(diag)"
                fullMessage = merged
                finalError = ChatGPTOAuthError.tokenExchangeFailed(0, merged)
            }
            callback.respond(
                false,
                "Token Exchange Failed",
                "PERIL! received the browser redirect, but OpenAI rejected the token exchange: \(fullMessage)"
            )
            try? await Task.sleep(for: .milliseconds(250))
            await MainActor.run {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            throw finalError
        }
    }

    // MARK: - Token Exchange & Refresh

    public func exchangeAuthorizationCode(
        code: String,
        clientId: String,
        hostId: String,
        codeVerifier: String,
        redirectURI: String,
        tokenEndpoint: String = ChatGPTOAuthService.tokenEndpoint
    ) async throws -> ChatGPTOAuthSession {
        let primaryParams: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("client_id", clientId),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("redirect_uri", redirectURI),
            ("resource", Self.apiResource)
        ]

        let tokenPayload: TokenResponsePayload
        do {
            tokenPayload = try await postTokenRequest(
                body: Self.formURLEncodedBody(primaryParams),
                tokenEndpoint: tokenEndpoint
            )
        } catch ChatGPTOAuthError.tokenExchangeFailed(let status, let detail) where status == 400 && detail.lowercased().contains("invalid_request") {
            // Only retry without `resource` if OpenAI explicitly returned `invalid_request` (never on `invalid_grant`,
            // because authorization codes are single-use — and NEVER overwrite the primary endpoint's error!).
            let withoutResource = primaryParams.filter { $0.0 != "resource" }
            do {
                tokenPayload = try await postTokenRequest(
                    body: Self.formURLEncodedBody(withoutResource),
                    tokenEndpoint: tokenEndpoint
                )
            } catch {
                throw ChatGPTOAuthError.tokenExchangeFailed(status, detail)
            }
        }

        let finalClientId = (tokenPayload.clientId?.isEmpty == false ? tokenPayload.clientId! : clientId)
        let claims = Self.parseIDTokenClaims(tokenPayload.idToken)
        let expiresAt = Date().timeIntervalSince1970 + (tokenPayload.expiresIn ?? 3600)

        return ChatGPTOAuthSession(
            clientId: finalClientId,
            hostId: hostId,
            accessToken: tokenPayload.accessToken,
            refreshToken: tokenPayload.refreshToken ?? "",
            expiresAtEpoch: expiresAt,
            accountEmail: claims.email,
            accountName: claims.name,
            planType: claims.planType,
            tokenEndpoint: tokenEndpoint
        )
    }

    public func refreshSession(_ current: ChatGPTOAuthSession) async throws -> ChatGPTOAuthSession {
        let cleanRefresh = current.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRefresh.isEmpty else {
            throw ChatGPTOAuthError.missingRefreshToken
        }

        let endpoint = current.tokenEndpoint ?? Self.tokenEndpoint
        let body = Self.formURLEncodedBody([
            ("grant_type", "refresh_token"),
            ("client_id", current.clientId),
            ("refresh_token", cleanRefresh),
            ("resource", Self.apiResource)
        ])
        let tokenPayload: TokenResponsePayload
        do {
            tokenPayload = try await postTokenRequest(body: body, tokenEndpoint: endpoint)
        } catch ChatGPTOAuthError.tokenExchangeFailed(let code, _) where code == 400 {
            let bodyNoResource = Self.formURLEncodedBody([
                ("grant_type", "refresh_token"),
                ("client_id", current.clientId),
                ("refresh_token", cleanRefresh)
            ])
            tokenPayload = try await postTokenRequest(body: bodyNoResource, tokenEndpoint: endpoint)
        }

        let claims = Self.parseIDTokenClaims(tokenPayload.idToken)
        let expiresAt = Date().timeIntervalSince1970 + (tokenPayload.expiresIn ?? 3600)

        return ChatGPTOAuthSession(
            clientId: (tokenPayload.clientId?.isEmpty == false ? tokenPayload.clientId! : current.clientId),
            hostId: current.hostId,
            accessToken: tokenPayload.accessToken,
            refreshToken: (tokenPayload.refreshToken?.isEmpty == false ? tokenPayload.refreshToken! : current.refreshToken),
            expiresAtEpoch: expiresAt,
            accountEmail: claims.email ?? current.accountEmail,
            accountName: claims.name ?? current.accountName,
            planType: claims.planType ?? current.planType,
            tokenEndpoint: endpoint
        )
    }

    private struct TokenResponsePayload: Sendable {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let expiresIn: TimeInterval?
        let tokenType: String?
        let clientId: String?

        static func parse(data: Data) throws -> TokenResponsePayload {
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ChatGPTOAuthError.tokenExchangeFailed(200, "Token endpoint returned non-JSON body.")
            }
            guard let access = json["access_token"] as? String, !access.isEmpty else {
                let err = (json["error_description"] as? String) ?? (json["error"] as? String) ?? "Missing access_token"
                throw ChatGPTOAuthError.tokenExchangeFailed(200, err)
            }
            let expires: TimeInterval?
            if let d = json["expires_in"] as? Double {
                expires = d
            } else if let i = json["expires_in"] as? Int {
                expires = Double(i)
            } else if let s = json["expires_in"] as? String, let d = Double(s) {
                expires = d
            } else {
                expires = nil
            }
            return TokenResponsePayload(
                accessToken: access,
                refreshToken: json["refresh_token"] as? String,
                idToken: json["id_token"] as? String,
                expiresIn: expires,
                tokenType: json["token_type"] as? String,
                clientId: (json["client_id"] as? String) ?? (json["issued_client_id"] as? String)
            )
        }
    }

    private func postTokenRequest(body: Data, tokenEndpoint: String) async throws -> TokenResponsePayload {
        guard let url = URL(string: tokenEndpoint) else {
            throw ChatGPTOAuthError.tokenExchangeFailed(0, "Invalid token endpoint URL: \(tokenEndpoint)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Peril/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ChatGPTOAuthError.tokenExchangeFailed(0, "No HTTP response from \(tokenEndpoint)")
        }
        guard (200..<300).contains(http.statusCode) else {
            let text = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let reqId = http.value(forHTTPHeaderField: "x-request-id") ?? http.value(forHTTPHeaderField: "cf-ray")
            let suffix = reqId.map { " (req_id=\($0))" } ?? ""
            throw ChatGPTOAuthError.tokenExchangeFailed(http.statusCode, "\(text)\(suffix)")
        }
        return try TokenResponsePayload.parse(data: data)
    }
}

// MARK: - Shared Thread-Safe Token Manager (Coalesced Auto-Refresh + Persistence)

public actor ChatGPTOAuthTokenManager {
    public static let shared = ChatGPTOAuthTokenManager()

    private let oauthService: ChatGPTOAuthService
    private var session: ChatGPTOAuthSession?
    private var onSessionUpdated: (@Sendable (ChatGPTOAuthSession?) -> Void)?
    private var inFlightRefresh: Task<ChatGPTOAuthSession, Error>?

    public init(oauthService: ChatGPTOAuthService = ChatGPTOAuthService()) {
        self.oauthService = oauthService
    }

    public func configure(
        session: ChatGPTOAuthSession?,
        onSessionUpdated: (@Sendable (ChatGPTOAuthSession?) -> Void)?
    ) {
        self.session = session
        self.onSessionUpdated = onSessionUpdated
    }

    public func updateSession(_ session: ChatGPTOAuthSession?) {
        self.session = session
    }

    public func currentSession() -> ChatGPTOAuthSession? {
        session
    }

    /// Returns a fresh access token, transparently refreshing via the 30-day rotated refresh token when needed.
    public func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        guard let current = session, current.isSignedIn else {
            throw ChatGPTOAuthError.notSignedIn
        }
        if !forceRefresh && !current.isAccessTokenExpired() {
            return current.accessToken
        }

        if let existingTask = inFlightRefresh {
            let refreshed = try await existingTask.value
            return refreshed.accessToken
        }

        let service = self.oauthService
        let task = Task<ChatGPTOAuthSession, Error> {
            try await service.refreshSession(current)
        }
        inFlightRefresh = task
        defer { inFlightRefresh = nil }

        let refreshed = try await task.value
        self.session = refreshed
        self.onSessionUpdated?(refreshed)
        return refreshed.accessToken
    }
}

// MARK: - Ephemeral Loopback HTTP Server (127.0.0.1)

private struct LoopbackCallback: Sendable {
    let params: [String: String]
    let respond: @Sendable (_ ok: Bool, _ title: String, _ message: String) -> Void
}

private final class LoopbackOAuthServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "peril.chatgpt.oauth.loopback")
    private let listener: NWListener
    private let lock = NSLock()
    private var callbackContinuation: CheckedContinuation<LoopbackCallback, Error>?
    private var expectedPath = "/callback"
    private var startResumed = false
    private var finished = false

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: params)
    }

    private func claimStartResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !startResumed else { return false }
        startResumed = true
        return true
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    guard self.claimStartResume() else { return }
                    if let port = self.listener.port?.rawValue {
                        continuation.resume(returning: port)
                    } else {
                        continuation.resume(throwing: ChatGPTOAuthError.listenerFailed("No bound port"))
                    }
                case .failed(let err):
                    guard self.claimStartResume() else { return }
                    continuation.resume(throwing: ChatGPTOAuthError.listenerFailed(err.localizedDescription))
                case .cancelled:
                    guard self.claimStartResume() else { return }
                    continuation.resume(throwing: ChatGPTOAuthError.cancelled)
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            listener.start(queue: queue)
        }
    }

    func waitForCallback(expectedPath: String, timeoutSeconds: TimeInterval) async throws -> LoopbackCallback {
        self.expectedPath = expectedPath

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if finished {
                    lock.unlock()
                    continuation.resume(throwing: ChatGPTOAuthError.cancelled)
                    return
                }
                callbackContinuation = continuation
                lock.unlock()

                queue.asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                    self?.complete(with: .failure(ChatGPTOAuthError.timedOut))
                }
            }
        } onCancel: { [weak self] in
            self?.complete(with: .failure(ChatGPTOAuthError.cancelled))
            self?.stop()
        }
    }

    func stop() {
        listener.cancel()
        complete(with: .failure(ChatGPTOAuthError.cancelled))
    }

    private func complete(with result: Result<LoopbackCallback, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = callbackContinuation
        callbackContinuation = nil
        lock.unlock()

        if let cont {
            switch result {
            case .success(let cb): cont.resume(returning: cb)
            case .failure(let error): cont.resume(throwing: error)
            }
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self else {
                conn.cancel()
                return
            }
            guard let data, let raw = String(data: data, encoding: .utf8),
                  let parsed = ChatGPTOAuthService.parseCallbackHTTPRequest(raw) else {
                conn.cancel()
                return
            }

            // Ignore incidental browser requests like /favicon.ico so the real /callback isn't lost!
            if parsed.path != self.expectedPath {
                let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(notFound.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                    conn.cancel()
                })
                return
            }

            // Hold the browser's HTTP response open until token exchange succeeds or fails!
            let responder: @Sendable (Bool, String, String) -> Void = { ok, title, message in
                Self.sendHTMLResponse(on: conn, status: "200 OK", ok: ok, title: title, message: message)
            }
            self.complete(with: .success(LoopbackCallback(params: parsed.params, respond: responder)))
        }
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func sendHTMLResponse(on conn: NWConnection, status: String, ok: Bool, title: String, message: String) {
        let accent = ok ? "#16D67D" : "#FF6B7B"
        let historyScrub = "<script>try { history.replaceState(null, '', '/auth/complete'); } catch (e) {}</script>"
        let autoClose = ok ? "<script>setTimeout(() => { try { window.close(); } catch (e) {} }, 2500);</script>" : ""
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width,initial-scale=1" />
          <title>\(escapeHTML(title))</title>
          <style>
            body {
              margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center;
              background: radial-gradient(circle at top, #132c96 0%, #060e38 70%);
              color: #f8f6ee; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Rounded", sans-serif;
            }
            .card {
              max-width: 500px; padding: 32px 36px; border-radius: 18px; text-align: center;
              background: rgba(8, 16, 60, 0.92); border: 2px solid \(accent);
              box-shadow: 0 24px 64px rgba(0, 0, 0, 0.55);
            }
            .badge {
              display: inline-block; letter-spacing: 3px; font-weight: 900; font-size: 13px;
              color: #ffd34f; margin-bottom: 10px;
            }
            h1 { margin: 0 0 12px; font-size: 24px; color: \(accent); }
            p { margin: 0; line-height: 1.5; color: #d7e2ff; font-size: 14px; word-break: break-word; }
          </style>
        </head>
        <body>
          <div class="card">
            <div class="badge">PERIL!</div>
            <h1>\(escapeHTML(title))</h1>
            <p>\(escapeHTML(message))</p>
          </div>
          \(historyScrub)
          \(autoClose)
        </body>
        </html>
        """
        let body = Data(html.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(body)
        conn.send(content: full, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}
