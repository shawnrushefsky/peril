import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import PerilApp

final class PerilEngineTests: XCTestCase {

    // MARK: - Bundled Boards Integrity

    func testBundledBoardsHaveFullClassicStructure() {
        let boards = BundledBoards.all()
        XCTAssertGreaterThanOrEqual(boards.count, 2)

        for board in boards {
            XCTAssertEqual(board.singleRound.count, 6, "\(board.title) single round should have 6 categories")
            XCTAssertEqual(board.doubleRound.count, 6, "\(board.title) double round should have 6 categories")
            XCTAssertEqual(board.totalClueCount, 61, "\(board.title) should have 61 total clues")

            let singleDD = board.singleRound.flatMap(\.clues).filter(\.isDailyDouble).count
            let doubleDD = board.doubleRound.flatMap(\.clues).filter(\.isDailyDouble).count
            XCTAssertEqual(singleDD, 1, "\(board.title) should have 1 Daily Double in Single Peril")
            XCTAssertEqual(doubleDD, 2, "\(board.title) should have 2 Daily Doubles in Double Peril")
            XCTAssertFalse(board.finalClue.prompt.isEmpty)
            XCTAssertFalse(board.finalClue.answer.isEmpty)

            // Ensure no leftover draft phrasing in clues
            for clue in board.singleRound.flatMap(\.clues) + board.doubleRound.flatMap(\.clues) {
                XCTAssertFalse(clue.prompt.contains("No—"), "Draft text found in clue: \(clue.prompt)")
            }
        }
    }

    // MARK: - Voice Board Selection Parser (Including Shorthand!)

    func testVoiceClueSelectionParsesNaturalSpeechAndShorthand() {
        let board = BundledBoards.openingNightBoard()
        let parser = VoiceCommandParser()
        let cats = board.singleRound

        let m1 = parser.parseClueLocally(transcript: "World Capitals for 600", categories: cats, lastCategoryIndex: nil)
        XCTAssertEqual(m1?.categoryIndex, 0)
        XCTAssertEqual(m1?.clueIndex, 2) // $600

        let m2 = parser.parseClueLocally(transcript: "I'll take Elementary Science for eight hundred please", categories: cats, lastCategoryIndex: nil)
        XCTAssertEqual(m2?.categoryIndex, 1)
        XCTAssertEqual(m2?.clueIndex, 3) // $800

        let m3 = parser.parseClueLocally(transcript: "Same category for a thousand", categories: cats, lastCategoryIndex: 2)
        XCTAssertEqual(m3?.categoryIndex, 2)
        XCTAssertEqual(m3?.clueIndex, 4) // $1000

        let m4 = parser.parseClueLocally(transcript: "Culinary Delights bottom", categories: cats, lastCategoryIndex: nil)
        XCTAssertEqual(m4?.categoryIndex, 3)
        XCTAssertEqual(m4?.clueIndex, 4)

        // Shorthand: "World Capitals for 6" -> $600
        let m5 = parser.parseClueLocally(transcript: "World Capitals for 6", categories: cats, lastCategoryIndex: nil)
        XCTAssertEqual(m5?.categoryIndex, 0)
        XCTAssertEqual(m5?.clueIndex, 2)

        // Category number + dollar amount: "Category 2 for 400" -> cat index 1, $400
        let m6 = parser.parseClueLocally(transcript: "Category 2 for 400", categories: cats, lastCategoryIndex: nil)
        XCTAssertEqual(m6?.categoryIndex, 1)
        XCTAssertEqual(m6?.clueIndex, 1)
    }

    func testVoiceClueSelectionSkipsUsedTiles() {
        var cats = BundledBoards.openingNightBoard().singleRound
        cats[0].clues[0].isUsed = true
        let parser = VoiceCommandParser()

        let alreadyUsed = parser.parseClueLocally(transcript: "World Capitals for 200", categories: cats, lastCategoryIndex: nil)
        XCTAssertNil(alreadyUsed)

        let openTile = parser.parseClueLocally(transcript: "World Capitals for 400", categories: cats, lastCategoryIndex: nil)
        XCTAssertEqual(openTile?.categoryIndex, 0)
        XCTAssertEqual(openTile?.clueIndex, 1)
    }

    // MARK: - Voice Wager Parser

    func testVoiceWagerParserHandlesClassicPhrasesAndSpokenNumbers() {
        let parser = VoiceCommandParser()

        XCTAssertEqual(parser.parseWagerLocally(transcript: "Let's make it a true Daily Double!", minWager: 5, maxWager: 2400), 2400)
        XCTAssertEqual(parser.parseWagerLocally(transcript: "I'll go all in", minWager: 5, maxWager: 1600), 1600)
        XCTAssertEqual(parser.parseWagerLocally(transcript: "Twelve hundred dollars", minWager: 5, maxWager: 2000), 1200)
        XCTAssertEqual(parser.parseWagerLocally(transcript: "One thousand five hundred", minWager: 5, maxWager: 2000), 1500)
        XCTAssertEqual(parser.parseWagerLocally(transcript: "I wager $850", minWager: 5, maxWager: 2000), 850)
        XCTAssertEqual(parser.parseWagerLocally(transcript: "Five thousand", minWager: 5, maxWager: 1000), 1000) // clamped
        XCTAssertEqual(parser.parseWagerLocally(transcript: "Half", minWager: 5, maxWager: 1000), 500)
    }

    // MARK: - Local Answer Judging & Question Form Rules

    func testJudgeServiceAuthenticQuestionFormRules() {
        let judge = JudgeService()

        let r1 = judge.evaluateLocally(
            expectedAnswer: "Paris",
            acceptableAnswers: [],
            playerName: "Sam",
            playerTranscript: "What is Paris?",
            round: .single,
            strictness: .authentic,
            playerAlreadyUsedWarning: false
        )
        XCTAssertEqual(r1.verdict, .correct)

        let r2 = judge.evaluateLocally(
            expectedAnswer: "Paris",
            acceptableAnswers: [],
            playerName: "Sam",
            playerTranscript: "Paris",
            round: .single,
            strictness: .authentic,
            playerAlreadyUsedWarning: false
        )
        XCTAssertEqual(r2.verdict, .phrasingWarning)

        let r3 = judge.evaluateLocally(
            expectedAnswer: "Paris",
            acceptableAnswers: [],
            playerName: "Sam",
            playerTranscript: "Paris",
            round: .double,
            strictness: .authentic,
            playerAlreadyUsedWarning: false
        )
        XCTAssertEqual(r3.verdict, .incorrect)

        let r4 = judge.evaluateLocally(
            expectedAnswer: "Alan Turing",
            acceptableAnswers: ["Turing"],
            playerName: "Sam",
            playerTranscript: "Who is Turing?",
            round: .double,
            strictness: .strict,
            playerAlreadyUsedWarning: true
        )
        XCTAssertEqual(r4.verdict, .correct)
    }

    // MARK: - Game Engine Flow, Room Reset, Board Control & Daily Double

