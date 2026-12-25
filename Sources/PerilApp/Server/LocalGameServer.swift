import Foundation
import Network

/// Embedded dual HTTP/WS + HTTPS/WSS server hosting:
/// - `/`      : Jackbox-style mobile phone controller (buzzer, mic, voice board picker, voice wager)
/// - `/tv`    : Full-screen browser TV Board (for Chromecast tab casting or secondary monitors)
/// - `/ws`    : Live WebSocket game state & voice/buzzer uplink (WS on HTTP port, WSS on HTTPS port)
/// - `/audio/<id>.mp3` : ElevenLabs host voice clips for `/tv` playback
/// - `/qr.png`: Scannable QR code pointing phones to the join URL
@MainActor
public final class LocalGameServer: ObservableObject {
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var lanIP: String = "127.0.0.1"
    @Published public private(set) var activeHTTPPort: Int = 8080
    @Published public private(set) var activeHTTPSPort: Int?
    @Published public private(set) var tlsEnabled: Bool = false
    @Published public private(set) var statusMessage: String = "Stopped"
    @Published public private(set) var connectedClientCount: Int = 0

    private let engine: GameEngine
    private let settings: SettingsStore
    private let networkQueue = DispatchQueue(label: "com.peril.server", qos: .userInitiated)

    private var httpListener: NWListener?
    private var httpsListener: NWListener?
    private var tlsCertificateDER: Data?

