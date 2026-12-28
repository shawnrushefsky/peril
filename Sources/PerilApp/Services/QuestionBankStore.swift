import Foundation

public struct BankClue: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let source: String
    public let category: String
    public let prompt: String
    public let answer: String
    public let difficultyRank: Int // 1 = easy, 2 = medium, 3 = hard

    public init(
        id: String = UUID().uuidString,
        source: String,
        category: String,
        prompt: String,
        answer: String,
        difficultyRank: Int = 2
    ) {
        self.id = id
        self.source = source
        self.category = category
        self.prompt = prompt
        self.answer = answer
        self.difficultyRank = difficultyRank
    }
}

/// Persistent offline bank of pre-translated, Jeopardy-style trivia clues combining:
/// 1. The bundled 6,100+ pre-translated offline archive (`bundled_trivia_bank.json`, zero network required!)
/// 2. Bundled classic show clues
/// 3. Any user-imported or online-fetched clues persisted locally in `question_bank.json`
/// Also tracks played clue IDs persistently so offline board deals avoid repeats.
@MainActor
public final class QuestionBankStore: ObservableObject {
    @Published public private(set) var clues: [BankClue] = []
    @Published public private(set) var playedClueIds: Set<String> = []
    public private(set) var recentlyPlayedClues: [ClueFact] = []
    @Published public private(set) var isGrowingBank: Bool = false
    @Published public private(set) var bankStatus: String?

    private let settings: SettingsStore
    private let storageDirectory: URL
    private let openTriviaService = OpenTriviaService()
    private var promptIndex = Set<String>()
    private var userAddedClues: [BankClue] = []
    private static let recentPlayLimit = 183

    private var userBankFileURL: URL {
        storageDirectory.appendingPathComponent("question_bank.json")
    }

    private var playedIdsFileURL: URL {
        storageDirectory.appendingPathComponent("played_clue_ids.json")
    }

    private var recentPlayFileURL: URL {
        storageDirectory.appendingPathComponent("recently_played_clues.json")
    }

    public init(settings: SettingsStore, storageDirectory: URL? = nil) {
        self.settings = settings
        self.storageDirectory = storageDirectory ?? settings.appSupportDirectory
        loadPlayedIds()
        if let data = try? Data(contentsOf: recentPlayFileURL),
           let history = try? JSONDecoder().decode([ClueFact].self, from: data) {
            recentlyPlayedClues = Array(history.suffix(Self.recentPlayLimit))
        }
        loadBundledOfflineBank()
        loadUserBankFromDisk()
        seedBundledClassicCluesIfNeeded()
    }

    public var totalCount: Int { clues.count }

    public var unplayedCount: Int {
        clues.reduce(0) { $0 + (playedClueIds.contains($1.id) ? 0 : 1) }
    }

    public var categoryCount: Int {
        Set(clues.map(\.category)).count
    }

    // MARK: - Bundled Pre-Translated Offline Bank

    public nonisolated static func bundledBankURL() -> URL? {
        if let mainURL = Bundle.main.url(forResource: "bundled_trivia_bank", withExtension: "json") {
            return mainURL
        }
        #if SWIFT_PACKAGE
        if let modURL = Bundle.module.url(forResource: "bundled_trivia_bank", withExtension: "json") {
            return modURL
        }
        #endif
        return nil
    }

    private func loadBundledOfflineBank() {
        guard let url = Self.bundledBankURL(),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([BankClue].self, from: data) else {
            return
        }
        for c in decoded {
            let prompt = GenerativeCache.shared.lookupPolishedClue(rawKey: c.prompt) ?? c.prompt
            guard !OpenTriviaService.containsAnswerLeak(answer: c.answer, in: prompt),
                  !OpenTriviaService.containsAnswerLeak(answer: c.answer, in: c.category, isCategoryTitle: true) else {
                continue
            }
            let key = Self.dedupeKey(prompt)
            if promptIndex.insert(key).inserted {
                if prompt == c.prompt {
                    clues.append(c)
                } else {
                    clues.append(BankClue(
                        id: c.id,
                        source: c.source,
                        category: c.category,
                        prompt: prompt,
                        answer: c.answer,
                        difficultyRank: c.difficultyRank
                    ))
                }
            }
        }
    }

