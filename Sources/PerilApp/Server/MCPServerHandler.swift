import Foundation

/// HTTP response envelope produced by `MCPServerHandler`.
public struct MCPHTTPResponse: Sendable {
    public let status: String
    public let contentType: String
    public let body: Data
    public let extraHeaders: [String: String]

    public init(
        status: String = "200 OK",
        contentType: String = "application/json; charset=utf-8",
        body: Data,
        extraHeaders: [String: String] = [:]
    ) {
        self.status = status
        self.contentType = contentType
        self.body = body
        self.extraHeaders = extraHeaders
    }
}

/// Local Streamable HTTP Model Context Protocol (MCP 2025-03-26) server handler embedded inside PERIL!.
/// Strictly loopback-only (`127.0.0.1` / `::1`), opt-in (`settings.mcpServerEnabled`), and bearer-token authenticated.
/// Allows AI coding agents (Antigravity, Claude Code, Cursor, Codex, etc.) to design 61-clue boards,
/// configure host personas/voices/rules, and puppeteer or co-host live games.
@MainActor
public final class MCPServerHandler {
    public static let protocolVersion = "2025-03-26"
    public static let serverName = "peril-local-mcp"
    public static let serverVersion = "1.2.0"

    private let engine: GameEngine
    private let settings: SettingsStore
    private let boardStore: BoardStore?
    private let tvManager: TVWindowManager?
    private let boardGenerator = BoardGeneratorService()

    public init(
        engine: GameEngine,
        settings: SettingsStore,
        boardStore: BoardStore? = nil,
        tvManager: TVWindowManager? = nil
    ) {
        self.engine = engine
        self.settings = settings
        self.boardStore = boardStore
        self.tvManager = tvManager
    }

    // MARK: - HTTP Entry Point

