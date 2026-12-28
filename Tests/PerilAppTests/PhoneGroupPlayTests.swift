import XCTest
@testable import PerilApp

@MainActor
final class PhoneGroupPlayTests: XCTestCase {
    func testReadyCountdownUsesEveryConnectedHumanAndStartsWithOnePlayer() async throws {
        let engine = makeEngine()
        engine.enableGroupStart()
        let emptyRoom = try XCTUnwrap(engine.readyRoom)
        XCTAssertEqual(emptyRoom.humanPlayerCount, 0)
        XCTAssertNil(emptyRoom.countdownEndsAt)

        let first = try join("Maya", engine)
        engine.setGroupReady(playerId: first.id, roomID: emptyRoom.id, ready: true)
        XCTAssertEqual(engine.readyRoom?.humanPlayerCount, 1)
        XCTAssertNotNil(engine.readyRoom?.countdownEndsAt)

        let second = try join("Devon", engine)
        XCTAssertEqual(engine.readyRoom?.humanPlayerCount, 2)
        XCTAssertEqual(engine.readyRoom?.readyPlayerIds, [first.id])
        XCTAssertNil(engine.readyRoom?.countdownEndsAt, "A newly joined player must ready up")
        engine.setGroupReady(playerId: second.id, roomID: emptyRoom.id, ready: true)
        XCTAssertNotNil(engine.readyRoom?.countdownEndsAt)
        engine.setGroupReady(playerId: first.id, roomID: emptyRoom.id, ready: false)
        XCTAssertNil(engine.readyRoom?.countdownEndsAt)
        engine.setGroupReady(playerId: first.id, roomID: emptyRoom.id, ready: true)
        engine.markPlayerDisconnected(second.id)
        XCTAssertEqual(engine.readyRoom?.humanPlayerCount, 1)
        XCTAssertEqual(engine.readyRoom?.readyPlayerIds, [first.id])
        XCTAssertNotNil(engine.readyRoom?.countdownEndsAt)

        try await waitUntil(seconds: 7) { engine.phase != .lobby }
        XCTAssertNil(engine.readyRoom)
        XCTAssertTrue(engine.phoneGroupPlay)
        XCTAssertEqual(engine.players.map(\.id), [first.id])
        engine.resetToLobby(keepPlayers: false)
    }

    func testEmptyAndPartiallyReadyLobbiesStayOffAirPastTheCountdownInterval() async throws {
        let empty = makeEngine()
        empty.enableGroupStart()

        let partial = makeEngine()
        let ready = try join("Maya", partial)
        _ = try join("Devon", partial)
        partial.enableGroupStart()
        let room = try XCTUnwrap(partial.readyRoom)
        partial.setGroupReady(playerId: ready.id, roomID: room.id, ready: true)

        var announcedAudio = false
        for engine in [empty, partial] {
            engine.onBroadcastState = { _, _, audio in
                announcedAudio = announcedAudio || audio != nil
            }
            XCTAssertNil(engine.readyRoom?.countdownEndsAt)
        }

        try await Task.sleep(for: .milliseconds(5200))

        for engine in [empty, partial] {
            XCTAssertEqual(engine.phase, .lobby)
            XCTAssertNil(engine.readyRoom?.countdownEndsAt)
            XCTAssertFalse(engine.hostAudio.isSpeaking)
        }
        XCTAssertFalse(announcedAudio)
    }

    func testPhoneGameSpotlightsPlayersWithoutBiosAndPacesSilentCategories() async throws {
        let engine = makeEngine()
        let player = try join("Maya", engine)
        engine.enableGroupStart()
        var spotlightWasShown = false
        engine.onBroadcastState = { state, _, _ in
            if state.introSpotlightPlayerId == player.id {
                spotlightWasShown = true
            }
        }
        engine.startGame()
        try await waitUntil(seconds: 10) { spotlightWasShown }
        try await waitUntil(seconds: 10) { engine.roundIntroCategoryIndex == 0 }
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(engine.roundIntroCategoryIndex, 0, "Keep silent category intros visible long enough to read")
        XCTAssertEqual(engine.phase, .roundIntro)
        engine.resetToLobby(keepPlayers: false)
    }