    // MARK: - Persistent User-Ingested Bank (Cached Post-Translation)

    public func loadUserBankFromDisk() {
        guard let data = try? Data(contentsOf: userBankFileURL),
              let decoded = try? JSONDecoder().decode([BankClue].self, from: data) else {
            return
        }
        var migrated = false
        var keptUserClues: [BankClue] = []
        for c in decoded {
            let cachedPolish = GenerativeCache.shared.lookupPolishedClue(rawKey: c.prompt)
            let formatted = cachedPolish ?? OpenTriviaService.toJeopardyClue(c.prompt)
            if OpenTriviaService.containsAnswerLeak(answer: c.answer, in: formatted)
                || OpenTriviaService.containsAnswerLeak(answer: c.answer, in: c.category, isCategoryTitle: true) {
                migrated = true
                continue
            }
            if formatted != c.prompt { migrated = true }
            let key = Self.dedupeKey(formatted)
            if promptIndex.insert(key).inserted {
                let normalized = BankClue(
                    id: c.id,
                    source: c.source,
                    category: c.category,
                    prompt: formatted,
                    answer: c.answer,
                    difficultyRank: c.difficultyRank
                )
                clues.append(normalized)
                keptUserClues.append(normalized)
            } else {
                // Already covered by the pre-translated bundled offline bank!
                migrated = true
            }
        }
        userAddedClues = keptUserClues
        if migrated { saveUserBankToDisk() }
    }

    private func saveUserBankToDisk() {
        if let data = try? JSONEncoder().encode(userAddedClues) {
            try? data.write(to: userBankFileURL, options: .atomic)
        }
    }

