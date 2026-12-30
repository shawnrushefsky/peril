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
    @Published public private(set) var hostedRelayConnected: Bool = false
    @Published public private(set) var hostedRelayStatus: String = "Off"
    @Published public private(set) var directLANPeerCount: Int = 0
    @Published public private(set) var cloudFallbackPeerCount: Int = 0

    public let hostedRelay = HostedRelayManager()

    private nonisolated static let frauncesFont = PerilResources.url(forResource: "Fraunces", withExtension: "ttf")
        .flatMap { try? Data(contentsOf: $0) }

    private let engine: GameEngine
    private let settings: SettingsStore
    public let localOnly: Bool
    private let boardStore: BoardStore?
    private weak var tvManager: TVWindowManager?
    private weak var audioOutput: AudioOutputManager?
    private let boardGenerator = BoardGeneratorService()
    private let networkQueue = DispatchQueue(label: "com.peril.server", qos: .userInitiated)

    private var httpListener: NWListener?
    private var httpsListener: NWListener?
    private var tlsCertificateDER: Data?
    private var hostBoardGenTask: Task<Void, Never>?
    private var hostBoardGenRunning: Bool = false
    private var hostBoardGenStatus: String?
    private var hostBoardGenTranscript: String?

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
    public let mcpHandler: MCPServerHandler

    public init(
        engine: GameEngine,
        settings: SettingsStore,
        boardStore: BoardStore? = nil,
        tvManager: TVWindowManager? = nil,
        audioOutput: AudioOutputManager? = nil,
        localOnly: Bool = false
    ) {
        self.engine = engine
        self.settings = settings
        self.localOnly = localOnly
        self.boardStore = boardStore
        self.tvManager = tvManager
        self.audioOutput = audioOutput
        self.mcpHandler = MCPServerHandler(
            engine: engine,
            settings: settings,
            boardStore: boardStore,
            tvManager: tvManager
        )

        engine.onBroadcastState = { [weak self] snapshot, sfx, audioURL in
            self?.broadcastSnapshot(snapshot, sfx: sfx, audioURL: audioURL)
        }
        engine.onRestorePodiums = { [weak self] preservedIds in
            for client in self?.allActiveSessions() ?? [] {
                if let playerId = client.boundPlayerId, !preservedIds.contains(playerId) {
                    client.boundPlayerId = nil
                    client.close()
                }
            }
        }
        engine.onNotifyPlayerLockout = { [weak self] playerId, lockoutMs in
            self?.sendLockoutNotice(toPlayerId: playerId, lockoutMs: lockoutMs)
        }
        engine.onHostTokenChanged = { [weak self] in
            guard let self else { return }
            self.hostedRelay.updateHostToken(self.engine.hostToken)
            self.refreshURLs()
        }

        hostedRelay.onPeerConnected = { [weak self] peer in
            self?.handleSessionOpen(conn: peer)
        }
        hostedRelay.onPeerMessage = { [weak self] peer, text in
            self?.handleWSText(conn: peer, text: text)
        }
        hostedRelay.onPeerDisconnected = { [weak self] peer in
            self?.handleHostedSessionClose(peer: peer)
        }
        hostedRelay.onRelayStateChanged = { [weak self] in
            self?.syncHostedRelayState()
        }
    }

    public func start() {
        stop()
        lanIP = NetworkUtils.localIPv4Address()

        // 1. Start HTTP + WS listener with async port-conflict fallback
        startHTTPListener(port: settings.httpPort, remainingRetries: 10)

        // 2. Start HTTPS + WSS listener (for local LAN fallback!)
        if let bundle = TLSManager.loadOrCreateTLSIdentity(directory: settings.tlsDirectory, lanIP: lanIP) {
            tlsCertificateDER = bundle.certificateDER
            startHTTPSListener(port: settings.httpsPort, identity: bundle.identity, remainingRetries: 10)
        } else {
            updateStatusAndURLs()
        }

        // 3. Start Hosted HTTPS Join signaling + Direct-LAN WebRTC coordinator (play.whatisperil.tv)
        syncHostedRelayConnection()
    }

    public func stop() {
        hostedRelay.stop()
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
        hostedRelayConnected = false
        hostedRelayStatus = "Off"
        directLANPeerCount = 0
        cloudFallbackPeerCount = 0
        statusMessage = "Stopped"
    }

    public func syncHostedRelayConnection() {
        let custom = localOnly ? "" : settings.customPublicURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !localOnly && settings.hostedJoinEnabled && custom.isEmpty {
            hostedRelay.start(
                baseURL: settings.hostedRelayBaseURL,
                roomId: settings.hostedRoomId,
                roomSecret: settings.hostedRoomSecret,
                hostToken: engine.hostToken
            )
            hostedRelayStatus = hostedRelay.statusText
        } else {
            hostedRelay.stop()
            hostedRelayConnected = false
            hostedRelayStatus = custom.isEmpty ? "Off (Local Wi-Fi)" : "Custom Tunnel"
            directLANPeerCount = 0
            cloudFallbackPeerCount = 0
            refreshURLs()
        }
    }

    public func rotateHostedRoomAndReconnect() {
        settings.rotateHostedRoom()
        syncHostedRelayConnection()
    }

    private func syncHostedRelayState() {
        let prevConnected = hostedRelayConnected
        hostedRelayConnected = hostedRelay.isConnected
        hostedRelayStatus = hostedRelay.statusText
        directLANPeerCount = hostedRelay.directLANPeerCount
        cloudFallbackPeerCount = hostedRelay.cloudFallbackPeerCount
        updateClientCount()
        if prevConnected != hostedRelayConnected || hostedRelayConnected {
            updateEngineURLs()
            if hostedRelayConnected && !prevConnected, let url = hostedRelay.hostedJoinURL {
                engine.log("Hosted HTTPS ready (Direct-LAN WebRTC): \(url)")
            }
            engine.broadcast()
        }
    }

    public func refreshURLs() {
        updateEngineURLs()
        engine.broadcast()
    }

    private func updateEngineURLs() {
        let custom = localOnly ? "" : settings.customPublicURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let token = engine.hostToken

        if !custom.isEmpty {
            engine.joinURL = custom
            engine.httpsJoinURL = custom.hasPrefix("https://") ? custom : nil
            engine.hostRemoteURL = "\(custom)/host?token=\(token)"
            engine.tvWebURL = "\(custom)/tv"
        } else if !localOnly, settings.hostedJoinEnabled, hostedRelay.isConnected, let hostedJoin = hostedRelay.hostedJoinURL {
            engine.joinURL = hostedJoin
            engine.httpsJoinURL = hostedJoin
            engine.hostRemoteURL = hostedRelay.hostedHostRemoteURL ?? "\(hostedJoin)/host?token=\(token)"
            engine.tvWebURL = hostedRelay.hostedTVURL ?? "http://\(lanIP):\(activeHTTPPort)/tv"
        } else if let httpsPort = activeHTTPSPort, tlsEnabled {
            let httpsBase = "https://\(lanIP):\(httpsPort)"
            engine.httpsJoinURL = httpsBase
            engine.joinURL = httpsBase
            engine.hostRemoteURL = "\(httpsBase)/host?token=\(token)"
            engine.tvWebURL = "http://\(lanIP):\(activeHTTPPort)/tv"
        } else {
            engine.httpsJoinURL = nil
            engine.joinURL = "http://\(lanIP):\(activeHTTPPort)"
            engine.hostRemoteURL = "http://\(lanIP):\(activeHTTPPort)/host?token=\(token)"
            engine.tvWebURL = "http://\(lanIP):\(activeHTTPPort)/tv"
        }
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
        if path == "/mcp" || path == "/mcp/" {
            Task { @MainActor in
                let response = await self.mcpHandler.handleHTTPRequest(req)
                conn.sendHTTPResponse(
                    status: response.status,
                    contentType: response.contentType,
                    body: response.body,
                    extraHeaders: response.extraHeaders
                )
            }
            return
        }
        if path == "/icon.png" || path == "/apple-touch-icon.png" || path == "/favicon.ico" {
            let iconURL = PerilResources.url(forResource: "app_icon_180", withExtension: "png")
            if let url = iconURL, let data = try? Data(contentsOf: url) {
                conn.sendHTTPResponse(
                    contentType: "image/png",
                    body: data,
                    extraHeaders: ["Cache-Control": "public, max-age=86400"]
                )
            } else {
                conn.sendHTTPResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Icon not found".utf8))
            }
            return
        }
        if path == "/fraunces.ttf" {
            if let data = Self.frauncesFont {
                conn.sendHTTPResponse(contentType: "font/ttf", body: data)
            } else {
                conn.sendHTTPResponse(status: "404 Not Found", contentType: "text/plain", body: Data())
            }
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
                    let isWAV = data.count >= 4 && String(data: data.prefix(4), encoding: .ascii) == "RIFF"
                    conn.sendHTTPResponse(contentType: isWAV ? "audio/wav" : "audio/mpeg", body: data)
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

    // MARK: - WebSocket / WebRTC Peer Message Handling

    private nonisolated func handleWSOpen(conn: ClientConnection) {
        Task { @MainActor in
            self.handleSessionOpen(conn: conn)
        }
    }

    private func handleSessionOpen(conn: any GameClientSession) {
        updateClientCount()
        let snapshot = engine.makePublicSnapshot()
        let env = ServerEnvelope(type: "state", snapshot: snapshot, playerId: nil, error: nil, lockoutMs: nil, sfx: nil, audioURL: nil)
        if let text = Self.encodeJSON(env) {
            conn.sendWebSocketText(text)
        }
    }

    private nonisolated func handleClose(conn: ClientConnection) {
        _ = connectionStore.remove(id: conn.id)
        let pid = conn.boundPlayerId

        Task { @MainActor in
            self.updateClientCount()
            if let pid {
                if !self.allActiveSessions().contains(where: { $0.boundPlayerId == pid }) {
                    self.engine.markPlayerDisconnected(pid)
                }
            }
        }
    }

    private func handleHostedSessionClose(peer: HostedPeerSession) {
        updateClientCount()
        if let pid = peer.boundPlayerId {
            // Only mark disconnected if this player doesn't have another live session open
            let stillConnected = allActiveSessions().contains { $0.id != peer.id && $0.boundPlayerId == pid }
            if !stillConnected {
                engine.markPlayerDisconnected(pid)
            }
        }
    }

    private nonisolated func handleWSText(conn: any GameClientSession, text: String) {
        guard let data = text.data(using: .utf8),
              let msg = try? JSONDecoder().decode(ClientMessage.self, from: data) else {
            return
        }

        Task { @MainActor in
            let playerID = conn.boundPlayerId
            switch msg.type {
            case "fetch_asset":
                self.handleFetchAsset(conn: conn, reqId: msg.reqId ?? "", path: msg.path ?? "")

            case "tv_subscribe":
                conn.isTVClient = true
                let env = ServerEnvelope(type: "state", snapshot: self.tvSnapshot(self.engine.makePublicSnapshot()))
                if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }

            case "host_subscribe":
                let token = (msg.hostToken ?? msg.roomCode)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !token.isEmpty, token == self.engine.hostToken else {
                    let errEnv = ServerEnvelope(type: "error", error: "Invalid Host Remote link — scan the Remote QR code from the Mac toolbar.")
                    if let json = Self.encodeJSON(errEnv) { conn.sendWebSocketText(json) }
                    return
                }
                conn.isHostClient = true
                let env = ServerEnvelope(type: "host_authed", snapshot: self.snapshot(for: conn))
                if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
                self.sendHostBoardsState(to: conn)
                self.sendHostAirPlayState(to: conn)

            case "host_action":
                guard conn.isHostClient else {
                    let errEnv = ServerEnvelope(type: "error", error: "Host Remote session not authenticated.")
                    if let json = Self.encodeJSON(errEnv) { conn.sendWebSocketText(json) }
                    return
                }
                switch msg.action ?? "" {
                case "open_group_lobby":
                    let series = self.boardStore?.seriesBoards(for: self.engine.selectedBoard) ?? []
                    self.engine.enableGroupStart(games: max(1, min(3, series.count)), linkedBoards: series)
                case "start_game":
                    if let store = self.boardStore {
                        let series = store.seriesBoards(for: self.engine.selectedBoard)
                        if series.count >= 2 {
                            self.engine.startGame(tournamentGames: min(3, series.count), linkedBoards: series)
                        } else {
                            self.engine.startGame()
                        }
                    } else {
                        self.engine.startGame()
                    }
                case "start_next_tournament_game":
                    self.engine.startNextTournamentGame()
                case "end_game_results":
                    self.engine.finishGame()
                case "return_to_lobby":
                    self.engine.resetToLobby(keepPlayers: true)
                case "list_boards":
                    self.sendHostBoardsState(to: conn)
                case "select_board":
                    if let bid = msg.boardId,
                       let store = self.boardStore,
                       let found = store.boards.first(where: { $0.id == bid }) {
                        if self.engine.phase == .gameOver {
                            self.engine.resetToLobby(keepPlayers: true)
                        }
                        self.engine.selectBoard(found)
                        self.broadcastHostBoardsState()
                    }
                case "deal_offline_board":
                    if let store = self.boardStore, let dealt = try? store.dealOfflineBoard() {
                        if self.engine.phase == .gameOver {
                            self.engine.resetToLobby(keepPlayers: true)
                        }
                        self.engine.selectBoard(dealt)
                        self.hostBoardGenStatus = "Dealt offline board: \(dealt.title)"
                        self.broadcastHostBoardsState()
                    }
                case "generate_board_voice", "generate_board_prompt":
                    self.handleHostBoardGeneration(msg: msg)
                case "cancel_board_gen":
                    self.hostBoardGenTask?.cancel()
                    self.hostBoardGenTask = nil
                    self.hostBoardGenRunning = false
                    self.hostBoardGenStatus = "Board generation cancelled."
                    self.broadcastHostBoardsState()
                case "toggle_pause":
                    self.engine.togglePause()
                case "resume_saved_game":
                    self.engine.resumeSavedSession()
                case "discard_saved_game":
                    self.engine.discardSavedSession()
                case "save_game":
                    _ = self.engine.saveGameToSlot(name: msg.saveName)
                case "save_and_lobby":
                    _ = self.engine.saveAndReturnToLobby(name: msg.saveName)
                case "load_saved_game":
                    if let slotId = msg.saveSlotId {
                        self.engine.loadSavedGameSlot(id: slotId)
                    }
                case "delete_saved_game":
                    if let slotId = msg.saveSlotId {
                        self.engine.deleteSavedGameSlot(id: slotId)
                    }
                case "skip_intro":
                    self.engine.skipRoundIntro()
                case "open_buzzers":
                    self.engine.hostForceOpenBuzzers()
                case "retry_last_answer":
                    self.engine.hostRetryLastAnswer(playerId: msg.playerId)
                case "decide_ruling_challenge":
                    if let id = msg.reqId.flatMap(UUID.init(uuidString:)), let mode = msg.mode,
                       ["credit", "keep"].contains(mode) {
                        self.engine.decideRulingChallenge(id: id, accept: mode == "credit")
                    }
                case "override_accept":
                    self.engine.hostOverrideLastVerdict(accept: true, playerId: msg.playerId)
                case "override_reject":
                    self.engine.hostOverrideLastVerdict(accept: false, playerId: msg.playerId)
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
                case "add_ai_player":
                    let diff = AIPlayerDifficulty(rawValue: (msg.difficulty ?? "club").lowercased()) ?? .club
                    let aiProv = msg.aiProvider.flatMap { LLMProviderKind(rawValue: $0) }
                    _ = self.engine.addAIPlayer(
                        difficulty: diff,
                        name: msg.name,
                        occupation: msg.occupation,
                        llmProvider: aiProv,
                        llmModel: msg.aiModel
                    )
                case "fill_ai_players":
                    let diff = AIPlayerDifficulty(rawValue: (msg.difficulty ?? "club").lowercased()) ?? .club
                    _ = self.engine.fillWithAIPlayers(targetCount: 3, difficulty: diff)
                case "all_ai_exhibition":
                    let diff = AIPlayerDifficulty(rawValue: (msg.difficulty ?? "club").lowercased()) ?? .club
                    _ = self.engine.setUpAllAIExhibition(count: 3, difficulty: diff)
                case "remove_player":
                    if let pid = msg.playerId {
                        self.engine.removePlayer(pid)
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
                case "airplay_refresh":
                    self.tvManager?.refreshScreens()
                    self.audioOutput?.refreshDevices()
                    self.broadcastHostAirPlayState()
                case "airplay_set_display":
                    if let tv = self.tvManager {
                        if msg.windowed == true {
                            tv.openWindowedOnMainScreen(engine: self.engine)
                        } else if let did = msg.displayId, did != 0 {
                            let matchedScreen = tv.availableScreens.first(where: { $0.displayID == did })
                            tv.openTVWindow(
                                engine: self.engine,
                                onScreenIndex: matchedScreen?.id,
                                onDisplayID: did,
                                enterFullScreen: true
                            )
                            if let screen = matchedScreen, !screen.isMain,
                               let audio = self.audioOutput,
                               let matchingAudio = audio.matchingAudioDevice(forScreenName: screen.shortName),
                               matchingAudio.id != audio.defaultOutputDeviceID {
                                _ = audio.selectOutputDevice(matchingAudio.id)
                            }
                        } else {
                            tv.openTVWindow(engine: self.engine)
                        }
                        self.broadcastHostAirPlayState()
                    }
                case "airplay_close_tv":
                    self.tvManager?.closeTVWindow()
                    self.broadcastHostAirPlayState()
                case "airplay_set_audio":
                    if let audio = self.audioOutput, let devId = msg.audioDeviceId {
                        _ = audio.selectOutputDevice(devId)
                        self.broadcastHostAirPlayState()
                    }
                case "peek_answer":
                    let ans = self.engine.hostSecretAnswerText() ?? "No active clue."
                    let env = ServerEnvelope(type: "host_answer", secretAnswer: ans, reqId: msg.reqId)
                    if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
                default:
                    break
                }

            case "join":
                let name = String((msg.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
                let seat = self.engine.player(id: msg.playerId).flatMap { $0.isAI ? nil : $0 }
                    ?? self.engine.players.first { !$0.isAI && $0.name.caseInsensitiveCompare(name) == .orderedSame }
                if let seat, conn.boundPlayerId != seat.id,
                   !self.engine.canClaimSeat(seat.id, token: msg.seatToken) {
                    let env = ServerEnvelope(type: "error", error: "That podium is already claimed. Reopen it on the original device or choose another name.")
                    if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
                    return
                }
                let result = self.engine.registerOrReconnectPlayer(
                    existingId: seat?.id,
                    name: name,
                    colorHex: msg.colorHex,
                    signatureDataURL: msg.signatureDataURL,
                    spokenName: msg.spokenName,
                    occupation: msg.occupation,
                    fromPodium: true
                )
                switch result {
                case .success(let player):
                    conn.boundPlayerId = player.id
                    let token = self.engine.seatToken(for: player.id)
                    let joinedEnv = ServerEnvelope(type: "joined", snapshot: self.snapshot(for: conn), playerId: player.id, seatToken: token)
                    if let json = Self.encodeJSON(joinedEnv) { conn.sendWebSocketText(json) }
                case .failure(let err):
                    let errEnv = ServerEnvelope(type: "error", snapshot: nil, playerId: nil, error: err.localizedDescription, lockoutMs: nil, sfx: nil, audioURL: nil)
                    if let json = Self.encodeJSON(errEnv) { conn.sendWebSocketText(json) }
                }

            case "begin_ruling_challenge", "submit_ruling_challenge", "vote_ruling_challenge", "withdraw_ruling_challenge":
                guard let pid = conn.boundPlayerId, let id = msg.reqId.flatMap(UUID.init(uuidString:)) else { return }
                switch msg.type {
                case "begin_ruling_challenge":
                    self.engine.beginRulingChallenge(id: id, playerId: pid)
                case "submit_ruling_challenge":
                    self.engine.submitRulingChallenge(id: id, playerId: pid, wording: msg.text)
                case "vote_ruling_challenge":
                    if let mode = msg.mode, ["credit", "keep"].contains(mode) {
                        self.engine.voteOnRulingChallenge(id: id, playerId: pid, approve: mode == "credit")
                    }
                default:
                    self.engine.withdrawRulingChallenge(id: id, playerId: pid)
                }

            case "set_group_ready":
                if let pid = conn.boundPlayerId, let id = msg.reqId.flatMap(UUID.init(uuidString:)),
                   let mode = msg.mode, ["ready", "unready"].contains(mode) {
                    self.engine.setGroupReady(playerId: pid, roomID: id, ready: mode == "ready")
                }

            case "leave_group_series":
                if let pid = conn.boundPlayerId, let id = msg.reqId.flatMap(UUID.init(uuidString:)) {
                    self.engine.leaveGroupSeries(playerId: pid, roomID: id)
                }

            case "pass_group_pick":
                if let pid = conn.boundPlayerId, let token = msg.reqId.flatMap(UUID.init(uuidString:)) {
                    self.engine.passGroupPick(playerId: pid, token: token)
                }

            case "set_spoken_name":
                if let pid = playerID {
                    self.engine.setPlayerSpokenName(playerId: pid, spokenName: msg.spokenName)
                }

            case "set_occupation":
                if let pid = playerID {
                    self.engine.setPlayerOccupation(playerId: pid, occupation: msg.occupation)
                }

            case "test_name_pronunciation":
                let pid = playerID
                let display = msg.name ?? (pid.flatMap { self.engine.player(id: $0)?.name }) ?? ""
                self.engine.testPlayerSpokenName(displayName: display, spokenName: msg.spokenName)

            case "teach_name_pronunciation":
                let pid = playerID
                let display = msg.name ?? (pid.flatMap { self.engine.player(id: $0)?.name }) ?? ""
                let audio = msg.audioBase64.flatMap { Data(base64Encoded: $0) }
                let mime = msg.audioMimeType ?? "audio/wav"
                let hint = msg.text ?? msg.textAnswer
                Task { @MainActor in
                    let resolution = await self.engine.teachPlayerNamePronunciation(
                        playerId: pid,
                        displayName: display,
                        audioData: audio,
                        mimeType: mime,
                        transcriptHint: hint
                    )
                    let env = ServerEnvelope(
                        type: "name_pronunciation_result",
                        snapshot: self.engine.makePublicSnapshot(),
                        playerId: pid,
                        spokenName: resolution.spokenName,
                        heardText: resolution.heardText
                    )
                    if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
                }

            case "buzz":
                if let pid = conn.boundPlayerId {
                    self.engine.handleBuzz(playerId: pid)
                }

            case "mic_activity":
                if let pid = conn.boundPlayerId {
                    self.engine.noteMicActivity(playerId: pid)
                }

            case "select_clue":
                if let pid = playerID,
                   let cIdx = msg.categoryIndex,
                   let qIdx = msg.clueIndex {
                    self.engine.selectClue(categoryIndex: cIdx, clueIndex: qIdx, byPlayerId: pid)
                }

            case "live_transcript":
                if let pid = conn.boundPlayerId {
                    self.engine.handleLiveTranscript(
                        playerId: pid,
                        text: msg.text ?? msg.textAnswer ?? "",
                        mode: msg.mode
                    )
                }

            case "live_audio_preview":
                if let pid = conn.boundPlayerId,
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
                if let pid = playerID {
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
                if let pid = playerID, let w = msg.wager {
                    self.engine.submitDailyDoubleWager(playerId: pid, wager: w)
                }

            case "submit_wager_voice":
                if let pid = playerID {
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
                if let pid = conn.boundPlayerId {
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
                if let pid = playerID, let w = msg.wager {
                    self.engine.submitFinalWager(playerId: pid, wager: w)
                }

            case "submit_final_answer":
                if let pid = playerID {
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

    // MARK: - In-Band Media / Audio / QR Fetch (for Direct-LAN WebRTC Hosted Clients)

    private func handleFetchAsset(conn: any GameClientSession, reqId: String, path: String) {
        guard !reqId.isEmpty else { return }
        if path == "/fraunces.ttf", let data = Self.frauncesFont {
            let env = ServerEnvelope(type: "asset_response", reqId: reqId, mimeType: "font/ttf", dataBase64: data.base64EncodedString())
            if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
            return
        }
        if path == "/qr.png" {
            let png = NetworkUtils.makeQRCodePNG(from: engine.joinURL, scale: 12) ?? Data()
            let env = ServerEnvelope(type: "asset_response", reqId: reqId, mimeType: "image/png", dataBase64: png.base64EncodedString())
            if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
            return
        }
        if path.hasPrefix("/audio/") && path.hasSuffix(".mp3") {
            let clipId = String(path.dropFirst("/audio/".count).dropLast(".mp3".count))
            if let data = engine.hostAudio.clipData(forId: clipId) {
                let isWAV = data.count >= 4 && String(data: data.prefix(4), encoding: .ascii) == "RIFF"
                let env = ServerEnvelope(type: "asset_response", reqId: reqId, mimeType: isWAV ? "audio/wav" : "audio/mpeg", dataBase64: data.base64EncodedString())
                if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
            } else {
                let env = ServerEnvelope(type: "asset_response", error: "Audio clip expired", reqId: reqId)
                if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
            }
            return
        }
        if path.hasPrefix("/media/") {
            let filename = String(path.dropFirst("/media/".count))
            if let media = engine.clueMedia.cachedData(for: filename) {
                let env = ServerEnvelope(type: "asset_response", reqId: reqId, mimeType: media.mimeType, dataBase64: media.data.base64EncodedString())
                if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
            } else {
                let env = ServerEnvelope(type: "asset_response", error: "Media not found", reqId: reqId)
                if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
            }
            return
        }
        let env = ServerEnvelope(type: "asset_response", error: "Unknown asset path", reqId: reqId)
        if let json = Self.encodeJSON(env) { conn.sendWebSocketText(json) }
    }

    // MARK: - Broadcasting

    private func allActiveSessions() -> [any GameClientSession] {
        var list: [any GameClientSession] = connectionStore.webSocketConnections()
        list.append(contentsOf: hostedRelay.activePeerSessions)
        return list
    }

    private func snapshot(for client: any GameClientSession) -> PublicGameSnapshot {
        var state = engine.makePublicSnapshot()
        if client.isTVClient { return tvSnapshot(state) }
        if let playerId = client.boundPlayerId, !client.isHostClient {
            engine.applyPrivateCaptions(to: &state, for: playerId)
        }
        state.rulingChallenges = engine.rulingReviews(playerId: client.boundPlayerId, host: client.isHostClient)
        return state
    }

    private func tvSnapshot(_ snapshot: PublicGameSnapshot) -> PublicGameSnapshot {
        var tv = snapshot
        for index in tv.players.indices {
            tv.players[index].signatureDataURL = StageSignature.artwork(for: tv.players[index].signatureDataURL)?.dataURL
        }
        return tv
    }

    private func broadcastSnapshot(_ snapshot: PublicGameSnapshot, sfx: String?, audioURL: String?) {
        let env = ServerEnvelope(type: "state", snapshot: snapshot, sfx: sfx, audioURL: audioURL)
        guard let text = Self.encodeJSON(env) else { return }

        var tvText: String?
        for client in allActiveSessions() {
            if client.isTVClient {
                if tvText == nil {
                    tvText = Self.encodeJSON(ServerEnvelope(type: "state", snapshot: tvSnapshot(snapshot), sfx: sfx, audioURL: audioURL))
                }
                if let tvText { client.sendWebSocketText(tvText) }
            } else if client.boundPlayerId != nil || client.isHostClient {
                var state = snapshot
                if let playerId = client.boundPlayerId, !client.isHostClient {
                    engine.applyPrivateCaptions(to: &state, for: playerId)
                }
                state.rulingChallenges = engine.rulingReviews(playerId: client.boundPlayerId, host: client.isHostClient)
                let personalized = ServerEnvelope(type: "state", snapshot: state, sfx: sfx, audioURL: audioURL)
                if let json = Self.encodeJSON(personalized) { client.sendWebSocketText(json) }
            } else {
                client.sendWebSocketText(text)
            }
        }
    }

    private func makeHostBoardsEnvelope(error: String? = nil) -> ServerEnvelope {
        let summaries = (boardStore?.boards ?? [engine.selectedBoard]).map { PublicBoardSummary(from: $0) }
        let aiModels = settings.availableAIModelOptions().map {
            PublicAIModelOption(provider: $0.provider.rawValue, model: $0.model, label: $0.label)
        }
        return ServerEnvelope(
            type: "host_boards",
            error: error,
            boards: summaries,
            selectedBoardId: engine.selectedBoard.id,
            hasConfiguredLLM: settings.hasConfiguredBoardWriterLLM,
            boardGenRunning: hostBoardGenRunning,
            boardGenStatus: hostBoardGenStatus,
            boardGenTranscript: hostBoardGenTranscript,
            boardGenModelWarning: settings.smallModelBoardWarning,
            availableAIModels: aiModels
        )
    }

    private func sendHostBoardsState(to conn: any GameClientSession, error: String? = nil) {
        if let json = Self.encodeJSON(makeHostBoardsEnvelope(error: error)) {
            conn.sendWebSocketText(json)
        }
    }

    private func broadcastHostBoardsState(error: String? = nil) {
        guard let json = Self.encodeJSON(makeHostBoardsEnvelope(error: error)) else { return }
        for conn in allActiveSessions() where conn.isHostClient {
            conn.sendWebSocketText(json)
        }
    }

    private func makeHostAirPlayEnvelope() -> ServerEnvelope {
        let displays: [HostDisplayInfo] = (tvManager?.availableScreens ?? []).map { s in
            HostDisplayInfo(
                displayId: s.displayID,
                name: s.name,
                shortName: s.shortName,
                isMain: s.isMain,
                isActive: (tvManager?.isTVWindowOpen == true && tvManager?.activeDisplayID == s.displayID)
            )
        }
        let outputs: [HostAudioDeviceInfo] = (audioOutput?.outputDevices ?? []).map { d in
            HostAudioDeviceInfo(
                deviceId: d.id,
                name: d.name,
                isAirPlay: d.isAirPlay,
                isHDMI: d.isHDMI,
                isCurrent: d.id == audioOutput?.defaultOutputDeviceID
            )
        }
        return ServerEnvelope(
            type: "host_airplay",
            tvWindowOpen: tvManager?.isTVWindowOpen ?? false,
            tvDisplays: displays,
            audioOutputs: outputs
        )
    }

    private func sendHostAirPlayState(to conn: any GameClientSession) {
        guard tvManager != nil || audioOutput != nil else { return }
        if let json = Self.encodeJSON(makeHostAirPlayEnvelope()) {
            conn.sendWebSocketText(json)
        }
    }

    public func broadcastHostAirPlayState() {
        guard tvManager != nil || audioOutput != nil else { return }
        guard let json = Self.encodeJSON(makeHostAirPlayEnvelope()) else { return }
        for conn in allActiveSessions() where conn.isHostClient {
            conn.sendWebSocketText(json)
        }
    }

    private func handleHostBoardGeneration(msg: ClientMessage) {
        guard let store = boardStore else {
            broadcastHostBoardsState(error: "Board store unavailable.")
            return
        }
        guard !hostBoardGenRunning else { return }

        hostBoardGenTask?.cancel()
        hostBoardGenRunning = true
        hostBoardGenTranscript = nil

        let audioData = msg.audioBase64.flatMap { Data(base64Encoded: $0) }
        let audioMime = msg.audioMimeType ?? "audio/wav"
        let typedPrompt = (msg.prompt ?? msg.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedMode = msg.mode.flatMap { BoardGenerationMode(rawValue: $0) }
        let requestedDifficulty = msg.difficulty
        let requestedSeriesCount = msg.seriesCount
        let requestedRandom = msg.trulyRandom ?? false

        hostBoardGenStatus = (audioData != nil && typedPrompt.isEmpty)
            ? "🎙️ Transcribing your voice board prompt..."
            : "✨ Preparing custom board..."
        broadcastHostBoardsState()

        let sttCfg = engine.currentSTTConfig()
        let llmCfg: LLMConfig? = settings.makeBoardWriterLLMConfig()
        let generator = self.boardGenerator

        hostBoardGenTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.hostBoardGenRunning = false
                self.hostBoardGenTask = nil
            }

            var rawPrompt = typedPrompt
            if rawPrompt.isEmpty, let audio = audioData, !audio.isEmpty {
                do {
                    rawPrompt = try await self.engine.sttService.transcribe(
                        audioData: audio,
                        mimeType: audioMime,
                        hintPhrases: ["Peril", "Jeopardy", "Champion of Champions", "truly random", "trilogy", "2-game", "3-game", "hybrid", "offline", "casual", "classic", "tournament"],
                        config: sttCfg,
                        costTitle: "Board prompt transcription"
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                } catch {
                    self.hostBoardGenStatus = nil
                    self.broadcastHostBoardsState(error: "Could not transcribe voice prompt: \(error.localizedDescription)")
                    return
                }
            }

            guard !Task.isCancelled else { return }

            let parsed = VoiceBoardPromptParser.parse(rawPrompt)
            if !parsed.rawTranscript.isEmpty {
                self.hostBoardGenTranscript = parsed.rawTranscript
            }

            let effectiveRandom = requestedRandom || parsed.trulyRandom
            let effectiveTheme = effectiveRandom ? "" : parsed.theme
            let effectiveDifficulty = parsed.difficulty ?? requestedDifficulty ?? "Classic"
            let effectiveSeriesCount = max(1, min(3, parsed.seriesGameCount ?? requestedSeriesCount ?? 1))
            var effectiveMode = parsed.mode ?? requestedMode ?? (llmCfg != nil ? .hybridCurated : .bankOnly)
            if effectiveMode != .bankOnly && llmCfg == nil {
                effectiveMode = .bankOnly
            }

            if !effectiveRandom && effectiveTheme.isEmpty && audioData != nil {
                self.hostBoardGenStatus = nil
                self.broadcastHostBoardsState(error: "Didn't hear a board theme — try speaking again or type a theme below.")
                return
            }

            let label = effectiveRandom ? "Truly Random" : (effectiveTheme.isEmpty ? "General Knowledge" : effectiveTheme)
            self.hostBoardGenStatus = effectiveSeriesCount > 1
                ? "✨ Building \(effectiveSeriesCount)-game series: \"\(label)\" (\(effectiveDifficulty))..."
                : "✨ Building 61-clue board: \"\(label)\" (\(effectiveDifficulty))..."
            self.broadcastHostBoardsState()

            let candidateLimit = effectiveSeriesCount > 1 ? max(360, effectiveSeriesCount * 160) : 190
            let candidates = store.questionBank.candidateSnapshot(
                forTheme: effectiveTheme,
                difficulty: effectiveDifficulty,
                limit: candidateLimit,
                trulyRandom: effectiveRandom
            )

            do {
                if effectiveSeriesCount > 1 {
                    let boards = try await generator.generateTournamentSeries(
                        gameCount: effectiveSeriesCount,
                        theme: effectiveTheme,
                        difficulty: effectiveDifficulty,
                        extraInstructions: "",
                        mode: effectiveMode,
                        trulyRandom: effectiveRandom,
                        bankCandidates: candidates,
                        recentClues: store.questionBank.recentlyPlayedClues,
                        hostProfile: self.settings.activeHostProfile,
                        config: llmCfg
                    ) { status in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.hostBoardGenStatus = status
                            self.broadcastHostBoardsState()
                        }
                    }
                    guard !Task.isCancelled else { return }
                    for b in boards {
                        try? store.saveCustomBoard(b)
                    }
                    if let first = boards.first {
                        if self.engine.phase == .gameOver {
                            self.engine.resetToLobby(keepPlayers: true)
                        }
                        self.engine.selectBoard(first)
                        self.hostBoardGenStatus = "✅ Ready! Queued \(boards.count)-game series: \(first.seriesTitle ?? first.title)"
                    }
                } else {
                    let board = try await generator.generateBoard(
                        theme: effectiveTheme,
                        difficulty: effectiveDifficulty,
                        extraInstructions: "",
                        mode: effectiveMode,
                        trulyRandom: effectiveRandom,
                        bankCandidates: candidates,
                        recentClues: store.questionBank.recentlyPlayedClues,
                        hostProfile: self.settings.activeHostProfile,
                        config: llmCfg
                    ) { status in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.hostBoardGenStatus = status
                            self.broadcastHostBoardsState()
                        }
                    }
                    guard !Task.isCancelled else { return }
                    try? store.saveCustomBoard(board)
                    if self.engine.phase == .gameOver {
                        self.engine.resetToLobby(keepPlayers: true)
                    }
                    self.engine.selectBoard(board)
                    self.hostBoardGenStatus = "✅ Ready! Loaded \"\(board.title)\" — tap Start Game!"
                }
                self.hostBoardGenRunning = false
                self.broadcastHostBoardsState()
            } catch {
                guard !Task.isCancelled else { return }
                self.hostBoardGenStatus = nil
                self.broadcastHostBoardsState(error: error.localizedDescription)
            }
        }
    }

    private func sendLockoutNotice(toPlayerId playerId: String, lockoutMs: Int) {
        let env = ServerEnvelope(type: "lockout", snapshot: nil, playerId: playerId, error: nil, lockoutMs: lockoutMs, sfx: nil, audioURL: nil)
        guard let text = Self.encodeJSON(env) else { return }

        let targets = allActiveSessions().filter { $0.boundPlayerId == playerId }

        for client in targets {
            client.sendWebSocketText(text)
        }
    }

    private func updateClientCount() {
        connectedClientCount = allActiveSessions().count
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
