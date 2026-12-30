import Foundation

@MainActor
public final class BoardStore: ObservableObject {
    @Published public private(set) var boards: [GameBoard] = []
    @Published public private(set) var isSyncingOpenSets: Bool = false
    @Published public private(set) var openSyncStatus: String?

    private let settings: SettingsStore
    private let openTriviaService = OpenTriviaService()
    public let questionBank: QuestionBankStore

    public init(settings: SettingsStore, questionBank: QuestionBankStore? = nil) {
        self.settings = settings
        self.questionBank = questionBank ?? QuestionBankStore(settings: settings)
        reload()
    }

    public func reload() {
        var loaded = BundledBoards.all()
        let dir = settings.customBoardsDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey]) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            var custom: [GameBoard] = []
            for url in files where url.pathExtension.lowercased() == "json" {
                if let data = try? Data(contentsOf: url),
                   let original = try? decoder.decode(GameBoard.self, from: data) {
                    // Format any legacy question-style board into Jeopardy declarative clues AND cache the reformatted file to disk!
                    let formatted = formatBoardCluesAsJeopardy(original)
                    if formatted != original, let updatedData = try? encoder.encode(formatted) {
                        try? updatedData.write(to: url, options: .atomic)
                    }
                    custom.append(formatted)
                }
            }
            custom.sort { a, b in
                // Keep episodes from the same series neatly grouped in chapter order (Part 1, Part 2, Part 3)
                if let sa = a.seriesId, let sb = b.seriesId, sa == sb {
                    return (a.seriesIndex ?? 0) < (b.seriesIndex ?? 0)
                }
                return a.createdAt > b.createdAt
            }
            loaded.append(contentsOf: custom)
        }
        boards = loaded
    }

    /// Returns all saved boards belonging to the same series as `board`, sorted in chapter order (Part 1 -> Part N).
    public func seriesBoards(for board: GameBoard) -> [GameBoard] {
        guard let sid = board.seriesId, !sid.isEmpty else { return [] }
        return boards
            .filter { $0.seriesId == sid }
            .sorted { ($0.seriesIndex ?? 0) < ($1.seriesIndex ?? 0) }
    }

    public func saveCustomBoard(_ board: GameBoard) throws {
        var mutable = formatBoardCluesAsJeopardy(board)
        mutable.isBundled = false
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(mutable)
        let url = settings.customBoardsDirectory.appendingPathComponent("\(mutable.id).json")
        try data.write(to: url, options: .atomic)
        ingestBoardIntoBank(mutable)
        reload()
    }

    /// Instantly deals a fresh, non-repeating 61-clue board from the bundled pre-translated offline bank (0 network calls!).
    @discardableResult
    public func dealOfflineBoard(theme: String? = nil) throws -> GameBoard {
        var (board, _) = try questionBank.dealFreshOfflineBoard(theme: theme)
        board.generationCost = APICost()
        try saveCustomBoard(board)
        APICostHistory.current.record(APICostEntry(title: board.title, cost: APICost()), activity: .board)
        openSyncStatus = "Dealt fresh 61-clue offline board (\(questionBank.unplayedCount) unplayed clues remaining)."
        return board
    }

    private func formatBoardCluesAsJeopardy(_ board: GameBoard) -> GameBoard {
        var copy = board
        copy.singleRound = board.singleRound.map { cat in
            var c = cat
            c.clues = cat.clues.map { q in
                var mq = q
                mq.prompt = OpenTriviaService.toJeopardyClue(q.prompt)
                return mq
            }
            return c
        }
        copy.doubleRound = board.doubleRound.map { cat in
            var c = cat
            c.clues = cat.clues.map { q in
                var mq = q
                mq.prompt = OpenTriviaService.toJeopardyClue(q.prompt)
                return mq
            }
            return c
        }
        copy.finalClue.prompt = OpenTriviaService.toJeopardyClue(board.finalClue.prompt)
        return copy
    }

    private func ingestBoardIntoBank(_ board: GameBoard) {
        var items: [OpenClueItem] = []
        for cat in board.singleRound + board.doubleRound {
            for (i, q) in cat.clues.enumerated() {
                items.append(OpenClueItem(category: cat.title, prompt: q.prompt, answer: q.answer, difficultyRank: i <= 1 ? 1 : (i <= 3 ? 2 : 3)))
            }
        }
        items.append(OpenClueItem(category: board.finalClue.category, prompt: board.finalClue.prompt, answer: board.finalClue.answer, difficultyRank: 3))
        _ = questionBank.ingest(items: items, source: board.title)
    }

    public func deleteCustomBoard(_ board: GameBoard) {
        guard !board.isBundled else { return }
        let url = settings.customBoardsDirectory.appendingPathComponent("\(board.id).json")
        try? FileManager.default.removeItem(at: url)
        reload()
    }

    /// Universal importer supporting Peril JSON, classic Jeopardy JSON, jwolle1 TSV, OpenTDB JSON, The Trivia API JSON, and OpenTriviaQA text.
    @discardableResult
    public func importDataset(from url: URL) throws -> [GameBoard] {
        let data = try Data(contentsOf: url)
        let imported = try OpenTriviaService.importBoards(from: data, filename: url.lastPathComponent)
        for board in imported {
            try saveCustomBoard(board)
        }
        return imported
    }

    public func exportBoard(_ board: GameBoard, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(board)
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Open Trivia Sets Auto-Sync & On-Demand Loading

    /// Only syncs online open trivia sets if the bundled pre-translated offline bank isn't available.
    /// With the bundled 6,100+ clue offline bank present, Peril starts 100% offline with zero external trivia API calls!
    public func syncInitialOpenSetsIfNeeded() {
        guard questionBank.totalCount < 500, !isSyncingOpenSets else { return }
        Task {
            _ = await loadAllOpenSources(quiet: true)
            _ = await questionBank.growBankFromOpenSources()
        }
    }

    @discardableResult
    public func loadAllOpenSources(quiet: Bool = false) async -> [GameBoard] {
        guard !isSyncingOpenSets else { return [] }
        isSyncingOpenSets = true
        openSyncStatus = "Loading open trivia sets (The Trivia API, OpenTriviaQA & OpenTDB)..."
        defer { isSyncingOpenSets = false }

        var added: [GameBoard] = []

        // 1. The Trivia API (fast, parallel)
        openSyncStatus = "Loading 61-clue board from The Trivia API..."
        if let board = try? await openTriviaService.fetchTheTriviaAPIBoard(recentClues: questionBank.recentlyPlayedClues) {
            try? saveCustomBoard(board)
            added.append(board)
        }

        // 2. OpenTriviaQA (GitHub CC BY-SA 4.0)
        openSyncStatus = "Loading 61-clue board from OpenTriviaQA (CC BY-SA 4.0)..."
        if let board = try? await openTriviaService.fetchOpenTriviaQABoard(recentClues: questionBank.recentlyPlayedClues) {
            try? saveCustomBoard(board)
            added.append(board)
        }

        // 3. OpenTDB (CC BY-SA 4.0, respects 5s rate limit)
        if let board = try? await openTriviaService.fetchOpenTDBBoard(recentClues: questionBank.recentlyPlayedClues, onStatus: { [weak self] msg in
            Task { @MainActor in self?.openSyncStatus = msg }
        }) {
            try? saveCustomBoard(board)
            added.append(board)
        }

        if added.isEmpty {
            openSyncStatus = quiet ? nil : "Could not reach open trivia APIs (check internet connection)."
        } else {
            openSyncStatus = "Loaded \(added.count) open trivia board\(added.count == 1 ? "" : "s") (\(added.count * 61) clues)!"
        }
        return added
    }

    @discardableResult
    public func loadSingleOpenSource(_ source: OpenTriviaSource) async throws -> GameBoard {
        isSyncingOpenSets = true
        defer { isSyncingOpenSets = false }

        let board: GameBoard
        switch source {
        case .theTriviaAPI:
            openSyncStatus = "Fetching fresh board from The Trivia API..."
            board = try await openTriviaService.fetchTheTriviaAPIBoard(recentClues: questionBank.recentlyPlayedClues)
        case .openTriviaQA:
            openSyncStatus = "Fetching fresh board from OpenTriviaQA (GitHub CC BY-SA 4.0)..."
            board = try await openTriviaService.fetchOpenTriviaQABoard(recentClues: questionBank.recentlyPlayedClues)
        case .openTDB:
            openSyncStatus = "Fetching fresh board from Open Trivia DB..."
            board = try await openTriviaService.fetchOpenTDBBoard(recentClues: questionBank.recentlyPlayedClues) { [weak self] msg in
                Task { @MainActor in self?.openSyncStatus = msg }
            }
        }
        try saveCustomBoard(board)
        openSyncStatus = "Added \"\(board.title)\" (61 clues)!"
        return board
    }
}
