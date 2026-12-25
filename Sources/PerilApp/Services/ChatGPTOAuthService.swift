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

    public init(
        clientId: String,
        hostId: String,
        accessToken: String,
        refreshToken: String,
        expiresAtEpoch: TimeInterval,
        accountEmail: String? = nil,
        accountName: String? = nil,
        planType: String? = nil
    ) {
        self.clientId = clientId
        self.hostId = hostId
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAtEpoch = expiresAtEpoch
        self.accountEmail = accountEmail
        self.accountName = accountName
        self.planType = planType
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
            return "ChatGPT token request failed (\(code)): \(detail.prefix(220))"
        case .notSignedIn:
            return "Not signed in to ChatGPT. Open Settings → AI Judge & STT → OpenAI and click Sign in with ChatGPT."
        case .missingRefreshToken:
            return "Your ChatGPT session expired and has no refresh token. Please sign in with ChatGPT again."
        }
    }
}

/// Implements OpenAI's official "Sign in with ChatGPT" OAuth 2.0 + PKCE + Dynamic Client Registration flow
/// for locally hosted / open-source apps using ChatGPT plan quotas (`chatgpt.tokens.use.direct`).
public final class ChatGPTOAuthService: Sendable {
    public static let authorizeEndpoint = "https://auth.openai.com/api/accounts/authorize"
    public static let tokenEndpoint = "https://auth.openai.com/api/accounts/oauth/token"
    public static let apiResource = "https://api.openai.com/v1"
    public static let dynamicClientId = "dynamic_agent_client"
    public static let defaultScopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"

    private let session: URLSession

    public init(session: URLSession = LLMClient.makeLowLatencySession()) {
        self.session = session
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
        generateRandomURLSafeToken(byteCount: 48)
    }

