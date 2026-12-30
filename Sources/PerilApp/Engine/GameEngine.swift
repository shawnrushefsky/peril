import Foundation
import SwiftUI
import Darwin

@MainActor
public final class GameEngine: ObservableObject {
    // MARK: - Published Core State

    @Published public private(set) var hostToken: String
    @Published public private(set) var phase: GamePhase = .lobby {
        didSet {
            if phase != oldValue {
                privateCommandCaption = nil
                micActivityUntilEpochMs = nil
            }
        }
    }
    @Published public private(set) var round: RoundKind = .single
    @Published public var selectedBoard: GameBoard
    @Published public private(set) var activeSingleCategories: [TriviaCategory] = []
    @Published public private(set) var activeDoubleCategories: [TriviaCategory] = []

    @Published public private(set) var players: [Player] = []
    @Published public private(set) var selectingPlayerId: String?
    @Published public private(set) var lastCategoryIndex: Int?
    @Published public private(set) var roundIntroCategoryIndex: Int = -1
    @Published public private(set) var introSpotlightPlayerId: String?
    @Published public private(set) var activeClue: ActiveClueContext?
    @Published public private(set) var lastCompletedClue: ActiveClueContext?
    @Published public private(set) var finalContext: FinalPerilContext?
    @Published public private(set) var tournament: TournamentState?
    @Published public private(set) var hostBannerText: String?
    @Published public private(set) var highlightedCategoryIndex: Int?
    @Published public private(set) var highlightedClueIndex: Int?
    @Published public private(set) var buzzerLockoutUntilEpochMs: [String: Int64] = [:]
    @Published public private(set) var isProcessingVoiceCommand: Bool = false
    @Published public private(set) var isWarmingUpShow: Bool = false
    @Published public private(set) var warmUpStatus: String = ""
    @Published public private(set) var warmUpProgress: Double = 0.0
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var voiceRetryNonce: Int = 0
    @Published public private(set) var resumableSession: SavedGameSession?
    @Published public private(set) var savedGameSlots: [SavedGameSlot] = []
    @Published public private(set) var eventLog: [String] = []

    @Published public private(set) var readyRoom: PlayerReadyRoom?
    @Published public private(set) var phoneGroupPlay = false
    private var groupStartTask: Task<Void, Never>?
    private var readyPlayers: Set<String> = []
    private var leavingSeries: Set<String> = []
    private var readyRoomID = UUID()
    private var readyRoster: Set<String> = []
    private var groupStartQueue: [String] = []
    private var linkedTournamentBoards: [GameBoard] = []
    private var groupStartGames = 1
    private var groupStartSeriesTitle: String?
    private var groupActivityTask: Task<Void, Never>?
    private var groupActivityKey: String?
    private var boardPickToken = UUID()
    private var finalWagerEndsAt: Int64?
    private var pausedWagerMs: Int64?
    private var finalWagerTask: Task<Void, Never>?
    private var finalWagersWereHeld = false

    public var finalWagersWaitingForReviews: Bool { !reviewsHoldingFinalWagers.isEmpty }

    private var reviewsHoldingFinalWagers: Set<UUID> {
        guard phase == .finalCategoryWager else { return [] }
        let reviews = pendingRulings.values.filter { $0.clueId != nil && player(id: $0.playerId) != nil }
        // Keep the opportunity to challenge open when a pending offer could change who can play Final.
        let offered = reviews.filter { $0.stage == .offered }
        let possibleCredits = Dictionary(grouping: offered, by: \.playerId).mapValues {
            $0.reduce(0) { $0 + 2 * $1.stake }
        }
        let mayQualify = Set(players.filter {
            $0.score <= 0 && $0.score + (possibleCredits[$0.id] ?? 0) > 0
        }.map(\.id))
        return Set(reviews.filter { $0.stage != .offered || mayQualify.contains($0.playerId) }.map(\.id))
    }

    @Published private var pendingRulings: [UUID: PendingRuling] = [:]
    private var rulingTimers: [UUID: Task<Void, Never>] = [:]
    @Published public private(set) var rulingAnnouncement: String?
    private var rulingAnnouncementTimer: Task<Void, Never>?
    private var rulingSpeechQueue: [String] = []
    private var rulingSpeechTask: Task<Void, Never>?
    private var pendingRulingBoardControl: String?
    private var gameResultAnnounced = false
    public var hasActiveRulingReviews: Bool { pendingRulings.values.contains { $0.stage != .offered } }
    private var connectedPodiumIds: Set<String> = []
    private var playerSeatTokens: [String: String] = [:]
    private var restoredSeatIds: Set<String> = []
    private var privateCommandCaption: (playerId: String, text: String)?
    private let questionBank: QuestionBankStore?
    private let boardLookup: ((String) -> GameBoard?)?
    @Published public private(set) var micActivityUntilEpochMs: Int64?

    // Network URLs populated by LocalGameServer
    @Published public var joinURL: String = "http://localhost:8080"
    @Published public var httpsJoinURL: String?
    @Published public var tvWebURL: String = "http://localhost:8080/tv"
    @Published public var hostRemoteURL: String = "http://localhost:8080/host"

    // MARK: - Dependencies

    public let settings: SettingsStore
    public let hostAudio: HostAudioService
    public let sfx: SoundEffectsEngine
    public let clueMedia: ClueMediaService
    public let judgeService: JudgeService
    public let sttService: STTService
    public let voiceCommandParser: VoiceCommandParser
    public let aiContestantService: AIContestantService
    public let hostPromptSynthesizer: HostPromptSynthesizerService

    /// Broadcast hook wired by LocalGameServer to push live state & SFX to all WebSocket clients.
    public var onBroadcastState: ((PublicGameSnapshot, String?, String?) -> Void)?
    var onRestorePodiums: ((Set<String>) -> Void)?
    public var onNotifyPlayerLockout: ((String, Int) -> Void)?
    public var onHostTokenChanged: (() -> Void)?

    private var timerTask: Task<Void, Never>?
    private var speechFlowTask: Task<Void, Never>?
    private var voiceCommandTask: Task<Void, Never>?
    private var noWinnerPrefetchTask: Task<Void, Never>?
    private var livePreviewSTTTask: Task<Void, Never>?
    private var lobbyWarmUpTask: Task<Void, Never>?
    private var preShowWarmUpTask: Task<Void, Never>?
    private var hostPromptSynthesisTask: Task<Void, Never>?
    private var aiActionTask: Task<Void, Never>?
    private var aiFinalTask: Task<Void, Never>?
    private var aiThoughtTasksByPlayerId: [String: Task<AIClueThought?, Never>] = [:]
    private var aiResolvedThoughtsByPlayerId: [String: AIClueThought] = [:]
    /// Scales AI reaction/thinking delays (`1.0` for natural live pacing; lowered in unit tests).
    public var aiTimingScale: Double = 1.0
    /// Optional deterministic override used ONLY by offline zero-LLM fallback in unit tests.
    public var aiForcedKnowledgeOutcome: Bool? = nil
    private var warmedLocalModelKey: String?
    private var pausedRemainingMs: Int64?
    private var prePauseBannerText: String?
    private var pausedDuringFinalClueRead: Bool = false
    private let savedSessionURL: URL?
    private let savedGamesDirectory: URL?
    private var prefetchedDoubleAhead = false
    private var prefetchedFinalAhead = false
    private var latestClipIdForWeb: String?
    public private(set) var streakByPlayerId: [String: Int] = [:]
    public private(set) var narrativeTracker = GameNarrativeTracker()
    private var boardVoiceRetryCount: Int = 0
    private var wagerVoiceRetryCount: Int = 0
    private var lastClueTransitionStyle: ClueTransitionStyle?

    public init(
        settings: SettingsStore,
        initialBoard: GameBoard = BundledBoards.openingNightBoard(),
        hostAudio: HostAudioService? = nil,
        sfx: SoundEffectsEngine? = nil,
        clueMedia: ClueMediaService = ClueMediaService(),
        judgeService: JudgeService = JudgeService(),
        sttService: STTService = STTService(),
        voiceCommandParser: VoiceCommandParser = VoiceCommandParser(),
        aiContestantService: AIContestantService = AIContestantService(),
        hostPromptSynthesizer: HostPromptSynthesizerService = HostPromptSynthesizerService(),
        questionBank: QuestionBankStore? = nil,
        boardLookup: ((String) -> GameBoard?)? = nil,
        savedSessionURL: URL? = nil,
        savedGamesDirectory: URL? = nil
    ) {
        self.settings = settings
        self.questionBank = questionBank
        self.boardLookup = boardLookup
        self.selectedBoard = initialBoard
        self.hostAudio = hostAudio ?? HostAudioService()
        self.sfx = sfx ?? SoundEffectsEngine(customSoundsDirectory: settings.customSoundsDirectory)
        self.clueMedia = clueMedia
        self.judgeService = judgeService
        self.sttService = sttService
        self.voiceCommandParser = voiceCommandParser
        self.aiContestantService = aiContestantService
        self.hostPromptSynthesizer = hostPromptSynthesizer
        let resolvedSessionURL = savedSessionURL
            ?? (settings.persistToDisk ? settings.appSupportDirectory.appendingPathComponent("saved_session.json") : nil)
        let resolvedSavesDir = savedGamesDirectory
            ?? (settings.persistToDisk ? settings.appSupportDirectory.appendingPathComponent("SavedGames", isDirectory: true) : nil)
        self.savedSessionURL = resolvedSessionURL
        self.savedGamesDirectory = resolvedSavesDir
        let loadedSession = Self.loadSavedSession(from: resolvedSessionURL)
        if let loadedSession { questionBank?.recoverRecentPlay(from: loadedSession) }
        self.resumableSession = loadedSession
        self.savedGameSlots = Self.loadSavedGameSlots(from: resolvedSavesDir)
        // Reuse saved hostToken on launch so an already-open phone Host Remote stays paired across restarts!
        self.hostToken = loadedSession?.hostToken ?? Self.generateHostToken()
        self.activeSingleCategories = initialBoard.singleRound
        self.activeDoubleCategories = initialBoard.doubleRound
        syncAudioSettings(autoStartLobby: false)
    }

    public func syncAudioSettings(autoStartLobby: Bool = false) {
        sfx.isEnabled = settings.soundEffectsEnabled
        sfx.lobbyMusicEnabled = settings.lobbyMusicEnabled
        sfx.sfxVolume = Float(settings.sfxVolume)
        sfx.musicVolume = Float(settings.musicVolume)
        if !settings.soundEffectsEnabled || !settings.lobbyMusicEnabled || phase != .lobby {
            sfx.stopLobbyMusic()
        } else if autoStartLobby && phase == .lobby {
            sfx.startLobbyMusic()
        }
    }

    public func toggleLobbyMusic() {
        settings.lobbyMusicEnabled.toggle()
        syncAudioSettings(autoStartLobby: true)
    }

    // MARK: - Computed Helpers

    public var currentCategories: [TriviaCategory] {
        switch round {
        case .single: return activeSingleCategories
        case .double: return activeDoubleCategories
        case .final: return []
        }
    }

    private func updateCurrentCategories(_ mutate: (inout [TriviaCategory]) -> Void) {
        switch round {
        case .single: mutate(&activeSingleCategories)
        case .double: mutate(&activeDoubleCategories)
        case .final: break
        }
    }

    public func player(id: String?) -> Player? {
        guard let id else { return nil }
        return players.first(where: { $0.id == id })
    }

    public var currentMaxDailyDoubleWager: Int? {
        guard let clue = activeClue, clue.isDailyDouble,
              let pid = clue.dailyDoublePlayerId,
              let p = player(id: pid) else { return nil }
        return max(p.score, round.maxDailyDoubleMinimum)
    }

    public func maxFinalWager(for playerId: String) -> Int {
        guard let p = player(id: playerId) else { return 0 }
        return p.score > 0 ? p.score : 1000
    }

    public func currentLLMConfig() -> LLMConfig? {
        let cfg = settings.makeActiveLLMConfig()
        return cfg.isConfigured ? cfg : nil
    }

    public func currentSTTConfig() -> STTConfig {
        let sttKey = settings.customSTTAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return STTConfig(
            preferredProvider: settings.sttProvider,
            geminiAPIKey: settings.geminiAPIKey,
            geminiModel: settings.geminiModel,
            openAIAPIKey: settings.openAIAPIKey,
            elevenLabsAPIKey: settings.elevenLabsAPIKey,
            openAISTTModel: settings.openAISTTModel,
            elevenLabsSTTModel: settings.elevenLabsSTTModel,
            customSTTEndpointURL: settings.customSTTEndpointURL,
            customSTTAPIKey: sttKey.isEmpty ? settings.customLLMAPIKey : sttKey,
            customSTTModel: settings.customSTTModel,
            customSTTAuthStyle: settings.customSTTAuthStyle
        )
    }

    public func currentTTSConfig() -> TTSConfig {
        settings.makeActiveTTSConfig()
    }

    public func updateHostSpeechSpeed(_ speed: Double) {
        let clamped = (min(1.35, max(0.85, speed)) * 20).rounded() / 20
        settings.voiceSpeed = clamped
        hostAudio.setLivePlaybackRate(clamped)
        broadcast()
    }

    // MARK: - Player Lobby Management

    func canClaimSeat(_ playerId: String, token: String?) -> Bool {
        if let expected = playerSeatTokens[playerId] { return token == expected }
        return !restoredSeatIds.contains(playerId)
    }

    func seatToken(for playerId: String) -> String {
        if let token = playerSeatTokens[playerId] { return token }
        let token = UUID().uuidString
        playerSeatTokens[playerId] = token
        persistSessionSnapshotIfNeeded()
        return token
    }

    @discardableResult
    public func registerOrReconnectPlayer(
        existingId: String?,
        name: String,
        colorHex: String?,
        signatureDataURL: String?,
        spokenName: String? = nil,
        occupation: String? = nil,
        fromPodium: Bool = false
    ) -> Result<Player, EngineError> {
        let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
        guard !cleanName.isEmpty else {
            return .failure(.invalidInput("Please enter your name."))
        }
        let cleanSpoken: String? = {
            guard let raw = spokenName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            return String(raw.prefix(36))
        }()
        let cleanOccupation: String? = {
            guard let raw = occupation?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            return String(raw.prefix(60))
        }()

        if let existingId, let idx = players.firstIndex(where: { $0.id == existingId }) {
            if fromPodium { connectedPodiumIds.insert(existingId) }
            players[idx].name = cleanName
            players[idx].isConnected = true
            if let c = colorHex, !c.isEmpty { players[idx].colorHex = c }
            if let sig = signatureDataURL, !sig.isEmpty { players[idx].signatureDataURL = sig }
            if spokenName != nil { players[idx].spokenName = cleanSpoken }
            if occupation != nil { players[idx].occupation = cleanOccupation }
            log("\(cleanName) reconnected.")
            broadcast()
            if phase == .lobby { warmUpStudioInBackground() }
            return .success(players[idx])
        }

        // Also allow reconnect by exact name match (case-insensitive) among human contestants only
        // so a human sharing a preset name with an AI opponent never hijacks the AI's podium.
        if let idx = players.firstIndex(where: { !$0.isAI && $0.name.caseInsensitiveCompare(cleanName) == .orderedSame }) {
            if fromPodium { connectedPodiumIds.insert(players[idx].id) }
            players[idx].isConnected = true
            if let c = colorHex, !c.isEmpty { players[idx].colorHex = c }
            if let sig = signatureDataURL, !sig.isEmpty { players[idx].signatureDataURL = sig }
            if spokenName != nil { players[idx].spokenName = cleanSpoken }
            if occupation != nil { players[idx].occupation = cleanOccupation }
            log("\(cleanName) rejoined.")
            broadcast()
            if phase == .lobby { warmUpStudioInBackground() }
            return .success(players[idx])
        }

        guard players.count < settings.maxPlayers else {
            return .failure(.roomFull(settings.maxPlayers))
        }

        let palette = ["#F5B700", "#00D2FF", "#FF5A7E", "#4EE198", "#B47BFF", "#FF944D"]
        let assignedColor = (colorHex?.isEmpty == false) ? colorHex! : palette[players.count % palette.count]
        let player = Player(
            name: cleanName,
            spokenName: cleanSpoken,
            occupation: cleanOccupation,
            colorHex: assignedColor,
            score: 0,
            isConnected: true,
            signatureDataURL: signatureDataURL
        )
        if fromPodium { connectedPodiumIds.insert(player.id) }
        players.append(player)
        if selectingPlayerId == nil {
            selectingPlayerId = player.id
        }
        log("\(player.name) joined the game" + (cleanOccupation.map { " (\($0))." } ?? "."))
        broadcast()
        if phase == .lobby {
            warmUpStudioInBackground()
        }
        return .success(player)
    }

    /// Updates a player's optional career/bio shown & spoken during the show-style announcer intro.
    public func setPlayerOccupation(playerId: String, occupation: String?) {
        guard let idx = players.firstIndex(where: { $0.id == playerId }) else { return }
        let trimmed = occupation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        players[idx].occupation = trimmed.isEmpty ? nil : String(trimmed.prefix(60))
        if let occ = players[idx].occupation {
            log("Updated career/bio for \(players[idx].name) → \"\(occ)\".")
        } else {
            log("Cleared career/bio for \(players[idx].name).")
        }
        broadcast()
        if phase == .lobby {
            warmUpStudioInBackground()
        }
    }

    /// Updates a player's phonetic pronunciation override without changing their on-screen display name.
    public func setPlayerSpokenName(playerId: String, spokenName: String?) {
        guard let idx = players.firstIndex(where: { $0.id == playerId }) else { return }
        let trimmed = spokenName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        players[idx].spokenName = trimmed.isEmpty ? nil : String(trimmed.prefix(36))
        log("Updated pronunciation for \(players[idx].name) → \"\(players[idx].effectiveSpokenName)\".")
        broadcast()
        if phase == .lobby {
            warmUpStudioInBackground()
        }
    }

    /// Resolves a player's spoken name-pronunciation clip into a phonetic respelling, saves it if joined,
    /// and speaks a short host confirmation when in the lobby so the player can hear it right away.
    public func teachPlayerNamePronunciation(
        playerId: String?,
        displayName: String,
        audioData: Data?,
        mimeType: String,
        transcriptHint: String?
    ) async -> JudgeService.NamePronunciationResolution {
        let resolvedDisplay: String
        if let pid = playerId, let existing = player(id: pid) {
            resolvedDisplay = existing.name
        } else {
            let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            resolvedDisplay = trimmed.isEmpty ? "Player" : trimmed
        }

        let resolution = await judgeService.resolveNamePronunciation(
            displayName: resolvedDisplay,
            audioData: audioData,
            mimeType: mimeType,
            transcriptHint: transcriptHint,
            sttService: sttService,
            sttConfig: currentSTTConfig(),
            llmConfig: currentLLMConfig()
        )

        if let pid = playerId, player(id: pid) != nil {
            setPlayerSpokenName(playerId: pid, spokenName: resolution.spokenName)
        }

        if phase == .lobby {
            testPlayerSpokenName(displayName: resolvedDisplay, spokenName: resolution.spokenName)
        }
        return resolution
    }

    /// Plays a brief host voice greeting using the player's phonetic pronunciation (lobby only so it never interrupts live clues).
    public func testPlayerSpokenName(displayName: String, spokenName: String?) {
        guard phase == .lobby else { return }
        let cleanSpoken = spokenName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let target = cleanSpoken.isEmpty ? displayName.trimmingCharacters(in: .whitespacesAndNewlines) : cleanSpoken
        guard !target.isEmpty else { return }
        speechFlowTask?.cancel()
        speechFlowTask = Task { @MainActor [weak self] in
            await self?.speakHost("Welcome to Peril, \(target)!")
        }
    }

    /// Applies any player phonetic `spokenName` overrides right before sending text to TTS,
    /// leaving on-screen TV and podium display spellings untouched.
    public func spokenTextForTTS(_ text: String) -> String {
        Player.applySpokenNameSubstitutions(to: text, players: players)
    }

    public func markPlayerDisconnected(_ playerId: String) {
        connectedPodiumIds.remove(playerId)
        if let idx = players.firstIndex(where: { $0.id == playerId }) {
            players[idx].isConnected = false
            readyPlayers.remove(playerId)
            broadcast()
        }
    }

    public func removePlayer(_ playerId: String) {
        connectedPodiumIds.remove(playerId)
        players.removeAll { $0.id == playerId }
        readyPlayers.remove(playerId)
        if selectingPlayerId == playerId {
            selectingPlayerId = players.first?.id
        }
        broadcast()
    }

    public func addLocalTestPlayer(name: String? = nil) {
        let fallbackNames = ["Alex", "Ken", "Jennings", "Amy", "Brad", "James"]
        let chosen = name ?? fallbackNames[players.count % fallbackNames.count]
        _ = registerOrReconnectPlayer(existingId: nil, name: chosen, colorHex: nil, signatureDataURL: nil)
    }

    /// True when at least one contestant is registered and every contestant is an AI player (0 humans).
    public var isAllAIGame: Bool {
        !players.isEmpty && players.allSatisfy(\.isAI)
    }

    /// Replaces the current lobby roster with `count` AI contestants (rotating across configured models)
    /// for an All-AI exhibition match.
    @discardableResult
    public func setUpAllAIExhibition(count: Int = 3, difficulty: AIPlayerDifficulty = .club) -> [Player] {
        guard phase == .lobby else { return [] }
        players = []
        selectingPlayerId = nil
        let added = fillWithAIPlayers(targetCount: count, difficulty: difficulty)
        log("Set up All-AI exhibition match with \(added.count) AI contestants.")
        broadcast()
        return added
    }

    public var canAddAIPlayerNow: Bool {
        guard players.count < settings.maxPlayers else { return false }
        switch phase {
        case .finalCategoryWager, .finalClueAnswering, .finalReveal, .gameOver:
            return false
        default:
            return true
        }
    }

    @discardableResult
    public func addAIPlayer(
        difficulty: AIPlayerDifficulty = .club,
        name: String? = nil,
        occupation: String? = nil,
        llmProvider: LLMProviderKind? = nil,
        llmModel: String? = nil
    ) -> Result<Player, EngineError> {
        switch phase {
        case .finalCategoryWager, .finalClueAnswering, .finalReveal, .gameOver:
            return .failure(.invalidInput("Cannot add AI players during Final Peril or after the game ends."))
        default:
            break
        }
        guard players.count < settings.maxPlayers else {
            return .failure(.roomFull(settings.maxPlayers))
        }

        let usedNames = Set(players.map { $0.name.lowercased() })
        let usedColors = Set(players.map { $0.colorHex.uppercased() })
        let nextPreset = AIPlayerPreset.roster.first { !usedNames.contains($0.name.lowercased()) }

        let chosenName: String = {
            if let custom = name?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                return String(custom.prefix(20))
            }
            if let preset = nextPreset { return preset.name }
            var idx = players.count + 1
            while usedNames.contains("bot \(idx)") { idx += 1 }
            return "Bot \(idx)"
        }()