    private func loadPlayedIds() {
        guard let data = try? Data(contentsOf: playedIdsFileURL),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return
        }
        playedClueIds = Set(decoded)
    }

    private func savePlayedIds() {
        if let data = try? JSONEncoder().encode(Array(playedClueIds)) {
            try? data.write(to: playedIdsFileURL, options: .atomic)
        }
    }

    public func markPlayed(ids: [String]) {
        guard !ids.isEmpty else { return }
        playedClueIds.formUnion(ids)
        savePlayedIds()
    }

    public func resetPlayedHistory() {
        playedClueIds.removeAll()
        recentlyPlayedClues.removeAll()
        savePlayedIds()
        saveRecentPlay()
    }

    func recordPlayed(_ fact: ClueFact) {
        guard !fact.promptKey.isEmpty else { return }
        recentlyPlayedClues.removeAll { $0.promptKey == fact.promptKey }
        recentlyPlayedClues.append(fact)
        if recentlyPlayedClues.count > Self.recentPlayLimit { recentlyPlayedClues.removeFirst() }
        saveRecentPlay()
    }

    func recoverRecentPlay(from saved: SavedGameSession) {
        guard !FileManager.default.fileExists(atPath: recentPlayFileURL.path) else { return }
        let used = (saved.activeSingleCategories + saved.activeDoubleCategories).flatMap(\.clues).filter(\.isUsed)
        recentlyPlayedClues = used.map(ClueFact.init)
        if saved.round == .final && saved.phase != .finalCategoryWager {
            recentlyPlayedClues.append(ClueFact(saved.board.finalClue))
        }
        saveRecentPlay()
    }

    private func saveRecentPlay() {
        guard let data = try? JSONEncoder().encode(recentlyPlayedClues) else { return }
        try? data.write(to: recentPlayFileURL, options: .atomic)
    }

    private func freshClues() -> [BankClue] {
        let recent = ClueQualityIndex(recentlyPlayedClues)
        return clues.filter { !recent.repeats(ClueFact(prompt: $0.prompt, answer: $0.answer)) }
    }

    private func seedBundledClassicCluesIfNeeded() {
        for board in BundledBoards.all() {
            for cat in board.singleRound + board.doubleRound {
                for (i, q) in cat.clues.enumerated() {
                    let key = Self.dedupeKey(q.prompt)
                    if promptIndex.insert(key).inserted {
                        clues.append(BankClue(
                            id: "classic-\(q.id)",
                            source: "Bundled Classic",
                            category: cat.title.uppercased(),
                            prompt: q.prompt,
                            answer: q.answer,
                            difficultyRank: i <= 1 ? 1 : (i <= 3 ? 2 : 3)
                        ))
                    }
                }
            }
            let fc = board.finalClue
            let fKey = Self.dedupeKey(fc.prompt)
            if promptIndex.insert(fKey).inserted {
                clues.append(BankClue(
                    id: "classic-final-\(board.id)",
                    source: "Bundled Classic",
                    category: fc.category.uppercased(),
                    prompt: fc.prompt,
                    answer: fc.answer,
                    difficultyRank: 3
                ))
            }
        }
    }

    @discardableResult
    public func ingest(items: [OpenClueItem], source: String) -> Int {
        var added = 0
        for item in items {
            guard OpenTriviaService.isPlayableOpenResponse(prompt: item.prompt, answer: item.answer, category: item.category) else { continue }
            let jeopardyPrompt = OpenTriviaService.toJeopardyClue(item.prompt)
            let key = Self.dedupeKey(jeopardyPrompt)
            if promptIndex.insert(key).inserted {
                let bankClue = BankClue(
                    id: "u\(userAddedClues.count + 1)-\(UUID().uuidString.prefix(5).lowercased())",
                    source: source,
                    category: item.category.uppercased(),
                    prompt: jeopardyPrompt,
                    answer: item.answer,
                    difficultyRank: item.difficultyRank
                )
                clues.append(bankClue)
                userAddedClues.append(bankClue)
                added += 1
            }
        }
        if added > 0 {
            saveUserBankToDisk()
        }
        return added
    }

    /// Deals a brand-new, non-repeating 61-clue Jeopardy-style board directly from the offline bank
    /// with ZERO network requests and ZERO API keys!
    public func dealFreshOfflineBoard(theme: String? = nil) throws -> (board: GameBoard, dealtIds: [String]) {
        let fresh = freshClues()
        let unplayed = fresh.filter { !playedClueIds.contains($0.id) }
        let available = unplayed.count >= 120 ? unplayed : fresh

        let pool: [BankClue]
        if let t = theme?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            pool = Self.selectCandidates(from: available, theme: t, difficulty: "Classic", limit: 240)
        } else {
            pool = available.shuffled()
        }

        // Map prompt -> id so we can mark exactly the 61 chosen clues as played
        var idByPrompt: [String: String] = [:]
        var buckets: [String: [OpenClueItem]] = [:]
        for c in pool {
            idByPrompt[c.prompt.lowercased()] = c.id
            buckets[c.category, default: []].append(
                OpenClueItem(category: c.category, prompt: c.prompt, answer: c.answer, difficultyRank: c.difficultyRank)
            )
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, h:mm a"
        let stamp = formatter.string(from: Date())
        let title = (theme?.isEmpty == false)
            ? "\(theme!) Offline Deal"
            : "Offline Show • \(stamp)"

        let board = try OpenTriviaService.assembleBoard(
            from: buckets,
            title: title,
            description: "Dealt 100% offline from your pre-translated \(clues.count)-clue Jeopardy bank (zero API calls).",
            difficulty: "Classic",
            idPrefix: "offline",
            theme: theme,
            recentClues: recentlyPlayedClues
        )

        let usedPrompts = (board.singleRound + board.doubleRound).flatMap(\.clues).map { $0.prompt.lowercased() } + [board.finalClue.prompt.lowercased()]
        let dealtIds = usedPrompts.compactMap { idByPrompt[$0] }
        markPlayed(ids: dealtIds)
        return (board, dealtIds)
    }

    /// Optional: fetches additional fresh clues from live open trivia APIs and caches them translated locally.
    @discardableResult
    public func growBankFromOpenSources() async -> Int {
        guard !isGrowingBank else { return 0 }
        isGrowingBank = true
        defer { isGrowingBank = false }

        var totalAdded = 0
        bankStatus = "Indexing The Trivia API categories..."
        let tItems = await openTriviaService.fetchRawTheTriviaAPIBatch()
        totalAdded += ingest(items: tItems, source: "The Trivia API")

        bankStatus = "Indexing OpenTriviaQA archive (GitHub CC BY-SA 4.0)..."
        let qaItems = await openTriviaService.fetchRawOpenTriviaQABatch(categoryCount: 16, maxPerCategory: 45)
        totalAdded += ingest(items: qaItems, source: "OpenTriviaQA")

        bankStatus = "Indexing Open Trivia DB (CC BY-SA 4.0)..."
        let tdbItems = await openTriviaService.fetchRawOpenTDBBatch()
        totalAdded += ingest(items: tdbItems, source: "OpenTDB")

        bankStatus = totalAdded > 0
            ? "Added \(totalAdded) new translated clues (Offline Bank total: \(clues.count))!"
            : "Offline Bank up to date (\(clues.count) pre-translated clues)."
        return totalAdded
    }

    /// Extracts normalized + lightly stemmed keywords from a user theme (e.g. "Winter Holidays" -> ["winter", "holidays", "holiday"]).
    public nonisolated static func themeTokens(from theme: String) -> [String] {
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "mix", "trivia", "board", "general",
            "knowledge", "classic", "random", "truly", "about", "theme", "night", "edition"
        ]
        let raw = theme
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }

        var expanded: [String] = []
        var seen = Set<String>()
        for tok in raw {
            if seen.insert(tok).inserted { expanded.append(tok) }
            // Light plural stemming so "holidays" matches "holiday", "movies" matches "movie", "stories" matches "story"
            if tok.hasSuffix("ies"), tok.count >= 5 {
                let stem = String(tok.dropLast(3)) + "y"
                if seen.insert(stem).inserted { expanded.append(stem) }
            } else if tok.hasSuffix("es"), tok.count >= 5 {
                let stem = String(tok.dropLast(2))
                if seen.insert(stem).inserted { expanded.append(stem) }
            } else if tok.hasSuffix("s"), !tok.hasSuffix("ss"), tok.count >= 4 {
                let stem = String(tok.dropLast())
                if seen.insert(stem).inserted { expanded.append(stem) }
            }
        }
        return expanded
    }

    /// Computes how directly a bank clue matches a user's theme tokens (0.0 means no theme match).
    public nonisolated static func themeRelevanceScore(clue: BankClue, tokens: [String]) -> Double {
        guard !tokens.isEmpty else { return 0 }
        let catLower = clue.category.lowercased()
        let promptLower = clue.prompt.lowercased()
        let ansLower = clue.answer.lowercased()
        var score = 0.0
        for tok in tokens {
            if catLower.contains(tok) { score += 5.0 }
            if promptLower.contains(tok) { score += 2.6 }
            if ansLower.contains(tok) { score += 2.2 }
        }
        return score
    }

    /// Retrieves pre-validated clues for a theme/difficulty — or a pure random spread across all categories when `trulyRandom` is true!
    public nonisolated static func selectCandidates(
        from allClues: [BankClue],
        theme: String,
        difficulty: String,
        limit: Int = 180,
        trulyRandom: Bool = false
    ) -> [BankClue] {
        guard !allClues.isEmpty else { return [] }

        let targetRank: Int
        switch difficulty.lowercased() {
        case "casual": targetRank = 1
        case "tournament": targetRank = 3
        default: targetRank = 2
        }

        // Pure random mode: shuffle ALL bank categories uniformly and pull balanced slices from 16+ random categories!
        if trulyRandom {
            let grouped = Dictionary(grouping: allClues, by: \.category)
            let shuffledCats = grouped.keys.shuffled()
            var picked: [BankClue] = []
            var seenAnswers = Set<String>()
            let maxPerCat = 12
            for cat in shuffledCats {
                if picked.count >= limit { break }
                guard let bucket = grouped[cat] else { continue }
                var added = 0
                for clue in bucket.shuffled() {
                    if added >= maxPerCat || picked.count >= limit { break }
                    let aKey = OpenTriviaService.normalizedAnswerKey(clue.answer)
                    if !aKey.isEmpty && seenAnswers.insert(aKey).inserted {
                        picked.append(clue)
                        added += 1
                    }
                }
            }
            return picked.shuffled()
        }

        let tokens = themeTokens(from: theme)

        let scored: [(clue: BankClue, themeScore: Double, totalScore: Double)] = allClues.map { clue in
            let tScore = tokens.isEmpty ? 1.0 : themeRelevanceScore(clue: clue, tokens: tokens)
            let diffDist = abs(clue.difficultyRank - targetRank)
            let diffBonus = (diffDist == 0 ? 0.6 : (diffDist == 1 ? 0.3 : 0.0))
            let total = tScore + diffBonus + Double.random(in: 0.0...0.35)
            return (clue, tScore, total)
        }

        let sorted = scored.sorted { $0.totalScore > $1.totalScore }
        var picked: [BankClue] = []
        var pickedIds = Set<String>()
        var perCatCount: [String: Int] = [:]
        // Favor strongly theme-matched clues first (~85% theme-matched when available) so themed boards stay on-theme!
        let maxPerCat = tokens.isEmpty ? 14 : 24
        let themeQuota = tokens.isEmpty ? limit : Int(Double(limit) * 0.85)

        for entry in sorted {
            if picked.count >= themeQuota { break }
            if !tokens.isEmpty && entry.themeScore <= 0 { break }
            let count = perCatCount[entry.clue.category, default: 0]
            if count < maxPerCat, pickedIds.insert(entry.clue.id).inserted {
                picked.append(entry.clue)
                perCatCount[entry.clue.category] = count + 1
            }
        }

        if picked.count < limit {
            let preferredCats = Set(picked.map(\.category))
            let wildcardPool = allClues
                .filter { !pickedIds.contains($0.id) }
                .shuffled()
                .sorted { a, b in
                    let aNew = !preferredCats.contains(a.category)
                    let bNew = !preferredCats.contains(b.category)
                    if aNew != bNew { return aNew }
                    return abs(a.difficultyRank - targetRank) < abs(b.difficultyRank - targetRank)
                }
            for clue in wildcardPool {
                if picked.count >= limit { break }
                let count = perCatCount[clue.category, default: 0]
                if count < 14, pickedIds.insert(clue.id).inserted {
                    picked.append(clue)
                    perCatCount[clue.category] = count + 1
                }
            }
        }
        return picked
    }

    public func candidateSnapshot(forTheme theme: String, difficulty: String, limit: Int = 180, trulyRandom: Bool = false) -> [BankClue] {
        let fresh = freshClues()
        let unplayed = fresh.filter { !playedClueIds.contains($0.id) }
        let source = unplayed.count >= limit ? unplayed : fresh
        return Self.selectCandidates(from: source, theme: theme, difficulty: difficulty, limit: limit, trulyRandom: trulyRandom)
    }

    private static func dedupeKey(_ prompt: String) -> String {
        prompt.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