    func testPassPickRequiresCurrentBoardToken() throws {
        let engine = makeEngine()
        let first = try join("Maya", engine)
        let second = try join("Devon", engine)
        engine.enableGroupStart()
        engine.startGame()
        engine.skipRoundIntro()
        let token = try XCTUnwrap(engine.makePublicSnapshot().pickToken)
        engine.passGroupPick(playerId: first.id, token: token)
        XCTAssertEqual(engine.selectingPlayerId, second.id)
        engine.passGroupPick(playerId: second.id, token: token)
        XCTAssertEqual(engine.selectingPlayerId, second.id)
        engine.resetToLobby(keepPlayers: false)
    }

    func testChallengeRunsAlongsideReboundsAndCreditsOnceDuringNextClue() async throws {
        let engine = makeEngine()
        let first = try join("Priya", engine)
        let second = try join("Maya", engine)
        let third = try join("Devon", engine)
        let review = try await offerChallenge(engine, playerId: first.id)

        XCTAssertNil(engine.makePublicSnapshot().rulingChallenges)
        XCTAssertTrue(try XCTUnwrap(engine.rulingReviews(playerId: first.id).first?.heard).contains("Mars"))
        XCTAssertEqual(engine.player(id: first.id)?.score, -200)
        XCTAssertEqual(engine.phase, .buzzersOpen)
        engine.beginRulingChallenge(id: review.id, playerId: first.id)
        engine.submitRulingChallenge(id: review.id, playerId: first.id, wording: "What is a different answer?")
        let waitingReview = try XCTUnwrap(engine.rulingReviews(playerId: second.id).first)
        XCTAssertTrue(waitingReview.waitingForClue)
        XCTAssertFalse(waitingReview.canVote)
        XCTAssertNil(waitingReview.heard)
        XCTAssertNil(waitingReview.correction)
        engine.voteOnRulingChallenge(id: review.id, playerId: second.id, approve: true)

        engine.handleBuzz(playerId: second.id)
        engine.evaluatePlayerResponse(playerId: second.id, audioData: nil, mimeType: nil, textAnswer: "What is Rome?")
        try await waitUntil { engine.phase == .buzzersOpen }
        let secondReview = try XCTUnwrap(engine.rulingReviews(playerId: second.id).first(where: { $0.playerId == second.id }))
        XCTAssertNotEqual(secondReview.id, review.id)
        XCTAssertEqual(engine.player(id: second.id)?.score, -200)

        engine.handleBuzz(playerId: third.id)
        engine.evaluatePlayerResponse(playerId: third.id, audioData: nil, mimeType: nil, textAnswer: "What is Paris?")
        try await waitUntil { engine.phase == .board }
        XCTAssertEqual(engine.selectingPlayerId, third.id)
        engine.selectClue(categoryIndex: 0, clueIndex: 1, byPlayerId: third.id)
        let nextClue = try XCTUnwrap(engine.activeClue?.clue.id)

        XCTAssertEqual(engine.rulingReviews(host: true).first?.approvalCount, 0)
        XCTAssertNil(engine.rulingReviews(playerId: second.id).first(where: { $0.id == review.id })?.correction)
        engine.voteOnRulingChallenge(id: review.id, playerId: first.id, approve: true)
        engine.voteOnRulingChallenge(id: review.id, playerId: second.id, approve: true)
        engine.voteOnRulingChallenge(id: review.id, playerId: second.id, approve: true)
        XCTAssertEqual(engine.rulingReviews(host: true).first?.approvalCount, 1)
        XCTAssertEqual(engine.player(id: first.id)?.score, -200)

        engine.markPlayerDisconnected(third.id)
        engine.voteOnRulingChallenge(id: review.id, playerId: third.id, approve: true)
        XCTAssertEqual(engine.rulingReviews(host: true).first?.approvalCount, 1)
        _ = try engine.registerOrReconnectPlayer(existingId: third.id, name: third.name,
                                                  colorHex: nil, signatureDataURL: nil, fromPodium: true).get()
        engine.voteOnRulingChallenge(id: review.id, playerId: third.id, approve: true)
        engine.decideRulingChallenge(id: review.id, accept: true)
        XCTAssertEqual(engine.player(id: first.id)?.score, 200)
        XCTAssertEqual(engine.player(id: third.id)?.score, 200, "Keep the rebound result already played")
        XCTAssertEqual(engine.player(id: first.id)?.stats.correctCount, 1)
        XCTAssertEqual(engine.player(id: first.id)?.stats.incorrectCount, 0)
        XCTAssertEqual(engine.activeClue?.clue.id, nextClue)
        XCTAssertEqual(engine.selectingPlayerId, third.id)
        XCTAssertTrue(engine.rulingReviews(playerId: second.id).contains { $0.id == secondReview.id })
        engine.resetToLobby(keepPlayers: false)
    }