    private final class ConnectionStore: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: ClientConnection] = [:]

        func insert(_ conn: ClientConnection) {
            lock.lock()
            map[conn.id] = conn
            lock.unlock()
        }

        func remove(id: String) -> ClientConnection? {
            lock.lock()
            let removed = map.removeValue(forKey: id)
            lock.unlock()
            return removed
        }

        func removeAll() -> [ClientConnection] {
            lock.lock()
            let all = Array(map.values)
            map.removeAll()
            lock.unlock()
            return all
        }

        func webSocketConnections() -> [ClientConnection] {
            lock.lock()
            let list = map.values.filter { $0.isWebSocket }
            lock.unlock()
            return list
        }
    }

    private let connectionStore = ConnectionStore()

    public init(engine: GameEngine, settings: SettingsStore) {
        self.engine = engine
        self.settings = settings

        engine.onBroadcastState = { [weak self] snapshot, sfx, audioURL in
            self?.broadcastSnapshot(snapshot, sfx: sfx, audioURL: audioURL)
        }
        engine.onNotifyPlayerLockout = { [weak self] playerId, lockoutMs in
            self?.sendLockoutNotice(toPlayerId: playerId, lockoutMs: lockoutMs)
        }
        engine.onRoomCodeChanged = { [weak self] in
            self?.refreshURLs()
        }
    }

    public func start() {
        stop()
        lanIP = NetworkUtils.localIPv4Address()

        // 1. Start HTTP + WS listener with async port-conflict fallback
        startHTTPListener(port: settings.httpPort, remainingRetries: 10)

        // 2. Start HTTPS + WSS listener (for mobile browser microphone access!)
        if let bundle = TLSManager.loadOrCreateTLSIdentity(directory: settings.tlsDirectory, lanIP: lanIP) {
            tlsCertificateDER = bundle.certificateDER
            startHTTPSListener(port: settings.httpsPort, identity: bundle.identity, remainingRetries: 10)
        } else {
            updateStatusAndURLs()
        }
    }

    public func stop() {
        httpListener?.cancel()
        httpListener = nil
        httpsListener?.cancel()
        httpsListener = nil

        let all = connectionStore.removeAll()
        for c in all { c.close() }

        isRunning = false
        tlsEnabled = false
        activeHTTPSPort = nil
        connectedClientCount = 0
        statusMessage = "Stopped"
    }

    public func refreshURLs() {
        updateEngineURLs()
        engine.broadcast()
    }

    private func updateEngineURLs() {
        let custom = settings.customPublicURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let code = engine.roomCode

        if !custom.isEmpty {
            engine.joinURL = "\(custom)/?code=\(code)"
            engine.httpsJoinURL = custom.hasPrefix("https://") ? "\(custom)/?code=\(code)" : nil
            engine.hostRemoteURL = "\(custom)/host?code=\(code)"
        } else if let httpsPort = activeHTTPSPort, tlsEnabled {
            let httpsBase = "https://\(lanIP):\(httpsPort)"
            engine.httpsJoinURL = "\(httpsBase)/?code=\(code)"
            engine.joinURL = "\(httpsBase)/?code=\(code)"
            engine.hostRemoteURL = "\(httpsBase)/host?code=\(code)"
        } else {
            engine.httpsJoinURL = nil
            engine.joinURL = "http://\(lanIP):\(activeHTTPPort)/?code=\(code)"
            engine.hostRemoteURL = "http://\(lanIP):\(activeHTTPPort)/host?code=\(code)"
        }
        engine.tvWebURL = "http://\(lanIP):\(activeHTTPPort)/tv"
    }

    private func updateStatusAndURLs() {
        updateEngineURLs()
        isRunning = (httpListener != nil)
        statusMessage = tlsEnabled
            ? "HTTP :\(activeHTTPPort) & HTTPS :\(activeHTTPSPort ?? 8443) ready on \(lanIP)"
            : "HTTP :\(activeHTTPPort) ready on \(lanIP) (HTTPS unavailable)"
        engine.log("Server ready — \(statusMessage)")
        engine.broadcast()
    }

    private func startHTTPListener(port: Int, remainingRetries: Int) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return }
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
        }
        guard let listener = try? NWListener(using: params, on: nwPort) else {
            if remainingRetries > 0 { startHTTPListener(port: port + 1, remainingRetries: remainingRetries - 1) }
            return
        }
        configureListener(listener)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor in
                guard let self, self.httpListener === listener else { return }
                switch state {
                case .ready:
                    self.activeHTTPPort = port
                    self.updateStatusAndURLs()
                case .failed:
                    listener?.cancel()
                    self.httpListener = nil
                    if remainingRetries > 0 {
                        self.startHTTPListener(port: port + 1, remainingRetries: remainingRetries - 1)
                    } else {
                        self.isRunning = false
                        self.statusMessage = "Failed to bind HTTP port"
                    }
                default:
                    break
                }
            }
        }
        httpListener = listener
        listener.start(queue: networkQueue)
    }

    private func startHTTPSListener(port: Int, identity: SecIdentity, remainingRetries: Int) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return }
        let params = TLSManager.makeTLSParameters(identity: identity)
        guard let listener = try? NWListener(using: params, on: nwPort) else {
            if remainingRetries > 0 { startHTTPSListener(port: port + 1, identity: identity, remainingRetries: remainingRetries - 1) }
            return
        }
        configureListener(listener)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor in
                guard let self, self.httpsListener === listener else { return }
                switch state {
                case .ready:
                    self.activeHTTPSPort = port
                    self.tlsEnabled = true
                    self.updateStatusAndURLs()
                case .failed:
                    listener?.cancel()
                    self.httpsListener = nil
                    if remainingRetries > 0 {
                        self.startHTTPSListener(port: port + 1, identity: identity, remainingRetries: remainingRetries - 1)
                    } else {
                        self.tlsEnabled = false
                        self.activeHTTPSPort = nil
                        self.updateStatusAndURLs()
                    }
                default:
                    break
                }
            }
        }
        httpsListener = listener
        listener.start(queue: networkQueue)
    }

    private func configureListener(_ listener: NWListener) {
        listener.newConnectionHandler = { [weak self] nwConn in
            guard let self else { return }
            let client = ClientConnection(
                connection: nwConn,
                queue: self.networkQueue,
                onHTTPRequest: { [weak self] conn, req in
                    self?.handleHTTP(conn: conn, req: req)
                },
                onWebSocketOpen: { [weak self] conn in
                    self?.handleWSOpen(conn: conn)
                },
                onWebSocketText: { [weak self] conn, text in
                    self?.handleWSText(conn: conn, text: text)
                },
                onClose: { [weak self] conn in
                    self?.handleClose(conn: conn)
                }
            )
            self.connectionStore.insert(client)
            client.start()
        }
    }

    // MARK: - HTTP Routing

    private nonisolated func handleHTTP(conn: ClientConnection, req: ClientConnection.HTTPRequest) {
        let path = req.path
        if path == "/" || path == "/index.html" {
            let html = WebAssets.phoneControllerHTML()
            conn.sendHTTPResponse(contentType: "text/html; charset=utf-8", body: Data(html.utf8))
            return
        }
        if path == "/tv" || path == "/tv.html" {
            let html = WebAssets.tvBoardHTML()
            conn.sendHTTPResponse(contentType: "text/html; charset=utf-8", body: Data(html.utf8))
            return
        }
        if path == "/host" || path == "/host.html" {
            let html = WebAssets.hostRemoteHTML()
            conn.sendHTTPResponse(contentType: "text/html; charset=utf-8", body: Data(html.utf8))
            return
        }
        if path == "/health" {
            conn.sendHTTPResponse(contentType: "application/json", body: Data("{\"ok\":true,\"app\":\"Peril\"}".utf8))
            return
        }
        if path == "/qr.png" {
            Task { @MainActor in
                let target = self.engine.joinURL
                let png = NetworkUtils.makeQRCodePNG(from: target, scale: 12) ?? Data()
                conn.sendHTTPResponse(contentType: "image/png", body: png)
            }
            return
        }
        if path == "/cert" {
            Task { @MainActor in
                if let cert = self.tlsCertificateDER {
                    conn.sendHTTPResponse(
                        contentType: "application/x-x509-ca-cert",
                        body: cert,
                        extraHeaders: ["Content-Disposition": "attachment; filename=\"peril-local.crt\""]
                    )
                } else {
                    conn.sendHTTPResponse(status: "404 Not Found", contentType: "text/plain", body: Data("No TLS cert".utf8))
                }
            }
            return
        }
        if path.hasPrefix("/audio/") && path.hasSuffix(".mp3") {
            let clipId = String(path.dropFirst("/audio/".count).dropLast(".mp3".count))
            Task { @MainActor in
                if let data = self.engine.hostAudio.clipData(forId: clipId) {
                    conn.sendHTTPResponse(contentType: "audio/mpeg", body: data)
                } else {
                    conn.sendHTTPResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Audio clip expired".utf8))
                }
            }
            return
        }
        if path.hasPrefix("/media/") {
            let filename = String(path.dropFirst("/media/".count))
            Task { @MainActor in
                if let media = self.engine.clueMedia.cachedData(for: filename) {
                    conn.sendHTTPResponse(
                        contentType: media.mimeType,
                        body: media.data,
                        extraHeaders: ["Cache-Control": "public, max-age=86400"]
                    )
                } else {
                    conn.sendHTTPResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Media not found".utf8))
                }
            }
            return
        }

        conn.sendHTTPResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
    }

    // MARK: - WebSocket Message Handling

    private nonisolated func handleWSOpen(conn: ClientConnection) {
        Task { @MainActor in
            self.updateClientCount()
            let snapshot = self.engine.makePublicSnapshot()
            let env = ServerEnvelope(type: "state", snapshot: snapshot, playerId: nil, error: nil, lockoutMs: nil, sfx: nil, audioURL: nil)
            if let text = Self.encodeJSON(env) {
                conn.sendWebSocketText(text)
            }
        }
    }

    private nonisolated func handleClose(conn: ClientConnection) {
        _ = connectionStore.remove(id: conn.id)
        let pid = conn.boundPlayerId

        Task { @MainActor in
            self.updateClientCount()
            if let pid {
                self.engine.markPlayerDisconnected(pid)
            }
        }
    }

    private nonisolated func handleWSText(conn: ClientConnection, text: String) {
        guard let data = text.data(using: .utf8),
              let msg = try? JSONDecoder().decode(ClientMessage.self, from: data) else {
            return
        }

        Task { @MainActor in
            switch msg.type {
            case "tv_subscribe":
                conn.isTVClient = true
                let env = ServerEnvelope(type: "state", snapshot: self.engine.makePublicSnapshot())
                if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }

            case "host_subscribe":
                let code = msg.roomCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
                guard code == self.engine.roomCode else {
                    let errEnv = ServerEnvelope(type: "error", error: "Enter the active 4-letter Room Code (\(self.engine.roomCode)) to unlock Host Remote.")
                    if let json = Self.encodeJSON(errEnv) { conn.sendWebSocketText(json) }
                    return
                }
                conn.isHostClient = true
                let env = ServerEnvelope(type: "host_authed", snapshot: self.engine.makePublicSnapshot())
                if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }

            case "host_action":
                guard conn.isHostClient else {
                    let errEnv = ServerEnvelope(type: "error", error: "Host Remote session not authenticated.")
                    if let json = Self.encodeJSON(errEnv) { conn.sendWebSocketText(json) }
                    return
                }
                switch msg.action ?? "" {
                case "start_game":
                    self.engine.startGame()
                case "start_next_tournament_game":
                    self.engine.startNextTournamentGame()
                case "skip_intro":
                    self.engine.skipRoundIntro()
                case "open_buzzers":
                    self.engine.hostForceOpenBuzzers()
                case "retry_last_answer":
                    self.engine.hostRetryLastAnswer(playerId: msg.playerId)
                case "override_accept":
                    self.engine.hostOverrideLastVerdict(accept: true)
                case "override_reject":
                    self.engine.hostOverrideLastVerdict(accept: false)
                case "reread_clue":
                    self.engine.hostRereadClue()
                case "replay_clue_audio":
                    self.engine.hostReplayClueAudio()
                case "return_to_board":
                    self.engine.hostReturnToBoard()
                case "start_final_clue":
                    self.engine.startFinalPerilClue()
                case "reveal_next_final":
                    self.engine.revealNextFinalPlayer()
                case "select_clue":
                    if let c = msg.categoryIndex, let q = msg.clueIndex {
                        self.engine.selectClue(categoryIndex: c, clueIndex: q)
                    }
                case "give_control":
                    if let pid = msg.playerId {
                        self.engine.hostGiveBoardControl(toPlayerId: pid)
                    }
                case "adjust_score":
                    if let pid = msg.playerId, let d = msg.delta {
                        self.engine.hostAdjustScore(playerId: pid, delta: d)
                    }
                case "set_speed":
                    if let s = msg.speed {
                        self.engine.updateHostSpeechSpeed(s)
                    }
                case "toggle_lobby_music":
                    self.engine.toggleLobbyMusic()
                case "peek_answer":
                    let ans = self.engine.hostSecretAnswerText() ?? "No active clue."
                    let env = ServerEnvelope(type: "host_answer", secretAnswer: ans)
                    if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
                default:
                    break
                }

            case "join":
                if let code = msg.roomCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                   !code.isEmpty, code != self.engine.roomCode {
                    let errEnv = ServerEnvelope(type: "error", snapshot: nil, playerId: nil, error: "Room code \(code) does not match active room \(self.engine.roomCode).", lockoutMs: nil, sfx: nil, audioURL: nil)
                    if let json = Self.encodeJSON(errEnv) { conn.sendWebSocketText(json) }
                    return
                }
                let result = self.engine.registerOrReconnectPlayer(
                    existingId: msg.playerId,
                    name: msg.name ?? "",
                    colorHex: msg.colorHex,
                    signatureDataURL: msg.signatureDataURL
                )
                switch result {
                case .success(let player):
                    conn.boundPlayerId = player.id
                    let joinedEnv = ServerEnvelope(type: "joined", snapshot: self.engine.makePublicSnapshot(), playerId: player.id, error: nil, lockoutMs: nil, sfx: nil, audioURL: nil)
                    if let json = Self.encodeJSON(joinedEnv) { conn.sendWebSocketText(json) }
                case .failure(let err):
                    let errEnv = ServerEnvelope(type: "error", snapshot: nil, playerId: nil, error: err.localizedDescription, lockoutMs: nil, sfx: nil, audioURL: nil)
                    if let json = Self.encodeJSON(errEnv) { conn.sendWebSocketText(json) }
                }

            case "buzz":
                if let pid = conn.boundPlayerId ?? msg.playerId {
                    self.engine.handleBuzz(playerId: pid)
                }

            case "select_clue":
                if let pid = conn.boundPlayerId ?? msg.playerId,
                   let cIdx = msg.categoryIndex,
                   let qIdx = msg.clueIndex {
                    self.engine.selectClue(categoryIndex: cIdx, clueIndex: qIdx, byPlayerId: pid)
                }

            case "live_transcript":
                if let pid = conn.boundPlayerId ?? msg.playerId {
                    self.engine.handleLiveTranscript(
                        playerId: pid,
                        text: msg.text ?? msg.textAnswer ?? "",
                        mode: msg.mode
                    )
                }

            case "live_audio_preview":
                if let pid = conn.boundPlayerId ?? msg.playerId,
                   let audio = msg.audioBase64.flatMap({ Data(base64Encoded: $0) }),
                   !audio.isEmpty {
                    self.engine.handleLiveAudioPreview(
                        playerId: pid,
                        audioData: audio,
                        mimeType: msg.audioMimeType ?? "audio/wav",
                        mode: msg.mode
                    )
                }

            case "select_clue_voice":
                if let pid = conn.boundPlayerId ?? msg.playerId {
                    let audio = msg.audioBase64.flatMap { Data(base64Encoded: $0) }
                    self.engine.handleVoiceClueSelection(
                        playerId: pid,
                        audioData: audio,
                        mimeType: msg.audioMimeType ?? "audio/wav",
                        textFallback: msg.textAnswer,
                        liveTranscriptFallback: msg.text
                    )
                }

            case "submit_wager":
                if let pid = conn.boundPlayerId ?? msg.playerId, let w = msg.wager {
                    self.engine.submitDailyDoubleWager(playerId: pid, wager: w)
                }

            case "submit_wager_voice":
                if let pid = conn.boundPlayerId ?? msg.playerId {
                    let audio = msg.audioBase64.flatMap { Data(base64Encoded: $0) }
                    self.engine.handleVoiceWager(
                        playerId: pid,
                        audioData: audio,
                        mimeType: msg.audioMimeType ?? "audio/wav",
                        textFallback: msg.textAnswer,
                        liveTranscriptFallback: msg.text
                    )
                }

            case "submit_answer":
                if let pid = conn.boundPlayerId ?? msg.playerId {
                    let audio = msg.audioBase64.flatMap { Data(base64Encoded: $0) }
                    self.engine.evaluatePlayerResponse(
                        playerId: pid,
                        audioData: audio,
                        mimeType: msg.audioMimeType ?? "audio/wav",
                        textAnswer: msg.textAnswer,
                        liveTranscriptFallback: msg.text
                    )
                }

            case "submit_final_wager":
                if let pid = conn.boundPlayerId ?? msg.playerId, let w = msg.wager {
                    self.engine.submitFinalWager(playerId: pid, wager: w)
                }

            case "submit_final_answer":
                if let pid = conn.boundPlayerId ?? msg.playerId {
                    let audio = msg.audioBase64.flatMap { Data(base64Encoded: $0) }
                    self.engine.submitFinalResponse(
                        playerId: pid,
                        audioData: audio,
                        mimeType: msg.audioMimeType ?? "audio/wav",
                        textAnswer: msg.textAnswer
                    )
                }

            default:
                break
            }
        }
    }

    // MARK: - Broadcasting

    private func broadcastSnapshot(_ snapshot: PublicGameSnapshot, sfx: String?, audioURL: String?) {
        let env = ServerEnvelope(type: "state", snapshot: snapshot, playerId: nil, error: nil, lockoutMs: nil, sfx: sfx, audioURL: audioURL)
        guard let text = Self.encodeJSON(env) else { return }

        let targets = connectionStore.webSocketConnections()

        for client in targets {
            client.sendWebSocketText(text)
        }
    }

    private func sendLockoutNotice(toPlayerId playerId: String, lockoutMs: Int) {
        let env = ServerEnvelope(type: "lockout", snapshot: nil, playerId: playerId, error: nil, lockoutMs: lockoutMs, sfx: nil, audioURL: nil)
        guard let text = Self.encodeJSON(env) else { return }

        let targets = connectionStore.webSocketConnections().filter { $0.boundPlayerId == playerId }

        for client in targets {
            client.sendWebSocketText(text)
        }
    }

    private func updateClientCount() {
        connectedClientCount = connectionStore.webSocketConnections().count
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