    public func handleHTTPRequest(_ req: ClientConnection.HTTPRequest) async -> MCPHTTPResponse {
        // 1. Strict loopback enforcement — never allow remote LAN or Cloudflare relay clients to touch MCP!
        guard req.isLoopbackPeer else {
            return errorHTTP(status: "403 Forbidden", message: "PERIL! Local MCP only accepts connections from localhost (127.0.0.1 / ::1).")
        }

        // 2. Opt-in toggle check
        guard settings.mcpServerEnabled else {
            return errorHTTP(status: "403 Forbidden", message: "Local MCP Server is disabled. Enable it in PERIL! → Settings → Network & Casting → Local MCP Server.")
        }

        // 3. CORS preflight
        let corsHeaders: [String: String] = [
            "Access-Control-Allow-Methods": "POST, OPTIONS",
            "Access-Control-Allow-Headers": "Content-Type, Authorization, Accept, Mcp-Session-Id"
        ]
        if req.method.uppercased() == "OPTIONS" {
            return MCPHTTPResponse(status: "204 No Content", contentType: "text/plain", body: Data(), extraHeaders: corsHeaders)
        }

        // 4. Bearer token authentication (Authorization: Bearer <token> OR ?token=<token>)
        let providedToken: String? = {
            if let auth = req.headers["authorization"] {
                let trimmed = auth.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.lowercased().hasPrefix("bearer ") {
                    return String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return req.queryItems["token"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        }()

        guard let providedToken, !providedToken.isEmpty, providedToken == settings.mcpAuthToken else {
            return MCPHTTPResponse(
                status: "401 Unauthorized",
                contentType: "application/json; charset=utf-8",
                body: jsonData(["error": "Invalid or missing MCP bearer token. Copy the token from PERIL! → Settings → Network & Casting."]),
                extraHeaders: corsHeaders.merging(["WWW-Authenticate": "Bearer realm=\"peril-mcp\""]) { _, new in new }
            )
        }

        // 5. Streamable HTTP transport: POST for JSON-RPC messages; GET returns 405 (no server-initiated SSE stream)
        let method = req.method.uppercased()
        if method == "GET" {
            return MCPHTTPResponse(
                status: "405 Method Not Allowed",
                contentType: "application/json; charset=utf-8",
                body: jsonData(["error": "Use HTTP POST with JSON-RPC 2.0 payloads for Streamable HTTP MCP."]),
                extraHeaders: corsHeaders.merging(["Allow": "POST, OPTIONS"]) { _, new in new }
            )
        }
        guard method == "POST" else {
            return MCPHTTPResponse(
                status: "405 Method Not Allowed",
                contentType: "application/json; charset=utf-8",
                body: jsonData(["error": "Unsupported HTTP method \(method). Use POST."]),
                extraHeaders: corsHeaders.merging(["Allow": "POST, OPTIONS"]) { _, new in new }
            )
        }

        guard !req.body.isEmpty,
              let jsonObj = try? JSONSerialization.jsonObject(with: req.body) else {
            return MCPHTTPResponse(
                status: "400 Bad Request",
                body: jsonData(jsonRPCError(id: NSNull(), code: -32700, message: "Parse error: expected valid JSON-RPC 2.0 body.")),
                extraHeaders: corsHeaders
            )
        }

        // Support both single JSON-RPC object and JSON-RPC batch array
        if let batch = jsonObj as? [[String: Any]] {
            var responses: [[String: Any]] = []
            for item in batch {
                if let resp = await handleJSONRPCMessage(item) {
                    responses.append(resp)
                }
            }
            if responses.isEmpty {
                return MCPHTTPResponse(status: "202 Accepted", contentType: "application/json; charset=utf-8", body: Data(), extraHeaders: corsHeaders)
            }
            return MCPHTTPResponse(status: "200 OK", body: jsonData(responses), extraHeaders: corsHeaders)
        }

        guard let msg = jsonObj as? [String: Any] else {
            return MCPHTTPResponse(
                status: "400 Bad Request",
                body: jsonData(jsonRPCError(id: NSNull(), code: -32600, message: "Invalid Request: expected JSON object.")),
                extraHeaders: corsHeaders
            )
        }

        if let resp = await handleJSONRPCMessage(msg) {
            return MCPHTTPResponse(status: "200 OK", body: jsonData(resp), extraHeaders: corsHeaders)
        } else {
            return MCPHTTPResponse(status: "202 Accepted", contentType: "application/json; charset=utf-8", body: Data(), extraHeaders: corsHeaders)
        }
    }

    // MARK: - JSON-RPC 2.0 Router

    private func handleJSONRPCMessage(_ msg: [String: Any]) async -> [String: Any]? {
        let id = msg["id"]
        let isNotification = (id == nil || id is NSNull)
        guard let method = msg["method"] as? String else {
            return isNotification ? nil : jsonRPCError(id: id ?? NSNull(), code: -32600, message: "Missing 'method' field.")
        }
        let params = msg["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let result: [String: Any] = [
                "protocolVersion": Self.protocolVersion,
                "capabilities": [
                    "tools": ["listChanged": false],
                    "resources": ["subscribe": false, "listChanged": false]
                ],
                "serverInfo": [
                    "name": Self.serverName,
                    "version": Self.serverVersion
                ],
                "instructions": """
                PERIL! Local MCP controls the live macOS Jeopardy!-style trivia app.
                Use board tools (list_boards, get_board, create_board, edit_clue, generate_board, deal_offline_board, select_board) to design custom 61-clue episodes (6x5 Single Peril $200-$1000, 6x5 Double Peril $400-$2000, plus Final Peril).
                Use get_settings / update_settings / compile_host_prompt to configure host personality, voices, timers, strictness, and AI models (API keys are never exposed).
                Use get_game_state, add_player, add_ai_player, setup_all_ai_exhibition, start_game, select_clue, director_action, contestant_action, judge_override, host_say, and save_and_load_games to run, co-host, or puppeteer live matches.
                """
            ]
            return isNotification ? nil : jsonRPCResult(id: id!, result: result)

        case "notifications/initialized", "notifications/cancelled":
            return nil

        case "ping":
            return isNotification ? nil : jsonRPCResult(id: id!, result: [:])

        case "tools/list":
            return isNotification ? nil : jsonRPCResult(id: id!, result: ["tools": Self.toolDefinitions])

        case "tools/call":
            guard let toolName = params["name"] as? String else {
                return isNotification ? nil : jsonRPCError(id: id!, code: -32602, message: "Missing tool 'name'.")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let (payload, isError) = await dispatchToolCall(name: toolName, args: args)
            let text = Self.prettyJSONString(payload)
            let result: [String: Any] = [
                "content": [
                    ["type": "text", "text": text]
                ],
                "isError": isError
            ]
            return isNotification ? nil : jsonRPCResult(id: id!, result: result)

        case "resources/list":
            let resources: [[String: Any]] = [
                [
                    "uri": "peril://state",
                    "name": "Live Game State",
                    "description": "Current PERIL! phase, round, board grid, players, scores, active clue, and recent event log.",
                    "mimeType": "application/json"
                ],
                [
                    "uri": "peril://boards",
                    "name": "Available Game Boards",
                    "description": "Summary list of all bundled and custom 61-clue trivia boards.",
                    "mimeType": "application/json"
                ],
                [
                    "uri": "peril://settings",
                    "name": "App Settings (Redacted)",
                    "description": "Host persona, voice engine, game rules, and configured AI models (all API keys redacted).",
                    "mimeType": "application/json"
                ]
            ]
            return isNotification ? nil : jsonRPCResult(id: id!, result: ["resources": resources])

        case "resources/read":
            guard let uri = params["uri"] as? String else {
                return isNotification ? nil : jsonRPCError(id: id!, code: -32602, message: "Missing resource 'uri'.")
            }
            let contentObj: Any
            switch uri {
            case "peril://state":
                contentObj = buildGameStatePayload(includeSecretAnswer: true)
            case "peril://boards":
                contentObj = buildBoardListPayload()
            case "peril://settings":
                contentObj = buildRedactedSettingsPayload()
            default:
                return isNotification ? nil : jsonRPCError(id: id!, code: -32002, message: "Unknown resource URI: \(uri)")
            }
            let result: [String: Any] = [
                "contents": [
                    [
                        "uri": uri,
                        "mimeType": "application/json",
                        "text": Self.prettyJSONString(contentObj)
                    ]
                ]
            ]
            return isNotification ? nil : jsonRPCResult(id: id!, result: result)

        default:
            return isNotification ? nil : jsonRPCError(id: id!, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Tool Dispatch

    private func dispatchToolCall(name: String, args: [String: Any]) async -> (Any, Bool) {
        switch name {
        // --- Boards & Game Design ---
        case "list_boards":
            return (buildBoardListPayload(), false)

        case "get_board":
            let boardId = args["board_id"] as? String
            let board: GameBoard?
            if let boardId, !boardId.isEmpty {
                board = allBoards().first(where: { $0.id == boardId })
            } else {
                board = engine.selectedBoard
            }
            guard let board else {
                return (["error": "Board not found."], true)
            }
            return (encodeToJSONObject(board), false)

        case "select_board":
            guard let boardId = args["board_id"] as? String,
                  let target = allBoards().first(where: { $0.id == boardId }) else {
                return (["error": "Board not found. Call list_boards to see valid board_id values."], true)
            }
            engine.selectBoard(target)
            return ([
                "selected": true,
                "board_id": target.id,
                "title": target.title
            ], false)

        case "create_board":
            return handleCreateBoard(args: args)

        case "edit_clue":
            return handleEditClue(args: args)

        case "deal_offline_board":
            guard let boardStore else {
                return (["error": "BoardStore is unavailable."], true)
            }
            let theme = (args["theme"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let selectNow = (args["select_immediately"] as? Bool) ?? true
            do {
                let dealt = try boardStore.dealOfflineBoard(theme: (theme?.isEmpty == false) ? theme : nil)
                if selectNow { engine.selectBoard(dealt) }
                return ([
                    "created": true,
                    "selected": selectNow,
                    "board_id": dealt.id,
                    "title": dealt.title,
                    "single_categories": dealt.singleRound.map(\.title),
                    "double_categories": dealt.doubleRound.map(\.title),
                    "final_category": dealt.finalClue.category
                ], false)
            } catch {
                return (["error": error.localizedDescription], true)
            }

        case "generate_board":
            return await handleGenerateBoard(args: args)

        case "delete_board":
            guard let boardStore else {
                return (["error": "BoardStore is unavailable."], true)
            }
            guard let boardId = args["board_id"] as? String,
                  let target = boardStore.boards.first(where: { $0.id == boardId }) else {
                return (["error": "Board not found."], true)
            }
            guard !target.isBundled else {
                return (["error": "Bundled classic boards cannot be deleted."], true)
            }
            boardStore.deleteCustomBoard(target)
            if engine.selectedBoard.id == target.id, let fallback = boardStore.boards.first {
                engine.selectBoard(fallback)
            }
            return (["deleted": true, "board_id": boardId], false)

        // --- Settings & Host Studio ---
        case "get_settings":
            return (buildRedactedSettingsPayload(), false)

        case "update_settings":
            return handleUpdateSettings(args: args)

        case "compile_host_prompt":
            guard let smartCfg = settings.makeSmartPromptSynthesisLLMConfig(), smartCfg.isConfigured else {
                let fallback = HostPromptSynthesizerService.deterministicCompiledPersona(for: settings.rawHostProfile)
                return ([
                    "compiled": false,
                    "used_fallback_template": true,
                    "prompt": fallback.systemPrompt,
                    "voice_direction": fallback.voiceDirection,
                    "note": "No smart LLM configured; using built-in Jeopardy! broadcast template."
                ], false)
            }
            let rawProfile = settings.rawHostProfile
            let label = settings.smartPromptSynthesizerDisplayLabel
            do {
                let compiled = try await engine.hostPromptSynthesizer.synthesize(
                    profile: rawProfile,
                    smartLLMConfig: smartCfg,
                    sourceModelLabel: label
                )
                settings.applyCompiledHostPersona(compiled, for: rawProfile)
                return ([
                    "compiled": true,
                    "source_model": compiled.sourceModel,
                    "compiled_prompt": compiled.systemPrompt,
                    "voice_direction": compiled.voiceDirection
                ], false)
            } catch {
                return (["error": "Host prompt compilation failed: \(error.localizedDescription)"], true)
            }

        // --- Live Game State & Puppeteering ---
        case "get_game_state":
            let includeSecret = (args["include_secret_answer"] as? Bool) ?? true
            return (buildGameStatePayload(includeSecretAnswer: includeSecret), false)

        case "add_player":
            guard let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                return (["error": "Missing required 'name'."], true)
            }
            let occ = args["occupation"] as? String
            let color = args["color_hex"] as? String
            let spoken = args["spoken_name"] as? String
            switch engine.registerOrReconnectPlayer(
                existingId: nil,
                name: name,
                colorHex: color,
                signatureDataURL: nil,
                spokenName: spoken,
                occupation: occ
            ) {
            case .success(let p):
                return (["added": true, "player": encodeToJSONObject(p)], false)
            case .failure(let err):
                return (["error": err.localizedDescription], true)
            }

        case "add_ai_player":
            let diffStr = (args["difficulty"] as? String ?? "club").lowercased()
            let diff = AIPlayerDifficulty(rawValue: diffStr) ?? .club
            let prov = (args["llm_provider"] as? String).flatMap { LLMProviderKind(rawValue: $0.lowercased()) }
            let model = args["llm_model"] as? String
            let name = args["name"] as? String
            let occ = args["occupation"] as? String
            switch engine.addAIPlayer(
                difficulty: diff,
                name: name,
                occupation: occ,
                llmProvider: prov,
                llmModel: model
            ) {
            case .success(let p):
                return (["added": true, "player": encodeToJSONObject(p)], false)
            case .failure(let err):
                return (["error": err.localizedDescription], true)
            }

        case "setup_all_ai_exhibition":
            let count = min(max(1, (args["count"] as? Int) ?? 3), settings.maxPlayers)
            let diffStr = (args["difficulty"] as? String ?? "club").lowercased()
            let diff = AIPlayerDifficulty(rawValue: diffStr) ?? .club
            if engine.phase != .lobby {
                engine.resetToLobby(keepPlayers: false)
            }
            let bots = engine.setUpAllAIExhibition(count: count, difficulty: diff)
            return ([
                "is_all_ai_game": engine.isAllAIGame,
                "players": bots.map { encodeToJSONObject($0) }
            ], false)

        case "remove_player":
            guard let pid = args["player_id"] as? String, !pid.isEmpty else {
                return (["error": "Missing required 'player_id'."], true)
            }
            engine.removePlayer(pid)
            return (["removed": true, "player_id": pid, "remaining_count": engine.players.count], false)

        case "start_game":
            guard !engine.hasActiveRulingReviews else {
                return (["error": "Resolve active ruling reviews before starting another game."], true)
            }
            guard !engine.players.isEmpty else {
                return (["error": "Add at least one player (add_player, add_ai_player, or setup_all_ai_exhibition) before starting."], true)
            }
            let games = min(max(1, (args["tournament_games"] as? Int) ?? 1), 3)
            let openTV = (args["open_tv_window"] as? Bool) ?? false
            if openTV {
                tvManager?.openTVWindow(engine: engine)
            }
            engine.startGame(tournamentGames: games)
            return ([
                "started": true,
                "phase": engine.phase.rawValue,
                "round": engine.round.rawValue,
                "board_title": engine.selectedBoard.title,
                "selecting_player_id": engine.selectingPlayerId as Any
            ], false)

        case "reset_to_lobby":
            let keep = (args["keep_players"] as? Bool) ?? true
            engine.resetToLobby(keepPlayers: keep)
            return (["phase": engine.phase.rawValue, "player_count": engine.players.count], false)

        case "director_action":
            return handleDirectorAction(args: args)

        case "select_clue":
            guard let catIdx = args["category_index"] as? Int,
                  let clueIdx = args["clue_index"] as? Int else {
                return (["error": "Missing integer 'category_index' (0-5) and 'clue_index' (0-4)."], true)
            }
            let byPlayer = args["player_id"] as? String
            engine.selectClue(categoryIndex: catIdx, clueIndex: clueIdx, byPlayerId: byPlayer)
            return (buildGameStatePayload(includeSecretAnswer: true), false)

        case "contestant_action":
            return handleContestantAction(args: args)

        case "judge_override":
            return handleJudgeOverride(args: args)

        case "host_say":
            guard let text = (args["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                return (["error": "Missing non-empty 'text'."], true)
            }
            let updateBanner = (args["update_banner"] as? Bool) ?? true
            let waitForSpeech = (args["wait_for_completion"] as? Bool) ?? false
            if waitForSpeech {
                await engine.hostSpeakCustomLine(text, updateBanner: updateBanner)
            } else {
                Task { @MainActor in
                    await engine.hostSpeakCustomLine(text, updateBanner: updateBanner)
                }
            }
            return (["spoken": true, "text": text], false)

        case "save_and_load_games":
            return handleSaveAndLoad(args: args)

        default:
            return (["error": "Unknown tool: \(name)"], true)
        }
    }

    // MARK: - Tool Implementations

    private func handleCreateBoard(args: [String: Any]) -> (Any, Bool) {
        guard let boardStore else {
            return (["error": "BoardStore is unavailable."], true)
        }
        guard let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return (["error": "Missing required board 'title'."], true)
        }
        let description = (args["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "Custom board created via PERIL! Local MCP."

        guard let singleRaw = args["single_round"] as? [[String: Any]], !singleRaw.isEmpty,
              let doubleRaw = args["double_round"] as? [[String: Any]], !doubleRaw.isEmpty,
              let finalRaw = args["final_clue"] as? [String: Any] else {
            return (["error": "Expected 'single_round' (array of 6 categories x 5 clues), 'double_round' (array of 6 categories x 5 clues), and 'final_clue' ({category, prompt, answer})."], true)
        }

        do {
            var singleCats = try parseRoundCategories(singleRaw, values: [200, 400, 600, 800, 1000])
            var doubleCats = try parseRoundCategories(doubleRaw, values: [400, 800, 1200, 1600, 2000])
            ensureDailyDoubles(in: &singleCats, requiredCount: 1)
            ensureDailyDoubles(in: &doubleCats, requiredCount: 2)

            guard let fCat = (finalRaw["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !fCat.isEmpty,
                  let fPrompt = (finalRaw["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !fPrompt.isEmpty,
                  let fAnswer = (finalRaw["answer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !fAnswer.isEmpty else {
                return (["error": "final_clue must include non-empty 'category', 'prompt', and 'answer'."], true)
            }
            let fAlts = (finalRaw["acceptable_answers"] as? [String]) ?? []

            var categoryQuips: [String: String] = [:]
            for cat in singleCats + doubleCats {
                if let q = cat.hostQuip, !q.isEmpty {
                    categoryQuips[cat.title.uppercased()] = q
                }
            }
            let helpersRaw = args["dialogue_helpers"] as? [String: Any]
            if let extraQuips = helpersRaw?["category_quips"] as? [String: String] {
                for (k, v) in extraQuips {
                    let ck = k.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    let cv = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !ck.isEmpty && !cv.isEmpty {
                        categoryQuips[ck] = cv
                    }
                }
            }
            let helpers = BoardDialogueHelpers(
                openingIntro: helpersRaw?["opening_intro"] as? String,
                doubleRoundIntro: helpersRaw?["double_round_intro"] as? String,
                finalPerilTeaser: helpersRaw?["final_peril_teaser"] as? String,
                categoryQuips: categoryQuips,
                correctPool: (helpersRaw?["correct_pool"] as? [String]) ?? [],
                incorrectReboundPool: (helpersRaw?["incorrect_rebound_pool"] as? [String]) ?? [],
                incorrectFinalPool: (helpersRaw?["incorrect_final_pool"] as? [String]) ?? [],
                noWinnerPool: (helpersRaw?["no_winner_pool"] as? [String]) ?? [],
                phrasingWarningPool: (helpersRaw?["phrasing_warning_pool"] as? [String]) ?? [],
                beMoreSpecificPool: (helpersRaw?["be_more_specific_pool"] as? [String]) ?? [],
                cutoffRescuePool: (helpersRaw?["cutoff_rescue_pool"] as? [String]) ?? [],
                outOfNegativesPool: (helpersRaw?["out_of_negatives_pool"] as? [String]) ?? [],
                narrativeTemplates: (helpersRaw?["narrative_templates"] as? [String: String]) ?? [:]
            )

            let board = GameBoard(
                title: title,
                description: description,
                isBundled: false,
                singleRound: singleCats,
                doubleRound: doubleCats,
                finalClue: FinalClue(
                    category: fCat.uppercased(),
                    prompt: fPrompt,
                    answer: fAnswer,
                    acceptableAnswers: fAlts
                ),
                seriesId: args["series_id"] as? String,
                seriesTitle: args["series_title"] as? String,
                seriesIndex: args["series_index"] as? Int,
                seriesTotal: args["series_total"] as? Int,
                dialogueHelpers: helpers.isEmpty ? nil : helpers
            )
            try boardStore.saveCustomBoard(board)
            let selectNow = (args["select_immediately"] as? Bool) ?? true
            if selectNow {
                engine.selectBoard(board)
            }
            return ([
                "created": true,
                "selected": selectNow,
                "board_id": board.id,
                "title": board.title,
                "single_categories": board.singleRound.map { $0.title },
                "double_categories": board.doubleRound.map { $0.title },
                "final_category": board.finalClue.category
            ], false)
        } catch {
            return (["error": error.localizedDescription], true)
        }
    }

    private func handleEditClue(args: [String: Any]) -> (Any, Bool) {
        guard let boardStore else {
            return (["error": "BoardStore is unavailable."], true)
        }
        let boardId = args["board_id"] as? String
        guard var board = (boardId.flatMap { id in allBoards().first(where: { $0.id == id }) } ?? engine.selectedBoard) as GameBoard? else {
            return (["error": "Board not found."], true)
        }
        // If editing a bundled classic board, fork it into an editable custom copy automatically!
        var forked = false
        if board.isBundled {
            board = GameBoard(
                title: "\(board.title) (Edited)",
                description: board.description,
                isBundled: false,
                singleRound: board.singleRound,
                doubleRound: board.doubleRound,
                finalClue: board.finalClue,
                dialogueHelpers: board.dialogueHelpers
            )
            forked = true
        }

        let roundStr = (args["round"] as? String ?? "single").lowercased()
        if roundStr == "final" {
            if let cat = args["category_title"] as? String, !cat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                board.finalClue.category = cat.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            }
            if let prompt = args["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                board.finalClue.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let answer = args["answer"] as? String, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                board.finalClue.answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let alts = args["acceptable_answers"] as? [String] {
                board.finalClue.acceptableAnswers = alts
            }
        } else {
            guard let catIdx = args["category_index"] as? Int else {
                return (["error": "Missing 'category_index' (0-5) for single/double round edit."], true)
            }
            let isDouble = (roundStr == "double")
            let count = isDouble ? board.doubleRound.count : board.singleRound.count
            guard catIdx >= 0 && catIdx < count else {
                return (["error": "category_index \(catIdx) out of range (0..<\(count))."], true)
            }

            func mutateCategory(_ cat: inout TriviaCategory) throws {
                if let newTitle = args["category_title"] as? String, !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    cat.title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                }
                if let ruleNote = (args["rule_note"] as? String) ?? (args["subtitle"] as? String) {
                    let clean = ruleNote.trimmingCharacters(in: .whitespacesAndNewlines)
                    cat.subtitle = clean.isEmpty ? nil : clean
                }
                if let hostQuip = args["host_quip"] as? String {
                    let clean = hostQuip.trimmingCharacters(in: .whitespacesAndNewlines)
                    cat.hostQuip = clean.isEmpty ? nil : clean
                }
                if let clueIdx = args["clue_index"] as? Int {
                    guard clueIdx >= 0 && clueIdx < cat.clues.count else {
                        throw NSError(domain: "MCP", code: 1, userInfo: [NSLocalizedDescriptionKey: "clue_index \(clueIdx) out of range (0..<\(cat.clues.count))."])
                    }
                    if let prompt = args["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        cat.clues[clueIdx].prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if let answer = args["answer"] as? String, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        cat.clues[clueIdx].answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if let alts = args["acceptable_answers"] as? [String] {
                        cat.clues[clueIdx].acceptableAnswers = alts
                    }
                    if let dd = args["is_daily_double"] as? Bool {
                        cat.clues[clueIdx].isDailyDouble = dd
                    }
                    if let tidbit = args["host_tidbit"] as? String {
                        let clean = tidbit.trimmingCharacters(in: .whitespacesAndNewlines)
                        cat.clues[clueIdx].hostTidbit = clean.isEmpty ? nil : clean
                    }
                }
            }

            do {
                if isDouble {
                    try mutateCategory(&board.doubleRound[catIdx])
                } else {
                    try mutateCategory(&board.singleRound[catIdx])
                }
            } catch {
                return (["error": error.localizedDescription], true)
            }
        }

        do {
            try boardStore.saveCustomBoard(board)
            if engine.selectedBoard.id == board.id || forked {
                engine.selectBoard(board)
            }
            return ([
                "saved": true,
                "forked_from_bundled": forked,
                "board_id": board.id,
                "title": board.title
            ], false)
        } catch {
            return (["error": error.localizedDescription], true)
        }
    }

    private func handleGenerateBoard(args: [String: Any]) async -> (Any, Bool) {
        guard let boardStore else {
            return (["error": "BoardStore is unavailable."], true)
        }
        let prompt = (args["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Truly Random"
        let difficulty = (args["difficulty"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Classic"
        let extra = (args["extra_instructions"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let modeRaw = (args["mode"] as? String ?? "hybrid_curated").lowercased()
        let mode: BoardGenerationMode = {
            switch modeRaw {
            case "full_ai", "fullai": return .fullAI
            case "bank_only", "bankonly", "offline": return .bankOnly
            default: return .hybridCurated
            }
        }()
        let selectNow = (args["select_immediately"] as? Bool) ?? true
        let llmCfg = settings.makeBoardWriterLLMConfig()
        let isRandom = prompt.isEmpty || prompt.caseInsensitiveCompare("Truly Random") == .orderedSame
        let candidates = boardStore.questionBank.candidateSnapshot(
            forTheme: prompt,
            difficulty: difficulty,
            limit: 180,
            trulyRandom: isRandom
        )

        do {
            let board = try await boardGenerator.generateBoard(
                theme: prompt,
                difficulty: difficulty,
                extraInstructions: extra,
                mode: mode,
                trulyRandom: isRandom,
                bankCandidates: candidates,
                recentClues: boardStore.questionBank.recentlyPlayedClues,
                hostProfile: settings.activeHostProfile,
                config: llmCfg,
                onProgress: { _ in }
            )
            try boardStore.saveCustomBoard(board)
            if selectNow {
                engine.selectBoard(board)
            }
            return ([
                "generated": true,
                "selected": selectNow,
                "board_id": board.id,
                "title": board.title,
                "single_categories": board.singleRound.map { $0.title },
                "double_categories": board.doubleRound.map { $0.title },
                "final_category": board.finalClue.category
            ], false)
        } catch {
            return (["error": "Board generation failed: \(error.localizedDescription)"], true)
        }
    }

    private func handleUpdateSettings(args: [String: Any]) -> (Any, Bool) {
        var updated: [String] = []

        if let presetRaw = args["host_persona_preset"] as? String,
           let preset = HostPersonaPreset(rawValue: presetRaw.lowercased()) {
            settings.applyHostPreset(preset)
            updated.append("host_persona_preset")
        }
        if let name = args["host_name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            settings.hostName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.append("host_name")
        }
        if let bg = args["host_background"] as? String {
            settings.hostBackground = bg
            updated.append("host_background")
        }
        if let pers = args["host_personality"] as? String {
            settings.hostPersonality = pers
            updated.append("host_personality")
        }
        if let intro = args["host_intro_enabled"] as? Bool {
            settings.hostIntroEnabled = intro
            updated.append("host_intro_enabled")
        }
        if let voiceOn = args["host_voice_enabled"] as? Bool {
            settings.hostVoiceEnabled = voiceOn
            updated.append("host_voice_enabled")
        }
        if let speed = args["voice_speed"] as? Double {
            engine.updateHostSpeechSpeed(speed)
            updated.append("voice_speed")
        }
        if let strictRaw = args["question_strictness"] as? String,
           let strict = QuestionStrictness(rawValue: strictRaw.lowercased()) {
            settings.questionStrictness = strict
            updated.append("question_strictness")
        }
        if let lock = args["buzzer_lockout_ms"] as? Int {
            settings.buzzerLockoutMs = min(max(100, lock), 1000)
            updated.append("buzzer_lockout_ms")
        }
        if let ansSec = args["answer_time_seconds"] as? Int {
            settings.answerTimeSeconds = min(max(4, ansSec), 20)
            updated.append("answer_time_seconds")
        }
        if let buzzSec = args["buzz_window_seconds"] as? Int {
            settings.buzzWindowSeconds = min(max(3, buzzSec), 15)
            updated.append("buzz_window_seconds")
        }
        if let finalSec = args["final_peril_seconds"] as? Int {
            settings.finalPerilSeconds = min(max(15, finalSec), 60)
            updated.append("final_peril_seconds")
        }
        if let maxP = args["max_players"] as? Int {
            settings.maxPlayers = min(max(1, maxP), 8)
            updated.append("max_players")
        }
        if let sfx = args["sound_effects_enabled"] as? Bool {
            settings.soundEffectsEnabled = sfx
            engine.syncAudioSettings(autoStartLobby: false)
            updated.append("sound_effects_enabled")
        }
        if let music = args["lobby_music_enabled"] as? Bool {
            settings.lobbyMusicEnabled = music
            engine.syncAudioSettings(autoStartLobby: engine.phase == .lobby)
            updated.append("lobby_music_enabled")
        }
        if let ttsRaw = args["tts_provider"] as? String,
           let tts = TTSProviderKind(rawValue: ttsRaw.lowercased()) {
            settings.ttsProvider = tts
            updated.append("tts_provider")
        }
        if let voiceId = args["voice_id"] as? String, !voiceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let cleanVoice = voiceId.trimmingCharacters(in: .whitespacesAndNewlines)
            switch settings.ttsProvider {
            case .kokoro: settings.kokoroVoiceId = cleanVoice
            case .openAI: settings.openAITTSVoiceId = cleanVoice
            case .elevenLabs: settings.elevenLabsVoiceId = cleanVoice
            case .system: break
            }
            updated.append("voice_id")
        }
        if let llmRaw = args["llm_provider"] as? String,
           let prov = LLMProviderKind(rawValue: llmRaw.lowercased()) {
            settings.llmProvider = prov
            updated.append("llm_provider")
        }
        if let model = args["llm_model"] as? String, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
            switch settings.llmProvider {
            case .gemini: settings.geminiModel = cleanModel
            case .openai: settings.openAIModel = cleanModel
            case .anthropic: settings.anthropicModel = cleanModel
            case .ollama: settings.ollamaModel = cleanModel
            case .lmStudio: settings.lmStudioModel = cleanModel
            case .custom: settings.customLLMModel = cleanModel
            }
            updated.append("llm_model")
        }
        if let writerRaw = args["board_writer_mode"] as? String,
           let writerMode = BoardWriterModelMode(rawValue: writerRaw) {
            settings.boardWriterMode = writerMode
            updated.append("board_writer_mode")
        }

        engine.broadcast()
        return ([
            "updated_fields": updated,
            "settings": buildRedactedSettingsPayload()
        ], false)
    }

    private func handleDirectorAction(args: [String: Any]) -> (Any, Bool) {
        guard let action = (args["action"] as? String)?.lowercased() else {
            return (["error": "Missing required 'action'."], true)
        }
        switch action {
        case "skip_round_intro":
            engine.skipRoundIntro()
        case "open_buzzers":
            engine.hostForceOpenBuzzers()
        case "reread_clue":
            engine.hostRereadClue()
        case "return_to_board":
            engine.hostReturnToBoard()
        case "pause":
            engine.pauseGame()
        case "resume":
            engine.resumeGame()
        case "start_final_peril":
            engine.beginFinalPeril()
        case "start_final_clue":
            engine.startFinalPerilClue()
        case "reveal_next_final":
            engine.revealNextFinalPlayer()
        case "open_tv_window":
            tvManager?.openTVWindow(engine: engine)
        case "open_tv_windowed":
            tvManager?.openWindowedOnMainScreen(engine: engine)
        default:
            return (["error": "Unknown director action: \(action)"], true)
        }
        return ([
            "ok": true,
            "action": action,
            "phase": engine.phase.rawValue,
            "round": engine.round.rawValue,
            "is_paused": engine.isPaused
        ], false)
    }

    private func handleContestantAction(args: [String: Any]) -> (Any, Bool) {
        guard let action = (args["action"] as? String)?.lowercased(),
              let pid = args["player_id"] as? String, !pid.isEmpty else {
            return (["error": "Missing required 'action' and 'player_id'."], true)
        }
        switch action {
        case "buzz_in":
            engine.handleBuzz(playerId: pid)
        case "submit_answer":
            guard let text = args["answer_text"] as? String else {
                return (["error": "Missing 'answer_text' for submit_answer."], true)
            }
            engine.evaluatePlayerResponse(playerId: pid, audioData: nil, mimeType: nil, textAnswer: text)
        case "submit_daily_double_wager":
            guard let wager = args["wager"] as? Int else {
                return (["error": "Missing integer 'wager' for submit_daily_double_wager."], true)
            }
            engine.submitDailyDoubleWager(playerId: pid, wager: wager)
        case "submit_final_wager":
            guard let wager = args["wager"] as? Int else {
                return (["error": "Missing integer 'wager' for submit_final_wager."], true)
            }
            engine.submitFinalWager(playerId: pid, wager: wager)
        case "submit_final_answer":
            guard let text = args["answer_text"] as? String else {
                return (["error": "Missing 'answer_text' for submit_final_answer."], true)
            }
            engine.submitFinalResponse(playerId: pid, audioData: nil, mimeType: nil, textAnswer: text)
        default:
            return (["error": "Unknown contestant action: \(action)"], true)
        }
        return ([
            "ok": true,
            "action": action,
            "player_id": pid,
            "phase": engine.phase.rawValue
        ], false)
    }

    private func handleJudgeOverride(args: [String: Any]) -> (Any, Bool) {
        guard let action = (args["action"] as? String)?.lowercased() else {
            return (["error": "Missing required 'action'."], true)
        }
        let pid = args["player_id"] as? String
        switch action {
        case "credit_correct":
            engine.hostOverrideLastVerdict(accept: true, playerId: pid)
        case "mark_incorrect":
            engine.hostOverrideLastVerdict(accept: false, playerId: pid)
        case "adjust_score":
            guard let pid, let delta = args["delta"] as? Int else {
                return (["error": "adjust_score requires 'player_id' and integer 'delta'."], true)
            }
            engine.hostAdjustScore(playerId: pid, delta: delta)
        case "give_board_control":
            guard let pid else {
                return (["error": "give_board_control requires 'player_id'."], true)
            }
            engine.hostGiveBoardControl(toPlayerId: pid)
        default:
            return (["error": "Unknown judge_override action: \(action)"], true)
        }
        return ([
            "ok": true,
            "action": action,
            "players": engine.players.map { ["id": $0.id, "name": $0.name, "score": $0.score] }
        ], false)
    }

    private func handleSaveAndLoad(args: [String: Any]) -> (Any, Bool) {
        let action = (args["action"] as? String ?? "list").lowercased()
        switch action {
        case "list":
            return ([
                "has_resumable_session": engine.resumableSession != nil,
                "saved_slots": engine.savedGameSlots.map { encodeSavedSlot($0) }
            ], false)
        case "save":
            guard let slot = engine.saveGameToSlot(name: args["slot_name"] as? String) else {
                return (["error": "Cannot save right now (must be in an active game)."], true)
            }
            return (["saved": true, "slot": encodeSavedSlot(slot)], false)
        case "save_and_quit":
            guard let slot = engine.saveAndReturnToLobby(name: args["slot_name"] as? String) else {
                return (["error": "Cannot save right now (must be in an active game)."], true)
            }
            return (["saved": true, "phase": engine.phase.rawValue, "slot": encodeSavedSlot(slot)], false)
        case "load":
            guard let slotId = args["slot_id"] as? String, !slotId.isEmpty else {
                return (["error": "Missing 'slot_id'."], true)
            }
            engine.loadSavedGameSlot(id: slotId)
            return (["loaded": true, "phase": engine.phase.rawValue, "round": engine.round.rawValue], false)
        case "resume_last":
            guard engine.resumableSession != nil else {
                return (["error": "No resumable session found."], true)
            }
            engine.resumeSavedSession()
            return (["resumed": true, "phase": engine.phase.rawValue, "round": engine.round.rawValue], false)
        default:
            return (["error": "Unknown save_and_load_games action: \(action)"], true)
        }
    }

    private func encodeSavedSlot(_ slot: SavedGameSlot) -> Any {
        guard var object = encodeToJSONObject(slot) as? [String: Any],
              var session = object["session"] as? [String: Any] else { return [:] }
        session.removeValue(forKey: "playerSeatTokens")
        object["session"] = session
        return object
    }

    // MARK: - Payload Builders & Helpers

    private func allBoards() -> [GameBoard] {
        boardStore?.boards ?? [engine.selectedBoard]
    }

    private func buildBoardListPayload() -> [String: Any] {
        let selectedId = engine.selectedBoard.id
        let items: [[String: Any]] = allBoards().map { b in
            var dict: [String: Any] = [
                "id": b.id,
                "title": b.title,
                "description": b.description,
                "is_bundled": b.isBundled,
                "is_selected": b.id == selectedId,
                "single_categories": b.singleRound.map(\.title),
                "double_categories": b.doubleRound.map(\.title),
                "final_category": b.finalClue.category
            ]
            if let sTitle = b.seriesTitle { dict["series_title"] = sTitle }
            if let sIdx = b.seriesIndex { dict["series_index"] = sIdx }
            if let sTot = b.seriesTotal { dict["series_total"] = sTot }
            return dict
        }
        return [
            "selected_board_id": selectedId,
            "count": items.count,
            "boards": items
        ]
    }

    private func buildRedactedSettingsPayload() -> [String: Any] {
        let profile = settings.activeHostProfile
        return [
            "host": [
                "name": profile.name,
                "preset": profile.preset.rawValue,
                "background": profile.background,
                "personality": profile.personality,
                "intro_enabled": profile.introEnabled,
                "prompt_compiled_for_current_profile": settings.isHostPromptCompiledForCurrentProfile,
                "compiled_prompt_model": settings.compiledHostPersonaModel,
                "effective_persona_prompt": profile.effectivePersonaInstructions
            ],
            "voice": [
                "enabled": settings.hostVoiceEnabled,
                "provider": settings.ttsProvider.rawValue,
                "speed": settings.voiceSpeed,
                "active_voice_id": {
                    switch settings.ttsProvider {
                    case .kokoro: return settings.kokoroVoiceId
                    case .openAI: return settings.openAITTSVoiceId
                    case .elevenLabs: return settings.elevenLabsVoiceId
                    case .system: return "system"
                    }
                }()
            ],
            "ai": [
                "live_judge_provider": settings.llmProvider.rawValue,
                "live_judge_model": settings.activeLLMModel,
                "live_judge_configured": settings.hasConfiguredLLM,
                "board_writer_mode": settings.boardWriterMode.rawValue,
                "board_writer_label": settings.activeBoardWriterDisplayLabel,
                "smart_prompt_synthesizer_label": settings.smartPromptSynthesizerDisplayLabel,
                "available_ai_models": settings.availableAIModelOptions().map {
                    ["provider": $0.provider.rawValue, "model": $0.model, "label": $0.label]
                },
                "configured_providers": [
                    "gemini": settings.isProviderConfigured(.gemini),
                    "openai": settings.isProviderConfigured(.openai),
                    "anthropic": settings.isProviderConfigured(.anthropic),
                    "ollama": settings.isProviderConfigured(.ollama),
                    "lm_studio": settings.isProviderConfigured(.lmStudio),
                    "custom": settings.isProviderConfigured(.custom)
                ]
            ],
            "rules": [
                "question_strictness": settings.questionStrictness.rawValue,
                "buzzer_lockout_ms": settings.buzzerLockoutMs,
                "answer_time_seconds": settings.answerTimeSeconds,
                "buzz_window_seconds": settings.buzzWindowSeconds,
                "final_peril_seconds": settings.finalPerilSeconds,
                "max_players": settings.maxPlayers,
                "sound_effects_enabled": settings.soundEffectsEnabled,
                "lobby_music_enabled": settings.lobbyMusicEnabled
            ],
            "network": [
                "join_url": engine.joinURL,
                "tv_url": engine.tvWebURL,
                "http_port": settings.httpPort,
                "mcp_enabled": settings.mcpServerEnabled
            ]
        ]
    }

    private func buildGameStatePayload(includeSecretAnswer: Bool) -> [String: Any] {
        let snap = engine.makePublicSnapshot()
        var dict = (encodeToJSONObject(snap) as? [String: Any]) ?? [:]
        dict["is_all_ai_game"] = engine.isAllAIGame
        dict["can_add_ai_now"] = engine.canAddAIPlayerNow
        dict["recent_log"] = Array(engine.eventLog.suffix(12))
        if includeSecretAnswer {
            if let ac = engine.activeClue {
                dict["secret_answer"] = ac.clue.answer
                dict["secret_acceptable_answers"] = ac.clue.acceptableAnswers
            } else if let fc = engine.finalContext {
                dict["secret_answer"] = fc.answer
            }
        }
        return dict
    }

    private func parseRoundCategories(_ rawCategories: [[String: Any]], values: [Int]) throws -> [TriviaCategory] {
        guard rawCategories.count == 6 else {
            throw NSError(domain: "MCP", code: 2, userInfo: [NSLocalizedDescriptionKey: "Each round must have exactly 6 categories (got \(rawCategories.count))."])
        }
        return try rawCategories.enumerated().map { idx, cObj in
            guard let title = (cObj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
                throw NSError(domain: "MCP", code: 3, userInfo: [NSLocalizedDescriptionKey: "Category \(idx) is missing a non-empty 'title'."])
            }
            guard let rawClues = cObj["clues"] as? [[String: Any]], rawClues.count == 5 else {
                throw NSError(domain: "MCP", code: 4, userInfo: [NSLocalizedDescriptionKey: "Category '\(title)' must have exactly 5 clues."])
            }
            let clues: [Clue] = try rawClues.enumerated().map { qIdx, qObj in
                guard let prompt = (qObj["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty,
                      let answer = (qObj["answer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty else {
                    throw NSError(domain: "MCP", code: 5, userInfo: [NSLocalizedDescriptionKey: "Clue (\(idx), \(qIdx)) in '\(title)' must include non-empty 'prompt' and 'answer'."])
                }
                let alts = (qObj["acceptable_answers"] as? [String]) ?? []
                let isDD = (qObj["is_daily_double"] as? Bool) ?? false
                let tidbit = (qObj["host_tidbit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let correctLine = (qObj["host_correct_line"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let noWinnerLine = (qObj["host_no_winner_line"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return Clue(
                    value: values[qIdx],
                    prompt: prompt,
                    answer: answer,
                    acceptableAnswers: alts,
                    isDailyDouble: isDD,
                    hostTidbit: (tidbit?.isEmpty == false) ? tidbit : nil,
                    hostCorrectLine: (correctLine?.isEmpty == false) ? correctLine : nil,
                    hostNoWinnerLine: (noWinnerLine?.isEmpty == false) ? noWinnerLine : nil
                )
            }
            let ruleNote = ((cObj["rule_note"] as? String) ?? (cObj["subtitle"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hostQuip = (cObj["host_quip"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return TriviaCategory(
                title: title.uppercased(),
                subtitle: (ruleNote?.isEmpty == false) ? ruleNote : nil,
                clues: clues,
                hostQuip: (hostQuip?.isEmpty == false) ? hostQuip : nil
            )
        }
    }

    private func ensureDailyDoubles(in categories: inout [TriviaCategory], requiredCount: Int) {
        var existing: [(Int, Int)] = []
        for cIdx in categories.indices {
            for qIdx in categories[cIdx].clues.indices where categories[cIdx].clues[qIdx].isDailyDouble {
                existing.append((cIdx, qIdx))
            }
        }
        guard existing.count < requiredCount else { return }
        let usedCols = Set(existing.map(\.0))
        // Place missing Daily Doubles in empirical Jeopardy! rows 3–5 (clue indices 2–4) across distinct columns
        let candidateCols = categories.indices.filter { !usedCols.contains($0) }.shuffled()
        let preferredRows = [3, 2, 4]
        var needed = requiredCount - existing.count
        for col in candidateCols where needed > 0 {
            let row = preferredRows.randomElement() ?? 3
            categories[col].clues[row].isDailyDouble = true
            needed -= 1
        }
    }

    private func encodeToJSONObject<T: Encodable>(_ value: T) -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            return [:]
        }
        return obj
    }

    private func jsonRPCResult(id: Any, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func jsonRPCError(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func errorHTTP(status: String, message: String) -> MCPHTTPResponse {
        MCPHTTPResponse(status: status, body: jsonData(["error": message]))
    }

    private func jsonData(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [])) ?? Data("{}".utf8)
    }

    private static func prettyJSONString(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    // MARK: - MCP Tool Schema Registry

    public static let toolDefinitions: [[String: Any]] = [
        tool(
            name: "list_boards",
            description: "List all bundled and custom 61-clue PERIL! trivia boards, showing which board is currently selected.",
            properties: [:]
        ),
        tool(
            name: "get_board",
            description: "Retrieve the full 61-clue JSON structure of a board (defaults to the currently selected board).",
            properties: [
                "board_id": prop("string", "Optional board UUID/ID from list_boards. Omit to inspect the active board.")
            ]
        ),
        tool(
            name: "select_board",
            description: "Select a board by board_id to load onto the stage for the next game.",
            properties: [
                "board_id": prop("string", "Board ID from list_boards.")
            ],
            required: ["board_id"]
        ),
        tool(
            name: "create_board",
            description: "Design, validate, save, and optionally load a custom 61-clue Jeopardy!-style board (6 categories x 5 clues for Single Peril, 6x5 for Double Peril, plus Final Peril). Clues should be declarative Jeopardy! prompts.",
            properties: [
                "title": prop("string", "Board episode title."),
                "description": prop("string", "Short description of the board theme."),
                "single_round": [
                    "type": "array",
                    "description": "Exactly 6 categories, each with {title, rule_note?, host_quip?, clues: [{prompt, answer, acceptable_answers?, is_daily_double?, host_tidbit?} x 5]} ordered $200 to $1000."
                ],
                "double_round": [
                    "type": "array",
                    "description": "Exactly 6 categories, each with {title, rule_note?, host_quip?, clues: [{prompt, answer, acceptable_answers?, is_daily_double?, host_tidbit?} x 5]} ordered $400 to $2000."
                ],
                "final_clue": [
                    "type": "object",
                    "description": "Final Peril clue: {category, prompt, answer, acceptable_answers?}."
                ],
                "dialogue_helpers": [
                    "type": "object",
                    "description": "Optional pre-authored host dialogue helpers for fast/zero-LLM broadcasts: {opening_intro?, double_round_intro?, final_peril_teaser?, category_quips?}."
                ],
                "select_immediately": prop("boolean", "If true (default), immediately selects the newly created board.")
            ],
            required: ["title", "single_round", "double_round", "final_clue"]
        ),
        tool(
            name: "edit_clue",
            description: "Edit a category title/rule_note/host_quip or single clue prompt/answer/acceptable_answers/is_daily_double/host_tidbit on a board (automatically forks bundled boards into an editable custom copy).",
            properties: [
                "board_id": prop("string", "Optional board ID; defaults to currently selected board."),
                "round": prop("string", "single, double, or final."),
                "category_index": prop("integer", "Category index 0-5 (for single/double)."),
                "clue_index": prop("integer", "Clue row index 0-4 (for single/double)."),
                "category_title": prop("string", "Optional updated category title."),
                "rule_note": prop("string", "Optional wordplay rule note read aloud during round intro."),
                "host_quip": prop("string", "Optional short dry host quip for category dominance/sweeps."),
                "prompt": prop("string", "Optional updated clue prompt."),
                "answer": prop("string", "Optional updated canonical answer."),
                "acceptable_answers": ["type": "array", "items": ["type": "string"], "description": "Optional alternative acceptable answers."],
                "is_daily_double": prop("boolean", "Optional Daily Double flag."),
                "host_tidbit": prop("string", "Optional pre-authored verified trivia tidbit for the host to share after the clue.")
            ],
            required: ["round"]
        ),
        tool(
            name: "deal_offline_board",
            description: "Instantly deal a fresh, non-repeating 61-clue board from the 6,106-clue bundled offline trivia bank.",
            properties: [
                "theme": prop("string", "Optional theme keyword filter."),
                "select_immediately": prop("boolean", "Select the dealt board immediately (default true).")
            ]
        ),
        tool(
            name: "generate_board",
            description: "Generate a custom 61-clue themed trivia board using PERIL!'s configured smart Board Writer model or offline bank.",
            properties: [
                "prompt": prop("string", "Theme or topic prompt (e.g. '90s Sci-Fi Cinema' or 'Truly Random')."),
                "mode": prop("string", "hybrid_curated (default), full_ai, or bank_only."),
                "difficulty": prop("string", "Casual, Classic (default), or Tournament."),
                "extra_instructions": prop("string", "Optional extra guidance for clue style or audience."),
                "select_immediately": prop("boolean", "Select the generated board immediately (default true).")
            ],
            required: ["prompt"]
        ),
        tool(
            name: "delete_board",
            description: "Delete a custom (non-bundled) board by board_id.",
            properties: [
                "board_id": prop("string", "Custom board ID to delete.")
            ],
            required: ["board_id"]
        ),
        tool(
            name: "get_settings",
            description: "Read PERIL!'s current host persona, voice settings, rules, timers, and configured AI models (API keys and OAuth tokens are strictly redacted).",
            properties: [:]
        ),
        tool(
            name: "update_settings",
            description: "Update PERIL!'s host persona, voice provider/speed, game rules/timers, max players, or active LLM/board-writer selection.",
            properties: [
                "host_name": prop("string", "Host's spoken name."),
                "host_persona_preset": prop("string", "classic, ghost, pirate, rhyming, noir, shakespeare, or custom."),
                "host_background": prop("string", "Host backstory/lore."),
                "host_personality": prop("string", "Custom host personality and delivery notes."),
                "host_intro_enabled": prop("boolean", "Whether host gives an opening intro."),
                "host_voice_enabled": prop("boolean", "Enable/disable spoken TTS audio."),
                "voice_speed": prop("number", "Host speech speed from 0.85 to 1.35."),
                "tts_provider": prop("string", "elevenlabs, openai, kokoro, or system."),
                "voice_id": prop("string", "Voice ID for the active TTS provider."),
                "question_strictness": prop("string", "authentic, strict, or relaxed."),
                "buzzer_lockout_ms": prop("integer", "Early buzz lockout in milliseconds (100-1000)."),
                "answer_time_seconds": prop("integer", "Answer time limit in seconds (4-20)."),
                "buzz_window_seconds": prop("integer", "Buzz window after clue in seconds (3-15)."),
                "final_peril_seconds": prop("integer", "Final Peril timer in seconds (15-60)."),
                "max_players": prop("integer", "Maximum podiums (1-8)."),
                "sound_effects_enabled": prop("boolean", "Enable/disable studio SFX."),
                "lobby_music_enabled": prop("boolean", "Enable/disable lobby music."),
                "llm_provider": prop("string", "gemini, openai, anthropic, ollama, lm_studio, or custom."),
                "llm_model": prop("string", "Model ID for the active live judge provider."),
                "board_writer_mode": prop("string", "smartAuto, sameAsJudge, or custom.")
            ]
        ),
        tool(
            name: "compile_host_prompt",
            description: "Run PERIL!'s smart-model Broadcast Prompt Compiler to fuse the current host notes with empirical Jeopardy! transcript insights.",
            properties: [:]
        ),
        tool(
            name: "get_game_state",
            description: "Inspect the live game state: phase, round, board tiles, players, scores, active clue, timers, and recent event log.",
            properties: [
                "include_secret_answer": prop("boolean", "Include the canonical host-only answer for the active clue (default true; pass false when playing fairly as a contestant).")
            ]
        ),
        tool(
            name: "add_player",
            description: "Add a human or agent-controlled contestant to the podium.",
            properties: [
                "name": prop("string", "Contestant display name."),
                "occupation": prop("string", "Optional career/hometown bio read during show intro (e.g. 'Engineer from Austin, TX')."),
                "color_hex": prop("string", "Optional lectern hex color (e.g. '#00D2FF')."),
                "spoken_name": prop("string", "Optional phonetic spelling for host TTS pronunciation.")
            ],
            required: ["name"]
        ),
        tool(
            name: "add_ai_player",
            description: "Add an LLM-powered AI contestant alongside solo or multiple human players (up to max_players).",
            properties: [
                "difficulty": prop("string", "Buzzer timing tier: casual, club (default), or champion."),
                "name": prop("string", "Optional custom name for the AI contestant."),
                "occupation": prop("string", "Optional career/hometown bio."),
                "llm_provider": prop("string", "Optional provider override (gemini, openai, anthropic, ollama, lm_studio, custom)."),
                "llm_model": prop("string", "Optional model ID override.")
            ]
        ),
        tool(
            name: "setup_all_ai_exhibition",
            description: "Set up a hands-free All-AI Exhibition match (0 human players) with rotating configured AI models.",
            properties: [
                "count": prop("integer", "Number of AI contestants (default 3)."),
                "difficulty": prop("string", "casual, club (default), or champion.")
            ]
        ),
        tool(
            name: "remove_player",
            description: "Remove a contestant by player_id.",
            properties: [
                "player_id": prop("string", "Player ID from get_game_state.")
            ],
            required: ["player_id"]
        ),
        tool(
            name: "start_game",
            description: "Start the currently selected board with the registered contestants.",
            properties: [
                "tournament_games": prop("integer", "1 for Single Game (default), or 2-3 for a Champion of Champions series."),
                "open_tv_window": prop("boolean", "If true, also opens the native TV Stage window.")
            ]
        ),
        tool(
            name: "reset_to_lobby",
            description: "End the active game and return to the lobby.",
            properties: [
                "keep_players": prop("boolean", "Keep current players seated (default true).")
            ]
        ),
        tool(
            name: "director_action",
            description: "Execute live broadcast director controls (skip intro, open buzzers, reread clue, return to board, pause/resume, Final Peril flow, open TV stage).",
            properties: [
                "action": prop("string", "One of: skip_round_intro, open_buzzers, reread_clue, return_to_board, pause, resume, start_final_peril, start_final_clue, reveal_next_final, open_tv_window, open_tv_windowed.")
            ],
            required: ["action"]
        ),
        tool(
            name: "select_clue",
            description: "Select an open clue tile on the 6x5 board by category_index (0-5) and clue_index (0-4).",
            properties: [
                "category_index": prop("integer", "Column index 0-5."),
                "clue_index": prop("integer", "Row index 0-4 (0=lowest value, 4=highest value)."),
                "player_id": prop("string", "Optional selecting player ID.")
            ],
            required: ["category_index", "clue_index"]
        ),
        tool(
            name: "contestant_action",
            description: "Act as or puppeteer a contestant: buzz in, submit an answer, submit a Daily Double wager, or submit Final Peril wager/answer.",
            properties: [
                "action": prop("string", "One of: buzz_in, submit_answer, submit_daily_double_wager, submit_final_wager, submit_final_answer."),
                "player_id": prop("string", "Player ID performing the action."),
                "answer_text": prop("string", "Jeopardy!-phrased response for submit_answer or submit_final_answer."),
                "wager": prop("integer", "Integer dollar wager for submit_daily_double_wager or submit_final_wager.")
            ],
            required: ["action", "player_id"]
        ),
        tool(
            name: "judge_override",
            description: "Override the last clue verdict, credit a specific player, adjust a player's score, or reassign board control.",
            properties: [
                "action": prop("string", "One of: credit_correct, mark_incorrect, adjust_score, give_board_control."),
                "player_id": prop("string", "Target player ID."),
                "delta": prop("integer", "Dollar delta (positive or negative) for adjust_score.")
            ],
            required: ["action"]
        ),
        tool(
            name: "host_say",
            description: "Speak any custom line aloud in the host's configured TTS voice (and optionally show it on the TV stage banner).",
            properties: [
                "text": prop("string", "The exact line for the host to speak aloud."),
                "update_banner": prop("boolean", "Display the line on the TV stage banner (default true)."),
                "wait_for_completion": prop("boolean", "Wait until TTS finishes speaking before returning (default false).")
            ],
            required: ["text"]
        ),
        tool(
            name: "save_and_load_games",
            description: "List saved game slots, save the current game, save & quit to lobby, load a saved slot, or resume the auto-saved last session.",
            properties: [
                "action": prop("string", "One of: list, save, save_and_quit, load, resume_last."),
                "slot_name": prop("string", "Optional name when saving."),
                "slot_id": prop("string", "Slot ID when loading.")
            ],
            required: ["action"]
        )
    ]

    private static func prop(_ type: String, _ description: String) -> [String: Any] {
        ["type": type, "description": description]
    }

    private static func tool(
        name: String,
        description: String,
        properties: [String: Any],
        required: [String] = []
    ) -> [String: Any] {
        var schema: [String: Any] = [
            "type": "object",
            "properties": properties
        ]
        if !required.isEmpty {
            schema["required"] = required
        }
        return [
            "name": name,
            "description": description,
            "inputSchema": schema
        ]
    }
}