    func testHostCanKeepRulingWithoutInterruptingAnotherPlayer() async throws {
        let engine = makeEngine()
        let first = try join("Priya", engine)
        let second = try join("Maya", engine)
        let review = try await offerChallenge(engine, playerId: first.id)
        engine.beginRulingChallenge(id: review.id, playerId: first.id)
        engine.submitRulingChallenge(id: review.id, playerId: first.id, wording: nil)
        XCTAssertEqual(engine.player(id: first.id)?.score, -200)
        engine.handleBuzz(playerId: first.id)
        XCTAssertEqual(engine.phase, .buzzersOpen)
        engine.handleBuzz(playerId: second.id)
        let deadline = engine.activeClue?.answerDeadlineEpochMs
        engine.decideRulingChallenge(id: review.id, accept: false)
        XCTAssertEqual(engine.phase, .playerAnswering)
        XCTAssertEqual(engine.activeClue?.activeBuzzerPlayerId, second.id)
        XCTAssertEqual(engine.activeClue?.answerDeadlineEpochMs, deadline)
        XCTAssertEqual(engine.player(id: first.id)?.score, -200)
        engine.resetToLobby(keepPlayers: false)
    }

    func testPodiumCanChallengeAnEmptyTranscriptAfterHostStartsGame() async throws {
        let engine = makeEngine()
        let first = try join("Priya", engine)
        let second = try join("Maya", engine)
        openFirstClue(engine, playerId: first.id)
        XCTAssertFalse(engine.phoneGroupPlay)
        // A submitted voice recording can reach the judge even when STT produces no words.
        let silence = DesktopMicRecorder.encodePCM16WAV(samples: Array(repeating: 0, count: 8000), inputSampleRate: 16000)
        engine.evaluatePlayerResponse(playerId: first.id, audioData: silence, mimeType: "audio/wav", textAnswer: nil)
        try await waitUntil { engine.voiceRetryNonce > 0 && engine.phase == .playerAnswering }
        engine.evaluatePlayerResponse(playerId: first.id, audioData: nil, mimeType: nil, textAnswer: nil)
        try await waitUntil { !engine.rulingReviews(playerId: first.id).isEmpty }
        let review = try XCTUnwrap(engine.rulingReviews(playerId: first.id).first)
        XCTAssertEqual(review.heard, "")
        XCTAssertTrue(review.canEdit)
        XCTAssertEqual(review.stage, "offered")
        engine.beginRulingChallenge(id: review.id, playerId: first.id)
        engine.submitRulingChallenge(id: review.id, playerId: first.id, wording: " ")
        XCTAssertEqual(engine.rulingReviews(playerId: first.id).first?.stage, "editing")
        engine.submitRulingChallenge(id: review.id, playerId: first.id, wording: "What is Paris?")
        XCTAssertNil(engine.rulingReviews(playerId: second.id).first?.correction)
        engine.handleBuzz(playerId: second.id)
        engine.evaluatePlayerResponse(playerId: second.id, audioData: nil, mimeType: nil, textAnswer: "What is Paris?")
        try await waitUntil { engine.phase == .board }
        XCTAssertEqual(engine.rulingReviews(playerId: second.id).first?.correction, "What is Paris?")
        engine.voteOnRulingChallenge(id: review.id, playerId: second.id, approve: true)
        try await waitUntil { engine.player(id: first.id)?.score == 200 }
        engine.resetToLobby(keepPlayers: false)
    }

