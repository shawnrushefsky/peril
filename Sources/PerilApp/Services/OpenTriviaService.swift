import Foundation

public enum OpenTriviaSource: String, CaseIterable, Identifiable, Sendable {
    case theTriviaAPI = "the_trivia_api"
    case openTriviaQA = "opentriviaqa"
    case openTDB = "opentdb"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .theTriviaAPI: return "The Trivia API"
        case .openTriviaQA: return "OpenTriviaQA (GitHub)"
        case .openTDB: return "Open Trivia DB (OpenTDB)"
        }
    }

    public var licenseNote: String {
        switch self {
        case .theTriviaAPI: return "Free open API (the-trivia-api.com)"
        case .openTriviaQA: return "CC BY-SA 4.0 (github.com/uberspot/OpenTriviaQA)"
        case .openTDB: return "CC BY-SA 4.0 (opentdb.com)"
        }
    }
}

public struct OpenClueItem: Sendable, Equatable {
    public let category: String
    public let prompt: String
    public let answer: String
    public let difficultyRank: Int // 1 = easy, 2 = medium, 3 = hard
    public let preferredValue: Int?
    public let preferredRound: RoundKind?

    public init(
        category: String,
        prompt: String,
        answer: String,
        difficultyRank: Int = 2,
        preferredValue: Int? = nil,
        preferredRound: RoundKind? = nil
    ) {
        self.category = category
        self.prompt = prompt
        self.answer = answer
        self.difficultyRank = difficultyRank
        self.preferredValue = preferredValue
        self.preferredRound = preferredRound
    }
}

public enum OpenTriviaError: LocalizedError {
    case networkFailure(String)
    case insufficientClues(String)
    case unsupportedFormat(String)

    public var errorDescription: String? {
        switch self {
        case .networkFailure(let msg): return "Network error loading open trivia: \(msg)"
        case .insufficientClues(let msg): return "Not enough usable open-response clues: \(msg)"
        case .unsupportedFormat(let msg): return "Unsupported dataset format: \(msg)"
        }
    }
}

