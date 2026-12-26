import Foundation

// MARK: - Game Phase State Machine

public enum GamePhase: String, Codable, Sendable, Equatable {
    case lobby
    case roundIntro
    case board
    case dailyDoubleIntro
    case dailyDoubleWager
    case clueReading
    case buzzersOpen
    case playerAnswering
    case judging
    case reboundPause
    case clueResult
    case finalCategoryWager
    case finalClueAnswering
    case finalReveal
    case gameOver
}

/// Classic Jeopardy!-style broadcast transitions played when a clue tile is selected from the board.
public enum ClueTransitionStyle: String, CaseIterable, Codable, Sendable, Equatable, Identifiable {
    /// Selected dollar tile zooms smoothly outward from its exact grid slot to fill the TV stage.
    case tileZoom = "tile_zoom"
    /// Selected tile flips horizontally in 3D while expanding to the full clue monitor.
    case flip3DHorizontal = "flip_3d_horizontal"
    /// Vertical 3D stage card tumble into the full clue monitor.
    case flip3DVertical = "flip_3d_vertical"
    /// Expanding circular spotlight iris growing outward from the selected tile's position.
    case irisSpotlight = "iris_spotlight"
    /// Center studio barn-door curtain split opening horizontally to reveal the clue.
    case curtainSplit = "curtain_split"
    /// Angled 45-degree broadcast sweep across the board with a gold leading edge.
    case diagonalSweep = "diagonal_sweep"
    /// Classic retro broadcast slatted horizontal venetian blinds opening in unison.
    case venetianBlinds = "venetian_blinds"
    /// Classic TV game-show 360-degree spin-zoom from the selected tile's slot.
    case swirlZoom = "swirl_zoom"
    /// Signature high-energy Daily Double spin-zoom & gold starburst reveal.
    case dailyDoubleBlast = "daily_double_blast"

    public var id: String { rawValue }

    /// Regular non-Daily-Double transitions rotated across clue picks.
    public static let regularClueStyles: [ClueTransitionStyle] = [
        .tileZoom,
        .flip3DHorizontal,
        .irisSpotlight,
        .curtainSplit,
        .diagonalSweep,
        .venetianBlinds,
        .flip3DVertical,
        .swirlZoom
    ]

    /// Selects a lively next transition style for a clue pick while avoiding back-to-back repeats
    /// (with classic Jeopardy zoom/flip/iris weighted slightly higher for authentic broadcast feel).
    public static func pickNext(isDailyDouble: Bool, excluding previous: ClueTransitionStyle?) -> ClueTransitionStyle {
        if isDailyDouble {
            return .dailyDoubleBlast
        }
        let weightedPool: [ClueTransitionStyle] = [
            .tileZoom, .tileZoom,
            .flip3DHorizontal, .flip3DHorizontal,
            .irisSpotlight, .irisSpotlight,
            .curtainSplit,
            .diagonalSweep,
            .venetianBlinds,
            .flip3DVertical,
            .swirlZoom
        ]
        let candidates = weightedPool.filter { $0 != previous }
        return candidates.randomElement() ?? .tileZoom
    }
}

public struct ActiveClueContext: Codable, Sendable, Equatable {
    public var categoryIndex: Int
    public var clueIndex: Int
    public var categoryTitle: String
    public var clue: Clue
    public var effectiveWager: Int
    public var isDailyDouble: Bool
    public var dailyDoublePlayerId: String?
    public var transitionStyle: ClueTransitionStyle?
    public var attemptedPlayerIds: [String]
    public var promptedSpecificityPlayerIds: [String]
    public var cutoffRetryCountByPlayerId: [String: Int] = [:]
    public var priorPartialTranscriptByPlayerId: [String: String] = [:]
    public var activeBuzzerPlayerId: String?
    public var buzzedAtMs: Int?
    public var buzzersOpenedAtEpochMs: Int64?
    public var answerDeadlineEpochMs: Int64?
    public var micReady: Bool = true
    public var liveTranscript: String?
    public var lastJudgeResult: JudgeResult?
    public var lastAwardedDelta: Int?
    public var lastAnsweredPlayerId: String?
    public var awardedDeltaByPlayerId: [String: Int]?
    public var resolvedMediaKind: ClueMediaKind?
    public var resolvedMediaFilename: String?
    public var isPlayingClueAudio: Bool = false