    func testExistingBoardLeadTemplateIsReplacedByVariedCommentary() async {
        let helpers = BoardDialogueHelpers(correctPool: ["Yes."],
            narrativeTemplates: ["takes_lead": "{player} quietly steps into the lead."])
        let lines = (0..<6).map { seed in
            DialogueTemplateRenderer.resolveHostResponse(
                verdict: .correct, playerName: "Maya", expectedAnswer: "Paris", categoryTitle: "Capitals",
                hostProfile: HostProfile(), matchContext: JudgeMatchContext(
                    takesLeadIfCorrect: true, boardDialogueHelpers: helpers, leadRotationSeed: seed
                )
            )
        }
        XCTAssertEqual(Set(lines).count, 6)
        XCTAssertTrue(lines.allSatisfy { $0.hasPrefix("Yes.") && $0.contains("Maya") && !$0.contains("quietly") })
    }

    func testFinalWagersRevealWhileAChallengeIsPending() async throws {
        let engine = makeEngine()
        let first = try join("Priya", engine)
        let second = try join("Maya", engine)
        engine.hostAdjustScore(playerId: first.id, delta: 1000)
        engine.hostAdjustScore(playerId: second.id, delta: 2000)
        engine.beginFinalPeril()
        engine.submitFinalWager(playerId: first.id, wager: 600)
        engine.submitFinalWager(playerId: second.id, wager: 200)
        engine.submitFinalResponse(playerId: first.id, audioData: nil, mimeType: nil, textAnswer: "What is Mars?")
        engine.submitFinalResponse(playerId: second.id, audioData: nil, mimeType: nil, textAnswer: "What is Venus?")

        try await waitUntil { !engine.rulingReviews(playerId: first.id).isEmpty }
        let review = try XCTUnwrap(engine.rulingReviews(playerId: first.id).first)
        engine.beginRulingChallenge(id: review.id, playerId: first.id)
        engine.submitRulingChallenge(id: review.id, playerId: first.id, wording: nil)
        try await waitUntil(seconds: 7) { engine.phase == .gameOver }
        XCTAssertEqual(engine.player(id: first.id)?.score, 400)
        XCTAssertEqual(engine.player(id: second.id)?.score, 1800)
        XCTAssertTrue(engine.makePublicSnapshot().resultsAreProvisional ?? false)

        engine.voteOnRulingChallenge(id: review.id, playerId: second.id, approve: true)
        XCTAssertEqual(engine.player(id: first.id)?.score, 1600)
        XCTAssertEqual(engine.finalContext?.submissions[first.id]?.judgeResult?.verdict, .correct)
        XCTAssertFalse(engine.makePublicSnapshot().resultsAreProvisional ?? true)
        XCTAssertTrue(engine.rulingReviews(playerId: second.id).contains { $0.stage == "offered" })
        engine.resetToLobby(keepPlayers: false)
    }

    private func makeEngine() -> GameEngine {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .ollama
        settings.ollamaBaseURL = "http://127.0.0.1:1"
        return GameEngine(settings: settings)
    }

    private func join(_ name: String, _ engine: GameEngine) throws -> Player {
        try engine.registerOrReconnectPlayer(existingId: nil, name: name, colorHex: nil,
                                             signatureDataURL: nil, fromPodium: true).get()
    }

    private func offerChallenge(_ engine: GameEngine, playerId: String) async throws -> PublicRulingChallenge {
        engine.enableGroupStart()
        openFirstClue(engine, playerId: playerId)
        engine.evaluatePlayerResponse(playerId: playerId, audioData: nil, mimeType: nil, textAnswer: "What is Mars?")
        try await waitUntil { engine.phase == .buzzersOpen && !engine.rulingReviews(playerId: playerId).isEmpty }
        return try XCTUnwrap(engine.rulingReviews(playerId: playerId).first)
    }

    private func openFirstClue(_ engine: GameEngine, playerId: String) {
        engine.startGame()
        engine.skipRoundIntro()
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: playerId)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: playerId)
    }

    private func waitUntil(seconds: TimeInterval = 4, condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), "Expected game state did not arrive before the deadline")
    }
}