    public static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    public static func buildAuthorizeURL(
        existingClientId: String?,
        hostId: String,
        redirectURI: String,
        codeChallenge: String,
        state: String,
        nonce: String,
        appName: String = "Peril"
    ) -> URL {
        let trimmedClient = existingClientId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isFirstRegistration = trimmedClient.isEmpty || trimmedClient == dynamicClientId
        let effectiveClientId = isFirstRegistration ? dynamicClientId : trimmedClient

        var items: [URLQueryItem] = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: effectiveClientId),
            URLQueryItem(name: "ext_agent_host_id", value: hostId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: defaultScopes),
            URLQueryItem(name: "resource", value: apiResource),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce)
        ]
        if isFirstRegistration {
            items.insert(URLQueryItem(name: "agent_name_hint", value: appName), at: 2)
        }

        var components = URLComponents(string: authorizeEndpoint)!
        components.queryItems = items
        return components.url!
    }

    public static func formURLEncodedBody(_ params: [(String, String)]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?/")
        let joined = params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(joined.utf8)
    }

    /// Parses the HTTP request target line (e.g. `GET /callback?code=abc&state=xyz HTTP/1.1`) into path + query params.
    public static func parseCallbackHTTPRequest(_ rawHTTP: String) -> (path: String, params: [String: String])? {
        guard let firstLine = rawHTTP.components(separatedBy: "\r\n").first ?? rawHTTP.components(separatedBy: "\n").first else {
            return nil
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let target = String(parts[1])
        guard let comps = URLComponents(string: "http://127.0.0.1\(target)") else { return nil }
        var dict: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            dict[item.name] = item.value ?? ""
        }
        return (comps.path, dict)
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

    /// Launches a local `127.0.0.1` loopback listener, opens the ChatGPT sign-in page in the default browser,
    /// captures the authorization code (+ dynamically issued `oaiapp_...` client ID), and exchanges it for tokens.
    public func signIn(
        existingClientId: String?,
        hostId: String,
        timeoutSeconds: TimeInterval = 180
    ) async throws -> ChatGPTOAuthSession {
        let verifier = Self.generateCodeVerifier()
        let challenge = Self.codeChallenge(for: verifier)
        let state = Self.generateRandomURLSafeToken(byteCount: 24)
        let nonce = Self.generateRandomURLSafeToken(byteCount: 24)

        let loopback = try LoopbackOAuthServer()
        let port = try await loopback.start()
        defer { loopback.stop() }

        let redirectURI = "http://127.0.0.1:\(port)/callback"
        let authorizeURL = Self.buildAuthorizeURL(
            existingClientId: existingClientId,
            hostId: hostId,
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

        let callbackParams = try await loopback.waitForCallback(expectedPath: "/callback", timeoutSeconds: timeoutSeconds)

        if let err = callbackParams["error"], !err.isEmpty {
            let desc = callbackParams["error_description"] ?? err
            throw ChatGPTOAuthError.authorizationDenied(desc)
        }
        guard callbackParams["state"] == state else {
            throw ChatGPTOAuthError.stateMismatch
        }
        guard let code = callbackParams["code"], !code.isEmpty else {
            throw ChatGPTOAuthError.missingAuthorizationCode
        }

        let issuedClientId = [
            callbackParams["client_id"],
            callbackParams["issued_client_id"],
            existingClientId
        ]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty && $0 != Self.dynamicClientId })
            ?? Self.dynamicClientId

        return try await exchangeAuthorizationCode(
            code: code,
            clientId: issuedClientId,
            hostId: hostId,
            codeVerifier: verifier,
            redirectURI: redirectURI
        )
    }

    // MARK: - Token Exchange & Refresh

    public func exchangeAuthorizationCode(
        code: String,
        clientId: String,
        hostId: String,
        codeVerifier: String,
        redirectURI: String
    ) async throws -> ChatGPTOAuthSession {
        let body = Self.formURLEncodedBody([
            ("grant_type", "authorization_code"),
            ("client_id", clientId),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("redirect_uri", redirectURI),
            ("resource", Self.apiResource)
        ])
        let tokenPayload = try await postTokenRequest(body: body)
        let finalClientId = (tokenPayload.clientId?.isEmpty == false ? tokenPayload.clientId! : clientId)
        let claims = Self.parseIDTokenClaims(tokenPayload.idToken)
        let expiresAt = Date().timeIntervalSince1970 + Double(tokenPayload.expiresIn ?? 3600)

        return ChatGPTOAuthSession(
            clientId: finalClientId,
            hostId: hostId,
            accessToken: tokenPayload.accessToken,
            refreshToken: tokenPayload.refreshToken ?? "",
            expiresAtEpoch: expiresAt,
            accountEmail: claims.email,
            accountName: claims.name,
            planType: claims.planType
        )
    }

    public func refreshSession(_ current: ChatGPTOAuthSession) async throws -> ChatGPTOAuthSession {
        let cleanRefresh = current.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRefresh.isEmpty else {
            throw ChatGPTOAuthError.missingRefreshToken
        }

        let body = Self.formURLEncodedBody([
            ("grant_type", "refresh_token"),
            ("client_id", current.clientId),
            ("refresh_token", cleanRefresh),
            ("resource", Self.apiResource)
        ])
        let tokenPayload = try await postTokenRequest(body: body)
        let claims = Self.parseIDTokenClaims(tokenPayload.idToken)
        let expiresAt = Date().timeIntervalSince1970 + Double(tokenPayload.expiresIn ?? 3600)

        return ChatGPTOAuthSession(
            clientId: (tokenPayload.clientId?.isEmpty == false ? tokenPayload.clientId! : current.clientId),
            hostId: current.hostId,
            accessToken: tokenPayload.accessToken,
            refreshToken: (tokenPayload.refreshToken?.isEmpty == false ? tokenPayload.refreshToken! : current.refreshToken),
            expiresAtEpoch: expiresAt,
            accountEmail: claims.email ?? current.accountEmail,
            accountName: claims.name ?? current.accountName,
            planType: claims.planType ?? current.planType
        )
    }

    private struct TokenResponsePayload: Codable {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let expiresIn: Int?
        let tokenType: String?
        let clientId: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case idToken = "id_token"
            case expiresIn = "expires_in"
            case tokenType = "token_type"
            case clientId = "client_id"
        }
    }

    private func postTokenRequest(body: Data) async throws -> TokenResponsePayload {
        var request = URLRequest(url: URL(string: Self.tokenEndpoint)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ChatGPTOAuthError.tokenExchangeFailed(0, "No HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw ChatGPTOAuthError.tokenExchangeFailed(http.statusCode, text)
        }
        do {
            return try JSONDecoder().decode(TokenResponsePayload.self, from: data)
        } catch {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw ChatGPTOAuthError.tokenExchangeFailed(http.statusCode, "Unexpected token payload: \(text.prefix(160))")
        }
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

private final class LoopbackOAuthServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "peril.chatgpt.oauth.loopback")
    private let listener: NWListener
    private let lock = NSLock()
    private var callbackContinuation: CheckedContinuation<[String: String], Error>?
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

    func waitForCallback(expectedPath: String, timeoutSeconds: TimeInterval) async throws -> [String: String] {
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

    private func complete(with result: Result<[String: String], Error>) {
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
            case .success(let params): cont.resume(returning: params)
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
                self.sendHTMLResponse(on: conn, status: "400 Bad Request", title: "Invalid Request", message: "Return to PERIL! and try signing in again.")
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

            let isError = (parsed.params["error"]?.isEmpty == false)
            let title = isError ? "Sign-In Not Completed" : "Signed In to PERIL!"
            let message = isError
                ? "ChatGPT sign-in was cancelled or declined (\(parsed.params["error_description"] ?? parsed.params["error"] ?? "error")). You can close this tab."
                : "Your ChatGPT account is connected to PERIL! You can close this browser tab and return to the studio."

            self.sendHTMLResponse(on: conn, status: "200 OK", title: title, message: message)
            self.complete(with: .success(parsed.params))
        }
    }

    private func sendHTMLResponse(on conn: NWConnection, status: String, title: String, message: String) {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width,initial-scale=1" />
          <title>\(title)</title>
          <style>
            body {
              margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center;
              background: radial-gradient(circle at top, #132c96 0%, #060e38 70%);
              color: #f8f6ee; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Rounded", sans-serif;
            }
            .card {
              max-width: 460px; padding: 32px 36px; border-radius: 18px; text-align: center;
              background: rgba(8, 16, 60, 0.9); border: 2px solid rgba(255, 211, 79, 0.55);
              box-shadow: 0 24px 64px rgba(0, 0, 0, 0.55);
            }
            .badge {
              display: inline-block; letter-spacing: 3px; font-weight: 900; font-size: 13px;
              color: #ffd34f; margin-bottom: 10px;
            }
            h1 { margin: 0 0 12px; font-size: 24px; }
            p { margin: 0; line-height: 1.5; color: #d7e2ff; font-size: 15px; }
          </style>
        </head>
        <body>
          <div class="card">
            <div class="badge">PERIL!</div>
            <h1>\(title)</h1>
            <p>\(message)</p>
          </div>
          <script>setTimeout(() => { try { window.close(); } catch (e) {} }, 2500);</script>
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