    @MainActor
    func testGameEngineFlowAndRoomResetHook() {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false

        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil)
        )
        var hostTokenChangedCalls = 0
        engine.onHostTokenChanged = { hostTokenChangedCalls += 1 }

        let p1 = try! engine.registerOrReconnectPlayer(existingId: nil, name: "Alice", colorHex: nil, signatureDataURL: nil).get()
        let p2 = try! engine.registerOrReconnectPlayer(existingId: nil, name: "Bob", colorHex: nil, signatureDataURL: nil).get()

        XCTAssertEqual(engine.players.count, 2)
        XCTAssertEqual(engine.selectingPlayerId, p1.id)

        // Host can transfer board control cleanly
        engine.hostGiveBoardControl(toPlayerId: p2.id)
        XCTAssertEqual(engine.selectingPlayerId, p2.id)

        engine.startGame()
        XCTAssertEqual(engine.phase, .roundIntro)

        engine.skipRoundIntro()
        XCTAssertEqual(engine.phase, .board)

        // Select regular clue (World Capitals $200)
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: p1.id)
        XCTAssertEqual(engine.phase, .clueReading)

        // Early buzz triggers 250ms lockout stat
        engine.handleBuzz(playerId: p2.id)
        XCTAssertEqual(engine.player(id: p2.id)?.stats.earlyBuzzLockouts, 1)

        // Open buzzers & allow p1 to buzz in
        engine.hostForceOpenBuzzers()
        XCTAssertEqual(engine.phase, .buzzersOpen)

        engine.handleBuzz(playerId: p1.id)
        XCTAssertEqual(engine.phase, .playerAnswering)
        XCTAssertEqual(engine.activeClue?.activeBuzzerPlayerId, p1.id)

        // Return to board and hit the Single Peril Daily Double (cat 1, clue 3)
        engine.hostReturnToBoard()
        engine.selectClue(categoryIndex: 1, clueIndex: 3, byPlayerId: p1.id)
        XCTAssertEqual(engine.phase, .dailyDoubleIntro)
        XCTAssertEqual(engine.currentMaxDailyDoubleWager, 1000)

        engine.submitDailyDoubleWager(playerId: p1.id, wager: 1000)
        XCTAssertEqual(engine.activeClue?.effectiveWager, 1000)
        XCTAssertEqual(engine.phase, .clueReading)

        // Reset to lobby and rotating host QR token fires hook cleanly
        let priorToken = engine.hostToken
        engine.resetToLobby(keepPlayers: true)
        XCTAssertEqual(engine.phase, .lobby)
        engine.rotateHostToken()
        XCTAssertNotEqual(engine.hostToken, priorToken)
        XCTAssertEqual(hostTokenChangedCalls, 1)
    }

    // MARK: - WebSocket RFC 6455 Handshake Verification

    func testWebSocketAcceptHashMatchesRFC6455Vector() {
        let accept = ClientConnection.computeWebSocketAccept(key: "dGhlIHNhbXBsZSBub25jZQ==")
        XCTAssertEqual(accept, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    @MainActor
    func testTVBoardViewLaysOutCleanlyAt1080p() {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil)
        )
        engine.joinURL = "https://192.168.1.42:8443"

        let hosting = NSHostingController(rootView: TVBoardView(engine: engine))
        hosting.sizingOptions = []
        hosting.view.frame = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        hosting.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(hosting.view.frame.width, 1920)
        XCTAssertEqual(hosting.view.frame.height, 1080)
    }

    // MARK: - Open Trivia Parsers & Filters

    func testOpenResponseFilterRejectsMultipleChoiceAndTrueFalse() {
        XCTAssertTrue(OpenTriviaService.isPlayableOpenResponse(prompt: "Which planet is closest to the Sun?", answer: "Mercury"))
        XCTAssertFalse(OpenTriviaService.isPlayableOpenResponse(prompt: "Which of the following is NOT a noble gas?", answer: "Oxygen"))
        XCTAssertFalse(OpenTriviaService.isPlayableOpenResponse(prompt: "Which of these rivers flows north?", answer: "Nile"))
        XCTAssertFalse(OpenTriviaService.isPlayableOpenResponse(prompt: "The Earth orbits the Sun.", answer: "True"))
    }

    func testOpenTDBBase64AndTheTriviaAPIParsers() throws {
        // Base64-encoded OpenTDB payload
        let catB64 = Data("Science: Computers".utf8).base64EncodedString()
        let qB64 = Data("What does CPU stand for in computing?".utf8).base64EncodedString()
        let aB64 = Data("Central Processing Unit".utf8).base64EncodedString()
        let diffB64 = Data("easy".utf8).base64EncodedString()
        let openTDBJSON = """
        {"response_code":0,"results":[{"category":"\(catB64)","difficulty":"\(diffB64)","question":"\(qB64)","correct_answer":"\(aB64)"}]}
        """.data(using: .utf8)!

        let parsedTDB = try OpenTriviaService.parseOpenTDBJSON(openTDBJSON)
        XCTAssertEqual(parsedTDB.count, 1)
        XCTAssertEqual(parsedTDB[0].category, "COMPUTERS")
        XCTAssertEqual(parsedTDB[0].answer, "Central Processing Unit")
        XCTAssertEqual(parsedTDB[0].difficultyRank, 1)
        XCTAssertEqual(parsedTDB[0].prompt, "CPU stands for this in computing.")

        // The Trivia API v2 payload
        let triviaAPIJSON = """
        [{"category":"science","correctAnswer":"Mars","question":{"text":"Which planet is known as the Red Planet?"},"difficulty":"easy"},
         {"category":"science","correctAnswer":"Gold","question":{"text":"Which of the following is a precious metal?"},"difficulty":"easy"}]
        """.data(using: .utf8)!
        let parsedV2 = try OpenTriviaService.parseTheTriviaAPIJSON(triviaAPIJSON)
        XCTAssertEqual(parsedV2.count, 1) // Second item filtered out for "Which of the following"
        XCTAssertEqual(parsedV2[0].answer, "Mars")
        XCTAssertEqual(parsedV2[0].prompt, "This planet is known as the Red Planet.")
    }

    func testJeopardyStyleClueConverter() {
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("Which planet is known as the Red Planet?"),
            "This planet is known as the Red Planet."
        )
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("Who painted the Mona Lisa?"),
            "This person painted the Mona Lisa."
        )
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("Who was the first President of the United States?"),
            "This person was the first President of the United States."
        )
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("What is the capital of Brazil?"),
            "This city is the capital of Brazil."
        )
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("What does HTTP stand for?"),
            "HTTP stands for this."
        )
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("Where is Mount Kilimanjaro located?"),
            "Mount Kilimanjaro is located here."
        )
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("In what year was the Declaration of Independence signed?"),
            "The Declaration of Independence was signed in this year."
        )
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("In what year did the Titanic sink?"),
            "This is the year the Titanic sank."
        )
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("Which country did the Statue of Liberty come from?"),
            "The Statue of Liberty came from this country."
        )
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("How many bones are in the human body?"),
            "There are this many bones in the human body."
        )
        XCTAssertEqual(
            OpenTriviaService.toJeopardyClue("How many sides does a hexagon have?"),
            "A hexagon has this many sides."
        )
        // Already declarative Jeopardy clues must stay completely untouched
        let existing = "Named for a Norse thunder god, this fourth day of the week sits between Wednesday and Friday."
        XCTAssertEqual(OpenTriviaService.toJeopardyClue(existing), existing)
    }

    func testOpenTriviaQAAndJeopardyTSVParsers() throws {
        let qaSample = """
        #Q What is the chemical symbol for Iron?
        ^ Fe
        A Fe
        B Ir
        C In

        #Q Who painted the Mona Lisa?
        ^ Leonardo da Vinci
        A Michelangelo
        B Leonardo da Vinci
        """
        let qaItems = OpenTriviaService.parseOpenTriviaQAText(qaSample, categoryTitle: "GENERAL")
        XCTAssertEqual(qaItems.count, 2)
        XCTAssertEqual(qaItems[0].answer, "Fe")
        XCTAssertEqual(qaItems[1].answer, "Leonardo da Vinci")

        // Assemble a full 61-clue board from synthetic open buckets
        var buckets: [String: [OpenClueItem]] = [:]
        for c in 1...13 {
            buckets["CAT \(c)"] = (1...6).map { i in
                OpenClueItem(category: "CAT \(c)", prompt: "Open trivia prompt number \(i) for category \(c).", answer: "Answer \(c)-\(i)", difficultyRank: (i % 3) + 1)
            }
        }
        let board = try OpenTriviaService.assembleBoard(from: buckets, title: "Open Mix", description: "Test", difficulty: "Classic", idPrefix: "test")
        XCTAssertEqual(board.singleRound.count, 6)
        XCTAssertEqual(board.doubleRound.count, 6)
        XCTAssertEqual(board.totalClueCount, 61)
    }

    func testQuestionBankRelevanceAndOfflineBankBoardGeneration() async throws {
        var bank: [BankClue] = []
        let themes = ["SPACE", "HISTORY", "SCIENCE", "MOVIES", "MUSIC", "GEOGRAPHY", "LITERATURE", "SPORTS", "FOOD", "ART", "TECH", "MYTHOLOGY", "NATURE"]
        for cat in themes {
            for i in 1...6 {
                bank.append(BankClue(
                    id: "\(cat.lowercased())-\(i)",
                    source: "TestBank",
                    category: cat,
                    prompt: "Verified trivia fact #\(i) about \(cat.lowercased()) and exploration.",
                    answer: "Verified \(cat) \(i)",
                    difficultyRank: (i % 3) + 1
                ))
            }
        }

        // Theme matching should prioritize SPACE clues near the top
        let candidates = QuestionBankStore.selectCandidates(from: bank, theme: "Space", difficulty: "Classic", limit: 100)
        XCTAssertTrue(candidates.prefix(10).contains(where: { $0.category == "SPACE" }))

        // Offline Bank-Only generation should build a valid 61-clue board with zero LLM config
        let generator = BoardGeneratorService()
        let board = try await generator.generateBoard(
            theme: "Space & Science",
            difficulty: "Classic",
            extraInstructions: "",
            mode: .bankOnly,
            bankCandidates: candidates,
            config: nil
        ) { _ in }
        XCTAssertEqual(board.singleRound.count, 6)
        XCTAssertEqual(board.doubleRound.count, 6)
        XCTAssertEqual(board.totalClueCount, 61)
    }

    @MainActor
    func testAllStudioSoundCuesSynthesizeValidWAV() {
        let engine = SoundEffectsEngine()
        for cue in SoundCue.allCases {
            let wav = engine.synthesizeWAV(for: cue)
            XCTAssertGreaterThan(wav.count, 44, "WAV for \(cue.rawValue) should contain audio samples")
            XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF", "WAV for \(cue.rawValue) must have RIFF header")
        }
    }

    func testCustomBasetenEndpointsAuthAndThinkTagStripping() throws {
        // Baseten Model API base URL -> /chat/completions
        let u1 = try LLMClient.resolveChatCompletionsURL(from: "https://inference.baseten.co/v1")
        XCTAssertEqual(u1.absoluteString, "https://inference.baseten.co/v1/chat/completions")

        // Baseten Dedicated Truss sync endpoint preserved cleanly
        let u2 = try LLMClient.resolveChatCompletionsURL(from: "https://model-abc123.api.baseten.co/environments/production/sync/v1")
        XCTAssertEqual(u2.absoluteString, "https://model-abc123.api.baseten.co/environments/production/sync/v1/chat/completions")

        // Full URL preserved
        let u3 = try LLMClient.resolveChatCompletionsURL(from: "https://inference.baseten.co/v1/chat/completions")
        XCTAssertEqual(u3.absoluteString, "https://inference.baseten.co/v1/chat/completions")

        // Custom STT URL normalization
        let sttURL = try STTService.resolveTranscriptionURL(from: "https://model-wsp.api.baseten.co/environments/production/sync/v1")
        XCTAssertEqual(sttURL.absoluteString, "https://model-wsp.api.baseten.co/environments/production/sync/v1/audio/transcriptions")

        // Auth header styles (Bearer vs Baseten Truss Api-Key)
        var req = URLRequest(url: u2)
        CustomAuthHeaderStyle.apiKey.apply(key: "bt_secret", to: &req)
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Api-Key bt_secret")

        // Reasoning model <think>...</think> stripping
        let raw = "<think>Checking Paris...</think>\n```json\n{\"verdict\":\"correct\"}\n```"
        XCTAssertEqual(LLMClient.extractJSON(from: raw), "{\"verdict\":\"correct\"}")

        // Gemini thinking parts (`thought: true`) must be skipped so visible JSON parses cleanly
        let geminiThinkingPayload = """
        {
          "candidates": [{
            "finishReason": "STOP",
            "content": {
              "role": "model",
              "parts": [
                {"thought": true, "text": "The user sent Ping; I should reply with JSON."},
                {"text": "{\\"ok\\": true, \\"message\\": \\"Ready for Peril!\\"}"}
              ]
            }
          }]
        }
        """.data(using: .utf8)!
        let parsedGemini = try LLMClient.parseGeminiText(data: geminiThinkingPayload)
        XCTAssertEqual(parsedGemini, "{\"ok\": true, \"message\": \"Ready for Peril!\"}")

        // Gemini MAX_TOKENS with missing parts surfaces clear finishReason diagnostic
        let starvedPayload = """
        {"candidates":[{"finishReason":"MAX_TOKENS","content":{"role":"model"}}]}
        """.data(using: .utf8)!
        XCTAssertThrowsError(try LLMClient.parseGeminiText(data: starvedPayload)) { err in
            XCTAssertTrue(err.localizedDescription.contains("MAX_TOKENS"))
        }
    }

    // MARK: - Pre-Translated Offline Bank & Lazy Generative Caching

    @MainActor
    func testBundledOfflineBankLoadsPreTranslatedCluesAndDealsNonRepeatingBoards() throws {
        let bankURL = try XCTUnwrap(QuestionBankStore.bundledBankURL(),
                                   "bundled_trivia_bank.json should be bundled as a module resource")
        let data = try Data(contentsOf: bankURL)
        let clues = try JSONDecoder().decode([BankClue].self, from: data)
        XCTAssertGreaterThan(clues.count, 5000, "Pre-translated offline bank should contain 5,000+ clues")
        XCTAssertTrue(clues.allSatisfy { !$0.prompt.contains("?") }, "All offline bank clues should be Jeopardy declarative statements")

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("peril-bank-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let settings = SettingsStore(persistToDisk: false)
        let bankStore = QuestionBankStore(settings: settings, storageDirectory: tmpDir)
        XCTAssertGreaterThan(bankStore.totalCount, 5000)

        let deal1 = try bankStore.dealFreshOfflineBoard()
        XCTAssertEqual(deal1.board.totalClueCount, 61)
        XCTAssertEqual(deal1.dealtIds.count, 61)

        let deal2 = try bankStore.dealFreshOfflineBoard()
        XCTAssertEqual(deal2.board.totalClueCount, 61)
        XCTAssertTrue(Set(deal1.dealtIds).isDisjoint(with: Set(deal2.dealtIds)), "Consecutive offline deals should not repeat clues")
    }

    func testLazyTTSAndGenerativeCachesPersistAcrossRestarts() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("peril-cache-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        // 1. TTS cache key matches normalized whitespace and differs per host voice
        let voiceA = TTSConfig(apiKey: "test", voiceId: "voiceA", modelId: "eleven_flash_v2_5", stability: 0.58, similarityBoost: 0.78, style: 0.25, cacheDirectory: tmpDir)
        let voiceB = TTSConfig(apiKey: "test", voiceId: "voiceB", modelId: "eleven_flash_v2_5", stability: 0.58, similarityBoost: 0.78, style: 0.25, cacheDirectory: tmpDir)

        XCTAssertEqual(
            ElevenLabsService.cacheHash(text: "This planet is known as the Red Planet.", config: voiceA),
            ElevenLabsService.cacheHash(text: "  This planet is known as   the Red Planet. \n", config: voiceA)
        )
        XCTAssertNotEqual(
            ElevenLabsService.cacheHash(text: "This planet is known as the Red Planet.", config: voiceA),
            ElevenLabsService.cacheHash(text: "This planet is known as the Red Planet.", config: voiceB)
        )

        // Write fake cached MP3 clip and verify cache lookup + stats + clear
        let clipURL = ElevenLabsService.cacheURL(for: "This planet is known as the Red Planet.", config: voiceA)
        try Data(repeating: 0xAB, count: 512).write(to: clipURL)
        XCTAssertTrue(ElevenLabsService.hasCachedAudio(for: "This planet is known as the Red Planet.", config: voiceA))
        XCTAssertEqual(ElevenLabsService.cacheStats(in: tmpDir).clipCount, 1)
        ElevenLabsService.clearCache(in: tmpDir)
        XCTAssertEqual(ElevenLabsService.cacheStats(in: tmpDir).clipCount, 0)

        // 2. Persistent GenerativeCache personalizes cached judge verdicts across players & reloads from disk
        let cache1 = GenerativeCache(directory: tmpDir)
        let jKey = cache1.judgeKey(
            provider: .gemini,
            model: "gemini-helium",
            cluePrompt: "This city is the capital of France.",
            expectedAnswer: "Paris",
            acceptableAnswers: [],
            playerTranscript: "What is Paris?",
            round: .single,
            strictness: .authentic,
            playerAlreadyUsedWarning: false
        )
        let original = JudgeResult(
            verdict: .correct,
            confidence: 0.99,
            hostResponse: "Paris it is, Alice. Your board.",
            reasoning: "Exact match.",
            transcript: "What is Paris?",
            usedFallback: false
        )
        cache1.storeJudge(key: jKey, result: original, playerName: "Alice")
        cache1.storePolishedClue(rawKey: "Which planet is red?", polishedPrompt: "This rusty fourth planet from the Sun is known as the Red Planet.")

        // Simulate app restart by loading a fresh GenerativeCache pointing at the same folder
        let cache2 = GenerativeCache(directory: tmpDir)
        let hit = cache2.lookupJudge(key: jKey, playerName: "Bob", transcript: "What is Paris?")
        XCTAssertEqual(hit?.verdict, .correct)
        XCTAssertEqual(hit?.hostResponse, "Paris it is, Bob. Your board.")
        XCTAssertEqual(
            cache2.lookupPolishedClue(rawKey: "Which planet is red?"),
            "This rusty fourth planet from the Sun is known as the Red Planet."
        )
    }

    func testTLSIdentityLoadsInMemoryWithoutKeychain() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("peril-tls-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let bundle = TLSManager.loadOrCreateTLSIdentity(directory: tmpDir, lanIP: "127.0.0.1")
        XCTAssertNotNil(bundle, "Self-signed TLS identity should load cleanly into memory")
        XCTAssertEqual(bundle?.ipAddress, "127.0.0.1")
    }

    func testHostPersonasFastJudgingAndStudioAudioPackSpecs() async throws {
        // 1. Every persona preset produces distinct cache signatures and introduces itself by name
        let pirate = HostProfile(name: "Captain Blackbeard", preset: .pirate, background: HostPersonaPreset.pirate.defaultBackground, personality: HostPersonaPreset.pirate.defaultPersonality, introEnabled: true)
        let ghost = HostProfile(name: "Lady Eleanor", preset: .ghost, background: HostPersonaPreset.ghost.defaultBackground, personality: HostPersonaPreset.ghost.defaultPersonality, introEnabled: true)
        let rhymer = HostProfile(name: "Evelyn Verse", preset: .rhyming, background: HostPersonaPreset.rhyming.defaultBackground, personality: HostPersonaPreset.rhyming.defaultPersonality, introEnabled: true)

        XCTAssertTrue(pirate.fallbackIntro(boardTitle: "Classic").contains("Captain Blackbeard"))
        XCTAssertTrue(ghost.fallbackIntro(boardTitle: "Classic").contains("Lady Eleanor"))
        XCTAssertTrue(rhymer.fallbackIntro(boardTitle: "Classic").contains("Evelyn Verse"))
        XCTAssertNotEqual(pirate.cacheSignature, ghost.cacheSignature)

        // 2. Instant exact-match fast judging resolves immediately in character without calling any external LLM
        let judge = JudgeService()
        let fastResult = await judge.evaluateAnswer(
            category: "WORLD CAPITALS",
            cluePrompt: "This city is the capital of France.",
            expectedAnswer: "Paris",
            acceptableAnswers: [],
            playerName: "Sam",
            playerTranscript: "What is Paris?",
            round: .single,
            strictness: .authentic,
            playerAlreadyUsedWarning: false,
            hostProfile: pirate,
            fastExactMatchEnabled: true,
            llmConfig: nil
        )
        XCTAssertEqual(fastResult.verdict, .correct)
        XCTAssertEqual(fastResult.reasoning, "Instant exact match.")
        XCTAssertTrue(fastResult.hostResponse.contains("Sam"))

        // 3. StudioAudioGenerator covers all 11 Jeopardy SFX + music tracks and caches cleanly
        XCTAssertEqual(StudioAudioGenerator.studioPackSpecs.count, 11)
        XCTAssertEqual(StudioAudioGenerator.studioPackSpecs.filter(\.isMusic).count, 2)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("peril-sfx-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        XCTAssertFalse(StudioAudioGenerator.hasCachedCustomAudio(for: .dailyDouble, in: tmpDir))
        try Data([0x01, 0x02]).write(to: StudioAudioGenerator.cachedFileURL(for: .dailyDouble, in: tmpDir))
        XCTAssertTrue(StudioAudioGenerator.hasCachedCustomAudio(for: .dailyDouble, in: tmpDir))
        StudioAudioGenerator.removeCustomAudio(for: .dailyDouble, in: tmpDir)
        XCTAssertFalse(StudioAudioGenerator.hasCachedCustomAudio(for: .dailyDouble, in: tmpDir))
    }

    func testWordplayCategoryRuleIntroductions() {
        // Explicit bundled category ("PER"-FECT WORDS)
        let board = BundledBoards.openingNightBoard()
        let perCat = board.singleRound[5]
        XCTAssertTrue(perCat.spokenIntroduction.contains("P, E, R"))

        // Auto-inferred quoted-letter category (contains vs starts with)
        let catWords = TriviaCategory(
            title: "\"CAT\" WALK",
            clues: [
                Clue(value: 200, prompt: "A list of items.", answer: "Catalog"),
                Clue(value: 400, prompt: "A medieval siege engine.", answer: "Catapult"),
                Clue(value: 600, prompt: "A sudden disaster.", answer: "Catastrophe"),
                Clue(value: 800, prompt: "An underground burial chamber.", answer: "Catacomb"),
                Clue(value: 1000, prompt: "A school of fish or quick jump.", answer: "Category")
            ]
        )
        XCTAssertEqual(catWords.resolvedRuleNote, "Each correct response begins with the letters C, A, T.")

        let containsCat = TriviaCategory(
            title: "HIDDEN \"ANT\"",
            clues: [
                Clue(value: 200, prompt: "A large black cat.", answer: "Panther"),
                Clue(value: 400, prompt: "A national song.", answer: "Anthem"),
                Clue(value: 600, prompt: "A very large mammal.", answer: "Elephant")
            ]
        )
        XCTAssertEqual(containsCat.resolvedRuleNote, "Each correct response contains the letters A, N, T.")

        let endsCat = TriviaCategory(
            title: "\"ANT\" FINISH",
            clues: [
                Clue(value: 200, prompt: "A very large mammal.", answer: "Elephant"),
                Clue(value: 400, prompt: "A leafy green.", answer: "Plant"),
                Clue(value: 600, prompt: "A huge person.", answer: "Giant")
            ]
        )
        XCTAssertEqual(endsCat.resolvedRuleNote, "Each correct response ends with the letters A, N, T.")

        let beforeAfter = TriviaCategory(title: "BEFORE & AFTER", clues: [])
        XCTAssertNotNil(beforeAfter.resolvedRuleNote)

        let fourLetters = TriviaCategory(title: "4-LETTER WORDS", clues: [])
        XCTAssertEqual(fourLetters.resolvedRuleNote, "Every correct response is a 4-letter word.")

        // Standard categories stay clean with no redundant note
        let normal = TriviaCategory(title: "WORLD CAPITALS", clues: [])
        XCTAssertNil(normal.resolvedRuleNote)
        XCTAssertEqual(normal.spokenIntroduction, "WORLD CAPITALS")
    }

    func testNativeOllamaAndLMStudioLocalProviders() throws {
        // Both local providers work with ZERO API key
        let ollamaCfg = LLMConfig(provider: .ollama, apiKey: "", model: "llama3.2", customBaseURL: "http://127.0.0.1:11434")
        let lmCfg = LLMConfig(provider: .lmStudio, apiKey: "", model: "local-model", customBaseURL: "http://127.0.0.1:1234/v1")
        XCTAssertTrue(ollamaCfg.isConfigured)
        XCTAssertTrue(lmCfg.isConfigured)
        XCTAssertTrue(LLMProviderKind.ollama.isLocal)
        XCTAssertTrue(LLMProviderKind.lmStudio.isLocal)
        XCTAssertFalse(LLMProviderKind.gemini.isLocal)

        // Endpoint URL normalization (with and without http:// or /v1)
        XCTAssertEqual(try LLMClient.resolveChatCompletionsURL(from: "127.0.0.1:11434").absoluteString, "http://127.0.0.1:11434/v1/chat/completions")
        XCTAssertEqual(try LLMClient.resolveOllamaTagsURL(from: "http://127.0.0.1:11434/v1").absoluteString, "http://127.0.0.1:11434/api/tags")
        XCTAssertEqual(try LLMClient.resolveChatCompletionsURL(from: "http://127.0.0.1:1234/v1").absoluteString, "http://127.0.0.1:1234/v1/chat/completions")
        XCTAssertEqual(try LLMClient.resolveModelsURL(from: "http://127.0.0.1:1234/v1").absoluteString, "http://127.0.0.1:1234/v1/models")

        // Hardware-aware Qwen 4 / Qwen local defaults across Mac memory tiers
        XCTAssertEqual(LocalModelRecommender.recommendedDefault(for: .ollama, memoryGB: 64).modelId, "qwen4:35b-a3b")
        XCTAssertEqual(LocalModelRecommender.recommendedDefault(for: .lmStudio, memoryGB: 48).modelId, "qwen/qwen4-35b-a3b")
        XCTAssertEqual(LocalModelRecommender.recommendedDefault(for: .ollama, memoryGB: 192).modelId, "qwen4:35b-a3b-bf16")
        XCTAssertEqual(LocalModelRecommender.recommendedDefault(for: .ollama, memoryGB: 36).modelId, "qwen3.8:27b")
        XCTAssertEqual(LocalModelRecommender.recommendedDefault(for: .ollama, memoryGB: 24).modelId, "qwen3.5:14b")
        XCTAssertEqual(LocalModelRecommender.recommendedDefault(for: .ollama, memoryGB: 16).modelId, "qwen3.5:9b")
        XCTAssertEqual(LocalModelRecommender.recommendedDefault(for: .ollama, memoryGB: 8).modelId, "qwen3.5:4b")

        // Installed model selector picks the best Qwen 4 that fits RAM (skipping BF16 on 64 GB, picking Q4 instead; or smaller Qwen on 16 GB)
        let installed = ["llama3.2:latest", "qwen3.5:9b", "qwen4:35b-a3b", "qwen4:35b-a3b-bf16"]
        XCTAssertEqual(LocalModelRecommender.selectBestInstalled(from: installed, memoryGB: 64), "qwen4:35b-a3b")
        XCTAssertEqual(LocalModelRecommender.selectBestInstalled(from: installed, memoryGB: 192), "qwen4:35b-a3b-bf16")
        XCTAssertEqual(LocalModelRecommender.selectBestInstalled(from: installed, memoryGB: 16), "qwen3.5:9b")
        // Future smaller Qwen 4 release (e.g. qwen4:9b) automatically wins on 16 GB Macs!
        XCTAssertEqual(LocalModelRecommender.selectBestInstalled(from: installed + ["qwen4:9b"], memoryGB: 16), "qwen4:9b")
    }

    @MainActor
    func testLiveStreamingTranscriptAndMatchContextStreakGuard() throws {
        // 1. ClientMessage decodes live_transcript payload cleanly
        let json = #"{"type":"live_transcript","playerId":"p1","text":"What is Paris","mode":"answer"}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ClientMessage.self, from: json)
        XCTAssertEqual(decoded.type, "live_transcript")
        XCTAssertEqual(decoded.text, "What is Paris")
        XCTAssertEqual(decoded.mode, "answer")

        // 2. GameEngine streams live captions only for the active player in .board and .playerAnswering
        let engine = GameEngine(settings: SettingsStore(persistToDisk: false), initialBoard: BundledBoards.openingNightBoard())
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Alice", colorHex: nil, signatureDataURL: nil).get()
        let p2 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Bob", colorHex: nil, signatureDataURL: nil).get()
        engine.startGame()
        engine.skipRoundIntro()
        engine.hostGiveBoardControl(toPlayerId: p1.id)

        engine.handleLiveTranscript(playerId: p2.id, text: "Ignored non-selector", mode: "board_pick")
        XCTAssertFalse(engine.hostBannerText?.contains("Ignored") == true)

        engine.handleLiveTranscript(playerId: p1.id, text: "World Capitals for 200", mode: "board_pick")
        var selectorSnapshot = engine.makePublicSnapshot()
        XCTAssertFalse(selectorSnapshot.hostBannerText?.contains("World Capitals for 200") == true)
        XCTAssertNil(selectorSnapshot.privateVoiceTranscript)
        engine.applyPrivateCaptions(to: &selectorSnapshot, for: p1.id)
        XCTAssertEqual(selectorSnapshot.privateVoiceTranscript, "World Capitals for 200")

        // Pick a non-DD clue, open buzzers, buzz in as p1, and stream answer live
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: p1.id)
        if engine.phase == .dailyDoubleIntro || engine.phase == .dailyDoubleWager {
            engine.submitDailyDoubleWager(playerId: p1.id, wager: 200)
        }
        engine.hostForceOpenBuzzers()
        if engine.phase == .buzzersOpen {
            engine.handleBuzz(playerId: p1.id)
        }
        XCTAssertEqual(engine.phase, .playerAnswering)

        engine.handleLiveTranscript(playerId: p2.id, text: "Wrong speaker", mode: "answer")
        XCTAssertNil(engine.activeClue?.liveTranscript)

        engine.handleLiveTranscript(playerId: p1.id, text: "What is   Paris", mode: "answer")
        XCTAssertEqual(engine.activeClue?.liveTranscript, "What is Paris")
        var bystanderSnapshot = engine.makePublicSnapshot()
        engine.applyPrivateCaptions(to: &bystanderSnapshot, for: p2.id)
        XCTAssertNil(bystanderSnapshot.activeClue?.liveTranscript)
        var answeringSnapshot = engine.makePublicSnapshot()
        engine.applyPrivateCaptions(to: &answeringSnapshot, for: p1.id)
        XCTAssertEqual(answeringSnapshot.activeClue?.liveTranscript, "What is Paris")

        // 3. JudgeMatchContext dynamic match flag only triggers on real 2+ prior streak (3+ in a row) or lead/category event
        XCTAssertFalse(JudgeMatchContext(currentStreak: 0).hasDynamicMatchNote)
        XCTAssertFalse(JudgeMatchContext(currentStreak: 1).hasDynamicMatchNote)
        XCTAssertTrue(JudgeMatchContext(currentStreak: 2).hasDynamicMatchNote)
        XCTAssertTrue(JudgeMatchContext(takesLeadIfCorrect: true).hasDynamicMatchNote)

        // 4. Apple Speech N-best candidate disambiguation favors proper-noun hint when acoustically present
        XCTAssertEqual(
            STTService.pickBestCandidate(["who is talking", "who is Toto"], hintPhrases: ["FILM DOGS", "Toto", "Who is"]),
            "who is Toto"
        )
        XCTAssertEqual(
            STTService.pickBestCandidate(["who is Lassie", "who is Scooby"], hintPhrases: ["FILM DOGS", "Toto", "Who is"]),
            "who is Lassie"
        )

        // 5. Hybrid board candidate partitioning assigns 100% disjoint source categories & unique answers to Single vs Double Peril
        let multiCatBank: [BankClue] = (0..<12).flatMap { catIdx in
            (0..<8).map { qIdx in
                BankClue(
                    id: "c\(catIdx)-\(qIdx)",
                    source: "Test",
                    category: "CATEGORY \(catIdx)",
                    prompt: "Fact \(qIdx) in category \(catIdx).",
                    answer: "Ans \(catIdx)-\(qIdx)"
                )
            }
        } + [
            // Deliberate duplicate answer across categories ("The Paris" / "Paris") should be deduplicated
            BankClue(id: "dup1", source: "Test", category: "CATEGORY 0", prompt: "City of Light.", answer: "Paris"),
            BankClue(id: "dup2", source: "Test", category: "CATEGORY 6", prompt: "Capital of France.", answer: "The Paris")
        ]
        let (singlePool, doublePool) = BoardGeneratorService.partitionCandidatesByCategory(multiCatBank)
        let singleCats = Set(singlePool.map(\.category))
        let doubleCats = Set(doublePool.map(\.category))
        XCTAssertEqual(singleCats.count, 6)
        XCTAssertEqual(doubleCats.count, 6)
        XCTAssertTrue(singleCats.isDisjoint(with: doubleCats), "Single & Double Peril candidate pools must have disjoint categories")
        let allPoolAnswerKeys = (singlePool + doublePool).map { OpenTriviaService.normalizedAnswerKey($0.answer) }
        XCTAssertEqual(allPoolAnswerKeys.count, Set(allPoolAnswerKeys).count, "No duplicate canonical answers should exist across Single & Double pools")

        // 6. Assembled 61-clue board guarantees 61 completely unique canonical answers
        let dupBuckets: [String: [OpenClueItem]] = Dictionary(uniqueKeysWithValues: (0..<12).map { catIdx in
            let items = (0..<7).map { qIdx in
                OpenClueItem(
                    category: "CAT \(catIdx)",
                    prompt: "Unique clue \(catIdx)-\(qIdx).",
                    answer: qIdx == 0 ? "Paris" : "UniqueAns \(catIdx)-\(qIdx)"
                )
            }
            return ("CAT \(catIdx)", items)
        })
        let assembled = try OpenTriviaService.assembleBoard(from: dupBuckets, title: "NoDup", description: "Test", difficulty: "Classic", idPrefix: "nd")
        let all61Keys = (assembled.singleRound + assembled.doubleRound).flatMap(\.clues).map { OpenTriviaService.normalizedAnswerKey($0.answer) }
            + [OpenTriviaService.normalizedAnswerKey(assembled.finalClue.answer)]
        XCTAssertEqual(all61Keys.count, 61)
        XCTAssertEqual(Set(all61Keys).count, 61, "All 61 clues on an assembled board must have unique canonical answers")
    }

    @MainActor
    func testFinalPerilRevealHidesAnswerUntilSolvedOrAllRevealed() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .gemini
        settings.geminiAPIKey = "" // use instant local judge for deterministic test
        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil)
        )
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Alice", colorHex: nil, signatureDataURL: nil).get()
        let p2 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Bob", colorHex: nil, signatureDataURL: nil).get()
        engine.hostAdjustScore(playerId: p1.id, delta: 1000)
        engine.hostAdjustScore(playerId: p2.id, delta: 2000)

        engine.beginFinalPeril()
        XCTAssertEqual(engine.phase, .finalCategoryWager)
        engine.submitFinalWager(playerId: p1.id, wager: 500)
        engine.submitFinalWager(playerId: p2.id, wager: 1000)
        XCTAssertEqual(engine.phase, .finalClueAnswering)

        // Both players submit wrong answers -> triggers finishFinalPerilAnswering()!
        engine.submitFinalResponse(playerId: p1.id, audioData: nil, mimeType: nil, textAnswer: "What is Mars?")
        engine.submitFinalResponse(playerId: p2.id, audioData: nil, mimeType: nil, textAnswer: "What is Venus?")

        // Wait briefly for concurrent local judging to finish (before the 900ms auto-reveal of p1)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(engine.phase, .finalReveal)
        // Before revealing anyone: answer MUST NOT be spoiled!
        XCTAssertNil(engine.makePublicSnapshot().finalState?.revealedAnswer)

        // Stage A — Reveal Alice's ANSWER first (lowest score, wrong):
        // wager MUST remain hidden, score MUST remain unchanged ($1000), and canonical answer MUST NOT be spoiled!
        engine.revealNextFinalPlayer()
        XCTAssertEqual(engine.finalContext?.currentRevealIndex, 0)
        XCTAssertTrue(engine.isAwaitingFinalWagerReveal)
        XCTAssertEqual(engine.player(id: p1.id)?.score, 1000, "Score must stay unchanged until wager is revealed")
        let aliceSnapA = engine.makePublicSnapshot().finalState
        XCTAssertNil(aliceSnapA?.revealedAnswer)
        let aliceSubA = aliceSnapA?.revealedSubmissions.first(where: { $0.playerId == p1.id })
        XCTAssertEqual(aliceSubA?.isRevealed, true)
        XCTAssertEqual(aliceSubA?.isWagerRevealed, false)
        XCTAssertNil(aliceSubA?.wager, "Public snapshot must redact wager until Stage B")

        // Stage B — Reveal Alice's WAGER now ($500): score drops from $1000 to $500!
        engine.revealNextFinalPlayer()
        XCTAssertEqual(engine.finalContext?.currentRevealIndex, 0)
        XCTAssertFalse(engine.isAwaitingFinalWagerReveal)
        XCTAssertEqual(engine.player(id: p1.id)?.score, 500)
        let aliceSnapB = engine.makePublicSnapshot().finalState
        XCTAssertNil(aliceSnapB?.revealedAnswer)
        let aliceSubB = aliceSnapB?.revealedSubmissions.first(where: { $0.playerId == p1.id })
        XCTAssertEqual(aliceSubB?.isWagerRevealed, true)
        XCTAssertEqual(aliceSubB?.wager, 500)

        // Stage A — Reveal Bob's ANSWER first (higher score, wrong): score still $2000 & wager redacted!
        engine.revealNextFinalPlayer()
        XCTAssertEqual(engine.finalContext?.currentRevealIndex, 1)
        XCTAssertTrue(engine.isAwaitingFinalWagerReveal)
        XCTAssertEqual(engine.player(id: p2.id)?.score, 2000)
        XCTAssertNil(engine.makePublicSnapshot().finalState?.revealedSubmissions.first(where: { $0.playerId == p2.id })?.wager)
        XCTAssertNil(engine.makePublicSnapshot().finalState?.revealedAnswer)

        // Stage B — Reveal Bob's WAGER ($1000): score drops to $1000, still waiting for canonical answer beat
        engine.revealNextFinalPlayer()
        XCTAssertEqual(engine.finalContext?.currentRevealIndex, 1)
        XCTAssertFalse(engine.isAwaitingFinalWagerReveal)
        XCTAssertEqual(engine.player(id: p2.id)?.score, 1000)
        XCTAssertNil(engine.makePublicSnapshot().finalState?.revealedAnswer)

        // Next step reveals canonical answer (since nobody got it right), then final step finishes game!
        engine.revealNextFinalPlayer()
        XCTAssertEqual(engine.finalContext?.isAnswerRevealed, true)
        XCTAssertNotNil(engine.makePublicSnapshot().finalState?.revealedAnswer)

        engine.revealNextFinalPlayer()
        XCTAssertEqual(engine.phase, .gameOver)

        // Web TV & Host Remote include two-stage wager reveal UI
        XCTAssertTrue(WebAssets.tvBoardHTML().contains("isWagerRevealed"))
        XCTAssertTrue(WebAssets.hostRemoteHTML().contains("Reveal Wager"))
    }

    func testPhotoAndMusicalClueMediaAndTrulyRandomSelection() async throws {
        // 1. Note-to-frequency & offline studio melody WAV synthesis
        let a4 = try XCTUnwrap(ClueMediaService.noteFrequency("A4"))
        XCTAssertEqual(a4, 440.0, accuracy: 0.01)

        let wav = ClueMediaService.synthesizeMelodyWAV(
            notes: "G4:0.2,G4:0.2,G4:0.2,Eb4:0.85,R:0.15",
            instrument: "strings"
        )
        XCTAssertGreaterThan(wav.count, 44_100, "Melody WAV should contain >0.5s of 44.1kHz PCM audio")
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")

        // 2. Bundled boards include Photo and Musical clues, and ClueMediaService caches musical clues offline
        let b1 = BundledBoards.openingNightBoard()
        let b2 = BundledBoards.championsNightBoard()
        let allClues = (b1.singleRound + b1.doubleRound + b2.singleRound + b2.doubleRound).flatMap(\.clues)
        let photoClues = allClues.filter { $0.media?.kind == .photo }
        let audioClues = allClues.filter { $0.media?.kind == .audio }
        XCTAssertGreaterThanOrEqual(photoClues.count, 8)
        XCTAssertGreaterThanOrEqual(audioClues.count, 2)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("peril-media-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let mediaService = ClueMediaService(cacheDirectory: tmpDir)
        let resolvedAudio = await mediaService.resolve(media: try XCTUnwrap(audioClues.first?.media), elevenLabsAPIKey: "")
        XCTAssertNotNil(resolvedAudio)
        XCTAssertEqual(resolvedAudio?.kind, .audio)
        XCTAssertNotNil(mediaService.cachedData(for: try XCTUnwrap(resolvedAudio?.filename)))

        // 3. Truly Random selection pulls across many categories with unique canonical answers
        let bank: [BankClue] = (0..<18).flatMap { c in
            (0..<10).map { q in
                BankClue(id: "r-\(c)-\(q)", source: "Test", category: "TOPIC \(c)", prompt: "Clue \(c)-\(q).", answer: "Answer \(c)-\(q)")
            }
        }
        let randomPick = QuestionBankStore.selectCandidates(from: bank, theme: "", difficulty: "Classic", limit: 150, trulyRandom: true)
        XCTAssertEqual(randomPick.count, 150)
        XCTAssertGreaterThanOrEqual(Set(randomPick.map(\.category)).count, 13)
        let ansKeys = randomPick.map { OpenTriviaService.normalizedAnswerKey($0.answer) }
        XCTAssertEqual(ansKeys.count, Set(ansKeys).count)

        // 4. Classic Category Archetype Blueprint produces 6+6 disjoint archetypes with wordplay & multimedia slots
        XCTAssertGreaterThanOrEqual(ClassicCategoryArchetypes.all.count, 50)
        let bp = ClassicCategoryArchetypes.sampleEpisodeBlueprint()
        XCTAssertEqual(bp.singleRound.count, 6)
        XCTAssertEqual(bp.doubleRound.count, 6)
        XCTAssertTrue(Set(bp.singleRound).isDisjoint(with: Set(bp.doubleRound)))
        XCTAssertTrue(bp.singleRound.contains(where: { $0.bucket == .wordplay }))
        XCTAssertTrue(bp.doubleRound.contains(where: { $0.bucket == .wordplay }))
        XCTAssertTrue(bp.singleRound.contains(where: { $0.prefersMediaKind == .photo }))
        XCTAssertTrue(bp.doubleRound.contains(where: { $0.prefersMediaKind == .audio }))

        // 5. Additional classic wordplay rule notes auto-detect cleanly
        XCTAssertNotNil(TriviaCategory(title: "PALINDROMES", clues: []).resolvedRuleNote)
        XCTAssertNotNil(TriviaCategory(title: "DOUBLE LETTERS", clues: []).resolvedRuleNote)
        XCTAssertNotNil(TriviaCategory(title: "COMMON BONDS", clues: []).resolvedRuleNote)
        XCTAssertNotNil(TriviaCategory(title: "INITIALS", clues: []).resolvedRuleNote)
        XCTAssertNotNil(TriviaCategory(title: "NUMBER, PLEASE", clues: []).resolvedRuleNote)
    }

    @MainActor
    func testHostRetryLastAnswerRestoresScoreAndReopensMic() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .gemini
        settings.geminiAPIKey = ""
        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil)
        )
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Mom", colorHex: nil, signatureDataURL: nil).get()

        engine.startGame()
        engine.skipRoundIntro()
        engine.hostAdjustScore(playerId: p1.id, delta: 1000)
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: p1.id)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: p1.id)
        XCTAssertEqual(engine.phase, .playerAnswering)

        // Simulate empty / missed-mic submission docking $200
        engine.evaluatePlayerResponse(playerId: p1.id, audioData: nil, mimeType: nil, textAnswer: "")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(engine.player(id: p1.id)?.score, 800)

        // Host clicks "Try Again": score returns to $1,000 and Mom's mic reopens with a fresh timer!
        engine.hostRetryLastAnswer()
        XCTAssertEqual(engine.player(id: p1.id)?.score, 1000)
        XCTAssertEqual(engine.phase, .playerAnswering)
        XCTAssertEqual(engine.activeClue?.activeBuzzerPlayerId, p1.id)
        XCTAssertFalse(engine.activeClue?.attemptedPlayerIds.contains(p1.id) == true)
    }

    @MainActor
    func testLastClueInRoundAutoIntroducesAndStarts() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .gemini
        settings.geminiAPIKey = ""

        let clue1 = Clue(value: 200, prompt: "This planet is closest to the Sun.", answer: "Mercury")
        let clue2 = Clue(value: 400, prompt: "This capital city sits on the Seine.", answer: "Paris")
        let miniBoard = GameBoard(
            title: "Mini Finale Board",
            description: "Two-clue test board",
            singleRound: [TriviaCategory(title: "QUICK TEST", clues: [clue1, clue2])],
            doubleRound: [TriviaCategory(title: "DOUBLE TEST", clues: [Clue(value: 400, prompt: "H2O", answer: "Water")])],
            finalClue: FinalClue(category: "FINAL", prompt: "2+2", answer: "4")
        )

        let engine = GameEngine(settings: settings, initialBoard: miniBoard)
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Alex", colorHex: nil, signatureDataURL: nil).get()

        engine.startGame()
        engine.skipRoundIntro()
        XCTAssertEqual(engine.phase, .board)

        // Play the first of 2 clues, then return to board — only 1 clue remains!
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: p1.id)
        engine.hostReturnToBoard()

        // Immediately highlights the sole remaining clue and sets the last-clue banner
        XCTAssertEqual(engine.highlightedCategoryIndex, 0)
        XCTAssertEqual(engine.highlightedClueIndex, 1)
        XCTAssertTrue(engine.hostBannerText?.contains("Last clue") == true)

        // Automatically launches into reading the last clue without needing any player tap or voice pick!
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(engine.phase == .clueReading || engine.phase == .buzzersOpen)
        XCTAssertEqual(engine.activeClue?.clue.answer, "Paris")
    }

    @MainActor
    func testHostCommentsWhenPlayerComesOutOfNegatives() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .gemini
        settings.geminiAPIKey = ""

        let board = BundledBoards.openingNightBoard()
        let engine = GameEngine(settings: settings, initialBoard: board)
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Sam", colorHex: nil, signatureDataURL: nil).get()

        engine.startGame()
        engine.skipRoundIntro()

        // Case 1: -$200 -> +$200 on a $400 clue => comments on coming out of the red!
        engine.hostAdjustScore(playerId: p1.id, delta: -200)
        let c400 = board.singleRound[0].clues[1] // $400
        engine.selectClue(categoryIndex: 0, clueIndex: 1, byPlayerId: p1.id)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: p1.id)
        engine.evaluatePlayerResponse(playerId: p1.id, audioData: nil, mimeType: nil, textAnswer: "What is \(c400.answer)?")
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(engine.player(id: p1.id)?.score, 200)
        let response1 = (engine.activeClue?.lastJudgeResult?.hostResponse ?? "").lowercased()
        XCTAssertTrue(response1.contains("red") || response1.contains("black") || response1.contains("even"), "Expected out-of-negatives commentary, got: \(response1)")

        // Case 2: -$400 -> $0 => comments on getting out of the red / back to even!
        engine.hostReturnToBoard()
        engine.hostAdjustScore(playerId: p1.id, delta: -600) // now -$400
        let c400b = board.singleRound[1].clues[1] // $400
        engine.selectClue(categoryIndex: 1, clueIndex: 1, byPlayerId: p1.id)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: p1.id)
        engine.evaluatePlayerResponse(playerId: p1.id, audioData: nil, mimeType: nil, textAnswer: "What is \(c400b.answer)?")
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(engine.player(id: p1.id)?.score, 0)
        let response2 = (engine.activeClue?.lastJudgeResult?.hostResponse ?? "").lowercased()
        XCTAssertTrue(response2.contains("red") && response2.contains("even"), "Expected back-to-even out-of-negatives commentary, got: \(response2)")

        // Case 3: LLM safety-net helper doesn't duplicate existing phrasing, and appends when missing
        let natural = JudgeService.ensureOutOfNegativesMention("Yes! Back in the black, Sam.", newScore: 200)
        XCTAssertEqual(natural, "Yes! Back in the black, Sam.")
        let augmented = JudgeService.ensureOutOfNegativesMention("Correct—opened in 1889.", newScore: 200)
        XCTAssertTrue(augmented.lowercased().contains("out of the red"))

        // Case 4: Dynamic match note flag disables stale caching when exiting negatives
        let ctx = JudgeMatchContext(exitsNegativesIfCorrect: true, projectedScoreIfCorrect: 200)
        XCTAssertTrue(ctx.hasDynamicMatchNote)
    }

    func testPrematureCutoffDetectionAndPartialTranscriptMerge() {
        // Cutoff cases
        XCTAssertTrue(JudgeService.detectPrematureCutoff(transcript: ""))
        XCTAssertTrue(JudgeService.detectPrematureCutoff(transcript: "[chime]"))
        XCTAssertTrue(JudgeService.detectPrematureCutoff(transcript: "um uh"))
        XCTAssertTrue(JudgeService.detectPrematureCutoff(transcript: "What is"))
        XCTAssertTrue(JudgeService.detectPrematureCutoff(transcript: "Uh, who is the"))
        XCTAssertTrue(JudgeService.detectPrematureCutoff(transcript: "What is Mich-"))

        // Complete answers must NEVER trigger false-positive cutoff
        XCTAssertFalse(JudgeService.detectPrematureCutoff(transcript: "What is Paris?"))
        XCTAssertFalse(JudgeService.detectPrematureCutoff(transcript: "What is the Nile?"))
        // Single-letter expected answer "A" is respected, not treated as a dangling article
        XCTAssertFalse(JudgeService.detectPrematureCutoff(transcript: "What is A", expectedAnswer: "A"))

        // Partial transcript merging
        XCTAssertEqual(JudgeService.mergePartialTranscript(prior: "What is", continuation: "Paris"), "What is Paris")
        XCTAssertEqual(JudgeService.mergePartialTranscript(prior: "What is the", continuation: "Eiffel Tower"), "What is the Eiffel Tower")
        XCTAssertEqual(JudgeService.mergePartialTranscript(prior: "What is", continuation: "What is Paris"), "What is Paris")
        XCTAssertEqual(JudgeService.mergePartialTranscript(prior: "um", continuation: "Paris"), "Paris")
    }

    @MainActor
    func testPrematureAnswerCutoffReopensMicAndMergesContinuation() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .gemini
        settings.geminiAPIKey = ""

        let clue = Clue(value: 400, prompt: "This French capital sits on the Seine.", answer: "Paris")
        let board = GameBoard(
            title: "Cutoff Test Board",
            description: "Tests premature mic cutoff recovery",
            singleRound: [TriviaCategory(title: "WORLD CAPITALS", clues: [
                clue,
                Clue(value: 600, prompt: "Capital of Japan.", answer: "Tokyo")
            ])],
            doubleRound: [TriviaCategory(title: "DOUBLE", clues: [Clue(value: 400, prompt: "H2O", answer: "Water")])],
            finalClue: FinalClue(category: "FINAL", prompt: "2+2", answer: "4")
        )

        let engine = GameEngine(settings: settings, initialBoard: board)
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Mom", colorHex: nil, signatureDataURL: nil).get()

        engine.startGame()
        engine.skipRoundIntro()
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: p1.id)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: p1.id)
        XCTAssertEqual(engine.phase, .playerAnswering)

        let nonceBefore = engine.makePublicSnapshot().voiceRetryNonce

        // Player gets cut off right after saying "What is..."
        engine.evaluatePlayerResponse(playerId: p1.id, audioData: nil, mimeType: nil, textAnswer: "What is")
        try await Task.sleep(for: .milliseconds(120))

        // Score is untouched, player is NOT marked attempted, retry nonce bumped, and mic is back open!
        XCTAssertEqual(engine.player(id: p1.id)?.score, 0)
        XCTAssertEqual(engine.phase, .playerAnswering)
        XCTAssertEqual(engine.activeClue?.activeBuzzerPlayerId, p1.id)
        XCTAssertFalse(engine.activeClue?.attemptedPlayerIds.contains(p1.id) == true)
        XCTAssertGreaterThan(engine.makePublicSnapshot().voiceRetryNonce, nonceBefore)

        // Player finishes with just "Paris" — merged with prior "What is" -> "What is Paris" -> CORRECT!
        engine.evaluatePlayerResponse(playerId: p1.id, audioData: nil, mimeType: nil, textAnswer: "Paris")
        try await Task.sleep(for: .milliseconds(120))

        XCTAssertEqual(engine.player(id: p1.id)?.score, 400)
        XCTAssertEqual(engine.activeClue?.lastJudgeResult?.verdict, .correct)
        XCTAssertEqual(engine.activeClue?.liveTranscript, "What is Paris")
    }

    @MainActor
    func testBoardVoiceCutoffDoesNotGuessAndReopensMic() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .gemini
        settings.geminiAPIKey = ""

        let cats = [
            TriviaCategory(title: "WORLD CAPITALS", clues: [
                Clue(value: 200, prompt: "France capital", answer: "Paris"),
                Clue(value: 400, prompt: "Japan capital", answer: "Tokyo")
            ])
        ]
        let parser = VoiceCommandParser()
        // Cut off right after "for" should NOT silently pick $200!
        XCTAssertNil(parser.parseClueLocally(transcript: "World Capitals for", categories: cats, lastCategoryIndex: nil))

        let board = GameBoard(
            title: "Voice Pick Retry Board",
            description: "Tests board pick mic reopen",
            singleRound: cats,
            doubleRound: [TriviaCategory(title: "DOUBLE", clues: [Clue(value: 400, prompt: "H2O", answer: "Water")])],
            finalClue: FinalClue(category: "FINAL", prompt: "2+2", answer: "4")
        )
        let engine = GameEngine(settings: settings, initialBoard: board)
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Mom", colorHex: nil, signatureDataURL: nil).get()
        engine.startGame()
        engine.skipRoundIntro()
        XCTAssertEqual(engine.phase, .board)

        let nonceBefore = engine.makePublicSnapshot().voiceRetryNonce
        engine.handleVoiceClueSelection(playerId: p1.id, audioData: nil, mimeType: nil, textFallback: "World Capitals for")
        try await Task.sleep(for: .milliseconds(120))

        // Stays on board and bumps voiceRetryNonce so phone automatically turns mic back on!
        XCTAssertEqual(engine.phase, .board)
        XCTAssertGreaterThan(engine.makePublicSnapshot().voiceRetryNonce, nonceBefore)
    }

    @MainActor
    func testBuzzInWaitsForChimeBeforeArmingMicAndTimer() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = true
        settings.sfxVolume = 0.0 // silent during test, still runs full AVAudioPlayer duration
        settings.answerTimeSeconds = 8

        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil)
        )
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Mom", colorHex: nil, signatureDataURL: nil).get()

        engine.startGame()
        engine.skipRoundIntro()
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: p1.id)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: p1.id)

        // Immediately upon buzz-in: player owns the turn, but mic is NOT open yet & timer has NOT started!
        XCTAssertEqual(engine.phase, .playerAnswering)
        XCTAssertEqual(engine.activeClue?.activeBuzzerPlayerId, p1.id)
        XCTAssertEqual(engine.activeClue?.micReady, false)
        XCTAssertNil(engine.activeClue?.answerDeadlineEpochMs)

        // After the buzz-in chime + room tail (~570ms for built-in 320ms chime + 250ms buffer), mic arms & full 8s timer starts!
        try await Task.sleep(for: .milliseconds(750))
        XCTAssertEqual(engine.activeClue?.micReady, true)
        XCTAssertNotNil(engine.activeClue?.answerDeadlineEpochMs)
    }

    func testThemedBoardTokenStemmingAndFormatLensesStayOnTheme() {
        let tokens = QuestionBankStore.themeTokens(from: "Winter Holidays")
        XCTAssertTrue(tokens.contains("winter"))
        XCTAssertTrue(tokens.contains("holiday")) // singular stem matches "holiday" clues!

        let onTheme = BankClue(id: "1", source: "Test", category: "HOLIDAY TRADITIONS", prompt: "This holiday lights eight candles.", answer: "Hanukkah")
        let offTheme = BankClue(id: "2", source: "Test", category: "BIOLOGY", prompt: "The powerhouse of the cell.", answer: "Mitochondria")

        XCTAssertGreaterThan(QuestionBankStore.themeRelevanceScore(clue: onTheme, tokens: tokens), 0)
        XCTAssertEqual(QuestionBankStore.themeRelevanceScore(clue: offTheme, tokens: tokens), 0)

        let blueprint = ClassicCategoryArchetypes.sampleEpisodeBlueprint()
        let themedGuide = ClassicCategoryArchetypes.formatPromptGuide(for: blueprint.singleRound, trulyRandom: false)
        XCTAssertTrue(themedGuide.contains("through the lens of the theme"))
        XCTAssertFalse(themedGuide.contains("WORLD CAPITALS"))
    }

    func testAnswerLeakDetectionRejectsPromptAndCategorySpoilersButAllowsWordplay() {
        // Prompt spoilers
        XCTAssertTrue(OpenTriviaService.containsAnswerLeak(answer: "Rooster", in: "This is an adult male rooster known as."))
        XCTAssertTrue(OpenTriviaService.containsAnswerLeak(answer: "Timor", in: "This island is shared by Indonesia and East Timor."))
        XCTAssertTrue(OpenTriviaService.containsAnswerLeak(answer: "Ebenezer Scrooge", in: "In Dickens' novella, Scrooge is visited by three spirits."))

        // Category title spoilers
        XCTAssertTrue(OpenTriviaService.containsAnswerLeak(answer: "The Nutcracker", in: "NUTCRACKER & HOLIDAY BALLET", isCategoryTitle: true))
        XCTAssertTrue(OpenTriviaService.containsAnswerLeak(answer: "Hanukkah", in: "HANUKKAH, KWANZAA & SOLSTICE", isCategoryTitle: true))
        XCTAssertTrue(OpenTriviaService.containsAnswerLeak(answer: "Charles Dickens", in: "DICKENS & WINTER LIT", isCategoryTitle: true))

        // Clean clues & intentional quoted letter-play categories must NOT be flagged
        XCTAssertFalse(OpenTriviaService.containsAnswerLeak(answer: "A Christmas Carol", in: "This 1843 novella by Charles Dickens introduced Tiny Tim."))
        XCTAssertFalse(OpenTriviaService.containsAnswerLeak(answer: "Percussion", in: "\"PER\"-FECT WORDS", isCategoryTitle: true))
        XCTAssertFalse(OpenTriviaService.containsAnswerLeak(answer: "Venice", in: "\"ICE\" COLD", isCategoryTitle: true))

        // Open-response filter rejects leaking clues automatically
        XCTAssertFalse(OpenTriviaService.isPlayableOpenResponse(prompt: "This is an adult male rooster known as.", answer: "Rooster", category: "ANIMALS"))
        XCTAssertFalse(OpenTriviaService.isPlayableOpenResponse(prompt: "This famous ballet features the Sugar Plum Fairy.", answer: "The Nutcracker", category: "NUTCRACKER & BALLET"))
        XCTAssertTrue(OpenTriviaService.isPlayableOpenResponse(prompt: "This famous holiday ballet features the Sugar Plum Fairy.", answer: "The Nutcracker", category: "HOLIDAY STAGE & SCREEN"))
    }

    @MainActor
    func testKokoroLocalTTSConfigEndpointsCacheIsolationAndVoiceParsing() {
        let settings = SettingsStore(persistToDisk: false)
        settings.ttsProvider = .kokoro
        settings.kokoroBaseURL = "http://127.0.0.1:8880"
        settings.kokoroVoiceId = "am_michael"
        settings.kokoroModel = "kokoro"

        let kokoroCfg = settings.makeActiveTTSConfig()
        XCTAssertEqual(kokoroCfg.provider, .kokoro)
        XCTAssertTrue(kokoroCfg.isConfigured) // Zero API key required for local Kokoro!
        XCTAssertEqual(settings.activeTTSBadgeLabel, "Kokoro")

        // Endpoint URL resolution handles bare host, /v1, and full /v1/audio/speech cleanly
        XCTAssertEqual(
            ElevenLabsService.kokoroSpeechEndpointURL(from: "http://127.0.0.1:8880")?.absoluteString,
            "http://127.0.0.1:8880/v1/audio/speech"
        )
        XCTAssertEqual(
            ElevenLabsService.kokoroSpeechEndpointURL(from: "http://127.0.0.1:8000/v1")?.absoluteString,
            "http://127.0.0.1:8000/v1/audio/speech"
        )
        XCTAssertEqual(
            ElevenLabsService.kokoroVoicesEndpointURL(from: "http://127.0.0.1:8880/v1/audio/speech")?.absoluteString,
            "http://127.0.0.1:8880/v1/audio/voices"
        )

        // Cache hashes stay isolated between Kokoro and ElevenLabs
        let elevenCfg = TTSConfig(
            provider: .elevenLabs,
            apiKey: "fake",
            voiceId: "am_michael",
            modelId: "kokoro",
            stability: 0.5,
            similarityBoost: 0.75,
            style: 0.0,
            cacheDirectory: settings.audioCacheDirectory
        )
        XCTAssertNotEqual(
            ElevenLabsService.cacheHash(text: "Welcome to Peril!", config: kokoroCfg),
            ElevenLabsService.cacheHash(text: "Welcome to Peril!", config: elevenCfg)
        )

        // Voice ID parser extracts accents & genders accurately
        let parsed = ElevenLabsVoice.fromKokoroVoiceId("bf_isabella")
        XCTAssertEqual(parsed.name, "Isabella")
        XCTAssertEqual(parsed.accent, "British")
        XCTAssertEqual(parsed.gender, "Female")
    }

    @MainActor
    func testMultiGameChampionOfChampionsTournamentAccumulatesScoresAcrossGames() throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false

        let board1 = BundledBoards.all()[0]
        let board2 = BundledBoards.all()[1]
        let engine = GameEngine(
            settings: settings,
            initialBoard: board1,
            sfx: SoundEffectsEngine(customSoundsDirectory: nil)
        )

        let alex = try engine.registerOrReconnectPlayer(existingId: nil, name: "Alex", colorHex: nil, signatureDataURL: nil).get()
        let ken = try engine.registerOrReconnectPlayer(existingId: nil, name: "Ken", colorHex: nil, signatureDataURL: nil).get()

        // Start a 2-Game Champion of Champions Tournament
        engine.startGame(tournamentGames: 2)
        engine.skipRoundIntro()
        XCTAssertEqual(engine.tournament?.totalGames, 2)
        XCTAssertEqual(engine.tournament?.currentGameNumber, 1)
        XCTAssertEqual(engine.tournament?.isComplete, false)

        // Game 1 results: Alex $6,000, Ken $4,000
        engine.hostAdjustScore(playerId: alex.id, delta: 6000)
        engine.hostAdjustScore(playerId: ken.id, delta: 4000)
        engine.finishGame()

        XCTAssertEqual(engine.phase, .gameOver)
        XCTAssertEqual(engine.tournament?.isComplete, false)
        XCTAssertEqual(engine.tournament?.hasRecordedCurrentGame, true)
        XCTAssertEqual(engine.tournamentCumulativeScore(for: alex.id), 6000)
        XCTAssertEqual(engine.tournamentCumulativeScore(for: ken.id), 4000)

        // Launch Game 2 with a fresh board: per-game scores reset to $0, trailing player (Ken) picks first!
        engine.startNextTournamentGame(board: board2)
        engine.skipRoundIntro()
        XCTAssertEqual(engine.tournament?.currentGameNumber, 2)
        XCTAssertEqual(engine.player(id: alex.id)?.score, 0)
        XCTAssertEqual(engine.player(id: ken.id)?.score, 0)
        XCTAssertEqual(engine.selectingPlayerId, ken.id)

        // Game 2 comeback: Alex +$2,000 (total $8,000), Ken +$5,000 (total $9,000)!
        engine.hostAdjustScore(playerId: alex.id, delta: 2000)
        engine.hostAdjustScore(playerId: ken.id, delta: 5000)
        XCTAssertEqual(engine.tournamentCumulativeScore(for: alex.id), 8000)
        XCTAssertEqual(engine.tournamentCumulativeScore(for: ken.id), 9000)

        // Finish final game: tournament completes and Ken is crowned Champion of Champions with $9,000!
        engine.finishGame()
        XCTAssertEqual(engine.tournament?.isComplete, true)
        XCTAssertEqual(engine.tournament?.gameScoresByPlayerId[alex.id], [6000, 2000])
        XCTAssertEqual(engine.tournament?.gameScoresByPlayerId[ken.id], [4000, 5000])
        XCTAssertTrue(engine.hostBannerText?.contains("Ken") == true)
        XCTAssertTrue(engine.hostBannerText?.contains("Champion of Champions") == true)
        XCTAssertTrue(engine.hostBannerText?.contains("$9000") == true)
    }

    @MainActor
    func testThemedTournamentSeriesBuildsUniqueNonRepeatingTrilogyAndAutoQueues() async throws {
        let settings = SettingsStore(persistToDisk: false)
        let bank = QuestionBankStore(settings: settings)
        let candidates = bank.candidateSnapshot(forTheme: "History & Science", difficulty: "Classic", limit: 600, trulyRandom: false)
        let generator = BoardGeneratorService()

        let boards = try await generator.generateTournamentSeries(
            gameCount: 3,
            theme: "History & Science",
            difficulty: "Classic",
            extraInstructions: "",
            mode: .bankOnly,
            trulyRandom: false,
            bankCandidates: candidates,
            config: nil
        ) { _ in }

        XCTAssertEqual(boards.count, 3)
        let sharedSeriesId = boards[0].seriesId
        XCTAssertNotNil(sharedSeriesId)

        var allAnswerKeys = Set<String>()
        for (idx, b) in boards.enumerated() {
            XCTAssertEqual(b.totalClueCount, 61)
            XCTAssertEqual(b.seriesId, sharedSeriesId)
            XCTAssertEqual(b.seriesIndex, idx + 1)
            XCTAssertEqual(b.seriesTotal, 3)
            let answers = (b.singleRound + b.doubleRound).flatMap(\.clues).map(\.answer) + [b.finalClue.answer]
            for ans in answers {
                let key = OpenTriviaService.normalizedAnswerKey(ans)
                XCTAssertTrue(allAnswerKeys.insert(key).inserted, "Duplicate answer across 3-game series: \(ans)")
            }
        }
        XCTAssertEqual(allAnswerKeys.count, 183)

        // Verify TournamentState pre-queued board auto-advance
        let t = TournamentState(
            totalGames: 3,
            currentGameNumber: 1,
            seriesTitle: boards[0].seriesTitle,
            queuedBoardIds: boards.map(\.id)
        )
        XCTAssertEqual(t.nextQueuedBoardId, boards[1].id)
    }

    @MainActor
    func testHostRemoteHTMLAndSpoilerSafeSecretAnswer() throws {
        let html = WebAssets.hostRemoteHTML()
        XCTAssertTrue(html.contains("PERIL! HOST REMOTE"))
        XCTAssertTrue(html.contains("host_subscribe"))
        XCTAssertTrue(html.contains("hostToken"))
        XCTAssertTrue(html.contains("retry_last_answer"))
        XCTAssertTrue(html.contains("peek_answer"))
        // Player join HTML no longer asks for or renders Room Code
        XCTAssertFalse(WebAssets.phoneControllerHTML().contains("Room Code"))

        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        let board = BundledBoards.openingNightBoard()
        let engine = GameEngine(
            settings: settings,
            initialBoard: board,
            sfx: SoundEffectsEngine(customSoundsDirectory: nil)
        )
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Host", colorHex: nil, signatureDataURL: nil).get()
        engine.startGame()
        engine.skipRoundIntro()
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: p1.id)

        let expectedAns = board.singleRound[0].clues[0].answer
        // Public snapshot must NOT leak the unrevealed answer during clueReading!
        XCTAssertNil(engine.makePublicSnapshot().activeClue?.revealedAnswer)
        // Authenticated host remote peek helper returns the canonical answer on demand
        XCTAssertEqual(engine.hostSecretAnswerText(), "What is \(expectedAns)?")
    }

    @MainActor
    func testCaptureReadmeScreenshotsIfRequested() async throws {
        guard ProcessInfo.processInfo.environment["PERIL_CAPTURE_SCREENSHOTS"] == "1" else { return }

        let outDir = URL(fileURLWithPath: "/Users/shawnrushefsky/code/trivia-game/docs/screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        func snapshot<V: View>(_ view: V, width: CGFloat, height: CGFloat, to filename: String) throws {
            let framed = view
                .frame(width: width, height: height)
                .environment(\.colorScheme, .dark)
            let hosting = NSHostingView(rootView: framed)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.appearance = NSAppearance(named: .darkAqua)
            win.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmap rep for \(filename)")
                return
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(filename)")
                return
            }
            try png.write(to: outDir.appendingPathComponent(filename), options: .atomic)
            win.orderOut(nil)
        }

        // Demo state with zero secrets / fake LAN IP
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.voiceSpeed = 1.10
        settings.hostName = "Alex"
        settings.hostPersonaPreset = .classic

        let boardStore = BoardStore(settings: settings)
        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil)
        )
        engine.joinURL = "https://192.168.1.42:8443/?code=PRL7"
        engine.tvWebURL = "http://192.168.1.42:8080/tv"
        let server = LocalGameServer(engine: engine, settings: settings)
        let tvManager = TVWindowManager()

        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Maya", colorHex: "#F5B700", signatureDataURL: nil).get()
        let p2 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Devon", colorHex: "#00D2FF", signatureDataURL: nil).get()
        let p3 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Priya", colorHex: "#4EE198", signatureDataURL: nil).get()

        engine.startGame()
        engine.skipRoundIntro()
        // Set realistic mid-game scores AFTER startGame()!
        engine.hostAdjustScore(playerId: p1.id, delta: 2400)
        engine.hostAdjustScore(playerId: p2.id, delta: 1800)
        engine.hostAdjustScore(playerId: p3.id, delta: 3200)
        engine.hostGiveBoardControl(toPlayerId: p3.id)

        // Mark a couple clues used so the board looks actively in-play
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: p3.id)
        engine.hostReturnToBoard()
        engine.selectClue(categoryIndex: 2, clueIndex: 0, byPlayerId: p3.id)
        engine.hostReturnToBoard()
        engine.selectClue(categoryIndex: 4, clueIndex: 0, byPlayerId: p3.id)
        engine.hostReturnToBoard()
        engine.handleLiveTranscript(playerId: p3.id, text: "Silicon and Code for 600", mode: "board_pick")

        // 1. TV Stage — Full 6x5 Board
        try snapshot(TVBoardView(engine: engine), width: 1440, height: 810, to: "tv-board.png")

        // 2. TV Stage — Live Musical Clue + Streaming Captions + 9-Segment Countdown Lights
        engine.beginRoundIntro(for: .double)
        engine.skipRoundIntro()
        engine.hostGiveBoardControl(toPlayerId: p3.id)
        // Select Maestros & Melodies $400 (Beethoven musical clue)
        engine.selectClue(categoryIndex: 3, clueIndex: 0, byPlayerId: p3.id)
        try await Task.sleep(for: .milliseconds(120))
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: p3.id)
        engine.handleLiveTranscript(playerId: p3.id, text: "Who is Ludwig van Beethoven?", mode: "answer")
        try snapshot(TVBoardView(engine: engine), width: 1440, height: 810, to: "tv-clue-live.png")

        // 3. Mac Host Broadcast Console (Live Gameplay + Secret Teleprompter + Mini-Board)
        try snapshot(
            HostDashboardView(
                engine: engine,
                server: server,
                boardStore: boardStore,
                settings: settings,
                tvManager: tvManager
            ),
            width: 1320,
            height: 820,
            to: "host-dashboard.png"
        )

        // 4. Host Casting Studio
        try snapshot(
            HostStudioView(settings: settings, hostAudio: engine.hostAudio, engine: engine),
            width: 1020,
            height: 700,
            to: "host-studio.png"
        )

        // 5. Custom Board Generator (Hybrid / Bank / Full AI + Truly Random)
        try snapshot(
            BoardGeneratorSheet(
                settings: settings,
                boardStore: boardStore,
                questionBank: boardStore.questionBank,
                onBoardCreated: { _ in }
            ),
            width: 680,
            height: 620,
            to: "board-generator.png"
        )

        // 6-8. Mobile & Tablet Web UIs rendered directly via native WebKit (real HTML/CSS/JS!)
        func snapshotWebHTML(
            _ rawHTML: String,
            mockMessagesJSON: [String],
            width: CGFloat,
            height: CGFloat,
            to filename: String
        ) async throws {
            let messagesArrayJS = "[\(mockMessagesJSON.joined(separator: ","))]"
            let mockScript = """
            <script>
            (function() {
              const __MOCK_MSGS = \(messagesArrayJS);
              try { localStorage.clear(); } catch (e) {}
              window.WebSocket = class MockWebSocket {
                static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3;
                constructor() {
                  this.readyState = 1;
                  setTimeout(() => {
                    if (this.onopen) this.onopen({});
                    for (const msg of __MOCK_MSGS) {
                      if (this.onmessage) this.onmessage({ data: JSON.stringify(msg) });
                    }
                  }, 30);
                }
                send() {}
                close() {}
              };
            })();
            </script>
            """
            let injectedHTML = rawHTML.replacingOccurrences(of: "</head>", with: "\(mockScript)\n</head>")

            let cfg = WKWebViewConfiguration()
            let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: cfg)
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.appearance = NSAppearance(named: .darkAqua)
            win.contentView = webView
            win.makeKeyAndOrderFront(nil)

            webView.loadHTMLString(injectedHTML, baseURL: URL(string: "https://127.0.0.1:8443/"))
            try await Task.sleep(for: .milliseconds(650))

            let snapCfg = WKSnapshotConfiguration()
            snapCfg.rect = NSRect(x: 0, y: 0, width: width, height: height)
            let image = try await webView.takeSnapshot(configuration: snapCfg)
            guard let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode WebKit PNG for \(filename)")
                return
            }
            try png.write(to: outDir.appendingPathComponent(filename), options: .atomic)
            win.orderOut(nil)
        }

        let encoder = JSONEncoder()
        let liveAnsweringSnap = String(data: try encoder.encode(engine.makePublicSnapshot()), encoding: .utf8)!

        // 6. Tablet Landscape Lectern (1180x820) — side-by-side clue monitor + live caption + massive studio plunger
        try await snapshotWebHTML(
            WebAssets.phoneControllerHTML(),
            mockMessagesJSON: [
                #"{"type":"joined","playerId":"\#(p3.id)"}"#,
                #"{"type":"state","snapshot":\#(liveAnsweringSnap)}"#
            ],
            width: 1180,
            height: 820,
            to: "tablet-podium.png"
        )

        // 7. Mobile Host Couch Remote (390x844) — unlocked /host controls + revealed answer + Voice Board Studio
        let hostBoardsJSON = #"{"type":"host_boards","boards":[{"id":"b1","title":"Opening Night Classic","source":"Bundled","clueCount":61},{"id":"b2","title":"90s Sci-Fi Trilogy — Game 1","source":"AI Series","clueCount":61}],"selectedBoardId":"b1","hasConfiguredLLM":true,"boardGenRunning":false}"#
        let hostAnswerJSON = #"{"type":"host_answer","secretAnswer":"What is Ludwig van Beethoven?"}"#
        try await snapshotWebHTML(
            WebAssets.hostRemoteHTML(),
            mockMessagesJSON: [
                #"{"type":"host_authed"}"#,
                hostBoardsJSON,
                #"{"type":"state","snapshot":\#(liveAnsweringSnap)}"#,
                hostAnswerJSON
            ],
            width: 390,
            height: 844,
            to: "mobile-host-remote.png"
        )

        // 8. Phone Portrait Podium Buzzer (390x844) — Buzzers OPEN with glowing green 3D plunger!
        engine.selectClue(categoryIndex: 0, clueIndex: 1, byPlayerId: p1.id)
        try await Task.sleep(for: .milliseconds(80))
        engine.hostForceOpenBuzzers()
        let openBuzzerSnap = String(data: try encoder.encode(engine.makePublicSnapshot()), encoding: .utf8)!
        try await snapshotWebHTML(
            WebAssets.phoneControllerHTML(),
            mockMessagesJSON: [
                #"{"type":"joined","playerId":"\#(p1.id)"}"#,
                #"{"type":"state","snapshot":\#(openBuzzerSnap)}"#
            ],
            width: 390,
            height: 844,
            to: "mobile-buzzer.png"
        )
    }

    func testSignInWithChatGPTOAuthHelpersAndResponsesSSEParsing() throws {
        // 1. RFC 7636 S256 PKCE test vector
        let rfcVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(
            ChatGPTOAuthService.codeChallenge(for: rfcVerifier),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )

        // 2. First-time dynamic client registration URL vs saved oaiapp_ re-auth URL (matching OpenAI @siwc/local)
        let firstURL = ChatGPTOAuthService.buildAuthorizeURL(
            existingClientId: nil,
            hostId: "urn:uuid:11111111-2222-3333-4444-555555555555",
            redirectURI: "http://127.0.0.1:49152/auth/callback",
            codeChallenge: "test_challenge",
            state: "st123",
            nonce: "nn456"
        )
        let firstItems = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: firstURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(firstURL.host, "auth.openai.com")
        XCTAssertEqual(firstURL.path, "/api/accounts/authorize")
        XCTAssertEqual(firstItems["client_id"], "dynamic_agent_client")
        XCTAssertEqual(firstItems["agent_name_hint"], "Peril")
        XCTAssertNil(firstItems["ext_agent_host_id"]) // Matches OpenAI @siwc/local default (`sendHostId = false`)
        XCTAssertEqual(firstItems["resource"], "https://api.openai.com/v1")
        XCTAssertTrue(firstItems["scope"]?.contains("chatgpt.tokens.use.direct") == true)
        XCTAssertTrue(firstItems["scope"]?.contains("offline_access") == true)
        XCTAssertTrue(firstURL.absoluteString.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A49152%2Fauth%2Fcallback"))
        XCTAssertTrue(firstURL.absoluteString.contains("resource=https%3A%2F%2Fapi.openai.com%2Fv1"))

        let reauthURL = ChatGPTOAuthService.buildAuthorizeURL(
            existingClientId: "oaiapp_abc123",
            hostId: "urn:uuid:11111111-2222-3333-4444-555555555555",
            redirectURI: "http://127.0.0.1:49152/auth/callback",
            codeChallenge: "test_challenge",
            state: "st123",
            nonce: "nn456"
        )
        let reauthItems = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: reauthURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(reauthItems["client_id"], "oaiapp_abc123")
        XCTAssertNil(reauthItems["agent_name_hint"])

        // 3. Loopback HTTP callback parsing (application/x-www-form-urlencoded + -> space & issued client_id)
        let rawHTTP = "GET /auth/callback?code=auth_999&scope=openid+profile+chatgpt.tokens.use.direct&state=st123&client_id=oaiapp_new777 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        let parsedCallback = ChatGPTOAuthService.parseCallbackHTTPRequest(rawHTTP)
        XCTAssertEqual(parsedCallback?.path, "/auth/callback")
        XCTAssertEqual(parsedCallback?.params["code"], "auth_999")
        XCTAssertEqual(parsedCallback?.params["scope"], "openid profile chatgpt.tokens.use.direct")
        XCTAssertEqual(parsedCallback?.params["state"], "st123")
        XCTAssertEqual(parsedCallback?.params["client_id"], "oaiapp_new777")
        XCTAssertEqual(
            ChatGPTOAuthService.extractIssuedClientId(from: ["foo": "oaiapp_fallback99"], existingClientId: nil),
            "oaiapp_fallback99"
        )
        let encoded = String(data: ChatGPTOAuthService.formURLEncodedBody([("redirect_uri", "http://127.0.0.1:4000/auth/callback")]), encoding: .utf8)
        XCTAssertEqual(encoded, "redirect_uri=http%3A%2F%2F127.0.0.1%3A4000%2Fauth%2Fcallback")

        // 4. OIDC id_token JWT claim parsing & display identity
        let headerB64 = ChatGPTOAuthService.base64URLEncode(Data(#"{"alg":"RS256"}"#.utf8))
        let payloadB64 = ChatGPTOAuthService.base64URLEncode(Data(#"{"email":"alex@peril.tv","name":"Alex","https://api.openai.com/auth":{"chatgpt_plan_type":"plus"}}"#.utf8))
        let mockJWT = "\(headerB64).\(payloadB64).sig"
        let claims = ChatGPTOAuthService.parseIDTokenClaims(mockJWT)
        XCTAssertEqual(claims.email, "alex@peril.tv")
        XCTAssertEqual(claims.name, "Alex")
        XCTAssertEqual(claims.planType, "plus")

        let session = ChatGPTOAuthSession(
            clientId: "oaiapp_new777",
            hostId: "urn:uuid:11111111-2222-3333-4444-555555555555",
            accessToken: "tok_access",
            refreshToken: "tok_refresh",
            expiresAtEpoch: Date().timeIntervalSince1970 + 3600,
            accountEmail: claims.email,
            accountName: claims.name,
            planType: claims.planType
        )
        XCTAssertEqual(session.displayIdentity, "Alex (alex@peril.tv) · Plus")
        XCTAssertFalse(session.isAccessTokenExpired())

        // 5. Responses API SSE parsing (deltas + done + usage-cap error)
        let sseStream = """
        event: response.output_text.delta
        data: {"type":"response.output_text.delta","delta":"{\\"verdict\\":\\"cor"}

        event: response.output_text.delta
        data: {"type":"response.output_text.delta","delta":"rect\\"}"}

        event: response.completed
        data: {"type":"response.completed","response":{"output":[{"content":[{"type":"output_text","text":"{\\"verdict\\":\\"correct\\"}"}]}]}}

        data: [DONE]
        """
        XCTAssertEqual(try LLMClient.parseResponsesSSE(from: sseStream), #"{"verdict":"correct"}"#)

        let capErrorSSE = """
        event: response.failed
        data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"Usage limit reached"}}}
        """
        XCTAssertThrowsError(try LLMClient.parseResponsesSSE(from: capErrorSSE)) { error in
            XCTAssertTrue(error.localizedDescription.contains("usage limit"))
        }

        // 6. OpenAI /v1/models parsing for both ChatGPT plan catalog (`models[].slug`) and API (`data[].id`)
        let planCatalogJSON = Data(#"{"models":[{"slug":"gpt-6-luna","visibility":"list"},{"slug":"gpt-6.3-astra","visibility":"list"},{"slug":"internal-hidden","visibility":"hide"}]}"#.utf8)
        XCTAssertEqual(LLMClient.parseOpenAIModelsPayload(data: planCatalogJSON), ["gpt-6-luna", "gpt-6.3-astra"])

        let apiCatalogJSON = Data(#"{"data":[{"id":"gpt-6-sol"},{"id":"gpt-6-luna"}]}"#.utf8)
        XCTAssertEqual(LLMClient.parseOpenAIModelsPayload(data: apiCatalogJSON), ["gpt-6-luna", "gpt-6-sol"])

        // 7. LLMConfig isConfigured with ChatGPT OAuth refresh token even when accessToken is blank
        let oauthCfg = LLMConfig(
            provider: .openai,
            apiKey: "",
            model: "gpt-6-luna",
            openAIAuthMode: .chatGPTOAuth,
            hasRefreshToken: true
        )
        XCTAssertTrue(oauthCfg.isConfigured)
    }

    func testMobilePodiumAndHostRemoteIncludeResponsiveIPadLayouts() {
        let podiumHTML = WebAssets.phoneControllerHTML()
        XCTAssertTrue(podiumHTML.contains("apple-mobile-web-app-status-bar-style"))
        XCTAssertTrue(podiumHTML.contains("@media (min-width: 700px)"))
        XCTAssertTrue(podiumHTML.contains("@media (min-width: 960px)"))
        XCTAssertTrue(podiumHTML.contains("class=\"board-grid\""))
        XCTAssertTrue(podiumHTML.contains("class=\"stage-clue-col\""))
        XCTAssertTrue(podiumHTML.contains("class=\"stage-action-col\""))
        XCTAssertTrue(podiumHTML.contains("e.code !== 'Space'"))

        let hostHTML = WebAssets.hostRemoteHTML()
        XCTAssertTrue(hostHTML.contains("@media (min-width: 760px)"))
        XCTAssertTrue(hostHTML.contains("class=\"host-desk-grid\""))
        XCTAssertTrue(hostHTML.contains("class=\"mini-board-grid\""))
    }

    func testOpenAIAudioTTSConfigCacheIsolationAndResponseParsing() throws {
        let dir = FileManager.default.temporaryDirectory
        let openAICfg = TTSConfig(
            provider: .openAI,
            apiKey: "sk-test",
            voiceId: "cedar",
            modelId: "gpt-audio-mini",
            stability: 0.5,
            similarityBoost: 0.75,
            style: 0.0,
            styleInstructions: "Warm, poised quizmaster",
            cacheDirectory: dir
        )
        let pirateCfg = TTSConfig(
            provider: .openAI,
            apiKey: "sk-test",
            voiceId: "cedar",
            modelId: "gpt-audio-mini",
            stability: 0.5,
            similarityBoost: 0.75,
            style: 0.0,
            styleInstructions: "Cultured pirate captain",
            cacheDirectory: dir
        )
        let elevenCfg = TTSConfig(
            provider: .elevenLabs,
            apiKey: "el-test",
            voiceId: "cedar",
            modelId: "gpt-audio-mini",
            stability: 0.5,
            similarityBoost: 0.75,
            style: 0.0,
            cacheDirectory: dir
        )

        XCTAssertTrue(openAICfg.isConfigured)
        XCTAssertEqual(ElevenLabsVoice.openAIPresets.count, 10)
        XCTAssertEqual(ElevenLabsVoice.openAIPresets.first?.id, "cedar")

        // Changing provider or host personality style must produce a distinct cache hash
        let h1 = ElevenLabsService.cacheHash(text: "Welcome to Peril!", config: openAICfg)
        let h2 = ElevenLabsService.cacheHash(text: "Welcome to Peril!", config: pirateCfg)
        let h3 = ElevenLabsService.cacheHash(text: "Welcome to Peril!", config: elevenCfg)
        XCTAssertNotEqual(h1, h2)
        XCTAssertNotEqual(h1, h3)

        // Base64 audio extraction from Chat Completions audio response
        let sampleAudio = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x01, 0x02])
        let mockResp = Data(#"{"choices":[{"message":{"audio":{"id":"aud_1","data":"\#(sampleAudio.base64EncodedString())","transcript":"Welcome to Peril!"}}}]}"#.utf8)
        XCTAssertEqual(try ElevenLabsService.parseOpenAIAudioData(from: mockResp), sampleAudio)
    }

    @MainActor
    func testBasetenTrussRCImportAndDirectAudioJudgingPayload() throws {
        // 1. Parse multi-section ~/.trussrc preferring [baseten] / remote_provider = baseten
        let rawRC = """
        # Truss CLI credentials
        [staging]
        remote_provider = other
        api_key = wrong_key

        [baseten]
        remote_provider = baseten
        api_key = "bt_live_12345.secret"
        remote_url = https://app.baseten.co
        """
        let parsed = try XCTUnwrap(BasetenTrussCredential.parseTrussRC(rawRC))
        XCTAssertEqual(parsed.profileName, "baseten")
        XCTAssertEqual(parsed.apiKey, "bt_live_12345.secret")

        // Also works with a custom remote name whose remote_provider is baseten
        let customSectionRC = """
        [my_work_baseten]
        remote_provider = baseten
        api_key = bt_custom_999
        """
        let parsed2 = try XCTUnwrap(BasetenTrussCredential.parseTrussRC(customSectionRC))
        XCTAssertEqual(parsed2.profileName, "my_work_baseten")
        XCTAssertEqual(parsed2.apiKey, "bt_custom_999")

        // 2. Temp home directory auto-import into SettingsStore
        let tmpHome = FileManager.default.temporaryDirectory.appendingPathComponent("peril-truss-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpHome) }
        try rawRC.write(to: tmpHome.appendingPathComponent(".trussrc"), atomically: true, encoding: .utf8)

        let settings = SettingsStore(persistToDisk: false)
        settings.customLLMAPIKey = ""
        let imported = settings.importBasetenFromTrussRC(homeDirectory: tmpHome)
        XCTAssertEqual(imported?.apiKey, "bt_live_12345.secret")
        XCTAssertEqual(settings.customLLMAPIKey, "bt_live_12345.secret")
        XCTAssertEqual(settings.trussRCImportedProfile, "baseten")

        // 3. Direct multimodal audio judging capability & audio_url data URI payload
        let museCfg = LLMConfig(
            provider: .custom,
            apiKey: "bt_live_12345.secret",
            model: "meta-models/muse-spark-open",
            customBaseURL: "https://inference.baseten.co/v1"
        )
        let textOnlyBasetenCfg = LLMConfig(
            provider: .custom,
            apiKey: "bt_live_12345.secret",
            model: "meta-llama/Llama-3.3-70B-Instruct",
            customBaseURL: "https://inference.baseten.co/v1"
        )
        XCTAssertTrue(museCfg.supportsDirectAudioJudging)
        XCTAssertFalse(textOnlyBasetenCfg.supportsDirectAudioJudging)

        let wavBytes = Data([0x52, 0x49, 0x46, 0x46, 0x24, 0x00])
        let payload = LLMClient.makeAudioURLChatPayload(
            model: "meta-models/muse-spark-open",
            systemPrompt: "Judge trivia",
            userPrompt: "Listen and judge",
            audioData: wavBytes,
            mimeType: "audio/wav",
            temperature: 0.2,
            maxTokens: 260,
            includeJSONFormat: true
        )
        let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
        let userContent = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        let audioPart = try XCTUnwrap(userContent.last?["audio_url"] as? [String: String])
        XCTAssertEqual(audioPart["url"], "data:audio/wav;base64,\(wavBytes.base64EncodedString())")
    }

    func testBasetenCLIWrapperParsingAndConfig() throws {
        // 1. Browser URL extraction from CLI output (strips trailing punctuation)
        let cliLog = "Open your browser to https://app.baseten.co/device?code=ABCD-1234. Waiting for approval..."
        XCTAssertEqual(
            BasetenCLIService.extractFirstHTTPSURL(from: cliLog)?.absoluteString,
            "https://app.baseten.co/device?code=ABCD-1234"
        )

        // 2. Auth status output parsing
        let authed = BasetenCLIService.parseAuthStatusOutput(
            binaryPath: "/opt/homebrew/bin/baseten",
            exitCode: 0,
            stdout: "Logged in as alex@peril.tv (oauth)\n",
            stderr: ""
        )
        XCTAssertTrue(authed.isInstalled)
        XCTAssertTrue(authed.isAuthenticated)
        XCTAssertTrue(authed.summary.contains("alex@peril.tv"))

        let unauthed = BasetenCLIService.parseAuthStatusOutput(
            binaryPath: "/opt/homebrew/bin/baseten",
            exitCode: 0,
            stdout: "Not logged in. Run `baseten auth login`.\n",
            stderr: ""
        )
        XCTAssertFalse(unauthed.isAuthenticated)

        // 3. `baseten model-api list --output json` parsing
        let itemsJSON = Data(#"{"items":[{"name":"meta-models/muse-spark-open"},{"name":"deepseek-ai/DeepSeek-V4-Pro"}]}"#.utf8)
        XCTAssertEqual(
            BasetenCLIService.parseModelListJSON(itemsJSON),
            ["deepseek-ai/DeepSeek-V4-Pro", "meta-models/muse-spark-open"]
        )

        // 4. `baseten model-api predict --file - --output json` extraction
        let predictResp = Data(#"{"choices":[{"message":{"content":"{\"verdict\":\"correct\"}"}}]}"#.utf8)
        XCTAssertEqual(try LLMClient.extractBasetenCLIText(from: predictResp), #"{"verdict":"correct"}"#)

        // 5. LLMConfig with useBasetenCLI requires no API key and supports direct Muse Spark audio judging
        let cliCfg = LLMConfig(
            provider: .custom,
            apiKey: "",
            model: "meta-models/muse-spark-open",
            useBasetenCLI: true
        )
        XCTAssertTrue(cliCfg.isConfigured)
        XCTAssertTrue(cliCfg.supportsDirectAudioJudging)
    }

    func testVoiceBoardPromptParserMacWAVEncoderAndHostRemoteVoiceMarkup() throws {
        // 1. Series + difficulty + theme parsing
        let p1 = VoiceBoardPromptParser.parse("Make a 3-game hard trivia series about 90s sci-fi movies please")
        XCTAssertEqual(p1.seriesGameCount, 3)
        XCTAssertEqual(p1.difficulty, "Tournament")
        XCTAssertEqual(p1.theme.lowercased(), "90s sci-fi movies")
        XCTAssertFalse(p1.trulyRandom)

        // 2. Casual + offline mode + theme
        let p2 = VoiceBoardPromptParser.parse("Create an easy offline winter holidays board")
        XCTAssertEqual(p2.difficulty, "Casual")
        XCTAssertEqual(p2.mode, .bankOnly)
        XCTAssertEqual(p2.theme.lowercased(), "winter holidays")

        // 3. 2-game full AI series
        let p3 = VoiceBoardPromptParser.parse("Build a 2-game full AI series about world mythology")
        XCTAssertEqual(p3.seriesGameCount, 2)
        XCTAssertEqual(p3.mode, .fullAI)
        XCTAssertEqual(p3.theme.lowercased(), "world mythology")

        // 4. Truly random intent
        let p4 = VoiceBoardPromptParser.parse("Surprise me with a truly random board")
        XCTAssertTrue(p4.trulyRandom)
        XCTAssertEqual(p4.theme, "")

        // 5. DesktopMicRecorder 44.1kHz Float32 -> 16kHz PCM16 WAV encoder
        let samples = (0..<4410).map { Float(sin(2.0 * Double.pi * 440.0 * Double($0) / 44100.0) * 0.3) }
        let wav = DesktopMicRecorder.encodePCM16WAV(samples: samples, inputSampleRate: 44100, targetSampleRate: 16000)
        XCTAssertGreaterThan(wav.count, 44)
        XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")

        // 6. Host Remote HTML includes voice board studio & board switcher actions
        let hostHTML = WebAssets.hostRemoteHTML()
        XCTAssertTrue(hostHTML.contains("generate_board_voice"))
        XCTAssertTrue(hostHTML.contains("generate_board_prompt"))
        XCTAssertTrue(hostHTML.contains("hostVoiceBoardBtn"))
        XCTAssertTrue(hostHTML.contains("deal_offline_board"))
        XCTAssertTrue(hostHTML.contains("select_board"))
    }

    @MainActor
    func testKokoroAutoSetupHelpersAndEmbeddedServerScript() throws {
        // 1. Loopback vs remote URL detection
        XCTAssertTrue(KokoroRuntimeManager.isLoopbackBaseURL("http://127.0.0.1:8880"))
        XCTAssertTrue(KokoroRuntimeManager.isLoopbackBaseURL("http://localhost:8000/v1"))
        XCTAssertTrue(KokoroRuntimeManager.isLoopbackBaseURL(""))
        XCTAssertFalse(KokoroRuntimeManager.isLoopbackBaseURL("http://192.168.1.42:8880"))
        XCTAssertFalse(KokoroRuntimeManager.isLoopbackBaseURL("https://kokoro.example.com"))

        // 2. Port parsing & available port picking
        XCTAssertEqual(KokoroRuntimeManager.parsedPort(from: "http://127.0.0.1:8880"), 8880)
        XCTAssertEqual(KokoroRuntimeManager.parsedPort(from: "http://localhost:8000/v1"), 8000)
        XCTAssertEqual(KokoroRuntimeManager.parsedPort(from: "http://localhost"), 8880)
        let freePort = KokoroRuntimeManager.pickAvailablePort(preferred: 18880)
        XCTAssertTrue((1024...65535).contains(freePort))

        // 3. Architecture-specific standalone uv release URLs
        XCTAssertEqual(
            KokoroRuntimeManager.uvDownloadURL(isARM64: true).absoluteString,
            "https://github.com/astral-sh/uv/releases/latest/download/uv-aarch64-apple-darwin.tar.gz"
        )
        XCTAssertEqual(
            KokoroRuntimeManager.uvDownloadURL(isARM64: false).absoluteString,
            "https://github.com/astral-sh/uv/releases/latest/download/uv-x86_64-apple-darwin.tar.gz"
        )

        // 4. Isolated temp runtime directory starts uninstalled
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("peril-kokoro-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let mgr = KokoroRuntimeManager(runtimeDirectory: tmpDir)
        XCTAssertFalse(mgr.isVenvReady)
        XCTAssertFalse(mgr.areModelsDownloaded)
        XCTAssertFalse(mgr.isRuntimeInstalled)

        // 5. Embedded Python server script contains OpenAI routes, chunked PCM streaming, voice blending,
        //    and parent-PID watchdog, and compiles cleanly with python3 -m py_compile!
        let script = KokoroRuntimeManager.embeddedServerScript
        XCTAssertTrue(script.contains("/v1/audio/speech"))
        XCTAssertTrue(script.contains("/v1/audio/speech/stream"))
        XCTAssertTrue(script.contains("create_stream"))
        XCTAssertTrue(script.contains("Transfer-Encoding"))
        XCTAssertTrue(script.contains("split_stream_segments"))
        XCTAssertTrue(script.contains("/v1/audio/voices"))
        XCTAssertTrue(script.contains("/health"))
        XCTAssertTrue(script.contains("start_parent_watchdog"))
        XCTAssertTrue(script.contains("get_voice_style"))

        let scriptFile = tmpDir.appendingPathComponent("kokoro_server.py")
        try script.write(to: scriptFile, atomically: true, encoding: .utf8)
        let pyCheck = Process()
        pyCheck.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        pyCheck.arguments = ["-m", "py_compile", scriptFile.path]
        try pyCheck.run()
        pyCheck.waitUntilExit()
        XCTAssertEqual(pyCheck.terminationStatus, 0, "Embedded kokoro_server.py must pass Python syntax compilation")

        // 6. Kokoro primary model uses compact FP16 weights (~169 MB) for fast download
        XCTAssertTrue(KokoroRuntimeManager.modelPrimaryURL.absoluteString.hasSuffix("kokoro-v1.0.fp16.onnx"))

        // 7. Kokoro streaming endpoint normalization & PCM16-to-WAV header wrapper
        XCTAssertEqual(
            ElevenLabsService.kokoroStreamEndpointURL(from: "http://127.0.0.1:8880")?.absoluteString,
            "http://127.0.0.1:8880/v1/audio/speech/stream"
        )
        XCTAssertEqual(
            ElevenLabsService.kokoroStreamEndpointURL(from: "http://127.0.0.1:8880/v1")?.absoluteString,
            "http://127.0.0.1:8880/v1/audio/speech/stream"
        )
        XCTAssertEqual(
            ElevenLabsService.kokoroStreamEndpointURL(from: "http://127.0.0.1:8880/v1/audio/speech")?.absoluteString,
            "http://127.0.0.1:8880/v1/audio/speech/stream"
        )

        let pcmSampleBytes = Data([0x00, 0x00, 0xFF, 0x7F, 0x01, 0x80, 0x00, 0x40])
        let wav = ElevenLabsService.wrapPCM16AsWAV(pcmSampleBytes, sampleRate: 24000, channels: 1)
        XCTAssertEqual(wav.count, 44 + pcmSampleBytes.count)
        XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav.subdata(in: 36..<40), encoding: .ascii), "data")
        XCTAssertEqual(wav.subdata(in: 44..<wav.count), pcmSampleBytes)
    }

    func testLocalModelDownloadURLsMatchingAndSelectiveTidbitPrompt() throws {
        // 1. Ollama & LM Studio download/status/load URL normalization
        XCTAssertEqual(
            try LLMClient.resolveOllamaPullURL(from: "http://127.0.0.1:11434/v1").absoluteString,
            "http://127.0.0.1:11434/api/pull"
        )
        XCTAssertEqual(
            try LLMClient.resolveLMStudioDownloadURL(from: "http://127.0.0.1:1234/v1").absoluteString,
            "http://127.0.0.1:1234/api/v1/models/download"
        )
        XCTAssertEqual(
            try LLMClient.resolveLMStudioDownloadStatusURL(from: "http://127.0.0.1:1234/v1", jobId: "job_123").absoluteString,
            "http://127.0.0.1:1234/api/v1/models/download/status/job_123"
        )
        XCTAssertEqual(
            try LLMClient.resolveLMStudioLoadURL(from: "http://127.0.0.1:1234/v1").absoluteString,
            "http://127.0.0.1:1234/api/v1/models/load"
        )

        // 2. Installed model matching (exact, implicit :latest, and org/slug)
        let installed = ["qwen3.5:9b", "llama3:latest", "lmstudio-community/qwen3.5-9b-mlx"]
        XCTAssertTrue(LLMClient.isLocalModelInstalled("qwen3.5:9b", in: installed))
        XCTAssertTrue(LLMClient.isLocalModelInstalled("llama3", in: installed))
        XCTAssertTrue(LLMClient.isLocalModelInstalled("qwen3.5-9b-mlx", in: installed))
        XCTAssertFalse(LLMClient.isLocalModelInstalled("qwen4:35b-a3b", in: installed))

        // 3. Judge system prompt encourages brisk default rulings and selective tidbits (not every clue)
        let judge = JudgeService()
        let prompt = judge.buildJudgeSystemPrompt(
            hostProfile: HostProfile(),
            phrasingRule: "Accept declarative or question form.",
            matchContext: JudgeMatchContext(),
            includeTranscriptField: false
        )
        XCTAssertTrue(prompt.contains("do NOT force a routine factoid"))
        XCTAssertTrue(prompt.contains("ONLY weave in a brief extra trivia tidbit"))
    }

    @MainActor
    func testSparkleUpdaterSafeDormantModeAndEdDSAKeyValidation() {
        // 1. Valid 32-byte Ed25519 public key vs invalid/placeholder values
        let validKey = Data(repeating: 0x42, count: 32).base64EncodedString()
        XCTAssertTrue(AppUpdaterService.isValidEdDSAPublicKey(validKey))
        XCTAssertFalse(AppUpdaterService.isValidEdDSAPublicKey(nil))
        XCTAssertFalse(AppUpdaterService.isValidEdDSAPublicKey(""))
        XCTAssertFalse(AppUpdaterService.isValidEdDSAPublicKey("not-base64!!!"))
        XCTAssertFalse(AppUpdaterService.isValidEdDSAPublicKey(Data(repeating: 0x42, count: 16).base64EncodedString()))

        // 2. Under `swift test` (not a signed .app bundle with SUPublicEDKey), Sparkle stays safely dormant
        XCTAssertFalse(AppUpdaterService.isReadyForSparkle())
        let updater = AppUpdaterService()
        XCTAssertFalse(updater.isSparkleActive)
        XCTAssertTrue(updater.canCheckForUpdates)
    }

    @MainActor
    func testTVWindowUnconstrainedAirPlayPlacementAndCoreAudioOutputManager() {
        // 1. TVStageWindow bypasses AppKit's constrainFrameRect when borderless full-screen on an AirPlay/external display
        let externalFrame = NSRect(x: 1920, y: -200, width: 3840, height: 2160)
        let stageWindow = TVStageWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        stageWindow.allowsUnconstrainedFrame = true
        XCTAssertEqual(stageWindow.constrainFrameRect(externalFrame, to: nil), externalFrame)

        // 2. TVWindowManager populates screen descriptors with stable display IDs
        let tvManager = TVWindowManager()
        tvManager.refreshScreens()
        for screen in tvManager.availableScreens {
            XCTAssertFalse(screen.shortName.isEmpty)
            XCTAssertGreaterThan(screen.frame.width, 0)
            XCTAssertGreaterThan(screen.frame.height, 0)
        }

        // 3. AudioOutputManager queries CoreAudio cleanly without crashing and exposes valid symbol names
        let audioMgr = AudioOutputManager()
        audioMgr.refreshDevices()
        for dev in audioMgr.outputDevices {
            XCTAssertFalse(dev.name.isEmpty)
            XCTAssertFalse(dev.symbolName.isEmpty)
        }
    }

    @MainActor
    func testLocalInferenceSpeedupsOllamaChatURLInstantJudgeAndPrewarmLines() async throws {
        // 1. Ollama native /api/chat URL normalization (supports think: false & keep_alive)
        XCTAssertEqual(
            try LLMClient.resolveOllamaChatURL(from: "http://127.0.0.1:11434").absoluteString,
            "http://127.0.0.1:11434/api/chat"
        )
        XCTAssertEqual(
            try LLMClient.resolveOllamaChatURL(from: "http://127.0.0.1:11434/v1").absoluteString,
            "http://127.0.0.1:11434/api/chat"
        )

        // 2. Local LLM exact-match Tier-1 fast path resolves instantaneously without touching the network
        let judge = JudgeService()
        let deadLocalCfg = LLMConfig(
            provider: .ollama,
            apiKey: "",
            model: "qwen4:35b-a3b",
            customBaseURL: "http://127.0.0.1:1" // guaranteed unreachable
        )
        let start = Date()
        let res = await judge.evaluateAnswer(
            category: "WORLD CAPITALS",
            cluePrompt: "The Eiffel Tower overlooks this European capital.",
            expectedAnswer: "Paris",
            acceptableAnswers: [],
            playerName: "Alice",
            playerTranscript: "What is Paris?",
            round: .single,
            strictness: .authentic,
            playerAlreadyUsedWarning: false,
            hostProfile: HostProfile(),
            matchContext: JudgeMatchContext(takesLeadIfCorrect: true),
            fastExactMatchEnabled: true,
            llmConfig: deadLocalCfg
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(res.verdict, .correct)
        XCTAssertFalse(res.usedFallback)
        XCTAssertTrue(res.hostResponse.contains("Alice"))
        XCTAssertTrue(res.hostResponse.lowercased().contains("lead"))
        XCTAssertLessThan(elapsed, 0.25, "Local exact-match Tier-1 fast path should resolve instantaneously")

        // 3. Prewarmable studio lines include player-personalized rulings & common studio cues
        let warmLines = HostProfile().prewarmableStudioLines(playerNames: ["Alice", "Bob"])
        XCTAssertTrue(warmLines.contains("Daily Double!"))
        XCTAssertTrue(warmLines.contains(where: { $0.contains("Alice") }))
        XCTAssertTrue(warmLines.contains(where: { $0.contains("Bob") }))

        // 4. Kokoro server script uses PrioritySynthLock so live speech always cuts ahead of prefetch
        let script = KokoroRuntimeManager.embeddedServerScript
        XCTAssertTrue(script.contains("PrioritySynthLock"))
        XCTAssertTrue(script.contains("acquire_live"))
        XCTAssertTrue(script.contains("acquire_background"))
    }

    func testVoiceClueSelectionHandlesSTTHomophonesLikeSexForSix() {
        let board = BundledBoards.openingNightBoard()
        let parser = VoiceCommandParser()
        let cats = board.singleRound
        let firstTitle = cats[0].title

        // "for sex" -> $600 (index 2), NOT $200 (index 0)!
        let m1 = parser.parseClueLocally(transcript: "\(firstTitle) for sex", categories: cats, lastCategoryIndex: nil)
        XCTAssertEqual(m1?.categoryIndex, 0)
        XCTAssertEqual(m1?.clueIndex, 2)

        // "sex hundred" -> $600 (index 2)
        let m2 = parser.parseClueLocally(transcript: "\(firstTitle) for sex hundred", categories: cats, lastCategoryIndex: nil)
        XCTAssertEqual(m2?.categoryIndex, 0)
        XCTAssertEqual(m2?.clueIndex, 2)

        // "for ate" -> $800 (index 3)
        let m3 = parser.parseClueLocally(transcript: "\(firstTitle) for ate", categories: cats, lastCategoryIndex: nil)
        XCTAssertEqual(m3?.categoryIndex, 0)
        XCTAssertEqual(m3?.clueIndex, 3)

        // "for fore" -> $400 (index 1)
        let m4 = parser.parseClueLocally(transcript: "\(firstTitle) for fore", categories: cats, lastCategoryIndex: nil)
        XCTAssertEqual(m4?.categoryIndex, 0)
        XCTAssertEqual(m4?.clueIndex, 1)

        // Unrecognized garbled value after "for" must NOT silently pick $200
        let m5 = parser.parseClueLocally(transcript: "\(firstTitle) for blargh", categories: cats, lastCategoryIndex: nil)
        XCTAssertNil(m5)

        // Single distinctive keyword shorthand (e.g. "soundtrack 2000" -> "HOLIDAY PREP SOUNDTRACK" $2000)
        func makeDoubleCat(_ title: String) -> TriviaCategory {
            TriviaCategory(
                title: title,
                clues: [400, 800, 1200, 1600, 2000].map { Clue(value: $0, prompt: "P\($0)", answer: "A\($0)") }
            )
        }
        let holidayCats = [
            makeDoubleCat("HOLIDAY PREP SOUNDTRACK"),
            makeDoubleCat("HOLIDAY MOVIES"),
            makeDoubleCat("WINTER TRADITIONS")
        ]
        let m6 = parser.parseClueLocally(transcript: "soundtrack 2000", categories: holidayCats, lastCategoryIndex: nil)
        XCTAssertEqual(m6?.categoryIndex, 0)
        XCTAssertEqual(m6?.clueIndex, 4)

        let m7 = parser.parseClueLocally(transcript: "soundtracks for 1200", categories: holidayCats, lastCategoryIndex: nil)
        XCTAssertEqual(m7?.categoryIndex, 0)
        XCTAssertEqual(m7?.clueIndex, 2)

        // Shared ambiguous keyword ("holiday 2000" matches both HOLIDAY categories) must NOT guess blindly
        let m8 = parser.parseClueLocally(transcript: "holiday 2000", categories: holidayCats, lastCategoryIndex: nil)
        XCTAssertNil(m8)

        // STT compound/phonetic slips like "primetime" or "prime time" for "RHYME TIME",
        // and split compounds like "sound track" for "HOLIDAY PREP SOUNDTRACK"
        let rhymeCats = [
            makeDoubleCat("RHYME TIME"),
            makeDoubleCat("WORLD CAPITALS"),
            makeDoubleCat("HOLIDAY PREP SOUNDTRACK")
        ]
        let m9 = parser.parseClueLocally(transcript: "primetime 400", categories: rhymeCats, lastCategoryIndex: nil)
        XCTAssertEqual(m9?.categoryIndex, 0)
        XCTAssertEqual(m9?.clueIndex, 0)

        let m10 = parser.parseClueLocally(transcript: "let's do primetime for 1200", categories: rhymeCats, lastCategoryIndex: nil)
        XCTAssertEqual(m10?.categoryIndex, 0)
        XCTAssertEqual(m10?.clueIndex, 2)

        let m11 = parser.parseClueLocally(transcript: "prime time for 800", categories: rhymeCats, lastCategoryIndex: nil)
        XCTAssertEqual(m11?.categoryIndex, 0)
        XCTAssertEqual(m11?.clueIndex, 1)

        let m12 = parser.parseClueLocally(transcript: "sound track 2000", categories: rhymeCats, lastCategoryIndex: nil)
        XCTAssertEqual(m12?.categoryIndex, 2)
        XCTAssertEqual(m12?.clueIndex, 4)
    }

    func testKokoroSpeechNormalizerFormatsDollarsYearsOrdinalsAndCaps() {
        // 1. Dollars & negative scores (Jeopardy broadcast style)
        XCTAssertEqual(
            KokoroSpeechNormalizer.normalize("You're up to $1,200, and Bob drops to -$400."),
            "You're up to twelve hundred dollars, and Bob drops to minus four hundred dollars."
        )
        XCTAssertEqual(
            KokoroSpeechNormalizer.normalize("For $2,000, this costs $19.99."),
            "For two thousand dollars, this costs nineteen dollars and ninety-nine cents."
        )

        // 2. Years, year ranges, decades, and measurement-unit disambiguation
        XCTAssertEqual(
            KokoroSpeechNormalizer.normalize("In 1969 and 1905, unlike 2004 or 2026."),
            "In nineteen sixty-nine and nineteen oh five, unlike two thousand four or twenty twenty-six."
        )
        XCTAssertEqual(
            KokoroSpeechNormalizer.normalize("From 1939–1945 during WWII in the 1940s and '90s."),
            "From nineteen thirty-nine to nineteen forty-five during World War Two in the nineteen forties and nineties."
        )
        XCTAssertEqual(
            KokoroSpeechNormalizer.normalize("The peak stands 1500 meters tall."),
            "The peak stands fifteen hundred meters tall."
        )

        // 3. Ordinals, percentages & decimals
        XCTAssertEqual(
            KokoroSpeechNormalizer.normalize("This 19th-century poet won 1st place with 98.6% approval and pi is 3.14."),
            "This nineteenth-century poet won first place with ninety-eight point six percent approval and pi is three point one four."
        )

        // 4. Shouting ALL-CAPS categories soften to Title Case while preserving acronyms like NASA & FBI
        XCTAssertEqual(
            KokoroSpeechNormalizer.normalize("ART & LITERATURE."),
            "Art and Literature."
        )
        XCTAssertEqual(
            KokoroSpeechNormalizer.normalize("NASA SPACE MISSIONS."),
            "NASA Space Missions."
        )
        XCTAssertEqual(
            KokoroSpeechNormalizer.normalize("POTPOURRI!"),
            "Potpourri!"
        )

        // 5. Host intro prompt explicitly includes accurate contestant count & names
        let multiPrompt = JudgeService.buildHostIntroPrompt(hostProfile: HostProfile(), boardTitle: "Opening Night", playerNames: ["Alice", "Bob"])
        XCTAssertTrue(multiPrompt.contains("2 contestants"))
        XCTAssertTrue(multiPrompt.contains("Alice and Bob"))
        XCTAssertTrue(multiPrompt.contains("NEVER say 'lone contestant'"))
        XCTAssertTrue(multiPrompt.contains("NEVER name, list, guess, or invent any specific category titles"))

        let soloPrompt = JudgeService.buildHostIntroPrompt(hostProfile: HostProfile(), boardTitle: "Opening Night", playerNames: ["Alice"])
        XCTAssertTrue(soloPrompt.contains("1 solo contestant: Alice"))

        let emptyPrompt = JudgeService.buildHostIntroPrompt(hostProfile: HostProfile(), boardTitle: "Opening Night", playerNames: [])
        XCTAssertTrue(emptyPrompt.contains("NEVER say 'lone contestant'"))
    }

    @MainActor
    func testPlayerSpokenNamePronunciationSubstitutionAndCleanup() throws {
        // 1. Whole-word TTS substitution keeps display spellings intact while replacing spoken names
        let p1 = Player(name: "Siobhan", spokenName: "Shuh-vawn")
        let p2 = Player(name: "Niamh", spokenName: "Neeve")
        let substituted = Player.applySpokenNameSubstitutions(
            to: "That's it, Siobhan! Niamh, you're up next—and Siobhan takes the lead!",
            players: [p1, p2]
        )
        XCTAssertEqual(
            substituted,
            "That's it, Shuh-vawn! Neeve, you're up next—and Shuh-vawn takes the lead!"
        )

        // 2. Phonetic cleanup strips natural spoken prefixes & rhyme explanations
        XCTAssertEqual(
            JudgeService.cleanPhoneticRespelling("It's pronounced Shuh-vawn, rhymes with dawn.", fallback: "Siobhan"),
            "Shuh-vawn"
        )
        XCTAssertEqual(
            JudgeService.cleanPhoneticRespelling("Call me Wah-keen!", fallback: "Joaquin"),
            "Wah-keen"
        )

        // 3. GameEngine stores spokenName without altering display name & applies it in spokenTextForTTS
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        let engine = GameEngine(settings: settings, initialBoard: BundledBoards.openingNightBoard())
        let joined = try engine.registerOrReconnectPlayer(
            existingId: nil,
            name: "Siobhan",
            colorHex: nil,
            signatureDataURL: nil,
            spokenName: "Shuh-vawn"
        ).get()
        XCTAssertEqual(joined.name, "Siobhan")
        XCTAssertEqual(joined.spokenName, "Shuh-vawn")
        XCTAssertEqual(engine.spokenTextForTTS("Right you are, Siobhan."), "Right you are, Shuh-vawn.")

        // 4. Mobile podium HTML includes teach/test pronunciation controls & localStorage persistence
        let mobileHTML = WebAssets.phoneControllerHTML()
        XCTAssertTrue(mobileHTML.contains("teach_name_pronunciation"))
        XCTAssertTrue(mobileHTML.contains("test_name_pronunciation"))
        XCTAssertTrue(mobileHTML.contains("peril_player_spoken_name"))
    }

    @MainActor
    func testGamePauseFreezesTimersBlocksBuzzAndResumesCleanly() throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil)
        )
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Alice", colorHex: nil, signatureDataURL: nil).get()
        XCTAssertFalse(engine.canPause, "Cannot pause in lobby")

        engine.startGame()
        engine.skipRoundIntro()
        XCTAssertTrue(engine.canPause)

        // Open a clue and open buzzers
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: p1.id)
        if engine.phase == .dailyDoubleIntro || engine.phase == .dailyDoubleWager {
            engine.submitDailyDoubleWager(playerId: p1.id, wager: 200)
        }
        engine.hostForceOpenBuzzers()
        XCTAssertEqual(engine.phase, .buzzersOpen)
        XCTAssertNotNil(engine.activeClue?.answerDeadlineEpochMs)

        // Pause freezes deadline & blocks buzz-ins
        engine.pauseGame()
        XCTAssertTrue(engine.isPaused)
        XCTAssertNil(engine.activeClue?.answerDeadlineEpochMs)
        XCTAssertTrue(engine.makePublicSnapshot().isPaused)

        engine.handleBuzz(playerId: p1.id)
        XCTAssertEqual(engine.phase, .buzzersOpen, "Buzz-in must be ignored while paused")

        // Resume restores countdown & allows buzzing again
        engine.resumeGame()
        XCTAssertFalse(engine.isPaused)
        XCTAssertNotNil(engine.activeClue?.answerDeadlineEpochMs)
        XCTAssertFalse(engine.makePublicSnapshot().isPaused)

        engine.handleBuzz(playerId: p1.id)
        XCTAssertEqual(engine.phase, .playerAnswering)

        // Web surfaces include pause UI and Host Remote toggle_pause
        XCTAssertTrue(WebAssets.phoneControllerHTML().contains("state.isPaused"))
        XCTAssertTrue(WebAssets.tvBoardHTML().contains("state.isPaused"))
        XCTAssertTrue(WebAssets.hostRemoteHTML().contains("toggle_pause"))
    }

    @MainActor
    func testRestartAndResumeSavedGameSessionAcrossAppRelaunch() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("peril-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let sessionURL = tmpDir.appendingPathComponent("saved_session.json")

        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false

        // 1. Start a game, score points, consume a tile, and open an unfinished second tile (simulating crash mid-clue)
        let engine1 = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil),
            savedSessionURL: sessionURL
        )
        let originalToken = engine1.hostToken
        let p1 = try engine1.registerOrReconnectPlayer(existingId: nil, name: "Siobhan", colorHex: "#00D2FF", signatureDataURL: nil, spokenName: "Shuh-vawn").get()
        let p2 = try engine1.registerOrReconnectPlayer(existingId: nil, name: "Bob", colorHex: "#FF5A7E", signatureDataURL: nil).get()
        engine1.startGame()
        engine1.skipRoundIntro()
        engine1.hostAdjustScore(playerId: p1.id, delta: 1200)
        engine1.hostAdjustScore(playerId: p2.id, delta: -400)
        engine1.hostGiveBoardControl(toPlayerId: p2.id)

        // Complete clue (0, 0) via select + return to board, then open clue (0, 1) without finishing it
        engine1.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: p2.id)
        engine1.hostReturnToBoard()
        engine1.selectClue(categoryIndex: 0, clueIndex: 1, byPlayerId: p2.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessionURL.path))

        // 2. Simulate full app restart by instantiating a brand new GameEngine pointing at the same session file
        let engine2 = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil),
            savedSessionURL: sessionURL
        )
        XCTAssertEqual(engine2.phase, .lobby)
        XCTAssertNotNil(engine2.resumableSession)
        XCTAssertEqual(engine2.hostToken, originalToken, "Host Remote token should persist across restart")
        XCTAssertNotNil(engine2.makePublicSnapshot().resumableSessionSummary)

        // 3. Resume saved game: scores, spokenName, board control, used tile (0,0), and restored unfinished tile (0,1)
        engine2.resumeSavedSession()
        XCTAssertEqual(engine2.phase, .board)
        XCTAssertNil(engine2.resumableSession)
        XCTAssertEqual(engine2.players.count, 2)
        XCTAssertEqual(engine2.player(id: p1.id)?.score, 1200)
        XCTAssertEqual(engine2.player(id: p1.id)?.spokenName, "Shuh-vawn")
        XCTAssertEqual(engine2.player(id: p2.id)?.score, -400)
        XCTAssertEqual(engine2.selectingPlayerId, p2.id)
        XCTAssertTrue(engine2.activeSingleCategories[0].clues[0].isUsed, "Completed clue stays used")
        XCTAssertFalse(engine2.activeSingleCategories[0].clues[1].isUsed, "Unfinished mid-clue tile is restored cleanly")

        // 4. Explicit reset to lobby clears the saved session file
        engine2.resetToLobby(keepPlayers: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionURL.path))
        XCTAssertTrue(WebAssets.hostRemoteHTML().contains("resume_saved_game"))
    }

    @MainActor
    func testHostCreditCorrectAllowsChoosingSpecificPlayerWithAccurateScoreMath() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.geminiAPIKey = ""
        settings.openAIAPIKey = ""
        settings.anthropicAPIKey = ""
        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil),
            savedSessionURL: nil
        )
        let alice = try engine.registerOrReconnectPlayer(existingId: nil, name: "Alice", colorHex: "#00D2FF", signatureDataURL: nil).get()
        let bob = try engine.registerOrReconnectPlayer(existingId: nil, name: "Bob", colorHex: "#FF5A7E", signatureDataURL: nil).get()

        engine.startGame()
        engine.skipRoundIntro()
        XCTAssertEqual(engine.phase, .board)

        // Pick a $400 clue (row 1)
        let value1 = engine.activeSingleCategories[0].clues[1].value
        engine.selectClue(categoryIndex: 0, clueIndex: 1)
        engine.hostForceOpenBuzzers()

        // Alice buzzes and misses (-$400)
        engine.handleBuzz(playerId: alice.id)
        engine.evaluatePlayerResponse(playerId: alice.id, audioData: nil, mimeType: nil, textAnswer: "What is completely wrong?")
        for _ in 0..<25 {
            if engine.player(id: alice.id)?.score == -value1 { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(engine.player(id: alice.id)?.score, -value1)

        // Reopen buzzers for rebound; Bob buzzes and also misses (-$400)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: bob.id)
        engine.evaluatePlayerResponse(playerId: bob.id, audioData: nil, mimeType: nil, textAnswer: "What is also wrong?")
        for _ in 0..<25 {
            if engine.player(id: bob.id)?.score == -value1 { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(engine.player(id: bob.id)?.score, -value1)
        XCTAssertEqual(engine.activeClue?.lastAnsweredPlayerId, bob.id, "Last answered was Bob")

        // Return to board so we test restoring from lastCompletedClue too
        engine.hostReturnToBoard()
        XCTAssertEqual(engine.phase, .board)
        let snap1 = engine.makePublicSnapshot()
        XCTAssertTrue(snap1.canCreditLastClue)
        XCTAssertEqual(snap1.lastClueAwardedDeltas?[alice.id], -value1)
        XCTAssertEqual(snap1.lastClueAwardedDeltas?[bob.id], -value1)

        // Host specifically chooses ALICE for Credit Correct!
        engine.hostOverrideLastVerdict(accept: true, playerId: alice.id)
        XCTAssertEqual(engine.player(id: alice.id)?.score, value1, "Alice's -$400 penalty should flip to +$400 (+$800 net)")
        XCTAssertEqual(engine.player(id: alice.id)?.stats.correctCount, 1)
        XCTAssertEqual(engine.player(id: alice.id)?.stats.incorrectCount, 0)
        XCTAssertEqual(engine.player(id: bob.id)?.score, -value1, "Bob's score should remain untouched")
        XCTAssertEqual(engine.selectingPlayerId, alice.id, "Alice gets board control")

        // Now test a clue where NOBODY answered (skipped back to board), then host credits Bob!
        engine.hostReturnToBoard()
        let value2 = engine.activeSingleCategories[0].clues[2].value
        engine.selectClue(categoryIndex: 0, clueIndex: 2)
        engine.hostReturnToBoard()
        XCTAssertEqual(engine.phase, .board)
        XCTAssertTrue(engine.makePublicSnapshot().canCreditLastClue, "Skipped clue should still allow crediting a player")

        engine.hostOverrideLastVerdict(accept: true, playerId: bob.id)
        XCTAssertEqual(engine.player(id: bob.id)?.score, -value1 + value2, "Bob had 0 prior delta on this clue, so he gets exactly +value2")
        XCTAssertEqual(engine.selectingPlayerId, bob.id)

        // Idempotent if clicked again for the same player on the same clue
        engine.hostOverrideLastVerdict(accept: true, playerId: bob.id)
        XCTAssertEqual(engine.player(id: bob.id)?.score, -value1 + value2, "Should not double-credit the same player")

        // Host Remote HTML includes the player picker
        let remoteHTML = WebAssets.hostRemoteHTML()
        XCTAssertTrue(remoteHTML.contains("creditCorrectBtn"))
        XCTAssertTrue(remoteHTML.contains("data-credit"))
    }

    @MainActor
    func testPlayerOccupationFormattingAndFullShowContestantIntro() throws {
        // 1. Smart article / acronym / preposition phrasing
        XCTAssertEqual(Player.formatOccupationPhrase("Software engineer from Seattle"), "A software engineer from Seattle")
        XCTAssertEqual(Player.formatOccupationPhrase("Architect from Denver"), "An architect from Denver")
        XCTAssertEqual(Player.formatOccupationPhrase("AI researcher"), "An AI researcher")
        XCTAssertEqual(Player.formatOccupationPhrase("UX designer"), "A UX designer")
        XCTAssertEqual(Player.formatOccupationPhrase("Honest mechanic"), "An honest mechanic")
        XCTAssertEqual(Player.formatOccupationPhrase("University professor"), "A university professor")
        XCTAssertEqual(Player.formatOccupationPhrase("From Austin, Texas"), "From Austin, Texas")
        XCTAssertEqual(Player.formatOccupationPhrase("a retired librarian!"), "A retired librarian")
        XCTAssertNil(Player.formatOccupationPhrase("   "))

        // 1b. Full state/province/city/career abbreviation expansion for natural broadcast speech
        XCTAssertEqual(
            Player.formatOccupationPhrase("Sr. SWE from SF, CA"),
            "A senior software engineer from San Francisco, California"
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("Asst. Prof. from St. Louis, MO"),
            "An assistant professor from Saint Louis, Missouri"
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("RN from Portland, or"),
            "A registered nurse from Portland, Oregon"
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("AI researcher from Austin TX"),
            "An AI researcher from Austin, Texas"
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("Chef from New Orleans, LA"),
            "A chef from New Orleans, Louisiana"
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("Actor from LA"),
            "An actor from Los Angeles"
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("VP of Eng. from Brooklyn, NY"),
            "A vice president of engineering from Brooklyn, New York"
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("Engineer from Boston, Mass."),
            "An engineer from Boston, Massachusetts"
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("Designer from Toronto, ON"),
            "A designer from Toronto, Ontario"
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("HS teacher from Ft. Worth, TX"),
            "A high school teacher from Fort Worth, Texas"
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("Attorney from Washington, DC"),
            "An attorney from Washington, D.C."
        )
        XCTAssertEqual(
            Player.formatOccupationPhrase("Writer, or editor from NYC"),
            "A writer, or editor from New York City"
        )

        // 2. Roll call skipped when no contestant entered a career/bio
        let plain1 = Player(name: "Shawn")
        let plain2 = Player(name: "Maya")
        XCTAssertTrue(Player.buildContestantIntroSequence(players: [plain1, plain2]).isEmpty)

        // 3. Full Jeopardy-style roll call when any contestant provides a career/bio
        let p1 = Player(name: "Siobhan", spokenName: "Shuh-vawn", occupation: "Software engineer from San Francisco")
        let p2 = Player(name: "Maya", occupation: "Pediatric nurse from Austin")
        let beats = Player.buildContestantIntroSequence(players: [p1, p2])
        XCTAssertEqual(beats.count, 3)
        XCTAssertNil(beats[0].playerId)
        XCTAssertEqual(beats[0].line, "This is Peril! Let's meet tonight's contestants!")
        XCTAssertEqual(beats[1].playerId, p1.id)
        XCTAssertEqual(beats[1].line, "A software engineer from San Francisco — Siobhan!")
        XCTAssertEqual(beats[2].playerId, p2.id)
        XCTAssertEqual(beats[2].line, "And a pediatric nurse from Austin — Maya!")

        // Spoken name substitution still applies to the announcer line
        let spokenBeat = Player.applySpokenNameSubstitutions(to: beats[1].line, players: [p1, p2])
        XCTAssertEqual(spokenBeat, "A software engineer from San Francisco — Shuh-vawn!")

        // Mixed case: one player with bio, second player left blank
        let mixed = Player.buildContestantIntroSequence(players: [p1, plain2])
        XCTAssertEqual(mixed.count, 3)
        XCTAssertEqual(mixed[2].line, "And competing at podium two — Maya!")

        // Solo player uses singular opener
        let solo = Player.buildContestantIntroSequence(players: [p1])
        XCTAssertEqual(solo.count, 2)
        XCTAssertEqual(solo[0].line, "This is Peril! Let's meet tonight's contestant!")
        XCTAssertEqual(solo[1].line, "A software engineer from San Francisco — Siobhan!")

        // 4. Engine registration + live lobby update + host intro handoff prompt
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil),
            savedSessionURL: nil
        )
        let joined = try engine.registerOrReconnectPlayer(
            existingId: nil,
            name: "Shawn",
            colorHex: "#00D2FF",
            signatureDataURL: nil,
            occupation: "Software engineer from Seattle"
        ).get()
        XCTAssertEqual(engine.player(id: joined.id)?.occupation, "Software engineer from Seattle")

        engine.setPlayerOccupation(playerId: joined.id, occupation: "Jazz pianist from Chicago")
        XCTAssertEqual(engine.player(id: joined.id)?.occupation, "Jazz pianist from Chicago")

        let handoffPrompt = JudgeService.buildHostIntroPrompt(
            hostProfile: settings.activeHostProfile,
            boardTitle: "Classic Night",
            playerNames: ["Shawn", "Maya"],
            contestantsAlreadyIntroduced: true
        )
        XCTAssertTrue(handoffPrompt.contains("announcer just introduced"))

        // 5. Phone + TV HTML include occupation inputs and spotlight rendering
        let phoneHTML = WebAssets.phoneControllerHTML()
        XCTAssertTrue(phoneHTML.contains("occupationInput"))
        XCTAssertTrue(phoneHTML.contains("lobbyOccupationInput"))
        XCTAssertTrue(phoneHTML.contains("set_occupation"))
        XCTAssertTrue(phoneHTML.contains("peril_player_occupation"))
        XCTAssertTrue(WebAssets.tvBoardHTML().contains("introSpotlightPlayerId"))
    }

    @MainActor
    func testHostedWebRTCChunkingSettingsAndTransportMarkup() {
        // 1. Small payloads pass through without chunking
        let small = "{\"type\":\"buzz\"}"
        let smallFrames = WebRTCChunkCodec.encode(small, chunkSize: 100)
        XCTAssertEqual(smallFrames, [small])

        // 2. Large payloads (e.g. mic WAV or photo clue) chunk and reassemble cleanly even out of order
        let large = String(repeating: "PERIL12345", count: 12_000) // 120 KB
        let frames = WebRTCChunkCodec.encode(large, chunkSize: 36_000)
        XCTAssertEqual(frames.count, 4)
        let assembler = WebRTCChunkAssembler()
        XCTAssertNil(assembler.ingest(frames[2]))
        XCTAssertNil(assembler.ingest(frames[0]))
        XCTAssertNil(assembler.ingest(frames[3]))
        let reassembled = assembler.ingest(frames[1])
        XCTAssertEqual(reassembled, large)

        // 3. Hosted room defaults and rotation in SettingsStore
        let settings = SettingsStore(persistToDisk: false)
        XCTAssertTrue(settings.hostedJoinEnabled)
        XCTAssertEqual(settings.hostedRelayBaseURL, "https://play.whatisperil.tv")
        let initialRoom = settings.hostedRoomId
        let initialSecret = settings.hostedRoomSecret
        XCTAssertGreaterThanOrEqual(initialRoom.count, 8)
        XCTAssertGreaterThanOrEqual(initialSecret.count, 32)
        settings.rotateHostedRoom()
        XCTAssertNotEqual(settings.hostedRoomId, initialRoom)
        XCTAssertNotEqual(settings.hostedRoomSecret, initialSecret)

        // 4. All three web surfaces inject the Direct-LAN WebRTC + fallback transport layer
        for html in [WebAssets.phoneControllerHTML(), WebAssets.tvBoardHTML(), WebAssets.hostRemoteHTML()] {
            XCTAssertTrue(html.contains("window.createPerilTransport"))
            XCTAssertTrue(html.contains("RTCPeerConnection"))
            XCTAssertTrue(html.contains("webrtc_direct"))
            XCTAssertTrue(html.contains("fetch_asset"))
        }

        // 5. Host Remote includes live AirPlay display & audio controls
        let remoteHTML = WebAssets.hostRemoteHTML()
        XCTAssertTrue(remoteHTML.contains("host_airplay"))
        XCTAssertTrue(remoteHTML.contains("airplay_set_display"))
        XCTAssertTrue(remoteHTML.contains("airplay_set_audio"))
        XCTAssertTrue(remoteHTML.contains("airplay_refresh"))
    }

    @MainActor
    func testNamedSaveSlotsSaveAndExitAndLoadAcrossRestart() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("peril-slots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let savesDir = tmpDir.appendingPathComponent("SavedGames", isDirectory: true)

        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false

        let engine1 = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil),
            savedSessionURL: nil,
            savedGamesDirectory: savesDir
        )
        let alice = try engine1.registerOrReconnectPlayer(
            existingId: nil, name: "Alice", colorHex: "#00D2FF", signatureDataURL: nil, occupation: "Chef from Austin, TX"
        ).get()
        let bob = try engine1.registerOrReconnectPlayer(
            existingId: nil, name: "Bob", colorHex: "#FF5A7E", signatureDataURL: nil
        ).get()

        engine1.startGame()
        engine1.skipRoundIntro()
        engine1.selectClue(categoryIndex: 0, clueIndex: 0)
        engine1.hostReturnToBoard()
        engine1.hostAdjustScore(playerId: alice.id, delta: 1400)
        engine1.hostAdjustScore(playerId: bob.id, delta: 600)
        engine1.hostGiveBoardControl(toPlayerId: bob.id)

        // 1. Save named slot 1 while keeping game alive
        let slot1 = try XCTUnwrap(engine1.saveGameToSlot(name: "Christmas Eve Round 1"))
        XCTAssertEqual(slot1.name, "Christmas Eve Round 1")
        XCTAssertEqual(engine1.savedGameSlots.count, 1)
        XCTAssertEqual(engine1.phase, .board)

        // 2. Play another tile, change scores, then Save & Exit to Lobby as slot 2
        engine1.selectClue(categoryIndex: 0, clueIndex: 1)
        engine1.hostReturnToBoard()
        engine1.hostAdjustScore(playerId: bob.id, delta: 1000)
        let slot2 = try XCTUnwrap(engine1.saveAndReturnToLobby(name: "After Tile 2"))
        XCTAssertEqual(engine1.phase, .lobby)
        XCTAssertEqual(engine1.savedGameSlots.count, 2)
        XCTAssertEqual(engine1.player(id: alice.id)?.score, 0, "Returning to lobby resets live scores while preserving slots")

        // 3. Relaunch engine pointing to the same SavedGames folder — both slots load!
        let engine2 = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil),
            savedSessionURL: nil,
            savedGamesDirectory: savesDir
        )
        XCTAssertEqual(engine2.savedGameSlots.count, 2)
        XCTAssertEqual(engine2.makePublicSnapshot().savedGames?.count, 2)

        // 4. Load Slot 1 and verify exact point-in-time state (tile 0 used, tile 1 NOT used, Bob at $600)
        engine2.loadSavedGameSlot(id: slot1.id)
        XCTAssertEqual(engine2.phase, .board)
        XCTAssertEqual(engine2.player(id: alice.id)?.score, 1400)
        XCTAssertEqual(engine2.player(id: alice.id)?.occupation, "Chef from Austin, TX")
        XCTAssertEqual(engine2.player(id: bob.id)?.score, 600)
        XCTAssertEqual(engine2.selectingPlayerId, bob.id)
        XCTAssertTrue(engine2.activeSingleCategories[0].clues[0].isUsed)
        XCTAssertFalse(engine2.activeSingleCategories[0].clues[1].isUsed)

        // 5. Delete Slot 2 and verify removal from disk & memory
        engine2.deleteSavedGameSlot(id: slot2.id)
        XCTAssertEqual(engine2.savedGameSlots.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: savesDir.appendingPathComponent("\(slot2.id).json").path))

        // 6. Host Remote includes save/load controls
        let remoteHTML = WebAssets.hostRemoteHTML()
        XCTAssertTrue(remoteHTML.contains("save_game"))
        XCTAssertTrue(remoteHTML.contains("save_and_lobby"))
        XCTAssertTrue(remoteHTML.contains("load_saved_game"))
        XCTAssertTrue(remoteHTML.contains("delete_saved_game"))
    }

    func testSmallModelBoardGenerationWarningDetection() {
        // Small models (<14B) should warn against AI board generation
        XCTAssertEqual(LocalModelRecommender.estimatedParametersB(for: "qwen3.5:4b"), 4.0)
        XCTAssertEqual(LocalModelRecommender.estimatedParametersB(for: "qwen3.5:9b"), 9.0)
        XCTAssertEqual(LocalModelRecommender.estimatedParametersB(for: "llama3.2:3b"), 3.0)
        XCTAssertEqual(LocalModelRecommender.estimatedParametersB(for: "phi4-mini"), 3.8)
        XCTAssertEqual(LocalModelRecommender.estimatedParametersB(for: "gemma3:latest"), 4.0)
        XCTAssertEqual(LocalModelRecommender.estimatedParametersB(for: "gemma3:12b"), 12.0)

        XCTAssertNotNil(LocalModelRecommender.boardGenerationWarning(provider: .ollama, modelId: "qwen3.5:4b"))
        XCTAssertNotNil(LocalModelRecommender.boardGenerationWarning(provider: .lmStudio, modelId: "qwen/qwen3.5-9b"))
        XCTAssertNotNil(LocalModelRecommender.boardGenerationWarning(provider: .ollama, modelId: "llama3.2"))
        XCTAssertNotNil(LocalModelRecommender.boardGenerationWarning(provider: .ollama, modelId: "gemma3:12b"))

        // Larger local models (>=14B, MoE totals like 35b-a3b / 8x7b) and cloud flagships should NOT warn
        XCTAssertEqual(LocalModelRecommender.estimatedParametersB(for: "qwen4:35b-a3b"), 35.0)
        XCTAssertEqual(LocalModelRecommender.estimatedParametersB(for: "mixtral:8x7b"), 56.0)
        XCTAssertEqual(LocalModelRecommender.estimatedParametersB(for: "qwen3.5:14b"), 14.0)

        XCTAssertNil(LocalModelRecommender.boardGenerationWarning(provider: .ollama, modelId: "qwen3.5:14b"))
        XCTAssertNil(LocalModelRecommender.boardGenerationWarning(provider: .ollama, modelId: "qwen3.8:27b"))
        XCTAssertNil(LocalModelRecommender.boardGenerationWarning(provider: .ollama, modelId: "qwen4:35b-a3b"))
        XCTAssertNil(LocalModelRecommender.boardGenerationWarning(provider: .openai, modelId: "gpt-6-luna"))
        XCTAssertNil(LocalModelRecommender.boardGenerationWarning(provider: .gemini, modelId: "gemini-4-neon"))

        XCTAssertTrue(WebAssets.hostRemoteHTML().contains("boardGenModelWarning"))
    }

    @MainActor
    func testSmartBoardWriterVsFastLocalJudgeResolution() {
        // 1. Hardware-aware fast local judge recommendations prioritize low-latency models
        XCTAssertEqual(LocalModelRecommender.recommendedFastJudge(for: .ollama, memoryGB: 64).modelId, "qwen4:35b-a3b")
        XCTAssertEqual(LocalModelRecommender.recommendedFastJudge(for: .lmStudio, memoryGB: 48).modelId, "qwen/qwen4-35b-a3b")
        XCTAssertEqual(LocalModelRecommender.recommendedFastJudge(for: .ollama, memoryGB: 24).modelId, "qwen3.5:9b")
        XCTAssertEqual(LocalModelRecommender.recommendedFastJudge(for: .ollama, memoryGB: 16).modelId, "qwen3.5:9b")
        XCTAssertEqual(LocalModelRecommender.recommendedFastJudge(for: .ollama, memoryGB: 8).modelId, "qwen3.5:4b")

        // 2. Fast local judge (Ollama qwen3.5:4b) + configured cloud key -> Smart Auto writes boards with Claude, judges locally, zero warning!
        let settings = SettingsStore(persistToDisk: false)
        settings.geminiAPIKey = ""
        settings.openAIAPIKey = ""
        settings.chatGPTOAuthSession = nil
        settings.anthropicAPIKey = ""
        settings.customLLMAPIKey = ""
        settings.useBasetenCLI = false

        settings.llmProvider = .ollama
        settings.ollamaModel = "qwen3.5:4b"
        settings.boardWriterMode = .smartAuto
        settings.anthropicAPIKey = "sk-ant-test-key"

        let judgeCfg = settings.makeActiveLLMConfig()
        XCTAssertEqual(judgeCfg.provider, .ollama)
        XCTAssertEqual(judgeCfg.model, "qwen3.5:4b")

        let writerCfg = settings.makeBoardWriterLLMConfig()
        XCTAssertEqual(writerCfg?.provider, .anthropic)
        XCTAssertEqual(writerCfg?.model, LLMProviderKind.anthropic.defaultBoardWriterModel)
        XCTAssertNil(settings.smallModelBoardWarning, "Smart cloud writer clears small-local-judge warning")

        // 3. Fast cloud judge defaults (gemini-helium / gpt-6-luna) automatically upgrade to frontier models for writing boards
        settings.anthropicAPIKey = ""
        settings.llmProvider = .gemini
        settings.geminiAPIKey = "AIza-test-key"
        settings.geminiModel = "gemini-helium"
        XCTAssertEqual(settings.makeActiveLLMConfig().model, "gemini-helium")
        XCTAssertEqual(settings.makeBoardWriterLLMConfig()?.model, "gemini-4-neon")

        settings.llmProvider = .openai
        settings.openAIAuthMode = .apiKey
        settings.openAIAPIKey = "sk-openai-test"
        settings.openAIModel = "gpt-6-luna"
        XCTAssertEqual(settings.makeActiveLLMConfig().model, "gpt-6-luna")
        XCTAssertEqual(settings.makeBoardWriterLLMConfig()?.model, "gpt-6.3-astra")

        // 4. 100% local setup with no cloud keys falls back to local model and surfaces small-model warning
        settings.geminiAPIKey = ""
        settings.openAIAPIKey = ""
        settings.llmProvider = .ollama
        settings.ollamaModel = "qwen3.5:4b"
        XCTAssertEqual(settings.makeBoardWriterLLMConfig()?.provider, .ollama)
        XCTAssertEqual(settings.makeBoardWriterLLMConfig()?.model, "qwen3.5:4b")
        XCTAssertNotNil(settings.smallModelBoardWarning)

        // 5. Explicit .sameAsJudge and .custom modes override .smartAuto
        settings.geminiAPIKey = "AIza-test-key"
        settings.boardWriterMode = .sameAsJudge
        XCTAssertEqual(settings.makeBoardWriterLLMConfig()?.provider, .ollama)
        XCTAssertNotNil(settings.smallModelBoardWarning)

        settings.boardWriterMode = .custom
        settings.boardWriterProvider = .gemini
        settings.boardWriterModel = "gemini-4-carbon"
        XCTAssertEqual(settings.makeBoardWriterLLMConfig()?.provider, .gemini)
        XCTAssertEqual(settings.makeBoardWriterLLMConfig()?.model, "gemini-4-carbon")
        XCTAssertNil(settings.smallModelBoardWarning)
    }

    @MainActor
    func testAIPlayersSoloPlayWageringAndBackwardCompatibility() async throws {
        // 1. Legacy Player JSON without isAI / aiDifficulty decodes cleanly as human
        let legacyJSON = """
        {"id":"p-legacy","name":"Shawn","colorHex":"#F5B700","score":1200,"isConnected":true,"usedSingleRoundPhrasingWarning":false,"stats":{"correctCount":2,"incorrectCount":0,"buzzWins":2,"earlyBuzzLockouts":0}}
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(Player.self, from: legacyJSON)
        XCTAssertFalse(decodedLegacy.isAI)
        XCTAssertNil(decodedLegacy.aiDifficulty)

        // 2. Solo human + fillWithAIPlayers creates a classic 3-player game with unique roster bios
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .gemini
        settings.geminiAPIKey = ""
        settings.openAIAPIKey = ""
        settings.chatGPTOAuthSession = nil
        settings.anthropicAPIKey = ""
        settings.customLLMAPIKey = ""
        settings.useBasetenCLI = false

        let board = GameBoard(
            title: "Solo AI Test Board",
            description: "Tests AI board selection, buzzing, DD, and Final Peril",
            singleRound: [
                TriviaCategory(title: "WORLD CAPITALS", clues: [
                    Clue(value: 200, prompt: "This French capital sits on the Seine.", answer: "Paris"),
                    Clue(value: 400, prompt: "This Japanese capital is home to Shibuya.", answer: "Tokyo", isDailyDouble: true),
                    Clue(value: 600, prompt: "This Italian capital contains Vatican City.", answer: "Rome")
                ])
            ],
            doubleRound: [
                TriviaCategory(title: "SCIENCE", clues: [
                    Clue(value: 400, prompt: "H2O is the chemical formula for this liquid.", answer: "Water")
                ])
            ],
            finalClue: FinalClue(category: "AUTHORS", prompt: "This author wrote Pride and Prejudice.", answer: "Jane Austen")
        )

        let engine = GameEngine(settings: settings, initialBoard: board)
        engine.aiTimingScale = 0.02
        engine.aiForcedKnowledgeOutcome = true

        let human = try engine.registerOrReconnectPlayer(
            existingId: nil, name: "Shawn", colorHex: "#F5B700", signatureDataURL: nil
        ).get()
        let addedAIs = engine.fillWithAIPlayers(targetCount: 3, difficulty: .club)
        XCTAssertEqual(addedAIs.count, 2)
        XCTAssertEqual(engine.players.count, 3)
        XCTAssertTrue(addedAIs[0].isAI)
        XCTAssertEqual(addedAIs[0].aiDifficulty, .club)
        XCTAssertNotEqual(addedAIs[0].name, addedAIs[1].name)
        XCTAssertTrue(addedAIs[0].hasOccupation)

        // Updating AI difficulty works live
        engine.setAIPlayerDifficulty(playerId: addedAIs[0].id, difficulty: .champion)
        XCTAssertEqual(engine.player(id: addedAIs[0].id)?.aiDifficulty, .champion)

        // 3. AI with board control automatically selects a clue, buzzes in, answers, and scores!
        engine.startGame()
        engine.skipRoundIntro()
        engine.hostGiveBoardControl(toPlayerId: addedAIs[0].id)

        // Wait for AI pick (200) -> clue reading -> buzzers open -> AI buzz -> AI answer -> scored!
        var scored = false
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            if (engine.player(id: addedAIs[0].id)?.score ?? 0) > 0 || (engine.player(id: addedAIs[1].id)?.score ?? 0) > 0 {
                scored = true
                break
            }
        }
        XCTAssertTrue(scored, "AI player should autonomously pick a clue, buzz in, and score")
        XCTAssertTrue(engine.activeSingleCategories[0].clues.contains(where: \.isUsed), "AI should mark its chosen clue as used")

        // 4. AI Daily Double: AI wagers automatically and answers
        engine.hostReturnToBoard()
        engine.hostGiveBoardControl(toPlayerId: addedAIs[0].id)
        let scoreBeforeDD = engine.player(id: addedAIs[0].id)?.score ?? 0
        engine.selectClue(categoryIndex: 0, clueIndex: 1, byPlayerId: addedAIs[0].id)
        var ddResolved = false
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            if (engine.player(id: addedAIs[0].id)?.score ?? 0) > scoreBeforeDD {
                ddResolved = true
                break
            }
        }
        XCTAssertTrue(ddResolved, "AI player should automatically wager and answer on a Daily Double")

        // 5. Final Peril: AI players automatically lock wagers & submit answers while human stays in control
        engine.hostAdjustScore(playerId: human.id, delta: 2000)
        engine.hostAdjustScore(playerId: addedAIs[1].id, delta: 800)
        engine.beginFinalPeril()
        try await Task.sleep(for: .milliseconds(250))

        // Both AI players should have locked wagers, waiting only for human's wager
        XCTAssertEqual(engine.phase, .finalCategoryWager)
        XCTAssertNotNil(engine.finalContext?.submissions[addedAIs[0].id]?.wager)
        XCTAssertNotNil(engine.finalContext?.submissions[addedAIs[1].id]?.wager)
        XCTAssertNil(engine.finalContext?.submissions[human.id]?.wager)

        // Human submits wager -> enters Final Clue -> AI players automatically submit answers
        engine.submitFinalWager(playerId: human.id, wager: 1000)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(engine.phase, .finalClueAnswering)
        XCTAssertEqual(engine.finalContext?.submissions[addedAIs[0].id]?.responseText, "Who is Jane Austen?")
        XCTAssertEqual(engine.finalContext?.submissions[addedAIs[1].id]?.responseText, "Who is Jane Austen?")

        // 6. Host Remote includes solo AI opponent controls
        let remoteHTML = WebAssets.hostRemoteHTML()
        XCTAssertTrue(remoteHTML.contains("add_ai_player"))
        XCTAssertTrue(remoteHTML.contains("fill_ai_players"))
    }

    @MainActor
    func testAIContestantsAlwaysUseVoicesDistinctFromHostAndEachOther() {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        let engine = GameEngine(settings: settings)
        let ais = engine.fillWithAIPlayers(targetCount: 3, difficulty: .club)
        XCTAssertEqual(ais.count, 3)

        // 1. Kokoro single voice & Kokoro blend (am_michael+bm_george): no AI may share any host voice token
        settings.ttsProvider = .kokoro
        settings.kokoroBaseURL = "http://127.0.0.1:8880"
        settings.kokoroVoiceId = "am_michael+bm_george"
        let kokoroVoices = ais.map { engine.aiVoiceConfig(for: $0).voiceId }
        XCTAssertEqual(Set(kokoroVoices).count, 3, "Each AI contestant gets its own distinct Kokoro voice")
        for v in kokoroVoices {
            XCTAssertNotEqual(v.lowercased(), "am_michael")
            XCTAssertNotEqual(v.lowercased(), "bm_george")
            XCTAssertNotEqual(v.lowercased(), "am_michael+bm_george")
        }

        // Switching host to one of the AI's previous voices immediately reassigns the AI away from it
        settings.kokoroVoiceId = kokoroVoices[0]
        let updatedVoice0 = engine.aiVoiceConfig(for: ais[0]).voiceId
        XCTAssertNotEqual(updatedVoice0.lowercased(), kokoroVoices[0].lowercased())

        // 2. OpenAI Audio: distinct from host AND uses contestant style instructions (not host persona)
        settings.ttsProvider = .openAI
        settings.openAIAPIKey = "sk-test"
        settings.openAITTSVoiceId = "cedar"
        let openAIVoices = ais.map { engine.aiVoiceConfig(for: $0) }
        XCTAssertEqual(Set(openAIVoices.map(\.voiceId)).count, 3)
        for cfg in openAIVoices {
            XCTAssertNotEqual(cfg.voiceId.lowercased(), "cedar")
            XCTAssertTrue(cfg.styleInstructions.lowercased().contains("contestant"))
        }

        // 3. ElevenLabs: distinct from host & each other
        settings.ttsProvider = .elevenLabs
        settings.elevenLabsAPIKey = "el-test"
        settings.elevenLabsVoiceId = ElevenLabsVoice.recommendedPresets[0].id
        let elVoices = ais.map { engine.aiVoiceConfig(for: $0).voiceId }
        XCTAssertEqual(Set(elVoices).count, 3)
        for v in elVoices {
            XCTAssertNotEqual(v, settings.elevenLabsVoiceId)
        }

        // 4. macOS System Speech: distinct preferredSystemVoiceName from host default & each other
        settings.ttsProvider = .system
        let hostSysName = HostAudioService.resolvedDefaultSystemHostVoiceName(excluding: nil)?.lowercased() ?? ""
        let sysVoices = ais.compactMap { engine.aiVoiceConfig(for: $0).preferredSystemVoiceName }
        XCTAssertEqual(sysVoices.count, 3)
        XCTAssertEqual(Set(sysVoices.map { $0.lowercased() }).count, 3)
        for s in sysVoices {
            XCTAssertNotEqual(s.lowercased(), hostSysName)
        }
    }

    @MainActor
    func testAIContestantUsesRealModelWithoutAnswerPeekingAndFairBuzzerTiming() async throws {
        // 1. Fair buzzer reaction windows stay human-beatable and honor speed tiers
        let quickHigh = GameEngine.computeFairAIBuzzerDelayMs(speed: .champion, confidence: 0.95, isRebound: false, maxWindowMs: 5000)
        let relaxedLow = GameEngine.computeFairAIBuzzerDelayMs(speed: .casual, confidence: 0.30, isRebound: false, maxWindowMs: 5000)
        XCTAssertGreaterThanOrEqual(quickHigh, 280)
        XCTAssertLessThanOrEqual(quickHigh, 920)
        XCTAssertGreaterThanOrEqual(relaxedLow, 1250)
        XCTAssertLessThan(quickHigh, relaxedLow)

        // 2. Real LLM AI contestants never receive clue.answer and each uses its own assigned model
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .ollama
        settings.ollamaBaseURL = "http://127.0.0.1:11434"
        settings.ollamaModel = "qwen4:35b-a3b"
        settings.anthropicAPIKey = "sk-ant-test"
        settings.anthropicModel = "claude-sonnet-5-6"

        let options = settings.availableAIModelOptions()
        XCTAssertTrue(options.contains(where: { $0.provider == .ollama && $0.model == "qwen4:35b-a3b" }))
        XCTAssertTrue(options.contains(where: { $0.provider == .anthropic && $0.model == "claude-sonnet-5-6" }))

        let seenPromptsLock = NSLock()
        var capturedModels: [String] = []
        var leakedAnswer = false

        let mockAIService = AIContestantService { systemPrompt, userPrompt, config, _, _ in
            seenPromptsLock.lock()
            capturedModels.append(config.model)
            if systemPrompt.localizedCaseInsensitiveContains("Reykjavik") || userPrompt.localizedCaseInsensitiveContains("Reykjavik") {
                leakedAnswer = true
            }
            seenPromptsLock.unlock()

            // Model A (claude) passes; Model B (qwen4) knows it and buzzes!
            if config.provider == .anthropic {
                return #"{"will_buzz": false, "confidence": 0.15, "response": ""}"#
            } else {
                return #"{"will_buzz": true, "confidence": 0.92, "response": "What is Reykjavik?"}"#
            }
        }

        let board = GameBoard(
            title: "Real LLM Showdown",
            description: "Tests uncrippled LLM play with zero answer peeking",
            singleRound: [
                TriviaCategory(title: "CAPITALS", clues: [
                    Clue(value: 200, prompt: "This world's northernmost capital of a sovereign state sits in Iceland.", answer: "Reykjavik"),
                    Clue(value: 400, prompt: "Capital of Japan.", answer: "Tokyo")
                ])
            ],
            doubleRound: [TriviaCategory(title: "DOUBLE", clues: [Clue(value: 400, prompt: "H2O", answer: "Water")])],
            finalClue: FinalClue(category: "FINAL", prompt: "2+2", answer: "4")
        )

        let engine = GameEngine(settings: settings, initialBoard: board, aiContestantService: mockAIService)
        engine.aiTimingScale = 0.02

        let human = try engine.registerOrReconnectPlayer(existingId: nil, name: "Shawn", colorHex: "#F5B700", signatureDataURL: nil).get()
        let ai1 = try engine.addAIPlayer(difficulty: .club, llmProvider: .ollama, llmModel: "qwen4:35b-a3b").get()
        let ai2 = try engine.addAIPlayer(difficulty: .champion, llmProvider: .anthropic, llmModel: "claude-sonnet-5-6").get()
        XCTAssertEqual(ai1.aiModelShortLabel, "qwen4:35b-a3b")
        XCTAssertEqual(ai2.aiModelShortLabel, "claude-sonnet-5-6")

        engine.startGame()
        engine.skipRoundIntro()
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: human.id)

        // Wait for pre-thinking -> buzzers open -> qwen4 buzzes & scores while claude passed
        var qwenScored = false
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            if (engine.player(id: ai1.id)?.score ?? 0) == 200 {
                qwenScored = true
                break
            }
        }
        XCTAssertTrue(qwenScored, "Qwen AI should buzz in and score using its real model output")
        XCTAssertEqual(engine.player(id: ai2.id)?.score, 0, "Claude AI passed (will_buzz=false) and should not buzz")
        XCTAssertFalse(leakedAnswer, "AI contestant prompt must NEVER contain the secret answer")
        XCTAssertTrue(capturedModels.contains("qwen4:35b-a3b"))
        XCTAssertTrue(capturedModels.contains("claude-sonnet-5-6"))
    }

    @MainActor
    func testDesktopPlayViewRendersCleanlyAcrossPhases() throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        let boardStore = BoardStore(settings: settings)
        let engine = GameEngine(settings: settings, initialBoard: BundledBoards.openingNightBoard())
        let human = try engine.registerOrReconnectPlayer(
            existingId: nil, name: "Shawn", colorHex: "#F5B700", signatureDataURL: nil
        ).get()
        engine.fillWithAIPlayers(targetCount: 3, difficulty: .club)

        var playerId: String? = human.id
        let binding = Binding<String?>(get: { playerId }, set: { playerId = $0 })
        let view = DesktopPlayView(
            engine: engine,
            settings: settings,
            boardStore: boardStore,
            desktopPlayerId: binding,
            onStartGame: {},
            onOpenBoardBuilder: {},
            onOpenSaveSheet: {},
            onSwitchToHostConsole: {}
        )

        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(hosting.frame.size, NSSize(width: 1280, height: 800))

        // Verify live board + buzzers open layout without crash
        engine.startGame()
        engine.skipRoundIntro()
        hosting.layoutSubtreeIfNeeded()
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: human.id)
        engine.hostForceOpenBuzzers()
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(engine.phase, .buzzersOpen)
    }

    @MainActor
    func testSmartHostPromptSynthesisAndTranscriptGuidedAIPrompts() async throws {
        // 1. Smart model selection: even with a fast local Ollama live judge, host prompt synthesis
        //    automatically selects the smartest configured cloud model (e.g. Anthropic Claude Sonnet).
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.llmProvider = .ollama
        settings.ollamaModel = "qwen4:35b-a3b"
        settings.anthropicAPIKey = "sk-ant-test-key"
        settings.boardWriterMode = .smartAuto
        settings.hostPersonaPreset = .custom
        settings.hostName = "Professor Sterling"
        settings.hostBackground = "Former Oxford historian turned late-night quizmaster."
        settings.hostPersonality = "Dry British wit, crisp tempo, occasional arched-eyebrow quips about history."

        let smartCfg = try XCTUnwrap(settings.makeSmartPromptSynthesisLLMConfig())
        XCTAssertEqual(smartCfg.provider, .anthropic, "Prompt synthesizer should pick the smart cloud model over local judge")
        XCTAssertEqual(smartCfg.model, LLMProviderKind.anthropic.defaultBoardWriterModel)
        XCTAssertFalse(settings.isHostPromptCompiledForCurrentProfile)
        XCTAssertNil(settings.activeHostProfile.compiledPersonaPrompt)

        // 2. Synthesizer fuses user's host notes WITH empirical Jeopardy! transcript insights
        actor SynthesisRecorder {
            var last: (system: String, user: String, model: String)?
            func record(system: String, user: String, model: String) { last = (system, user, model) }
        }
        let synthesisRecorder = SynthesisRecorder()
        let mockSynthesizer = HostPromptSynthesizerService { systemPrompt, userPrompt, config, _, _ in
            await synthesisRecorder.record(system: systemPrompt, user: userPrompt, model: config.model)
            return """
            {
              "compiled_prompt": "You are Professor Sterling, Oxford-trained host of Peril! Deliver brisk 2–6 word rulings with dry British poise, save micro-banter for genuine historical ironies or match streaks, and cut cleanly with zero hints when rebounds remain.",
              "voice_direction": "Crisp Oxford baritone, understated dry wit, brisk primetime broadcast timing."
            }
            """
        }

        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            hostPromptSynthesizer: mockSynthesizer
        )
        engine.ensureCompiledHostPersonaIfNeeded()
        for _ in 0..<30 {
            if settings.isHostPromptCompiledForCurrentProfile { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertTrue(settings.isHostPromptCompiledForCurrentProfile)
        let rawSynthCall = await synthesisRecorder.last
        let synthCall = try XCTUnwrap(rawSynthCall)
        XCTAssertEqual(synthCall.model, LLMProviderKind.anthropic.defaultBoardWriterModel)
        XCTAssertTrue(synthCall.system.contains("38,828 clues"), "Meta-prompt must include empirical Jeopardy! transcript research")
        XCTAssertTrue(synthCall.system.contains("median 6.5 words"))
        XCTAssertTrue(synthCall.user.contains("Professor Sterling"))
        XCTAssertTrue(synthCall.user.contains("Dry British wit"))

        // 3. Compiled prompt flows into HostProfile, JudgeService prompts, and OpenAI TTS styleInstructions
        let activeProfile = settings.activeHostProfile
        XCTAssertTrue(activeProfile.compiledPersonaPrompt?.contains("Oxford-trained host") == true)
        XCTAssertTrue(activeProfile.effectivePersonaInstructions.contains("Oxford-trained host"))
        XCTAssertTrue(activeProfile.effectiveVoiceDirection.contains("Crisp Oxford baritone"))

        let judgeService = JudgeService()
        let judgeSys = judgeService.buildJudgeSystemPrompt(
            hostProfile: activeProfile,
            phrasingRule: "Question phrasing required.",
            matchContext: JudgeMatchContext(),
            includeTranscriptField: false
        )
        XCTAssertTrue(judgeSys.contains("Oxford-trained host"))
        let introSys = JudgeService.buildHostIntroPrompt(hostProfile: activeProfile, boardTitle: "Opening Night", playerNames: ["Alice", "Bob"])
        XCTAssertTrue(introSys.contains("Oxford-trained host"))

        settings.ttsProvider = .openAI
        settings.openAIAPIKey = "sk-openai-test"
        XCTAssertTrue(settings.makeActiveTTSConfig().styleInstructions.contains("Crisp Oxford baritone"))

        // 4. Editing user's host prompt invalidates the stale compiled persona automatically
        let oldCacheSig = activeProfile.cacheSignature
        settings.hostPersonality = "Deadpan Canadian museum curator who loves puns."
        XCTAssertFalse(settings.isHostPromptCompiledForCurrentProfile, "Editing user personality must mark compiled prompt stale")
        XCTAssertNil(settings.activeHostProfile.compiledPersonaPrompt)
        XCTAssertNotEqual(settings.activeHostProfile.cacheSignature, oldCacheSig)
        XCTAssertTrue(settings.activeHostProfile.effectivePersonaInstructions.contains("Deadpan Canadian museum curator"))

        // 5. Upgraded AI Contestant prompts include empirical Jeopardy! board/wagering/buzzer insights
        actor PromptRecorder {
            var items: [String] = []
            func append(_ s: String) { items.append(s) }
        }
        let promptRecorder = PromptRecorder()
        let mockAI = AIContestantService { systemPrompt, _, _, _, _ in
            await promptRecorder.append(systemPrompt)
            if systemPrompt.contains("category_index") {
                return #"{"category_index": 0, "clue_index": 3}"#
            } else if systemPrompt.contains("Final Peril") && systemPrompt.contains("wager") {
                return #"{"wager": 5001}"#
            } else if systemPrompt.contains("Daily Double") {
                return #"{"wager": 2000}"#
            } else {
                return #"{"will_buzz": true, "confidence": 0.9, "response": "What is Rome?"}"#
            }
        }
        let dummyCfg = LLMConfig(provider: .anthropic, apiKey: "sk-ant-test", model: "claude-sonnet-5-6")
        let pick = await mockAI.chooseBoardClue(
            playerName: "Bot",
            openSlots: [AIOpenBoardSlot(categoryIndex: 0, clueIndex: 3, categoryTitle: "HISTORY", value: 800)],
            lastCategoryIndex: nil,
            round: .single,
            playerScore: 1000,
            topOpponentScore: 1400,
            llmConfig: dummyCfg
        )
        XCTAssertEqual(pick?.clueIndex, 3)
        _ = await mockAI.thinkAboutClue(playerName: "Bot", category: "HISTORY", cluePrompt: "This capital sits on the Tiber.", clueValue: 800, round: .single, llmConfig: dummyCfg)
        _ = await mockAI.chooseDailyDoubleWager(playerName: "Bot", category: "HISTORY", playerScore: 3000, topOpponentScore: 2600, maxWager: 3000, round: .single, llmConfig: dummyCfg)
        _ = await mockAI.chooseFinalWager(playerName: "Bot", category: "HISTORY", playerScore: 12000, opponentScores: [8500], maxWager: 12000, llmConfig: dummyCfg)

        let prompts = await promptRecorder.items
        XCTAssertEqual(prompts.count, 4)
        XCTAssertTrue(prompts[0].contains("92% of Single-round Daily Doubles"), "Board selection prompt should include DD row heatmap")
        XCTAssertTrue(prompts[1].contains("78% of real correct responses are 1–2 words"), "Clue thinking prompt should include concise response & buzzer guidance")
        XCTAssertTrue(prompts[2].contains("98.6% of real Daily Double wagers"), "DD wager prompt should include empirical clean-multiple norms")
        XCTAssertTrue(prompts[3].contains("2 × second place + 1 - your score"), "Final wager prompt should include exact $1 cover math")
    }

    @MainActor
    func testClueSelectionTransitionsRotateWithoutRepeatsAndRenderCleanly() throws {
        // 1. Daily Doubles always select `.dailyDoubleBlast`, while regular clues never repeat back-to-back
        XCTAssertEqual(ClueTransitionStyle.pickNext(isDailyDouble: true, excluding: nil), .dailyDoubleBlast)
        XCTAssertEqual(ClueTransitionStyle.pickNext(isDailyDouble: true, excluding: .dailyDoubleBlast), .dailyDoubleBlast)

        var previous: ClueTransitionStyle? = nil
        var seenRegular = Set<ClueTransitionStyle>()
        for _ in 0..<40 {
            let next = ClueTransitionStyle.pickNext(isDailyDouble: false, excluding: previous)
            XCTAssertNotEqual(next, .dailyDoubleBlast)
            if let prev = previous {
                XCTAssertNotEqual(next, prev, "Consecutive regular clue transitions must not repeat")
            }
            seenRegular.insert(next)
            previous = next
        }
        XCTAssertGreaterThanOrEqual(seenRegular.count, 5, "Should rotate across a rich variety of Jeopardy! transitions")

        // 2. Tile anchor maps exact 6x5 board slots cleanly
        let topLeft = ClueTransitionStyle.tileAnchor(categoryIndex: 0, clueIndex: 0, columnCount: 6)
        let bottomRight = ClueTransitionStyle.tileAnchor(categoryIndex: 5, clueIndex: 4, columnCount: 6)
        XCTAssertLessThan(topLeft.x, 0.15)
        XCTAssertGreaterThan(bottomRight.x, 0.85)
        XCTAssertLessThan(topLeft.y, bottomRight.y)

        // 3. GameEngine assigns transitionStyle & exposes it in PublicGameSnapshot across clue picks
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        let engine = GameEngine(settings: settings, initialBoard: BundledBoards.openingNightBoard())
        let p1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Shawn", colorHex: "#F5B700", signatureDataURL: nil).get()
        engine.startGame()
        engine.skipRoundIntro()

        var previousEngineStyle: ClueTransitionStyle? = nil
        for row in 0..<3 {
            engine.selectClue(categoryIndex: 0, clueIndex: row, byPlayerId: p1.id)
            let snap = engine.makePublicSnapshot()
            let active = try XCTUnwrap(snap.activeClue)
            XCTAssertEqual(active.categoryIndex, 0)
            XCTAssertEqual(active.clueIndex, row)
            if active.isDailyDouble {
                XCTAssertEqual(active.transitionStyle, .dailyDoubleBlast)
            } else {
                if let prev = previousEngineStyle {
                    XCTAssertNotEqual(active.transitionStyle, prev)
                }
                previousEngineStyle = active.transitionStyle
            }
            engine.hostReturnToBoard()
        }

        // 4. Every transition style renders cleanly through ClueTransitionRevealModifier at mid-transition (0.35) and completion (1.0)
        for style in ClueTransitionStyle.allCases {
            for progress in [0.0, 0.35, 1.0] {
                let sample = Color.blue
                    .frame(width: 640, height: 360)
                    .modifier(ClueTransitionRevealModifier(style: style, tileAnchor: topLeft, progress: progress))
                let host = NSHostingView(rootView: sample)
                host.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.frame.size, NSSize(width: 640, height: 360))
            }
        }

        // 5. Web /tv HTML includes matching CSS keyframes for every ClueTransitionStyle
        let tvHTML = WebAssets.tvBoardHTML()
        for style in ClueTransitionStyle.allCases {
            XCTAssertTrue(tvHTML.contains("clue-fx-\(style.rawValue)"), "Missing CSS transition class for \(style.rawValue)")
        }
    }

    @MainActor
    func testMultiHumanGameWithMultipleAIPlayersAndRebounds() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.maxPlayers = 6
        settings.llmProvider = .ollama
        settings.ollamaModel = "qwen4:35b-a3b"
        // Exercise offline rejection and rebound without waiting on a developer's running model.
        settings.ollamaBaseURL = "http://127.0.0.1:1"
        settings.anthropicAPIKey = "sk-ant-test"

        let engine = GameEngine(settings: settings, initialBoard: BundledBoards.openingNightBoard())
        engine.aiTimingScale = 0.02

        // 1. Add an AI first, then add 3 human players (including one sharing the AI's preset name "Kenji"!)
        let ai1 = try engine.addAIPlayer(difficulty: .club).get()
        XCTAssertEqual(ai1.name, "Kenji")

        let h1 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Kenji", colorHex: "#F5B700", signatureDataURL: nil).get()
        let h2 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Maya", colorHex: "#00D2FF", signatureDataURL: nil).get()
        let h3 = try engine.registerOrReconnectPlayer(existingId: nil, name: "Jordan", colorHex: "#FF5A7E", signatureDataURL: nil).get()
        XCTAssertNotEqual(h1.id, ai1.id, "Human sharing a preset name with an AI must get their own podium, not hijack the AI")
        XCTAssertFalse(h1.isAI)

        // 2. Add a 2nd AI opponent alongside the 3 humans (total 5 players > 3!) and verify distinct auto-rotated model
        let ai2 = try engine.addAIPlayer(difficulty: .champion).get()
        XCTAssertEqual(engine.players.count, 5)
        XCTAssertEqual(engine.players.filter(\.isAI).count, 2)
        XCTAssertEqual(engine.players.filter { !$0.isAI }.count, 3)
        XCTAssertNotEqual(ai1.aiLLMModel, ai2.aiLLMModel, "Adding multiple AIs without explicit model should auto-rotate configured models")

        // 3. Game starts with a human contestant getting first board control (even though AI was added first)
        engine.startGame()
        engine.skipRoundIntro()
        XCTAssertEqual(engine.selectingPlayerId, h1.id)
        let snap = engine.makePublicSnapshot()
        XCTAssertEqual(snap.maxPlayers, 6)
        XCTAssertEqual(snap.players.count, 5)

        // 4. Multi-human + AI rebound flow: Human 1 misses -> Human 2 can still buzz -> AI can still be added up to maxPlayers
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: h1.id)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: h1.id)
        engine.evaluatePlayerResponse(playerId: h1.id, audioData: nil, mimeType: nil, textAnswer: "What is completely wrong?")
        for _ in 0..<25 {
            if (engine.player(id: h1.id)?.score ?? 0) < 0 { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertLessThan(engine.player(id: h1.id)?.score ?? 0, 0)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: h2.id)
        XCTAssertEqual(engine.phase, .playerAnswering)
        XCTAssertEqual(engine.activeClue?.activeBuzzerPlayerId, h2.id)

        // 5. Adding a 6th player (3rd AI) succeeds during Single Peril, then 7th hits roomFull; Final Peril blocks late AI adds
        engine.hostReturnToBoard()
        let ai3 = try engine.addAIPlayer(difficulty: .casual).get()
        XCTAssertTrue(ai3.isAI)
        XCTAssertEqual(engine.players.count, 6)
        XCTAssertFalse(engine.canAddAIPlayerNow)

        // Ensure positive scores for Final Peril and verify Final Peril waits for all humans (while blocking late AI adds)
        engine.removePlayer(ai3.id)
        engine.hostAdjustScore(playerId: h1.id, delta: 2000)
        engine.hostAdjustScore(playerId: h2.id, delta: 1600)
        engine.hostAdjustScore(playerId: h3.id, delta: 1200)
        engine.hostAdjustScore(playerId: ai1.id, delta: 1400)
        engine.hostAdjustScore(playerId: ai2.id, delta: 1800)
        engine.beginFinalPeril()
        XCTAssertEqual(engine.phase, .finalCategoryWager)
        XCTAssertFalse(engine.canAddAIPlayerNow, "Cannot add AI players once Final Peril begins")
        if case .success = engine.addAIPlayer(difficulty: .club) {
            XCTFail("addAIPlayer should reject additions during Final Peril")
        }

        // Wait for AIs to lock wagers; phase must STILL stay in finalCategoryWager until all 3 humans lock!
        engine.submitFinalWager(playerId: h1.id, wager: 500)
        engine.submitFinalWager(playerId: h2.id, wager: 400)
        XCTAssertEqual(engine.phase, .finalCategoryWager, "Must wait for Human 3 before revealing Final Peril clue")

        // Host Remote HTML exposes group-friendly AI controls + model selector
        let remoteHTML = WebAssets.hostRemoteHTML()
        XCTAssertTrue(remoteHTML.contains("Solo, Group, or All-AI"))
        XCTAssertTrue(remoteHTML.contains("aiModelSelect"))
        XCTAssertTrue(remoteHTML.contains("all_ai_exhibition"))
    }

    @MainActor
    func testAllAIExhibitionRunsAutonomouslyIncludingTripleStumpersAndFinalPeril() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.buzzWindowSeconds = 6
        settings.finalPerilSeconds = 10
        settings.llmProvider = .ollama
        settings.ollamaModel = "qwen4:35b-a3b"
        settings.anthropicAPIKey = "sk-ant-test"

        // Mock AI service:
        // - Board pick: picks (0, 0)
        // - Regular clue: all AIs pass on clue (0, 1) to test brisk all-AI triple-stumper resolution;
        //   Kenji answers (0, 0) correctly!
        // - Final Peril: all AIs wager cleanly and answer!
        actor MockState {
            var passAll = false
            func setPassAll(_ v: Bool) { passAll = v }
        }
        let mockState = MockState()
        let mockAIService = AIContestantService { systemPrompt, userPrompt, _, _, _ in
            if systemPrompt.contains("category_index") {
                return #"{"category_index": 0, "clue_index": 0}"#
            }
            if systemPrompt.contains("Final Peril") && systemPrompt.contains("wager") {
                return #"{"wager": 500}"#
            }
            if systemPrompt.contains("Final Peril") {
                return #"{"response": "What is Reykjavik?"}"#
            }
            let shouldPass = await mockState.passAll
            if shouldPass {
                return #"{"will_buzz": false, "confidence": 0.15, "response": ""}"#
            }
            if systemPrompt.contains("Kenji") {
                return #"{"will_buzz": true, "confidence": 0.94, "response": "What is Mercury?"}"#
            }
            return #"{"will_buzz": false, "confidence": 0.25, "response": ""}"#
        }

        let clue0 = Clue(value: 200, prompt: "Closest planet to the Sun.", answer: "Mercury")
        let clue1 = Clue(value: 400, prompt: "Obscure triple-stumper clue.", answer: "Unobtainium")
        let dummyCat = TriviaCategory(title: "SPACE", clues: [
            clue0, clue1,
            Clue(value: 600, prompt: "P3", answer: "A3"),
            Clue(value: 800, prompt: "P4", answer: "A4"),
            Clue(value: 1000, prompt: "P5", answer: "A5")
        ])
        let board = GameBoard(
            title: "All-AI Exhibition Board",
            description: "Bot battle test",
            singleRound: [dummyCat],
            doubleRound: [dummyCat],
            finalClue: FinalClue(category: "CAPITALS", prompt: "Northernmost national capital.", answer: "Reykjavik")
        )

        let engine = GameEngine(settings: settings, initialBoard: board, aiContestantService: mockAIService)
        engine.aiTimingScale = 0.02

        // 1. One-call All-AI Exhibition setup (zero human players!)
        let bots = engine.setUpAllAIExhibition(count: 3, difficulty: .club)
        XCTAssertEqual(bots.count, 3)
        XCTAssertTrue(engine.isAllAIGame)
        XCTAssertEqual(engine.players.filter { !$0.isAI }.count, 0)

        // 2. DesktopPlayView renders cleanly in All-AI Spectator mode without injecting a human
        let boardStore = BoardStore(settings: settings)
        var desktopPid: String? = nil
        let binding = Binding<String?>(get: { desktopPid }, set: { desktopPid = $0 })
        let view = DesktopPlayView(
            engine: engine,
            settings: settings,
            boardStore: boardStore,
            desktopPlayerId: binding,
            onStartGame: {},
            onOpenBoardBuilder: {},
            onOpenSaveSheet: {},
            onSwitchToHostConsole: {}
        )
        let hostView = NSHostingView(rootView: view)
        hostView.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        hostView.layoutSubtreeIfNeeded()
        XCTAssertNil(desktopPid, "All-AI spectator view must NOT inject a human player")
        XCTAssertTrue(engine.isAllAIGame)

        // 3. Autonomous board pick -> buzz -> answer -> score (zero human input!)
        engine.startGame()
        engine.skipRoundIntro()
        XCTAssertEqual(engine.selectingPlayerId, bots[0].id)

        var scored = false
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(40))
            if (engine.player(id: bots[0].id)?.score ?? 0) == 200 {
                scored = true
                break
            }
        }
        XCTAssertTrue(scored, "All-AI match should autonomously pick a clue, buzz in, and score")

        // 4. All-AI triple stumper resolves briskly without waiting 6 seconds
        await mockState.setPassAll(true)
        engine.hostReturnToBoard()
        engine.selectClue(categoryIndex: 0, clueIndex: 1)
        let startedStumper = Date()
        var resolvedStumper = false
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(40))
            if engine.phase == .clueResult || engine.phase == .board {
                resolvedStumper = true
                break
            }
        }
        XCTAssertTrue(resolvedStumper, "All-AI triple stumper should auto-resolve once all AIs pass")
        XCTAssertLessThan(Date().timeIntervalSince(startedStumper), 3.0, "Should resolve well before the 6s human buzz timer")

        // 5. All-AI Final Peril runs autonomously from wager -> clue -> reveal -> gameOver
        for bot in bots {
            engine.hostAdjustScore(playerId: bot.id, delta: 1000)
        }
        engine.beginFinalPeril()
        var reachedGameOver = false
        for _ in 0..<120 {
            try await Task.sleep(for: .milliseconds(50))
            if engine.phase == .gameOver {
                reachedGameOver = true
                break
            }
        }
        XCTAssertTrue(reachedGameOver, "All-AI Final Peril must progress autonomously all the way to .gameOver")
        XCTAssertTrue(engine.isAllAIGame)
    }

    @MainActor
    func testLocalMCPServerSecurityBoardAuthoringSettingsAndPuppeteering() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("peril-mcp-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let settings = SettingsStore(persistToDisk: false)
        settings.appSupportDirectoryOverride = tmpRoot
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.geminiAPIKey = "SUPER_SECRET_GEMINI_KEY_12345"
        settings.openAIAPIKey = "sk-SUPER_SECRET_OPENAI_KEY_98765"
        settings.elevenLabsAPIKey = "SUPER_SECRET_11LABS_KEY_55555"

        let boardStore = BoardStore(settings: settings)
        let engine = GameEngine(settings: settings, initialBoard: BundledBoards.openingNightBoard())
        let mcp = MCPServerHandler(engine: engine, settings: settings, boardStore: boardStore)

        let validToken = settings.mcpAuthToken
        func sendMCP(
            body: [String: Any],
            method: String = "POST",
            token: String? = nil,
            useDefaultToken: Bool = true,
            loopback: Bool = true
        ) async -> MCPHTTPResponse {
            var headers: [String: String] = ["content-type": "application/json"]
            if let resolvedToken = token ?? (useDefaultToken ? validToken : nil) {
                headers["authorization"] = "Bearer \(resolvedToken)"
            }
            let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
            let req = ClientConnection.HTTPRequest(
                method: method,
                path: "/mcp",
                queryItems: [:],
                headers: headers,
                body: data,
                isLoopbackPeer: loopback
            )
            return await mcp.handleHTTPRequest(req)
        }

        func callTool(_ name: String, args: [String: Any] = [:], id: Int = 1) async throws -> [String: Any] {
            let resp = await sendMCP(body: [
                "jsonrpc": "2.0",
                "id": id,
                "method": "tools/call",
                "params": ["name": name, "arguments": args]
            ])
            XCTAssertEqual(resp.status, "200 OK")
            let rpc = try XCTUnwrap(JSONSerialization.jsonObject(with: resp.body) as? [String: Any])
            let result = try XCTUnwrap(rpc["result"] as? [String: Any])
            let content = try XCTUnwrap(result["content"] as? [[String: Any]])
            let text = try XCTUnwrap(content.first?["text"] as? String)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }

        // 1. Security checks: disabled by default, rejects remote peers, rejects invalid bearer tokens
        let disabledResp = await sendMCP(body: ["jsonrpc": "2.0", "id": 1, "method": "initialize"])
        XCTAssertEqual(disabledResp.status, "403 Forbidden", "MCP must be opt-in (disabled by default)")

        settings.mcpServerEnabled = true
        let remoteResp = await sendMCP(body: ["jsonrpc": "2.0", "id": 1, "method": "initialize"], loopback: false)
        XCTAssertEqual(remoteResp.status, "403 Forbidden", "MCP must reject non-loopback peers")

        let badTokenResp = await sendMCP(body: ["jsonrpc": "2.0", "id": 1, "method": "initialize"], token: "wrong-token")
        XCTAssertEqual(badTokenResp.status, "401 Unauthorized")

        // 2. MCP handshake, notification, tools/list, and redacted settings resource
        let initResp = await sendMCP(body: ["jsonrpc": "2.0", "id": 1, "method": "initialize"])
        XCTAssertEqual(initResp.status, "200 OK")
        let initJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: initResp.body) as? [String: Any])
        let initResult = try XCTUnwrap(initJSON["result"] as? [String: Any])
        XCTAssertEqual(initResult["protocolVersion"] as? String, MCPServerHandler.protocolVersion)

        let notifResp = await sendMCP(body: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        XCTAssertEqual(notifResp.status, "202 Accepted")

        let toolsResp = await sendMCP(body: ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let toolsJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: toolsResp.body) as? [String: Any])
        let toolsList = try XCTUnwrap((toolsJSON["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(toolsList.count, 20)

        let settingsResp = await sendMCP(body: [
            "jsonrpc": "2.0",
            "id": 3,
            "method": "resources/read",
            "params": ["uri": "peril://settings"]
        ])
        let settingsBodyStr = String(data: settingsResp.body, encoding: .utf8) ?? ""
        XCTAssertFalse(settingsBodyStr.contains("SUPER_SECRET_GEMINI_KEY_12345"), "API keys must NEVER leak over MCP")
        XCTAssertFalse(settingsBodyStr.contains("SUPER_SECRET_OPENAI_KEY_98765"))
        XCTAssertFalse(settingsBodyStr.contains("SUPER_SECRET_11LABS_KEY_55555"))

        // 3. Agent designs a full 61-clue board via create_board, edits a clue, and configures host settings
        func makeRound(prefix: String) -> [[String: Any]] {
            (0..<6).map { c in
                [
                    "title": "\(prefix) CAT \(c + 1)",
                    "clues": (0..<5).map { r in
                        [
                            "prompt": "This \(prefix.lowercased()) fact is item \(c + 1)-\(r + 1).",
                            "answer": "\(prefix)Answer\(c + 1)_\(r + 1)"
                        ]
                    }
                ]
            }
        }
        let created = try await callTool("create_board", args: [
            "title": "MCP Agent Test Show",
            "description": "Handcrafted by an AI agent over MCP",
            "single_round": makeRound(prefix: "SINGLE"),
            "double_round": makeRound(prefix: "DOUBLE"),
            "final_clue": [
                "category": "WORLD CAPITALS",
                "prompt": "This city is the capital of Japan.",
                "answer": "Tokyo"
            ],
            "select_immediately": true
        ])
        XCTAssertEqual(created["created"] as? Bool, true)
        let createdBoardId = try XCTUnwrap(created["board_id"] as? String)
        defer {
            if let b = boardStore.boards.first(where: { $0.id == createdBoardId }) {
                boardStore.deleteCustomBoard(b)
            }
        }
        XCTAssertEqual(engine.selectedBoard.id, createdBoardId)
        let singleDDs = engine.selectedBoard.singleRound.flatMap(\.clues).filter(\.isDailyDouble).count
        let doubleDDs = engine.selectedBoard.doubleRound.flatMap(\.clues).filter(\.isDailyDouble).count
        XCTAssertGreaterThanOrEqual(singleDDs, 1, "create_board should auto-place Single Peril Daily Double")
        XCTAssertGreaterThanOrEqual(doubleDDs, 2, "create_board should auto-place Double Peril Daily Doubles")

        _ = try await callTool("edit_clue", args: [
            "board_id": createdBoardId,
            "round": "single",
            "category_index": 0,
            "clue_index": 0,
            "prompt": "This planet is closest to the Sun.",
            "answer": "Mercury",
            "is_daily_double": false
        ])
        XCTAssertEqual(engine.selectedBoard.singleRound[0].clues[0].answer, "Mercury")

        _ = try await callTool("update_settings", args: [
            "host_name": "Agent Host",
            "question_strictness": "relaxed",
            "buzz_window_seconds": 8
        ])
        XCTAssertEqual(settings.hostName, "Agent Host")
        XCTAssertEqual(settings.questionStrictness, .relaxed)
        XCTAssertEqual(settings.buzzWindowSeconds, 8)

        // 4. Agent puppeteers a full live clue cycle via MCP tools
        let added = try await callTool("add_player", args: ["name": "MCP Player", "occupation": "Bot Wrangler from Boston, MA"])
        let playerId = try XCTUnwrap((added["player"] as? [String: Any])?["id"] as? String)
        _ = try await callTool("start_game", args: ["tournament_games": 1])
        _ = try await callTool("director_action", args: ["action": "skip_round_intro"])
        XCTAssertEqual(engine.phase, .board)

        let afterPick = try await callTool("select_clue", args: ["category_index": 0, "clue_index": 0, "player_id": playerId])
        XCTAssertEqual(afterPick["secret_answer"] as? String, "Mercury")

        _ = try await callTool("director_action", args: ["action": "open_buzzers"])
        _ = try await callTool("contestant_action", args: ["action": "buzz_in", "player_id": playerId])
        XCTAssertEqual(engine.phase, .playerAnswering)

        _ = try await callTool("contestant_action", args: [
            "action": "submit_answer",
            "player_id": playerId,
            "answer_text": "What is Mercury?"
        ])
        for _ in 0..<30 {
            if (engine.player(id: playerId)?.score ?? 0) == 200 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(engine.player(id: playerId)?.score, 200)

        let spoken = try await callTool("host_say", args: ["text": "Welcome back from the break!", "wait_for_completion": true])
        XCTAssertEqual(spoken["spoken"] as? Bool, true)
        XCTAssertEqual(engine.hostBannerText, "Welcome back from the break!")
    }

    @MainActor
    func testAnswerAndBuzzTimeoutsFireReliablyWithoutCutoffRescueLoop() async throws {
        let settings = SettingsStore(persistToDisk: false)
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        settings.buzzWindowSeconds = 1
        settings.answerTimeSeconds = 1
        settings.geminiAPIKey = ""
        settings.openAIAPIKey = ""
        settings.anthropicAPIKey = ""
        settings.llmProvider = .gemini

        let engine = GameEngine(
            settings: settings,
            initialBoard: BundledBoards.openingNightBoard(),
            sfx: SoundEffectsEngine(customSoundsDirectory: nil)
        )
        let alice = try engine.registerOrReconnectPlayer(existingId: nil, name: "Alice", colorHex: "#00D2FF", signatureDataURL: nil).get()

        engine.startGame()
        engine.skipRoundIntro()

        // 1. Buzzers-open timeout fires reliably after buzzWindowSeconds
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: alice.id)
        engine.hostForceOpenBuzzers()
        XCTAssertEqual(engine.phase, .buzzersOpen)
        var buzzTimedOut = false
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(60))
            if engine.phase == .clueResult || engine.phase == .board {
                buzzTimedOut = true
                break
            }
        }
        XCTAssertTrue(buzzTimedOut, "buzzersOpen must reliably time out and resolve the clue")

        // 2. Client uploading silent/empty audio right near the deadline must NOT trigger a cutoff-rescue loop!
        engine.hostReturnToBoard()
        settings.answerTimeSeconds = 2
        engine.selectClue(categoryIndex: 0, clueIndex: 1, byPlayerId: alice.id)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: alice.id)
        XCTAssertEqual(engine.phase, .playerAnswering)

        // Wait until within 1.1s of deadline (simulating client maxDuration silent WAV upload at timeout)
        try await Task.sleep(for: .milliseconds(950))
        let silentWAV = DesktopMicRecorder.encodePCM16WAV(samples: Array(repeating: Float(0), count: 8000), inputSampleRate: 16000)
        engine.evaluatePlayerResponse(playerId: alice.id, audioData: silentWAV, mimeType: "audio/wav", textAnswer: "")

        var scoredIncorrect = false
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            if (engine.player(id: alice.id)?.score ?? 0) < 0 {
                scoredIncorrect = true
                break
            }
        }
        XCTAssertTrue(scoredIncorrect, "Silent audio submitted near/at deadline must time out as incorrect, never loop cutoff rescue")

        // 3. Server-side answer timeout (when client submits nothing at all) fires crisply right after answerTimeSeconds
        engine.hostReturnToBoard()
        settings.answerTimeSeconds = 1
        let scoreBefore = engine.player(id: alice.id)?.score ?? 0
        engine.selectClue(categoryIndex: 0, clueIndex: 2, byPlayerId: alice.id)
        engine.hostForceOpenBuzzers()
        engine.handleBuzz(playerId: alice.id)
        XCTAssertEqual(engine.phase, .playerAnswering)

        var serverTimedOut = false
        for _ in 0..<45 {
            try await Task.sleep(for: .milliseconds(60))
            if (engine.player(id: alice.id)?.score ?? 0) < scoreBefore {
                serverTimedOut = true
                break
            }
        }
        XCTAssertTrue(serverTimedOut, "Server answer timer must reliably score timeout if player never responds")
    }

    @MainActor
    func testFullGameNarrativeTrackerDetectsDuelsCategorySpecialistsKryptoniteAndCooldowns() throws {
        var alice = Player(id: "p-alice", name: "Alice", colorHex: "#00D2FF", score: 0)
        var bob = Player(id: "p-bob", name: "Bob", colorHex: "#FF5A7E", score: 0)
        var tracker = GameNarrativeTracker()

        // 1. Alice struggles in History & Literature (0-for-3 elsewhere), then dominates SCIENCE (3-for-3)
        for cat in ["HISTORY", "HISTORY", "LITERATURE"] {
            alice.score -= 200
            alice.stats.incorrectCount += 1
            tracker.recordOutcome(playerId: alice.id, round: .single, categoryTitle: cat, isCorrect: false, updatedPlayers: [alice, bob])
        }
        for _ in 0..<2 {
            alice.score += 400
            alice.stats.correctCount += 1
            tracker.recordOutcome(playerId: alice.id, round: .single, categoryTitle: "SCIENCE", isCorrect: true, updatedPlayers: [alice, bob])
        }
        let specialistCtx = tracker.buildCommentaryContext(
            forPlayerId: alice.id,
            round: .single,
            categoryTitle: "SCIENCE",
            clueValue: 600,
            completesCategory: false,
            remainingCluesInRound: 18,
            players: [alice, bob]
        )
        XCTAssertTrue(specialistCtx.scoreboardSummary.contains("Alice"))
        XCTAssertTrue(specialistCtx.scoreboardSummary.contains("18 clues left"))
        XCTAssertTrue(
            specialistCtx.beats.contains(where: { $0.contains("thriving in 'SCIENCE'") && $0.contains("0-for-3 in other categories") }),
            "Should detect category specialist contrast; got: \(specialistCtx.beats)"
        )

        // Anti-repetition cooldown: immediately querying again on the same turn must NOT repeat the specialist motif
        let repeatCtx = tracker.buildCommentaryContext(
            forPlayerId: alice.id,
            round: .single,
            categoryTitle: "SCIENCE",
            clueValue: 800,
            completesCategory: false,
            remainingCluesInRound: 17,
            players: [alice, bob]
        )
        XCTAssertFalse(
            repeatCtx.beats.contains(where: { $0.contains("thriving in 'SCIENCE'") }),
            "Cooldown should prevent repeating the exact same narrative motif on consecutive clues"
        )

        // 2. Back-and-forth duel between Alice and Bob (A -> B -> A -> B) with lead changes
        var duelTracker = GameNarrativeTracker()
        alice.score = 1000; bob.score = 800
        duelTracker.recordOutcome(playerId: alice.id, round: .single, categoryTitle: "MOVIES", isCorrect: true, updatedPlayers: [alice, bob])
        bob.score = 1400
        duelTracker.recordOutcome(playerId: bob.id, round: .single, categoryTitle: "MOVIES", isCorrect: true, updatedPlayers: [alice, bob])
        alice.score = 2000
        duelTracker.recordOutcome(playerId: alice.id, round: .single, categoryTitle: "MUSIC", isCorrect: true, updatedPlayers: [alice, bob])

        let duelCtx = duelTracker.buildCommentaryContext(
            forPlayerId: bob.id,
            round: .single,
            categoryTitle: "MUSIC",
            clueValue: 800,
            completesCategory: false,
            remainingCluesInRound: 12,
            players: [alice, bob]
        )
        XCTAssertTrue(
            duelCtx.beats.contains(where: { $0.contains("back-and-forth duel between Bob and Alice") }),
            "Should detect back-and-forth duel; got: \(duelCtx.beats)"
        )

        // 3. Category kryptonite: Bob strong elsewhere (4-for-4), struggling specifically in OPERA (0-for-2)
        var krypTracker = GameNarrativeTracker()
        for cat in ["SPORTS", "SPORTS", "GEOGRAPHY", "GEOGRAPHY"] {
            bob.score += 400
            bob.stats.correctCount += 1
            krypTracker.recordOutcome(playerId: bob.id, round: .double, categoryTitle: cat, isCorrect: true, updatedPlayers: [alice, bob])
        }
        bob.score -= 400
        bob.stats.incorrectCount += 1
        krypTracker.recordOutcome(playerId: bob.id, round: .double, categoryTitle: "OPERA", isCorrect: false, updatedPlayers: [alice, bob])
        let krypCtx = krypTracker.buildCommentaryContext(
            forPlayerId: bob.id,
            round: .double,
            categoryTitle: "OPERA",
            clueValue: 800,
            completesCategory: false,
            remainingCluesInRound: 10,
            players: [alice, bob]
        )
        XCTAssertTrue(
            krypCtx.beats.contains(where: { $0.contains("'OPERA' has been a rough spot for Bob") }),
            "Should detect category kryptonite contrast; got: \(krypCtx.beats)"
        )

        // 4. JudgeService formats Scoreboard + Match Context beats into the live judge prompt
        let judge = JudgeService()
        let matchCtx = JudgeMatchContext(
            scoreboardSummary: specialistCtx.scoreboardSummary,
            narrativeBeats: specialistCtx.beats
        )
        XCTAssertTrue(matchCtx.hasDynamicMatchNote)
        let note = judge.buildMatchNote(matchContext: matchCtx, playerName: "Alice")
        XCTAssertTrue(note.contains("Scoreboard:"))
        XCTAssertTrue(note.contains("thriving in 'SCIENCE'"))
    }

    @MainActor
    func testSmartBoardDialogueHelpersIntegrationAndBackwardsCompatibility() async throws {
        // 1. Legacy Clue JSON without hostTidbit decodes cleanly
        let legacyClueJSON = """
        {"id":"c1","value":200,"prompt":"This planet rotates backward.","answer":"Venus","acceptableAnswers":[],"isDailyDouble":false,"isUsed":false}
        """.data(using: .utf8)!
        let legacyClue = try JSONDecoder().decode(Clue.self, from: legacyClueJSON)
        XCTAssertNil(legacyClue.hostTidbit)

        // 2. GameBoard resolves hostQuip from category or dialogueHelpers (case-insensitively)
        var board = BundledBoards.openingNightBoard()
        let cat0Title = board.singleRound[0].title
        let cat1Title = board.singleRound[1].title
        board.singleRound[0].hostQuip = "Passport stamped."
        board.singleRound[0].clues[0].hostTidbit = "It spins backward compared to nearly every other planet."
        board.dialogueHelpers = BoardDialogueHelpers(
            openingIntro: "Good evening and welcome to Peril — tonight's board spans the globe.",
            doubleRoundIntro: "Values double now, and the board gets sharper.",
            finalPerilTeaser: "One final wager settles tonight's match.",
            categoryQuips: [cat1Title: "Frequent flyer miles earned."]
        )
        XCTAssertEqual(board.hostQuip(forCategory: cat0Title.lowercased()), "Passport stamped.")
        XCTAssertEqual(board.hostQuip(forCategory: cat1Title.lowercased()), "Frequent flyer miles earned.")

        // 3. JudgeService injects Verified Clue Tidbit & Category Quip Helper into prompts and guards rebounds
        let judge = JudgeService()
        let tidbitCtx = JudgeMatchContext(
            canRebound: true,
            completesCategory: true,
            clueTidbit: "It spins backward compared to nearly every other planet.",
            categoryHostQuip: "Passport stamped."
        )
        let note = judge.buildMatchNote(matchContext: tidbitCtx, playerName: "Alice")
        XCTAssertTrue(note.contains("Verified Clue Tidbit"))
        XCTAssertTrue(note.contains("It spins backward"))
        XCTAssertTrue(note.contains("Category Quip Helper"))
        XCTAssertTrue(note.contains("Passport stamped."))

        let reboundPrompt = judge.buildJudgeSystemPrompt(
            hostProfile: HostProfile(),
            phrasingRule: "Question phrasing required.",
            matchContext: tidbitCtx,
            includeTranscriptField: false
        )
        XCTAssertTrue(reboundPrompt.contains("NEVER reveal any Verified Clue Tidbit"))
        XCTAssertTrue(reboundPrompt.contains("A Verified Clue Tidbit was pre-written"))

        // 4. Instant exact match (<1ms fast path) & offline no-winner reveal deliver smart-model helpers directly
        let exactWithTidbit = await judge.evaluateAnswer(
            category: "ASTRONOMY",
            cluePrompt: "This planet rotates backward.",
            expectedAnswer: "Venus",
            acceptableAnswers: [],
            playerName: "Alice",
            playerTranscript: "What is Venus?",
            round: .single,
            strictness: .authentic,
            playerAlreadyUsedWarning: false,
            hostProfile: HostProfile(),
            matchContext: JudgeMatchContext(clueTidbit: "A Venusian day is longer than its year."),
            fastExactMatchEnabled: true,
            llmConfig: nil
        )
        XCTAssertEqual(exactWithTidbit.verdict, .correct)
        XCTAssertTrue(exactWithTidbit.hostResponse.contains("A Venusian day is longer than its year."))

        let exactCatSweep = await judge.evaluateAnswer(
            category: "WORLD CAPITALS",
            cluePrompt: "Capital of Japan.",
            expectedAnswer: "Tokyo",
            acceptableAnswers: [],
            playerName: "Alice",
            playerTranscript: "What is Tokyo?",
            round: .single,
            strictness: .authentic,
            playerAlreadyUsedWarning: false,
            hostProfile: HostProfile(),
            matchContext: JudgeMatchContext(completesCategory: true, categoryHostQuip: "Passport stamped."),
            fastExactMatchEnabled: true,
            llmConfig: nil
        )
        XCTAssertEqual(exactCatSweep.verdict, .correct)
        XCTAssertTrue(exactCatSweep.hostResponse.contains("Passport stamped."))

        let noWinnerReveal = await judge.generateNoWinnerReveal(
            category: "ASTRONOMY",
            cluePrompt: "This planet rotates backward.",
            expectedAnswer: "Venus",
            hostProfile: HostProfile(),
            clueTidbit: "A Venusian day is longer than its year.",
            llmConfig: nil
        )
        XCTAssertTrue(noWinnerReveal.contains("Venus"))
        XCTAssertTrue(noWinnerReveal.contains("A Venusian day is longer than its year."))

        // 4b. Zero-LLM prewritten fast-paths bypass live LLM calls completely for standard classic broadcasts
        //     (verified against an unreachable LLM endpoint — every call must resolve instantaneously!)
        let unreachableCfg = LLMConfig(
            provider: .ollama,
            apiKey: "",
            model: "qwen4:35b-a3b",
            customBaseURL: "http://127.0.0.1:1"
        )
        let t0 = Date()
        let zeroLLMIntro = await judge.generateHostIntro(
            hostProfile: HostProfile(),
            boardTitle: "Sci-Fi Showdown",
            playerNames: ["Alice", "Bob"],
            contestantsAlreadyIntroduced: true,
            prewrittenIntro: "Welcome to Peril! Tonight we're blasting off across classic sci-fi.",
            llmConfig: unreachableCfg
        )
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.15)
        XCTAssertTrue(zeroLLMIntro.hasPrefix("Thank you! "))
        XCTAssertTrue(zeroLLMIntro.contains("blasting off across classic sci-fi"))

        let t1 = Date()
        let zeroLLMNoWinnerTidbit = await judge.generateNoWinnerReveal(
            category: "ASTRONOMY",
            cluePrompt: "This planet rotates backward.",
            expectedAnswer: "Venus",
            hostProfile: HostProfile(),
            clueTidbit: "A Venusian day is longer than its year.",
            boardHasDialogueHelpers: true,
            llmConfig: unreachableCfg
        )
        let zeroLLMNoWinnerRoutine = await judge.generateNoWinnerReveal(
            category: "ASTRONOMY",
            cluePrompt: "Closest planet to the Sun.",
            expectedAnswer: "Mercury",
            hostProfile: HostProfile(),
            clueTidbit: nil,
            boardHasDialogueHelpers: true,
            llmConfig: unreachableCfg
        )
        XCTAssertLessThan(Date().timeIntervalSince(t1), 0.15)
        XCTAssertTrue(zeroLLMNoWinnerTidbit.contains("Venus"))
        XCTAssertTrue(zeroLLMNoWinnerTidbit.contains("A Venusian day is longer than its year."))
        XCTAssertTrue(zeroLLMNoWinnerRoutine.contains("Mercury"))

        let t2 = Date()
        let zeroLLMNarrativeExact = await judge.evaluateAnswer(
            category: "SCIENCE",
            cluePrompt: "This planet rotates backward.",
            expectedAnswer: "Venus",
            acceptableAnswers: [],
            playerName: "Alice",
            playerTranscript: "What is Venus?",
            round: .single,
            strictness: .authentic,
            playerAlreadyUsedWarning: false,
            hostProfile: HostProfile(),
            matchContext: JudgeMatchContext(
                completesCategory: true,
                narrativeBeats: ["If correct: Alice just ran the entire 'SCIENCE' category (5 for 5!)."],
                categoryHostQuip: "Lab coat earned.",
                prewrittenNarrativeLine: "Five for five — Alice runs the category!",
                boardHasDialogueHelpers: true
            ),
            fastExactMatchEnabled: true,
            llmConfig: unreachableCfg
        )
        let zeroLLMPhrasingWarn = await judge.evaluateAnswer(
            category: "SCIENCE",
            cluePrompt: "This planet rotates backward.",
            expectedAnswer: "Venus",
            acceptableAnswers: [],
            playerName: "Alice",
            playerTranscript: "Venus",
            round: .single,
            strictness: .authentic,
            playerAlreadyUsedWarning: false,
            hostProfile: HostProfile(),
            matchContext: JudgeMatchContext(clueTidbit: "A Venusian day is longer than its year."),
            fastExactMatchEnabled: true,
            llmConfig: unreachableCfg
        )
        XCTAssertLessThan(Date().timeIntervalSince(t2), 0.15)
        XCTAssertEqual(zeroLLMNarrativeExact.verdict, .correct)
        XCTAssertTrue(zeroLLMNarrativeExact.hostResponse.contains("Five for five"))
        XCTAssertTrue(zeroLLMNarrativeExact.hostResponse.contains("Lab coat earned."))
        XCTAssertEqual(zeroLLMPhrasingWarn.verdict, .phrasingWarning)
        XCTAssertTrue(zeroLLMPhrasingWarn.hostResponse.contains("A Venusian day is longer than its year."))

        // 5. MCP create_board preserves dialogue_helpers, host_quip, and host_tidbit
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("peril-mcp-helpers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let settings = SettingsStore(persistToDisk: false)
        settings.appSupportDirectoryOverride = tmpRoot
        settings.mcpServerEnabled = true
        settings.mcpAuthToken = "helper-token"
        let boardStore = BoardStore(settings: settings)
        let engine = GameEngine(settings: settings, initialBoard: BundledBoards.openingNightBoard(), savedSessionURL: nil)
        let mcp = MCPServerHandler(engine: engine, settings: settings, boardStore: boardStore)

        func makeRoundJSON(prefix: String) -> [[String: Any]] {
            (0..<6).map { c in
                [
                    "title": "\(prefix) CAT \(c + 1)",
                    "host_quip": "Quip \(c + 1).",
                    "clues": (0..<5).map { q -> [String: Any] in
                        var dict: [String: Any] = [
                            "prompt": "Prompt \(c)-\(q).",
                            "answer": "Answer \(c)-\(q)"
                        ]
                        if q == 0 {
                            dict["host_tidbit"] = "Verified fact \(c)."
                        }
                        return dict
                    }
                ]
            }
        }
        let bodyData = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 99,
            "method": "tools/call",
            "params": [
                "name": "create_board",
                "arguments": [
                    "title": "Helper Test Board",
                    "single_round": makeRoundJSON(prefix: "SINGLE"),
                    "double_round": makeRoundJSON(prefix: "DOUBLE"),
                    "final_clue": ["category": "FINALE", "prompt": "Final prompt.", "answer": "Final answer"],
                    "dialogue_helpers": [
                        "opening_intro": "Welcome to Peril! Tonight is all about custom trivia.",
                        "double_round_intro": "Time to double the stakes.",
                        "final_peril_teaser": "Everything comes down to this last wager."
                    ],
                    "select_immediately": true
                ]
            ]
        ])
        let req = ClientConnection.HTTPRequest(
            method: "POST",
            path: "/mcp",
            queryItems: [:],
            headers: ["authorization": "Bearer helper-token", "content-type": "application/json"],
            body: bodyData,
            isLoopbackPeer: true
        )
        let resp = await mcp.handleHTTPRequest(req)
        XCTAssertEqual(resp.status, "200 OK")
        XCTAssertEqual(engine.selectedBoard.title, "Helper Test Board")
        XCTAssertEqual(engine.selectedBoard.singleRound[0].hostQuip, "Quip 1.")
        XCTAssertEqual(engine.selectedBoard.singleRound[0].clues[0].hostTidbit, "Verified fact 0.")
        XCTAssertNil(engine.selectedBoard.singleRound[0].clues[1].hostTidbit)
        XCTAssertEqual(engine.selectedBoard.dialogueHelpers?.openingIntro, "Welcome to Peril! Tonight is all about custom trivia.")
        XCTAssertEqual(engine.selectedBoard.dialogueHelpers?.doubleRoundIntro, "Time to double the stakes.")
        XCTAssertEqual(engine.selectedBoard.dialogueHelpers?.finalPerilTeaser, "Everything comes down to this last wager.")
    }

    func testThemedOfflineAssembleBoardPrioritizesOnTopicFinalPerilClue() throws {
        // Build 12 filler categories (60 clues, all rank 3) PLUS 1 leftover off-theme hard clue (rank 3)
        // AND 1 on-theme clue ("SPACE EXPLORATION", rank 2). Even though the off-theme leftover is higher difficulty,
        // assembleBoard(theme: "Space Exploration") MUST pick the on-theme Space clue for Final Peril!
        var buckets: [String: [OpenClueItem]] = [:]
        for c in 1...12 {
            buckets["GENERAL TOPIC \(c)"] = (1...5).map { q in
                OpenClueItem(
                    category: "GENERAL TOPIC \(c)",
                    prompt: "General clue number \(c)-\(q) in trivia.",
                    answer: "GenAnswer\(c)_\(q)",
                    difficultyRank: 3
                )
            }
        }
        buckets["OFF-THEME LEFTOVER"] = [
            OpenClueItem(
                category: "OFF-THEME LEFTOVER",
                prompt: "This medieval monarch signed a charter in 1215.",
                answer: "King John",
                difficultyRank: 3
            )
        ]
        buckets["SPACE EXPLORATION"] = [
            OpenClueItem(
                category: "SPACE EXPLORATION",
                prompt: "This 1977 NASA space exploration probe became the first human-made object to enter interstellar space.",
                answer: "Voyager 1",
                difficultyRank: 2
            )
        ]

        let board = try OpenTriviaService.assembleBoard(
            from: buckets,
            title: "Space Exploration Deal",
            description: "Themed board test.",
            difficulty: "Classic",
            idPrefix: "test-theme",
            theme: "Space Exploration"
        )
        XCTAssertEqual(board.finalClue.category, "SPACE EXPLORATION")
        XCTAssertEqual(board.finalClue.answer, "Voyager 1")

        // Backwards-compatible decoding of legacy FinalSubmission JSON without isWagerRevealed
        let legacySubJSON = """
        {"playerId":"p1","wager":500,"responseText":"What is Paris?","isRevealed":true}
        """.data(using: .utf8)!
        let decodedSub = try JSONDecoder().decode(FinalSubmission.self, from: legacySubJSON)
        XCTAssertTrue(decodedSub.isRevealed)
        XCTAssertTrue(decodedSub.isWagerRevealed, "Legacy revealed FinalSubmission should default isWagerRevealed to isRevealed")
    }

    @MainActor
    func testBundledTemplatedDialogueAndJudgeOnlyMode() async throws {
        // 1. Placeholder renderer substitutes all template variables cleanly (case-insensitive)
        let rendered = DialogueTemplateRenderer.render(
            "Aye, {Player}! That puts {player} ahead of {rival} in {category} at {score}.",
            variables: ["player": "Siobhan", "rival": "Bob", "category": "OCEANS", "score": "$2,400"]
        )
        XCTAssertEqual(rendered, "Aye, Siobhan! That puts Siobhan ahead of Bob in OCEANS at $2,400.")

        // 2. BoardDialogueHelpers bundles full templated pools inside GameBoard JSON and decodes legacy JSON cleanly
        let pirateHost = HostProfile(preset: .pirate)
        let bundledScript = BoardDialogueHelpers(
            openingIntro: "Ahoy and welcome to Peril — hoist the colors and check tonight's categories!",
            doubleRoundIntro: "Double Peril ahoy! {selector} takes the helm first.",
            finalPerilTeaser: "One final wager settles the high seas.",
            categoryQuips: ["HIGH SEAS": "Smooth sailing, {player}!"],
            correctPool: [
                "Aye, {player} — dead on course!",
                "Brilliant plunder, {player}!"
            ],
            incorrectReboundPool: [
                "Nay, {player} — off the chart!",
                "Wide of the harbor, {player} — any other hands?"
            ],
            incorrectFinalPool: [
                "Nay, {player} — the true treasure was {answer}."
            ],
            noWinnerPool: [
                "All hands stumped! We were looking for {answer}."
            ],
            phrasingWarningPool: [
                "I'll grant it once, {player} — phrase as a question next time!"
            ],
            beMoreSpecificPool: [
                "Chart it sharper, {player} — be more specific!"
            ],
            cutoffRescuePool: [
                "Speak over the gale, {player} — finish your answer!"
            ],
            outOfNegativesPool: [
                "Aye, {player} — back above the waterline at {score}!"
            ],
            narrativeTemplates: [
                "duel": "Cannon for cannon between {player} and {rival}!",
                "cat_kryptonite": "{category} has been rocky waters for {player}."
            ],
            personaSignature: pirateHost.personaSourceSignature
        )

        // JSON round-trip preserves every templated pool
        let encoded = try JSONEncoder().encode(bundledScript)
        let decoded = try JSONDecoder().decode(BoardDialogueHelpers.self, from: encoded)
        XCTAssertEqual(decoded, bundledScript)
        XCTAssertTrue(decoded.hasTemplatedDialoguePools)

        // Legacy JSON with only doubleRoundIntro still decodes cleanly
        let legacyHelpers = try JSONDecoder().decode(
            BoardDialogueHelpers.self,
            from: Data(#"{"doubleRoundIntro":"Double values ahead."}"#.utf8)
        )
        XCTAssertEqual(legacyHelpers.doubleRoundIntro, "Double values ahead.")
        XCTAssertTrue(legacyHelpers.correctPool.isEmpty)

        // 3. Judge-Only system prompt strips all host persona / banter instructions (verdict + confidence ONLY!)
        let judge = JudgeService()
        let judgeOnlyPrompt = judge.buildJudgeOnlySystemPrompt(
            phrasingRule: "Question phrasing required.",
            matchContext: JudgeMatchContext(allowBeMoreSpecific: true, allowCutoffRetry: true),
            includeTranscriptField: false
        )
        XCTAssertTrue(judgeOnlyPrompt.contains("Do NOT write host commentary"))
        XCTAssertFalse(judgeOnlyPrompt.contains("host_response"))
        XCTAssertTrue(judgeOnlyPrompt.contains("\"verdict\""))

        // 4. DialogueTemplateRenderer resolves every verdict from the board's bundled smart-model script
        let duelMotif = NarrativeMotifEvent(
            kind: .backAndForthDuel,
            appliesToCorrect: true,
            variables: ["player": "Alice", "rival": "Bob"],
            fallbackLine: "Back and forth between Alice and Bob!"
        )
        let correctLine0 = DialogueTemplateRenderer.resolveHostResponse(
            verdict: .correct,
            playerName: "Alice",
            expectedAnswer: "Venus",
            categoryTitle: "HIGH SEAS",
            hostProfile: pirateHost,
            matchContext: JudgeMatchContext(
                narrativeMotif: duelMotif,
                boardDialogueHelpers: bundledScript,
                rotationSeed: 0
            ),
            rotationSeed: 0
        )
        XCTAssertTrue(correctLine0.contains("Aye, Alice — dead on course!"))
        XCTAssertTrue(correctLine0.contains("Cannon for cannon between Alice and Bob!"))

        // Rotation advances cleanly without repeating consecutive pool items
        let correctLine1 = DialogueTemplateRenderer.resolveHostResponse(
            verdict: .correct,
            playerName: "Bob",
            expectedAnswer: "Mars",
            categoryTitle: "HIGH SEAS",
            hostProfile: pirateHost,
            matchContext: JudgeMatchContext(boardDialogueHelpers: bundledScript, rotationSeed: 1),
            rotationSeed: 1
        )
        XCTAssertEqual(correctLine1, "Brilliant plunder, Bob!")

        // Clue-specific prewritten hostCorrectLine takes priority with {player} substituted
        let clueSpecific = DialogueTemplateRenderer.resolveHostResponse(
            verdict: .correct,
            playerName: "Alice",
            expectedAnswer: "Venus",
            categoryTitle: "ASTRONOMY",
            hostProfile: pirateHost,
            matchContext: JudgeMatchContext(
                clueCorrectLine: "Spot on, {player} — Venus spins backward!",
                boardDialogueHelpers: bundledScript
            )
        )
        XCTAssertEqual(clueSpecific, "Spot on, Alice — Venus spins backward!")

        // Incorrect with open rebound MUST NEVER reveal {answer} or tidbit, and renders incorrect motif cleanly
        let krypMotif = NarrativeMotifEvent(
            kind: .categoryKryptonite,
            appliesToCorrect: false,
            variables: ["player": "Bob", "category": "OPERA"],
            fallbackLine: "OPERA has been rough for Bob."
        )
        let reboundMiss = DialogueTemplateRenderer.resolveHostResponse(
            verdict: .incorrect,
            playerName: "Bob",
            expectedAnswer: "SecretAnswerXYZ",
            categoryTitle: "OPERA",
            hostProfile: pirateHost,
            matchContext: JudgeMatchContext(
                canRebound: true,
                clueTidbit: "SecretTidbitXYZ",
                narrativeMotif: krypMotif,
                boardDialogueHelpers: bundledScript
            ),
            rotationSeed: 0
        )
        XCTAssertFalse(reboundMiss.contains("SecretAnswerXYZ"))
        XCTAssertFalse(reboundMiss.contains("SecretTidbitXYZ"))
        XCTAssertTrue(reboundMiss.contains("Nay, Bob"))
        XCTAssertTrue(reboundMiss.contains("OPERA has been rocky waters for Bob."))

        // Incorrect with NO rebound reveals {answer} + verified tidbit cleanly
        let finalMiss = DialogueTemplateRenderer.resolveHostResponse(
            verdict: .incorrect,
            playerName: "Bob",
            expectedAnswer: "Venus",
            categoryTitle: "ASTRONOMY",
            hostProfile: pirateHost,
            matchContext: JudgeMatchContext(
                canRebound: false,
                clueTidbit: "It rotates backward.",
                boardDialogueHelpers: bundledScript
            )
        )
        XCTAssertTrue(finalMiss.contains("true treasure was Venus"))
        XCTAssertTrue(finalMiss.contains("It rotates backward."))

        // 5. End-to-end Judge-Only Mode resolves exact matches, intros, and no-winner reveals in <0.15s with ZERO LLM calls
        let deadLocal = LLMConfig(provider: .ollama, apiKey: "", model: "qwen3:8b", customBaseURL: "http://127.0.0.1:1")
        let t0 = Date()
        let fastExact = await judge.evaluateAnswer(
            category: "HIGH SEAS",
            cluePrompt: "This planet rotates backward.",
            expectedAnswer: "Venus",
            acceptableAnswers: [],
            playerName: "Alice",
            playerTranscript: "What is Venus?",
            round: .single,
            strictness: .authentic,
            playerAlreadyUsedWarning: false,
            hostProfile: pirateHost,
            matchContext: JudgeMatchContext(
                boardDialogueHelpers: bundledScript,
                rotationSeed: 0
            ),
            fastExactMatchEnabled: true,
            judgeOnlyMode: true,
            llmConfig: deadLocal
        )
        let fastNoWinner = await judge.generateNoWinnerReveal(
            category: "HIGH SEAS",
            cluePrompt: "This planet rotates backward.",
            expectedAnswer: "Venus",
            hostProfile: pirateHost,
            clueNoWinnerLine: "All hands stumped — it was Venus, the backward-spinning planet!",
            boardDialogueHelpers: bundledScript,
            judgeOnlyMode: true,
            llmConfig: deadLocal
        )
        let fastIntro = await judge.generateHostIntro(
            hostProfile: pirateHost,
            boardTitle: "Pirate Showdown",
            playerNames: ["Alice", "Bob"],
            boardDialogueHelpers: bundledScript,
            judgeOnlyMode: true,
            llmConfig: deadLocal
        )
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.15)
        XCTAssertEqual(fastExact.verdict, .correct)
        XCTAssertEqual(fastExact.hostResponse, "Aye, Alice — dead on course!")
        XCTAssertEqual(fastNoWinner, "All hands stumped — it was Venus, the backward-spinning planet!")
        XCTAssertTrue(fastIntro.contains("hoist the colors"))
    }
}