    public var resolvedTransitionStyle: ClueTransitionStyle {
        transitionStyle ?? (isDailyDouble ? .dailyDoubleBlast : .tileZoom)
    }

    public init(
        categoryIndex: Int,
        clueIndex: Int,
        categoryTitle: String,
        clue: Clue,
        effectiveWager: Int,
        isDailyDouble: Bool = false,
        dailyDoublePlayerId: String? = nil,
        transitionStyle: ClueTransitionStyle? = nil
    ) {
        self.categoryIndex = categoryIndex
        self.clueIndex = clueIndex
        self.categoryTitle = categoryTitle
        self.clue = clue
        self.effectiveWager = effectiveWager
        self.isDailyDouble = isDailyDouble
        self.dailyDoublePlayerId = dailyDoublePlayerId
        self.transitionStyle = transitionStyle ?? (isDailyDouble ? .dailyDoubleBlast : .tileZoom)
        self.attemptedPlayerIds = []
        self.promptedSpecificityPlayerIds = []
    }

    public func awardedDelta(for playerId: String) -> Int? {
        if let d = awardedDeltaByPlayerId?[playerId] { return d }
        if lastAnsweredPlayerId == playerId { return lastAwardedDelta }
        return nil
    }

    public mutating func setAwardedDelta(_ delta: Int?, for playerId: String) {
        var map = awardedDeltaByPlayerId ?? [:]
        if let d = delta {
            map[playerId] = d
        } else {
            map.removeValue(forKey: playerId)
        }
        awardedDeltaByPlayerId = map.isEmpty ? nil : map
    }
}

public struct FinalPerilContext: Codable, Sendable, Equatable {
    public var category: String
    public var prompt: String
    public var answer: String
    public var eligiblePlayerIds: [String]
    public var submissions: [String: FinalSubmission]
    public var answerDeadlineEpochMs: Int64?
    public var currentRevealIndex: Int
    public var isAnswerRevealed: Bool

    public init(
        category: String,
        prompt: String,
        answer: String,
        eligiblePlayerIds: [String]
    ) {
        self.category = category
        self.prompt = prompt
        self.answer = answer
        self.eligiblePlayerIds = eligiblePlayerIds
        var map: [String: FinalSubmission] = [:]
        for pid in eligiblePlayerIds {
            map[pid] = FinalSubmission(playerId: pid)
        }
        self.submissions = map
        self.currentRevealIndex = -1
        self.isAnswerRevealed = false
    }
}

public struct TournamentState: Codable, Sendable, Equatable {
    public var totalGames: Int
    public var currentGameNumber: Int
    public var seriesTitle: String?
    public var queuedBoardIds: [String]
    public var gameScoresByPlayerId: [String: [Int]]
    public var completedBoardIds: [String]
    public var completedBoardTitles: [String]
    public var hasRecordedCurrentGame: Bool
    public var isComplete: Bool

    public init(
        totalGames: Int,
        currentGameNumber: Int = 1,
        seriesTitle: String? = nil,
        queuedBoardIds: [String] = [],
        gameScoresByPlayerId: [String: [Int]] = [:],
        completedBoardIds: [String] = [],
        completedBoardTitles: [String] = [],
        hasRecordedCurrentGame: Bool = false,
        isComplete: Bool = false
    ) {
        self.totalGames = max(2, totalGames)
        self.currentGameNumber = max(1, currentGameNumber)
        self.seriesTitle = seriesTitle
        self.queuedBoardIds = queuedBoardIds
        self.gameScoresByPlayerId = gameScoresByPlayerId
        self.completedBoardIds = completedBoardIds
        self.completedBoardTitles = completedBoardTitles
        self.hasRecordedCurrentGame = hasRecordedCurrentGame
        self.isComplete = isComplete
    }

