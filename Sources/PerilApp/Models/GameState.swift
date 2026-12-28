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
        if queuedBoardIds.indices.contains(nextIndex), !completedBoardIds.contains(queuedBoardIds[nextIndex]) {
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
    public var liveTranscript: String?
    public var micActivityUntilEpochMs: Int64?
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

enum ChallengeStage: String, Codable, Sendable { case offered, editing, voting }

struct PendingRuling: Codable, Sendable, Equatable {
    var id = UUID()
    let playerId: String
    let clueId: String?
    let prompt: String
    let category: String
    let round: RoundKind
    let stake: Int
    var createdAt = Date()
    let result: JudgeResult
    let canEdit: Bool
    var officialAnswerIsPublic: Bool
    var stage: ChallengeStage = .offered
    var voters: Set<String> = []
    var votes: [String: Bool] = [:]
    var correction: String?
    var deadline: Int64?
    var remaining: Int64?
    var voteClockStartsAfterClue = false
    var requiresHost: Bool { voters.isEmpty || (officialAnswerIsPublic && correction != nil) }
}


public struct PublicRulingChallenge: Codable, Sendable, Equatable {
    public let id: UUID
    public let playerId: String
    public let prompt: String
    public let category: String
    public let stage: String
    public let deadline: Int64?
    public let approvalCount: Int
    public let voterCount: Int
    public let canVote: Bool
    public let hasVoted: Bool
    public let canEdit: Bool
    public let requiresHost: Bool
    public let waitingForClue: Bool
    public let heard: String?
    public let correction: String?
}

public struct PlayerReadyRoom: Codable, Sendable, Equatable {
    public let id: UUID
    public let humanPlayerCount: Int
    public let readyPlayerIds: [String]
    public let leavingPlayerIds: [String]
    public let countdownEndsAt: Int64?
}

public struct PublicGameSnapshot: Codable, Sendable, Equatable {
    public let phase: GamePhase
    public let round: RoundKind
    public let boardTitle: String
    public let joinURL: String
    public let httpsJoinURL: String?
    public let maxPlayers: Int
    public internal(set) var players: [Player]
    public let selectingPlayerId: String?
    public let roundIntroCategoryIndex: Int
    public let introSpotlightPlayerId: String?
    public let categories: [PublicBoardCategory]
    public var activeClue: PublicActiveClue?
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
    public let readyRoom: PlayerReadyRoom?
    public let finalWagerEndsAt: Int64?
    public var finalWagersWaitingForReviews: Bool? = nil
    public let phoneGroupPlay: Bool?
    public let pickToken: UUID?
    public var rulingChallenges: [PublicRulingChallenge]?
    public var resultsAreProvisional: Bool?
    public var privateVoiceTranscript: String?
    public var streakByPlayerId: [String: Int]?
    public var rulingAnnouncement: String?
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

/// Tracks full-game story arcs across Single & Double Peril so the host can weave in authentic
/// Jeopardy!-style situational observations (back-and-forth duels, category specialists vs. weak
/// categories, lead-change seesaws, sweeps, cold-spell rebounds, and round pacing) without repeating.
public struct GameNarrativeTracker: Codable, Sendable, Equatable {
    public struct CategoryRecord: Codable, Sendable, Equatable {
        public var correct: Int = 0
        public var incorrect: Int = 0

        public var attempts: Int { correct + incorrect }

        public init(correct: Int = 0, incorrect: Int = 0) {
            self.correct = correct
            self.incorrect = incorrect
        }
    }

    /// Keyed by `playerId -> ("\(round.rawValue)|\(categoryTitle)" -> CategoryRecord)`.
    public var categoryRecordsByPlayerId: [String: [String: CategoryRecord]] = [:]
    /// Chronological list of recent players who answered correctly (capped at last 10).
    public var recentCorrectPlayerIds: [String] = []
    /// Consecutive misses per player (reset on any correct response).
    public var consecutiveMissesByPlayerId: [String: Int] = [:]
    /// Current sole leader's ID (nil if tied or all <= 0) and total lead changes observed.
    public var currentLeaderId: String? = nil
    public var leadChangesCount: Int = 0
    private var leadAnnouncements: Int?
    public var leadAnnouncementCount: Int { leadAnnouncements ?? 0 }

    public mutating func recordLeadAnnouncement() {
        leadAnnouncements = leadAnnouncementCount + 1
    }
    /// Total clues attempted/resolved so far across the game.
    public var totalOutcomesRecorded: Int = 0
    private var recentHostLines: [String]?
    public var recentHostResponses: [String] { recentHostLines ?? [] }

    public mutating func rememberHostResponse(_ line: String) {
        guard !line.isEmpty else { return }
        recentHostLines = Array((recentHostResponses + [line]).suffix(6))
    }
    /// Anti-repetition cooldown map (`motifTag -> totalOutcomesRecorded` when last surfaced).
    public var lastSurfacedOutcomeByMotif: [String: Int] = [:]

    public init() {}

    public static func categoryKey(round: RoundKind, categoryTitle: String) -> String {
        "\(round.rawValue)|\(categoryTitle.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())"
    }

    public mutating func correctRecordedMiss(playerId: String, round: RoundKind, categoryTitle: String) {
        let key = Self.categoryKey(round: round, categoryTitle: categoryTitle)
        guard let record = categoryRecordsByPlayerId[playerId]?[key], record.incorrect > 0 else { return }
        categoryRecordsByPlayerId[playerId]?[key] = CategoryRecord(correct: record.correct + 1, incorrect: record.incorrect - 1)
    }

    public mutating func recordOutcome(
        playerId: String,
        round: RoundKind,
        categoryTitle: String,
        isCorrect: Bool,
        updatedPlayers: [Player]
    ) {
        totalOutcomesRecorded += 1
        let key = Self.categoryKey(round: round, categoryTitle: categoryTitle)
        var playerCats = categoryRecordsByPlayerId[playerId] ?? [:]
        var rec = playerCats[key] ?? CategoryRecord()
        if isCorrect {
            rec.correct += 1
            consecutiveMissesByPlayerId[playerId] = 0
            recentCorrectPlayerIds.append(playerId)
            if recentCorrectPlayerIds.count > 10 {
                recentCorrectPlayerIds.removeFirst(recentCorrectPlayerIds.count - 10)
            }
        } else {
            rec.incorrect += 1
            consecutiveMissesByPlayerId[playerId, default: 0] += 1
        }
        playerCats[key] = rec
        categoryRecordsByPlayerId[playerId] = playerCats

        // Update leader & lead-change count when a sole positive leader changes hands
        if updatedPlayers.count >= 2 {
            let sorted = updatedPlayers.sorted { $0.score > $1.score }
            let newSoleLeader: String? = (sorted[0].score > 0 && sorted[0].score > sorted[1].score) ? sorted[0].id : nil
            if let prev = currentLeaderId, let next = newSoleLeader, prev != next {
                leadChangesCount += 1
            }
            if let next = newSoleLeader {
                currentLeaderId = next
            }
        }
    }

    /// Evaluates full-game narrative context for an upcoming verdict on `playerId` in `categoryTitle`,
    /// returning up to 2 high-signal, non-repeating broadcast observations + a compact scoreboard summary
    /// + a structured `NarrativeMotifEvent` for board-bundled template rendering in Judge-Only Mode.
    public mutating func buildCommentaryContext(
        forPlayerId playerId: String,
        round: RoundKind,
        categoryTitle: String,
        clueValue: Int,
        completesCategory: Bool,
        remainingCluesInRound: Int,
        players: [Player]
    ) -> (scoreboardSummary: String, beats: [String], prewrittenCorrectLine: String?, primaryMotif: NarrativeMotifEvent?) {
        guard let player = players.first(where: { $0.id == playerId }) else {
            return ("", [], nil, nil)
        }
        let pName = player.name
        let key = Self.categoryKey(round: round, categoryTitle: categoryTitle)
        let playerCats = categoryRecordsByPlayerId[playerId] ?? [:]
        let catRec = playerCats[key] ?? CategoryRecord()
        let otherRight = playerCats.filter { $0.key != key }.values.reduce(0) { $0 + $1.correct }
        let otherWrong = playerCats.filter { $0.key != key }.values.reduce(0) { $0 + $1.incorrect }
        let otherAttempts = otherRight + otherWrong

        let currentScore = player.score
        let projectedIfRight = currentScore + clueValue
        let projectedIfWrong = currentScore - clueValue
        let others = players.filter { $0.id != playerId }
        let topOther = others.max(by: { $0.score < $1.score })
        let topOtherScore = topOther?.score ?? Int.min

        // Compact factual scoreboard summary so the host always knows the true standings
        let sortedStandings = players.sorted { $0.score > $1.score }.map { p -> String in
            let money = p.score < 0 ? "-$\(abs(p.score))" : "$\(p.score)"
            return "\(p.name) \(money) (\(p.stats.correctCount)✓/\(p.stats.incorrectCount)✗)"
        }.joined(separator: ", ")
        let cluesLeftNote = remainingCluesInRound == 0
            ? "final clue of \(round.displayTitle)"
            : "\(remainingCluesInRound) clue\(remainingCluesInRound == 1 ? "" : "s") left in \(round.displayTitle)"
        let scoreboardSummary = "\(round.displayTitle) (\(cluesLeftNote)): \(sortedStandings)"

        // Candidate motifs with priority (higher wins), cooldown in outcomes, and structured template event
        var candidates: [(priority: Int, tag: String, cooldown: Int, text: String, spokenCorrect: String?, motif: NarrativeMotifEvent)] = []

        func isOffCooldown(_ tag: String, cooldown: Int) -> Bool {
            guard let last = lastSurfacedOutcomeByMotif[tag] else { return true }
            return (totalOutcomesRecorded - last) >= cooldown
        }

        // 1. Category Specialist vs. Rest of Board (strong in THIS category, weaker elsewhere)
        let projectedCatRight = catRec.correct + 1
        let projectedCatAttempts = catRec.attempts + 1
        let strongHere = projectedCatRight >= 3 && catRec.incorrect <= 1
        let weakerElsewhere = (otherAttempts >= 2 && Double(otherRight) / Double(otherAttempts) <= 0.5)
            || (totalOutcomesRecorded >= 6 && otherRight <= 1)
        if strongHere && weakerElsewhere {
            let tag = "cat_specialist:\(playerId):\(key)"
            if isOffCooldown(tag, cooldown: 5) {
                let elsewhereNote = otherAttempts >= 2
                    ? "after going \(otherRight)-for-\(otherAttempts) in other categories"
                    : "after a quiet game in other categories"
                let countStr = "\(projectedCatRight)-for-\(projectedCatAttempts)"
                let spoken = "\(pName) is \(countStr) in \(categoryTitle) now."
                candidates.append((
                    priority: 95,
                    tag: tag,
                    cooldown: 5,
                    text: "If correct: \(pName) is thriving in '\(categoryTitle)' (\(countStr) here) \(elsewhereNote).",
                    spokenCorrect: spoken,
                    motif: NarrativeMotifEvent(
                        kind: .categorySpecialist,
                        appliesToCorrect: true,
                        variables: ["player": pName, "category": categoryTitle, "count": countStr],
                        fallbackLine: spoken
                    )
                ))
            }
        }

        // 2. Category Sweep / Running the Category (5-for-5, 4-for-5, or 3-for-3)
        if completesCategory && projectedCatRight >= 4 {
            let tag = "cat_sweep:\(playerId):\(key)"
            if isOffCooldown(tag, cooldown: 4) {
                let isFullSweep = projectedCatRight == 5
                let phrase = isFullSweep
                    ? "\(pName) just ran the entire '\(categoryTitle)' category (5 for 5!)"
                    : "\(pName) got 4 out of 5 in '\(categoryTitle)'"
                let spoken = isFullSweep
                    ? "Five for five — \(pName) runs the category!"
                    : "Four out of five in \(categoryTitle) for \(pName)."
                candidates.append((
                    priority: 92,
                    tag: tag,
                    cooldown: 4,
                    text: "If correct: \(phrase).",
                    spokenCorrect: spoken,
                    motif: NarrativeMotifEvent(
                        kind: isFullSweep ? .categorySweep : .categoryNearSweep,
                        appliesToCorrect: true,
                        variables: ["player": pName, "category": categoryTitle, "count": "\(projectedCatRight)"],
                        fallbackLine: spoken
                    )
                ))
            }
        } else if projectedCatRight >= 3 && catRec.incorrect == 0 && !strongHere {
            // Covered below if not already covered by specialist
        } else if projectedCatRight == 3 && catRec.incorrect == 0 && !weakerElsewhere {
            let tag = "cat_perfect3:\(playerId):\(key)"
            if isOffCooldown(tag, cooldown: 6) {
                let spoken = "Three for three in \(categoryTitle), \(pName)."
                candidates.append((
                    priority: 76,
                    tag: tag,
                    cooldown: 6,
                    text: "If correct: \(pName) is a perfect 3-for-3 in '\(categoryTitle)'.",
                    spokenCorrect: spoken,
                    motif: NarrativeMotifEvent(
                        kind: .categoryPerfect3,
                        appliesToCorrect: true,
                        variables: ["player": pName, "category": categoryTitle, "count": "3"],
                        fallbackLine: spoken
                    )
                ))
            }
        }

        // 3. Back-and-Forth Duel between two contestants (e.g. A -> B -> A -> B) or frequent lead changes
        if players.count >= 2 {
            let simulatedHistory = recentCorrectPlayerIds + [playerId]
            let tail4 = Array(simulatedHistory.suffix(4))
            let isStrictAlternatingDuel = tail4.count == 4
                && tail4[0] == tail4[2]
                && tail4[1] == tail4[3]
                && tail4[0] != tail4[1]
            let takesLead = currentScore <= topOtherScore && projectedIfRight > topOtherScore
            let projectedLeadChanges = leadChangesCount + (takesLead && currentLeaderId != nil && currentLeaderId != playerId ? 1 : 0)

            if isStrictAlternatingDuel, let rivalId = tail4.dropLast().last,
               let rivalName = players.first(where: { $0.id == rivalId })?.name {
                let tag = "duel:\(min(playerId, rivalId)):\(max(playerId, rivalId))"
                if isOffCooldown(tag, cooldown: 6) {
                    let lcNote = projectedLeadChanges >= 2 ? " (\(projectedLeadChanges) lead changes so far)" : ""
                    let spoken = "Back and forth between \(pName) and \(rivalName)!"
                    candidates.append((
                        priority: 90,
                        tag: tag,
                        cooldown: 6,
                        text: "If correct: steady back-and-forth duel between \(pName) and \(rivalName)\(lcNote).",
                        spokenCorrect: spoken,
                        motif: NarrativeMotifEvent(
                            kind: .backAndForthDuel,
                            appliesToCorrect: true,
                            variables: ["player": pName, "rival": rivalName, "count": "\(projectedLeadChanges)"],
                            fallbackLine: spoken
                        )
                    ))
                }
            } else if takesLead && projectedLeadChanges >= 3 {
                let tag = "lead_seesaw"
                if isOffCooldown(tag, cooldown: 5) {
                    let spoken = "Lead change number \(projectedLeadChanges) — \(pName) moves back in front."
                    candidates.append((
                        priority: 86,
                        tag: tag,
                        cooldown: 5,
                        text: "If correct: seesaw match — lead change #\(projectedLeadChanges) as \(pName) moves back in front.",
                        spokenCorrect: spoken,
                        motif: NarrativeMotifEvent(
                            kind: .leadSeesaw,
                            appliesToCorrect: true,
                            variables: ["player": pName, "count": "\(projectedLeadChanges)"],
                            fallbackLine: spoken
                        )
                    ))
                }
            }
        }

        // 4. First Points on the Board (late start) or Snapping a Cold Spell
        let priorMisses = consecutiveMissesByPlayerId[playerId, default: 0]
        if player.stats.correctCount == 0 && projectedIfRight > 0 && (totalOutcomesRecorded >= 5 || player.stats.incorrectCount >= 1) {
            let tag = "first_on_board:\(playerId)"
            if isOffCooldown(tag, cooldown: 20) {
                let spoken = "\(pName) is on the board!"
                candidates.append((
                    priority: 84,
                    tag: tag,
                    cooldown: 20,
                    text: "If correct: \(pName) gets on the board for the first time tonight.",
                    spokenCorrect: spoken,
                    motif: NarrativeMotifEvent(
                        kind: .firstOnBoard,
                        appliesToCorrect: true,
                        variables: ["player": pName],
                        fallbackLine: spoken
                    )
                ))
            }
        } else if priorMisses >= 2 {
            let tag = "cold_snap:\(playerId)"
            if isOffCooldown(tag, cooldown: 6) {
                let spoken = "Back in the groove, \(pName)."
                candidates.append((
                    priority: 78,
                    tag: tag,
                    cooldown: 6,
                    text: "If correct: \(pName) bounces back after \(priorMisses) straight misses.",
                    spokenCorrect: spoken,
                    motif: NarrativeMotifEvent(
                        kind: .coldSnap,
                        appliesToCorrect: true,
                        variables: ["player": pName, "count": "\(priorMisses)"],
                        fallbackLine: spoken
                    )
                ))
            }
        }

        // 5. Razor-Close Race OR Runaway Pace (once the game is underway)
        if players.count >= 2 && totalOutcomesRecorded >= 8, let rival = topOther {
            let gapIfRight = abs(projectedIfRight - rival.score)
            let tightThreshold = round == .double ? 1200 : 600
            if projectedIfRight > 0 && rival.score > 0 && gapIfRight <= tightThreshold {
                let tag = "tight_race"
                if isOffCooldown(tag, cooldown: 7) {
                    let gapPhrase = gapIfRight == 0 ? "all tied up at $\(projectedIfRight)" : "only $\(gapIfRight) separating \(pName) and \(rival.name)"
                    let gapVar = gapIfRight == 0 ? "nothing" : "just $\(gapIfRight)"
                    let spoken = gapIfRight == 0
                        ? "All tied up at $\(projectedIfRight)!"
                        : "Just $\(gapIfRight) between \(pName) and \(rival.name)."
                    candidates.append((
                        priority: 74,
                        tag: tag,
                        cooldown: 7,
                        text: "If correct: tight race — \(gapPhrase).",
                        spokenCorrect: spoken,
                        motif: NarrativeMotifEvent(
                            kind: .tightRace,
                            appliesToCorrect: true,
                            variables: ["player": pName, "rival": rival.name, "gap": gapVar, "score": "$\(projectedIfRight)"],
                            fallbackLine: spoken
                        )
                    ))
                }
            } else if totalOutcomesRecorded >= 12 && projectedIfRight >= max(4000, rival.score * 2) && rival.score > 0 {
                let tag = "pulling_away:\(playerId)"
                if isOffCooldown(tag, cooldown: 10) {
                    let spoken = "\(pName) is starting to pull away."
                    candidates.append((
                        priority: 72,
                        tag: tag,
                        cooldown: 10,
                        text: "If correct: \(pName) is pulling away with a commanding lead ($\(projectedIfRight) to $\(rival.score)).",
                        spokenCorrect: spoken,
                        motif: NarrativeMotifEvent(
                            kind: .pullingAway,
                            appliesToCorrect: true,
                            variables: ["player": pName, "rival": rival.name, "score": "$\(projectedIfRight)"],
                            fallbackLine: spoken
                        )
                    ))
                }
            }
        }

        // 6. Category Kryptonite (if incorrect: strong elsewhere, struggling specifically in THIS category)
        if catRec.correct == 0 && (catRec.incorrect + 1) >= 2 && otherRight >= 3 && Double(otherRight) / Double(max(1, otherAttempts)) >= 0.65 {
            let tag = "cat_kryptonite:\(playerId):\(key)"
            if isOffCooldown(tag, cooldown: 6) {
                let fallback = "\(categoryTitle) has been a rough spot for \(pName)."
                candidates.append((
                    priority: 82,
                    tag: tag,
                    cooldown: 6,
                    text: "If incorrect: '\(categoryTitle)' has been a rough spot for \(pName) (0-for-\(catRec.attempts + 1) here) despite going \(otherRight)-for-\(otherAttempts) elsewhere.",
                    spokenCorrect: nil,
                    motif: NarrativeMotifEvent(
                        kind: .categoryKryptonite,
                        appliesToCorrect: false,
                        variables: ["player": pName, "category": categoryTitle, "count": "0-for-\(catRec.attempts + 1)"],
                        fallbackLine: fallback
                    )
                ))
            }
        }

        // 7. Lead Loss on Miss
        if players.count >= 2 && currentScore > topOtherScore && projectedIfWrong < topOtherScore, let rival = topOther {
            let tag = "lead_drop:\(playerId)"
            if isOffCooldown(tag, cooldown: 6) {
                let fallback = "That miss drops \(pName) behind \(rival.name)."
                candidates.append((
                    priority: 75,
                    tag: tag,
                    cooldown: 6,
                    text: "If incorrect: that miss drops \(pName) behind \(rival.name).",
                    spokenCorrect: nil,
                    motif: NarrativeMotifEvent(
                        kind: .leadDrop,
                        appliesToCorrect: false,
                        variables: ["player": pName, "rival": rival.name],
                        fallbackLine: fallback
                    )
                ))
            }
        }

        // 8. Round Pacing Cue (e.g. 3 clues left in round)
        if remainingCluesInRound == 3 {
            let tag = "round_pacing:\(round.rawValue)"
            if isOffCooldown(tag, cooldown: 10) {
                let spoken = "Just three clues left in \(round.displayTitle)."
                candidates.append((
                    priority: 65,
                    tag: tag,
                    cooldown: 10,
                    text: "Pacing: only 3 clues left in \(round.displayTitle).",
                    spokenCorrect: spoken,
                    motif: NarrativeMotifEvent(
                        kind: .roundPacing,
                        appliesToCorrect: true,
                        variables: ["round": round.displayTitle],
                        fallbackLine: spoken
                    )
                ))
            }
        }

        // Pick at most 2 highest-priority beats (preferring at most 1 correct-beat + 1 incorrect/pacing beat so the host stays crisp!)
        let chosen = Array(candidates.sorted { $0.priority > $1.priority }.prefix(2))
        for item in chosen {
            lastSurfacedOutcomeByMotif[item.tag] = totalOutcomesRecorded
        }
        return (scoreboardSummary, chosen.map(\.text), chosen.compactMap(\.spokenCorrect).first, chosen.first?.motif)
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
    public let narrativeTracker: GameNarrativeTracker?
    public let hostToken: String
    public var phoneGroupPlay: Bool? = nil
    var pendingRulingReviews: [PendingRuling]? = nil
    var gameResultAnnounced: Bool? = nil
    var playerSeatTokens: [String: String]? = nil
    var pendingRulingBoardControl: String? = nil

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
    public let seatToken: String?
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
    public let seatToken: String?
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
        seatToken: String? = nil,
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
        self.seatToken = seatToken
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