/// Fetches and parses free/open trivia sets from:
/// - The Trivia API (v2, no API key)
/// - OpenTriviaQA (GitHub CC BY-SA 4.0)
/// - Open Trivia Database / OpenTDB (CC BY-SA 4.0)
/// Plus local dataset imports (Peril JSON, classic Jeopardy JSON, jwolle1 TSV, OpenTDB JSON, OpenTriviaQA text).
public final class OpenTriviaService: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Raw Batch Fetchers for QuestionBankStore Ingestion

    public func fetchRawTheTriviaAPIBatch() async -> [OpenClueItem] {
        let slugs: [(slug: String, title: String)] = [
            ("science", "SCIENCE"),
            ("history", "WORLD HISTORY"),
            ("geography", "GEOGRAPHY"),
            ("film_and_tv", "FILM & TELEVISION"),
            ("music", "MUSIC"),
            ("arts_and_literature", "ARTS & LITERATURE"),
            ("food_and_drink", "FOOD & DRINK"),
            ("sport_and_leisure", "SPORTS & LEISURE"),
            ("society_and_culture", "SOCIETY & CULTURE"),
            ("general_knowledge", "GENERAL KNOWLEDGE")
        ]
        var collected: [OpenClueItem] = []
        await withTaskGroup(of: [OpenClueItem].self) { group in
            for cat in slugs {
                group.addTask { [session] in
                    let url = URL(string: "https://the-trivia-api.com/v2/questions?categories=\(cat.slug)&limit=20")!
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 15
                    guard let (data, resp) = try? await session.data(for: req),
                          let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                          let items = try? Self.parseTheTriviaAPIJSON(data, overrideCategoryTitle: cat.title) else {
                        return []
                    }
                    return items
                }
            }
            for await batch in group { collected.append(contentsOf: batch) }
        }
        return collected
    }

    public func fetchRawOpenTriviaQABatch(categoryCount: Int = 16, maxPerCategory: Int = 45) async -> [OpenClueItem] {
        let rawCategories: [(file: String, title: String)] = [
            ("animals", "ANIMALS"),
            ("celebrities", "CELEBRITIES"),
            ("entertainment", "ENTERTAINMENT"),
            ("general", "GENERAL KNOWLEDGE"),
            ("geography", "WORLD GEOGRAPHY"),
            ("history", "HISTORY"),
            ("hobbies", "HOBBIES & GAMES"),
            ("humanities", "HUMANITIES"),
            ("literature", "LITERATURE"),
            ("movies", "MOVIES"),
            ("music", "MUSIC"),
            ("people", "FAMOUS PEOPLE"),
            ("science-technology", "SCIENCE & TECH"),
            ("sports", "SPORTS"),
            ("television", "TELEVISION"),
            ("video-games", "VIDEO GAMES"),
            ("world", "AROUND THE WORLD")
        ]
        var collected: [OpenClueItem] = []
        await withTaskGroup(of: [OpenClueItem].self) { group in
            for cat in rawCategories.prefix(categoryCount) {
                group.addTask { [session] in
                    let url = URL(string: "https://raw.githubusercontent.com/uberspot/OpenTriviaQA/master/categories/\(cat.file)")!
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 15
                    guard let (data, resp) = try? await session.data(for: req),
                          let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                          let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                        return []
                    }
                    return Array(Self.parseOpenTriviaQAText(text, categoryTitle: cat.title).shuffled().prefix(maxPerCategory))
                }
            }
            for await batch in group { collected.append(contentsOf: batch) }
        }
        return collected
    }

    public func fetchRawOpenTDBBatch() async -> [OpenClueItem] {
        let url = URL(string: "https://opentdb.com/api.php?amount=50&type=multiple&encode=base64")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let items = try? Self.parseOpenTDBJSON(data) else {
            return []
        }
        return items
    }

    // MARK: - Live Open API Loaders

    /// Fetches a full 61-clue board from The Trivia API (no key, fast, 10 rich categories).
    public func fetchTheTriviaAPIBoard(titleSuffix: String? = nil, recentClues: [ClueFact] = []) async throws -> GameBoard {
        let allCategories: [(slug: String, title: String)] = [
            ("science", "SCIENCE"),
            ("history", "WORLD HISTORY"),
            ("geography", "GEOGRAPHY"),
            ("film_and_tv", "FILM & TELEVISION"),
            ("music", "MUSIC"),
            ("arts_and_literature", "ARTS & LITERATURE"),
            ("food_and_drink", "FOOD & DRINK"),
            ("sport_and_leisure", "SPORTS & LEISURE"),
            ("society_and_culture", "SOCIETY & CULTURE"),
            ("general_knowledge", "GENERAL KNOWLEDGE")
        ]

        var buckets: [String: [OpenClueItem]] = [:]

        // Fetch 10 categories in parallel (12 questions each so filtering still leaves plenty of clues!)
        try await withThrowingTaskGroup(of: (String, [OpenClueItem]).self) { group in
            for cat in allCategories {
                group.addTask { [session] in
                    let url = URL(string: "https://the-trivia-api.com/v2/questions?categories=\(cat.slug)&limit=12")!
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 15
                    let (data, resp) = try await session.data(for: req)
                    guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        throw OpenTriviaError.networkFailure("The Trivia API returned status \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
                    }
                    let items = try Self.parseTheTriviaAPIJSON(data, overrideCategoryTitle: cat.title)
                    return (cat.title, items)
                }
            }
            for try await (title, items) in group {
                buckets[title, default: []].append(contentsOf: items)
            }
        }

        // Also fetch an extra mixed batch to split into 2 more themed categories so Single+Double have 12 distinct categories!
        if let bonusURL = URL(string: "https://the-trivia-api.com/v2/questions?limit=30") {
            var req = URLRequest(url: bonusURL)
            req.timeoutInterval = 15
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let bonusItems = try? Self.parseTheTriviaAPIJSON(data) {
                let easyMed = bonusItems.filter { $0.difficultyRank <= 2 }
                let hard = bonusItems.filter { $0.difficultyRank >= 3 }
                if easyMed.count >= 5 { buckets["POTPOURRI"] = easyMed }
                if hard.count >= 5 { buckets["CHAMPIONS CHALLENGE"] = hard }
            }
        }

        let suffix = titleSuffix.map { " (\($0))" } ?? ""
        return try Self.assembleBoard(
            from: buckets,
            title: "The Trivia API Showdown\(suffix)",
            description: "61-clue board assembled from The Trivia API (the-trivia-api.com), filtered for spoken Peril play.",
            difficulty: "Classic",
            idPrefix: "open-triviaapi",
            recentClues: recentClues
        )
    }

    /// Fetches a full 61-clue board from OpenTriviaQA on GitHub (CC BY-SA 4.0).
    public func fetchOpenTriviaQABoard(titleSuffix: String? = nil, recentClues: [ClueFact] = []) async throws -> GameBoard {
        let rawCategories: [(file: String, title: String)] = [
            ("animals", "ANIMALS"),
            ("celebrities", "CELEBRITIES"),
            ("entertainment", "ENTERTAINMENT"),
            ("general", "GENERAL KNOWLEDGE"),
            ("geography", "WORLD GEOGRAPHY"),
            ("history", "HISTORY"),
            ("hobbies", "HOBBIES & GAMES"),
            ("humanities", "HUMANITIES"),
            ("literature", "LITERATURE"),
            ("movies", "MOVIES"),
            ("music", "MUSIC"),
            ("people", "FAMOUS PEOPLE"),
            ("science-technology", "SCIENCE & TECH"),
            ("sports", "SPORTS"),
            ("television", "TELEVISION"),
            ("video-games", "VIDEO GAMES"),
            ("world", "AROUND THE WORLD")
        ].shuffled()

        let chosen = Array(rawCategories.prefix(14))
        var buckets: [String: [OpenClueItem]] = [:]

        await withTaskGroup(of: (String, [OpenClueItem]).self) { group in
            for cat in chosen {
                group.addTask { [session] in
                    let url = URL(string: "https://raw.githubusercontent.com/uberspot/OpenTriviaQA/master/categories/\(cat.file)")!
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 15
                    guard let (data, resp) = try? await session.data(for: req),
                          let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                          let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                        return (cat.title, [])
                    }
                    let parsed = Self.parseOpenTriviaQAText(text, categoryTitle: cat.title)
                    return (cat.title, parsed.shuffled())
                }
            }
            for await (title, items) in group {
                if items.count >= 5 {
                    buckets[title] = items
                }
            }
        }

        let suffix = titleSuffix.map { " (\($0))" } ?? ""
        return try Self.assembleBoard(
            from: buckets,
            title: "OpenTriviaQA Classic\(suffix)",
            description: "61-clue open board from uberspot/OpenTriviaQA (CC BY-SA 4.0), filtered for spoken Peril play.",
            difficulty: "Classic",
            idPrefix: "open-opentriviaqa",
            recentClues: recentClues
        )
    }

    /// Fetches a full 61-clue board from Open Trivia Database (opentdb.com, CC BY-SA 4.0),
    /// respecting OpenTDB's 1-request-per-5s rate limit and using base64 encoding + session tokens.
    public func fetchOpenTDBBoard(titleSuffix: String? = nil, recentClues: [ClueFact] = [], onStatus: (@Sendable (String) -> Void)? = nil) async throws -> GameBoard {
        var tokenParam = ""
        if let tokURL = URL(string: "https://opentdb.com/api_token.php?command=request"),
           let (tokData, _) = try? await session.data(from: tokURL),
           let root = try? JSONSerialization.jsonObject(with: tokData) as? [String: Any],
           let tok = root["token"] as? String, !tok.isEmpty {
            tokenParam = "&token=\(tok)"
        }

        var allItems: [OpenClueItem] = []

        // 2 batches of 50 (100 total clues) spaced 5.2s apart per OpenTDB rate limit
        for batch in 1...2 {
            onStatus?("Fetching OpenTDB batch \(batch) of 2 (CC BY-SA 4.0)...")
            let url = URL(string: "https://opentdb.com/api.php?amount=50&type=multiple&encode=base64\(tokenParam)")!
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw OpenTriviaError.networkFailure("OpenTDB returned status \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
            }
            let items = try Self.parseOpenTDBJSON(data)
            allItems.append(contentsOf: items)

            if batch == 1 {
                onStatus?("Respecting OpenTDB 5s rate limit before batch 2...")
                try? await Task.sleep(for: .milliseconds(5300))
            }
        }

        let buckets = Self.bucketizeItems(allItems)
        let suffix = titleSuffix.map { " (\($0))" } ?? ""
        return try Self.assembleBoard(
            from: buckets,
            title: "Open Trivia DB Mix\(suffix)",
            description: "61-clue board from Open Trivia DB (opentdb.com, CC BY-SA 4.0), filtered for spoken Peril play.",
            difficulty: "Classic",
            idPrefix: "open-opentdb",
            recentClues: recentClues
        )
    }

    // MARK: - Universal Local File Importer (Supports 5 Open Trivia Formats!)

    public static func importBoards(from data: Data, filename: String) throws -> [GameBoard] {
        // 1. Native Peril GameBoard JSON
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let nativeBoard = try? decoder.decode(GameBoard.self, from: data) {
            var copy = nativeBoard
            copy.isBundled = false
            return [copy]
        }

        // 2. OpenTDB JSON dump ({ "results": [...] })
        if let openTDBItems = try? parseOpenTDBJSON(data), openTDBItems.count >= 15 {
            let board = try assembleBoard(
                from: bucketizeItems(openTDBItems),
                title: cleanFilenameTitle(filename, fallback: "OpenTDB Import"),
                description: "Imported OpenTDB JSON dataset (\(openTDBItems.count) usable clues, CC BY-SA 4.0).",
                difficulty: "Classic",
                idPrefix: "import-opentdb"
            )
            return [board]
        }

        // 3. The Trivia API JSON array
        if let triviaAPIItems = try? parseTheTriviaAPIJSON(data), triviaAPIItems.count >= 15 {
            let board = try assembleBoard(
                from: bucketizeItems(triviaAPIItems),
                title: cleanFilenameTitle(filename, fallback: "The Trivia API Import"),
                description: "Imported The Trivia API JSON dataset (\(triviaAPIItems.count) usable clues).",
                difficulty: "Classic",
                idPrefix: "import-triviaapi"
            )
            return [board]
        }

        // 4. Classic Jeopardy JSON dataset (JEOPARDY_QUESTIONS1.json format)
        if let jeopardyBoards = try? parseClassicJeopardyJSON(data, filename: filename), !jeopardyBoards.isEmpty {
            return jeopardyBoards
        }

        // 5. Text formats: jwolle1 Jeopardy TSV or OpenTriviaQA #Q/^ text
        if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            if text.contains("\t") && text.lowercased().contains("category") && text.lowercased().contains("round") {
                let tsvBoards = try parseJeopardyTSV(text, filename: filename)
                if !tsvBoards.isEmpty { return tsvBoards }
            }
            if text.contains("#Q ") && text.contains("^ ") {
                let qaItems = parseOpenTriviaQAText(text, categoryTitle: cleanFilenameTitle(filename, fallback: "OPEN TRIVIA"))
                if qaItems.count >= 5 {
                    let board = try assembleBoard(
                        from: bucketizeItems(qaItems),
                        title: cleanFilenameTitle(filename, fallback: "OpenTriviaQA Pack"),
                        description: "Imported OpenTriviaQA file (\(qaItems.count) clues, CC BY-SA 4.0).",
                        difficulty: "Classic",
                        idPrefix: "import-qa"
                    )
                    return [board]
                }
            }
        }

        throw OpenTriviaError.unsupportedFormat("Could not recognize format of \(filename). Supported: Peril JSON, Jeopardy JSON, jwolle1 TSV, OpenTDB JSON, The Trivia API JSON, OpenTriviaQA text.")
    }

    // MARK: - Format Parsers

    public static func parseTheTriviaAPIJSON(_ data: Data, overrideCategoryTitle: String? = nil) throws -> [OpenClueItem] {
        struct Item: Codable {
            struct QText: Codable { let text: String }
            let category: String?
            let correctAnswer: String
            let question: QText
            let difficulty: String?
        }

        let decoded = try JSONDecoder().decode([Item].self, from: data)
        return decoded.compactMap { item in
            let rawPrompt = cleanClueText(item.question.text)
            let answer = cleanClueText(item.correctAnswer)
            guard isPlayableOpenResponse(prompt: rawPrompt, answer: answer) else { return nil }
            let prompt = toJeopardyClue(rawPrompt)
            let cat = (overrideCategoryTitle ?? formatCategoryTitle(item.category ?? "GENERAL KNOWLEDGE")).uppercased()
            return OpenClueItem(
                category: cat,
                prompt: prompt,
                answer: answer,
                difficultyRank: difficultyRank(item.difficulty)
            )
        }
    }

    public static func parseOpenTDBJSON(_ data: Data) throws -> [OpenClueItem] {
        struct Root: Codable {
            struct Item: Codable {
                let category: String
                let difficulty: String?
                let question: String
                let correct_answer: String
            }
            let response_code: Int?
            let results: [Item]
        }

        let decoded = try JSONDecoder().decode(Root.self, from: data)
        return decoded.results.compactMap { item in
            let rawCat = decodeOpenTDBField(item.category)
            let rawQ = decodeOpenTDBField(item.question)
            let rawA = decodeOpenTDBField(item.correct_answer)
            let rawDiff = item.difficulty.map(decodeOpenTDBField)

            let rawPrompt = cleanClueText(rawQ)
            let answer = cleanClueText(rawA)
            guard isPlayableOpenResponse(prompt: rawPrompt, answer: answer) else { return nil }
            let prompt = toJeopardyClue(rawPrompt)

            // Clean "Entertainment: Film" -> "FILM", "Science: Computers" -> "COMPUTERS"
            let cleanCat = rawCat
                .replacingOccurrences(of: "Entertainment: ", with: "")
                .replacingOccurrences(of: "Science: ", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()

            return OpenClueItem(
                category: cleanCat.isEmpty ? "GENERAL KNOWLEDGE" : cleanCat,
                prompt: prompt,
                answer: answer,
                difficultyRank: difficultyRank(rawDiff)
            )
        }
    }

    public static func parseOpenTriviaQAText(_ text: String, categoryTitle: String) -> [OpenClueItem] {
        var items: [OpenClueItem] = []
        var currentQ: [String] = []
        var currentA: String?

        func flush() {
            let rawPrompt = cleanClueText(currentQ.joined(separator: " "))
            let answer = cleanClueText(currentA ?? "")
            if isPlayableOpenResponse(prompt: rawPrompt, answer: answer) {
                items.append(OpenClueItem(
                    category: categoryTitle.uppercased(),
                    prompt: toJeopardyClue(rawPrompt),
                    answer: answer,
                    difficultyRank: 2
                ))
            }
            currentQ = []
            currentA = nil
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#Q ") {
                if !currentQ.isEmpty && currentA != nil { flush() }
                currentQ = [String(line.dropFirst(3))]
                currentA = nil
            } else if line.hasPrefix("^ ") {
                currentA = String(line.dropFirst(2))
            } else if line.isEmpty {
                if !currentQ.isEmpty && currentA != nil { flush() }
            } else if currentA == nil && !currentQ.isEmpty && !line.hasPrefix("A ") && !line.hasPrefix("B ") && !line.hasPrefix("C ") && !line.hasPrefix("D ") {
                currentQ.append(line)
            }
        }
        if !currentQ.isEmpty && currentA != nil { flush() }
        return items
    }

    /// Parses classic open Jeopardy JSON (`[{ "category", "value", "question", "answer", "round", "show_number" }]`)
    /// into up to 12 full 61-clue GameBoards (grouped by show_number when complete shows exist, or assembled cleanly).
    public static func parseClassicJeopardyJSON(_ data: Data, filename: String, maxBoards: Int = 12) throws -> [GameBoard] {
        struct JClue: Codable {
            let category: String
            let value: String?
            let question: String
            let answer: String
            let round: String?
            let show_number: String?
            let air_date: String?
        }

        let decoded = try JSONDecoder().decode([JClue].self, from: data)
        guard !decoded.isEmpty else { return [] }

        // Group by show_number when available
        let byShow = Dictionary(grouping: decoded) { $0.show_number ?? "mixed" }
        var boards: [GameBoard] = []

        for (showNum, clues) in byShow.sorted(by: { $0.key > $1.key }) {
            if boards.count >= maxBoards { break }
            let singleItems = clues.filter { ($0.round ?? "").localizedCaseInsensitiveContains("jeopardy") && !($0.round ?? "").localizedCaseInsensitiveContains("double") && !($0.round ?? "").localizedCaseInsensitiveContains("final") }
            let doubleItems = clues.filter { ($0.round ?? "").localizedCaseInsensitiveContains("double") }
            let finalItems = clues.filter { ($0.round ?? "").localizedCaseInsensitiveContains("final") }

            if singleItems.count >= 25 && doubleItems.count >= 25 {
                let singleCats = buildJeopardyCategories(from: singleItems.map { ($0.category, $0.question, $0.answer, parseMoneyValue($0.value)) }, round: .single)
                let doubleCats = buildJeopardyCategories(from: doubleItems.map { ($0.category, $0.question, $0.answer, parseMoneyValue($0.value)) }, round: .double)
                if singleCats.count == 6 && doubleCats.count == 6 {
                    let fc = finalItems.first.map {
                        FinalClue(category: cleanClueText($0.category).uppercased(), prompt: cleanClueText($0.question), answer: cleanClueText($0.answer))
                    } ?? FinalClue(category: "FINAL PERIL", prompt: cleanClueText(doubleItems.last!.question), answer: cleanClueText(doubleItems.last!.answer))
                    let airDate = clues.first?.air_date.map { " (\($0))" } ?? ""
                    boards.append(GameBoard(
                        id: "import-j-\(showNum)-\(UUID().uuidString.prefix(6))",
                        title: "Show #\(showNum)\(airDate)",
                        description: "Imported Jeopardy-format episode from \(filename).",
                        difficulty: "Classic",
                        isBundled: false,
                        singleRound: singleCats,
                        doubleRound: doubleCats,
                        finalClue: fc
                    ))
                }
            }
        }

        // Fallback: assemble a fresh board from all clues if no complete single show was found
        if boards.isEmpty {
            let items = decoded.compactMap { c -> OpenClueItem? in
                let p = cleanClueText(c.question)
                let a = cleanClueText(c.answer)
                guard !p.isEmpty, !a.isEmpty else { return nil }
                return OpenClueItem(category: cleanClueText(c.category).uppercased(), prompt: p, answer: a, difficultyRank: 2)
            }
            if items.count >= 30 {
                let board = try assembleBoard(
                    from: bucketizeItems(items),
                    title: cleanFilenameTitle(filename, fallback: "Imported Trivia Board"),
                    description: "Imported from \(filename).",
                    difficulty: "Classic",
                    idPrefix: "import-jmix"
                )
                boards.append(board)
            }
        }

        return boards
    }

    /// Parses `jwolle1/jeopardy_clue_dataset` TSV format:
    /// Header: round, clue_value, daily_double_value, category, comments, answer, question, air_date, notes
    /// (Note: in jwolle1's dataset, `answer` is the clue shown to players, and `question` is the correct response!)
    public static func parseJeopardyTSV(_ text: String, filename: String, maxBoards: Int = 12) throws -> [GameBoard] {
        let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count > 1 else { return [] }

        let header = lines[0].components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let roundIdx = header.firstIndex(of: "round"),
              let valIdx = header.firstIndex(of: "clue_value"),
              let catIdx = header.firstIndex(of: "category"),
              let promptIdx = header.firstIndex(of: "answer"),
              let respIdx = header.firstIndex(of: "question") else {
            return []
        }
        let dateIdx = header.firstIndex(of: "air_date")

        struct Row {
            let round: String
            let value: Int
            let category: String
            let prompt: String
            let answer: String
            let airDate: String
        }

        var rows: [Row] = []
        for line in lines.dropFirst() {
            let cols = line.components(separatedBy: "\t")
            let needed = max(roundIdx, valIdx, catIdx, promptIdx, respIdx)
            guard cols.count > needed else { continue }
            let prompt = cleanClueText(cols[promptIdx])
            let answer = cleanClueText(cols[respIdx])
            guard !prompt.isEmpty, !answer.isEmpty else { continue }
            rows.append(Row(
                round: cols[roundIdx].trimmingCharacters(in: .whitespaces),
                value: parseMoneyValue(cols[valIdx]),
                category: cleanClueText(cols[catIdx]).uppercased(),
                prompt: prompt,
                answer: answer,
                airDate: dateIdx.flatMap { $0 < cols.count ? cols[$0] : nil } ?? "mixed"
            ))
        }

        let byDate = Dictionary(grouping: rows, by: \.airDate)
        var boards: [GameBoard] = []

        for (date, showRows) in byDate.sorted(by: { $0.key > $1.key }) {
            if boards.count >= maxBoards { break }
            let r1 = showRows.filter { $0.round == "1" }
            let r2 = showRows.filter { $0.round == "2" }
            let r3 = showRows.filter { $0.round == "3" }

            let singleCats = buildJeopardyCategories(from: r1.map { ($0.category, $0.prompt, $0.answer, $0.value) }, round: .single)
            let doubleCats = buildJeopardyCategories(from: r2.map { ($0.category, $0.prompt, $0.answer, $0.value) }, round: .double)
            if singleCats.count == 6 && doubleCats.count == 6 {
                let fc = r3.first.map {
                    FinalClue(category: $0.category, prompt: $0.prompt, answer: $0.answer)
                } ?? FinalClue(category: "FINAL PERIL", prompt: r2.last!.prompt, answer: r2.last!.answer)

                boards.append(GameBoard(
                    id: "import-tsv-\(date)-\(UUID().uuidString.prefix(6))",
                    title: "Archive Episode \(date)",
                    description: "Imported TSV episode from \(filename).",
                    difficulty: "Classic",
                    isBundled: false,
                    singleRound: singleCats,
                    doubleRound: doubleCats,
                    finalClue: fc
                ))
            }
        }
        return boards
    }

    // MARK: - Board Assembly & Filtering Helpers

    /// Canonical answer fingerprint (strips leading articles & punctuation) so two clues
    /// with the same answer (e.g. "The Beatles" and "Beatles") are never placed on the same board.
    public static func normalizedAnswerKey(_ answer: String) -> String {
        ClueFact.answerWords(answer).joined()
    }

    public static func assembleBoard(
        from buckets: [String: [OpenClueItem]],
        title: String,
        description: String,
        difficulty: String,
        idPrefix: String,
        theme: String? = nil,
        recentClues: [ClueFact] = []
    ) throws -> GameBoard {
        // Deduplicate both prompts AND canonical answers across all buckets so no two clues on a board ever share an answer!
        var seenPrompts = Set<String>()
        var seenAnswers = Set<String>()
        let recent = ClueQualityIndex(recentClues)
        var cleanBuckets: [(title: String, items: [OpenClueItem])] = []
        for (cat, items) in buckets.shuffled() {
            var unique: [OpenClueItem] = []
            for item in items.shuffled() {
                let fact = ClueFact(prompt: item.prompt, answer: item.answer)
                let pKey = fact.promptKey
                let aKey = normalizedAnswerKey(item.answer)
                guard !pKey.isEmpty, !aKey.isEmpty, !recent.repeats(fact) else { continue }
                guard !containsAnswerLeak(answer: item.answer, in: item.prompt),
                      !containsAnswerLeak(answer: item.answer, in: cat, isCategoryTitle: true) else {
                    continue
                }
                if !seenPrompts.contains(pKey) && !seenAnswers.contains(aKey) {
                    seenPrompts.insert(pKey)
                    seenAnswers.insert(aKey)
                    unique.append(item)
                }
            }
            if !unique.isEmpty {
                cleanBuckets.append((cat, unique))
            }
        }

        // Split any large bucket into two sub-categories if we have fewer than 12 categories with >= 5 items
        var usableCats = cleanBuckets.filter { $0.items.count >= 5 }.shuffled()
        var leftoverPool = cleanBuckets.filter { $0.items.count < 5 }.flatMap(\.items).shuffled()

        // If fewer than 12 categories have >= 5 items, split large categories or synthesize grab-bag categories from leftover pool
        var splitCounter = 1
        while usableCats.count < 12 {
            if let bigIdx = usableCats.firstIndex(where: { $0.items.count >= 10 }) {
                let big = usableCats[bigIdx]
                let firstHalf = Array(big.items.prefix(5))
                let rest = Array(big.items.dropFirst(5))
                usableCats[bigIdx] = (big.title, firstHalf)
                usableCats.append(("\(big.title) II", rest))
            } else if leftoverPool.count >= 5 {
                let slice = Array(leftoverPool.prefix(5))
                leftoverPool.removeFirst(5)
                let bagTitles = ["POTPOURRI", "TRIVIA MIX", "GRAB BAG", "WILD CARD", "GENERAL MIX", "FINAL MIX"]
                let bagTitle = bagTitles[(splitCounter - 1) % bagTitles.count]
                usableCats.append((bagTitle, slice))
                splitCounter += 1
            } else {
                break
            }
        }

        var quality = ClueQualityIndex(recentClues)
        var chosen: [(title: String, items: [OpenClueItem])] = []

        func takeCategory(_ title: String, from items: [OpenClueItem]) {
            var trial = quality
            var selected: [OpenClueItem] = []
            for item in items {
                let fact = ClueFact(prompt: item.prompt, answer: item.answer)
                guard trial.permits(fact) else { continue }
                trial.insert(fact)
                selected.append(item)
                if selected.count == 5 {
                    quality = trial
                    chosen.append((title, selected))
                    break
                }
            }
        }

        for category in usableCats where chosen.count < 12 {
            takeCategory(category.title, from: category.items)
        }
        let remaining = cleanBuckets.flatMap(\.items)
        while chosen.count < 12 {
            let count = chosen.count
            takeCategory("POTPOURRI \(count + 1)", from: remaining)
            if count == chosen.count { break }
        }
        guard chosen.count == 12 else {
            throw OpenTriviaError.insufficientClues("Only assembled \(chosen.count) distinct categories. Try a broader theme or add more clues to the bank.")
        }

        var singleRound = chosen.prefix(6).map { buildRoundCategory(title: $0.title, items: $0.items, round: .single) }
        var doubleRound = chosen.suffix(6).map { buildRoundCategory(title: $0.title, items: $0.items, round: .double) }

        // Place authentic Daily Doubles (1 in Single, 2 in Double, rows 3-5)
        placeDailyDoubles(in: &singleRound, count: 1)
        placeDailyDoubles(in: &doubleRound, count: 2)

        // Choose Final Peril clue from unused items — prioritizing direct theme match FIRST when themed,
        // and difficulty rank second (with a unique answer not already used in Single or Double Peril)!
        let themeTokens = (theme?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? QuestionBankStore.themeTokens(from: theme!)
            : []
        func itemThemeScore(_ item: OpenClueItem) -> Double {
            guard !themeTokens.isEmpty else { return 0 }
            let dummy = BankClue(
                id: "",
                source: "",
                category: item.category,
                prompt: item.prompt,
                answer: item.answer,
                difficultyRank: item.difficultyRank
            )
            return QuestionBankStore.themeRelevanceScore(clue: dummy, tokens: themeTokens)
        }
        let finalCandidates = remaining
            .filter { quality.permits(ClueFact(prompt: $0.prompt, answer: $0.answer)) }
            .sorted { a, b in
                if !themeTokens.isEmpty {
                    let aRel = itemThemeScore(a)
                    let bRel = itemThemeScore(b)
                    if aRel != bRel { return aRel > bRel }
                }
                return a.difficultyRank > b.difficultyRank
            }

        let reserve = [
            OpenClueItem(category: "WORLD GEOGRAPHY", prompt: "This South American nation shares a land border with every country on its continent except Chile and Ecuador.", answer: "Brazil", difficultyRank: 3),
            OpenClueItem(category: "PHYSICS", prompt: "In 1851, his pendulum demonstration in the Paris Panthéon gave a visible demonstration of Earth's rotation.", answer: "Léon Foucault", difficultyRank: 3),
            OpenClueItem(category: "WORLD LITERATURE", prompt: "The knight of the mournful countenance takes the field in this author's two-part novel, published in 1605 and 1615.", answer: "Miguel de Cervantes", difficultyRank: 3)
        ].first { item in
            let fact = ClueFact(prompt: item.prompt, answer: item.answer)
            return !recent.repeats(fact) && quality.permits(fact)
        }
        guard let finalItem = finalCandidates.first ?? reserve else {
            throw OpenTriviaError.insufficientClues("Could not find a distinct Final Peril clue.")
        }
        let finalClue = FinalClue(
            category: finalItem.category.uppercased(),
            prompt: finalItem.prompt,
            answer: finalItem.answer
        )

        return GameBoard(
            id: "\(idPrefix)-\(UUID().uuidString.prefix(8).lowercased())",
            title: title,
            description: description,
            difficulty: difficulty,
            isBundled: false,
            createdAt: Date(),
            singleRound: singleRound,
            doubleRound: doubleRound,
            finalClue: finalClue
        )
    }

    private static func buildRoundCategory(title: String, items: [OpenClueItem], round: RoundKind) -> TriviaCategory {
        // Pick 5 clues and sort easy -> medium -> hard so values escalate authentically!
        let picked = Array(items.shuffled().prefix(5)).sorted { $0.difficultyRank < $1.difficultyRank }
        let values = round.baseValues
        let clues = values.enumerated().map { idx, val in
            let item = picked[idx]
            return Clue(value: val, prompt: item.prompt, answer: item.answer)
        }
        return TriviaCategory(title: title.uppercased(), clues: clues)
    }

    private static func buildJeopardyCategories(
        from rows: [(cat: String, prompt: String, answer: String, value: Int)],
        round: RoundKind
    ) -> [TriviaCategory] {
        let grouped = Dictionary(grouping: rows, by: \.cat)
        let values = round.baseValues
        var cats: [TriviaCategory] = []

        for (catTitle, items) in grouped where items.count >= 5 {
            if cats.count >= 6 { break }
            let sorted = Array(items.sorted { $0.value < $1.value }.prefix(5))
            let clues = values.enumerated().map { idx, val in
                Clue(value: val, prompt: sorted[idx].prompt, answer: sorted[idx].answer)
            }
            cats.append(TriviaCategory(title: catTitle.uppercased(), clues: clues))
        }
        if cats.count == 6 {
            placeDailyDoubles(in: &cats, count: round == .single ? 1 : 2)
        }
        return cats
    }

    private static func placeDailyDoubles(in categories: inout [TriviaCategory], count: Int) {
        var usedCats = Set<Int>()
        for _ in 0..<min(count, categories.count) {
            let candidates = categories.indices.filter { !usedCats.contains($0) && categories[$0].clues.count >= 3 }
            guard let catIdx = candidates.randomElement() else { break }
            usedCats.insert(catIdx)
            let row = Array(2..<categories[catIdx].clues.count).randomElement() ?? 3
            categories[catIdx].clues[row].isDailyDouble = true
        }
    }

    private static func bucketizeItems(_ items: [OpenClueItem]) -> [String: [OpenClueItem]] {
        Dictionary(grouping: items, by: \.category)
    }

    /// Converts a standard trivia question ("Which planet is closest to the Sun?")
    /// into an authentic Jeopardy-style declarative clue ("This planet is closest to the Sun.")
    /// while leaving already-declarative Jeopardy clues untouched.
    public static func toJeopardyClue(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        let lower = trimmed.lowercased()
        let startsWithQuestionWord = [
            "who ", "who's ", "what ", "what's ", "which ", "where ", "where's ",
            "when ", "how ", "in what ", "in which ", "for what ", "for which ",
            "on what ", "on which ", "by what ", "from what ", "from which ", "name "
        ].contains(where: { lower.hasPrefix($0) })

        // Already a declarative Jeopardy clue!
        if !trimmed.hasSuffix("?") && !startsWithQuestionWord {
            return trimmed
        }

        // Strip trailing question mark(s)
        var core = trimmed
        while core.hasSuffix("?") { core.removeLast() }
        core = core.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return trimmed }

        func finalize(_ sentence: String) -> String {
            var s = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            if let first = s.first {
                s = first.uppercased() + s.dropFirst()
            }
            if !s.hasSuffix(".") && !s.hasSuffix("!") && !s.hasSuffix("\"") {
                s += "."
            }
            return s
        }

        func capture(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: core, range: NSRange(core.startIndex..., in: core)) else {
                return nil
            }
            return (1..<match.numberOfRanges).map { idx in
                let r = match.range(at: idx)
                guard r.location != NSNotFound, let range = Range(r, in: core) else { return "" }
                return String(core[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Common passive participles for "In what year was X born/signed/built?"
        let participles = #"born|signed|founded|built|created|discovered|invented|released|published|opened|closed|established|formed|adopted|abolished|assassinated|elected|crowned|destroyed|sunk|fought|launched|landed|completed|finished|written|painted|composed|recorded|patented|introduced|declared|passed|ratified|held|played|made|set|named|captured|liberated|united|reunified|divided|partitioned|ended|begun|started|located|found|situated|based|headquartered|spoken|grown|manufactured|produced|filmed|shot|directed|awarded|killed|buried|exiled|imprisoned|invented|developed"#

        // Past-tense verb map for converting "did <subject> <baseVerb> ..." cleanly
        let pastVerbs: [String: String] = [
            "be": "was", "begin": "began", "become": "became", "break": "broke", "bring": "brought",
            "build": "built", "buy": "bought", "catch": "caught", "choose": "chose", "come": "came",
            "cut": "cut", "do": "did", "draw": "drew", "drink": "drank", "drive": "drove",
            "eat": "ate", "fall": "fell", "feel": "felt", "fight": "fought", "find": "found",
            "fly": "flew", "get": "got", "give": "gave", "go": "went", "grow": "grew",
            "have": "had", "hear": "heard", "hit": "hit", "hold": "held", "keep": "kept",
            "know": "knew", "lead": "led", "leave": "left", "lose": "lost", "make": "made",
            "meet": "met", "pay": "paid", "put": "put", "read": "read", "ride": "rode",
            "ring": "rang", "rise": "rose", "run": "ran", "say": "said", "see": "saw",
            "sell": "sold", "send": "sent", "set": "set", "shoot": "shot", "show": "showed",
            "sing": "sang", "sink": "sank", "sit": "sat", "sleep": "slept", "speak": "spoke",
            "spend": "spent", "split": "split", "stand": "stood", "steal": "stole", "strike": "struck",
            "swim": "swam", "take": "took", "teach": "taught", "tell": "told", "think": "thought",
            "throw": "threw", "wear": "wore", "win": "won", "write": "wrote",
            // Frequent regular trivia verbs
            "abolish": "abolished", "adopt": "adopted", "air": "aired", "arrive": "arrived",
            "assassinate": "assassinated", "call": "called", "capture": "captured", "climb": "climbed",
            "close": "closed", "collapse": "collapsed", "compose": "composed", "create": "created",
            "cross": "crossed", "debut": "debuted", "declare": "declared", "defeat": "defeated",
            "design": "designed", "develop": "developed", "die": "died", "direct": "directed",
            "discover": "discovered", "end": "ended", "erupt": "erupted", "establish": "established",
            "film": "filmed", "finish": "finished", "form": "formed", "found": "founded",
            "happen": "happened", "introduce": "introduced", "invade": "invaded", "invent": "invented",
            "join": "joined", "kill": "killed", "land": "landed", "launch": "launched",
            "live": "lived", "marry": "married", "move": "moved", "name": "named",
            "occur": "occurred", "open": "opened", "orbit": "orbited", "paint": "painted",
            "pass": "passed", "play": "played", "premiere": "premiered", "produce": "produced",
            "publish": "published", "reach": "reached", "record": "recorded", "release": "released",
            "resign": "resigned", "retire": "retired", "rule": "ruled", "sail": "sailed",
            "score": "scored", "serve": "served", "sign": "signed", "star": "starred",
            "start": "started", "surrender": "surrendered", "travel": "traveled", "use": "used",
            "visit": "visited", "walk": "walked", "work": "worked"
        ]

        func conjugateClauseToPast(_ clause: String) -> (text: String, conjugated: Bool) {
            var tokens = clause.split(separator: " ").map(String.init)
            guard tokens.count >= 2 else { return (clause, false) }
            // Skip index 0 (start of subject); look for the first lowercase verb in the map
            for idx in 1..<tokens.count {
                let rawTok = tokens[idx]
                // Skip capitalized proper nouns (e.g. "Titanic", "World", "War")
                if let first = rawTok.first, first.isUppercase { continue }
                let clean = rawTok.trimmingCharacters(in: .punctuationCharacters).lowercased()
                if let past = pastVerbs[clean] {
                    tokens[idx] = rawTok.replacingOccurrences(of: clean, with: past)
                    return (tokens.joined(separator: " "), true)
                }
            }
            return (clause, false)
        }

        func conjugateClauseToThirdSingular(_ clause: String) -> String {
            var tokens = clause.split(separator: " ").map(String.init)
            guard tokens.count >= 2 else { return clause }
            for idx in 1..<tokens.count {
                let rawTok = tokens[idx]
                if let first = rawTok.first, first.isUppercase { continue }
                let clean = rawTok.trimmingCharacters(in: .punctuationCharacters).lowercased()
                if clean == "have" {
                    tokens[idx] = "has"
                    return tokens.joined(separator: " ")
                }
                if pastVerbs[clean] != nil {
                    let singular: String
                    if clean.hasSuffix("s") || clean.hasSuffix("sh") || clean.hasSuffix("ch") || clean.hasSuffix("x") || clean.hasSuffix("o") {
                        singular = clean + "es"
                    } else if clean.hasSuffix("y"), let prev = clean.dropLast().last, !"aeiou".contains(prev) {
                        singular = String(clean.dropLast()) + "ies"
                    } else {
                        singular = clean + "s"
                    }
                    tokens[idx] = rawTok.replacingOccurrences(of: clean, with: singular)
                    return tokens.joined(separator: " ")
                }
            }
            return clause
        }

        // 1. "What does/do X stand for [optional tail]" -> "X stands for this [tail]."
        if let m = capture(#"^what\s+(does|do)\s+(.+?)\s+stand\s+for(.*)$"#) {
            let verb = m[0].lowercased() == "do" ? "stand" : "stands"
            let tail = m[2].isEmpty ? "" : " \(m[2])"
            return finalize("\(m[1]) \(verb) for this\(tail)")
        }

        // 2. "What does X mean..." -> "X means this..."
        if let m = capture(#"^what\s+does\s+(.+?)\s+mean(.*)$"#) {
            let tail = m[1].isEmpty ? "" : " \(m[1])"
            return finalize("\(m[0]) means this\(tail)")
        }

        // 3. "In what year / What year / When + was/were/did ..."
        if let m = capture(#"^(?:in\s+)?(?:what|which)\s+year\s+(was|were)\s+(.+?)\s+(\#(participles))(.*)$"#) {
            let tail = m[3].isEmpty ? "" : " \(m[3])"
            return finalize("\(m[1]) \(m[0].lowercased()) \(m[2])\(tail) in this year")
        }
        if let m = capture(#"^(?:in\s+)?(?:what|which)\s+year\s+(was|were)\s+(.+)$"#) {
            return finalize("\(m[1]) took place in this year")
        }
        if let m = capture(#"^(?:in\s+)?(?:what|which)\s+year\s+did\s+(.+)$"#) {
            let conv = conjugateClauseToPast(m[0])
            return conv.conjugated
                ? finalize("This is the year \(conv.text)")
                : finalize("This is the year in which \(m[0]) occurred")
        }
        if let m = capture(#"^when\s+(was|were)\s+(.+?)\s+(\#(participles))(.*)$"#) {
            let tail = m[3].isEmpty ? "" : " \(m[3])"
            return finalize("\(m[1]) \(m[0].lowercased()) \(m[2])\(tail) at this time")
        }
        if let m = capture(#"^when\s+(was|were)\s+(.+)$"#) {
            return finalize("\(m[1]) took place at this time")
        }
        if let m = capture(#"^when\s+did\s+(.+)$"#) {
            let conv = conjugateClauseToPast(m[0])
            return conv.conjugated
                ? finalize("This is when \(conv.text)")
                : finalize("This is the time when \(m[0]) occurred")
        }

        // 4. "In/On/At/From/By/For what/which <noun> was/were/is/are/did ..."
        if let m = capture(#"^(in|on|at|from|by|for|to|into|with|under)\s+(?:what|which)\s+(.+?)\s+(was|were|is|are)\s+(.+?)\s+(\#(participles))(.*)$"#) {
            let tail = m[5].isEmpty ? "" : " \(m[5])"
            return finalize("\(m[3]) \(m[2].lowercased()) \(m[4])\(tail) \(m[0].lowercased()) this \(m[1])")
        }
        if let m = capture(#"^(in|on|at|from|by|for|to|into|with|under)\s+(?:what|which)\s+(.+?)\s+(was|were|is|are)\s+(.+)$"#) {
            return finalize("\(m[3]) \(m[2].lowercased()) \(m[0].lowercased()) this \(m[1])")
        }
        if let m = capture(#"^(in|on|at|from|by|for|to|into|with|under)\s+(?:what|which)\s+(.+?)\s+did\s+(.+)$"#) {
            let conv = conjugateClauseToPast(m[2])
            return conv.conjugated
                ? finalize("\(conv.text) \(m[0].lowercased()) this \(m[1])")
                : finalize("This \(m[1]) is where \(m[2]) occurred")
        }

        // 5. "Where is/was/are/were/did ..."
        if let m = capture(#"^where\s+(is|was|are|were)\s+(.+?)\s+(\#(participles))(.*)$"#) {
            let tail = m[3].isEmpty ? "" : " \(m[3])"
            return finalize("\(m[1]) \(m[0].lowercased()) \(m[2]) here\(tail)")
        }
        if let m = capture(#"^where\s+(is|was|are|were)\s+(.+)$"#) {
            return finalize("\(m[1]) \(m[0].lowercased()) located here")
        }
        if let m = capture(#"^where\s+did\s+(.+)$"#) {
            let conv = conjugateClauseToPast(m[0])
            return conv.conjugated
                ? finalize("\(conv.text) here")
                : finalize("This is the place where \(m[0]) occurred")
        }
        if let m = capture(#"^where\s+does\s+(.+)$"#) {
            return finalize("\(conjugateClauseToThirdSingular(m[0])) here")
        }
        if let m = capture(#"^where\s+do\s+(.+)$"#) {
            return finalize("\(m[0]) here")
        }

        // 6. "Who is/was/are/were/did/verb ..."
        if let m = capture(#"^who(?:'s|\s+(is|was))\s+(?:the\s+)?(.+)$"#) {
            let verb = m[0].isEmpty ? "is" : m[0].lowercased()
            return finalize("This person \(verb) the \(m[1])")
        }
        if let m = capture(#"^who\s+(are|were)\s+(.+)$"#) {
            return finalize("These figures \(m[0].lowercased()) \(m[1])")
        }
        if let m = capture(#"^who\s+did\s+(.+)$"#) {
            let conv = conjugateClauseToPast(m[0])
            return conv.conjugated
                ? finalize("\(conv.text) this person")
                : finalize("This is the person involved when \(m[0])")
        }
        if let m = capture(#"^who\s+does\s+(.+)$"#) {
            return finalize("\(conjugateClauseToThirdSingular(m[0])) this person")
        }
        if let m = capture(#"^who\s+(.+)$"#) {
            return finalize("This person \(m[0])")
        }

        // 7. "What/Which <noun> did/do/does <subject> <verb> [trailing prep]?"
        if let m = capture(#"^(?:what|which)\s+(.+?)\s+did\s+(.+)$"#) {
            let conv = conjugateClauseToPast(m[1])
            if conv.conjugated {
                return finalize("\(conv.text) this \(m[0])")
            }
            return finalize("This \(m[0]) is tied to the phrase: \(m[1])")
        }
        if let m = capture(#"^(?:what|which)\s+(.+?)\s+does\s+(.+)$"#) {
            return finalize("\(conjugateClauseToThirdSingular(m[1])) this \(m[0])")
        }
        if let m = capture(#"^(?:what|which)\s+(.+?)\s+do\s+(.+)$"#) {
            return finalize("\(m[1]) this \(m[0])")
        }

        // 8. "Which <noun> <verb> ..." -> "This <noun> <verb> ..."
        if let m = capture(#"^which\s+(.+)$"#) {
            return finalize("This \(m[0])")
        }

        // 9. "What is/was/are/were/did ..."
        if let m = capture(#"^what(?:'s|\s+(is|was))\s+the\s+capital(?:\s+city)?\s+of\s+(.+)$"#) {
            let verb = m[0].isEmpty ? "is" : m[0].lowercased()
            return finalize("This city \(verb) the capital of \(m[1])")
        }
        if let m = capture(#"^what(?:'s|\s+(is|was))\s+(.+)$"#) {
            let verb = m[0].isEmpty ? "is" : m[0].lowercased()
            return finalize("This \(verb) \(m[1])")
        }
        if let m = capture(#"^what\s+(are|were)\s+(.+)$"#) {
            return finalize("These \(m[0].lowercased()) \(m[1])")
        }
        if let m = capture(#"^what\s+did\s+(.+)$"#) {
            let conv = conjugateClauseToPast(m[0])
            return conv.conjugated
                ? finalize("\(conv.text) this")
                : finalize("This is what \(m[0])")
        }
        if let m = capture(#"^what\s+does\s+(.+)$"#) {
            return finalize("\(conjugateClauseToThirdSingular(m[0])) this")
        }
        if let m = capture(#"^what\s+do\s+(.+)$"#) {
            return finalize("\(m[0]) this")
        }
        // "What <noun phrase> <verb> <rest>" (e.g. "What element has the symbol Au")
        if let m = capture(#"^what\s+(.+)$"#) {
            return finalize("This \(m[0])")
        }

        // 10. "How many / How much / How old / How tall / How long..."
        if let m = capture(#"^how\s+many\s+(.+?)\s+does\s+(.+?)\s+have(.*)$"#) {
            let tail = m[2].isEmpty ? "" : " \(m[2])"
            return finalize("\(m[1]) has this many \(m[0])\(tail)")
        }
        if let m = capture(#"^how\s+many\s+(.+?)\s+do\s+(.+?)\s+have(.*)$"#) {
            let tail = m[2].isEmpty ? "" : " \(m[2])"
            return finalize("\(m[1]) have this many \(m[0])\(tail)")
        }
        if let m = capture(#"^how\s+many\s+(.+?)\s+(are|were)\s+(.+)$"#) {
            return finalize("There \(m[1].lowercased()) this many \(m[0]) \(m[2])")
        }
        if let m = capture(#"^how\s+many\s+(.+)$"#) {
            return finalize("This is the number of \(m[0])")
        }
        if let m = capture(#"^how\s+(tall|long|high|deep|far|old|much|fast)\s+(is|was|are|were)\s+(.+)$"#) {
            return finalize("\(m[2]) \(m[1].lowercased()) this \(m[0].lowercased())")
        }

        // 11. "Name the ..." -> "This is the ..."
        if let m = capture(#"^name\s+(.+)$"#) {
            return finalize("This is \(m[0])")
        }

        return finalize(core)
    }

    /// Returns `true` if `text` (a clue prompt or category title) gives away `answer`.
    /// Checks whole-word matches of the canonical answer (and singular/plural stems) plus distinctive
    /// proper-name surnames on 2-word answers, while permitting intentional quoted letter-play substrings
    /// in category titles (like `"PER"-FECT WORDS` for `"Percussion"`).
    public static func containsAnswerLeak(answer: String, in text: String, isCategoryTitle: Bool = false) -> Bool {
        let foldedText = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        var foldedAnswer = answer
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        for prefix in ["the ", "a ", "an "] {
            if foldedAnswer.hasPrefix(prefix) {
                foldedAnswer = String(foldedAnswer.dropFirst(prefix.count))
                break
            }
        }
        let cleanedAnswer = foldedAnswer
            .replacingOccurrences(of: #"[^a-z0-9\s']"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanedAnswer.count >= 3 else { return false }

        // For category titles with intentional quoted letter-play substrings (e.g. "\"PER\"-FECT WORDS"),
        // strip ONLY short quoted fragments (< cleanedAnswer.count) before checking so wordplay isn't flagged.
        var searchableText = foldedText
        if isCategoryTitle,
           let quoteRegex = try? NSRegularExpression(pattern: #"["“”']([a-z0-9]{1,5})["“”']"#) {
            let matches = quoteRegex.matches(in: searchableText, range: NSRange(searchableText.startIndex..., in: searchableText))
            for m in matches.reversed() {
                if let innerRange = Range(m.range(at: 1), in: searchableText),
                   let fullRange = Range(m.range, in: searchableText) {
                    let quoted = String(searchableText[innerRange])
                    if quoted.count < cleanedAnswer.count && quoted != cleanedAnswer {
                        searchableText.replaceSubrange(fullRange, with: " ")
                    }
                }
            }
        }

        let normalizedText = searchableText
            .replacingOccurrences(of: #"[^a-z0-9\s']"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedText.isEmpty else { return false }

        func matchesWholePhrase(_ phrase: String) -> Bool {
            guard phrase.count >= 3 else { return false }
            let escaped = NSRegularExpression.escapedPattern(for: phrase)
            let pattern = #"(?:^|\s)"# + escaped + #"(?:['’]s|s|es)?(?:\s|$)"#
            return normalizedText.range(of: pattern, options: .regularExpression) != nil
        }

        // 1. Whole canonical answer phrase (plus light singular stem for plural answers like "Holidays" -> "Holiday")
        if matchesWholePhrase(cleanedAnswer) {
            return true
        }
        if cleanedAnswer.hasSuffix("ies"), cleanedAnswer.count >= 5 {
            if matchesWholePhrase(String(cleanedAnswer.dropLast(3)) + "y") { return true }
        } else if cleanedAnswer.hasSuffix("s"), !cleanedAnswer.hasSuffix("ss"), cleanedAnswer.count >= 5 {
            if matchesWholePhrase(String(cleanedAnswer.dropLast())) { return true }
        }

        // 2. For 2-word answers (especially names like "Charles Dickens" or "Ebenezer Scrooge"),
        // flag if the distinctive tail/surname word (>= 5 letters, non-generic) appears in the prompt or category.
        let answerWords = cleanedAnswer.split(separator: " ").map(String.init)
        if answerWords.count == 2, let tail = answerWords.last, tail.count >= 5 {
            let genericWords: Set<String> = [
                "world", "state", "states", "island", "islands", "river", "house", "night",
                "music", "movie", "movies", "white", "black", "green", "north", "south",
                "great", "first", "second", "third", "united", "street", "party", "story",
                "family", "magic", "ocean", "mountain", "valley", "palace", "bridge", "tower",
                "square", "garden", "forest", "desert", "winter", "summer", "spring", "autumn",
                "holiday", "holidays", "christmas", "years", "water", "earth", "light", "heart",
                "dream", "crown", "stone", "angel", "child", "queen", "prince", "saint",
                "bells", "songs", "carol", "feast", "bread", "cake", "sauce", "cream",
                "award", "prize", "games", "sport", "teams", "league", "world", "empire",
                "war", "peace", "treaty", "court", "church", "school", "college", "center",
                "planet", "system", "theory", "effect", "power", "force", "energy", "matter",
                "dance", "ballet", "opera", "novel", "series", "show", "films", "place"
            ]
            if !genericWords.contains(tail) && matchesWholePhrase(tail) {
                return true
            }
        }

        return false
    }

    /// Filters out multiple-choice-dependent, true/false, or answer-leaking questions that don't make sense in voice buzz-in play.
    public static func isPlayableOpenResponse(prompt: String, answer: String, category: String? = nil) -> Bool {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.count >= 12, p.count <= 260, !a.isEmpty, a.count <= 80 else { return false }

        let lowerP = p.lowercased()
        let lowerA = a.lowercased()

        // Skip True/False questions
        if lowerA == "true" || lowerA == "false" || lowerA == "yes" || lowerA == "no" { return false }
        // Skip clues that give away their own answer in the clue text or category title!
        if containsAnswerLeak(answer: a, in: p) { return false }
        if let cat = category, !cat.isEmpty, containsAnswerLeak(answer: a, in: cat, isCategoryTitle: true) { return false }
        // Skip multiple-choice-only wording ("which of the following", "which of these", "all of the following")
        let mcPhrases = [
            "which of the following",
            "which of these",
            "which one of these",
            "which one of the following",
            "all of the following",
            "none of the above",
            "all of the above",
            "not one of the following",
            "is not a ",
            "was not a ",
            "are not "
        ]
        if mcPhrases.contains(where: { lowerP.contains($0) }) { return false }
        // Skip image/audio references from archive exports
        if lowerP.contains("seen here") || lowerP.contains("heard here") || lowerP.contains("pictured here") { return false }
        return true
    }

    private static func decodeOpenTDBField(_ value: String) -> String {
        if let data = Data(base64Encoded: value), let decoded = String(data: data, encoding: .utf8) {
            return decoded
        }
        return decodeHTMLEntities(value)
    }

    public static func cleanClueText(_ raw: String) -> String {
        var s = decodeHTMLEntities(raw)
        // Strip basic HTML tags (e.g., <i>, </i>, <a href=...>)
        if let regex = try? NSRegularExpression(pattern: #"<[^>]+>"#) {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        // Strip outer single quotes used in JEOPARDY_QUESTIONS1.json
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("'") && s.hasSuffix("'") && s.count > 2 {
            s = String(s.dropFirst().dropLast())
        }
        return s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&rsquo;", with: "'")
            .replacingOccurrences(of: "&lsquo;", with: "'")
            .replacingOccurrences(of: "&ldquo;", with: "\"")
            .replacingOccurrences(of: "&rdquo;", with: "\"")
            .replacingOccurrences(of: "&ndash;", with: "–")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "\\'", with: "'")
            .replacingOccurrences(of: "\\\"", with: "\"")
    }

    private static func difficultyRank(_ diff: String?) -> Int {
        switch (diff ?? "").lowercased() {
        case "easy": return 1
        case "hard": return 3
        default: return 2
        }
    }

    private static func formatCategoryTitle(_ slug: String) -> String {
        slug.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .uppercased()
    }

    private static func parseMoneyValue(_ str: String?) -> Int {
        guard let str else { return 400 }
        let digits = str.filter(\.isNumber)
        return Int(digits) ?? 400
    }

    private static func cleanFilenameTitle(_ filename: String, fallback: String) -> String {
        let base = (filename as NSString).deletingPathExtension
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? fallback : base
    }
}