    /// Returns the pre-queued board ID for the upcoming game (if a series or playlist was queued).
    public var nextQueuedBoardId: String? {
        let nextIndex = currentGameNumber // 0-based index for (currentGameNumber + 1)
        if queuedBoardIds.indices.contains(nextIndex) {
            return queuedBoardIds[nextIndex]
        }
        return queuedBoardIds.first(where: { !completedBoardIds.contains($0) })
    }

    public func priorTotal(for playerId: String) -> Int {
        (gameScoresByPlayerId[playerId] ?? []).reduce(0, +)
    }

    public func cumulativeTotal(for playerId: String, liveScore: Int) -> Int {
        let recorded = priorTotal(for: playerId)
        return hasRecordedCurrentGame ? recorded : (recorded + liveScore)
    }
}

// MARK: - Wire Snapshot Sent to TV Web View & Phone Controllers

public struct PublicBoardCategory: Codable, Sendable, Equatable {
    public let index: Int
    public let title: String
    public let clues: [PublicBoardClue]
}

public struct PublicBoardClue: Codable, Sendable, Equatable {
    public let index: Int
    public let value: Int
    public let isUsed: Bool
}

public struct PublicActiveClue: Codable, Sendable, Equatable {
    public let categoryIndex: Int
    public let clueIndex: Int
    public let categoryTitle: String
    public let value: Int
    public let effectiveWager: Int
    public let prompt: String
    public let isDailyDouble: Bool
    public let dailyDoublePlayerId: String?
    public let transitionStyle: ClueTransitionStyle
    public let activeBuzzerPlayerId: String?
    public let buzzedAtMs: Int?
    public let attemptedPlayerIds: [String]
    public let answerDeadlineEpochMs: Int64?
    public let micReady: Bool
    public let liveTranscript: String?
    public let verdict: JudgeVerdict?
    public let hostResponse: String?
    public let revealedAnswer: String?
    public let lastAwardedDelta: Int?
    public let lastAnsweredPlayerId: String?
    public let mediaKind: ClueMediaKind?
    public let mediaURL: String?
    public let isPlayingClueAudio: Bool
}

public struct PublicFinalState: Codable, Sendable, Equatable {
    public let category: String
    public let prompt: String?
    public let revealedAnswer: String?
    public let eligiblePlayerIds: [String]
    public let wagerLockedPlayerIds: [String]
    public let answerLockedPlayerIds: [String]
    public let answerDeadlineEpochMs: Int64?
    public let currentRevealPlayerId: String?
    public let revealedSubmissions: [FinalSubmission]
}

public struct PublicAIModelOption: Codable, Sendable, Equatable {
    public let provider: String
    public let model: String
    public let label: String
}

public struct PublicGameSnapshot: Codable, Sendable, Equatable {
    public let phase: GamePhase
    public let round: RoundKind
    public let boardTitle: String
    public let joinURL: String
    public let httpsJoinURL: String?
    public let maxPlayers: Int
    public let players: [Player]
    public let selectingPlayerId: String?
    public let roundIntroCategoryIndex: Int
    public let introSpotlightPlayerId: String?
    public let categories: [PublicBoardCategory]
    public let activeClue: PublicActiveClue?
    public let finalState: PublicFinalState?
    public let hostBannerText: String?
    public let highlightedCategoryIndex: Int?
    public let highlightedClueIndex: Int?
    public let latestAudioClipURL: String?
    public let latestAudioClipId: String?
    public let serverEpochMs: Int64
    public let buzzerLockoutUntilEpochMs: [String: Int64]
    public let maxDailyDoubleWager: Int?
    public let hostIsSpeaking: Bool
    public let isPaused: Bool
    public let hostSpeechSpeed: Double
    public let isProcessingVoice: Bool
    public let voiceRetryNonce: Int
    public let tournament: TournamentState?
    public let canRetryLastClue: Bool
    public let canCreditLastClue: Bool
    public let lastClueValue: Int?
    public let lastClueAwardedDeltas: [String: Int]?
    public let lastCompletedPlayerName: String?
    public let resumableSessionSummary: String?
    public let savedGames: [PublicSavedGameSummary]?
}

