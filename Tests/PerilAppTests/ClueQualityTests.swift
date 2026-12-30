import XCTest
@testable import PerilApp

final class ClueQualityTests: XCTestCase {
    func testClueQualityRejectsAliasesAndBothDirectionsOfAnInverse() {
        let capital = ClueFact(prompt: "This is the capital of France.", answer: "Paris")
        let country = ClueFact(prompt: "Paris is the capital of this country.", answer: "France", aliases: ["The French Republic"])
        XCTAssertFalse(ClueQualityIndex([capital]).permits(country))
        XCTAssertFalse(ClueQualityIndex([country]).permits(capital))
        XCTAssertFalse(ClueQualityIndex([country]).permits(
            ClueFact(prompt: "This republic has a tricolor flag.", answer: "What is the French Republic?")
        ))
        XCTAssertTrue(ClueQualityIndex([capital]).permits(
            ClueFact(prompt: "This English city is in Derbyshire, not France.", answer: "Derby")
        ))
        XCTAssertFalse(ClueQualityIndex([ClueFact(prompt: "One author.", answer: "Émile Zola")]).permits(
            ClueFact(prompt: "A different novel's author.", answer: "Emile Zola")
        ))
    }

    @MainActor
    func testPlayHistorySurvivesRelaunchAndFiltersAnOfflineDeal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = SettingsStore(persistToDisk: false)
        settings.appSupportDirectoryOverride = directory
        settings.hostVoiceEnabled = false
        settings.soundEffectsEnabled = false
        let bank = QuestionBankStore(settings: settings)
        let engine = GameEngine(settings: settings, initialBoard: BundledBoards.openingNightBoard(), questionBank: bank)
        let player = try engine.registerOrReconnectPlayer(existingId: nil, name: "Maya", colorHex: nil, signatureDataURL: nil).get()
        engine.startGame()
        engine.skipRoundIntro()
        XCTAssertTrue(bank.recentlyPlayedClues.isEmpty, "Starting a board must not add unopened clues to play history")
        engine.selectClue(categoryIndex: 0, clueIndex: 0, byPlayerId: player.id)
        let picked = try XCTUnwrap(engine.activeClue?.clue)
        XCTAssertEqual(bank.recentlyPlayedClues.map(\.prompt), [picked.prompt])
        engine.beginFinalPeril()
        XCTAssertEqual(bank.recentlyPlayedClues.count, 1)
        engine.startFinalPerilClue()
        XCTAssertEqual(bank.recentlyPlayedClues.count, 2)
        engine.resetToLobby(keepPlayers: false)