        let chosenOccupation: String? = {
            if let custom = occupation?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                return String(custom.prefix(60))
            }
            return nextPreset?.occupation
        }()

        let palette = ["#00D2FF", "#FF5A7E", "#4EE198", "#B47BFF", "#FF944D", "#F5B700"]
        let chosenColor: String = {
            if let preset = nextPreset, !usedColors.contains(preset.colorHex.uppercased()) {
                return preset.colorHex
            }
            if let unused = palette.first(where: { !usedColors.contains($0.uppercased()) }) {
                return unused
            }
            return palette[players.count % palette.count]
        }()

        // If no explicit model was supplied, bind to the next configured LLM option (rotating across
        // models when multiple AI opponents are added to solo or multi-human games).
        let resolvedProvider: LLMProviderKind?
        let resolvedModel: String?
        if let llmProvider {
            resolvedProvider = llmProvider
            let trimmed = llmModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            resolvedModel = trimmed.isEmpty ? settings.makeLLMConfig(for: llmProvider).model : trimmed
        } else {
            let modelOpts = settings.availableAIModelOptions()
            if !modelOpts.isEmpty {
                let existingAICount = players.filter(\.isAI).count
                let chosenOpt = modelOpts[existingAICount % modelOpts.count]
                resolvedProvider = chosenOpt.provider
                resolvedModel = chosenOpt.model
            } else {
                resolvedProvider = nil
                resolvedModel = nil
            }
        }

        let aiPlayer = Player(
            name: chosenName,
            occupation: chosenOccupation,
            colorHex: chosenColor,
            score: 0,
            isConnected: true,
            isAI: true,
            aiDifficulty: difficulty,
            aiLLMProvider: resolvedProvider,
            aiLLMModel: resolvedModel
        )
        players.append(aiPlayer)
        if selectingPlayerId == nil {
            selectingPlayerId = aiPlayer.id
        }
        let modelTag = aiPlayer.aiModelShortLabel ?? "Offline Fallback"
        log("Added AI contestant \(aiPlayer.name) (\(modelTag) · \(difficulty.shortBadge)).")
        broadcast()
        if phase == .lobby {
            warmUpStudioInBackground()
        }
        return .success(aiPlayer)
    }

    /// Fills open podiums up to `targetCount` (default 3 for a classic Jeopardy trio) with AI contestants
    /// so a solo human player can jump straight into a full 3-player game.
    /// When multiple models are configured, assigns distinct models across the AI opponents automatically!
    @discardableResult
    public func fillWithAIPlayers(targetCount: Int = 3, difficulty: AIPlayerDifficulty = .club) -> [Player] {
        let cap = min(max(1, targetCount), settings.maxPlayers)
        let modelPool = settings.availableAIModelOptions()
        var added: [Player] = []
        var offset = players.filter(\.isAI).count
        while players.count < cap {
            let opt = modelPool.isEmpty ? nil : modelPool[offset % modelPool.count]
            switch addAIPlayer(
                difficulty: difficulty,
                llmProvider: opt?.provider,
                llmModel: opt?.model
            ) {
            case .success(let p):
                added.append(p)
                offset += 1
            case .failure:
                return added
            }
        }
        return added
    }

    public func setAIPlayerDifficulty(playerId: String, difficulty: AIPlayerDifficulty) {
        guard let idx = players.firstIndex(where: { $0.id == playerId && $0.isAI }) else { return }
        players[idx].aiDifficulty = difficulty
        log("Set \(players[idx].name) buzzer speed to \(difficulty.displayName).")
        broadcast()
    }

    public func setAIPlayerModel(playerId: String, provider: LLMProviderKind?, model: String?) {
        guard let idx = players.firstIndex(where: { $0.id == playerId && $0.isAI }) else { return }
        players[idx].aiLLMProvider = provider
        let clean = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        players[idx].aiLLMModel = (clean?.isEmpty == false) ? clean : nil
        let label = players[idx].aiModelShortLabel ?? "Auto (Active LLM)"
        log("Set \(players[idx].name) model to \(label).")
        broadcast()
    }

    public func resolveAILLMConfig(for ai: Player) -> LLMConfig? {
        settings.resolveLLMConfig(forAIPlayer: ai)
    }

    // MARK: - Game Lifecycle

    public func selectBoard(_ board: GameBoard) {
        if selectedBoard.id != board.id { clearReadyVotes() }
        selectedBoard = board
        if phase == .lobby || phase == .gameOver {
            activeSingleCategories = resetUsage(board.singleRound)
            activeDoubleCategories = resetUsage(board.doubleRound)
            broadcast()
            if phase == .lobby {
                warmUpStudioInBackground()
            }
        }
    }

    private func localModelWarmKey(for config: LLMConfig?) -> String? {
        guard let config, config.provider.isLocal, config.isConfigured else { return nil }
        return "\(config.provider.rawValue)|\(config.customBaseURL ?? "")|\(config.model)"
    }

    /// Automatically combines the user's custom host prompt with empirical Jeopardy! transcript
    /// insights via the configured smart model (`makeSmartPromptSynthesisLLMConfig`) whenever the
    /// user's host configuration has changed and hasn't been compiled yet.
    public func ensureCompiledHostPersonaIfNeeded() {
        guard !settings.isHostPromptCompiledForCurrentProfile else { return }
        guard let smartCfg = settings.makeSmartPromptSynthesisLLMConfig(), smartCfg.isConfigured else { return }

        let rawProfile = settings.rawHostProfile
        let smartLabel = settings.smartPromptSynthesizerDisplayLabel

        hostPromptSynthesisTask?.cancel()
        hostPromptSynthesisTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let compiled = try await self.hostPromptSynthesizer.synthesize(
                    profile: rawProfile,
                    smartLLMConfig: smartCfg,
                    sourceModelLabel: smartLabel
                )
                guard !Task.isCancelled else { return }
                if self.settings.rawHostProfile.personaSourceSignature == rawProfile.personaSourceSignature {
                    self.settings.applyCompiledHostPersona(compiled, for: rawProfile)
                    self.log("Synthesized broadcast host prompt for \(rawProfile.name) using \(compiled.sourceModel).")
                }
            } catch {
                // Non-fatal: deterministic broadcast template remains active seamlessly
            }
        }
    }

    /// Quietly warms local LLM weights into GPU memory and pre-generates the opening host monologue,
    /// Single Peril category intros, and common player rulings while contestants scan the lobby QR code.
    public func warmUpStudioInBackground() {
        ensureCompiledHostPersonaIfNeeded()

        let llmCfg = currentLLMConfig()
        let ttsCfg = currentTTSConfig()
        let isLocalLLM = (llmCfg?.provider.isLocal == true && llmCfg?.isConfigured == true)
        let isLocalKokoro = (settings.hostVoiceEnabled && ttsCfg.provider == .kokoro && ttsCfg.isConfigured)
        guard isLocalLLM || isLocalKokoro else { return }

        let hostProfile = settings.activeHostProfile
        let boardTitle = selectedBoard.title
        let categories = selectedBoard.singleRound
        let currentPlayers = players
        let playerNames = currentPlayers.map(\.name)
        let contestantBeats = Player.buildContestantIntroSequence(players: currentPlayers, includeWithoutBio: phoneGroupPlay)
        let modelKey = localModelWarmKey(for: llmCfg)

        lobbyWarmUpTask?.cancel()
        lobbyWarmUpTask = Task { @MainActor [weak self] in
            guard let self else { return }

            if let llmCfg, isLocalLLM, self.warmedLocalModelKey != modelKey {
                let ok = await self.judgeService.warmUpLocalModel(config: llmCfg)
                guard !Task.isCancelled else { return }
                if ok {
                    self.warmedLocalModelKey = modelKey
                }
            }

            // Pre-generate & cache opening host monologue text while sitting in the lobby
            let introLine = await self.judgeService.generateHostIntro(
                hostProfile: hostProfile,
                boardTitle: boardTitle,
                playerNames: playerNames,
                contestantsAlreadyIntroduced: !contestantBeats.isEmpty,
                llmConfig: llmCfg,
                maxWaitSeconds: isLocalLLM ? 12.0 : nil
            )
            guard !Task.isCancelled, self.phase == .lobby else { return }

            // Pre-synthesize contestant roll call, opening monologue, Single Peril category intros, and common player rulings
            if self.settings.hostVoiceEnabled && ttsCfg.isConfigured {
                var warmQueue: [String] = contestantBeats.map(\.line)
                warmQueue.append(introLine)
                warmQueue.append(contentsOf: categories.map(\.spokenIntroduction))
                warmQueue.append(contentsOf: hostProfile.prewarmableStudioLines(playerNames: playerNames))
                let spokenQueue = warmQueue.map { self.spokenTextForTTS($0) }
                self.hostAudio.prefetch(texts: spokenQueue, config: ttsCfg, maxConcurrent: 1, replaceExisting: true)
            }
            self.clueMedia.prefetch(categories: categories, elevenLabsAPIKey: self.settings.elevenLabsAPIKey)
        }
    }

    public func tournamentCumulativeScore(for playerId: String) -> Int {
        let live = player(id: playerId)?.score ?? 0
        guard let t = tournament else { return live }
        return t.cumulativeTotal(for: playerId, liveScore: live)
    }

    /// Rotates the secret host-only token so any previously scanned /host QR link is invalidated.
    public func rotateHostToken() {
        hostToken = Self.generateHostToken()
        onHostTokenChanged?()
        log("Rotated Host Remote QR token.")
    }

    public func enableGroupStart(games: Int = 1, linkedBoards: [GameBoard] = []) {
        guard phase == .lobby else { return }
        let queue = setUpLinkedTournament(games: games, linkedBoards: linkedBoards)
        let boardIDs = queue.map(\.id)
        if !phoneGroupPlay || games != groupStartGames || boardIDs != groupStartQueue {
            clearReadyVotes()
        }
        players.removeAll { !$0.isAI && $0.isConnected && !connectedPodiumIds.contains($0.id) }
        if player(id: selectingPlayerId) == nil { selectingPlayerId = players.first?.id }
        phoneGroupPlay = true
        groupStartGames = max(1, games)
        groupStartQueue = boardIDs
        groupStartSeriesTitle = queue.first?.seriesTitle
        broadcast()
    }

    public func startGame(tournamentGames: Int, linkedBoards: [GameBoard]) {
        guard !hasActiveRulingReviews else { return }
        let queue = setUpLinkedTournament(games: tournamentGames, linkedBoards: linkedBoards)
        startGame(tournamentGames: tournamentGames, queuedBoardIds: queue.map(\.id), seriesTitle: queue.first?.seriesTitle)
    }

    private func setUpLinkedTournament(games: Int, linkedBoards: [GameBoard]) -> [GameBoard] {
        linkedTournamentBoards = []
        guard games > 1, linkedBoards.count >= 2, let first = linkedBoards.first else { return [] }
        if first.id != selectedBoard.id { selectBoard(first) }
        linkedTournamentBoards = Array(linkedBoards.prefix(games))
        return linkedTournamentBoards
    }

    public func disableGroupStart() {
        guard phase == .lobby else { return }
        phoneGroupPlay = false
        clearReadyVotes()
        broadcast()
    }

    private func clearReadyVotes() {
        readyRoomID = UUID()
        readyPlayers.removeAll()
        readyRoster.removeAll()
        groupStartTask?.cancel()
        groupStartTask = nil
        readyRoom = nil
    }

    public func setGroupReady(playerId: String, roomID: UUID, ready: Bool) {
        guard readyRoom?.id == roomID, let p = player(id: playerId), !p.isAI,
              p.isConnected, connectedPodiumIds.contains(playerId), !leavingSeries.contains(playerId) else { return }
        if ready { readyPlayers.insert(playerId) }
        else { readyPlayers.remove(playerId) }
        broadcast()
    }

    public func leaveGroupSeries(playerId: String, roomID: UUID) {
        guard phase == .gameOver, readyRoom?.id == roomID,
              let p = player(id: playerId), !p.isAI, p.isConnected else { return }
        leavingSeries.insert(playerId)
        readyPlayers.remove(playerId)
        groupStartTask?.cancel()
        groupStartTask = nil
        readyRoom = nil
        broadcast()
    }

    private func refreshGroupStart() {
        let isNextGame = phase == .gameOver && tournament?.isComplete == false
        guard phoneGroupPlay, phase == .lobby || isNextGame else {
            if readyRoom != nil { clearReadyVotes() }
            return
        }
        let humans = players.filter { !$0.isAI && $0.isConnected && connectedPodiumIds.contains($0.id) && !leavingSeries.contains($0.id) }
        let roster = Set(humans.map(\.id))
        let activeReady = humans.filter { readyPlayers.contains($0.id) }.map(\.id)
        let canStart = !humans.isEmpty && activeReady.count == humans.count && (!isNextGame || !hasActiveRulingReviews)
        var deadline = readyRoom?.countdownEndsAt
        if roster != readyRoster {
            readyRoster = roster
            deadline = nil
            groupStartTask?.cancel()
            groupStartTask = nil
        }
        if canStart, groupStartTask == nil {
            let startTime = Self.nowEpochMs() + 5000
            deadline = startTime
            let boardID = selectedBoard.id
            let roomID = readyRoomID
            groupStartTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.readyRoom?.id == roomID,
                      self.readyRoom?.countdownEndsAt == startTime,
                      self.selectedBoard.id == boardID, self.readyRoster == roster,
                      self.readyRoom?.readyPlayerIds.count == roster.count,
                      self.phase == (isNextGame ? .gameOver : .lobby) else { return }
                if isNextGame {
                    self.startNextTournamentGame()
                } else {
                    self.startGame(tournamentGames: self.groupStartGames, queuedBoardIds: self.groupStartQueue,
                                   seriesTitle: self.groupStartSeriesTitle)
                }
            }
        } else if !canStart {
            deadline = nil
            groupStartTask?.cancel()
            groupStartTask = nil
        }
        let room = PlayerReadyRoom(id: readyRoomID, humanPlayerCount: humans.count, readyPlayerIds: activeReady,
                                   leavingPlayerIds: leavingSeries.sorted(), countdownEndsAt: deadline)
        if readyRoom != room { readyRoom = room }
    }

    public func passGroupPick(playerId: String, token: UUID) {
        guard token == boardPickToken else { return }
        passGroupPick(playerId: playerId)
    }

    private func passGroupPick(playerId: String) {
        guard phoneGroupPlay, phase == .board, !isPaused, selectingPlayerId == playerId,
              let index = players.firstIndex(where: { $0.id == playerId }) else { return }
        let seats = players[(index + 1)...] + players[..<index]
        guard let next = seats.first(where: { $0.isConnected || $0.isAI }) else { return }
        boardPickToken = UUID()
        selectingPlayerId = next.id
        hostBannerText = "\(next.name) has the next pick."
        broadcast()
        scheduleAIBoardSelectionIfNeeded()
    }

    private func refreshGroupActivity() {
        let candidate: (String, Int)?
        if phoneGroupPlay, !isPaused, phase == .board, let picker = player(id: selectingPlayerId), !picker.isAI,
           players.contains(where: { $0.id != picker.id && ($0.isAI || $0.isConnected) }) {
            let used = currentCategories.flatMap(\.clues).count(where: \.isUsed)
            candidate = ("pick-\(round)-\(used)-\(picker.id)-\(picker.isConnected)", picker.isConnected ? 45 : 12)
        } else if phoneGroupPlay, !isPaused, phase == .dailyDoubleWager,
                  let clue = activeClue, let p = player(id: clue.dailyDoublePlayerId), !p.isConnected, !p.isAI {
            candidate = ("wager-\(clue.clue.id)-\(p.id)", 20)
        } else {
            candidate = nil
        }
        guard candidate?.0 != groupActivityKey else { return }
        groupActivityTask?.cancel()
        groupActivityKey = candidate?.0
        guard let (key, delay) = candidate else { return }
        groupActivityTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.groupActivityKey == key else { return }
            if self.phase == .board, let id = self.selectingPlayerId {
                self.passGroupPick(playerId: id)
            } else if self.phase == .dailyDoubleWager {
                self.hostReturnToBoard()
            }
        }
    }

    public func resetToLobby(keepPlayers: Bool = true) {
        clearRulingReview()
        leavingSeries.removeAll()
        clearReadyVotes()
        cancelTimersAndSpeech()
        cancelAIThoughtTasks()
        clearPauseState()
        clearSavedSession()
        hostAudio.cancelPrefetch()
        prefetchedDoubleAhead = false
        prefetchedFinalAhead = false
        sfx.stopThinkingMusic()
        phase = .lobby
        round = .single
        roundIntroCategoryIndex = -1
        introSpotlightPlayerId = nil
        activeSingleCategories = resetUsage(selectedBoard.singleRound)
        activeDoubleCategories = resetUsage(selectedBoard.doubleRound)
        activeClue = nil
        lastCompletedClue = nil
        finalContext = nil
        tournament = nil
        highlightedCategoryIndex = nil
        highlightedClueIndex = nil
        lastCategoryIndex = nil
        buzzerLockoutUntilEpochMs = [:]
        streakByPlayerId = [:]
        narrativeTracker = GameNarrativeTracker()
        hostBannerText = nil
        if keepPlayers {
            for i in players.indices {
                players[i].score = 0
                players[i].usedSingleRoundPhrasingWarning = false
                players[i].stats = PlayerStats()
            }
            selectingPlayerId = players.first?.id
        } else {
            players = []
            selectingPlayerId = nil
        }
        log("Reset to lobby.")
        syncAudioSettings(autoStartLobby: true)
        broadcast()
    }

    public func startGame(
        tournamentGames: Int = 1,
        queuedBoardIds: [String] = [],
        seriesTitle: String? = nil
    ) {
        guard !hasActiveRulingReviews else { return }
        if phase == .lobby && phoneGroupPlay {
            players.removeAll { !$0.isAI && (!$0.isConnected || !connectedPodiumIds.contains($0.id)) }
        }
        guard !players.isEmpty else {
            hostBannerText = "Waiting for at least 1 player to join."
            broadcast()
            return
        }
        clearRulingReview()
        cancelTimersAndSpeech()
        clearPauseState()
        resumableSession = nil
        sfx.stopLobbyMusic()
        syncAudioSettings()
        activeSingleCategories = resetUsage(selectedBoard.singleRound)
        activeDoubleCategories = resetUsage(selectedBoard.doubleRound)
        for i in players.indices {
            players[i].score = 0
            players[i].usedSingleRoundPhrasingWarning = false
            players[i].stats = PlayerStats()
        }
        if tournamentGames > 1 {
            var scores: [String: [Int]] = [:]
            for p in players { scores[p.id] = [] }
            let resolvedSeriesTitle = seriesTitle ?? selectedBoard.seriesTitle
            tournament = TournamentState(
                totalGames: tournamentGames,
                currentGameNumber: 1,
                seriesTitle: resolvedSeriesTitle,
                queuedBoardIds: queuedBoardIds,
                gameScoresByPlayerId: scores,
                completedBoardIds: [],
                completedBoardTitles: [],
                hasRecordedCurrentGame: false,
                isComplete: false
            )
            let seriesLabel = resolvedSeriesTitle.map { "\"\($0)\" " } ?? ""
            log("Starting \(tournamentGames)-Game \(seriesLabel)Champion of Champions Tournament — Game 1: \(selectedBoard.title)")
        } else {
            tournament = nil
            log("Starting game: \(selectedBoard.title)")
        }
        round = .single
        selectingPlayerId = players.first(where: { !$0.isAI })?.id ?? players.first?.id
        lastCategoryIndex = nil
        streakByPlayerId = [:]
        narrativeTracker = GameNarrativeTracker()
        prefetchedDoubleAhead = false
        prefetchedFinalAhead = false
        beginRoundIntro(for: .single)
    }

    /// Launches the next game in an active multi-game Champion of Champions tournament,
    /// preserving all players and cumulative scores while resetting per-game scores to $0.
    public func startNextTournamentGame(board nextBoard: GameBoard? = nil) {
        guard !hasActiveRulingReviews, var t = tournament, !t.isComplete, t.currentGameNumber < t.totalGames else { return }
        guard players.contains(where: { !leavingSeries.contains($0.id) }) else { return }
        clearRulingReview()
        players.removeAll { leavingSeries.contains($0.id) }
        leavingSeries.removeAll()

        if let nextBoard {
            selectedBoard = nextBoard
        } else if let nextID = t.nextQueuedBoardId,
                  let queuedBoard = linkedTournamentBoards.first(where: { $0.id == nextID }) ?? boardLookup?(nextID) {
            selectedBoard = queuedBoard
        }

        cancelTimersAndSpeech()
        clearPauseState()
        hostAudio.cancelPrefetch()
        sfx.stopLobbyMusic()
        sfx.stopThinkingMusic()
        syncAudioSettings()

        t.currentGameNumber += 1
        t.hasRecordedCurrentGame = false
        tournament = t

        activeSingleCategories = resetUsage(selectedBoard.singleRound)
        activeDoubleCategories = resetUsage(selectedBoard.doubleRound)
        activeClue = nil
        lastCompletedClue = nil
        finalContext = nil
        highlightedCategoryIndex = nil
        highlightedClueIndex = nil
        buzzerLockoutUntilEpochMs = [:]
        streakByPlayerId = [:]
        narrativeTracker = GameNarrativeTracker()
        prefetchedDoubleAhead = false
        prefetchedFinalAhead = false

        for i in players.indices {
            players[i].score = 0
            players[i].usedSingleRoundPhrasingWarning = false
        }

        // Authentic comeback drama: player currently trailing in cumulative tournament total picks first!
        if let trailing = players.min(by: { t.priorTotal(for: $0.id) < t.priorTotal(for: $1.id) }) {
            selectingPlayerId = trailing.id
        } else {
            selectingPlayerId = players.first?.id
        }

        round = .single
        lastCategoryIndex = nil
        log("Starting Tournament Game \(t.currentGameNumber) of \(t.totalGames): \(selectedBoard.title)")
        beginRoundIntro(for: .single)
    }

    public func beginRoundIntro(for targetRound: RoundKind) {
        cancelTimersAndSpeech()
        sfx.stopThinkingMusic()
        round = targetRound
        activeClue = nil
        highlightedCategoryIndex = nil
        highlightedClueIndex = nil
        lastCategoryIndex = nil

        if targetRound == .double {
            // In authentic Jeopardy, the player in last place selects first in Double Peril!
            if let lowest = players.min(by: { $0.score < $1.score }) {
                selectingPlayerId = lowest.id
            }
        }

        if targetRound == .final {
            beginFinalPeril()
            return
        }

        phase = .roundIntro
        roundIntroCategoryIndex = -1
        introSpotlightPlayerId = nil
        ensureCompiledHostPersonaIfNeeded()
        let categories = currentCategories
        let selectorName = player(id: selectingPlayerId)?.name ?? "Player 1"
        let hostProfile = settings.activeHostProfile
        let llmCfg = currentLLMConfig()
        let ttsCfg = currentTTSConfig()
        let boardTitle = selectedBoard.title
        let contestantBeats = (targetRound == .single) ? Player.buildContestantIntroSequence(players: players, includeWithoutBio: phoneGroupPlay) : []

        let modelKey = localModelWarmKey(for: llmCfg)
        let needsModelWarmUp = (targetRound == .single && modelKey != nil && warmedLocalModelKey != modelKey)
        let isLocalKokoro = (settings.hostVoiceEnabled && ttsCfg.provider == .kokoro && ttsCfg.isConfigured)
        let firstSpokenClip = spokenTextForTTS(contestantBeats.first?.line ?? categories.first?.spokenIntroduction ?? "")
        let needsKokoroWarmUp = (
            targetRound == .single
            && isLocalKokoro
            && (!KokoroRuntimeManager.shared.state.isReady
                || (!firstSpokenClip.isEmpty && !ElevenLabsService.hasCachedAudio(for: firstSpokenClip, config: ttsCfg)))
        )

        if needsModelWarmUp || needsKokoroWarmUp {
            lobbyWarmUpTask?.cancel()
            isWarmingUpShow = true
            warmUpProgress = 0.12
            warmUpStatus = needsModelWarmUp
                ? "Loading \(llmCfg?.model ?? "local AI") into GPU memory…"
                : "Warming up Kokoro local voice studio…"
            hostBannerText = "Stand by — preparing studio stage…"
            broadcast()

            let playerNames = players.map(\.name)
            preShowWarmUpTask = Task { @MainActor [weak self] in
                guard let self else { return }

                // 1. Warm local LLM weights into GPU VRAM (bounded at 24s so we never stall indefinitely)
                if let llmCfg, needsModelWarmUp {
                    self.warmUpStatus = "Loading \(llmCfg.model) into GPU memory…"
                    self.warmUpProgress = 0.24
                    self.broadcast()
                    let warmed = await withTaskGroup(of: Bool.self) { group in
                        group.addTask { await self.judgeService.warmUpLocalModel(config: llmCfg) }
                        group.addTask {
                            try? await Task.sleep(for: .seconds(24))
                            return false
                        }
                        let first = await group.next() ?? false
                        group.cancelAll()
                        return first
                    }
                    guard !Task.isCancelled, self.phase == .roundIntro, self.isWarmingUpShow else { return }
                    if warmed {
                        self.warmedLocalModelKey = modelKey
                    }
                }

                // 2. Ensure local Kokoro server is live if selected
                if isLocalKokoro && !KokoroRuntimeManager.shared.state.isReady {
                    self.warmUpStatus = "Starting Kokoro local voice server…"
                    self.warmUpProgress = 0.44
                    self.broadcast()
                    KokoroRuntimeManager.shared.ensureReady(for: self.settings)
                    let deadline = Date().addingTimeInterval(15)
                    while !KokoroRuntimeManager.shared.state.isReady && Date() < deadline {
                        if Task.isCancelled || !self.isWarmingUpShow { return }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    guard !Task.isCancelled, self.phase == .roundIntro, self.isWarmingUpShow else { return }
                }

                // 3. Pre-generate opening host monologue text
                self.warmUpStatus = "Preparing host opening monologue…"
                self.warmUpProgress = 0.60
                self.broadcast()
                let preparedIntro = await self.judgeService.generateHostIntro(
                    hostProfile: hostProfile,
                    boardTitle: boardTitle,
                    playerNames: playerNames,
                    contestantsAlreadyIntroduced: !contestantBeats.isEmpty,
                    prewrittenIntro: self.selectedBoard.dialogueHelpers?.openingIntro,
                    boardDialogueHelpers: self.selectedBoard.dialogueHelpers,
                    judgeOnlyMode: self.settings.judgeOnlyMode,
                    llmConfig: llmCfg,
                    maxWaitSeconds: (llmCfg?.provider.isLocal == true) ? 6.0 : nil
                )
                guard !Task.isCancelled, self.phase == .roundIntro, self.isWarmingUpShow else { return }

                // 4. Pre-synthesize contestant roll call + opening monologue + first 2 category intros so airtime begins with 0ms latency
                let refreshedTTS = self.currentTTSConfig()
                if self.settings.hostVoiceEnabled && refreshedTTS.isConfigured && refreshedTTS.provider == .kokoro {
                    var priorityClips: [String] = contestantBeats.map(\.line)
                    priorityClips.append(preparedIntro)
                    priorityClips.append(contentsOf: categories.prefix(2).map(\.spokenIntroduction))
                    for (idx, clipText) in priorityClips.enumerated() {
                        guard !Task.isCancelled, self.phase == .roundIntro, self.isWarmingUpShow else { return }
                        if idx < contestantBeats.count {
                            self.warmUpStatus = "Pre-generating contestant introductions…"
                        } else if idx == contestantBeats.count {
                            self.warmUpStatus = "Pre-generating host opening voice…"
                        } else {
                            self.warmUpStatus = "Pre-generating category \(idx - contestantBeats.count) of \(categories.count)…"
                        }
                        self.warmUpProgress = 0.68 + 0.28 * (Double(idx) / Double(max(1, priorityClips.count)))
                        self.broadcast()
                        await self.hostAudio.warmClip(self.spokenTextForTTS(clipText), config: refreshedTTS)
                    }
                }

                // Also kick off photo/music media prefetch ahead of airtime
                self.clueMedia.prefetch(categories: categories, elevenLabsAPIKey: self.settings.elevenLabsAPIKey)

                guard !Task.isCancelled, self.phase == .roundIntro, self.isWarmingUpShow else { return }
                self.warmUpProgress = 1.0
                self.isWarmingUpShow = false
                self.warmUpStatus = ""
                self.launchRoundIntroPlayback(
                    targetRound: targetRound,
                    categories: categories,
                    selectorName: selectorName,
                    hostProfile: hostProfile,
                    llmCfg: llmCfg,
                    boardTitle: boardTitle,
                    pregeneratedIntro: preparedIntro,
                    playerNames: playerNames
                )
            }
            return
        }

        launchRoundIntroPlayback(
            targetRound: targetRound,
            categories: categories,
            selectorName: selectorName,
            hostProfile: hostProfile,
            llmCfg: llmCfg,
            boardTitle: boardTitle,
            pregeneratedIntro: nil,
            playerNames: players.map(\.name)
        )
    }

    /// Cancels any active pre-show studio warm-up and immediately rolls into Single Peril live.
    public func skipStudioWarmUp() {
        guard phase == .roundIntro, isWarmingUpShow else { return }
        preShowWarmUpTask?.cancel()
        preShowWarmUpTask = nil
        isWarmingUpShow = false
        warmUpStatus = ""
        warmUpProgress = 0.0
        let selectorName = player(id: selectingPlayerId)?.name ?? "Player 1"
        launchRoundIntroPlayback(
            targetRound: round,
            categories: currentCategories,
            selectorName: selectorName,
            hostProfile: settings.activeHostProfile,
            llmCfg: currentLLMConfig(),
            boardTitle: selectedBoard.title,
            pregeneratedIntro: nil,
            playerNames: players.map(\.name)
        )
    }

    private func launchRoundIntroPlayback(
        targetRound: RoundKind,
        categories: [TriviaCategory],
        selectorName: String,
        hostProfile: HostProfile,
        llmCfg: LLMConfig?,
        boardTitle: String,
        pregeneratedIntro: String?,
        playerNames: [String]
    ) {
        let contestantBeats = (targetRound == .single) ? Player.buildContestantIntroSequence(players: players, includeWithoutBio: phoneGroupPlay) : []
        let doubleIntroBanner: String = {
            if let customDouble = selectedBoard.dialogueHelpers?.doubleRoundIntro, !customDouble.isEmpty {
                let rendered = DialogueTemplateRenderer.render(customDouble, variables: ["selector": selectorName, "player": selectorName])
                if rendered.localizedCaseInsensitiveContains(selectorName) {
                    return rendered
                }
                let punctuated = (rendered.hasSuffix(".") || rendered.hasSuffix("!") || rendered.hasSuffix("?"))
                    ? rendered
                    : "\(rendered)."
                return "\(punctuated) \(selectorName) selects first."
            }
            return "It's time for Double Peril! Values are doubled, and \(selectorName) selects first."
        }()
        let initialBanner = targetRound == .single
            ? (contestantBeats.first?.line ?? pregeneratedIntro ?? hostProfile.fallbackIntro(boardTitle: boardTitle))
            : doubleIntroBanner
        introSpotlightPlayerId = nil
        hostBannerText = initialBanner
        playSFX(.boardFill)
        broadcast()

        // Pre-generate contestant roll call + remaining category intros + player-templated rulings + round clues in background
        let ttsCfg = currentTTSConfig()
        if settings.hostVoiceEnabled {
            var roundQueue = contestantBeats.map(\.line)
            roundQueue.append(contentsOf: categories.map(\.spokenIntroduction))
            roundQueue.append(contentsOf: DialogueTemplateRenderer.prewarmableTemplatedLines(
                boardHelpers: selectedBoard.dialogueHelpers,
                hostProfile: hostProfile,
                playerNames: playerNames
            ))
            roundQueue.append(contentsOf: hostProfile.prewarmableStudioLines(playerNames: playerNames))
            roundQueue.append(contentsOf: buildRoundPrefetchQueue(includeCategoryIntros: false, categories: categories))
            let spokenQueue = roundQueue.map { spokenTextForTTS($0) }
            hostAudio.prefetch(texts: spokenQueue, config: ttsCfg, maxConcurrent: 3, replaceExisting: true)
        }
        clueMedia.prefetch(categories: categories, elevenLabsAPIKey: settings.elevenLabsAPIKey)

        speechFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // Classic Jeopardy-style announcer contestant roll call when any player entered a career/bio!
            if targetRound == .single && !contestantBeats.isEmpty {
                for beat in contestantBeats {
                    guard !Task.isCancelled, self.phase == .roundIntro else { return }
                    self.introSpotlightPlayerId = beat.playerId
                    self.hostBannerText = beat.line
                    self.broadcast()
                    await self.playIntroBeat(beat.line, minimumMilliseconds: beat.playerId == nil ? 1250 : 1800)
                    guard !Task.isCancelled, self.phase == .roundIntro else { return }
                    try? await Task.sleep(for: .milliseconds(beat.playerId == nil ? 120 : 220))
                }
                self.introSpotlightPlayerId = nil
            }

            let introLine: String
            if let pregeneratedIntro {
                introLine = pregeneratedIntro
            } else if targetRound == .single {
                introLine = await self.judgeService.generateHostIntro(
                    hostProfile: hostProfile,
                    boardTitle: boardTitle,
                    playerNames: playerNames,
                    contestantsAlreadyIntroduced: !contestantBeats.isEmpty,
                    prewrittenIntro: self.selectedBoard.dialogueHelpers?.openingIntro,
                    boardDialogueHelpers: self.selectedBoard.dialogueHelpers,
                    judgeOnlyMode: self.settings.judgeOnlyMode,
                    llmConfig: llmCfg,
                    maxWaitSeconds: (llmCfg?.provider.isLocal == true) ? 2.5 : nil
                )
            } else {
                introLine = initialBanner
            }
            guard !Task.isCancelled, self.phase == .roundIntro else { return }
            self.hostBannerText = introLine
            self.broadcast()
            await self.playIntroBeat(introLine, minimumMilliseconds: 1400)
            guard !Task.isCancelled, self.phase == .roundIntro else { return }

            for (idx, cat) in categories.enumerated() {
                self.roundIntroCategoryIndex = idx
                self.hostBannerText = cat.spokenIntroduction
                self.broadcast()
                await self.playIntroBeat(cat.spokenIntroduction, minimumMilliseconds: 1400)
                if Task.isCancelled || self.phase != .roundIntro { return }
                try? await Task.sleep(for: .milliseconds(120))
            }

            guard !Task.isCancelled, self.phase == .roundIntro else { return }
            self.enterBoardPhase(announceSelector: true)
        }
    }

    public var canPause: Bool {
        phase != .lobby && phase != .gameOver && !isWarmingUpShow
    }

    private func clearPauseState() {
        isPaused = false
        pausedRemainingMs = nil
        prePauseBannerText = nil
        pausedDuringFinalClueRead = false
    }

    public func togglePause() {
        if isPaused {
            resumeGame()
        } else {
            pauseGame()
        }
    }

    /// Pauses live gameplay cleanly: freezes any active countdown clock, stops host/clue audio & music,
    /// shields the active clue on the TV to prevent peeking, and disables phone buzzers/mics until resumed.
    public func pauseGame() {
        guard !isPaused, canPause else { return }
        let now = Self.nowEpochMs()

        if phase == .buzzersOpen || phase == .playerAnswering {
            if let deadline = activeClue?.answerDeadlineEpochMs {
                pausedRemainingMs = max(1500, deadline - now)
            } else {
                pausedRemainingMs = nil
            }
            activeClue?.answerDeadlineEpochMs = nil
            if phase == .playerAnswering {
                activeClue?.micReady = false
            }
        } else if phase == .finalClueAnswering {
            if let deadline = finalContext?.answerDeadlineEpochMs {
                pausedRemainingMs = max(2000, deadline - now)
                pausedDuringFinalClueRead = false
            } else {
                pausedRemainingMs = nil
                pausedDuringFinalClueRead = true
            }
            finalContext?.answerDeadlineEpochMs = nil
        } else {
            pausedRemainingMs = nil
            pausedDuringFinalClueRead = false
        }

        prePauseBannerText = hostBannerText
        for (id, review) in pendingRulings {
            guard let deadline = review.deadline else { continue }
            pendingRulings[id]?.remaining = max(0, deadline - now)
            pendingRulings[id]?.deadline = nil
            rulingTimers[id]?.cancel()
        }
        cancelTimersAndSpeech()
        sfx.stopThinkingMusic()
        if var ctx = activeClue, ctx.isPlayingClueAudio {
            ctx.isPlayingClueAudio = false
            activeClue = ctx
        }

        isPaused = true
        hostBannerText = "⏸ Game Paused — waiting for host to resume."
        log("Game paused.")
        broadcast()
    }

    /// Resumes a paused game, restoring remaining timer clocks and audio/mic state for the current phase.
    public func resumeGame() {
        guard isPaused else { return }
        isPaused = false
        let restoredBanner = prePauseBannerText
        prePauseBannerText = nil
        let remainingMs = pausedRemainingMs
        pausedRemainingMs = nil
        let wasReadingFinal = pausedDuringFinalClueRead
        pausedDuringFinalClueRead = false

        hostBannerText = restoredBanner
        log("Game resumed.")
        switch phase {
        case .roundIntro:
            let categories = currentCategories
            let startIdx = max(0, roundIntroCategoryIndex)
            introSpotlightPlayerId = nil
            broadcast()
            speechFlowTask = Task { @MainActor [weak self] in
                guard let self else { return }
                for idx in startIdx..<categories.count {
                    let cat = categories[idx]
                    self.roundIntroCategoryIndex = idx
                    self.hostBannerText = cat.spokenIntroduction
                    self.broadcast()
                    await self.playIntroBeat(cat.spokenIntroduction, minimumMilliseconds: 1400)
                    if Task.isCancelled || self.phase != .roundIntro || self.isPaused { return }
                    try? await Task.sleep(for: .milliseconds(120))
                }
                guard !Task.isCancelled, self.phase == .roundIntro, !self.isPaused else { return }
                self.enterBoardPhase(announceSelector: true)
            }

        case .dailyDoubleIntro:
            phase = .dailyDoubleWager
            broadcast()
            scheduleAIDailyDoubleWagerIfNeeded()

        case .clueReading:
            beginReadingActiveClue()

        case .reboundPause:
            openBuzzers()

        case .buzzersOpen:
            guard var ctx = activeClue else { broadcast(); return }
            let ms = max(3000, Int(remainingMs ?? Int64(settings.buzzWindowSeconds * 1000)))
            ctx.answerDeadlineEpochMs = Self.nowEpochMs() + Int64(ms)
            activeClue = ctx
            hostBannerText = "Buzzers are OPEN!"
            broadcast()
            armBuzzWindowTimer(clueId: ctx.clue.id, durationMs: ms)
            scheduleAIBuzzIfNeeded()

        case .playerAnswering:
            guard var ctx = activeClue, let pid = ctx.activeBuzzerPlayerId else { broadcast(); return }
            let ms = max(4000, Int(remainingMs ?? Int64(settings.answerTimeSeconds * 1000)))
            ctx.micReady = true
            ctx.answerDeadlineEpochMs = Self.nowEpochMs() + Int64(ms)
            activeClue = ctx
            voiceRetryNonce += 1
            let pName = player(id: pid)?.name ?? "Player"
            hostBannerText = "\(pName) — back live! Your mic is open."
            broadcast()
            armAnswerTimer(clueId: ctx.clue.id, playerId: pid, durationMs: ms, graceMs: 500)
            scheduleAIAnswerIfNeeded(playerId: pid)

        case .clueResult:
            enterBoardPhase(announceSelector: false)

        case .finalClueAnswering:
            guard var fc = finalContext else { broadcast(); return }
            if wasReadingFinal {
                let secs = settings.finalPerilSeconds
                hostBannerText = "FINAL PERIL — Listen to the clue..."
                broadcast()
                speechFlowTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.speakHost("Here is your Final Peril clue: \(fc.prompt). Good luck—\(secs) seconds.")
                    guard !Task.isCancelled, !self.isPaused, self.phase == .finalClueAnswering else { return }
                    if var liveFC = self.finalContext {
                        liveFC.answerDeadlineEpochMs = Self.nowEpochMs() + Int64(secs * 1000)
                        self.finalContext = liveFC
                    }
                    self.hostBannerText = "FINAL PERIL — \(secs) seconds on the clock! Submit your response."
                    self.playSFX(.finalThink)
                    self.broadcast()
                    self.armFinalClueTimer(durationMs: secs * 1000 + 800)
                    self.scheduleAIFinalResponsesIfNeeded()
                }
            } else {
                let ms = max(5000, Int(remainingMs ?? Int64(settings.finalPerilSeconds * 1000)))
                fc.answerDeadlineEpochMs = Self.nowEpochMs() + Int64(ms)
                finalContext = fc
                hostBannerText = "FINAL PERIL — Back on the clock! Submit your response."
                playSFX(.finalThink)
                broadcast()
                armFinalClueTimer(durationMs: ms + 800)
                scheduleAIFinalResponsesIfNeeded()
            }

        case .board:
            broadcast()
            scheduleAIBoardSelectionIfNeeded()

        case .dailyDoubleWager:
            broadcast()
            scheduleAIDailyDoubleWagerIfNeeded()

        case .finalCategoryWager:
            broadcast()
            scheduleAIFinalWagersIfNeeded()
            armGroupFinalWagerTimer(after: pausedWagerMs)
            pausedWagerMs = nil

        case .finalReveal, .judging, .lobby, .gameOver:
            broadcast()
        }
    }

    // MARK: - Restart & Resume Saved Game Persistence

    private static func loadSavedSession(from url: URL?) -> SavedGameSession? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        guard let session = try? JSONDecoder().decode(SavedGameSession.self, from: data) else { return nil }
        // Ignore stale sessions older than 7 days or without players
        guard !session.players.isEmpty, Date().timeIntervalSince(session.savedAt) < 7 * 86400 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return session
    }

    private static func loadSavedGameSlots(from dir: URL?) -> [SavedGameSlot] {
        guard let dir,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .compactMap { url -> SavedGameSlot? in
                guard let data = try? Data(contentsOf: url),
                      let slot = try? decoder.decode(SavedGameSlot.self, from: data),
                      !slot.session.players.isEmpty else { return nil }
                return slot
            }
            .sorted { $0.savedAt > $1.savedAt }
    }

    public var canSaveGame: Bool {
        phase != .lobby && !isWarmingUpShow && !players.isEmpty
    }

    public var defaultSaveSlotName: String {
        let roundLabel = tournament.map { "G\($0.currentGameNumber)/\($0.totalGames) \(round.displayTitle)" } ?? round.displayTitle
        return "\(selectedBoard.title) (\(roundLabel))"
    }

    private func buildCurrentSavedSession() -> SavedGameSession {
        var savedSingle = activeSingleCategories
        var savedDouble = activeDoubleCategories
        let unfinishedCluePhases: Set<GamePhase> = [
            .dailyDoubleIntro, .dailyDoubleWager, .clueReading, .reboundPause, .buzzersOpen, .playerAnswering, .judging
        ]
        // The save returns to the board. Reopen an interrupted tile only if no ruling scored on it.
        if unfinishedCluePhases.contains(phase), let ctx = activeClue,
           ctx.awardedDeltaByPlayerId?.isEmpty != false, ctx.lastAwardedDelta == nil {
            if round == .single, savedSingle.indices.contains(ctx.categoryIndex),
               savedSingle[ctx.categoryIndex].clues.indices.contains(ctx.clueIndex) {
                savedSingle[ctx.categoryIndex].clues[ctx.clueIndex].isUsed = false
            } else if round == .double, savedDouble.indices.contains(ctx.categoryIndex),
                      savedDouble[ctx.categoryIndex].clues.indices.contains(ctx.clueIndex) {
                savedDouble[ctx.categoryIndex].clues[ctx.clueIndex].isUsed = false
            }
        }

        let now = Self.nowEpochMs()
        let reviews = pendingRulings.values.map { pending in
            var review = pending
            if let deadline = review.deadline {
                review.remaining = max(0, deadline - now)
                review.deadline = nil
            }
            return review
        }
        return SavedGameSession(
            savedAt: Date(),
            board: selectedBoard,
            phase: phase,
            round: round,
            activeSingleCategories: savedSingle,
            activeDoubleCategories: savedDouble,
            players: players,
            selectingPlayerId: selectingPlayerId,
            lastCategoryIndex: lastCategoryIndex,
            roundIntroCategoryIndex: roundIntroCategoryIndex,
            finalContext: finalContext,
            tournament: tournament,
            streakByPlayerId: streakByPlayerId,
            narrativeTracker: narrativeTracker,
            hostToken: hostToken,
            phoneGroupPlay: phoneGroupPlay,
            pendingRulingReviews: reviews.isEmpty ? nil : reviews,
            gameResultAnnounced: phase == .gameOver ? gameResultAnnounced : nil,
            playerSeatTokens: playerSeatTokens.filter { token in players.contains { $0.id == token.key } },
            pendingRulingBoardControl: pendingRulingBoardControl
        )
    }

    private func clearSavedSession() {
        resumableSession = nil
        if let url = savedSessionURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func persistSessionSnapshotIfNeeded() {
        guard let url = savedSessionURL else { return }

        // Don't overwrite a pending resumable session while still sitting in the lobby before resuming/starting
        if phase == .lobby { return }
        if isWarmingUpShow { return }

        // Once a single game or the final game of a tournament finishes cleanly, clear the saved session
        if phase == .gameOver {
            let unfinishedTournament = (tournament != nil && tournament?.isComplete == false)
            if !unfinishedTournament && pendingRulings.isEmpty {
                clearSavedSession()
                return
            }
        }

        let snapshot = buildCurrentSavedSession()
        if let data = try? JSONEncoder().encode(snapshot) {
            writePrivateSave(data, to: url)
        }
    }

    private func writePrivateSave(_ data: Data, to url: URL) {
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let temporaryURL = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
            let fd = open(temporaryURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
            guard fd >= 0 else { return }
            close(fd)
            defer { try? FileManager.default.removeItem(at: temporaryURL) }
            try data.write(to: temporaryURL)
            guard rename(temporaryURL.path, url.path) == 0 else { return }
        } catch {
            log("Could not write saved game.")
        }
    }

    /// Saves the current live game into a persistent named save slot under `SavedGames/`.
    @discardableResult
    public func saveGameToSlot(name rawName: String? = nil) -> SavedGameSlot? {
        guard canSaveGame else { return nil }
        let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let finalName = trimmed.isEmpty ? defaultSaveSlotName : String(trimmed.prefix(64))
        let session = buildCurrentSavedSession()
        let slot = SavedGameSlot(name: finalName, savedAt: Date(), session: session)

        if let dir = savedGamesDirectory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileURL = dir.appendingPathComponent("\(slot.id).json")
            if let data = try? JSONEncoder().encode(slot) {
                writePrivateSave(data, to: fileURL)
            }
        }
        // Also flush auto-save so quitting immediately preserves the exact same snapshot
        persistSessionSnapshotIfNeeded()

        savedGameSlots.insert(slot, at: 0)
        log("Saved game slot: \"\(slot.name)\".")
        broadcast()
        return slot
    }

    /// Saves the current live game into a named save slot and returns cleanly to the Lobby (keeping players).
    @discardableResult
    public func saveAndReturnToLobby(name rawName: String? = nil) -> SavedGameSlot? {
        let slot = saveGameToSlot(name: rawName)
        resetToLobby(keepPlayers: true)
        return slot
    }

    /// Loads any named save slot from disk and restores the game cleanly.
    public func loadSavedGameSlot(id: String, onMac: Bool = false) {
        guard let slot = savedGameSlots.first(where: { $0.id == id }) else { return }
        restoreSession(slot.session, label: slot.name, onMac: onMac)
    }

    /// Deletes a named save slot from disk.
    public func deleteSavedGameSlot(id: String) {
        savedGameSlots.removeAll { $0.id == id }
        if let dir = savedGamesDirectory {
            let fileURL = dir.appendingPathComponent("\(id).json")
            try? FileManager.default.removeItem(at: fileURL)
        }
        log("Deleted saved game slot.")
        broadcast()
    }

    /// Discards any saved interrupted game on disk and hides the Resume banner.
    public func discardSavedSession() {
        clearSavedSession()
        log("Discarded saved game session.")
        broadcast()
    }

    /// Restores the saved mid-game session after an app restart with all scores, used tiles,
    /// player profiles, tournament standings, and board control intact.
    public func resumeSavedSession(onMac: Bool = false) {
        guard let saved = resumableSession else { return }
        resumableSession = nil
        restoreSession(saved, label: saved.board.title, onMac: onMac)
    }

    private func restoreSession(_ saved: SavedGameSession, label: String, onMac: Bool) {
        clearRulingReview()
        cancelTimersAndSpeech()
        cancelAIThoughtTasks()
        clearPauseState()
        sfx.stopLobbyMusic()
        sfx.stopThinkingMusic()

        // Keep any players whose phones already auto-reconnected in the lobby marked connected
        let alreadyConnectedIds = Set(players.filter { player in
            player.isConnected && saved.players.contains(where: { $0.id == player.id }) &&
                playerSeatTokens[player.id] != nil && playerSeatTokens[player.id] == saved.playerSeatTokens?[player.id]
        }.map(\.id))
        connectedPodiumIds.formIntersection(alreadyConnectedIds)
        onRestorePodiums?(alreadyConnectedIds)

        resumableSession = nil
        leavingSeries.removeAll()
        clearReadyVotes()
        phoneGroupPlay = !onMac && saved.phoneGroupPlay == true
        selectedBoard = saved.board
        round = saved.round
        activeSingleCategories = saved.activeSingleCategories
        activeDoubleCategories = saved.activeDoubleCategories
        players = saved.players.map { p in
            var copy = p
            copy.isConnected = copy.isAI || alreadyConnectedIds.contains(p.id)
            return copy
        }
        playerSeatTokens = saved.playerSeatTokens ?? [:]
        restoredSeatIds = Set(saved.players.filter { !$0.isAI }.map(\.id))
        selectingPlayerId = saved.selectingPlayerId ?? players.first?.id
        pendingRulingBoardControl = saved.pendingRulingBoardControl
        lastCategoryIndex = saved.lastCategoryIndex
        roundIntroCategoryIndex = saved.roundIntroCategoryIndex
        activeClue = nil
        lastCompletedClue = nil
        highlightedCategoryIndex = nil
        highlightedClueIndex = nil
        buzzerLockoutUntilEpochMs = [:]
        streakByPlayerId = saved.streakByPlayerId
        narrativeTracker = saved.narrativeTracker ?? GameNarrativeTracker()
        tournament = saved.tournament
        finalContext = saved.finalContext
        pendingRulings = Dictionary((saved.pendingRulingReviews ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        gameResultAnnounced = saved.gameResultAnnounced ?? (saved.phase == .gameOver && !hasActiveRulingReviews)
        finalWagersWereHeld = false
        hostToken = saved.hostToken
        prefetchedDoubleAhead = (saved.round != .single)
        prefetchedFinalAhead = (saved.round == .final)

        switch saved.phase {
        case .finalCategoryWager:
            phase = .finalCategoryWager
            hostBannerText = "Loaded Final Peril — lock in your wagers!"
            log("Loaded saved Final Peril wager phase: \(label)")
            broadcast()
            scheduleAIFinalWagersIfNeeded()
            armGroupFinalWagerTimer(after: pausedWagerMs)
            pausedWagerMs = nil

        case .finalClueAnswering:
            phase = .finalClueAnswering
            if var fc = finalContext {
                fc.answerDeadlineEpochMs = nil
                finalContext = fc
            }
            // Start Final Peril clue answering paused so the host taps Resume once everyone's ready!
            isPaused = true
            pausedRemainingMs = Int64(settings.finalPerilSeconds * 1000)
            pausedDuringFinalClueRead = false
            prePauseBannerText = "FINAL PERIL — Submit your response."
            hostBannerText = "⏸ Loaded Final Peril — press Resume when everyone's ready for the clock."
            log("Loaded saved Final Peril clue (paused): \(label)")
            broadcast()

        case .finalReveal:
            phase = .finalReveal
            hostBannerText = "Loaded Final Peril reveal — click Reveal Next Player to continue."
            log("Loaded saved Final Peril reveal: \(label)")
            broadcast()

        case .gameOver:
            phase = .gameOver
            hostBannerText = hasActiveRulingReviews
                ? "Scores are provisional while a ruling is under review."
                : "Loaded saved standings."
            log("Loaded saved standings: \(label)")
            broadcast()

        default:
            // Any Single/Double board, intro, or interrupted mid-clue phase restores cleanly to the live board
            // (with any unfinished clue restored as available on the board).
            if currentCategories.flatMap(\.clues).allSatisfy(\.isUsed) {
                enterBoardPhase(announceSelector: true)
                return
            }
            phase = .board
            applyRulingBoardControl()
            let selectorName = player(id: selectingPlayerId)?.name ?? "Player 1"
            hostBannerText = "Loaded \(label) — \(selectorName), pick a category!"
            log("Loaded saved game: \(label) (\(saved.round.displayTitle), \(saved.remainingCluesInRound) clues left)")
            prefetchLikelyNextClues()
            clueMedia.prefetch(categories: currentCategories, elevenLabsAPIKey: settings.elevenLabsAPIKey)
            broadcast()
            scheduleAIBoardSelectionIfNeeded()
        }
    }

    public func skipRoundIntro() {
        guard phase == .roundIntro else { return }
        introSpotlightPlayerId = nil
        clearPauseState()
        cancelTimersAndSpeech()
        enterBoardPhase(announceSelector: true)
    }

    private func enterBoardPhase(announceSelector: Bool) {
        boardPickToken = UUID()
        introSpotlightPlayerId = nil
        if let completed = activeClue {
            lastCompletedClue = completed
        }
        activeClue = nil
        highlightedCategoryIndex = nil
        highlightedClueIndex = nil
        buzzerLockoutUntilEpochMs = [:]
        boardVoiceRetryCount = 0
        wagerVoiceRetryCount = 0
        phase = .board

        // Collect all remaining clues on the board
        var remaining: [(catIndex: Int, clueIndex: Int, category: TriviaCategory, clue: Clue)] = []
        for (cIdx, cat) in currentCategories.enumerated() {
            for (qIdx, clue) in cat.clues.enumerated() where !clue.isUsed {
                remaining.append((cIdx, qIdx, cat, clue))
            }
        }

        // Check if current round is completely cleared
        if remaining.isEmpty {
            if round == .single {
                beginRoundIntro(for: .double)
            } else if round == .double {
                beginFinalPeril()
            }
            return
        }

        let restoredControl = applyRulingBoardControl()
        if selectingPlayerId == nil {
            selectingPlayerId = players.first?.id
        }

        // Smart prefetch: warm cache for likely next clues (and next round ahead of time)
        prefetchLikelyNextClues()

        // Authentic Jeopardy pacing: when only 1 clue remains in the round, the host
        // highlights it, introduces it, and launches straight into it automatically!
        if remaining.count == 1, let last = remaining.first {
            highlightedCategoryIndex = last.catIndex
            highlightedClueIndex = last.clueIndex
            let roundName = round.displayTitle
            let introLine = settings.activeHostProfile.fallbackLastClueIntro(
                roundTitle: roundName,
                category: last.category.title,
                value: last.clue.value
            )
            hostBannerText = "Last clue of \(roundName): \(last.category.title) for $\(last.clue.value)!"
            log("Auto-introducing final clue of \(roundName): \(last.category.title) ($\(last.clue.value)).")
            playSFX(.voiceSelect)
            broadcast()

            speechFlowTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.speakHost(introLine)
                guard !Task.isCancelled, self.phase == .board else { return }
                try? await Task.sleep(for: .milliseconds(self.settings.hostVoiceEnabled ? 220 : 120))
                guard !Task.isCancelled, self.phase == .board else { return }
                self.selectClue(categoryIndex: last.catIndex, clueIndex: last.clueIndex)
            }
            return
        }

        let selectorName = player(id: selectingPlayerId)?.name ?? "Contestant"
        cancelAIThoughtTasks()
        hostBannerText = "\(selectorName), select a category and amount—by voice or tap."
        broadcast()

        if announceSelector && !restoredControl {
            let controlLine = [
                "\(selectorName), you've got the board.",
                "Over to you, \(selectorName). Where are we going first?",
                "\(selectorName), take your pick."
            ].randomElement()!
            speechFlowTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.speakHost(controlLine)
                guard !Task.isCancelled, self.phase == .board, !self.isPaused else { return }
                self.scheduleAIBoardSelectionIfNeeded()
            }
        } else {
            scheduleAIBoardSelectionIfNeeded()
        }
    }

    private func buildRoundPrefetchQueue(includeCategoryIntros: Bool, categories: [TriviaCategory]) -> [String] {
        var queue: [String] = []
        if includeCategoryIntros {
            queue.append(contentsOf: categories.map(\.spokenIntroduction))
        }
        let maxRows = categories.map(\.clues.count).max() ?? 0
        for row in 0..<maxRows {
            for cat in categories where row < cat.clues.count {
                let clue = cat.clues[row]
                if !clue.isUsed {
                    queue.append(clue.prompt)
                }
            }
        }
        return queue
    }

    private func prefetchLikelyNextClues() {
        guard settings.hostVoiceEnabled else { return }
        let ttsCfg = currentTTSConfig()
        guard ttsCfg.isConfigured else { return }

        // Prioritize the very next clues in the active category + top open rows first
        var upcoming: [String] = []
        if let lastCat = lastCategoryIndex, currentCategories.indices.contains(lastCat) {
            for clue in currentCategories[lastCat].clues where !clue.isUsed {
                upcoming.append(clue.prompt)
                if upcoming.count >= 3 { break }
            }
        }
        for cat in currentCategories {
            if let firstOpen = cat.clues.first(where: { !$0.isUsed }) {
                if !upcoming.contains(firstOpen.prompt) {
                    upcoming.append(firstOpen.prompt)
                }
            }
        }

        // Look ahead to the next round as the current board nears completion!
        let remainingCount = currentCategories.flatMap(\.clues).filter { !$0.isUsed }.count
        if round == .single && remainingCount <= 6 && !prefetchedDoubleAhead {
            prefetchedDoubleAhead = true
            upcoming.append(contentsOf: buildRoundPrefetchQueue(includeCategoryIntros: true, categories: activeDoubleCategories).prefix(12))
            clueMedia.prefetch(categories: activeDoubleCategories, elevenLabsAPIKey: settings.elevenLabsAPIKey)
        } else if round == .double && remainingCount <= 4 && !prefetchedFinalAhead {
            prefetchedFinalAhead = true
            let fc = selectedBoard.finalClue
            upcoming.append("It is time for Final Peril! Tonight's category is: \(fc.category). Players, please lock in your wagers.")
            upcoming.append("Here is your Final Peril clue: \(fc.prompt). Good luck—\(settings.finalPerilSeconds) seconds.")
        }

        if !upcoming.isEmpty {
            hostAudio.prefetch(texts: upcoming, config: ttsCfg, maxConcurrent: 3, replaceExisting: false)
        }
    }

    // MARK: - Live Streaming Transcription

    public func handleLiveAudioPreview(
        playerId: String,
        audioData: Data,
        mimeType: String?,
        mode: String?
    ) {
        // Coalesce so rapid chunks never pile up
        guard !isPaused, livePreviewSTTTask == nil else { return }

        let hints: [String]
        switch phase {
        case .playerAnswering:
            guard let ctx = activeClue, ctx.activeBuzzerPlayerId == playerId else { return }
            hints = [ctx.categoryTitle, ctx.clue.answer] + ctx.clue.acceptableAnswers + ["What is", "Who is", "Where is"]
        case .board:
            guard selectingPlayerId == playerId else { return }
            hints = currentCategories.map(\.title) + ["200", "400", "600", "800", "1000", "1200", "1600", "2000", "same category"]
        case .dailyDoubleIntro, .dailyDoubleWager:
            guard activeClue?.dailyDoublePlayerId == playerId else { return }
            hints = ["true daily double", "all in", "500", "1000", "1500", "2000"]
        default:
            return
        }

        let expectedPhase = phase
        let expectedClueId = activeClue?.clue.id
        let expectedVoiceRetry = voiceRetryNonce
        let expectedPickToken = boardPickToken
        livePreviewSTTTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.livePreviewSTTTask = nil }
            if let text = await self.sttService.transcribeOnDevicePreview(
                audioData: audioData,
                mimeType: mimeType ?? "audio/wav",
                hintPhrases: hints
            ), !Task.isCancelled, !self.isPaused, self.phase == expectedPhase,
               self.activeClue?.clue.id == expectedClueId, self.voiceRetryNonce == expectedVoiceRetry,
               self.boardPickToken == expectedPickToken {
                self.handleLiveTranscript(playerId: playerId, text: text, mode: mode)
            }
        }
    }

    public func handleLiveTranscript(playerId: String, text: String, mode: String?) {
        guard !isPaused else { return }
        let collapsed = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return }
        let clean = collapsed.count > 160 ? String(collapsed.prefix(160)) + "…" : collapsed
        switch phase {
        case .playerAnswering:
            guard var ctx = activeClue, ctx.activeBuzzerPlayerId == playerId else { return }
            guard ctx.liveTranscript != clean else { return }
            ctx.liveTranscript = clean
            activeClue = ctx
            broadcast()

        case .board:
            guard selectingPlayerId == playerId else { return }
            setPrivateCommandCaption(playerId: playerId, text: clean)

        case .dailyDoubleIntro, .dailyDoubleWager:
            guard activeClue?.dailyDoublePlayerId == playerId else { return }
            setPrivateCommandCaption(playerId: playerId, text: clean)

        default:
            break
        }
    }

    private func setPrivateCommandCaption(playerId: String, text: String) {
        guard privateCommandCaption?.playerId != playerId || privateCommandCaption?.text != text else { return }
        privateCommandCaption = (playerId, text)
        onBroadcastState?(makePublicSnapshot(), nil, nil)
    }

    public func applyPrivateCaptions(to snapshot: inout PublicGameSnapshot, for playerId: String) {
        if phase == .playerAnswering && playerId == activeClue?.activeBuzzerPlayerId {
            snapshot.activeClue?.liveTranscript = activeClue?.liveTranscript
        } else if let caption = privateCommandCaption, caption.playerId == playerId,
                  (phase == .board && selectingPlayerId == playerId)
                    || ((phase == .dailyDoubleIntro || phase == .dailyDoubleWager) && activeClue?.dailyDoublePlayerId == playerId) {
            snapshot.privateVoiceTranscript = caption.text
        }
    }

    public func noteMicActivity(playerId: String) {
        guard phase == .playerAnswering, !isPaused, let clue = activeClue, clue.micReady,
              clue.activeBuzzerPlayerId == playerId else { return }
        let now = Self.nowEpochMs()
        guard (micActivityUntilEpochMs ?? 0) <= now + 550 else { return }
        micActivityUntilEpochMs = now + 800
        onBroadcastState?(makePublicSnapshot(), nil, nil)
    }

    // MARK: - Board Clue Selection (Tap OR Voice!)

    public func handleVoiceClueSelection(
        playerId: String,
        audioData: Data?,
        mimeType: String?,
        textFallback: String?,
        liveTranscriptFallback: String? = nil
    ) {
        guard phase == .board, !isPaused else { return }
        // Ignore voice picks when only 1 clue remains (the host auto-introduces & starts it)
        let remainingCount = currentCategories.flatMap(\.clues).filter { !$0.isUsed }.count
        guard remainingCount > 1 else { return }
        // Only the controlling player (or anyone if host hasn't assigned) can pick
        if let selector = selectingPlayerId, selector != playerId {
            return
        }
        guard !isProcessingVoiceCommand else { return }

        let playerName = player(id: playerId)?.name ?? "Player"
        let liveFallback = liveTranscriptFallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        isProcessingVoiceCommand = true
        hostBannerText = liveFallback.isEmpty
            ? "Listening to \(playerName)'s board selection..."
            : "🎙️ \(playerName): \"\(liveFallback)\""
        broadcast()

        let categoriesSnapshot = currentCategories
        let lastCat = lastCategoryIndex
        let sttCfg = currentSTTConfig()
        let llmCfg = currentLLMConfig()
        let titleCaseHints = categoriesSnapshot.map { $0.title.capitalized }
        let hints = titleCaseHints + categoriesSnapshot.map(\.title) + [
            "200", "400", "600", "800", "1000", "1200", "1600", "2000",
            "two hundred", "four hundred", "six hundred", "eight hundred",
            "one thousand", "twelve hundred", "sixteen hundred", "two thousand",
            "for six", "for six hundred", "for eight hundred", "for four hundred",
            "same category"
        ]

        voiceCommandTask?.cancel()
        voiceCommandTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isProcessingVoiceCommand = false }

            var transcript = textFallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if transcript.isEmpty, let data = audioData, !data.isEmpty {
                do {
                    transcript = try await self.sttService.transcribe(
                        audioData: data,
                        mimeType: mimeType ?? "audio/wav",
                        hintPhrases: hints,
                        config: sttCfg,
                        costTitle: "Clue selection transcription"
                    )
                } catch {
                    guard !Task.isCancelled, self.phase == .board else { return }
                    self.log("Voice pick STT error: \(error.localizedDescription)")
                    if !liveFallback.isEmpty {
                        transcript = liveFallback
                    } else {
                        self.reopenBoardSelectionMic(playerName: playerName, spokenPrompt: nil, banner: "🎙️ Didn't catch that, \(playerName) — mic is back on!")
                        return
                    }
                }
            }
            if transcript.isEmpty && !liveFallback.isEmpty {
                transcript = liveFallback
            }

            guard !Task.isCancelled, self.phase == .board else { return }
            guard !transcript.isEmpty else {
                self.reopenBoardSelectionMic(playerName: playerName, spokenPrompt: nil, banner: "🎙️ Didn't hear a category, \(playerName) — mic is back on!")
                return
            }

            self.log("\(playerName) voice pick: \"\(transcript)\"")

            if let match = await self.voiceCommandParser.parseClueSelection(
                transcript: transcript,
                categories: categoriesSnapshot,
                lastCategoryIndex: lastCat,
                llmConfig: llmCfg
            ) {
                guard !Task.isCancelled, self.phase == .board else { return }
                let chosenCat = categoriesSnapshot[match.categoryIndex]
                let chosenClue = chosenCat.clues[match.clueIndex]
                self.highlightedCategoryIndex = match.categoryIndex
                self.highlightedClueIndex = match.clueIndex
                self.hostBannerText = "\(playerName): \"\(chosenCat.title) for $\(chosenClue.value)\""
                self.playSFX(.voiceSelect)
                self.broadcast()

                // Snappy visual highlight on TV board so everyone sees the chosen tile pop!
                try? await Task.sleep(for: .milliseconds(240))
                guard !Task.isCancelled, self.phase == .board else { return }
                self.selectClue(categoryIndex: match.categoryIndex, clueIndex: match.clueIndex, byPlayerId: playerId)
            } else {
                guard !Task.isCancelled, self.phase == .board else { return }
                self.reopenBoardSelectionMic(
                    playerName: playerName,
                    spokenPrompt: "Didn't catch the full pick — go ahead.",
                    banner: "🎙️ Heard \"\(transcript)\" — mic turning back on, \(playerName)!"
                )
            }
        }
    }

    private func reopenBoardSelectionMic(playerName: String, spokenPrompt: String?, banner: String) {
        if boardVoiceRetryCount < 2 {
            boardVoiceRetryCount += 1
            voiceRetryNonce += 1
            hostBannerText = banner
            log("Auto-reopening board selection mic for \(playerName) (retry #\(boardVoiceRetryCount)).")
            broadcast()
            if let prompt = spokenPrompt, settings.hostVoiceEnabled {
                speechFlowTask?.cancel()
                speechFlowTask = Task { @MainActor [weak self] in
                    await self?.speakHost(prompt)
                }
            }
        } else {
            hostBannerText = "Didn't catch that, \(playerName). Tap the mic or tap any tile."
            broadcast()
        }
    }

    public func selectClue(categoryIndex: Int, clueIndex: Int, byPlayerId: String? = nil) {
        guard phase == .board, !isPaused else { return }
        if let pid = byPlayerId, let selector = selectingPlayerId, pid != selector {
            return
        }
        guard currentCategories.indices.contains(categoryIndex),
              currentCategories[categoryIndex].clues.indices.contains(clueIndex) else { return }

        let clue = currentCategories[categoryIndex].clues[clueIndex]
        guard !clue.isUsed else { return }

        cancelTimersAndSpeech()
        cancelAIThoughtTasks()
        lastCompletedClue = nil
        highlightedCategoryIndex = nil
        highlightedClueIndex = nil
        boardVoiceRetryCount = 0
        wagerVoiceRetryCount = 0
        lastCategoryIndex = categoryIndex

        updateCurrentCategories { cats in
            cats[categoryIndex].clues[clueIndex].isUsed = true
        }

        let catTitle = currentCategories[categoryIndex].title
        let pickerId = selectingPlayerId ?? byPlayerId ?? players.first?.id
        let transition = ClueTransitionStyle.pickNext(
            isDailyDouble: clue.isDailyDouble,
            excluding: lastClueTransitionStyle
        )
        if !clue.isDailyDouble {
            lastClueTransitionStyle = transition
        }

        if clue.isDailyDouble {
            let ctx = ActiveClueContext(
                categoryIndex: categoryIndex,
                clueIndex: clueIndex,
                categoryTitle: catTitle,
                clue: clue,
                effectiveWager: clue.value,
                isDailyDouble: true,
                dailyDoublePlayerId: pickerId,
                transitionStyle: transition
            )
            activeClue = ctx
            phase = .dailyDoubleIntro
            let pickerName = player(id: pickerId)?.name ?? "Contestant"
            let maxWager = currentMaxDailyDoubleWager ?? round.maxDailyDoubleMinimum
            hostBannerText = "DAILY DOUBLE! \(pickerName), you may wager up to $\(maxWager)."
            log("Daily Double hit by \(pickerName) in \(catTitle) (max $\(maxWager)).")
            playSFX(.dailyDouble)
            broadcast()

            // Prefetch the Daily Double clue audio while the contestant picks their wager!
            hostAudio.prefetch(texts: [clue.prompt], config: currentTTSConfig())

            let ddIntro = settings.activeHostProfile.fallbackDailyDoubleIntro(
                playerName: pickerName,
                category: catTitle,
                maxWager: maxWager
            )

            speechFlowTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.speakHost(ddIntro)
                guard !Task.isCancelled, self.phase == .dailyDoubleIntro else { return }
                self.phase = .dailyDoubleWager
                self.broadcast()
                self.scheduleAIDailyDoubleWagerIfNeeded()
            }
        } else {
            let ctx = ActiveClueContext(
                categoryIndex: categoryIndex,
                clueIndex: clueIndex,
                categoryTitle: catTitle,
                clue: clue,
                effectiveWager: clue.value,
                isDailyDouble: false,
                transitionStyle: transition
            )
            activeClue = ctx
            beginReadingActiveClue()
        }
    }

    // MARK: - Daily Double Wager (Voice OR Tap)

    public func handleVoiceWager(
        playerId: String,
        audioData: Data?,
        mimeType: String?,
        textFallback: String?,
        liveTranscriptFallback: String? = nil
    ) {
        guard !isPaused else { return }
        if phase == .dailyDoubleIntro || phase == .dailyDoubleWager {
            guard activeClue?.dailyDoublePlayerId == playerId else { return }
            let maxWager = currentMaxDailyDoubleWager ?? round.maxDailyDoubleMinimum
            parseAndApplyVoiceWager(
                playerId: playerId,
                minWager: 5,
                maxWager: maxWager,
                audioData: audioData,
                mimeType: mimeType,
                textFallback: textFallback,
                liveTranscriptFallback: liveTranscriptFallback
            ) { [weak self] wager, transcript in
                guard let self else { return }
                let pName = self.player(id: playerId)?.name ?? "Player"
                self.log("\(pName) spoke Daily Double wager \"\(transcript)\" -> $\(wager)")
                self.submitDailyDoubleWager(playerId: playerId, wager: wager)
            }
        } else if phase == .finalCategoryWager {
            guard finalContext?.eligiblePlayerIds.contains(playerId) == true else { return }
            let maxWager = maxFinalWager(for: playerId)
            parseAndApplyVoiceWager(
                playerId: playerId,
                minWager: 0,
                maxWager: maxWager,
                audioData: audioData,
                mimeType: mimeType,
                textFallback: textFallback,
                liveTranscriptFallback: liveTranscriptFallback
            ) { [weak self] wager, transcript in
                guard let self else { return }
                let pName = self.player(id: playerId)?.name ?? "Player"
                self.log("\(pName) spoke Final Peril wager (locked).")
                self.submitFinalWager(playerId: playerId, wager: wager)
                _ = transcript
            }
        }
    }

    private func parseAndApplyVoiceWager(
        playerId: String,
        minWager: Int,
        maxWager: Int,
        audioData: Data?,
        mimeType: String?,
        textFallback: String?,
        liveTranscriptFallback: String? = nil,
        onParsed: @escaping @MainActor (Int, String) -> Void
    ) {
        let playerName = player(id: playerId)?.name ?? "Player"
        let liveFallback = liveTranscriptFallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sttCfg = currentSTTConfig()
        let llmCfg = currentLLMConfig()
        let isFinal = (phase == .finalCategoryWager)
        if !isFinal {
            isProcessingVoiceCommand = true
            hostBannerText = liveFallback.isEmpty
                ? "Listening to \(playerName)'s wager..."
                : "🎙️ \(playerName): \"\(liveFallback)\""
            broadcast()
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if !isFinal { self.isProcessingVoiceCommand = false }
            }

            var transcript = textFallback?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if transcript.isEmpty, let data = audioData, !data.isEmpty {
                do {
                    transcript = try await self.sttService.transcribe(
                        audioData: data,
                        mimeType: mimeType ?? "audio/wav",
                        hintPhrases: ["true daily double", "all in", "500", "1000", "1500", "2000"],
                        config: sttCfg,
                        costTitle: "Wager transcription"
                    )
                } catch {
                    if !liveFallback.isEmpty {
                        transcript = liveFallback
                    } else {
                        if !isFinal {
                            self.reopenWagerMic(playerName: playerName, banner: "🎙️ Didn't catch that wager, \(playerName) — mic is back on!")
                        }
                        return
                    }
                }
            }
            if transcript.isEmpty && !liveFallback.isEmpty {
                transcript = liveFallback
            }

            if let parsed = await self.voiceCommandParser.parseWager(
                transcript: transcript,
                minWager: minWager,
                maxWager: maxWager,
                llmConfig: llmCfg
            ) {
                onParsed(parsed, transcript)
            } else {
                if self.phase != .finalCategoryWager {
                    self.reopenWagerMic(
                        playerName: playerName,
                        banner: transcript.isEmpty
                            ? "🎙️ Didn't hear a wager, \(playerName) — mic is back on!"
                            : "🎙️ Heard \"\(transcript)\" — mic back on, say a dollar amount or \"True Daily Double\"."
                    )
                }
            }
        }
    }

    private func reopenWagerMic(playerName: String, banner: String) {
        if wagerVoiceRetryCount < 2 {
            wagerVoiceRetryCount += 1
            voiceRetryNonce += 1
            hostBannerText = banner
            log("Auto-reopening Daily Double wager mic for \(playerName) (retry #\(wagerVoiceRetryCount)).")
            broadcast()
        } else {
            hostBannerText = "Couldn't catch that wager, \(playerName) — use the slider or tap the mic."
            broadcast()
        }
    }

    public func submitDailyDoubleWager(playerId: String, wager: Int) {
        guard phase == .dailyDoubleIntro || phase == .dailyDoubleWager,
              var ctx = activeClue, ctx.isDailyDouble, ctx.dailyDoublePlayerId == playerId else { return }

        let maxWager = currentMaxDailyDoubleWager ?? round.maxDailyDoubleMinimum
        let clamped = min(max(wager, 5), maxWager)
        ctx.effectiveWager = clamped
        activeClue = ctx
        cancelTimersAndSpeech()

        let pName = player(id: playerId)?.name ?? "Contestant"
        let isTrueDD = (player(id: playerId)?.score ?? 0) > 0 && clamped == (player(id: playerId)?.score ?? 0)
        let wagerLine = isTrueDD
            ? [
                "A true Daily Double—\(clamped) dollars. Bold move, \(pName).",
                "All of it! \(clamped) dollars on the line, \(pName). Let's see what happens."
            ].randomElement()!
            : "\(clamped) dollars it is, \(pName)."
        hostBannerText = wagerLine
        log(wagerLine)
        playSFX(.voiceSelect)
        beginReadingActiveClue(prefixAnnouncement: wagerLine)
    }

    // MARK: - Reading Clue & Buzzer Mechanics

    private func beginReadingActiveClue(prefixAnnouncement: String? = nil) {
        guard let ctx = activeClue else { return }
        questionBank?.recordPlayed(ClueFact(ctx.clue))
        cancelTimersAndSpeech()
        phase = .clueReading
        buzzerLockoutUntilEpochMs = [:]
        hostBannerText = "\(ctx.categoryTitle) — $\(ctx.effectiveWager)"
        log("Clue: [\(ctx.categoryTitle) $\(ctx.effectiveWager)] \(ctx.clue.prompt)")
        broadcast()

        // Let AI contestants start genuinely thinking about the clue (category + prompt ONLY, never the answer)
        // in parallel while the host reads it aloud, just like real human contestants!
        startAIPreThinkingForActiveClue()

        speechFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // Resolve Photo / Musical clue media (0ms if already prefetched!)
            var resolvedAudioData: Data?
            if let media = ctx.clue.media,
               let resolved = await self.clueMedia.resolve(media: media, elevenLabsAPIKey: self.settings.elevenLabsAPIKey) {
                guard !Task.isCancelled, self.phase == .clueReading else { return }
                if var updated = self.activeClue {
                    updated.resolvedMediaKind = resolved.kind
                    updated.resolvedMediaFilename = resolved.filename
                    self.activeClue = updated
                    self.broadcast()
                }
                if resolved.kind == .audio {
                    resolvedAudioData = try? Data(contentsOf: resolved.fileURL)
                }
            }

            // Speak Daily Double wager confirmation separately so ctx.clue.prompt hits our pre-generated 0ms audio cache!
            if let prefix = prefixAnnouncement, !prefix.isEmpty {
                await self.speakHost(prefix)
                guard !Task.isCancelled, self.phase == .clueReading else { return }
            }
            await self.speakHost(ctx.clue.prompt)
            guard !Task.isCancelled, self.phase == .clueReading else { return }

            // For Musical / Audio clues, play the full musical clip before opening buzzers!
            if let audioData = resolvedAudioData, !audioData.isEmpty {
                if var updated = self.activeClue {
                    updated.isPlayingClueAudio = true
                    self.activeClue = updated
                    self.broadcast()
                }
                await self.hostAudio.playPreviewMP3(audioData, rate: 1.0)
                if var updated = self.activeClue {
                    updated.isPlayingClueAudio = false
                    self.activeClue = updated
                    self.broadcast()
                }
                guard !Task.isCancelled, self.phase == .clueReading else { return }
            }

            if let current = self.activeClue, current.isDailyDouble, let ddPlayer = current.dailyDoublePlayerId {
                self.beginPlayerAnswering(playerId: ddPlayer, buzzMs: nil, playBuzzChime: false)
            } else {
                self.openBuzzers()
            }
        }
    }

    public func hostReplayClueAudio() {
        guard let ctx = activeClue,
              ctx.resolvedMediaKind == .audio,
              let filename = ctx.resolvedMediaFilename,
              let cached = clueMedia.cachedData(for: filename) else { return }
        let data = cached.data
        Task { @MainActor [weak self] in
            guard let self else { return }
            if var updated = self.activeClue {
                updated.isPlayingClueAudio = true
                self.activeClue = updated
                self.broadcast()
            }
            await self.hostAudio.playPreviewMP3(data, rate: 1.0)
            if var updated = self.activeClue {
                updated.isPlayingClueAudio = false
                self.activeClue = updated
                self.broadcast()
            }
        }
    }

    public func hostForceOpenBuzzers() {
        guard (phase == .clueReading || phase == .reboundPause), let ctx = activeClue else { return }
        cancelTimersAndSpeech()
        if ctx.isDailyDouble, let ddPlayer = ctx.dailyDoublePlayerId {
            beginPlayerAnswering(playerId: ddPlayer, buzzMs: nil, playBuzzChime: false)
        } else {
            openBuzzers()
        }
    }

    public func openBuzzers() {
        guard var ctx = activeClue else { return }
        cancelTimersAndSpeech()

        // If all connected/existing players already attempted, reveal answer
        let remainingEligible = players.filter { !ctx.attemptedPlayerIds.contains($0.id) }
        if remainingEligible.isEmpty {
            finishClueNoWinner()
            return
        }

        let now = Self.nowEpochMs()
        ctx.buzzersOpenedAtEpochMs = now
        ctx.activeBuzzerPlayerId = nil
        ctx.answerDeadlineEpochMs = now + Int64(settings.buzzWindowSeconds * 1000)
        activeClue = ctx
        phase = .buzzersOpen
        hostBannerText = "Buzzers are OPEN!"
        playSFX(.buzzOpen)
        broadcast()

        let windowSecs = settings.buzzWindowSeconds
        armBuzzWindowTimer(clueId: ctx.clue.id, durationMs: windowSecs * 1000)

        // Speculatively warm the no-winner trivia tidbit & its TTS halfway through the buzz window
        // so if nobody buzzes in, the host speaks immediately with zero 2s dead-air pause!
        let llmCfg = currentLLMConfig()
        let ttsCfg = currentTTSConfig()
        let hostProfile = settings.activeHostProfile
        let voiceEnabled = settings.hostVoiceEnabled
        let catTitle = ctx.categoryTitle
        let promptText = ctx.clue.prompt
        let answerText = ctx.clue.answer
        let tidbitText = ctx.clue.hostTidbit
        let noWinnerLine = ctx.clue.hostNoWinnerLine
        let boardHelpers = selectedBoard.dialogueHelpers
        let judgeOnly = settings.judgeOnlyMode
        let rotSeed = narrativeTracker.totalOutcomesRecorded + ctx.categoryIndex * 5 + ctx.clueIndex
        let delayMs = max(1200, (windowSecs * 1000) / 2)
        noWinnerPrefetchTask?.cancel()
        noWinnerPrefetchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled, self.phase == .buzzersOpen else { return }
            let revealText = await self.judgeService.generateNoWinnerReveal(
                category: catTitle,
                cluePrompt: promptText,
                expectedAnswer: answerText,
                hostProfile: hostProfile,
                clueTidbit: tidbitText,
                clueNoWinnerLine: noWinnerLine,
                boardDialogueHelpers: boardHelpers,
                boardHasDialogueHelpers: boardHelpers != nil,
                judgeOnlyMode: judgeOnly,
                rotationSeed: rotSeed,
                recentHostResponses: self.narrativeTracker.recentHostResponses,
                llmConfig: llmCfg
            )
            guard !Task.isCancelled, self.phase == .buzzersOpen else { return }
            if voiceEnabled && ttsCfg.isConfigured {
                self.hostAudio.prefetch(texts: [revealText], config: ttsCfg, maxConcurrent: 1, replaceExisting: false)
            }
        }

        scheduleAIBuzzIfNeeded()
    }

    public func handleBuzz(playerId: String) {
        guard !isPaused, let ctx = activeClue else { return }
        let now = Self.nowEpochMs()

        // Early buzz during clue reading -> Authentic 250ms lockout penalty!
        if phase == .clueReading {
            let lockUntil = now + Int64(settings.buzzerLockoutMs)
            buzzerLockoutUntilEpochMs[playerId] = lockUntil
            if let idx = players.firstIndex(where: { $0.id == playerId }) {
                players[idx].stats.earlyBuzzLockouts += 1
            }
            onNotifyPlayerLockout?(playerId, settings.buzzerLockoutMs)
            broadcast()
            return
        }

        guard phase == .buzzersOpen else { return }
        guard !ctx.attemptedPlayerIds.contains(playerId) else { return }

        // Check active lockout penalty
        if let lockUntil = buzzerLockoutUntilEpochMs[playerId], now < lockUntil {
            let remaining = Int(lockUntil - now)
            onNotifyPlayerLockout?(playerId, remaining)
            return
        }

        let reactionMs = ctx.buzzersOpenedAtEpochMs.map { Int(max(0, now - $0)) }
        beginPlayerAnswering(playerId: playerId, buzzMs: reactionMs)
    }

    private func beginPlayerAnswering(playerId: String, buzzMs: Int?, playBuzzChime: Bool = true) {
        guard var ctx = activeClue else { return }
        cancelTimersAndSpeech()

        ctx.activeBuzzerPlayerId = playerId
        ctx.buzzedAtMs = buzzMs
        ctx.liveTranscript = nil

        if playBuzzChime, let idx = players.firstIndex(where: { $0.id == playerId }) {
            players[idx].stats.buzzWins += 1
            if let ms = buzzMs {
                if let fastest = players[idx].stats.fastestBuzzMs {
                    players[idx].stats.fastestBuzzMs = min(fastest, ms)
                } else {
                    players[idx].stats.fastestBuzzMs = ms
                }
            }
        }

        let pName = player(id: playerId)?.name ?? "Player"
        let chimeDuration: TimeInterval = playBuzzChime ? playSFX(.buzzIn) : 0
        let shouldWaitForChime = playBuzzChime && settings.soundEffectsEnabled && chimeDuration > 0
        let answerSecs = settings.answerTimeSeconds

        phase = .playerAnswering

        if shouldWaitForChime {
            // Hold the mic closed and keep the answer timer paused until the TV buzz-in chime
            // (+ brief AirPlay/room echo tail) finishes completely so the chime never enters the mic!
            ctx.micReady = false
            ctx.answerDeadlineEpochMs = nil
            activeClue = ctx
            hostBannerText = "🔔 \(pName) buzzed in!"
            log("\(pName) buzzed in" + (buzzMs.map { " (\($0)ms)" } ?? "") + " — waiting for chime (\(Int(chimeDuration * 1000))ms).")
            broadcast()

            let chimeWaitMs = min(2200, max(250, Int((chimeDuration + 0.25) * 1000)))
            let clueId = ctx.clue.id
            timerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(chimeWaitMs))
                guard let self, !Task.isCancelled, !self.isPaused,
                      self.phase == .playerAnswering,
                      self.activeClue?.clue.id == clueId,
                      self.activeClue?.activeBuzzerPlayerId == playerId else { return }
                if var armedCtx = self.activeClue, armedCtx.activeBuzzerPlayerId == playerId {
                    armedCtx.micReady = true
                    armedCtx.answerDeadlineEpochMs = Self.nowEpochMs() + Int64(answerSecs * 1000)
                    self.activeClue = armedCtx
                    self.hostBannerText = "\(pName) buzzed in! Listening for your question..."
                    self.broadcast()
                    self.scheduleAIAnswerIfNeeded(playerId: playerId)
                }
                self.armAnswerTimer(clueId: clueId, playerId: playerId, durationMs: answerSecs * 1000, graceMs: 500)
            }
        } else {
            ctx.micReady = true
            ctx.answerDeadlineEpochMs = Self.nowEpochMs() + Int64(answerSecs * 1000)
            activeClue = ctx
            hostBannerText = playBuzzChime
                ? "\(pName) buzzed in! Listening for your question..."
                : "Try again, \(pName) — your mic is live!"
            log(playBuzzChime
                ? "\(pName) buzzed in" + (buzzMs.map { " (\($0)ms)" } ?? "") + "."
                : "Host reopened mic for \(pName) to try again.")
            broadcast()
            scheduleAIAnswerIfNeeded(playerId: playerId)
            armAnswerTimer(clueId: ctx.clue.id, playerId: playerId, durationMs: answerSecs * 1000, graceMs: 500)
        }
    }

    // MARK: - Unified Phase Timeout Timers

    private func armBuzzWindowTimer(clueId: String, durationMs: Int) {
        timerTask?.cancel()
        let clampedMs = max(250, durationMs)
        timerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(clampedMs))
            guard let self, !Task.isCancelled, !self.isPaused,
                  self.phase == .buzzersOpen,
                  self.activeClue?.clue.id == clueId else { return }
            self.finishClueNoWinner()
        }
    }

    private func armAnswerTimer(clueId: String, playerId: String, durationMs: Int, graceMs: Int = 500) {
        timerTask?.cancel()
        let clampedMs = max(250, durationMs + max(0, graceMs))
        timerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(clampedMs))
            guard let self, !Task.isCancelled, !self.isPaused,
                  self.phase == .playerAnswering,
                  self.activeClue?.clue.id == clueId,
                  self.activeClue?.activeBuzzerPlayerId == playerId else { return }
            self.evaluatePlayerResponse(playerId: playerId, audioData: nil, mimeType: nil, textAnswer: "")
        }
    }

    private func armFinalClueTimer(durationMs: Int) {
        timerTask?.cancel()
        let clampedMs = max(500, durationMs)
        timerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(clampedMs))
            guard let self, !Task.isCancelled, !self.isPaused,
                  self.phase == .finalClueAnswering else { return }
            self.finishFinalPerilAnswering()
        }
    }

    // MARK: - Answering & LLM Judging

    public func evaluatePlayerResponse(
        playerId: String,
        audioData: Data?,
        mimeType: String?,
        textAnswer: String?,
        liveTranscriptFallback: String? = nil
    ) {
        guard phase == .playerAnswering,
              let ctx = activeClue,
              ctx.activeBuzzerPlayerId == playerId else { return }

        cancelTimersAndSpeech()
        phase = .judging
        let playerObj = player(id: playerId)
        let playerName = playerObj?.name ?? "Contestant"
        let alreadyWarned = playerObj?.usedSingleRoundPhrasingWarning ?? false
        let typedText = textAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let liveFallback = (liveTranscriptFallback ?? (audioData?.isEmpty == false ? ctx.liveTranscript : nil) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if var updated = activeClue {
            let submitted = typedText.isEmpty ? liveFallback : typedText
            updated.liveTranscript = submitted.isEmpty ? nil : submitted
            activeClue = updated
        }
        hostBannerText = "Judging \(playerName)'s response..."
        broadcast()

        let sttCfg = currentSTTConfig()
        let sttProvider = settings.sttProvider
        let llmCfg = currentLLMConfig()
        let hostProfile = settings.activeHostProfile
        let fastMode = settings.fastJudgingEnabled
        let judgeOnly = settings.judgeOnlyMode
        let currentRound = round
        let strictness = settings.questionStrictness
        let hints = [ctx.categoryTitle, ctx.clue.answer] + ctx.clue.acceptableAnswers + ["What is", "Who is", "Where is"]
        let isServerTimeout = (audioData == nil && typedText.isEmpty)
        let nowMs = Self.nowEpochMs()
        let remainingMsBeforeDeadline: Int64? = ctx.answerDeadlineEpochMs.map { $0 - nowMs }
        // Never treat an upload right at/past the countdown deadline as a "premature cutoff"!
        // Previously, silent WAV uploads triggered by client maxDuration caused two back-to-back 7s timer resets.
        let isNearOrPastDeadline = (remainingMsBeforeDeadline ?? Int64.max) <= 1500
        let hasEarlyWindowForSilenceRescue = (remainingMsBeforeDeadline ?? 0) >= Int64(max(2500, settings.answerTimeSeconds * 500))
        let priorPartial = ctx.priorPartialTranscriptByPlayerId[playerId]
        let priorCutoffRetries = ctx.cutoffRetryCountByPlayerId[playerId, default: 0]
        let canAutoRescueCutoff = !isServerTimeout
            && !isNearOrPastDeadline
            && (playerObj?.isAI != true)
            && priorCutoffRetries < 1
        let matchContext = buildMatchContext(for: ctx, playerId: playerId, allowCutoffRetry: canAutoRescueCutoff)

        speechFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // ULTRA-FAST PATH: When the active LLM supports direct multimodal audio (Gemini OR Baseten audio models like Muse Spark),
            // transcribe + judge in ONE single call (~1.2-2.0s faster!).
            if fastMode,
               typedText.isEmpty,
               (priorPartial ?? "").isEmpty,
               let audio = audioData, !audio.isEmpty,
               let activeLLM = llmCfg,
               activeLLM.supportsDirectAudioJudging,
               (sttProvider == .auto || (activeLLM.provider == .gemini && sttProvider == .gemini) || (activeLLM.provider == .custom && sttProvider == .custom)) {
                if let directResult = try? await self.judgeService.evaluateAudioDirectlyWithGemini(
                    category: ctx.categoryTitle,
                    cluePrompt: ctx.clue.prompt,
                    expectedAnswer: ctx.clue.answer,
                    acceptableAnswers: ctx.clue.acceptableAnswers,
                    playerName: playerName,
                    audioData: audio,
                    mimeType: mimeType ?? "audio/wav",
                    round: currentRound,
                    strictness: strictness,
                    playerAlreadyUsedWarning: alreadyWarned,
                    hostProfile: hostProfile,
                    matchContext: matchContext,
                    judgeOnlyMode: judgeOnly,
                    config: activeLLM
                ) {
                    guard !Task.isCancelled, self.phase == .judging else { return }
                    let directTranscriptTrimmed = directResult.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                    let allowSilenceHere = !directTranscriptTrimmed.isEmpty || hasEarlyWindowForSilenceRescue
                    let looksCutOff = allowSilenceHere && (directResult.verdict == .cutOff
                        || (canAutoRescueCutoff && directResult.verdict == .incorrect && JudgeService.detectPrematureCutoff(
                            transcript: directResult.transcript,
                            expectedAnswer: ctx.clue.answer,
                            acceptableAnswers: ctx.clue.acceptableAnswers
                        )))
                    if looksCutOff && canAutoRescueCutoff {
                        await self.reopenAnswerMicAfterCutoff(
                            playerId: playerId,
                            partialTranscript: directResult.transcript,
                            hostCue: directResult.verdict == .cutOff ? directResult.hostResponse : nil
                        )
                        return
                    }
                    if var updated = self.activeClue {
                        updated.liveTranscript = directResult.transcript.isEmpty ? "(No speech detected)" : directResult.transcript
                        self.activeClue = updated
                        self.broadcast()
                    }
                    await self.applyJudgeResult(directResult, forPlayerId: playerId, spoken: true)
                    return
                }
            }

            var rawTranscript = typedText
            if rawTranscript.isEmpty, let audio = audioData, !audio.isEmpty {
                do {
                    rawTranscript = try await APICostTracking.track(.judging, title: "Answer transcription") {
                        try await self.sttService.transcribe(
                            audioData: audio,
                            mimeType: mimeType ?? "audio/wav",
                            hintPhrases: hints,
                            config: sttCfg
                        )
                    }
                } catch {
                    self.log("STT error: \(error.localizedDescription)")
                    rawTranscript = ""
                }
            }
            if rawTranscript.isEmpty && !liveFallback.isEmpty {
                rawTranscript = liveFallback
            }

            let transcript = JudgeService.mergePartialTranscript(prior: priorPartial, continuation: rawTranscript)

            // Instant premature-cutoff rescue BEFORE docking points or wasting an LLM call!
            // Pure silence is only rescued if it happened early (>50% of clock still left), never near timeout.
            let allowRescueForTranscript = !transcript.isEmpty || hasEarlyWindowForSilenceRescue
            if canAutoRescueCutoff && allowRescueForTranscript && JudgeService.detectPrematureCutoff(
                transcript: transcript,
                expectedAnswer: ctx.clue.answer,
                acceptableAnswers: ctx.clue.acceptableAnswers
            ) {
                guard !Task.isCancelled, self.phase == .judging else { return }
                await self.reopenAnswerMicAfterCutoff(
                    playerId: playerId,
                    partialTranscript: transcript,
                    hostCue: nil
                )
                return
            }

            if var updated = self.activeClue {
                updated.liveTranscript = transcript.isEmpty ? "(No speech detected)" : transcript
                self.activeClue = updated
                self.broadcast()
            }

            let result = await self.judgeService.evaluateAnswer(
                category: ctx.categoryTitle,
                cluePrompt: ctx.clue.prompt,
                expectedAnswer: ctx.clue.answer,
                acceptableAnswers: ctx.clue.acceptableAnswers,
                playerName: playerName,
                playerTranscript: transcript,
                round: currentRound,
                strictness: strictness,
                playerAlreadyUsedWarning: alreadyWarned,
                hostProfile: hostProfile,
                matchContext: matchContext,
                fastExactMatchEnabled: fastMode,
                judgeOnlyMode: judgeOnly,
                llmConfig: llmCfg
            )

            guard !Task.isCancelled, self.phase == .judging else { return }
            if result.verdict == .cutOff && canAutoRescueCutoff && allowRescueForTranscript {
                await self.reopenAnswerMicAfterCutoff(
                    playerId: playerId,
                    partialTranscript: transcript,
                    hostCue: result.hostResponse
                )
                return
            }
            let attemptedSpeech = typedText.isEmpty && (!isServerTimeout || priorCutoffRetries > 0)
            await self.applyJudgeResult(result, forPlayerId: playerId, spoken: attemptedSpeech)
        }
    }

    private func buildMatchContext(
        for ctx: ActiveClueContext,
        playerId: String,
        allowCutoffRetry: Bool = false
    ) -> JudgeMatchContext {
        let canRebound = !ctx.isDailyDouble && players.contains(where: { $0.id != playerId && !ctx.attemptedPlayerIds.contains($0.id) })
        let isAIPlayer = player(id: playerId)?.isAI ?? false
        let allowSpecific = !isAIPlayer && !ctx.promptedSpecificityPlayerIds.contains(playerId)
        let currentScore = player(id: playerId)?.score ?? 0
        let projectedScore = currentScore + ctx.effectiveWager
        let exitsNegatives = currentScore < 0 && projectedScore >= 0
        let streak = streakByPlayerId[playerId, default: 0]
        let completesCat = currentCategories.indices.contains(ctx.categoryIndex)
            && currentCategories[ctx.categoryIndex].clues.allSatisfy(\.isUsed)
        let remainingInRound = currentCategories.flatMap(\.clues).filter { !$0.isUsed }.count
        let narrative = narrativeTracker.buildCommentaryContext(
            forPlayerId: playerId,
            round: round,
            categoryTitle: ctx.categoryTitle,
            clueValue: ctx.effectiveWager,
            completesCategory: completesCat,
            remainingCluesInRound: remainingInRound,
            players: players
        )
        return JudgeMatchContext(
            canRebound: canRebound,
            allowBeMoreSpecific: allowSpecific,
            allowCutoffRetry: allowCutoffRetry,
            takesLeadIfCorrect: takesLead(playerId: playerId, gaining: ctx.effectiveWager),
            exitsNegativesIfCorrect: exitsNegatives,
            projectedScoreIfCorrect: projectedScore,
            currentStreak: streak,
            completesCategory: completesCat,
            scoreboardSummary: narrative.scoreboardSummary,
            narrativeBeats: narrative.beats,
            clueTidbit: ctx.clue.hostTidbit,
            clueCorrectLine: ctx.clue.hostCorrectLine,
            clueNoWinnerLine: ctx.clue.hostNoWinnerLine,
            categoryHostQuip: selectedBoard.hostQuip(forCategory: ctx.categoryTitle),
            prewrittenNarrativeLine: narrative.prewrittenCorrectLine,
            narrativeMotif: narrative.primaryMotif,
            boardDialogueHelpers: selectedBoard.dialogueHelpers,
            boardHasDialogueHelpers: selectedBoard.dialogueHelpers != nil,
            rotationSeed: narrativeTracker.totalOutcomesRecorded,
            leadRotationSeed: narrativeTracker.leadAnnouncementCount,
            recentHostResponses: narrativeTracker.recentHostResponses
        )
    }

    private func takesLead(playerId: String, gaining amount: Int) -> Bool {
        guard let score = player(id: playerId)?.score,
              let bestOpponent = players.filter({ $0.id != playerId }).map(\.score).max() else { return false }
        return score <= bestOpponent && score + amount > bestOpponent
    }

    /// Automatically turns the contestant's microphone back on without docking points when
    /// VAD or the judge detects a premature cutoff (noise trigger, bare "What is...", or mid-word clip).
    private func reopenAnswerMicAfterCutoff(
        playerId: String,
        partialTranscript: String,
        hostCue: String?
    ) async {
        guard var ctx = activeClue else { return }
        let pName = player(id: playerId)?.name ?? "Player"
        let cleanPartial = partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)

        ctx.cutoffRetryCountByPlayerId[playerId, default: 0] += 1
        if !cleanPartial.isEmpty {
            ctx.priorPartialTranscriptByPlayerId[playerId] = cleanPartial
        }
        ctx.liveTranscript = cleanPartial.isEmpty ? nil : cleanPartial
        activeClue = ctx

        let retryNum = ctx.cutoffRetryCountByPlayerId[playerId, default: 1]
        log("Premature cutoff detected for \(pName) (\"\(cleanPartial)\") — reopening mic (auto-rescue #\(retryNum)).")

        // If they already started speaking a partial phrase, give a super brisk host cue (if voice is enabled)
        // before turning the mic back on; if pure silence/chime, reopen the mic IMMEDIATELY with 0ms delay!
        if !cleanPartial.isEmpty && settings.hostVoiceEnabled {
            phase = .reboundPause
            let cue = (hostCue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? hostCue!
                : "Go ahead — finish your answer."
            hostBannerText = "🎙️ \(cue)"
            broadcast()
            await speakHost(cue)
            guard !Task.isCancelled, phase == .reboundPause else { return }
        }

        guard var liveCtx = activeClue else { return }
        cancelTimersAndSpeech()
        let rescueSecs = min(max(settings.answerTimeSeconds, 4), 6)
        let now = Self.nowEpochMs()
        voiceRetryNonce += 1
        liveCtx.activeBuzzerPlayerId = playerId
        liveCtx.micReady = true
        liveCtx.liveTranscript = cleanPartial.isEmpty ? nil : cleanPartial
        liveCtx.answerDeadlineEpochMs = now + Int64(rescueSecs * 1000)
        activeClue = liveCtx
        phase = .playerAnswering
        hostBannerText = cleanPartial.isEmpty
            ? "🎙️ Mic back on — go ahead, \(pName)!"
            : "🎙️ Keep going, \(pName) — mic is back on!"
        broadcast()
        armAnswerTimer(clueId: liveCtx.clue.id, playerId: playerId, durationMs: rescueSecs * 1000, graceMs: 500)
    }

    private func isClueStillOpen(for review: PendingRuling) -> Bool {
        guard let clueId = review.clueId else { return false }
        guard activeClue?.clue.id == clueId else { return false }
        switch phase {
        case .clueReading, .buzzersOpen, .playerAnswering, .judging, .reboundPause: return true
        default: return false
        }
    }

    public func rulingReviews(playerId: String? = nil, host: Bool = false) -> [PublicRulingChallenge] {
        let blocking = host ? reviewsHoldingFinalWagers : []
        return pendingRulings.values.sorted { $0.createdAt < $1.createdAt }.compactMap { review in
            let isAuthor = playerId == review.playerId
            let isVoter = playerId.map(review.voters.contains) ?? false
            let submitted = review.stage == .voting
            guard isAuthor || (host && (submitted || blocking.contains(review.id) || (phase == .gameOver && review.stage == .editing)))
                    || (submitted && isVoter && !review.requiresHost) else { return nil }
            let waitingForClue = isClueStillOpen(for: review)
            let seesEvidence = isAuthor || !waitingForClue
            return PublicRulingChallenge(
                id: review.id, playerId: review.playerId, prompt: review.prompt, category: review.category,
                stage: review.stage.rawValue, deadline: review.deadline,
                approvalCount: review.votes.values.filter { $0 }.count,
                voterCount: review.voters.count, canVote: submitted && isVoter && !review.requiresHost && !waitingForClue,
                hasVoted: playerId.flatMap { review.votes[$0] } != nil,
                canEdit: isAuthor && review.canEdit, requiresHost: review.requiresHost, waitingForClue: waitingForClue,
                heard: seesEvidence ? review.result.transcript : nil,
                correction: seesEvidence ? review.correction : nil
            )
        }
    }

    private func offerRulingReview(result: JudgeResult, playerId: String, clueId: String?,
                                   prompt: String, category: String, stake: Int,
                                   canEdit: Bool, officialAnswerIsPublic: Bool = false) {
        guard connectedPodiumIds.contains(playerId), let p = player(id: playerId), p.isConnected, !p.isAI,
              canEdit || !result.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let review = PendingRuling(playerId: playerId, clueId: clueId, prompt: prompt, category: category,
                                   round: round, stake: stake, result: result, canEdit: canEdit,
                                   officialAnswerIsPublic: officialAnswerIsPublic)
        pendingRulings[review.id] = review
        armRulingTimer(id: review.id, ms: settings.extendedRulingReview ? 45_000 : 25_000)
    }

    private func armRulingTimer(id: UUID, ms: Int64) {
        rulingTimers[id]?.cancel()
        pendingRulings[id]?.deadline = Self.nowEpochMs() + ms
        rulingTimers[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(ms))
            guard !Task.isCancelled else { return }
            self?.resolveRulingReview(id: id, accept: false)
        }
    }

    public func beginRulingChallenge(id: UUID, playerId: String) {
        guard !isPaused, var review = pendingRulings[id], review.playerId == playerId,
              review.stage == .offered, review.deadline.map({ $0 > Self.nowEpochMs() }) == true else { return }
        review.voters = Set(players.filter {
            !$0.isAI && $0.isConnected && $0.id != playerId && connectedPodiumIds.contains($0.id)
        }.map(\.id))
        review.stage = .editing
        pendingRulings[id] = review
        if phase == .gameOver { hostBannerText = "Scores are provisional while a ruling is under review." }
        armRulingTimer(id: id, ms: settings.extendedRulingReview ? 70_000 : 45_000)
        broadcast()
    }

    public func submitRulingChallenge(id: UUID, playerId: String, wording: String?) {
        guard !isPaused, var review = pendingRulings[id], review.playerId == playerId,
              review.stage == .editing, review.deadline.map({ $0 > Self.nowEpochMs() }) == true else { return }
        let clean = String((wording ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
        guard !clean.isEmpty || !review.result.transcript.isEmpty else { return }
        if review.canEdit, !clean.isEmpty, clean != review.result.transcript { review.correction = clean }
        if review.round == .final && finalContext?.isAnswerRevealed == true {
            review.officialAnswerIsPublic = true
        }
        review.stage = .voting
        review.voteClockStartsAfterClue = isClueStillOpen(for: review)
        pendingRulings[id] = review
        if review.voteClockStartsAfterClue {
            rulingTimers.removeValue(forKey: id)?.cancel()
            pendingRulings[id]?.deadline = nil
        } else {
            armRulingTimer(id: id, ms: settings.extendedRulingReview ? 70_000 : 45_000)
        }
        if phase == .gameOver {
            hostBannerText = "Scores are provisional while a ruling is under review."
        }
        broadcast()
    }

    public func voteOnRulingChallenge(id: UUID, playerId: String, approve: Bool) {
        guard !isPaused, var review = pendingRulings[id],
              review.stage == .voting, !review.requiresHost, !isClueStillOpen(for: review), review.voters.contains(playerId),
              review.deadline.map({ $0 > Self.nowEpochMs() }) == true,
              player(id: playerId)?.isConnected == true, review.votes[playerId] == nil else { return }
        review.votes[playerId] = approve
        pendingRulings[id] = review
        if review.voters.allSatisfy({ review.votes[$0] == true }) {
            resolveRulingReview(id: id, accept: true)
        } else {
            broadcast()
        }
    }

    public func withdrawRulingChallenge(id: UUID, playerId: String) {
        guard !isPaused, pendingRulings[id]?.playerId == playerId else { return }
        resolveRulingReview(id: id, accept: false)
    }

    public func decideRulingChallenge(id: UUID, accept: Bool) {
        guard !isPaused, let review = pendingRulings[id],
              review.voteClockStartsAfterClue || review.deadline.map({ $0 > Self.nowEpochMs() }) == true else { return }
        let canCloseUnsubmitted = reviewsHoldingFinalWagers.contains(id) || (phase == .gameOver && review.stage == .editing)
        guard review.stage == .voting || (!accept && canCloseUnsubmitted) else { return }
        resolveRulingReview(id: id, accept: accept)
    }

    private func clearRulingReview() {
        for timer in rulingTimers.values { timer.cancel() }
        rulingTimers.removeAll()
        pendingRulings.removeAll()
        pendingRulingBoardControl = nil
        rulingAnnouncementTimer?.cancel()
        rulingAnnouncement = nil
        rulingSpeechTask?.cancel()
        rulingSpeechTask = nil
        rulingSpeechQueue.removeAll()
    }

    private func cancelReviewOfAnswer(clueId: String, playerId: String) {
        for review in pendingRulings.values where review.clueId == clueId && review.playerId == playerId {
            removeRulingReview(id: review.id)
        }
    }

    private func removeRulingReview(id: UUID) {
        rulingTimers.removeValue(forKey: id)?.cancel()
        pendingRulings.removeValue(forKey: id)
    }

    private func resolveRulingReview(id: UUID, accept: Bool) {
        guard let review = pendingRulings[id] else { return }
        removeRulingReview(id: id)
        if accept, let index = players.firstIndex(where: { $0.id == review.playerId }) {
            creditReviewedAnswer(review, playerIndex: index)
        }
        if phase == .gameOver && review.stage != .offered && !hasActiveRulingReviews {
            announceGameResultIfReady()
        } else {
            broadcast()
        }
    }

    private func creditReviewedAnswer(_ review: PendingRuling, playerIndex index: Int) {
        let name = players[index].name
        var result = review.result
        result.verdict = .correct
        result.hostResponse = "Ruling overturned. \(name)’s answer counts."
        result.reasoning = "Approved after ruling review."
        result.transcript = review.correction ?? review.result.transcript

        if let clueId = review.clueId {
            players[index].score += 2 * review.stake
            players[index].stats.incorrectCount = max(0, players[index].stats.incorrectCount - 1)
            players[index].stats.correctCount += 1
            narrativeTracker.correctRecordedMiss(playerId: review.playerId, round: review.round, categoryTitle: review.category)
            updateFinalWagerEligibility(reopenWagerFor: review.playerId)
            if var clue = activeClue, clue.clue.id == clueId {
                updateReviewedClue(&clue, playerId: review.playerId, stake: review.stake, result: result)
                activeClue = clue
            }
            if var clue = lastCompletedClue, clue.clue.id == clueId {
                updateReviewedClue(&clue, playerId: review.playerId, stake: review.stake, result: result)
                lastCompletedClue = clue
            }
        } else if var fc = finalContext, var sub = fc.submissions[review.playerId],
                  sub.judgeResult?.verdict != .correct {
            if sub.isWagerRevealed { players[index].score += 2 * review.stake }
            sub.judgeResult = result
            sub.responseText = result.transcript
            fc.isAnswerRevealed = true
            fc.submissions[review.playerId] = sub
            finalContext = fc
        }

        if var t = tournament, t.hasRecordedCurrentGame,
           var scores = t.gameScoresByPlayerId[review.playerId], !scores.isEmpty {
            scores[scores.count - 1] = players[index].score
            t.gameScoresByPlayerId[review.playerId] = scores
            tournament = t
        }
        var announcement = result.hostResponse
        if review.clueId != nil, round != .final, phase != .gameOver, phase != .lobby,
           round == .single || currentCategories.contains(where: { $0.clues.contains { !$0.isUsed } }) {
            pendingRulingBoardControl = review.playerId
            if phase == .board { applyRulingBoardControl() }
            announcement += " \(name) has the next pick."
        }
        announceRulingReversal(announcement, spoken: result.hostResponse)
    }

    @discardableResult
    private func applyRulingBoardControl() -> Bool {
        guard let playerId = pendingRulingBoardControl else { return false }
        pendingRulingBoardControl = nil
        guard let player = player(id: playerId) else { return false }
        selectingPlayerId = player.id
        boardPickToken = UUID()
        if isProcessingVoiceCommand {
            highlightedCategoryIndex = nil
            highlightedClueIndex = nil
        }
        voiceCommandTask?.cancel()
        voiceCommandTask = nil
        isProcessingVoiceCommand = false
        aiActionTask?.cancel()
        aiActionTask = nil
        hostBannerText = "\(player.name), select a category and amount—by voice or tap."
        return true
    }

    private func announceRulingReversal(_ text: String, spoken: String) {
        log(text)
        rulingAnnouncement = text
        if settings.hostVoiceEnabled { rulingSpeechQueue.append(spoken) }
        rulingAnnouncementTimer?.cancel()
        rulingAnnouncementTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self else { return }
            self.rulingAnnouncement = nil
            self.broadcast()
        }
    }

    private func scheduleRulingReversalSpeech() {
        guard rulingSpeechTask == nil, !rulingSpeechQueue.isEmpty, canSpeakRulingReversal else { return }
        rulingSpeechTask = Task { @MainActor [weak self] in
            // Let the ordinary board or result announcement start first.
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            guard self.canSpeakRulingReversal, let line = self.rulingSpeechQueue.first else {
                self.rulingSpeechTask = nil
                self.broadcast()
                return
            }
            self.broadcast()
            await self.speakHost(line)
            guard !Task.isCancelled else { return }
            self.rulingSpeechQueue.removeFirst()
            self.rulingSpeechTask = nil
            self.broadcast()
        }
    }

    private var canSpeakRulingReversal: Bool {
        !isPaused && !hostAudio.isSpeaking && !isProcessingVoiceCommand &&
            (phase == .board || phase == .finalCategoryWager || phase == .gameOver)
    }

    private func updateReviewedClue(_ clue: inout ActiveClueContext, playerId: String, stake: Int, result: JudgeResult) {
        clue.setAwardedDelta(stake, for: playerId)
        if clue.lastAnsweredPlayerId == playerId {
            clue.lastJudgeResult = result
            clue.lastAwardedDelta = stake
        }
    }

    private func applyJudgeResult(_ result: JudgeResult, forPlayerId playerId: String,
                                  spoken: Bool = false) async {
        guard var ctx = activeClue else { return }
        let pName = player(id: playerId)?.name ?? "Player"

        // Authentic Jeopardy "Be more specific!" follow-up — gives the player 4 seconds to clarify without docking points!
        if result.verdict == .needsMoreSpecific && !ctx.promptedSpecificityPlayerIds.contains(playerId) {
            ctx.promptedSpecificityPlayerIds.append(playerId)
            narrativeTracker.rememberHostResponse(result.hostResponse)
            ctx.lastJudgeResult = result
            activeClue = ctx
            phase = .reboundPause
            hostBannerText = result.hostResponse
            log("\(pName) said \"\(result.transcript)\" -> BE MORE SPECIFIC.")
            broadcast()

            await speakHost(result.hostResponse)
            guard !Task.isCancelled, phase == .reboundPause else { return }
            beginSpecificityFollowUp(playerId: playerId)
            return
        }

        let isCorrect = (result.verdict == .correct || result.verdict == .phrasingWarning)
        narrativeTracker.rememberHostResponse(result.hostResponse)
        let delta = isCorrect ? ctx.effectiveWager : -ctx.effectiveWager
        if isCorrect && takesLead(playerId: playerId, gaining: delta) {
            narrativeTracker.recordLeadAnnouncement()
        }

        if let idx = players.firstIndex(where: { $0.id == playerId }) {
            players[idx].score += delta
            if isCorrect {
                players[idx].stats.correctCount += 1
                // Answering right continues ONLY this player's consecutive run; all other players' streaks reset!
                let nextStreak = streakByPlayerId[playerId, default: 0] + 1
                streakByPlayerId = [playerId: nextStreak]
                if result.verdict == .phrasingWarning {
                    players[idx].usedSingleRoundPhrasingWarning = true
                }
            } else {
                players[idx].stats.incorrectCount += 1
                streakByPlayerId[playerId] = 0
            }
        }
        narrativeTracker.recordOutcome(
            playerId: playerId,
            round: round,
            categoryTitle: ctx.categoryTitle,
            isCorrect: isCorrect,
            updatedPlayers: players
        )

        ctx.lastJudgeResult = result
        ctx.lastAwardedDelta = delta
        ctx.lastAnsweredPlayerId = playerId
        ctx.setAwardedDelta(delta, for: playerId)
        if !ctx.attemptedPlayerIds.contains(playerId) {
            ctx.attemptedPlayerIds.append(playerId)
        }
        activeClue = ctx
        if !isCorrect {
            offerRulingReview(result: result, playerId: playerId, clueId: ctx.clue.id, prompt: ctx.clue.prompt,
                              category: ctx.categoryTitle, stake: ctx.effectiveWager, canEdit: spoken)
        }

        log("\(pName) said \"\(result.transcript)\" -> \(result.verdict.rawValue.uppercased()) (\(delta >= 0 ? "+" : "")$\(delta)). \(result.reasoning)")

        if isCorrect {
            selectingPlayerId = playerId
            phase = .clueResult
            hostBannerText = result.hostResponse
            playSFX(.correct)
            broadcast()

            await speakHost(result.hostResponse)
            guard !Task.isCancelled, phase == .clueResult else { return }
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, phase == .clueResult else { return }
            enterBoardPhase(announceSelector: false)
        } else {
            hostBannerText = result.hostResponse
            playSFX(.incorrect)

            let anyoneLeft = !ctx.isDailyDouble && players.contains(where: { !ctx.attemptedPlayerIds.contains($0.id) })
            if anyoneLeft {
                // Dedicated rebound pause while host reacts (no unfair early-buzz lockout!)
                phase = .reboundPause
                broadcast()
                await speakHost(result.hostResponse)
                guard !Task.isCancelled, phase == .reboundPause else { return }
                openBuzzers()
            } else {
                phase = .clueResult
                let alreadyRevealed = result.hostResponse.localizedCaseInsensitiveContains(ctx.clue.answer)
                let revealLine = alreadyRevealed
                    ? result.hostResponse
                    : "\(result.hostResponse) We were looking for \(ctx.clue.answer)."
                hostBannerText = revealLine
                broadcast()
                await speakHost(revealLine)
                guard !Task.isCancelled, phase == .clueResult else { return }
                try? await Task.sleep(for: .milliseconds(550))
                guard !Task.isCancelled, phase == .clueResult else { return }
                enterBoardPhase(announceSelector: false)
            }
        }
    }

    private func beginSpecificityFollowUp(playerId: String) {
        guard var ctx = activeClue else { return }
        cancelTimersAndSpeech()
        let followUpSecs = 5
        let now = Self.nowEpochMs()
        ctx.activeBuzzerPlayerId = playerId
        ctx.micReady = true
        ctx.liveTranscript = nil
        ctx.answerDeadlineEpochMs = now + Int64(followUpSecs * 1000)
        activeClue = ctx
        phase = .playerAnswering

        let pName = player(id: playerId)?.name ?? "Player"
        hostBannerText = "\(pName), be more specific..."
        playSFX(.buzzOpen)
        broadcast()
        aiResolvedThoughtsByPlayerId.removeValue(forKey: playerId)
        scheduleAIAnswerIfNeeded(playerId: playerId)
        armAnswerTimer(clueId: ctx.clue.id, playerId: playerId, durationMs: followUpSecs * 1000, graceMs: 500)
    }

    private func finishClueNoWinner() {
        guard let ctx = activeClue else { return }
        cancelTimersAndSpeech()
        streakByPlayerId = [:]
        phase = .clueResult
        let immediateBanner = "Time's up — \(ctx.clue.answer)"
        hostBannerText = immediateBanner
        log("No winner. Answer: \(ctx.clue.answer)")
        playSFX(.timesUp)
        broadcast()

        let llmCfg = currentLLMConfig()
        let hostProfile = settings.activeHostProfile
        let category = ctx.categoryTitle
        let prompt = ctx.clue.prompt
        let answer = ctx.clue.answer
        let tidbit = ctx.clue.hostTidbit
        let noWinnerLine = ctx.clue.hostNoWinnerLine
        let boardHelpers = selectedBoard.dialogueHelpers
        let judgeOnly = settings.judgeOnlyMode
        let rotSeed = narrativeTracker.totalOutcomesRecorded + ctx.categoryIndex * 5 + ctx.clueIndex

        speechFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let revealText = await self.judgeService.generateNoWinnerReveal(
                category: category,
                cluePrompt: prompt,
                expectedAnswer: answer,
                hostProfile: hostProfile,
                clueTidbit: tidbit,
                clueNoWinnerLine: noWinnerLine,
                boardDialogueHelpers: boardHelpers,
                boardHasDialogueHelpers: boardHelpers != nil,
                judgeOnlyMode: judgeOnly,
                rotationSeed: rotSeed,
                recentHostResponses: self.narrativeTracker.recentHostResponses,
                llmConfig: llmCfg
            )
            guard !Task.isCancelled, self.phase == .clueResult else { return }
            self.narrativeTracker.rememberHostResponse(revealText)
            self.hostBannerText = revealText
            self.broadcast()
            await self.speakHost(revealText)
            guard !Task.isCancelled, self.phase == .clueResult else { return }
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, self.phase == .clueResult else { return }
            self.enterBoardPhase(announceSelector: false)
        }
    }

    // MARK: - Host Override & Try Again Controls

    /// Reverses any score/stat impact from the active (or just-completed) clue and immediately
    /// re-opens the contestant's microphone with a fresh full timer (with zero buzz-in chime interference!).
    public func hostRetryLastAnswer(playerId explicitPlayerId: String? = nil) {
        let sourceCtx: ActiveClueContext?
        if let live = activeClue {
            sourceCtx = live
        } else if let prev = lastCompletedClue {
            sourceCtx = prev
        } else {
            return
        }
        guard var ctx = sourceCtx else { return }
        guard let targetId = explicitPlayerId ?? ctx.lastAnsweredPlayerId ?? ctx.activeBuzzerPlayerId else { return }

        cancelTimersAndSpeech()

        cancelReviewOfAnswer(clueId: ctx.clue.id, playerId: targetId)
        // Reverse any score & stat change if this player was already judged on this clue
        if let prevDelta = ctx.awardedDelta(for: targetId),
           let idx = players.firstIndex(where: { $0.id == targetId }) {
            players[idx].score -= prevDelta
            if prevDelta > 0 {
                players[idx].stats.correctCount = max(0, players[idx].stats.correctCount - 1)
            } else if prevDelta < 0 {
                players[idx].stats.incorrectCount = max(0, players[idx].stats.incorrectCount - 1)
            }
            ctx.setAwardedDelta(nil, for: targetId)
        }

        ctx.attemptedPlayerIds.removeAll { $0 == targetId }
        ctx.cutoffRetryCountByPlayerId[targetId] = 0
        ctx.priorPartialTranscriptByPlayerId[targetId] = nil
        ctx.lastJudgeResult = nil
        ctx.lastAwardedDelta = nil
        ctx.lastAnsweredPlayerId = nil
        ctx.liveTranscript = nil
        voiceRetryNonce += 1
        activeClue = ctx
        lastCompletedClue = nil

        beginPlayerAnswering(playerId: targetId, buzzMs: nil, playBuzzChime: false)
    }

    public func hostOverrideLastVerdict(accept: Bool, playerId explicitPlayerId: String? = nil) {
        let restoringFromBoard = (activeClue == nil && lastCompletedClue != nil)
        guard var ctx = activeClue ?? lastCompletedClue else { return }
        let resolvedPlayerId = explicitPlayerId
            ?? ctx.lastAnsweredPlayerId
            ?? ctx.activeBuzzerPlayerId
            ?? ctx.dailyDoublePlayerId
            ?? (players.count == 1 ? players.first?.id : nil)
        guard let targetPlayerId = resolvedPlayerId,
              let idx = players.firstIndex(where: { $0.id == targetPlayerId }) else { return }
        cancelReviewOfAnswer(clueId: ctx.clue.id, playerId: targetPlayerId)
        if restoringFromBoard {
            lastCompletedClue = nil
        }

        cancelTimersAndSpeech()
        let prevDelta = ctx.awardedDelta(for: targetPlayerId) ?? 0
        let newDelta = accept ? ctx.effectiveWager : -ctx.effectiveWager
        let adjustment = newDelta - prevDelta
        let scoreBeforeOverride = players[idx].score
        players[idx].score += adjustment
        let newScore = players[idx].score

        if accept {
            if prevDelta < 0 {
                players[idx].stats.incorrectCount = max(0, players[idx].stats.incorrectCount - 1)
            }
            if prevDelta <= 0 {
                players[idx].stats.correctCount += 1
            }
        } else {
            if prevDelta > 0 {
                players[idx].stats.correctCount = max(0, players[idx].stats.correctCount - 1)
            }
            if prevDelta >= 0 {
                players[idx].stats.incorrectCount += 1
            }
        }

        let pName = players[idx].name
        let cameOutOfNegatives = accept && scoreBeforeOverride < 0 && newScore >= 0
        let rulingLine: String
        if accept {
            if cameOutOfNegatives {
                rulingLine = newScore == 0
                    ? "Our judges have reviewed that—we're going to credit \(pName), and that brings you out of the red and back to even!"
                    : "Our judges have reviewed that—we're going to credit \(pName), and that puts you out of the red at $\(newScore)!"
            } else {
                rulingLine = "Our judges have reviewed that—we're going to credit \(pName)!"
            }
        } else {
            rulingLine = "After review, our judges cannot accept that response, \(pName)."
        }
        ctx.setAwardedDelta(newDelta, for: targetPlayerId)
        ctx.lastAnsweredPlayerId = targetPlayerId
        ctx.lastAwardedDelta = newDelta
        if !ctx.attemptedPlayerIds.contains(targetPlayerId) {
            ctx.attemptedPlayerIds.append(targetPlayerId)
        }
        ctx.lastJudgeResult = JudgeResult(
            verdict: accept ? .correct : .incorrect,
            confidence: 1.0,
            hostResponse: rulingLine,
            reasoning: "Manual host override.",
            transcript: ctx.liveTranscript ?? "",
            usedFallback: false
        )
        activeClue = ctx
        hostBannerText = rulingLine
        log("Host override for \(pName): \(accept ? "ACCEPTED" : "REJECTED") (adjustment \(adjustment >= 0 ? "+" : "")$\(adjustment)).")

        if accept {
            selectingPlayerId = targetPlayerId
            phase = .clueResult
            playSFX(.correct)
            broadcast()
            speechFlowTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.speakHost(rulingLine)
                guard !Task.isCancelled, self.phase == .clueResult else { return }
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, self.phase == .clueResult else { return }
                self.enterBoardPhase(announceSelector: false)
            }
        } else {
            playSFX(.incorrect)
            let anyoneLeft = !ctx.isDailyDouble && players.contains(where: { !ctx.attemptedPlayerIds.contains($0.id) })
            if anyoneLeft {
                phase = .reboundPause
                broadcast()
                speechFlowTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.speakHost(rulingLine)
                    guard !Task.isCancelled, self.phase == .reboundPause else { return }
                    self.openBuzzers()
                }
            } else {
                phase = .clueResult
                broadcast()
                speechFlowTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.speakHost("\(rulingLine) The correct response is: What is \(ctx.clue.answer)?")
                    guard !Task.isCancelled, self.phase == .clueResult else { return }
                    try? await Task.sleep(for: .milliseconds(1600))
                    guard !Task.isCancelled, self.phase == .clueResult else { return }
                    self.enterBoardPhase(announceSelector: false)
                }
            }
        }
    }

    public func hostGiveBoardControl(toPlayerId playerId: String) {
        guard let p = player(id: playerId) else { return }
        pendingRulingBoardControl = nil
        boardPickToken = UUID()
        selectingPlayerId = playerId
        log("Host gave board control to \(p.name).")
        if phase == .board {
            aiActionTask?.cancel()
            aiActionTask = nil
            hostBannerText = "\(p.name), select a category and amount—by voice or tap."
        }
        broadcast()
        if phase == .board {
            scheduleAIBoardSelectionIfNeeded()
        }
    }

    public func hostReturnToBoard() {
        cancelTimersAndSpeech()
        sfx.stopThinkingMusic()
        enterBoardPhase(announceSelector: false)
    }

    /// Returns the canonical answer for the active clue or Final Peril — ONLY for authenticated Host Remote peek requests.
    public func hostSecretAnswerText() -> String? {
        if let ctx = activeClue {
            return "What is \(ctx.clue.answer)?"
        }
        if let prev = lastCompletedClue {
            return "What is \(prev.clue.answer)?"
        }
        if let fc = finalContext {
            return "What is \(fc.answer)?"
        }
        return nil
    }

    public func hostAdjustScore(playerId: String, delta: Int) {
        guard let idx = players.firstIndex(where: { $0.id == playerId }) else { return }
        players[idx].score += delta
        log("Host adjusted \(players[idx].name)'s score by \(delta >= 0 ? "+" : "")$\(delta).")
        broadcast()
    }

    public func hostRereadClue() {
        guard let ctx = activeClue else { return }
        speechFlowTask?.cancel()
        speechFlowTask = Task { @MainActor [weak self] in
            await self?.speakHost(ctx.clue.prompt)
        }
    }

    // MARK: - Final Peril

    public func beginFinalPeril() {
        guard round != .final else { return }
        pendingRulingBoardControl = nil
        cancelTimersAndSpeech()
        cancelAIThoughtTasks()
        sfx.stopThinkingMusic()
        round = .final
        activeClue = nil

        let fc = selectedBoard.finalClue
        finalContext = FinalPerilContext(
            category: fc.category,
            prompt: fc.prompt,
            answer: fc.answer,
            eligiblePlayerIds: finalEligiblePlayers()
        )
        phase = .finalCategoryWager
        hostBannerText = "FINAL PERIL! Category: \(fc.category). Lock in your wagers on your phones!"
        log("Final Peril started — Category: \(fc.category)")
        playSFX(.boardFill)
        broadcast()

        let wagerCue = finalWagersWaitingForReviews ? "" : " Players, please lock in your wagers."
        let finalIntroSpeech: String = {
            if let teaser = selectedBoard.dialogueHelpers?.finalPerilTeaser, !teaser.isEmpty {
                let punctuated = (teaser.hasSuffix(".") || teaser.hasSuffix("!") || teaser.hasSuffix("?"))
                    ? teaser
                    : "\(teaser)."
                return "\(punctuated) Tonight's Final Peril category is: \(fc.category).\(wagerCue)"
            }
            return "It is time for Final Peril! Tonight's category is: \(fc.category).\(wagerCue)"
        }()

        speechFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Pre-generate the Final Peril clue audio while contestants lock in their secret wagers!
            if self.settings.hostVoiceEnabled {
                let clueSpeech = "Here is your Final Peril clue: \(fc.prompt). Good luck—\(self.settings.finalPerilSeconds) seconds."
                self.hostAudio.prefetch(texts: [clueSpeech], config: self.currentTTSConfig(), maxConcurrent: 1, replaceExisting: false)
            }
            await self.speakHost(finalIntroSpeech)
            guard !Task.isCancelled, self.phase == .finalCategoryWager else { return }
            // Wait until the host finishes announcing the category before AI contestants lock wagers
            // (prevents all-AI matches from cutting off the category announcement mid-sentence!).
            self.scheduleAIFinalWagersIfNeeded()
            self.armGroupFinalWagerTimer()
        }
    }

    private func finalEligiblePlayers() -> [String] {
        let positive = players.filter { $0.score > 0 }.map(\.id)
        return positive.isEmpty ? players.map(\.id) : positive
    }

    private func updateFinalWagerEligibility(reopenWagerFor playerId: String? = nil) {
        guard phase == .finalCategoryWager, var context = finalContext else { return }
        let eligible = finalEligiblePlayers()
        context.eligiblePlayerIds = eligible
        context.submissions = context.submissions.filter { eligible.contains($0.key) }
        if let playerId { context.submissions[playerId]?.wager = nil }
        finalContext = context
    }

    private func refreshFinalWagerReviewHold() {
        guard phase == .finalCategoryWager else {
            finalWagersWereHeld = false
            return
        }
        let waiting = finalWagersWaitingForReviews
        guard waiting != finalWagersWereHeld else { return }
        finalWagersWereHeld = waiting
        if waiting {
            finalWagerTask?.cancel()
            finalWagerEndsAt = nil
            pausedWagerMs = nil
            aiFinalTask?.cancel()
            hostBannerText = "Final wagers open once the ruling is settled."
        } else {
            updateFinalWagerEligibility()
            hostBannerText = "Lock in your Final Peril wagers."
            scheduleAIFinalWagersIfNeeded()
            armGroupFinalWagerTimer(notify: false)
        }
    }

    private func armGroupFinalWagerTimer(after remaining: Int64? = nil, notify: Bool = true) {
        guard phoneGroupPlay, phase == .finalCategoryWager, !isPaused,
              !finalWagersWaitingForReviews, settings.groupFinalWagerSeconds > 0 else { return }
        let ms = remaining ?? Int64(settings.groupFinalWagerSeconds * 1000)
        finalWagerTask?.cancel()
        finalWagerEndsAt = Self.nowEpochMs() + ms
        finalWagerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(ms))
            guard !Task.isCancelled, let self, !self.isPaused else { return }
            self.startFinalPerilClue()
        }
        if notify { broadcast() }
    }

    public func submitFinalWager(playerId: String, wager: Int) {
        guard phase == .finalCategoryWager, !finalWagersWaitingForReviews,
              var fc = finalContext,
              fc.eligiblePlayerIds.contains(playerId) else { return }

        let maxW = maxFinalWager(for: playerId)
        let clamped = min(max(wager, 0), maxW)
        var sub = fc.submissions[playerId] ?? FinalSubmission(playerId: playerId)
        sub.wager = clamped
        fc.submissions[playerId] = sub
        finalContext = fc
        broadcast()

        let allLocked = fc.eligiblePlayerIds.allSatisfy { fc.submissions[$0]?.wager != nil }
        if allLocked {
            startFinalPerilClue()
        }
    }

    public func startFinalPerilClue() {
        guard phase == .finalCategoryWager, !finalWagersWaitingForReviews, var fc = finalContext else { return }
        questionBank?.recordPlayed(ClueFact(selectedBoard.finalClue))
        finalWagerTask?.cancel()
        finalWagerEndsAt = nil
        cancelTimersAndSpeech()

        // Default any missing wagers to 0
        for pid in fc.eligiblePlayerIds where fc.submissions[pid]?.wager == nil {
            var sub = fc.submissions[pid] ?? FinalSubmission(playerId: pid)
            sub.wager = 0
            fc.submissions[pid] = sub
        }

        let secs = settings.finalPerilSeconds
        fc.answerDeadlineEpochMs = nil // Countdown begins right after host finishes reading the clue!
        finalContext = fc
        phase = .finalClueAnswering
        hostBannerText = "FINAL PERIL — Listen to the clue..."
        broadcast()

        speechFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.speakHost("Here is your Final Peril clue: \(fc.prompt). Good luck—\(secs) seconds.")
            guard !Task.isCancelled, self.phase == .finalClueAnswering else { return }
            if var liveFC = self.finalContext {
                liveFC.answerDeadlineEpochMs = Self.nowEpochMs() + Int64(secs * 1000)
                self.finalContext = liveFC
            }
            self.hostBannerText = "FINAL PERIL — \(secs) seconds on the clock! Submit your response."
            self.playSFX(.finalThink)
            self.broadcast()
            self.armFinalClueTimer(durationMs: secs * 1000 + 800)
            self.scheduleAIFinalResponsesIfNeeded()
        }
    }

    public func submitFinalResponse(
        playerId: String,
        audioData: Data?,
        mimeType: String?,
        textAnswer: String?
    ) {
        guard phase == .finalClueAnswering,
              let fc = finalContext,
              fc.eligiblePlayerIds.contains(playerId) else { return }

        let sttCfg = currentSTTConfig()
        let hints = [fc.category, fc.answer] + selectedBoard.finalClue.acceptableAnswers + ["What is", "Who is"]

        Task { @MainActor [weak self] in
            guard let self else { return }
            var answerText = textAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if answerText.isEmpty, let audio = audioData, !audio.isEmpty {
                answerText = (try? await APICostTracking.track(.judging, title: "Final Peril transcription") {
                    try await self.sttService.transcribe(
                        audioData: audio,
                        mimeType: mimeType ?? "audio/wav",
                        hintPhrases: hints,
                        config: sttCfg
                    )
                }) ?? ""
            }

            guard self.phase == .finalClueAnswering, var latestFC = self.finalContext,
                  latestFC.eligiblePlayerIds.contains(playerId) else { return }
            var sub = latestFC.submissions[playerId] ?? FinalSubmission(playerId: playerId)
            guard sub.responseText == nil else { return }
            sub.responseText = answerText
            sub.wasSpoken = (textAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                && audioData?.isEmpty == false
            latestFC.submissions[playerId] = sub
            self.finalContext = latestFC
            self.broadcast()

            let allSubmitted = latestFC.eligiblePlayerIds.allSatisfy { latestFC.submissions[$0]?.responseText != nil }
            if allSubmitted && self.phase == .finalClueAnswering {
                self.finishFinalPerilAnswering()
            }
        }
    }

    public func finishFinalPerilAnswering() {
        guard phase == .finalClueAnswering, let fc = finalContext else { return }
        cancelTimersAndSpeech()
        sfx.stopThinkingMusic()
        playSFX(.timesUp)
        phase = .finalReveal
        hostBannerText = "Time's up! Judging Final Peril responses..."
        broadcast()

        let llmCfg = currentLLMConfig()
        let hostProfile = settings.activeHostProfile
        let fastMode = settings.fastJudgingEnabled
        let judgeOnly = settings.judgeOnlyMode
        let strictness = settings.questionStrictness
        let finalClue = selectedBoard.finalClue

        speechFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Order reveal from lowest score to highest score for maximum drama!
            let orderedIds = fc.eligiblePlayerIds.sorted {
                (self.player(id: $0)?.score ?? 0) < (self.player(id: $1)?.score ?? 0)
            }
            var updatedFC = fc
            updatedFC.eligiblePlayerIds = orderedIds

            let judgeRef = self.judgeService
            let jobs: [(String, String, String)] = orderedIds.map { pid in
                let pName = self.player(id: pid)?.name ?? "Player"
                let resp = updatedFC.submissions[pid]?.responseText ?? ""
                return (pid, pName, resp)
            }

            // Judge all Final Peril players concurrently!
            let judgedById: [String: JudgeResult] = await withTaskGroup(of: (String, JudgeResult).self) { group in
                for (pid, pName, resp) in jobs {
                    group.addTask {
                        let judged = await judgeRef.evaluateAnswer(
                            category: finalClue.category,
                            cluePrompt: finalClue.prompt,
                            expectedAnswer: finalClue.answer,
                            acceptableAnswers: finalClue.acceptableAnswers,
                            playerName: pName,
                            playerTranscript: resp,
                            round: .final,
                            strictness: strictness,
                            playerAlreadyUsedWarning: true,
                            hostProfile: hostProfile,
                            fastExactMatchEnabled: fastMode,
                            judgeOnlyMode: judgeOnly,
                            llmConfig: llmCfg
                        )
                        return (pid, judged)
                    }
                }
                var map: [String: JudgeResult] = [:]
                for await (pid, res) in group { map[pid] = res }
                return map
            }

            for (pid, judged) in judgedById {
                var sub = updatedFC.submissions[pid] ?? FinalSubmission(playerId: pid)
                sub.judgeResult = judged
                updatedFC.submissions[pid] = sub
            }

            updatedFC.currentRevealIndex = -1
            updatedFC.isAnswerRevealed = false
            self.finalContext = updatedFC
            self.hostBannerText = "Pens down! Let's reveal each contestant's Final Peril response."
            self.broadcast()

            // Pre-generate ALL contestants' 2-step reveal lines (Answer FIRST, then Wager!) concurrently
            // while the intro plays -> 0ms TTS wait during the suspenseful reveal!
            if self.settings.hostVoiceEnabled {
                var revealQueue: [String] = []
                var anyRight = false
                for pid in orderedIds {
                    let pName = self.player(id: pid)?.name ?? "Player"
                    let baseScore = self.player(id: pid)?.score ?? 0
                    let sub = updatedFC.submissions[pid]
                    let wager = sub?.wager ?? 0
                    let isRight = sub?.judgeResult?.verdict == .correct || sub?.judgeResult?.verdict == .phrasingWarning
                    if isRight { anyRight = true }
                    let wrote = sub?.responseText?.isEmpty == false ? sub!.responseText! : "nothing"
                    let projectedScore = baseScore + (isRight ? wager : -wager)
                    revealQueue.append(Self.finalRevealAnswerSpokenLine(
                        playerName: pName,
                        wrote: wrote,
                        isCorrect: isRight
                    ))
                    revealQueue.append(Self.finalRevealWagerSpokenLine(
                        playerName: pName,
                        isCorrect: isRight,
                        wager: wager,
                        previousScore: baseScore,
                        newScore: projectedScore
                    ))
                }
                if !anyRight {
                    revealQueue.append("Tough Final Peril! We were looking for: What is \(updatedFC.answer)?")
                }
                self.hostAudio.prefetch(texts: revealQueue, config: self.currentTTSConfig(), maxConcurrent: 3, replaceExisting: true)
            }

            await self.speakHost("Time is up! Pens down — let's see what everyone wrote for Final Peril.")
            // Auto-reveal first player after short pause
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled, self.phase == .finalReveal {
                self.revealNextFinalPlayer()
            }
        }
    }

    private static func finalRevealAnswerSpokenLine(
        playerName: String,
        wrote: String,
        isCorrect: Bool
    ) -> String {
        if wrote == "nothing" {
            return "\(playerName), you didn't get an answer down in time."
        }
        if isCorrect {
            return "\(playerName), let's see what you wrote: \(wrote). That is correct!"
        } else {
            return "\(playerName), let's see what you wrote: \(wrote). Sorry, that's not what we were looking for."
        }
    }

    private static func finalRevealWagerSpokenLine(
        playerName: String,
        isCorrect: Bool,
        wager: Int,
        previousScore: Int = 0,
        newScore: Int
    ) -> String {
        if isCorrect {
            if wager == 0 {
                return "Let's see your wager... zero dollars, so you stay at \(newScore) dollars."
            }
            let outOfRed = (previousScore < 0 && newScore >= 0) ? " — out of the red" : ""
            return "And how much did you risk? \(wager) dollars! That brings your total to \(newScore) dollars\(outOfRed)."
        } else {
            if wager == 0 {
                return "Let's see your wager... zero dollars! Smart save — you stay right at \(newScore) dollars."
            }
            return "And how much does that cost you? \(wager) dollars, dropping your total to \(newScore) dollars."
        }
    }

    /// True when the current Final Peril contestant's answer is on screen and their wager is next to drop.
    public var isAwaitingFinalWagerReveal: Bool {
        guard phase == .finalReveal,
              let fc = finalContext,
              fc.currentRevealIndex >= 0,
              fc.currentRevealIndex < fc.eligiblePlayerIds.count else { return false }
        let pid = fc.eligiblePlayerIds[fc.currentRevealIndex]
        guard let sub = fc.submissions[pid] else { return false }
        return sub.isRevealed && !sub.isWagerRevealed
    }

    public func revealNextFinalPlayer() {
        guard phase == .finalReveal, var fc = finalContext else { return }

        // Stage B (Wager Reveal): If the current contestant's answer is shown but their wager is still hidden,
        // reveal the wager NOW, apply the score delta, and build suspense before moving to the next player!
        if fc.currentRevealIndex >= 0 && fc.currentRevealIndex < fc.eligiblePlayerIds.count {
            let currentPid = fc.eligiblePlayerIds[fc.currentRevealIndex]
            if var currentSub = fc.submissions[currentPid], currentSub.isRevealed && !currentSub.isWagerRevealed {
                currentSub.isWagerRevealed = true
                let wager = currentSub.wager ?? 0
                let isCorrect = currentSub.judgeResult?.verdict == .correct || currentSub.judgeResult?.verdict == .phrasingWarning
                let scoreBeforeFinal = player(id: currentPid)?.score ?? 0
                if let pIdx = players.firstIndex(where: { $0.id == currentPid }) {
                    players[pIdx].score += isCorrect ? wager : -wager
                }
                fc.submissions[currentPid] = currentSub
                finalContext = fc

                let pName = player(id: currentPid)?.name ?? "Player"
                let newScore = player(id: currentPid)?.score ?? 0
                let deltaStr = wager == 0 ? "$0" : "\(isCorrect ? "+" : "-")$\(wager)"
                let totalStr = newScore < 0 ? "-$\(abs(newScore))" : "$\(newScore)"
                hostBannerText = "\(pName) wagered $\(wager) (\(deltaStr)) — Total: \(totalStr)"
                playSFX(wager == 0 ? .voiceSelect : (isCorrect ? .correct : .incorrect))
                broadcast()

                speechFlowTask?.cancel()
                speechFlowTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    let wagerLine = Self.finalRevealWagerSpokenLine(
                        playerName: pName,
                        isCorrect: isCorrect,
                        wager: wager,
                        previousScore: scoreBeforeFinal,
                        newScore: newScore
                    )
                    await self.speakHost(wagerLine)
                    // Pause briefly so everyone sees the new podium score, then move to the next contestant!
                    try? await Task.sleep(for: .milliseconds(900))
                    guard !Task.isCancelled, self.phase == .finalReveal else { return }
                    self.revealNextFinalPlayer()
                }
                return
            }
        }

        let nextIndex = fc.currentRevealIndex + 1

        // All contestants have had both answer & wager revealed!
        if nextIndex >= fc.eligiblePlayerIds.count {
            // If nobody got it right, reveal the canonical answer now before crowning the champion!
            if !fc.isAnswerRevealed {
                fc.isAnswerRevealed = true
                finalContext = fc
                let revealBanner = "Correct Response: What is \(fc.answer)?"
                hostBannerText = revealBanner
                broadcast()

                speechFlowTask?.cancel()
                speechFlowTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.speakHost("Tough Final Peril! We were looking for: What is \(fc.answer)?")
                    try? await Task.sleep(for: .milliseconds(900))
                    guard !Task.isCancelled, self.phase == .finalReveal else { return }
                    self.finishGame()
                }
                return
            }
            finishGame()
            return
        }

        // Stage A (Answer Reveal): Reveal ONLY the contestant's response & verdict — hold the wager back!
        fc.currentRevealIndex = nextIndex
        let pid = fc.eligiblePlayerIds[nextIndex]
        var sub = fc.submissions[pid] ?? FinalSubmission(playerId: pid)
        sub.isRevealed = true
        sub.isWagerRevealed = false
        let isCorrect = sub.judgeResult?.verdict == .correct || sub.judgeResult?.verdict == .phrasingWarning
        if isCorrect {
            // Authentic Jeopardy rule: once a contestant reveals the right response, the answer is now known!
            fc.isAnswerRevealed = true
        }
        fc.submissions[pid] = sub
        finalContext = fc

        let pName = player(id: pid)?.name ?? "Player"
        let wrote = sub.responseText?.isEmpty == false ? sub.responseText! : "nothing"
        if !isCorrect, let result = sub.judgeResult,
           sub.responseText?.isEmpty == false || sub.wasSpoken == true {
            var lockedResult = result
            lockedResult.transcript = sub.responseText ?? ""
            offerRulingReview(result: lockedResult, playerId: pid, clueId: nil, prompt: fc.prompt,
                              category: fc.category, stake: sub.wager ?? 0, canEdit: sub.wasSpoken == true,
                              officialAnswerIsPublic: fc.isAnswerRevealed)
        }
        let outcome = isCorrect ? "Correct! Now for the wager..." : "Not quite — let's see the wager..."
        hostBannerText = "\(pName): \"\(wrote)\" — \(outcome)"
        playSFX(isCorrect ? .correct : .incorrect)
        broadcast()

        speechFlowTask?.cancel()
        speechFlowTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let answerLine = Self.finalRevealAnswerSpokenLine(
                playerName: pName,
                wrote: wrote,
                isCorrect: isCorrect
            )
            await self.speakHost(answerLine)
            // Beat of dramatic suspense before revealing their bet!
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, self.phase == .finalReveal else { return }
            self.revealNextFinalPlayer()
        }
    }

    public func finishGame() {
        guard phase != .gameOver else { return }
        gameResultAnnounced = false
        clearPauseState()
        cancelTimersAndSpeech()
        sfx.stopThinkingMusic()
        phase = .gameOver

        if var t = tournament, !t.hasRecordedCurrentGame {
            for p in players {
                t.gameScoresByPlayerId[p.id, default: []].append(p.score)
            }
            t.completedBoardIds.append(selectedBoard.id)
            t.completedBoardTitles.append(selectedBoard.title)
            t.hasRecordedCurrentGame = true
            t.isComplete = (t.currentGameNumber >= t.totalGames)
            tournament = t
        }
        announceGameResultIfReady()
    }

    private func announceGameResultIfReady() {
        guard !hasActiveRulingReviews else {
            hostBannerText = "Scores are provisional while a ruling is under review."
            broadcast()
            return
        }
        let winLine: String
        if let t = tournament {
            let ranked = players.sorted { t.priorTotal(for: $0.id) > t.priorTotal(for: $1.id) }
            let leader = ranked.first
            if t.isComplete {
                if let champ = leader {
                    let grandTotal = t.priorTotal(for: champ.id)
                    winLine = "Congratulations to \(champ.name), your Champion of Champions with a \(t.totalGames)-game total of $\(grandTotal)!"
                } else {
                    winLine = "That concludes our Champion of Champions tournament!"
                }
            } else {
                if let lead = leader {
                    let leadTotal = t.priorTotal(for: lead.id)
                    winLine = "That wraps up Game \(t.currentGameNumber) of \(t.totalGames)! \(lead.name) leads the tournament with $\(leadTotal). Pick the next board whenever you're ready for Game \(t.currentGameNumber + 1)!"
                } else {
                    winLine = "Game \(t.currentGameNumber) of \(t.totalGames) is complete! Ready for Game \(t.currentGameNumber + 1)?"
                }
            }
        } else {
            let winner = players.max(by: { $0.score < $1.score })
            winLine = winner.map { "Congratulations to \($0.name), tonight's Peril champion with $\($0.score)!" } ?? "Thanks for playing Peril!"
        }

        hostBannerText = winLine
        log(winLine)
        let shouldAnnounce = !gameResultAnnounced
        gameResultAnnounced = true
        if shouldAnnounce { playSFX(.gameWin) }
        broadcast()

        guard shouldAnnounce else { return }
        speechFlowTask = Task { @MainActor [weak self] in
            await self?.speakHost(winLine)
        }
    }

    // MARK: - Snapshot Builder

    public func makePublicSnapshot() -> PublicGameSnapshot {
        let publicCats = currentCategories.enumerated().map { cIdx, cat in
            PublicBoardCategory(
                index: cIdx,
                title: cat.title,
                clues: cat.clues.enumerated().map { qIdx, q in
                    PublicBoardClue(index: qIdx, value: q.value, isUsed: q.isUsed)
                }
            )
        }

        let publicClue: PublicActiveClue? = activeClue.map { ctx in
            let revealAnswer = (phase == .clueResult) ? ctx.clue.answer : nil
            return PublicActiveClue(
                categoryIndex: ctx.categoryIndex,
                clueIndex: ctx.clueIndex,
                categoryTitle: ctx.categoryTitle,
                value: ctx.clue.value,
                effectiveWager: ctx.effectiveWager,
                prompt: (phase == .dailyDoubleIntro || phase == .dailyDoubleWager) ? "" : ctx.clue.prompt,
                isDailyDouble: ctx.isDailyDouble,
                dailyDoublePlayerId: ctx.dailyDoublePlayerId,
                transitionStyle: ctx.resolvedTransitionStyle,
                activeBuzzerPlayerId: ctx.activeBuzzerPlayerId,
                buzzedAtMs: ctx.buzzedAtMs,
                attemptedPlayerIds: ctx.attemptedPlayerIds,
                answerDeadlineEpochMs: ctx.answerDeadlineEpochMs,
                micReady: ctx.micReady,
                liveTranscript: phase == .playerAnswering ? nil : ctx.liveTranscript,
                micActivityUntilEpochMs: phase == .playerAnswering && !isPaused ? micActivityUntilEpochMs : nil,
                verdict: ctx.lastJudgeResult?.verdict,
                hostResponse: ctx.lastJudgeResult?.hostResponse,
                revealedAnswer: revealAnswer,
                lastAwardedDelta: ctx.lastAwardedDelta,
                lastAnsweredPlayerId: ctx.lastAnsweredPlayerId,
                mediaKind: ctx.resolvedMediaKind,
                mediaURL: ctx.resolvedMediaFilename.map { "/media/\($0)" },
                isPlayingClueAudio: ctx.isPlayingClueAudio
            )
        }

        let publicFinal: PublicFinalState? = finalContext.map { fc in
            let currentRevealPid = (fc.currentRevealIndex >= 0 && fc.currentRevealIndex < fc.eligiblePlayerIds.count)
                ? fc.eligiblePlayerIds[fc.currentRevealIndex]
                : nil
            let revealedSubs = fc.eligiblePlayerIds.compactMap { pid -> FinalSubmission? in
                guard var sub = fc.submissions[pid], sub.isRevealed else { return nil }
                // Hide the wager from public snapshots until Stage B (wager reveal) to preserve suspense!
                if !sub.isWagerRevealed {
                    sub.wager = nil
                }
                if let result = sub.judgeResult {
                    sub.judgeResult = JudgeResult(verdict: result.verdict, confidence: result.confidence,
                                                  hostResponse: "", reasoning: "", transcript: "")
                }
                return sub
            }
            return PublicFinalState(
                category: fc.category,
                prompt: phase == .finalCategoryWager ? nil : fc.prompt,
                revealedAnswer: (phase == .gameOver || fc.isAnswerRevealed) ? fc.answer : nil,
                eligiblePlayerIds: fc.eligiblePlayerIds,
                wagerLockedPlayerIds: fc.eligiblePlayerIds.filter { fc.submissions[$0]?.wager != nil },
                answerLockedPlayerIds: fc.eligiblePlayerIds.filter { fc.submissions[$0]?.responseText != nil },
                answerDeadlineEpochMs: fc.answerDeadlineEpochMs,
                currentRevealPlayerId: currentRevealPid,
                revealedSubmissions: revealedSubs
            )
        }

        let creditCtx = activeClue ?? lastCompletedClue
        var creditDeltas: [String: Int]? = creditCtx?.awardedDeltaByPlayerId
        if creditDeltas == nil,
           let lastPid = creditCtx?.lastAnsweredPlayerId,
           let lastDelta = creditCtx?.lastAwardedDelta {
            creditDeltas = [lastPid: lastDelta]
        }

        return PublicGameSnapshot(
            phase: phase,
            round: round,
            boardTitle: selectedBoard.title,
            joinURL: joinURL,
            httpsJoinURL: httpsJoinURL,
            maxPlayers: settings.maxPlayers,
            players: players,
            selectingPlayerId: selectingPlayerId,
            roundIntroCategoryIndex: roundIntroCategoryIndex,
            introSpotlightPlayerId: introSpotlightPlayerId,
            categories: publicCats,
            activeClue: publicClue,
            finalState: publicFinal,
            hostBannerText: hostBannerText,
            highlightedCategoryIndex: highlightedCategoryIndex,
            highlightedClueIndex: highlightedClueIndex,
            latestAudioClipURL: latestClipIdForWeb.map { "/audio/\($0).mp3" },
            latestAudioClipId: latestClipIdForWeb,
            serverEpochMs: Self.nowEpochMs(),
            buzzerLockoutUntilEpochMs: buzzerLockoutUntilEpochMs,
            maxDailyDoubleWager: currentMaxDailyDoubleWager,
            hostIsSpeaking: hostAudio.isSpeaking || rulingSpeechTask != nil,
            isPaused: isPaused,
            hostSpeechSpeed: settings.voiceSpeed,
            isProcessingVoice: isProcessingVoiceCommand,
            voiceRetryNonce: voiceRetryNonce,
            tournament: tournament,
            canRetryLastClue: (activeClue?.activeBuzzerPlayerId != nil || activeClue?.lastAnsweredPlayerId != nil || lastCompletedClue?.lastAnsweredPlayerId != nil),
            canCreditLastClue: (creditCtx != nil && !players.isEmpty),
            lastClueValue: creditCtx?.effectiveWager,
            lastClueAwardedDeltas: creditDeltas,
            lastCompletedPlayerName: player(id: activeClue?.lastAnsweredPlayerId ?? activeClue?.activeBuzzerPlayerId ?? lastCompletedClue?.lastAnsweredPlayerId)?.name,
            resumableSessionSummary: (phase == .lobby) ? resumableSession?.shortSummary : nil,
            savedGames: savedGameSlots.isEmpty ? nil : savedGameSlots.map(\.publicSummary),
            readyRoom: readyRoom,
            finalWagerEndsAt: phase == .finalCategoryWager ? finalWagerEndsAt : nil,
            finalWagersWaitingForReviews: finalWagersWaitingForReviews,
            phoneGroupPlay: phoneGroupPlay,
            pickToken: phase == .board && phoneGroupPlay ? boardPickToken : nil,
            resultsAreProvisional: phase == .gameOver && hasActiveRulingReviews,
            streakByPlayerId: streakByPlayerId.filter { $0.value >= 3 },
            rulingAnnouncement: rulingAnnouncement
        )
    }

    // MARK: - Utilities

    /// Speaks an arbitrary host line aloud (used by MCP co-hosting / puppeteering) and optionally updates the stage banner.
    public func hostSpeakCustomLine(_ text: String, updateBanner: Bool = true) async {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if updateBanner {
            hostBannerText = clean
            broadcast()
        }
        log("Host spoke custom line: \"\(clean)\"")
        await speakHost(clean)
    }

    private func playIntroBeat(_ text: String, minimumMilliseconds: Int) async {
        let clock = ContinuousClock()
        let visibleUntil = clock.now + .milliseconds(minimumMilliseconds)
        await speakHost(text)
        if phoneGroupPlay, !Task.isCancelled, phase == .roundIntro {
            try? await clock.sleep(until: visibleUntil)
        }
    }

    private func speakHost(_ text: String) async {
        let cfg = currentTTSConfig()
        let spoken = spokenTextForTTS(text)
        _ = await hostAudio.speak(spoken, enabled: settings.hostVoiceEnabled, config: cfg) { [weak self] clipId in
            guard let self else { return }
            self.latestClipIdForWeb = clipId
            self.broadcast(audioURL: "/audio/\(clipId).mp3")
        }
        // Broadcast once host finishes speaking so player phones know it's safe to auto-open the mic
        // (skip if this speech task was cancelled by a phase transition / buzz-in!)
        if !Task.isCancelled {
            broadcast()
        }
    }

    @discardableResult
    private func playSFX(_ cue: SoundCue) -> TimeInterval {
        syncAudioSettings()
        let dur = sfx.play(cue)
        broadcast(sfx: cue.rawValue)
        return dur
    }

    public func broadcast(sfx: String? = nil, audioURL: String? = nil) {
        if !isPaused {
            for (id, review) in pendingRulings {
                if review.voteClockStartsAfterClue && !isClueStillOpen(for: review) {
                    pendingRulings[id]?.voteClockStartsAfterClue = false
                    armRulingTimer(id: id, ms: settings.extendedRulingReview ? 70_000 : 45_000)
                } else if let remaining = review.remaining {
                    pendingRulings[id]?.remaining = nil
                    armRulingTimer(id: id, ms: remaining)
                }
            }
        }
        if phase != .finalCategoryWager || isPaused {
            if phase == .finalCategoryWager, let deadline = finalWagerEndsAt {
                pausedWagerMs = max(0, deadline - Self.nowEpochMs())
            }
            finalWagerTask?.cancel()
            finalWagerEndsAt = nil
        }
        refreshFinalWagerReviewHold()
        refreshGroupStart()
        refreshGroupActivity()
        persistSessionSnapshotIfNeeded()
        onBroadcastState?(makePublicSnapshot(), sfx, audioURL)
        scheduleRulingReversalSpeech()
    }

    private func cancelTimersAndSpeech() {
        rulingSpeechTask?.cancel()
        rulingSpeechTask = nil
        timerTask?.cancel()
        timerTask = nil
        speechFlowTask?.cancel()
        speechFlowTask = nil
        preShowWarmUpTask?.cancel()
        preShowWarmUpTask = nil
        isWarmingUpShow = false
        warmUpStatus = ""
        warmUpProgress = 0.0
        voiceCommandTask?.cancel()
        voiceCommandTask = nil
        noWinnerPrefetchTask?.cancel()
        noWinnerPrefetchTask = nil
        livePreviewSTTTask?.cancel()
        livePreviewSTTTask = nil
        aiActionTask?.cancel()
        aiActionTask = nil
        aiFinalTask?.cancel()
        aiFinalTask = nil
        isProcessingVoiceCommand = false
        hostAudio.stop()
    }

    // MARK: - AI Contestant Engine

    private func cancelAIThoughtTasks() {
        for task in aiThoughtTasksByPlayerId.values {
            task.cancel()
        }
        aiThoughtTasksByPlayerId.removeAll()
        aiResolvedThoughtsByPlayerId.removeAll()
    }

    public func aiVoiceConfig(for ai: Player) -> TTSConfig {
        TTSConfig.resolveAIContestantVoice(
            for: ai,
            among: players,
            hostConfig: currentTTSConfig()
        )
    }

    private func speakAsAIPlayer(_ ai: Player, text: String) async {
        guard settings.hostVoiceEnabled else { return }
        let cfg = aiVoiceConfig(for: ai)
        let spoken = spokenTextForTTS(text)
        _ = await hostAudio.speak(spoken, enabled: true, config: cfg) { [weak self] clipId in
            guard let self else { return }
            self.latestClipIdForWeb = clipId
            self.broadcast(audioURL: "/audio/\(clipId).mp3")
        }
        if !Task.isCancelled {
            broadcast()
        }
    }

    private func aiScaledMs(_ baseMs: Int) -> Int {
        max(15, Int(Double(baseMs) * max(0.01, aiTimingScale)))
    }

    /// Launches concurrent, genuine LLM inference for every AI contestant the moment a clue is revealed,
    /// passing ONLY the category and clue prompt (never `clue.answer`).
    private func startAIPreThinkingForActiveClue() {
        guard let ctx = activeClue else { return }
        let targetAIs: [Player]
        if ctx.isDailyDouble, let ddPid = ctx.dailyDoublePlayerId {
            targetAIs = players.filter { $0.id == ddPid && $0.isAI }
        } else {
            targetAIs = players.filter { $0.isAI && !ctx.attemptedPlayerIds.contains($0.id) }
        }
        guard !targetAIs.isEmpty else { return }

        let service = aiContestantService
        let categoryTitle = ctx.categoryTitle
        let cluePrompt = ctx.clue.prompt
        let clueValue = ctx.effectiveWager
        let currentRound = round
        let mustAnswer = ctx.isDailyDouble

        for ai in targetAIs {
            if aiThoughtTasksByPlayerId[ai.id] != nil || aiResolvedThoughtsByPlayerId[ai.id] != nil {
                continue
            }
            guard let llmCfg = resolveAILLMConfig(for: ai) else { continue }
            let aiName = ai.name
            let aiId = ai.id
            let task = Task<AIClueThought?, Never> {
                let thought = await service.thinkAboutClue(
                    playerName: aiName,
                    category: categoryTitle,
                    cluePrompt: cluePrompt,
                    clueValue: clueValue,
                    round: currentRound,
                    mustAnswer: mustAnswer,
                    llmConfig: llmCfg
                )
                await MainActor.run { [weak self] in
                    if let thought {
                        self?.aiResolvedThoughtsByPlayerId[aiId] = thought
                    }
                }
                return thought
            }
            aiThoughtTasksByPlayerId[ai.id] = task
        }
    }

    /// Computes a fair, human-beatable buzzer reaction time (in ms after buzzers open) based on the AI's
    /// configured Buzzer Speed tier and its model's self-reported confidence.
    public static func computeFairAIBuzzerDelayMs(
        speed: AIPlayerDifficulty,
        confidence: Double,
        isRebound: Bool,
        maxWindowMs: Int
    ) -> Int {
        let range = speed.reactionRangeMs
        let span = Double(range.upperBound - range.lowerBound)
        let clampedConf = min(1.0, max(0.0, confidence))
        let confOffset = (1.0 - clampedConf) * span
        let jitter = Double.random(in: -0.18...0.18) * span
        let raw = Double(range.lowerBound) + confOffset + jitter
        let clamped = Int(min(Double(range.upperBound), max(Double(range.lowerBound), raw)))
        return min(maxWindowMs, clamped + (isRebound ? 280 : 0))
    }

    private func scheduleAIBoardSelectionIfNeeded() {
        guard phase == .board, !isPaused,
              let selector = player(id: selectingPlayerId),
              selector.isAI else { return }

        var openSlots: [AIOpenBoardSlot] = []
        for (cIdx, cat) in currentCategories.enumerated() {
            for (qIdx, clue) in cat.clues.enumerated() where !clue.isUsed {
                openSlots.append(AIOpenBoardSlot(
                    categoryIndex: cIdx,
                    clueIndex: qIdx,
                    categoryTitle: cat.title,
                    value: clue.value
                ))
            }
        }
        guard !openSlots.isEmpty else { return }

        let llmCfg = resolveAILLMConfig(for: selector)
        let service = aiContestantService
        let currentRound = round
        let lastCat = lastCategoryIndex
        let topOpp = players.filter { $0.id != selector.id }.map(\.score).max() ?? 0

        aiActionTask?.cancel()
        aiActionTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let chosenPick: (catIndex: Int, clueIndex: Int)?
            if let llmCfg {
                let modelPick = await service.chooseBoardClue(
                    playerName: selector.name,
                    openSlots: openSlots,
                    lastCategoryIndex: lastCat,
                    round: currentRound,
                    playerScore: selector.score,
                    topOpponentScore: topOpp,
                    llmConfig: llmCfg
                )
                chosenPick = modelPick.map { ($0.categoryIndex, $0.clueIndex) }
                    ?? self.chooseAIBoardClueFallback(for: selector)
            } else {
                try? await Task.sleep(for: .milliseconds(self.aiScaledMs(650)))
                chosenPick = self.chooseAIBoardClueFallback(for: selector)
            }

            guard !Task.isCancelled, !self.isPaused, self.phase == .board,
                  self.selectingPlayerId == selector.id,
                  let pick = chosenPick else { return }

            guard self.currentCategories.indices.contains(pick.catIndex),
                  self.currentCategories[pick.catIndex].clues.indices.contains(pick.clueIndex),
                  !self.currentCategories[pick.catIndex].clues[pick.clueIndex].isUsed else { return }

            let catTitle = self.currentCategories[pick.catIndex].title
            let clueValue = self.currentCategories[pick.catIndex].clues[pick.clueIndex].value
            self.highlightedCategoryIndex = pick.catIndex
            self.highlightedClueIndex = pick.clueIndex
            self.hostBannerText = "\(selector.name): \"\(catTitle) for $\(clueValue).\""
            self.log("AI \(selector.name) picked \(catTitle) for $\(clueValue).")
            self.playSFX(.voiceSelect)
            self.broadcast()

            if self.settings.hostVoiceEnabled {
                await self.speakAsAIPlayer(selector, text: "\(catTitle) for \(clueValue).")
                try? await Task.sleep(for: .milliseconds(self.aiScaledMs(180)))
            } else {
                try? await Task.sleep(for: .milliseconds(self.aiScaledMs(700)))
            }
            guard !Task.isCancelled, !self.isPaused, self.phase == .board,
                  self.selectingPlayerId == selector.id else { return }
            self.selectClue(categoryIndex: pick.catIndex, clueIndex: pick.clueIndex, byPlayerId: selector.id)
        }
    }

    private func chooseAIBoardClueFallback(for ai: Player) -> (catIndex: Int, clueIndex: Int)? {
        let diff = ai.aiDifficulty ?? .club
        var openByCategory: [(catIndex: Int, clueIndices: [Int])] = []
        for (cIdx, cat) in currentCategories.enumerated() {
            let open = cat.clues.enumerated().compactMap { $0.element.isUsed ? nil : $0.offset }
            if !open.isEmpty {
                openByCategory.append((cIdx, open))
            }
        }
        guard !openByCategory.isEmpty else { return nil }

        if diff == .champion && Double.random(in: 0..<1) < 0.35 {
            let highRowCandidates = openByCategory.compactMap { entry -> (Int, Int)? in
                if let high = entry.clueIndices.filter({ $0 >= 2 }).randomElement() {
                    return (entry.catIndex, high)
                }
                return nil
            }
            if let bounce = highRowCandidates.randomElement() {
                return bounce
            }
        }

        if let lastCat = lastCategoryIndex,
           let match = openByCategory.first(where: { $0.catIndex == lastCat }),
           let firstOpen = match.clueIndices.first,
           Double.random(in: 0..<1) < 0.78 {
            return (match.catIndex, firstOpen)
        }

        guard let chosen = openByCategory.randomElement(),
              let firstOpen = chosen.clueIndices.first else { return nil }
        return (chosen.catIndex, firstOpen)
    }

    private func scheduleAIDailyDoubleWagerIfNeeded() {
        guard phase == .dailyDoubleWager, !isPaused,
              let ctx = activeClue, ctx.isDailyDouble,
              let ddPid = ctx.dailyDoublePlayerId,
              let ai = player(id: ddPid), ai.isAI else { return }

        let maxWager = currentMaxDailyDoubleWager ?? round.maxDailyDoubleMinimum
        let llmCfg = resolveAILLMConfig(for: ai)
        let service = aiContestantService
        let categoryTitle = ctx.categoryTitle
        let currentRound = round
        let topOpp = players.filter { $0.id != ai.id }.map(\.score).max() ?? 0

        aiActionTask?.cancel()
        aiActionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let wager: Int
            if let llmCfg {
                let modelWager = await service.chooseDailyDoubleWager(
                    playerName: ai.name,
                    category: categoryTitle,
                    playerScore: ai.score,
                    topOpponentScore: topOpp,
                    maxWager: maxWager,
                    round: currentRound,
                    llmConfig: llmCfg
                )
                wager = modelWager ?? self.computeAIDailyDoubleWager(for: ai, maxWager: maxWager)
            } else {
                try? await Task.sleep(for: .milliseconds(self.aiScaledMs(650)))
                wager = self.computeAIDailyDoubleWager(for: ai, maxWager: maxWager)
            }

            guard !Task.isCancelled, !self.isPaused,
                  self.phase == .dailyDoubleWager,
                  self.activeClue?.dailyDoublePlayerId == ddPid else { return }
            if self.settings.hostVoiceEnabled {
                let isTrueDD = ai.score > 0 && wager == ai.score
                let wagerSpeech = isTrueDD
                    ? "Let's make it a true Daily Double."
                    : "I'll wager \(wager) dollars."
                self.hostBannerText = "\(ai.name): \"\(wagerSpeech)\""
                self.broadcast()
                await self.speakAsAIPlayer(ai, text: wagerSpeech)
                guard !Task.isCancelled, !self.isPaused,
                      self.phase == .dailyDoubleWager,
                      self.activeClue?.dailyDoublePlayerId == ddPid else { return }
            }
            self.submitDailyDoubleWager(playerId: ddPid, wager: wager)
        }
    }

    public func computeAIDailyDoubleWager(for ai: Player, maxWager: Int) -> Int {
        let diff = ai.aiDifficulty ?? .club
        let floorMin = round.maxDailyDoubleMinimum
        let topOpponent = players.filter { $0.id != ai.id }.map(\.score).max() ?? 0

        let raw: Int
        switch diff {
        case .casual:
            let frac = Double.random(in: 0.25...0.45)
            raw = max(200, Int((Double(maxWager) * frac / 100.0).rounded()) * 100)
        case .club:
            if ai.score > 0 && ai.score <= floorMin {
                raw = ai.score
            } else {
                let frac = Double.random(in: 0.45...0.70)
                raw = max(400, Int((Double(maxWager) * frac / 100.0).rounded()) * 100)
            }
        case .champion:
            if ai.score > 0 && (ai.score <= floorMin * 2 || topOpponent - ai.score >= floorMin * 2) {
                raw = ai.score
            } else {
                let frac = Double.random(in: 0.50...0.75)
                raw = max(600, Int((Double(maxWager) * frac / 200.0).rounded()) * 200)
            }
        }
        return min(max(raw, 5), maxWager)
    }

    private func scheduleAIBuzzIfNeeded() {
        guard phase == .buzzersOpen, !isPaused, let ctx = activeClue else { return }
        let eligibleAIs = players.filter { $0.isAI && !ctx.attemptedPlayerIds.contains($0.id) }
        guard !eligibleAIs.isEmpty else { return }

        // Ensure pre-thinking tasks exist (e.g., if host clicked Force Open Buzzers immediately)
        startAIPreThinkingForActiveClue()

        let isRebound = !ctx.attemptedPlayerIds.isEmpty
        let openedAt = ctx.buzzersOpenedAtEpochMs ?? Self.nowEpochMs()
        let maxWindowMs = max(700, settings.buzzWindowSeconds * 1000 - 300)

        aiActionTask?.cancel()
        aiActionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                for ai in eligibleAIs {
                    let aiId = ai.id
                    let speed = ai.aiDifficulty ?? .club
                    let llmCfg = self.resolveAILLMConfig(for: ai)
                    let preThought = self.aiResolvedThoughtsByPlayerId[aiId]
                    let thoughtTask = self.aiThoughtTasksByPlayerId[aiId]

                    group.addTask { @MainActor [weak self] in
                        guard let self else { return }
                        let thought: AIClueThought?
                        if let cached = preThought {
                            thought = cached
                        } else if let t = thoughtTask {
                            thought = await t.value
                        } else if llmCfg != nil {
                            thought = nil
                        } else {
                            // Zero-LLM offline fallback (only when NO LLM provider is configured anywhere)
                            thought = self.offlineFallbackThought(
                                for: ai,
                                clue: ctx.clue,
                                categoryTitle: ctx.categoryTitle,
                                categoryIndex: ctx.categoryIndex,
                                clueIndex: ctx.clueIndex
                            )
                        }

                        guard !Task.isCancelled, !self.isPaused, self.phase == .buzzersOpen,
                              let finalThought = thought, finalThought.willBuzz else { return }

                        self.aiResolvedThoughtsByPlayerId[aiId] = finalThought
                        let targetReactionMs = Self.computeFairAIBuzzerDelayMs(
                            speed: speed,
                            confidence: finalThought.confidence,
                            isRebound: isRebound,
                            maxWindowMs: maxWindowMs
                        )
                        let elapsedMs = Int(max(0, Self.nowEpochMs() - openedAt))
                        let remainingMs = max(0, targetReactionMs - elapsedMs)
                        if remainingMs > 0 {
                            try? await Task.sleep(for: .milliseconds(self.aiScaledMs(remainingMs)))
                        }
                        guard !Task.isCancelled, !self.isPaused, self.phase == .buzzersOpen else { return }
                        self.handleBuzz(playerId: aiId)
                    }
                }
            }
            // In an All-AI exhibition match, if every remaining AI contestant finished evaluating the clue
            // and ALL of them decided to pass (triple stumper!), avoid 6 seconds of dead silence.
            guard !Task.isCancelled, !self.isPaused,
                  self.phase == .buzzersOpen,
                  self.isAllAIGame else { return }
            try? await Task.sleep(for: .milliseconds(self.aiScaledMs(1400)))
            guard !Task.isCancelled, !self.isPaused, self.phase == .buzzersOpen else { return }
            self.finishClueNoWinner()
        }
    }

    private func scheduleAIAnswerIfNeeded(playerId: String) {
        guard phase == .playerAnswering, !isPaused,
              let ctx = activeClue, ctx.activeBuzzerPlayerId == playerId,
              let ai = player(id: playerId), ai.isAI else { return }

        let llmCfg = resolveAILLMConfig(for: ai)
        let preThought = aiResolvedThoughtsByPlayerId[playerId]
        let thoughtTask = aiThoughtTasksByPlayerId[playerId]
        let service = aiContestantService
        let categoryTitle = ctx.categoryTitle
        let cluePrompt = ctx.clue.prompt
        let clueValue = ctx.effectiveWager
        let currentRound = round

        aiActionTask?.cancel()
        aiActionTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let thought: AIClueThought
            if let cached = preThought {
                thought = cached
            } else if let t = thoughtTask, let resolved = await t.value {
                thought = resolved
            } else if let llmCfg,
                      let live = await service.thinkAboutClue(
                        playerName: ai.name,
                        category: categoryTitle,
                        cluePrompt: cluePrompt,
                        clueValue: clueValue,
                        round: currentRound,
                        mustAnswer: true,
                        llmConfig: llmCfg
                      ) {
                thought = live
            } else {
                thought = self.offlineFallbackThought(
                    for: ai,
                    clue: ctx.clue,
                    categoryTitle: ctx.categoryTitle,
                    categoryIndex: ctx.categoryIndex,
                    clueIndex: ctx.clueIndex,
                    mustAnswer: true
                )
            }

            guard !Task.isCancelled, !self.isPaused,
                  self.phase == .playerAnswering,
                  self.activeClue?.activeBuzzerPlayerId == playerId else { return }

            let leadInMs = self.settings.hostVoiceEnabled ? 300 : 500
            try? await Task.sleep(for: .milliseconds(self.aiScaledMs(leadInMs)))
            guard !Task.isCancelled, !self.isPaused,
                  self.phase == .playerAnswering,
                  self.activeClue?.activeBuzzerPlayerId == playerId else { return }

            if var liveCtx = self.activeClue {
                liveCtx.liveTranscript = thought.response
                self.activeClue = liveCtx
                self.hostBannerText = "\(ai.name): \"\(thought.response)\""
                self.broadcast()
            }

            if self.settings.hostVoiceEnabled {
                await self.speakAsAIPlayer(ai, text: thought.response)
                try? await Task.sleep(for: .milliseconds(self.aiScaledMs(180)))
            } else {
                try? await Task.sleep(for: .milliseconds(self.aiScaledMs(350)))
            }
            guard !Task.isCancelled, !self.isPaused,
                  self.phase == .playerAnswering,
                  self.activeClue?.activeBuzzerPlayerId == playerId else { return }
            self.evaluatePlayerResponse(playerId: playerId, audioData: nil, mimeType: nil, textAnswer: thought.response)
        }
    }

    /// Used ONLY when NO local or cloud LLM is configured anywhere in Settings (100% offline fallback).
    private func offlineFallbackThought(
        for ai: Player,
        clue: Clue,
        categoryTitle: String,
        categoryIndex: Int,
        clueIndex: Int,
        mustAnswer: Bool = false
    ) -> AIClueThought {
        let diff = ai.aiDifficulty ?? .club
        let rowOffsets = [0.12, 0.06, 0.0, -0.09, -0.17]
        let rowAdj = clueIndex < rowOffsets.count ? rowOffsets[clueIndex] : -0.10
        let knowProb = min(0.95, max(0.15, diff.baseKnowledgeRate + rowAdj))
        let knows = aiForcedKnowledgeOutcome ?? (Double.random(in: 0..<1) < knowProb)

        if knows {
            let formatted = Self.formatAIResponse(answer: clue.answer, prompt: clue.prompt, categoryTitle: categoryTitle)
            return AIClueThought(willBuzz: true, confidence: Double.random(in: 0.72...0.96), response: formatted)
        } else {
            let willBluff = mustAnswer || (aiForcedKnowledgeOutcome == nil && Double.random(in: 0..<1) < diff.bluffBuzzRate)
            let decoy = pickPlausibleWrongAnswer(excluding: clue.answer, categoryIndex: categoryIndex)
            let formatted = Self.formatAIResponse(answer: decoy, prompt: clue.prompt, categoryTitle: categoryTitle)
            return AIClueThought(willBuzz: willBluff, confidence: Double.random(in: 0.35...0.60), response: formatted)
        }
    }

    public static func formatAIResponse(answer: String, prompt: String, categoryTitle: String) -> String {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("what ") || lower.hasPrefix("who ") || lower.hasPrefix("where ") || lower.hasPrefix("when ") {
            return trimmed.hasSuffix("?") ? trimmed : "\(trimmed)?"
        }
        let combined = (categoryTitle + " " + prompt).lowercased()
        let personHints = [
            "who ", "author", "president", "actor", "actress", "singer", "composer",
            "scientist", "inventor", "painter", "leader", "king", "queen", "emperor",
            "born in ", "this man ", "this woman ", "he wrote", "she wrote", "this poet"
        ]
        let stem = personHints.contains(where: { combined.contains($0) }) ? "Who is" : "What is"
        return "\(stem) \(trimmed)?"
    }

    private func pickPlausibleWrongAnswer(excluding expectedAnswer: String, categoryIndex: Int) -> String {
        let targetNorm = expectedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if currentCategories.indices.contains(categoryIndex) {
            let sameCategoryDecoys = currentCategories[categoryIndex].clues
                .map(\.answer)
                .filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != targetNorm && !$0.isEmpty }
            if let decoy = sameCategoryDecoys.randomElement() {
                return decoy
            }
        }
        let boardDecoys = currentCategories.flatMap(\.clues)
            .map(\.answer)
            .filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != targetNorm && !$0.isEmpty }
        return boardDecoys.randomElement() ?? "I'm not sure"
    }

    private func scheduleAIFinalWagersIfNeeded() {
        guard phase == .finalCategoryWager, !isPaused, !finalWagersWaitingForReviews, let fc = finalContext else { return }
        let pendingAIs = fc.eligiblePlayerIds.compactMap { pid -> Player? in
            guard fc.submissions[pid]?.wager == nil,
                  let p = player(id: pid), p.isAI else { return nil }
            return p
        }
        guard !pendingAIs.isEmpty else { return }

        let service = aiContestantService
        let category = fc.category

        aiFinalTask?.cancel()
        aiFinalTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                for (idx, ai) in pendingAIs.enumerated() {
                    let llmCfg = self.resolveAILLMConfig(for: ai)
                    let maxW = self.maxFinalWager(for: ai.id)
                    let oppScores = self.players.filter { $0.id != ai.id }.map(\.score)
                    let stagger = 900 + idx * 550
                    group.addTask { @MainActor [weak self] in
                        guard let self else { return }
                        let wager: Int
                        if let llmCfg {
                            let modelWager = await service.chooseFinalWager(
                                playerName: ai.name,
                                category: category,
                                playerScore: ai.score,
                                opponentScores: oppScores,
                                maxWager: maxW,
                                llmConfig: llmCfg
                            )
                            try? await Task.sleep(for: .milliseconds(self.aiScaledMs(stagger)))
                            wager = modelWager ?? self.computeAIFinalWager(for: ai)
                        } else {
                            try? await Task.sleep(for: .milliseconds(self.aiScaledMs(stagger + 350)))
                            wager = self.computeAIFinalWager(for: ai)
                        }
                        guard !Task.isCancelled, !self.isPaused, self.phase == .finalCategoryWager else { return }
                        self.submitFinalWager(playerId: ai.id, wager: wager)
                    }
                }
            }
        }
    }

    public func computeAIFinalWager(for ai: Player) -> Int {
        let maxW = maxFinalWager(for: ai.id)
        guard maxW > 0 else { return 0 }
        let diff = ai.aiDifficulty ?? .club
        let others = players.filter { $0.id != ai.id }.map(\.score)
        let topOther = others.max() ?? 0

        let raw: Int
        if ai.score > 0 && ai.score > topOther && topOther > 0 {
            if ai.score > topOther * 2 {
                let safeMax = max(0, ai.score - topOther * 2 - 1)
                raw = min(safeMax, (safeMax / 100) * 100)
            } else if diff == .champion || diff == .club {
                let cover = max(0, topOther * 2 + 1 - ai.score)
                raw = min(maxW, cover)
            } else {
                raw = Int(Double(maxW) * 0.45)
            }
        } else if ai.score > 0 && topOther >= ai.score {
            let frac: Double = (diff == .champion) ? 0.90 : (diff == .club ? 0.70 : 0.50)
            raw = Int((Double(maxW) * frac / 100.0).rounded()) * 100
        } else {
            raw = Int((Double(maxW) * 0.5 / 100.0).rounded()) * 100
        }
        return min(max(raw, 0), maxW)
    }

    private func scheduleAIFinalResponsesIfNeeded() {
        guard phase == .finalClueAnswering, !isPaused, let fc = finalContext else { return }
        let pendingAIs = fc.eligiblePlayerIds.compactMap { pid -> Player? in
            guard fc.submissions[pid]?.responseText == nil,
                  let p = player(id: pid), p.isAI else { return nil }
            return p
        }
        guard !pendingAIs.isEmpty else { return }

        let service = aiContestantService
        let category = fc.category
        let prompt = fc.prompt

        aiFinalTask?.cancel()
        aiFinalTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                for (idx, ai) in pendingAIs.enumerated() {
                    let llmCfg = self.resolveAILLMConfig(for: ai)
                    let minDelayMs = 2400 + idx * 1100
                    group.addTask { @MainActor [weak self] in
                        guard let self else { return }
                        let answerText: String
                        if let llmCfg {
                            let startedAt = Self.nowEpochMs()
                            let modelAns = await service.answerFinalClue(
                                playerName: ai.name,
                                category: category,
                                cluePrompt: prompt,
                                llmConfig: llmCfg
                            )
                            let elapsed = Int(max(0, Self.nowEpochMs() - startedAt))
                            let remaining = max(0, self.aiScaledMs(minDelayMs) - elapsed)
                            if remaining > 0 {
                                try? await Task.sleep(for: .milliseconds(remaining))
                            }
                            answerText = modelAns ?? "What is ... I'm not sure?"
                        } else {
                            try? await Task.sleep(for: .milliseconds(self.aiScaledMs(minDelayMs)))
                            guard let liveFC = self.finalContext else { return }
                            let diff = ai.aiDifficulty ?? .club
                            let knowProb = min(0.88, max(0.30, diff.baseKnowledgeRate - 0.08))
                            let knows = self.aiForcedKnowledgeOutcome ?? (Double.random(in: 0..<1) < knowProb)
                            if knows {
                                answerText = Self.formatAIResponse(
                                    answer: liveFC.answer,
                                    prompt: liveFC.prompt,
                                    categoryTitle: liveFC.category
                                )
                            } else {
                                let decoy = self.pickPlausibleWrongAnswer(excluding: liveFC.answer, categoryIndex: -1)
                                answerText = Self.formatAIResponse(
                                    answer: decoy,
                                    prompt: liveFC.prompt,
                                    categoryTitle: liveFC.category
                                )
                            }
                        }
                        guard !Task.isCancelled, !self.isPaused, self.phase == .finalClueAnswering else { return }
                        self.submitFinalResponse(playerId: ai.id, audioData: nil, mimeType: nil, textAnswer: answerText)
                    }
                }
            }
        }
    }

    private func resetUsage(_ categories: [TriviaCategory]) -> [TriviaCategory] {
        categories.map { cat in
            TriviaCategory(
                id: cat.id,
                title: cat.title,
                subtitle: cat.subtitle,
                clues: cat.clues.map { c in
                    var copy = c
                    copy.isUsed = false
                    return copy
                }
            )
        }
    }

    public func log(_ message: String) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        eventLog.insert("[\(df.string(from: Date()))] \(message)", at: 0)
        if eventLog.count > 80 { eventLog.removeLast() }
    }

    public static func nowEpochMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    public static func generateHostToken() -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<12).map { _ in chars.randomElement()! })
    }
}

public enum EngineError: LocalizedError {
    case invalidInput(String)
    case roomFull(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg): return msg
        case .roomFull(let max): return "Room is full (maximum \(max) players)."
        }
    }
}