public struct PublicSavedGameSummary: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let savedAtEpochMs: Int64
    public let summary: String
}

/// A named manual save slot stored on disk under `~/Library/Application Support/Peril/SavedGames/<id>.json`.
public struct SavedGameSlot: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var name: String
    public let savedAt: Date
    public let session: SavedGameSession

    public var summary: String { session.shortSummary }

    public var publicSummary: PublicSavedGameSummary {
        PublicSavedGameSummary(
            id: id,
            name: name,
            savedAtEpochMs: Int64(savedAt.timeIntervalSince1970 * 1000),
            summary: session.shortSummary
        )
    }

    public init(id: String = UUID().uuidString, name: String, savedAt: Date = Date(), session: SavedGameSession) {
        self.id = id
        self.name = name
        self.savedAt = savedAt
        self.session = session
    }
}

/// Persisted mid-game snapshot written to `saved_session.json` so restarting Peril.app
/// lets the host seamlessly resume an interrupted game or multi-game tournament.
public struct SavedGameSession: Codable, Sendable, Equatable {
    public let savedAt: Date
    public let board: GameBoard
    public let phase: GamePhase
    public let round: RoundKind
    public let activeSingleCategories: [TriviaCategory]
    public let activeDoubleCategories: [TriviaCategory]
    public let players: [Player]
    public let selectingPlayerId: String?
    public let lastCategoryIndex: Int?
    public let roundIntroCategoryIndex: Int
    public let finalContext: FinalPerilContext?
    public let tournament: TournamentState?
    public let streakByPlayerId: [String: Int]
    public let hostToken: String

    public var remainingCluesInRound: Int {
        switch round {
        case .single:
            return activeSingleCategories.flatMap(\.clues).filter { !$0.isUsed }.count
        case .double:
            return activeDoubleCategories.flatMap(\.clues).filter { !$0.isUsed }.count
        case .final:
            return phase == .gameOver ? 0 : 1
        }
    }

    public var shortSummary: String {
        let playerSummary = players.map { p in
            let money = p.score < 0 ? "-$\(abs(p.score))" : "$\(p.score)"
            return "\(p.name) \(money)"
        }.joined(separator: " • ")
        let roundLabel: String
        if let t = tournament {
            roundLabel = "Game \(t.currentGameNumber)/\(t.totalGames) • \(round.displayTitle)"
        } else {
            roundLabel = round.displayTitle
        }
        if round == .final {
            return "\(board.title) (\(roundLabel)) — \(playerSummary)"
        }
        return "\(board.title) (\(roundLabel), \(remainingCluesInRound) clues left) — \(playerSummary)"
    }
}

// MARK: - Client -> Server WebSocket Messages

public struct PublicBoardSummary: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let description: String
    public let difficulty: String
    public let isBundled: Bool
    public let seriesTitle: String?
    public let seriesIndex: Int?
    public let seriesTotal: Int?

    public init(from board: GameBoard) {
        self.id = board.id
        self.title = board.title
        self.description = board.description
        self.difficulty = board.difficulty
        self.isBundled = board.isBundled
        self.seriesTitle = board.seriesTitle
        self.seriesIndex = board.seriesIndex
        self.seriesTotal = board.seriesTotal
    }
}