        let reopened = QuestionBankStore(settings: settings)
        XCTAssertEqual(reopened.recentlyPlayedClues.map(\.prompt), bank.recentlyPlayedClues.map(\.prompt))
        let board = try reopened.dealFreshOfflineBoard().board
        XCTAssertEqual(board.totalClueCount, 61)
        var quality = ClueQualityIndex(reopened.recentlyPlayedClues)
        for fact in board.clueFacts {
            XCTAssertTrue(quality.permits(fact), "Repeated or reversed clue: \(fact.prompt)")
            quality.insert(fact)
        }
        XCTAssertEqual(reopened.recentlyPlayedClues.count, 2, "Dealing a board does not count as playing it")
    }

    @MainActor
    func testGeneratedBankBoardAvoidsRecentAnswersAndReciprocalPairs() async throws {
        var candidates: [BankClue] = (0..<13).flatMap { group in
            (0..<7).map { rank in
                BankClue(id: "\(group)-\(rank)", source: "fixture", category: "GROUP \(group)",
                         prompt: "The clue at position \(rank) in set \(group) asks for a specimen.",
                         answer: "Specimen \(group)\(rank)", difficultyRank: rank % 3 + 1)
            }
        }
        candidates += [
            BankClue(id: "capital", source: "fixture", category: "GROUP 0", prompt: "This is France's capital.", answer: "Paris", difficultyRank: 1),
            BankClue(id: "country", source: "fixture", category: "GROUP 1", prompt: "Paris is the capital of this country.", answer: "France", difficultyRank: 1),
            BankClue(id: "alternate", source: "fixture", category: "GROUP 2", prompt: "A wholly new prompt with an old answer.", answer: "Léon Foucault", difficultyRank: 1)
        ]
        let recent = [ClueFact(prompt: "A historical clue from another board.", answer: "Leon Foucault")]
        let board = try await BoardGeneratorService().generateBoard(
            theme: "Truly Random", difficulty: "Classic", extraInstructions: "", mode: .bankOnly,
            bankCandidates: candidates, recentClues: recent, config: nil, onProgress: { _ in }
        )
        XCTAssertEqual(board.totalClueCount, 61)
        var quality = ClueQualityIndex(recent)
        for fact in board.clueFacts {
            XCTAssertTrue(quality.permits(fact), "Repeated or reversed clue: \(fact.prompt)")
            quality.insert(fact)
        }
    }

    func testAIWriterReplacesAnInverseAndFinalAnswerDuplicate() async throws {
        func round(_ name: String, firstPrompt: String, firstAnswer: String) -> [String: Any] {
            let categories: [[String: Any]] = (0..<6).map { category in
                let clues: [[String: String]] = (0..<5).map { clue in
                    let index = category * 5 + clue
                    if index == 0 { return ["prompt": firstPrompt, "answer": firstAnswer] }
                    return ["prompt": "The example numbered \(index) on the \(name) page.",
                            "answer": "Aster \(name == "one" ? 31 : 91)\(index)"]
                }
                return ["title": "CATEGORY \(name) \(category)", "clues": clues]
            }
            return ["categories": categories]
        }

        let single = round("one", firstPrompt: "This is the capital of France.", firstAnswer: "Paris")
        let double = round("two", firstPrompt: "Paris is the capital of this country.", firstAnswer: "France")
        let final: [String: Any] = ["finalClue": ["category": "ART MUSEUMS", "prompt": "The Louvre is in this city.",
                                                  "answer": "Paris", "acceptableAnswers": [String]()]]
        let repairs = ["clues": [
            ["slot": 0, "prompt": "The Atomium is found in this country.", "answer": "Belgium"],
            ["slot": 1, "prompt": "The Uffizi Gallery is in this Italian city.", "answer": "Florence"]
        ]]
        let responses = try [single, double, final, repairs].map { payload in
            let serialized = try JSONSerialization.data(withJSONObject: payload)
            return try JSONSerialization.data(withJSONObject: ["message": ["content": String(decoding: serialized, as: UTF8.self)]])
        }
        FixtureWriterProtocol.setResponses(responses)
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [FixtureWriterProtocol.self]
        let session = URLSession(configuration: sessionConfig)
        defer { session.invalidateAndCancel() }

        let writer = BoardGeneratorService(llmClient: LLMClient(session: session))
        let board = try await writer.generateBoard(
            theme: "Truly Random", difficulty: "Classic", extraInstructions: "", mode: .fullAI,
            config: LLMConfig(provider: .ollama, apiKey: "", model: "fixture", customBaseURL: "http://127.0.0.1:43199"),
            onProgress: { _ in }
        )
        XCTAssertEqual(board.totalClueCount, 61)
        XCTAssertEqual(board.generationCost, APICost())
        XCTAssertEqual(board.singleRound[0].clues[0].answer, "Paris")
        XCTAssertEqual(board.doubleRound[0].clues[0].answer, "Belgium")
        XCTAssertEqual(board.finalClue.answer, "Florence")
    }

    func testLiveRulingRotatesAwayFromRecentlyHeardBoardTemplate() {
        let boardScript = BoardDialogueHelpers(correctPool: ["Yes, {player}."],
                                              incorrectReboundPool: ["No, sorry, {player}."])
        let recent = ["Yes, Maya. That puts you in front."]
        let context = JudgeMatchContext(boardDialogueHelpers: boardScript, recentHostResponses: recent)
        let line = DialogueTemplateRenderer.resolveHostResponse(
            verdict: .correct, playerName: "Maya", expectedAnswer: "Paris", categoryTitle: "Capitals",
            hostProfile: HostProfile(), matchContext: context
        )
        XCTAssertFalse(DialogueTemplateRenderer.repeatsOpening(line, in: recent))
        XCTAssertTrue(line.contains("Maya"))
    }
}


private final class FixtureWriterProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var responses: [Data] = []

    static func setResponses(_ responses: [Data]) {
        lock.lock()
        defer { lock.unlock() }
        self.responses = responses
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.port == 43199
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let data = Self.responses.isEmpty ? nil : Self.responses.removeFirst()
        Self.lock.unlock()
        guard let data, let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
