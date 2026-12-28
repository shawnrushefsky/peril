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

    func testPhoneReadyStartsLinkedSeriesAtPartOneAndLeavesMacSetupSeatBehind() async throws {
        let engine = makeEngine()
        let original = engine.selectedBoard
        let parts = (1...3).map { number in
            GameBoard(id: "part-\(number)", title: "Part \(number)", description: "",
                      singleRound: original.singleRound, doubleRound: original.doubleRound, finalClue: original.finalClue,
                      seriesId: "fixture", seriesTitle: "Linked Series", seriesIndex: number, seriesTotal: 3)
        }
        let desktop = try engine.registerOrReconnectPlayer(existingId: nil, name: "Mac Player",
                                                            colorHex: nil, signatureDataURL: nil).get()
        engine.selectBoard(parts[1])
        engine.enableGroupStart(games: 2, linkedBoards: parts)
        XCTAssertEqual(engine.selectedBoard.id, parts[0].id)
        XCTAssertNil(engine.player(id: desktop.id))

        let phone = try join("Maya", engine)
        let room = try XCTUnwrap(engine.readyRoom)
        engine.setGroupReady(playerId: phone.id, roomID: room.id, ready: true)
        XCTAssertEqual(engine.readyRoom?.humanPlayerCount, 1)
        XCTAssertNotNil(engine.readyRoom?.countdownEndsAt)
        try await waitUntil(seconds: 7) { engine.phase != .lobby }
        XCTAssertEqual(engine.selectedBoard.id, parts[0].id)
        XCTAssertEqual(engine.players.map(\.id), [phone.id])
        engine.finishGame()
        engine.startNextTournamentGame()
        XCTAssertEqual(engine.selectedBoard.id, parts[1].id)
        XCTAssertEqual(engine.tournament?.completedBoardIds, [parts[0].id])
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
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let autosave = folder.appendingPathComponent("session.json")
        let engine = makeEngine(autosave: autosave)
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
        XCTAssertEqual(engine.makePublicSnapshot().rulingAnnouncement, "Ruling overturned. Priya’s answer counts. Priya has the next pick.")

        let restored = makeEngine(autosave: autosave)
        restored.resumeSavedSession()
        XCTAssertEqual(restored.phase, .board)
        XCTAssertEqual(restored.selectingPlayerId, first.id)
        restored.resetToLobby(keepPlayers: false)

        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: third.id)
        let correctAnswer = try XCTUnwrap(engine.activeClue?.clue.answer)
        engine.evaluatePlayerResponse(playerId: third.id, audioData: nil, mimeType: nil,
                                      textAnswer: "What is \(correctAnswer)?")
        try await waitUntil { engine.phase == .board }
        XCTAssertEqual(engine.player(id: third.id)?.score, 600, "Keep the next clue’s result")
        XCTAssertEqual(engine.selectingPlayerId, first.id)
        engine.resetToLobby(keepPlayers: false)
        XCTAssertNil(engine.makePublicSnapshot().rulingAnnouncement)
    }

    func testOverturnedRulingRestoresControlImmediatelyWhenBoardIsOpen() async throws {
        let engine = makeEngine()
        let first = try join("Priya", engine)
        let second = try join("Maya", engine)
        let review = try await offerChallenge(engine, playerId: first.id)
        engine.beginRulingChallenge(id: review.id, playerId: first.id)
        engine.submitRulingChallenge(id: review.id, playerId: first.id, wording: nil)
        engine.handleBuzz(playerId: second.id)
        engine.evaluatePlayerResponse(playerId: second.id, audioData: nil, mimeType: nil, textAnswer: "What is Paris?")
        try await waitUntil { engine.phase == .board }
        XCTAssertEqual(engine.selectingPlayerId, second.id)
        let oldPick = try XCTUnwrap(engine.makePublicSnapshot().pickToken)
        engine.voteOnRulingChallenge(id: review.id, playerId: second.id, approve: true)
        XCTAssertEqual(engine.selectingPlayerId, first.id)
        XCTAssertNotEqual(engine.makePublicSnapshot().pickToken, oldPick)
        engine.passGroupPick(playerId: first.id, token: oldPick)
        engine.selectClue(categoryIndex: 0, clueIndex: 1, byPlayerId: second.id)
        XCTAssertEqual(engine.phase, .board)
        XCTAssertEqual(engine.selectingPlayerId, first.id)
        XCTAssertEqual(engine.makePublicSnapshot().rulingAnnouncement, "Ruling overturned. Priya’s answer counts. Priya has the next pick.")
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

    func testPriorRoundReviewLetsARequalifiedPlayerWagerInFinal() async throws {
        let engine = makeEngine()
        let first = try join("Priya", engine)
        let second = try join("Maya", engine)
        openFirstClue(engine, playerId: first.id)
        engine.hostAdjustScore(playerId: first.id, delta: 100)
        engine.hostAdjustScore(playerId: second.id, delta: 1000)
        engine.evaluatePlayerResponse(playerId: first.id, audioData: nil, mimeType: nil, textAnswer: "What is Mars?")
        try await waitUntil { engine.phase == .buzzersOpen }
        let review = try XCTUnwrap(engine.rulingReviews(playerId: first.id).first)
        engine.beginFinalPeril()
        XCTAssertTrue(engine.finalWagersWaitingForReviews, "Let the player submit an offered review before locking the roster")
        engine.submitFinalWager(playerId: second.id, wager: 200)
        engine.startFinalPerilClue()
        XCTAssertEqual(engine.phase, .finalCategoryWager)
        XCTAssertNil(engine.finalContext?.submissions[second.id]?.wager)

        engine.beginRulingChallenge(id: review.id, playerId: first.id)
        engine.submitRulingChallenge(id: review.id, playerId: first.id, wording: nil)
        engine.voteOnRulingChallenge(id: review.id, playerId: second.id, approve: true)
        XCTAssertFalse(engine.finalWagersWaitingForReviews)
        XCTAssertEqual(engine.player(id: first.id)?.score, 300)
        XCTAssertEqual(engine.finalContext?.eligiblePlayerIds, [first.id, second.id])
        XCTAssertEqual(engine.makePublicSnapshot().rulingAnnouncement, "Ruling overturned. Priya’s answer counts.")
        engine.submitFinalWager(playerId: first.id, wager: 300)
        engine.submitFinalWager(playerId: second.id, wager: 200)
        XCTAssertEqual(engine.phase, .finalClueAnswering)
        engine.resetToLobby(keepPlayers: false)
    }

    func testHostCanCloseAnAbandonedOfferHoldingFinalWagers() async throws {
        let engine = makeEngine()
        let first = try join("Priya", engine)
        let second = try join("Maya", engine)
        openFirstClue(engine, playerId: first.id)
        engine.hostAdjustScore(playerId: first.id, delta: 100)
        engine.hostAdjustScore(playerId: second.id, delta: 1000)
        engine.evaluatePlayerResponse(playerId: first.id, audioData: nil, mimeType: nil, textAnswer: "What is Mars?")
        try await waitUntil { engine.phase == .buzzersOpen }
        engine.beginFinalPeril()
        engine.markPlayerDisconnected(first.id)
        let offered = try XCTUnwrap(engine.rulingReviews(host: true).first)
        XCTAssertEqual(offered.stage, "offered")
        engine.decideRulingChallenge(id: offered.id, accept: true)
        XCTAssertTrue(engine.finalWagersWaitingForReviews)
        engine.decideRulingChallenge(id: offered.id, accept: false)
        XCTAssertFalse(engine.finalWagersWaitingForReviews)
        XCTAssertEqual(engine.finalContext?.eligiblePlayerIds, [second.id])
        engine.resetToLobby(keepPlayers: false)
    }

    func testEditingAChallengeHoldsTheNextGameAndKeepsReadyVotes() async throws {
        let engine = makeEngine()
        let first = try join("Priya", engine)
        let second = try join("Maya", engine)
        engine.enableGroupStart(games: 2)
        openFirstClue(engine, playerId: first.id, tournamentGames: 2)
        engine.evaluatePlayerResponse(playerId: first.id, audioData: nil, mimeType: nil, textAnswer: "What is Mars?")
        try await waitUntil { engine.phase == .buzzersOpen }
        let review = try XCTUnwrap(engine.rulingReviews(playerId: first.id).first)
        engine.finishGame()
        let room = try XCTUnwrap(engine.readyRoom)
        engine.setGroupReady(playerId: first.id, roomID: room.id, ready: true)
        engine.setGroupReady(playerId: second.id, roomID: room.id, ready: true)
        XCTAssertNotNil(engine.readyRoom?.countdownEndsAt)
        engine.beginRulingChallenge(id: review.id, playerId: first.id)
        XCTAssertNil(engine.readyRoom?.countdownEndsAt)
        XCTAssertEqual(engine.readyRoom?.readyPlayerIds, [first.id, second.id])
        XCTAssertEqual(engine.rulingReviews(host: true).first?.stage, "editing")
        engine.startNextTournamentGame()
        XCTAssertEqual(engine.tournament?.currentGameNumber, 1)

        engine.decideRulingChallenge(id: review.id, accept: false)
        XCTAssertNotNil(engine.readyRoom?.countdownEndsAt)
        XCTAssertEqual(engine.readyRoom?.readyPlayerIds, [first.id, second.id])
        engine.resetToLobby(keepPlayers: false)
    }

    func testStartGameBlocksActiveReviewsAndClearsUnclaimedOffers() async throws {
        let engine = makeEngine()
        let first = try join("Priya", engine)
        _ = try join("Maya", engine)
        let review = try await offerChallenge(engine, playerId: first.id)
        engine.beginRulingChallenge(id: review.id, playerId: first.id)
        engine.startGame()
        XCTAssertEqual(engine.player(id: first.id)?.score, -200)
        XCTAssertEqual(engine.rulingReviews(playerId: first.id).first?.stage, "editing")
        let settings = SettingsStore(persistToDisk: false)
        settings.mcpServerEnabled = true
        let mcp = MCPServerHandler(engine: engine, settings: settings)
        let body = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "start_game", "arguments": [:]]
        ])
        let request = ClientConnection.HTTPRequest(
            method: "POST", path: "/mcp", queryItems: [:],
            headers: ["authorization": "Bearer " + settings.mcpAuthToken, "content-type": "application/json"],
            body: body, isLoopbackPeer: true
        )
        let response = await mcp.handleHTTPRequest(request)
        let responseText = try XCTUnwrap(String(data: response.body, encoding: .utf8))
        XCTAssertTrue(responseText.contains("Resolve active ruling reviews"))
        XCTAssertFalse(responseText.contains("started"))
        engine.submitRulingChallenge(id: review.id, playerId: first.id, wording: nil)
        engine.startGame()
        XCTAssertEqual(engine.player(id: first.id)?.score, -200)
        engine.decideRulingChallenge(id: review.id, accept: false)
        engine.resetToLobby(keepPlayers: false)

        let another = makeEngine()
        let player = try join("Devon", another)
        _ = try join("Maya", another)
        let offered = try await offerChallenge(another, playerId: player.id)
        another.startGame()
        XCTAssertEqual(another.player(id: player.id)?.score, 0)
        XCTAssertTrue(another.rulingReviews(host: true).isEmpty)
        another.beginRulingChallenge(id: offered.id, playerId: player.id)
        XCTAssertTrue(another.rulingReviews(host: true).isEmpty)
        another.resetToLobby(keepPlayers: false)
    }

    func testResumingPhoneGroupSaveOnMacDisablesPhoneGroupPlay() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let autosave = folder.appendingPathComponent("session.json")
        let saves = folder.appendingPathComponent("slots")
        let engine = makeEngine(autosave: autosave, saves: saves)
        _ = try join("Priya", engine)
        engine.enableGroupStart()
        engine.startGame()
        engine.skipRoundIntro()
        let slot = try XCTUnwrap(engine.saveGameToSlot())
        XCTAssertEqual(slot.session.phoneGroupPlay, true)

        let restored = makeEngine(autosave: autosave, saves: saves)
        restored.resumeSavedSession(onMac: true)
        XCTAssertFalse(restored.phoneGroupPlay)
        restored.loadSavedGameSlot(id: slot.id)
        XCTAssertTrue(restored.phoneGroupPlay)
        restored.loadSavedGameSlot(id: slot.id, onMac: true)
        XCTAssertFalse(restored.phoneGroupPlay)
        restored.resetToLobby(keepPlayers: false)
        engine.resetToLobby(keepPlayers: false)
    }

    func testSavedSeatCredentialsSurviveAutosaveAndNamedSlots() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let autosave = folder.appendingPathComponent("session.json")
        let saves = folder.appendingPathComponent("slots")
        let engine = makeEngine(autosave: autosave, saves: saves)
        let player = try join("Priya", engine)
        let token = engine.seatToken(for: player.id)
        engine.startGame()
        engine.skipRoundIntro()
        let slot = try XCTUnwrap(engine.saveGameToSlot())
        for file in [autosave, saves.appendingPathComponent("\(slot.id).json")] {
            let permissions = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
            XCTAssertEqual(permissions.intValue & 0o777, 0o600)
        }

        let restored = makeEngine(autosave: autosave, saves: saves)
        let impostor = try join("Priya", restored)
        XCTAssertNotEqual(impostor.id, player.id)
        var preservedIds: Set<String>?
        restored.onRestorePodiums = { preservedIds = $0 }
        restored.resumeSavedSession()
        XCTAssertEqual(preservedIds, [])
        XCTAssertEqual(restored.player(id: player.id)?.isConnected, false)
        XCTAssertFalse(restored.canClaimSeat(player.id, token: nil))
        XCTAssertFalse(restored.canClaimSeat(player.id, token: "wrong"))
        XCTAssertTrue(restored.canClaimSeat(player.id, token: token))
        XCTAssertEqual(restored.seatToken(for: player.id), token)
        restored.loadSavedGameSlot(id: slot.id)
        XCTAssertFalse(restored.canClaimSeat(player.id, token: nil))
        XCTAssertTrue(restored.canClaimSeat(player.id, token: token))
        restored.resetToLobby(keepPlayers: false)
        engine.resetToLobby(keepPlayers: false)
    }

    func testLegacySavedSeatWithoutCredentialCannotBeClaimed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let autosave = folder.appendingPathComponent("session.json")
        let engine = makeEngine(autosave: autosave)
        let player = try join("Priya", engine)
        engine.startGame()
        engine.skipRoundIntro()
        let restored = makeEngine(autosave: autosave)
        restored.resumeSavedSession()
        XCTAssertFalse(restored.canClaimSeat(player.id, token: nil))
        XCTAssertFalse(restored.canClaimSeat(player.id, token: "new"))
        restored.resetToLobby(keepPlayers: false)
        engine.resetToLobby(keepPlayers: false)
    }

    func testMCPSavedGamesDoNotExposeSeatCredentials() async throws {
        let engine = makeEngine()
        let player = try join("Priya", engine)
        let seatToken = engine.seatToken(for: player.id)
        engine.startGame()
        engine.skipRoundIntro()
        let settings = SettingsStore(persistToDisk: false)
        settings.mcpServerEnabled = true
        let mcp = MCPServerHandler(engine: engine, settings: settings)
        for action in ["save", "list", "save_and_quit"] {
            let body = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": "save_and_load_games", "arguments": ["action": action]]
            ])
            let request = ClientConnection.HTTPRequest(
                method: "POST", path: "/mcp", queryItems: [:],
                headers: ["authorization": "Bearer " + settings.mcpAuthToken, "content-type": "application/json"],
                body: body, isLoopbackPeer: true
            )
            let response = await mcp.handleHTTPRequest(request)
            XCTAssertEqual(response.status, "200 OK")
            let responseText = try XCTUnwrap(String(data: response.body, encoding: .utf8))
            XCTAssertFalse(responseText.contains(seatToken))
            XCTAssertFalse(responseText.contains("playerSeatTokens"))
            XCTAssertFalse(responseText.contains("Cannot save right now"))
        }
    }

    func testSubmittedReviewAndVotesSurviveSaveAndQuit() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = makeEngine(saves: folder)
        let first = try join("Priya", engine)
        let second = try join("Maya", engine)
        let third = try join("Devon", engine)
        let review = try await offerChallenge(engine, playerId: first.id)
        engine.beginRulingChallenge(id: review.id, playerId: first.id)
        engine.submitRulingChallenge(id: review.id, playerId: first.id, wording: nil)
        engine.hostReturnToBoard()
        engine.voteOnRulingChallenge(id: review.id, playerId: second.id, approve: true)
        let slot = try XCTUnwrap(engine.saveAndReturnToLobby(name: "Pending review"))
        XCTAssertEqual(engine.phase, .lobby)

        let restored = makeEngine(saves: folder)
        restored.loadSavedGameSlot(id: slot.id)
        XCTAssertEqual(restored.rulingReviews(host: true).first?.id, review.id)
        XCTAssertEqual(restored.rulingReviews(host: true).first?.approvalCount, 1)
        XCTAssertNotNil(restored.rulingReviews(host: true).first?.deadline)
        _ = try reconnect(third, restored)
        restored.voteOnRulingChallenge(id: review.id, playerId: third.id, approve: true)
        XCTAssertEqual(restored.player(id: first.id)?.score, 200)
        XCTAssertTrue(restored.rulingReviews(host: true).isEmpty)
    }

    func testFinalWagersRevealAndProvisionalResultSurvivesRestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let autosave = folder.appendingPathComponent("session.json")
        let engine = makeEngine(autosave: autosave)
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

        let restored = makeEngine(autosave: autosave)
        XCTAssertNotNil(restored.resumableSession)
        restored.resumeSavedSession()
        _ = try reconnect(second, restored)
        XCTAssertTrue(restored.makePublicSnapshot().resultsAreProvisional ?? false)
        restored.voteOnRulingChallenge(id: review.id, playerId: second.id, approve: true)
        XCTAssertEqual(restored.player(id: first.id)?.score, 1600)
        XCTAssertEqual(restored.finalContext?.submissions[first.id]?.judgeResult?.verdict, .correct)
        XCTAssertFalse(restored.makePublicSnapshot().resultsAreProvisional ?? true)
        let outstandingOffer = try XCTUnwrap(restored.rulingReviews(playerId: second.id).first)
        restored.withdrawRulingChallenge(id: outstandingOffer.id, playerId: second.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: autosave.path))
        restored.resetToLobby(keepPlayers: false)
    }

    func testSpokenEmptyFinalCanBeCorrectedAfterAnswerRevealOnlyByHost() async throws {
        let engine = makeEngine()
        let first = try join("Priya", engine)
        let second = try join("Maya", engine)
        engine.hostAdjustScore(playerId: first.id, delta: 1000)
        engine.hostAdjustScore(playerId: second.id, delta: 2000)
        engine.beginFinalPeril()
        engine.submitFinalWager(playerId: first.id, wager: 600)
        engine.submitFinalWager(playerId: second.id, wager: 200)
        let silence = DesktopMicRecorder.encodePCM16WAV(samples: Array(repeating: 0, count: 8000), inputSampleRate: 16000)
        engine.submitFinalResponse(playerId: first.id, audioData: silence, mimeType: "audio/wav", textAnswer: nil)
        engine.submitFinalResponse(playerId: second.id, audioData: nil, mimeType: nil, textAnswer: "What is Mars?")
        try await waitUntil { !engine.rulingReviews(playerId: first.id).isEmpty }
        let review = try XCTUnwrap(engine.rulingReviews(playerId: first.id).first)
        XCTAssertEqual(review.heard, "")
        XCTAssertTrue(review.canEdit)
        engine.beginRulingChallenge(id: review.id, playerId: first.id)
        try await waitUntil(seconds: 8) { engine.finalContext?.isAnswerRevealed == true }
        engine.submitRulingChallenge(id: review.id, playerId: first.id, wording: "What is Paris?")
        XCTAssertEqual(engine.rulingReviews(host: true).first(where: { $0.id == review.id })?.requiresHost, true)
        engine.voteOnRulingChallenge(id: review.id, playerId: second.id, approve: true)
        XCTAssertEqual(engine.rulingReviews(host: true).first(where: { $0.id == review.id })?.approvalCount, 0)
        engine.decideRulingChallenge(id: review.id, accept: true)
        XCTAssertFalse(engine.rulingReviews(host: true).contains { $0.id == review.id })
        engine.resetToLobby(keepPlayers: false)
    }

    private func makeEngine(autosave: URL? = nil, saves: URL? = nil) -> GameEngine {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .ollama
        settings.ollamaBaseURL = "http://127.0.0.1:1"
        return GameEngine(settings: settings, savedSessionURL: autosave, savedGamesDirectory: saves)
    }

    private func join(_ name: String, _ engine: GameEngine) throws -> Player {
        try engine.registerOrReconnectPlayer(existingId: nil, name: name, colorHex: nil,
                                             signatureDataURL: nil, fromPodium: true).get()
    }

    private func reconnect(_ player: Player, _ engine: GameEngine) throws -> Player {
        try engine.registerOrReconnectPlayer(existingId: player.id, name: player.name, colorHex: nil,
                                             signatureDataURL: nil, fromPodium: true).get()
    }

    private func offerChallenge(_ engine: GameEngine, playerId: String) async throws -> PublicRulingChallenge {
        engine.enableGroupStart()
        openFirstClue(engine, playerId: playerId)
        engine.evaluatePlayerResponse(playerId: playerId, audioData: nil, mimeType: nil, textAnswer: "What is Mars?")
        try await waitUntil { engine.phase == .buzzersOpen && !engine.rulingReviews(playerId: playerId).isEmpty }
        return try XCTUnwrap(engine.rulingReviews(playerId: playerId).first)
    }

    private func openFirstClue(_ engine: GameEngine, playerId: String, tournamentGames: Int = 1) {
        engine.startGame(tournamentGames: tournamentGames)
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