public struct ClientMessage: Codable, Sendable {
    public let type: String
    public let action: String?
    public let hostToken: String?
    public let playerId: String?
    public let roomCode: String?
    public let name: String?
    public let spokenName: String?
    public let occupation: String?
    public let colorHex: String?
    public let signatureDataURL: String?
    public let categoryIndex: Int?
    public let clueIndex: Int?
    public let wager: Int?
    public let delta: Int?
    public let speed: Double?
    public let textAnswer: String?
    public let text: String?
    public let mode: String?
    public let prompt: String?
    public let boardId: String?
    public let difficulty: String?
    public let seriesCount: Int?
    public let trulyRandom: Bool?
    public let audioBase64: String?
    public let audioMimeType: String?
    public let reqId: String?
    public let path: String?
    public let displayId: UInt32?
    public let audioDeviceId: UInt32?
    public let windowed: Bool?
    public let saveSlotId: String?
    public let saveName: String?
    public let aiProvider: String?
    public let aiModel: String?
}

public struct HostDisplayInfo: Codable, Sendable, Equatable {
    public let displayId: UInt32
    public let name: String
    public let shortName: String
    public let isMain: Bool
    public let isActive: Bool
}

public struct HostAudioDeviceInfo: Codable, Sendable, Equatable {
    public let deviceId: UInt32
    public let name: String
    public let isAirPlay: Bool
    public let isHDMI: Bool
    public let isCurrent: Bool
}

// MARK: - Server -> Client WebSocket Envelope

public struct ServerEnvelope: Codable, Sendable {
    public let type: String
    public let snapshot: PublicGameSnapshot?
    public let playerId: String?
    public let error: String?
    public let lockoutMs: Int?
    public let sfx: String?
    public let audioURL: String?
    public let secretAnswer: String?
    public let boards: [PublicBoardSummary]?
    public let selectedBoardId: String?
    public let hasConfiguredLLM: Bool?
    public let boardGenRunning: Bool?
    public let boardGenStatus: String?
    public let boardGenTranscript: String?
    public let boardGenModelWarning: String?
    public let availableAIModels: [PublicAIModelOption]?
    public let spokenName: String?
    public let heardText: String?
    public let reqId: String?
    public let mimeType: String?
    public let dataBase64: String?
    public let tvWindowOpen: Bool?
    public let tvDisplays: [HostDisplayInfo]?
    public let audioOutputs: [HostAudioDeviceInfo]?

    public init(
        type: String,
        snapshot: PublicGameSnapshot? = nil,
        playerId: String? = nil,
        error: String? = nil,
        lockoutMs: Int? = nil,
        sfx: String? = nil,
        audioURL: String? = nil,
        secretAnswer: String? = nil,
        boards: [PublicBoardSummary]? = nil,
        selectedBoardId: String? = nil,
        hasConfiguredLLM: Bool? = nil,
        boardGenRunning: Bool? = nil,
        boardGenStatus: String? = nil,
        boardGenTranscript: String? = nil,
        boardGenModelWarning: String? = nil,
        availableAIModels: [PublicAIModelOption]? = nil,
        spokenName: String? = nil,
        heardText: String? = nil,
        reqId: String? = nil,
        mimeType: String? = nil,
        dataBase64: String? = nil,
        tvWindowOpen: Bool? = nil,
        tvDisplays: [HostDisplayInfo]? = nil,
        audioOutputs: [HostAudioDeviceInfo]? = nil
    ) {
        self.type = type
        self.snapshot = snapshot
        self.playerId = playerId
        self.error = error
        self.lockoutMs = lockoutMs
        self.sfx = sfx
        self.audioURL = audioURL
        self.secretAnswer = secretAnswer
        self.boards = boards
        self.selectedBoardId = selectedBoardId
        self.hasConfiguredLLM = hasConfiguredLLM
        self.boardGenRunning = boardGenRunning
        self.boardGenStatus = boardGenStatus
        self.boardGenTranscript = boardGenTranscript
        self.boardGenModelWarning = boardGenModelWarning
        self.availableAIModels = availableAIModels
        self.spokenName = spokenName
        self.heardText = heardText
        self.reqId = reqId
        self.mimeType = mimeType
        self.dataBase64 = dataBase64
        self.tvWindowOpen = tvWindowOpen
        self.tvDisplays = tvDisplays
        self.audioOutputs = audioOutputs
    }
}
