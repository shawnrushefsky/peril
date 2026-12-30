import Foundation

public enum BoardGenerationMode: String, CaseIterable, Identifiable, Sendable {
    case hybridCurated = "hybrid"
    case bankOnly = "bank_only"
    case fullAI = "full_ai"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hybridCurated: return "Hybrid (Verified Bank + AI)"
        case .bankOnly: return "Verified Bank Only"
        case .fullAI: return "Full AI Original"
        }
    }

    public var subtitle: String {
        switch self {
        case .hybridCurated: return "AI curates pre-validated clues from your local bank first, writing original clues only to fill niche gaps."
        case .bankOnly: return "100% pre-validated clues from your local bank (zero invented facts; works with or without an LLM key)."
        case .fullAI: return "AI authors all 61 clues fresh from scratch (best for hyper-niche or personal themes)."
        }
    }
}

public struct SeriesEpisodePlan: Codable, Sendable, Equatable {
    public let episodeNumber: Int
    public let chapterTitle: String
    public let arcFocus: String
    public let suggestedAngles: [String]

    public init(episodeNumber: Int, chapterTitle: String, arcFocus: String, suggestedAngles: [String]) {
        self.episodeNumber = episodeNumber
        self.chapterTitle = chapterTitle
        self.arcFocus = arcFocus
        self.suggestedAngles = suggestedAngles
    }
}

public struct TournamentSeriesPlan: Codable, Sendable, Equatable {
    public let seriesTitle: String
    public let seriesTagline: String
    public let episodes: [SeriesEpisodePlan]

    public init(seriesTitle: String, seriesTagline: String, episodes: [SeriesEpisodePlan]) {
        self.seriesTitle = seriesTitle
        self.seriesTagline = seriesTagline
        self.episodes = episodes
    }
}

public final class BoardGeneratorService: Sendable {
    private let llmClient: LLMClient

    public init(llmClient: LLMClient = LLMClient()) {
        self.llmClient = llmClient
    }

    private struct GeneratedDialogueScriptPayload: Codable {
        let correctPool: [String]?
        let incorrectReboundPool: [String]?
        let incorrectFinalPool: [String]?
        let noWinnerPool: [String]?
        let phrasingWarningPool: [String]?
        let beMoreSpecificPool: [String]?
        let cutoffRescuePool: [String]?
        let outOfNegativesPool: [String]?
        let narrativeTemplates: [String: String]?
    }

    private struct GeneratedRoundPayload: Codable {
        struct GenCategory: Codable {
            let title: String
            let subtitle: String?
            let hostQuip: String?
            let clues: [GenClue]
        }
        struct GenClue: Codable {
            let bankId: String?
            let value: Int?
            let prompt: String?
            let answer: String?
            let acceptableAnswers: [String]?
            let media: ClueMedia?
            let hostTidbit: String?
            let hostCorrectLine: String?
            let hostNoWinnerLine: String?
        }
        let boardTitle: String?
        let boardDescription: String?
        let openingIntro: String?
        let doubleRoundIntro: String?
        let finalPerilTeaser: String?
        let dialogueScript: GeneratedDialogueScriptPayload?
        let categories: [GenCategory]
    }

    private static func sanitizeHostSnippet(_ raw: String?, maxLength: Int = 140) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return String(trimmed.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeGeneratedMedia(_ media: ClueMedia?) -> ClueMedia? {
        guard var m = media else { return nil }
        switch m.kind {
        case .photo:
            let wiki = m.wikipediaTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let url = m.imageURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !wiki.isEmpty || url.hasPrefix("https://") else { return nil }
            if m.caption?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                m.caption = "LOOK AT THE MONITOR"
            }
            return m
        case .audio:
            let prompt = m.audioPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let notes = m.melodyNotes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !prompt.isEmpty || !notes.isEmpty else { return nil }
            if m.caption?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                m.caption = "LISTEN TO THIS"
            }
            return m
        }
    }

    private struct GeneratedFinalPayload: Codable {
        let title: String?
        let description: String?
        let openingIntro: String?
        let doubleRoundIntro: String?
        let finalPerilTeaser: String?
        let dialogueScript: GeneratedDialogueScriptPayload?
        let finalBankId: String?
        let finalClue: FinalClue?
    }

    private static func buildBundledDialogueHelpers(
        openingIntro: String?,
        doubleRoundIntro: String?,
        finalPerilTeaser: String?,
        script: GeneratedDialogueScriptPayload?,
        categories: [TriviaCategory],
        hostProfile: HostProfile
    ) -> BoardDialogueHelpers {
        let defaults = BoardDialogueHelpers.defaultScript(for: hostProfile)
        func cleanArray(_ raw: [String]?, maxLen: Int = 160, fallback: [String]) -> [String] {
            let sanitized = (raw ?? []).compactMap { Self.sanitizeHostSnippet($0, maxLength: maxLen) }
            return sanitized.isEmpty ? fallback : sanitized
        }
        var narratives = defaults.narrativeTemplates
        if let rawNarr = script?.narrativeTemplates {
            for (k, v) in rawNarr {
                let key = k.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if key != NarrativeMotifKind.takesLead.rawValue,
                   let cleanV = Self.sanitizeHostSnippet(v, maxLength: 140) {
                    narratives[key] = cleanV
                }
            }
        }
        let categoryQuips = Dictionary(
            categories.compactMap { cat -> (String, String)? in
                guard let q = cat.hostQuip, !q.isEmpty else { return nil }
                return (cat.title, q)
            },
            uniquingKeysWith: { first, _ in first }
        )
        return BoardDialogueHelpers(
            openingIntro: Self.sanitizeHostSnippet(openingIntro, maxLength: 180),
            doubleRoundIntro: Self.sanitizeHostSnippet(doubleRoundIntro, maxLength: 160),
            finalPerilTeaser: Self.sanitizeHostSnippet(finalPerilTeaser, maxLength: 160),
            categoryQuips: categoryQuips,
            correctPool: cleanArray(script?.correctPool, fallback: defaults.correctPool),
            incorrectReboundPool: cleanArray(script?.incorrectReboundPool, fallback: defaults.incorrectReboundPool),
            incorrectFinalPool: cleanArray(script?.incorrectFinalPool, fallback: defaults.incorrectFinalPool),
            noWinnerPool: cleanArray(script?.noWinnerPool, fallback: defaults.noWinnerPool),
            phrasingWarningPool: cleanArray(script?.phrasingWarningPool, fallback: defaults.phrasingWarningPool),
            beMoreSpecificPool: cleanArray(script?.beMoreSpecificPool, fallback: defaults.beMoreSpecificPool),
            cutoffRescuePool: cleanArray(script?.cutoffRescuePool, fallback: defaults.cutoffRescuePool),
            outOfNegativesPool: cleanArray(script?.outOfNegativesPool, fallback: defaults.outOfNegativesPool),
            narrativeTemplates: narratives,
            personaSignature: hostProfile.personaSourceSignature
        )
    }

    public func generateBoard(
        theme: String,
        difficulty: String,
        extraInstructions: String,
        mode: BoardGenerationMode = .hybridCurated,
        trulyRandom: Bool = false,
        bankCandidates: [BankClue] = [],
        initialAvoidCategoryTitles: [String] = [],
        initialAvoidAnswers: [String] = [],
        initialExcludedBankIds: Set<String> = [],
        recentClues: [ClueFact] = [],
        hostProfile: HostProfile = HostProfile(),
        config: LLMConfig?,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> GameBoard {
        let trimmedTheme = theme.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRandom = trulyRandom || trimmedTheme.isEmpty || trimmedTheme.caseInsensitiveCompare("Truly Random") == .orderedSame
        let cleanTheme = isRandom ? "Truly Random" : trimmedTheme
        return try await APICostTracking.track(.board, title: cleanTheme, separate: true) {
            let recent = ClueQualityIndex(recentClues)
            let excludedAnswerKeys = Set(initialAvoidAnswers.map(OpenTriviaService.normalizedAnswerKey))
            let avoidAnswers = initialAvoidAnswers + recentClues.suffix(100).flatMap { [$0.answer] + $0.aliases }
            let filteredCandidates = bankCandidates.filter {
                !initialExcludedBankIds.contains($0.id)
                    && !excludedAnswerKeys.contains(OpenTriviaService.normalizedAnswerKey($0.answer))
                    && !recent.repeats(ClueFact(prompt: $0.prompt, answer: $0.answer))
            }

            if mode == .bankOnly && (config?.isConfigured != true || filteredCandidates.count < 15) {
                onProgress("Finding 61 fresh clues in the local Question Bank…")
                return try assembleLocalBankBoard(candidates: filteredCandidates, theme: cleanTheme, difficulty: difficulty,
                                                  recentClues: recentClues)
            }
            guard let config, config.isConfigured else {
                throw LLMError.missingAPIKey(config?.provider.displayName ?? "LLM")
            }

            var board: GameBoard
            if mode == .fullAI || filteredCandidates.count < 15 {
                board = try await generateFullAIBoard(
                    theme: cleanTheme, trulyRandom: isRandom, difficulty: difficulty, extraInstructions: extraInstructions,
                    initialAvoidCategoryTitles: initialAvoidCategoryTitles, initialAvoidAnswers: avoidAnswers,
                    hostProfile: hostProfile, config: config, onProgress: onProgress
                )
            } else {
                board = try await generateCuratedBoard(
                    theme: cleanTheme, trulyRandom: isRandom, difficulty: difficulty, extraInstructions: extraInstructions,
                    allowOriginalGapFill: mode == .hybridCurated, candidates: filteredCandidates,
                    initialAvoidCategoryTitles: initialAvoidCategoryTitles, initialAvoidAnswers: avoidAnswers,
                    initialExcludedBankIds: initialExcludedBankIds, hostProfile: hostProfile, config: config, onProgress: onProgress
                )
            }

            var conflicts = conflictingSlots(in: board, recentClues: recentClues, bannedAnswers: excludedAnswerKeys)
            if mode == .bankOnly, !conflicts.isEmpty {
                return try assembleLocalBankBoard(candidates: filteredCandidates, theme: cleanTheme, difficulty: difficulty,
                                                  recentClues: recentClues)
            }
            for _ in 0..<2 where !conflicts.isEmpty {
                onProgress("Replacing repeated or reversed clues…")
                board = try await replaceClueConflicts(in: board, slots: conflicts, theme: cleanTheme,
                                                      recentClues: recentClues, avoidAnswers: avoidAnswers, config: config)
                conflicts = conflictingSlots(in: board, recentClues: recentClues, bannedAnswers: excludedAnswerKeys)
            }
            guard conflicts.isEmpty else {
                throw LLMError.invalidResponse("The writer could not produce a board without repeated answers or reversed clues. Try a broader theme.")
            }
            board.generationCost = APICostTracking.meter?.snapshot
            return board
        }
    }

    private struct ClueSlot {
        let round: RoundKind
        let categoryIndex: Int
        let clueIndex: Int
        let category: String
        let value: Int
        let fact: ClueFact
    }

    private struct ReplacementClue: Decodable {
        let slot: Int
        let prompt: String
        let answer: String
        let acceptableAnswers: [String]?
    }

    private struct ReplacementClues: Decodable {
        let clues: [ReplacementClue]
    }

    private func conflictingSlots(in board: GameBoard, recentClues: [ClueFact], bannedAnswers: Set<String>) -> [ClueSlot] {
        var quality = ClueQualityIndex(recentClues)
        var slots: [ClueSlot] = []
        for (round, categories) in [(RoundKind.single, board.singleRound), (.double, board.doubleRound)] {
            for (categoryIndex, category) in categories.enumerated() {
                for (clueIndex, clue) in category.clues.enumerated() {
                    slots.append(ClueSlot(round: round, categoryIndex: categoryIndex, clueIndex: clueIndex,
                                          category: category.title, value: clue.value, fact: ClueFact(clue)))
                }
            }
        }
        slots.append(ClueSlot(round: .final, categoryIndex: 0, clueIndex: 0,
                              category: board.finalClue.category, value: 0, fact: ClueFact(board.finalClue)))
        return slots.filter { slot in
            guard bannedAnswers.isDisjoint(with: slot.fact.answerKeys), quality.permits(slot.fact),
                  !slot.fact.prompt.lowercased().hasPrefix("bonus clue in ") else { return true }
            quality.insert(slot.fact)
            return false
        }
    }

    private func replaceClueConflicts(in board: GameBoard, slots: [ClueSlot], theme: String,
                                      recentClues: [ClueFact], avoidAnswers: [String],
                                      config: LLMConfig) async throws -> GameBoard {
        let requests = slots.enumerated().map { index, slot in
            "\(index). \(slot.round.displayTitle), category \(slot.category), value \(slot.value). Replace: \(slot.fact.prompt) → \(slot.fact.answer)"
        }.joined(separator: "\n")
        let currentFacts = (board.clueFacts + recentClues.suffix(35)).map {
            "\($0.prompt) → \($0.answer)"
        }.joined(separator: "\n")
        let response = try await llmClient.completeJSON(
            systemPrompt: """
            Replace only the requested trivia clues. Each replacement must test a different fact, fit the exact category and difficulty, and have a unique answer including aliases. Do not reverse a fact in the supplied clues. For example, if a clue asks for France's capital, do not use Paris to ask for the country. Keep each prompt declarative and avoid including the answer in its wording. Return {"clues":[{"slot":0,"prompt":"...","answer":"...","acceptableAnswers":[]}]}.
            """,
            userPrompt: "Theme: \(theme)\nClues to replace:\n\(requests)\nFacts already used:\n\(currentFacts)\nOther answers to avoid: \(avoidAnswers.joined(separator: ", "))",
            config: config, temperature: 0.55, maxTokens: max(500, slots.count * 125)
        )
        guard let data = response.data(using: .utf8),
              let replacements = try? JSONDecoder().decode(ReplacementClues.self, from: data) else {
            throw LLMError.invalidResponse("The writer could not replace the repeated clues.")
        }
        var revised = board
        var replaced = Set<Int>()
        for replacement in replacements.clues {
            guard slots.indices.contains(replacement.slot), replaced.insert(replacement.slot).inserted else { continue }
            let slot = slots[replacement.slot]
            let prompt = OpenTriviaService.toJeopardyClue(replacement.prompt)
            let answer = replacement.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty, !answer.isEmpty,
                  !OpenTriviaService.containsAnswerLeak(answer: answer, in: prompt),
                  !OpenTriviaService.containsAnswerLeak(answer: answer, in: slot.category, isCategoryTitle: true) else { continue }
            let aliases = replacement.acceptableAnswers ?? []
            if slot.round == .final {
                revised.finalClue = FinalClue(category: slot.category, prompt: prompt, answer: answer, acceptableAnswers: aliases)
            } else {
                let keyPath = slot.round == .single ? \GameBoard.singleRound : \GameBoard.doubleRound
                let previous = revised[keyPath: keyPath][slot.categoryIndex].clues[slot.clueIndex]
                revised[keyPath: keyPath][slot.categoryIndex].clues[slot.clueIndex] = Clue(
                    id: previous.id, value: previous.value, prompt: prompt, answer: answer,
                    acceptableAnswers: aliases, isDailyDouble: previous.isDailyDouble
                )
            }
        }
        return revised
    }

    // MARK: - Cohesive Multi-Game Themed Tournament Series (2 or 3 Linked 61-Clue Boards!)

    /// Plans a cohesive 2- or 3-episode narrative arc around a theme and generates linked 61-clue boards
    /// with ZERO repeated categories and ZERO repeated answers across all 122–183 clues!
    public func generateTournamentSeries(
        gameCount: Int,
        theme: String,
        difficulty: String,
        extraInstructions: String,
        mode: BoardGenerationMode = .hybridCurated,
        trulyRandom: Bool = false,
        bankCandidates: [BankClue] = [],
        recentClues: [ClueFact] = [],
        hostProfile: HostProfile = HostProfile(),
        config: LLMConfig?,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> [GameBoard] {
        let trimmedTheme = theme.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRandom = trulyRandom || trimmedTheme.isEmpty || trimmedTheme.caseInsensitiveCompare("Truly Random") == .orderedSame
        let cleanTheme = isRandom ? "Truly Random" : trimmedTheme
        return try await APICostTracking.track(.board, title: "\(cleanTheme) series") {
            let count = min(3, max(2, gameCount))
            let seriesId = "series-\(UUID().uuidString.prefix(8).lowercased())"

            let plan: TournamentSeriesPlan
            if !isRandom, let cfg = config, cfg.isConfigured, mode != .bankOnly {
                onProgress("Showrunner planning \(count)-game story arc for \"\(cleanTheme)\"...")
                plan = await planSeriesArc(
                    gameCount: count,
                    theme: cleanTheme,
                    difficulty: difficulty,
                    extraInstructions: extraInstructions,
                    config: cfg
                )
            } else {
                plan = Self.fallbackSeriesPlan(gameCount: count, theme: cleanTheme, trulyRandom: isRandom)
            }

            var builtBoards: [GameBoard] = []
            var usedCategoryTitles: [String] = []
            var usedAnswerLabels: [String] = []
            var usedBankIds = Set<String>()
            let baseDate = Date()

            for (idx, episode) in plan.episodes.prefix(count).enumerated() {
                let gameNum = idx + 1
                let chapterTheme = isRandom
                    ? "Truly Random"
                    : "\(cleanTheme) — Chapter \(gameNum) of \(count): \"\(episode.chapterTitle)\" (\(episode.arcFocus))"
                let angleNotes = episode.suggestedAngles.isEmpty
                    ? ""
                    : "Suggested angles for this chapter: \(episode.suggestedAngles.joined(separator: ", "))."
                let seriesContinuityNote = """
                SERIES CONTEXT: This is Game \(gameNum) of \(count) in the "\(plan.seriesTitle)" Champion of Champions trilogy (\(plan.seriesTagline)).
                Chapter Focus: \(episode.arcFocus). \(angleNotes)
                \(gameNum == count ? "This is the GRAND FINALE chapter — make Final Peril an unforgettable series-capping climax!" : "Build excitement toward the later chapters without repeating topics.")
                \(extraInstructions)
                """

                var board = try await generateBoard(
                    theme: chapterTheme,
                    difficulty: difficulty,
                    extraInstructions: seriesContinuityNote,
                    mode: mode,
                    trulyRandom: isRandom,
                    bankCandidates: bankCandidates,
                    initialAvoidCategoryTitles: usedCategoryTitles,
                    initialAvoidAnswers: usedAnswerLabels,
                    initialExcludedBankIds: usedBankIds,
                    recentClues: recentClues + builtBoards.flatMap(\.clueFacts),
                    hostProfile: hostProfile,
                    config: config
                ) { subStatus in
                    onProgress("Game \(gameNum)/\(count) (\(episode.chapterTitle)): \(subStatus)")
                }

                // Stamp consistent series metadata & cohesive chapter title
                board.seriesId = seriesId
                board.seriesTitle = plan.seriesTitle
                board.seriesIndex = gameNum
                board.seriesTotal = count
                board.createdAt = baseDate.addingTimeInterval(TimeInterval(idx))
                if !isRandom {
                    board.title = "\(plan.seriesTitle) — Pt. \(gameNum): \(episode.chapterTitle)"
                    if board.description.isEmpty || board.description.contains("61-clue") {
                        board.description = "Part \(gameNum) of \(count) in \(plan.seriesTitle): \(episode.arcFocus)"
                    }
                } else {
                    board.title = "\(plan.seriesTitle) — Game \(gameNum): \(board.title)"
                }

                // Accumulate all categories, answers, and bank prompts so subsequent games never collide!
                let roundCats = (board.singleRound + board.doubleRound).map(\.title)
                usedCategoryTitles.append(contentsOf: roundCats)
                usedCategoryTitles.append(board.finalClue.category)
                let roundAnswers = (board.singleRound + board.doubleRound).flatMap(\.clues).map(\.answer) + [board.finalClue.answer]
                usedAnswerLabels.append(contentsOf: roundAnswers)
                let usedKeys = Set(roundAnswers.map { OpenTriviaService.normalizedAnswerKey($0) })
                for c in bankCandidates where usedKeys.contains(OpenTriviaService.normalizedAnswerKey(c.answer)) {
                    usedBankIds.insert(c.id)
                }

                builtBoards.append(board)
            }

            return builtBoards
        }
    }

    public static func fallbackSeriesPlan(gameCount: Int, theme: String, trulyRandom: Bool) -> TournamentSeriesPlan {
        let count = min(3, max(2, gameCount))
        if trulyRandom {
            let titles = ["Opening Clash", "Semifinal Showdown", "Championship Finale"]
            let eps = (0..<count).map { i in
                SeriesEpisodePlan(
                    episodeNumber: i + 1,
                    chapterTitle: titles[i],
                    arcFocus: "Eclectic general knowledge round \(i + 1) with completely fresh categories.",
                    suggestedAngles: []
                )
            }
            return TournamentSeriesPlan(
                seriesTitle: "Champion of Champions",
                seriesTagline: "A \(count)-game total-point trivia showdown.",
                episodes: eps
            )
        }
        let actTitles = count == 2
            ? ["Act I: Origins & Classics", "Act II: Icons & Grand Finale"]
            : ["Act I: Origins & Traditions", "Act II: Pop Culture & Spectacle", "Act III: Legends & Grand Finale"]
        let actFocuses = count == 2
            ? [
                "Begin the \(theme) journey with foundations, history, traditions, and beloved classics.",
                "Escalate the \(theme) showdown with pop culture, music, visual landmarks, wordplay, and an epic finale."
            ]
            : [
                "Open the \(theme) trilogy with origins, history, global traditions, and timeless classics.",
                "Raise the stakes in \(theme) with movies, music, food, science/nature, and playful wordplay.",
                "Close the \(theme) saga with deep cuts, legends, modern twists, and a dramatic series-capping Final Peril."
            ]
        let eps = (0..<count).map { i in
            SeriesEpisodePlan(
                episodeNumber: i + 1,
                chapterTitle: actTitles[i],
                arcFocus: actFocuses[i],
                suggestedAngles: []
            )
        }
        return TournamentSeriesPlan(
            seriesTitle: "\(theme) Trilogy".replacingOccurrences(of: "Trilogy", with: count == 2 ? "Two-Night Special" : "Trilogy"),
            seriesTagline: "A \(count)-part Champion of Champions journey through \(theme).",
            episodes: eps
        )
    }

    private func planSeriesArc(
        gameCount: Int,
        theme: String,
        difficulty: String,
        extraInstructions: String,
        config: LLMConfig
    ) async -> TournamentSeriesPlan {
        let fallback = Self.fallbackSeriesPlan(gameCount: gameCount, theme: theme, trulyRandom: false)
        let systemPrompt = """
        You are the executive showrunner of "Peril!", a primetime Jeopardy-style quiz show.
        Design a cohesive, thrilling \(gameCount)-game Champion of Champions tournament series around the theme "\(theme)".
        Give the series a catchy overarching "seriesTitle" (2-5 words), a crisp 1-sentence "seriesTagline", and \(gameCount) distinct chapter episodes that tell a coherent story or progression (for example: Eve -> Peak Celebration -> New Year; or Origins -> Golden Age -> Modern Legends; or Departure -> Voyage -> Homecoming).
        Every episode MUST have completely distinct sub-themes/angles so the \(gameCount * 12) categories across the series NEVER overlap!
        Return ONLY valid JSON:
        {
          "seriesTitle": "Catchy Series Title",
          "seriesTagline": "Crisp 1-sentence series arc preview",
          "episodes": [
            {
              "episodeNumber": 1,
              "chapterTitle": "Punchy 2-4 word chapter title",
              "arcFocus": "1-sentence story/angle focus for this game",
              "suggestedAngles": ["angle 1", "angle 2", "angle 3", "angle 4"]
            }
          ]
        }
        """
        let notes = extraInstructions.isEmpty ? "" : "\nProducer notes: \(extraInstructions)"
        let userPrompt = "Theme: \(theme)\nSeries Length: \(gameCount) full 61-clue games\nDifficulty: \(difficulty)\(notes)"

        if let jsonStr = try? await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            temperature: 0.72,
            maxTokens: 1200
        ),
           let data = jsonStr.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(TournamentSeriesPlan.self, from: data),
           decoded.episodes.count >= gameCount {
            return decoded
        }
        return fallback
    }

    // MARK: - Hybrid / Bank-Curated AI Producer Mode

    /// Partitions bank candidates into two balanced pools with **100% disjoint source categories**
    /// AND deduplicated canonical answers so Single Peril and Double Peril explore distinct topics with zero repeated answers.
    public static func partitionCandidatesByCategory(_ candidates: [BankClue]) -> (single: [BankClue], double: [BankClue]) {
        // First deduplicate candidates by canonical answer so the same answer never appears twice in the catalog!
        var seenAnswers = Set<String>()
        var uniqueCandidates: [BankClue] = []
        for clue in candidates.shuffled() {
            let aKey = OpenTriviaService.normalizedAnswerKey(clue.answer)
            if !aKey.isEmpty && seenAnswers.insert(aKey).inserted {
                uniqueCandidates.append(clue)
            }
        }

        let grouped = Dictionary(grouping: uniqueCandidates) {
            $0.category.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }
        guard grouped.count >= 6 else {
            let shuffled = uniqueCandidates.shuffled()
            let mid = max(1, shuffled.count / 2)
            return (Array(shuffled.prefix(mid)), Array(shuffled.dropFirst(mid)))
        }

        // Shuffle categories so every generated board gets a fresh split, then greedily balance clue counts
        let shuffledGroups = grouped.values.map { $0.shuffled() }.shuffled()
            .sorted { $0.count > $1.count }

        var singlePool: [BankClue] = []
        var doublePool: [BankClue] = []
        for group in shuffledGroups {
            if singlePool.count <= doublePool.count {
                singlePool.append(contentsOf: group)
            } else {
                doublePool.append(contentsOf: group)
            }
        }
        return (singlePool.shuffled(), doublePool.shuffled())
    }

    private func generateCuratedBoard(
        theme: String,
        trulyRandom: Bool,
        difficulty: String,
        extraInstructions: String,
        allowOriginalGapFill: Bool,
        candidates: [BankClue],
        initialAvoidCategoryTitles: [String] = [],
        initialAvoidAnswers: [String] = [],
        initialExcludedBankIds: Set<String> = [],
        hostProfile: HostProfile = HostProfile(),
        config: LLMConfig,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> GameBoard {
        let lookup = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        let initialExcludedAnswerKeys = Set(initialAvoidAnswers.map { OpenTriviaService.normalizedAnswerKey($0) }.filter { !$0.isEmpty })

        // Partition by source category & unique answers first so Single & Double Peril never collide!
        let (singlePool, rawDoublePool) = Self.partitionCandidatesByCategory(candidates)
        let episodeBlueprint = ClassicCategoryArchetypes.sampleEpisodeBlueprint()

        onProgress("AI Producer curating Single Peril from \(candidates.count) pre-validated clues...")

        let singleResult = try await curateRound(
            round: .single,
            theme: theme,
            trulyRandom: trulyRandom,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            allowOriginalGapFill: allowOriginalGapFill,
            pool: singlePool,
            lookup: lookup,
            archetypes: episodeBlueprint.singleRound,
            avoidCategoryTitles: initialAvoidCategoryTitles,
            excludedBankIds: initialExcludedBankIds,
            excludedAnswers: initialExcludedAnswerKeys,
            avoidAnswerLabels: initialAvoidAnswers,
            hostProfile: hostProfile,
            config: config
        )

        let singleTitles = initialAvoidCategoryTitles + singleResult.categories.map(\.title)
        let singleAnswerLabels = initialAvoidAnswers + singleResult.categories.flatMap(\.clues).map(\.answer)
        let doublePool = rawDoublePool.filter {
            !singleResult.usedBankIds.contains($0.id)
            && !singleResult.usedAnswerKeys.contains(OpenTriviaService.normalizedAnswerKey($0.answer))
        }
        let fallbackDoublePool = candidates.filter {
            !singleResult.usedBankIds.contains($0.id)
            && !singleResult.usedAnswerKeys.contains(OpenTriviaService.normalizedAnswerKey($0.answer))
        }

        onProgress("AI Producer curating 6 fresh Double Peril categories...")

        let doubleResult = try await curateRound(
            round: .double,
            theme: theme,
            trulyRandom: trulyRandom,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            allowOriginalGapFill: allowOriginalGapFill,
            pool: doublePool.count >= 15 ? doublePool : fallbackDoublePool,
            lookup: lookup,
            archetypes: episodeBlueprint.doubleRound,
            avoidCategoryTitles: singleTitles,
            excludedBankIds: singleResult.usedBankIds,
            excludedAnswers: singleResult.usedAnswerKeys,
            avoidAnswerLabels: singleAnswerLabels,
            hostProfile: hostProfile,
            config: config
        )

        var singleCats = singleResult.categories
        var doubleCats = doubleResult.categories
        var usedBankIds = singleResult.usedBankIds.union(doubleResult.usedBankIds)
        let usedAnswerKeys = singleResult.usedAnswerKeys.union(doubleResult.usedAnswerKeys)
        let allBoardAnswers = (singleCats + doubleCats).flatMap(\.clues).map(\.answer)

        // Pick a challenging unused bank clue with a unique answer (or generate one in hybrid mode) for Final Peril
        onProgress("Selecting Final Peril & placing Daily Doubles...")
        let usedCatTitles = Set((singleCats + doubleCats).map { $0.title.uppercased() })
        let themeTokens = trulyRandom ? [] : QuestionBankStore.themeTokens(from: theme)
        let remainingHard = candidates
            .filter {
                !usedBankIds.contains($0.id)
                && !usedAnswerKeys.contains(OpenTriviaService.normalizedAnswerKey($0.answer))
            }
            .sorted { a, b in
                if !themeTokens.isEmpty {
                    let aRel = QuestionBankStore.themeRelevanceScore(clue: a, tokens: themeTokens)
                    let bRel = QuestionBankStore.themeRelevanceScore(clue: b, tokens: themeTokens)
                    if aRel != bRel { return aRel > bRel }
                }
                let aFresh = !usedCatTitles.contains(a.category.uppercased())
                let bFresh = !usedCatTitles.contains(b.category.uppercased())
                if aFresh != bFresh { return aFresh }
                return a.difficultyRank > b.difficultyRank
            }

        let finalClue: FinalClue
        var finalMetaTitle: String?
        var finalMetaDescription: String?
        var finalOpeningIntro: String?
        var finalDoubleIntro: String?
        var finalTeaser: String?
        var finalScript: GeneratedDialogueScriptPayload?
        var bankCount = singleResult.bankClueCount + doubleResult.bankClueCount
        var aiCount = singleResult.aiClueCount + doubleResult.aiClueCount

        // In themed Hybrid mode (when LLM gap-fill is enabled), ALWAYS author a dedicated on-theme Final Peril
        // so the show's climax unmistakably matches the episode's topic instead of settling for a loosely matched bank leftover!
        let bestBankFinal: BankClue?
        if allowOriginalGapFill && !trulyRandom {
            bestBankFinal = nil
        } else if let candidate = remainingHard.first {
            bestBankFinal = candidate
        } else {
            bestBankFinal = nil
        }

        if let pickedFinal = bestBankFinal {
            usedBankIds.insert(pickedFinal.id)
            bankCount += 1
            finalClue = FinalClue(
                category: pickedFinal.category.uppercased(),
                prompt: OpenTriviaService.toJeopardyClue(pickedFinal.prompt),
                answer: pickedFinal.answer
            )
        } else {
            let finalMeta = try await generateFinal(
                theme: theme,
                trulyRandom: trulyRandom,
                difficulty: difficulty,
                extraInstructions: extraInstructions,
                avoidCategoryTitles: Array(usedCatTitles),
                avoidAnswers: initialAvoidAnswers + allBoardAnswers,
                hostProfile: hostProfile,
                config: config
            )
            aiCount += 1
            finalClue = finalMeta.finalClue
            finalMetaTitle = finalMeta.title
            finalMetaDescription = finalMeta.description
            finalOpeningIntro = finalMeta.openingIntro
            finalDoubleIntro = finalMeta.doubleRoundIntro
            finalTeaser = finalMeta.finalPerilTeaser
            finalScript = finalMeta.dialogueScript
        }

        placeDailyDoubles(in: &singleCats, count: 1)
        placeDailyDoubles(in: &doubleCats, count: 2)

        _ = (bankCount, aiCount)
        let sampleCats = (singleCats.prefix(2) + doubleCats.prefix(2)).map {
            $0.title.capitalized
        }
        let fallbackTitle = trulyRandom
            ? "Wildcard Showdown"
            : "\(theme) Edition"
        let fallbackDesc = sampleCats.isEmpty
            ? "A 61-clue trivia episode crafted for Peril!"
            : "A 61-clue primetime show spanning \(sampleCats.joined(separator: ", ")), and more."

        let resolvedTitle = [doubleResult.boardTitle, singleResult.boardTitle, finalMetaTitle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? fallbackTitle

        let resolvedDescription = [doubleResult.boardDescription, singleResult.boardDescription, finalMetaDescription]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? fallbackDesc

        let dialogueHelpers = Self.buildBundledDialogueHelpers(
            openingIntro: [finalOpeningIntro, doubleResult.openingIntro].compactMap { $0 }.first,
            doubleRoundIntro: [finalDoubleIntro, doubleResult.doubleRoundIntro].compactMap { $0 }.first,
            finalPerilTeaser: [finalTeaser, doubleResult.finalPerilTeaser].compactMap { $0 }.first,
            script: finalScript ?? doubleResult.dialogueScript,
            categories: singleCats + doubleCats,
            hostProfile: hostProfile
        )

        return GameBoard(
            title: resolvedTitle,
            description: resolvedDescription,
            difficulty: difficulty,
            isBundled: false,
            createdAt: Date(),
            singleRound: singleCats,
            doubleRound: doubleCats,
            finalClue: finalClue,
            dialogueHelpers: dialogueHelpers
        )
    }

    private struct CuratedRoundOutcome {
        let categories: [TriviaCategory]
        let usedBankIds: Set<String>
        let usedAnswerKeys: Set<String>
        let bankClueCount: Int
        let aiClueCount: Int
        let boardTitle: String?
        let boardDescription: String?
        let openingIntro: String?
        let doubleRoundIntro: String?
        let finalPerilTeaser: String?
        let dialogueScript: GeneratedDialogueScriptPayload?
    }

    private func curateRound(
        round: RoundKind,
        theme: String,
        trulyRandom: Bool,
        difficulty: String,
        extraInstructions: String,
        allowOriginalGapFill: Bool,
        pool: [BankClue],
        lookup: [String: BankClue],
        archetypes: [CategoryArchetype] = [],
        avoidCategoryTitles: [String] = [],
        excludedBankIds: Set<String> = [],
        excludedAnswers: Set<String> = [],
        avoidAnswerLabels: [String] = [],
        hostProfile: HostProfile = HostProfile(),
        config: LLMConfig
    ) async throws -> CuratedRoundOutcome {
        let values = round.baseValues
        let valuesList = values.map { "$\($0)" }.joined(separator: ", ")

        // In Hybrid mode with a user-chosen theme, ONLY surface bank clues that actually relate to the theme
        // so unrelated general-trivia entries never hijack a themed board (like "Winter Holidays")!
        let themeTokens = trulyRandom ? [] : QuestionBankStore.themeTokens(from: theme)
        let catalogCandidates: [BankClue]
        if allowOriginalGapFill && !themeTokens.isEmpty {
            catalogCandidates = pool.filter { QuestionBankStore.themeRelevanceScore(clue: $0, tokens: themeTokens) > 0 }
        } else {
            catalogCandidates = pool
        }

        let catalogLines: String
        if catalogCandidates.isEmpty {
            catalogLines = "(No directly theme-matching clues in local bank — author crisp, 100% factually accurate original clues with \"bankId\": null for all themed categories.)"
        } else {
            catalogLines = catalogCandidates.prefix(80).map { c in
                "[\(c.id)] (cat:\(c.category), diff:\(c.difficultyRank)) Q: \(c.prompt) | A: \(c.answer)"
            }.joined(separator: "\n")
        }

        let gapRule: String
        if allowOriginalGapFill {
            if !trulyRandom {
                gapRule = "THEME-FIRST HYBRID SOURCING: Use pre-validated catalog clues (\"bankId\") ONLY when they genuinely fit \"\(theme)\" and your category — NEVER force an unrelated catalog clue onto a themed board! Whenever the catalog lacks enough on-theme clues, freely set \"bankId\": null and write crisp, 100% factually accurate original declarative clues + answers tailored to \"\(theme)\". Polish any selected catalog \"prompt\" into authentic Jeopardy declarative style (a statement—NEVER a question with \"?\") while keeping its verified answer."
            } else {
                gapRule = "PREFER selecting pre-validated clues from the catalog by setting \"bankId\". Polish \"prompt\" into crisp, authentic Jeopardy declarative style (an answer statement—NEVER a question with \"?\") while keeping the exact verified fact/answer. Only omit \"bankId\" and write an original declarative \"prompt\" + \"answer\" if the catalog lacks enough clues for a fresh category."
            }
        } else {
            gapRule = "EVERY clue MUST reference a valid \"bankId\" from the catalog below. Do NOT invent new clues or change factual answers. Group bank clues into clever ALL-CAPS category titles and ensure every \"prompt\" is phrased in crisp Jeopardy declarative style (a statement, NEVER a question ending in \"?\")."
        }

        let themeGuidance = trulyRandom
            ? "- TRULY RANDOM EPISODE: There is NO overarching theme! Pick 6 wildly varied, completely unrelated classic Jeopardy categories at random (mixing history, pop culture, science, geography, food, music, wordplay, oddball trivia)."
            : "- STRONG THEME FIDELITY (\"\(theme)\"): This is a dedicated \"\(theme)\" episode! At least 5 of the 6 categories (and ideally all 6) MUST clearly connect to \"\(theme)\" through rich, varied, clever Jeopardy angles — e.g. movies/TV, music/songs, global traditions, history, literature, food & drink, science/nature, pop culture, or wordplay centered on \"\(theme)\". At most 1 category may be a playfully adjacent spin-off. Never drift into generic unrelated trivia!"

        let uniquenessRule: String
        if !avoidCategoryTitles.isEmpty {
            let listed = avoidCategoryTitles.joined(separator: ", ")
            let creativeNudge = allowOriginalGapFill
                ? " You may author 1-2 creative wordplay or fresh-angle original categories if needed to guarantee 100% distinctness from Single Peril."
                : ""
            uniquenessRule = """
            - STRICT ROUND UNIQUENESS: Single Peril ALREADY used these 6 categories: [\(listed)].
              Every single Double Peril category MUST cover a COMPLETELY DIFFERENT subject, angle, or wordplay theme—NEVER repeat, synonymize, or make a "More X / Part 2 / Advanced X" version of any Single Peril category!\(creativeNudge)
            """
        } else {
            uniquenessRule = "- Make all 6 categories clearly distinct from one another with zero topic overlap."
        }

        let titleMetaFields = round == .double
            ? """
              "boardTitle": "Catchy 2-5 word episode title for the whole show (NOT generic like 'Truly Random Peril')",
              "boardDescription": "Crisp, playful 1-sentence TV-guide preview mentioning a few of tonight's Single & Double Peril categories (no clue counts or AI clichés)",
              "openingIntro": "Crisp 1-sentence host welcome kicking off the episode in character as \(hostProfile.name) (roster-neutral, NEVER name or spoil any category titles)",
              "doubleRoundIntro": "Crisp 1-sentence host segue kicking off Double Peril without naming any categories (may include {selector})",
              "finalPerilTeaser": "Crisp 1-sentence stage-setter for Final Peril",
              "dialogueScript": {
                "correctPool": ["6-8 varied crisp confirmations with {player}"],
                "incorrectReboundPool": ["5-6 spoiler-free miss lines with {player}"],
                "incorrectFinalPool": ["3-4 miss + {answer} reveal lines with {player}"],
                "noWinnerPool": ["3-4 triple-stumper reveal lines with {answer}"],
                "phrasingWarningPool": ["2 phrasing reminder lines with {player}"],
                "beMoreSpecificPool": ["2 follow-up prompts with {player}"],
                "cutoffRescuePool": ["2 mic-cutoff prompts with {player}"],
                "outOfNegativesPool": ["2 out-of-the-red celebrations with {player} and {score}"],
                "narrativeTemplates": {"streak": "...", "cat_sweep": "...", "cat_specialist": "...", "duel": "...", "lead_seesaw": "...", "first_on_board": "...", "cold_snap": "...", "tight_race": "...", "pulling_away": "...", "cat_kryptonite": "...", "lead_drop": "...", "round_pacing": "..."}
              },
            """
            : ""

        let systemPrompt = """
        You are the head producer of "Peril!", a classic Jeopardy-style quiz show.
        Build 6 punchy ALL-CAPS categories with 5 escalating clues each (\(valuesList)) for \(round.displayTitle).
        \(gapRule)
        Rules:
        \(themeGuidance)
        - EVERY clue prompt MUST be written as a declarative statement (the "answer" presented on screen so contestants respond in the form of a question like "What is...?" or "Who is...?"). NEVER phrase a clue as a question or end it with "?".
        - ZERO ANSWER LEAKS (CRITICAL): NEVER include the answer—or any distinctive word or surname from the answer—inside the clue's "prompt" OR inside its category "title"! (For example: if the category is "NUTCRACKER & BALLET", NEVER make "The Nutcracker" an answer; if the category is "HANUKKAH TRADITIONS", NEVER make "Hanukkah" an answer; if the answer is "Ebenezer Scrooge", NEVER write "Scrooge" in the clue. The ONLY exception is an explicit quoted letter-play category like "\"PER\"-FECT WORDS" where only the short quoted fragment appears in the title, never the full answer word.)
        \(uniquenessRule)
        - Do not write reciprocal clues, such as asking for France's capital and asking which country has Paris as its capital.
        - ZERO DUPLICATE ANSWERS: Every single clue across the entire board MUST have a completely unique canonical answer—NEVER use the same person, place, title, or answer twice in this round or repeat any answer from Single Peril!
        - Keep facts distinct. Never reverse a clue (such as asking for France's capital and then asking which country has Paris as its capital). Never reuse the same bankId twice.
        - Order the 5 clues in each category from easiest (\(values[0])) to hardest (\(values[4])).
        - OCCASIONAL PHOTO OR MUSICAL CLUES (1-2 clues total in this round, optional):
          * For a visual landmark, painting, animal, planet, or musical instrument with NO text spoilers in the image (NEVER movie posters, book covers, or logos with text!), you may set `"media": {"kind":"photo","caption":"LOOK AT THE MONITOR","wikipediaTitle":"<exact English Wikipedia article title>"}` and begin the clue with `"Seen here, ..."` or `"Pictured here, ..."`.
          * For a musical/sound clue, you may set `"media": {"kind":"audio","caption":"LISTEN TO THIS","audioPrompt":"<5-second instrumental/sound description>","melodyNotes":"<optional public-domain note string like 'G4:0.2,G4:0.2,G4:0.2,Eb4:0.85'>","melodyInstrument":"piano|strings|brass|organ|chimes"}` and begin with `"Listen to this..."`.
          * Leave `"media": null` on all other clues.
        - If a category is wordplay or letter-constrained (e.g. "\"PER\"-FECT WORDS", "BEFORE & AFTER", "4-LETTER WORDS"), include a crisp "subtitle" explaining the rule for the host to announce during category intros (e.g. "Each correct response contains the letters P, E, R."). Otherwise omit "subtitle" or set it to null.
        - BUNDLED HOST DIALOGUE SCRIPT (so the fast/local live model only does judging while your scripted lines run the show! Host voice: \(hostProfile.name) — \(hostProfile.preset.displayName); style: \(hostProfile.personality)):
          * Keep reactions short and speakable. Skip mood-setting adverbs like “quietly.” The game handles routine lead changes from the live scores.
          * `hostQuip` (per category, optional): a crisp 3–8 word dry aside (may include `{player}`, e.g. "Passport stamped, {player}.").
          * `hostTidbit` (per clue, ONLY on ~6–8 standout clues in this round — set `null` on routine clues!): a genuinely surprising, factually verified 5–14 word trivia nugget about the answer.
          * `hostCorrectLine` (per clue, ONLY on those ~6–8 standout clues — set `null` on routine clues!): ready-to-speak confirmation with `{player}` weaving in the verified tidbit (e.g. "Yes, {player} — the only planet that rotates backward.").
          * `hostNoWinnerLine` (per clue, ONLY on those ~6–8 standout clues — set `null` on routine clues!): ready-to-speak triple-stumper reveal naming the answer + tidbit.
        Return ONLY valid JSON:
        {
        \(titleMetaFields)
          "categories": [
            {
              "title": "CLEVER CATEGORY TITLE",
              "subtitle": null,
              "hostQuip": "Optional 3-8 word dry host aside or null",
              "clues": [
                {"bankId": "<id or null>", "value": \(values[0]), "prompt": "<optional polished clue>", "answer": "<only if bankId is null>", "acceptableAnswers": [], "media": null, "hostTidbit": null, "hostCorrectLine": null, "hostNoWinnerLine": null}
              ]
            }
          ]
        }
        """

        let notes = extraInstructions.isEmpty ? "" : "\nExtra notes: \(extraInstructions)"
        let avoidNote = avoidCategoryTitles.isEmpty
            ? ""
            : "\nDO NOT REPEAT OR OVERLAP THESE SINGLE PERIL CATEGORIES: \(avoidCategoryTitles.joined(separator: " | "))"
        let avoidAnsNote = avoidAnswerLabels.isEmpty
            ? ""
            : "\nDO NOT REUSE ANY OF THESE ALREADY-USED ANSWERS: \(avoidAnswerLabels.joined(separator: ", "))"
        let themeLine = trulyRandom
            ? "Mode: TRULY RANDOM (no overarching theme — choose 6 eclectic, unrelated categories!)"
            : "Episode Theme (anchor at least 5 of 6 categories in varied, creative angles on this theme): \(theme)"
        let archetypeSection = (allowOriginalGapFill && !archetypes.isEmpty)
            ? "\n" + ClassicCategoryArchetypes.formatPromptGuide(for: archetypes, trulyRandom: trulyRandom)
            : ""
        let userPrompt = """
        Round: \(round.displayTitle)
        \(themeLine)
        Difficulty: \(difficulty)\(notes)\(avoidNote)\(avoidAnsNote)\(archetypeSection)
        Pre-Validated Clue Catalog:
        \(catalogLines)
        """

        let jsonStr = try await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            temperature: 0.45,
            maxTokens: 8192
        )

        guard let data = jsonStr.data(using: .utf8),
              let payload = try? JSONDecoder().decode(GeneratedRoundPayload.self, from: data),
              !payload.categories.isEmpty else {
            throw LLMError.invalidResponse("Could not parse curated \(round.displayTitle) board JSON.")
        }

        var usedIds = excludedBankIds
        var usedAnswers = excludedAnswers
        var bankCount = 0
        var aiCount = 0
        var fallbackQueue = pool.shuffled()

        func nextUnusedFallback(avoidingCategoryTitle catTitle: String? = nil) -> BankClue? {
            for idx in fallbackQueue.indices {
                let candidate = fallbackQueue[idx]
                let aKey = OpenTriviaService.normalizedAnswerKey(candidate.answer)
                guard !usedIds.contains(candidate.id), !aKey.isEmpty, !usedAnswers.contains(aKey) else { continue }
                let cleanPrompt = OpenTriviaService.toJeopardyClue(candidate.prompt)
                if OpenTriviaService.containsAnswerLeak(answer: candidate.answer, in: cleanPrompt) { continue }
                if let ct = catTitle, OpenTriviaService.containsAnswerLeak(answer: candidate.answer, in: ct, isCategoryTitle: true) { continue }
                fallbackQueue.remove(at: idx)
                usedIds.insert(candidate.id)
                usedAnswers.insert(aKey)
                return candidate
            }
            return nil
        }

        var categories: [TriviaCategory] = payload.categories.prefix(6).map { cat in
            let upperTitle = cat.title.uppercased()
            let builtClues: [Clue] = values.enumerated().map { idx, expectedVal in
                if idx < cat.clues.count {
                    let g = cat.clues[idx]
                    if let bid = g.bankId, !bid.isEmpty, let verified = lookup[bid], !usedIds.contains(bid) {
                        let aKey = OpenTriviaService.normalizedAnswerKey(verified.answer)
                        let rawPrompt = (g.prompt?.trimmingCharacters(in: .whitespacesAndNewlines).count ?? 0) >= 12
                            ? g.prompt!.trimmingCharacters(in: .whitespacesAndNewlines)
                            : verified.prompt
                        let finalPrompt = OpenTriviaService.toJeopardyClue(rawPrompt)
                        let leaksPrompt = OpenTriviaService.containsAnswerLeak(answer: verified.answer, in: finalPrompt)
                        let leaksCat = OpenTriviaService.containsAnswerLeak(answer: verified.answer, in: upperTitle, isCategoryTitle: true)
                        if !aKey.isEmpty && !usedAnswers.contains(aKey) && !leaksPrompt && !leaksCat {
                            usedIds.insert(bid)
                            usedAnswers.insert(aKey)
                            bankCount += 1
                            if finalPrompt != verified.prompt {
                                GenerativeCache.shared.storePolishedClue(rawKey: verified.prompt, polishedPrompt: finalPrompt)
                            }
                            return Clue(
                                value: expectedVal,
                                prompt: finalPrompt,
                                answer: verified.answer,
                                acceptableAnswers: g.acceptableAnswers ?? [],
                                media: Self.sanitizeGeneratedMedia(g.media),
                                hostTidbit: Self.sanitizeHostSnippet(g.hostTidbit, maxLength: 140),
                                hostCorrectLine: Self.sanitizeHostSnippet(g.hostCorrectLine, maxLength: 160),
                                hostNoWinnerLine: Self.sanitizeHostSnippet(g.hostNoWinnerLine, maxLength: 160)
                            )
                        }
                    } else if allowOriginalGapFill,
                              let p = g.prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty,
                              let a = g.answer?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty {
                        let aKey = OpenTriviaService.normalizedAnswerKey(a)
                        if !aKey.isEmpty && !usedAnswers.contains(aKey) {
                            usedAnswers.insert(aKey)
                            aiCount += 1
                            return Clue(
                                value: expectedVal,
                                prompt: OpenTriviaService.toJeopardyClue(p),
                                answer: a,
                                acceptableAnswers: g.acceptableAnswers ?? [],
                                media: Self.sanitizeGeneratedMedia(g.media),
                                hostTidbit: Self.sanitizeHostSnippet(g.hostTidbit, maxLength: 140),
                                hostCorrectLine: Self.sanitizeHostSnippet(g.hostCorrectLine, maxLength: 160),
                                hostNoWinnerLine: Self.sanitizeHostSnippet(g.hostNoWinnerLine, maxLength: 160)
                            )
                        }
                    }
                }
                if let fb = nextUnusedFallback(avoidingCategoryTitle: upperTitle) {
                    bankCount += 1
                    return Clue(value: expectedVal, prompt: OpenTriviaService.toJeopardyClue(fb.prompt), answer: fb.answer)
                }
                aiCount += 1
                return Clue(value: expectedVal, prompt: "Bonus clue in \(cat.title).", answer: "\(cat.title) #\(idx + 1)")
            }
            return TriviaCategory(
                title: upperTitle,
                subtitle: cat.subtitle,
                clues: builtClues,
                hostQuip: Self.sanitizeHostSnippet(cat.hostQuip, maxLength: 80)
            )
        }

        // If any original clue still leaked its answer into its prompt or category title, repair ONLY those items!
        if allowOriginalGapFill {
            categories = await repairAnyAnswerLeaks(
                in: categories,
                avoidAnswers: Array(usedAnswers),
                config: config
            )
        }

        // Pad to 6 categories if LLM returned fewer
        while categories.count < 6 {
            var fillClues: [Clue] = []
            for val in values {
                if let fb = nextUnusedFallback() {
                    bankCount += 1
                    fillClues.append(Clue(value: val, prompt: OpenTriviaService.toJeopardyClue(fb.prompt), answer: fb.answer))
                }
            }
            if fillClues.count == 5 {
                categories.append(TriviaCategory(title: "POTPOURRI \(categories.count + 1)", clues: fillClues))
            } else {
                break
            }
        }

        return CuratedRoundOutcome(
            categories: categories,
            usedBankIds: usedIds,
            usedAnswerKeys: usedAnswers,
            bankClueCount: bankCount,
            aiClueCount: aiCount,
            boardTitle: payload.boardTitle,
            boardDescription: payload.boardDescription,
            openingIntro: payload.openingIntro,
            doubleRoundIntro: payload.doubleRoundIntro,
            finalPerilTeaser: payload.finalPerilTeaser,
            dialogueScript: payload.dialogueScript
        )
    }

    // MARK: - Local Zero-API-Key Curated Bank Board

    public func assembleLocalBankBoard(
        candidates: [BankClue],
        theme: String,
        difficulty: String,
        recentClues: [ClueFact] = []
    ) throws -> GameBoard {
        let items = candidates.map {
            OpenClueItem(
                category: $0.category,
                prompt: OpenTriviaService.toJeopardyClue($0.prompt),
                answer: $0.answer,
                difficultyRank: $0.difficultyRank
            )
        }
        let buckets = Dictionary(grouping: items, by: \.category)
        var board = try OpenTriviaService.assembleBoard(
            from: buckets,
            title: "\(theme) (Verified Bank)",
            description: "100% pre-validated 61-clue board assembled locally from your Question Bank (no LLM required).",
            difficulty: difficulty,
            idPrefix: "bank-curated",
            theme: theme,
            recentClues: recentClues
        )
        board.generationCost = APICostTracking.meter?.snapshot ?? APICost()
        return board
    }

    // MARK: - Full AI Original Generation

    private func generateFullAIBoard(
        theme: String,
        trulyRandom: Bool,
        difficulty: String,
        extraInstructions: String,
        initialAvoidCategoryTitles: [String] = [],
        initialAvoidAnswers: [String] = [],
        hostProfile: HostProfile = HostProfile(),
        config: LLMConfig,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> GameBoard {
        let episodeBlueprint = ClassicCategoryArchetypes.sampleEpisodeBlueprint()
        onProgress("Writing original Single Peril board...")

        var singleCategories = try await generateRound(
            round: .single,
            theme: theme,
            trulyRandom: trulyRandom,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            archetypes: episodeBlueprint.singleRound,
            avoidCategoryTitles: initialAvoidCategoryTitles,
            avoidAnswers: initialAvoidAnswers,
            hostProfile: hostProfile,
            config: config
        )

        let singleTitles = initialAvoidCategoryTitles + singleCategories.map(\.title)
        let singleAnswers = initialAvoidAnswers + singleCategories.flatMap(\.clues).map(\.answer)
        onProgress("Writing 6 fresh Double Peril categories...")

        var doubleCategories = try await generateRound(
            round: .double,
            theme: theme,
            trulyRandom: trulyRandom,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            archetypes: episodeBlueprint.doubleRound,
            avoidCategoryTitles: singleTitles,
            avoidAnswers: singleAnswers,
            hostProfile: hostProfile,
            config: config
        )

        let allTitles = singleTitles + doubleCategories.map(\.title)
        let allAnswers = singleAnswers + doubleCategories.flatMap(\.clues).map(\.answer)
        onProgress("Writing Final Peril & show dialogue script...")

        let finalMeta = try await generateFinal(
            theme: trulyRandom ? "Eclectic General Trivia" : theme,
            trulyRandom: trulyRandom,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            avoidCategoryTitles: allTitles,
            avoidAnswers: allAnswers,
            hostProfile: hostProfile,
            config: config
        )

        placeDailyDoubles(in: &singleCategories, count: 1)
        placeDailyDoubles(in: &doubleCategories, count: 2)

        let helpers = Self.buildBundledDialogueHelpers(
            openingIntro: finalMeta.openingIntro,
            doubleRoundIntro: finalMeta.doubleRoundIntro,
            finalPerilTeaser: finalMeta.finalPerilTeaser,
            script: finalMeta.dialogueScript,
            categories: singleCategories + doubleCategories,
            hostProfile: hostProfile
        )

        return GameBoard(
            title: finalMeta.title?.isEmpty == false ? finalMeta.title! : (trulyRandom ? "Random Mix Peril" : "\(theme) Peril"),
            description: finalMeta.description?.isEmpty == false ? finalMeta.description! : "AI-crafted \(difficulty) board.",
            difficulty: difficulty,
            isBundled: false,
            createdAt: Date(),
            singleRound: singleCategories,
            doubleRound: doubleCategories,
            finalClue: finalMeta.finalClue,
            dialogueHelpers: helpers
        )
    }

    private func generateRound(
        round: RoundKind,
        theme: String,
        trulyRandom: Bool,
        difficulty: String,
        extraInstructions: String,
        archetypes: [CategoryArchetype] = [],
        avoidCategoryTitles: [String] = [],
        avoidAnswers: [String] = [],
        hostProfile: HostProfile = HostProfile(),
        config: LLMConfig
    ) async throws -> [TriviaCategory] {
        let values = round.baseValues
        let valuesList = values.map { "$\($0)" }.joined(separator: ", ")

        let themeGuidance = trulyRandom
            ? "- TRULY RANDOM EPISODE: There is NO overarching theme! Pick 6 wildly varied, completely unrelated classic Jeopardy categories at random (mixing history, pop culture, science, geography, food, music, wordplay, oddball trivia)."
            : "- STRONG THEME FIDELITY (\"\(theme)\"): This is a dedicated \"\(theme)\" episode! At least 5 of the 6 categories (and ideally all 6) MUST clearly connect to \"\(theme)\" through rich, varied, clever Jeopardy angles — e.g. movies/TV, music/songs, global traditions, history, literature, food & drink, science/nature, pop culture, or wordplay centered on \"\(theme)\". At most 1 category may be a playfully adjacent spin-off. Keep every category distinct and lively without drifting into unrelated generic trivia!"

        let uniquenessRule = avoidCategoryTitles.isEmpty
            ? "- Make all 6 categories clearly distinct with zero topic overlap."
            : "- STRICT ROUND UNIQUENESS: Single Peril ALREADY used these 6 categories: [\(avoidCategoryTitles.joined(separator: ", "))]. Every Double Peril category MUST explore a completely different subject, sub-topic, or wordplay theme—NEVER repeat or create a \"More X / Part 2\" version of any Single Peril category!"

        let systemPrompt = """
        You are a head writer for "Peril!", a classic Jeopardy-style trivia show.
        Write 6 clever, crisp, distinct categories with 5 escalating clues each (values: \(valuesList)).
        Rules:
        \(themeGuidance)
        - Every clue is written as a declarative statement (the "answer") that contestants respond to with a question ("What is ...?").
        - Every "answer" field must be the concise canonical answer (e.g. "Paris", "The Magna Carta", "Alan Turing")—do NOT include "What is".
        - Ensure 100% factual accuracy and unambiguous answers.
        - ZERO ANSWER LEAKS (CRITICAL): NEVER include the answer—or any distinctive word or surname from the answer—inside the clue's "prompt" OR inside its category "title"! (For example: if the category is "NUTCRACKER & BALLET", NEVER make "The Nutcracker" an answer; if the category is "HANUKKAH TRADITIONS", NEVER make "Hanukkah" an answer; if the answer is "Ebenezer Scrooge", NEVER write "Scrooge" in the clue. The ONLY exception is an explicit quoted letter-play category like "\"PER\"-FECT WORDS" where only the short quoted fragment appears in the title, never the full answer word.)
        - ZERO DUPLICATE ANSWERS: Every single clue across all 6 categories MUST have a unique canonical answer—NEVER use the same person, place, title, or answer twice in this round or repeat any already-used answer!
        \(uniquenessRule)
        - Categories should have punchy ALL-CAPS titles (2-4 words).
        - Clues must escalate genuinely in difficulty from row 1 to row 5.
        - OCCASIONAL PHOTO OR MUSICAL CLUES (1-2 clues total in this round, optional):
          * For a visual landmark, painting, animal, planet, or instrument with NO text spoilers in the image (NEVER movie posters, book covers, or logos with text!), set `"media": {"kind":"photo","caption":"LOOK AT THE MONITOR","wikipediaTitle":"<exact English Wikipedia article title>"}` and begin with `"Seen here, ..."` or `"Pictured here, ..."`.
          * For a musical/sound clue, set `"media": {"kind":"audio","caption":"LISTEN TO THIS","audioPrompt":"<5-second instrumental/sound description>","melodyNotes":"<optional public-domain melody like 'G4:0.2,G4:0.2,G4:0.2,Eb4:0.85'>","melodyInstrument":"piano|strings|brass|organ|chimes"}` and begin with `"Listen to this..."`.
          * Leave `"media": null` on all other clues.
        - If a category uses wordplay or letter rules (like quoted letters, Before & After, or Rhyme Time), include a concise "subtitle" explaining the rule for the host to announce during category intros (spell out short letter sequences with commas, e.g. "P, E, R").
        - BUNDLED HOST DIALOGUE HELPERS (so the fast/local live model only does judging! Host voice: \(hostProfile.name) — \(hostProfile.preset.displayName); style: \(hostProfile.personality)):
          * `hostQuip` (per category, optional): a crisp 3–8 word dry aside (may include `{player}`, e.g. "Passport stamped, {player}.").
          * `hostTidbit` (per clue, ONLY on ~6–8 standout clues in this round — set `null` on routine clues!): a genuinely surprising, factually verified 5–14 word trivia nugget about the answer.
          * `hostCorrectLine` (per clue, ONLY on those ~6–8 standout clues — set `null` on routine clues!): ready-to-speak confirmation using `{player}` weaving in the verified tidbit.
          * `hostNoWinnerLine` (per clue, ONLY on those ~6–8 standout clues — set `null` on routine clues!): ready-to-speak triple-stumper reveal naming the answer + tidbit.
        Return ONLY valid JSON matching:
        {
          "categories": [
            {
              "title": "CATEGORY TITLE",
              "subtitle": null,
              "hostQuip": "Optional 3-8 word dry host aside or null",
              "clues": [
                {"value": \(values[0]), "prompt": "...", "answer": "...", "acceptableAnswers": ["..."], "media": null, "hostTidbit": null, "hostCorrectLine": null, "hostNoWinnerLine": null}
              ]
            }
          ]
        }
        """

        let notes = extraInstructions.isEmpty ? "" : "\nAdditional guidance: \(extraInstructions)"
        let avoidLine = avoidCategoryTitles.isEmpty
            ? ""
            : "\nDO NOT REPEAT OR OVERLAP THESE SINGLE PERIL CATEGORIES: \(avoidCategoryTitles.joined(separator: " | "))"
        let avoidAnsLine = avoidAnswers.isEmpty
            ? ""
            : "\nDO NOT REUSE ANY OF THESE ALREADY-USED ANSWERS: \(avoidAnswers.joined(separator: ", "))"
        let themeLine = trulyRandom
            ? "Mode: TRULY RANDOM (no overarching theme — choose 6 eclectic, completely unrelated categories!)"
            : "Episode Theme (anchor at least 5 of 6 categories in varied, creative angles on this theme): \(theme)"
        let archetypeSection = !archetypes.isEmpty
            ? "\n" + ClassicCategoryArchetypes.formatPromptGuide(for: archetypes, trulyRandom: trulyRandom)
            : ""
        let userPrompt = """
        Round: \(round.displayTitle)
        \(themeLine)
        Difficulty: \(difficulty)\(notes)\(avoidLine)\(avoidAnsLine)\(archetypeSection)
        Generate exactly 6 fresh categories with 5 clues each (30 clues total, 30 unique answers).
        """

        let jsonStr = try await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            temperature: trulyRandom ? 0.85 : 0.7,
            maxTokens: 8192
        )

        guard let data = jsonStr.data(using: .utf8),
              let payload = try? JSONDecoder().decode(GeneratedRoundPayload.self, from: data),
              !payload.categories.isEmpty else {
            throw LLMError.invalidResponse("Failed to parse generated \(round.displayTitle) board JSON.")
        }

        let built: [TriviaCategory] = payload.categories.prefix(6).map { cat in
            let normalizedClues: [Clue] = values.enumerated().map { idx, expectedValue in
                if idx < cat.clues.count {
                    let c = cat.clues[idx]
                    return Clue(
                        value: expectedValue,
                        prompt: OpenTriviaService.toJeopardyClue(c.prompt ?? "Bonus clue in \(cat.title)."),
                        answer: c.answer ?? cat.title,
                        acceptableAnswers: c.acceptableAnswers ?? [],
                        media: Self.sanitizeGeneratedMedia(c.media),
                        hostTidbit: Self.sanitizeHostSnippet(c.hostTidbit, maxLength: 140),
                        hostCorrectLine: Self.sanitizeHostSnippet(c.hostCorrectLine, maxLength: 160),
                        hostNoWinnerLine: Self.sanitizeHostSnippet(c.hostNoWinnerLine, maxLength: 160)
                    )
                } else {
                    return Clue(
                        value: expectedValue,
                        prompt: "Bonus clue in \(cat.title).",
                        answer: cat.title
                    )
                }
            }
            return TriviaCategory(
                title: cat.title.uppercased(),
                subtitle: cat.subtitle,
                clues: normalizedClues,
                hostQuip: Self.sanitizeHostSnippet(cat.hostQuip, maxLength: 80)
            )
        }
        let existingKeys = avoidAnswers.map { OpenTriviaService.normalizedAnswerKey($0) }
            + built.flatMap(\.clues).map { OpenTriviaService.normalizedAnswerKey($0.answer) }
        return await repairAnyAnswerLeaks(in: built, avoidAnswers: existingKeys, config: config)
    }

    private struct LeakRepairPayload: Codable {
        struct FixedClue: Codable {
            let categoryIndex: Int
            let clueIndex: Int
            let newCategoryTitle: String?
            let prompt: String
            let answer: String
        }
        let fixes: [FixedClue]
    }

    /// Post-generation guardrail: scans generated categories for any clue whose answer leaks into its
    /// prompt or category title. If 0 leaks exist (the normal case), returns immediately with 0 extra latency.
    /// If any leaks exist, asks the LLM to cleanly rewrite only those offending clues/titles.
    private func repairAnyAnswerLeaks(
        in categories: [TriviaCategory],
        avoidAnswers: [String],
        theme: String? = nil,
        config: LLMConfig
    ) async -> [TriviaCategory] {
        struct LeakItem {
            let cIdx: Int
            let qIdx: Int
            let catTitle: String
            let clue: Clue
            let inPrompt: Bool
            let inCat: Bool
        }

        var leaks: [LeakItem] = []
        for (cIdx, cat) in categories.enumerated() {
            for (qIdx, clue) in cat.clues.enumerated() {
                let inPrompt = OpenTriviaService.containsAnswerLeak(answer: clue.answer, in: clue.prompt)
                let inCat = OpenTriviaService.containsAnswerLeak(answer: clue.answer, in: cat.title, isCategoryTitle: true)
                if inPrompt || inCat {
                    leaks.append(LeakItem(cIdx: cIdx, qIdx: qIdx, catTitle: cat.title, clue: clue, inPrompt: inPrompt, inCat: inCat))
                }
            }
        }
        guard !leaks.isEmpty else { return categories }

        let leakDescriptions = leaks.map { l in
            let whereStr = [l.inPrompt ? "prompt" : nil, l.inCat ? "category title" : nil].compactMap { $0 }.joined(separator: " & ")
            return "- categoryIndex:\(l.cIdx), clueIndex:\(l.qIdx) | Cat: \"\(l.catTitle)\" | Prompt: \"\(l.clue.prompt)\" | Answer: \"\(l.clue.answer)\" (leaks in \(whereStr))"
        }.joined(separator: "\n")

        let themeConstraint = (theme?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? "\n- STAY ON TOPIC: Keep every repaired category and clue squarely within the episode theme \"\(theme!)\" AND ensure the clue literally matches its own category title."
            : "\n- Keep every repaired clue squarely matching its own category title."

        let systemPrompt = """
        You are the quality editor for "Peril!", a Jeopardy-style trivia show.
        Each clue listed below accidentally gives away its own answer inside the clue prompt or category title.
        Fix each item cleanly:
        - Either rewrite the declarative "prompt" so it contains ZERO words from "answer", OR replace the clue with a fresh factual clue & unique answer that fits the category without appearing in the category title or prompt.
        - If the category title itself spoils an answer, you may also provide a cleaner, spoiler-free ALL-CAPS "newCategoryTitle" (or null if the existing title is fine after replacing the clue).\(themeConstraint)
        - Every prompt MUST remain a declarative Jeopardy statement (never a question ending in "?").
        Return ONLY valid JSON:
        {"fixes": [{"categoryIndex": 0, "clueIndex": 0, "newCategoryTitle": null, "prompt": "...", "answer": "..."}]}
        """

        let userPrompt = "Fix these leaking clues (avoid repeating answers: \(avoidAnswers.prefix(40).joined(separator: ", "))):\n\(leakDescriptions)"

        var updated = categories
        if let jsonStr = try? await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            temperature: 0.35,
            maxTokens: 2048
        ),
           let data = jsonStr.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(LeakRepairPayload.self, from: data) {
            for fix in parsed.fixes {
                guard updated.indices.contains(fix.categoryIndex),
                      updated[fix.categoryIndex].clues.indices.contains(fix.clueIndex) else { continue }
                let newCat = fix.newCategoryTitle?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let effectiveCat = (newCat?.isEmpty == false) ? newCat! : updated[fix.categoryIndex].title
                let newPrompt = OpenTriviaService.toJeopardyClue(fix.prompt)
                let newAnswer = fix.answer.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !newPrompt.isEmpty, !newAnswer.isEmpty else { continue }
                // Apply fix only if it actually eliminates the leak!
                if !OpenTriviaService.containsAnswerLeak(answer: newAnswer, in: newPrompt)
                    && !OpenTriviaService.containsAnswerLeak(answer: newAnswer, in: effectiveCat, isCategoryTitle: true) {
                    if let nc = newCat, !nc.isEmpty {
                        updated[fix.categoryIndex].title = nc
                    }
                    updated[fix.categoryIndex].clues[fix.clueIndex].prompt = newPrompt
                    updated[fix.categoryIndex].clues[fix.clueIndex].answer = newAnswer
                }
            }
        }
        return updated
    }

    private func generateFinal(
        theme: String,
        trulyRandom: Bool = false,
        difficulty: String,
        extraInstructions: String,
        avoidCategoryTitles: [String] = [],
        avoidAnswers: [String] = [],
        hostProfile: HostProfile = HostProfile(),
        config: LLMConfig
    ) async throws -> (title: String?, description: String?, openingIntro: String?, doubleRoundIntro: String?, finalPerilTeaser: String?, dialogueScript: GeneratedDialogueScriptPayload?, finalClue: FinalClue) {
        let themeRule: String
        if trulyRandom {
            themeRule = """
            - STRICT CATEGORY-TO-CLUE MATCH: Choose a clear, classic Final Peril category distinct from tonight's earlier categories, and make sure the clue's "prompt" and "answer" LITERALLY and UNMISTAKABLY belong to that exact "category" (never a tangential or mismatched topic!).
            """
        } else {
            themeRule = """
            - STRICT TOPIC & CATEGORY ALIGNMENT (CRITICAL):
              1. Tonight's episode theme is "\(theme)". BOTH "finalClue.category" AND "finalClue.prompt" / "finalClue.answer" MUST squarely, unmistakably belong to "\(theme)" — NEVER drift off-theme into generic trivia just to pick a category name different from Single/Double Peril! Instead, choose a fresh subtopic, milestone, or angle INSIDE "\(theme)".
              2. "finalClue.prompt" and "finalClue.answer" MUST literally and directly match "finalClue.category" so contestants wagering on the category name get a 100% fair, directly-on-topic clue.
            """
        }

        let systemPrompt = """
        Write a memorable Final Peril clue, a catchy 2-5 word show title, a crisp 1-sentence TV-guide episode description (no clue counts or AI clichés), AND a complete bundled templated host dialogue script (`dialogueScript`) written in character as \(hostProfile.name) (\(hostProfile.preset.displayName)) so the fast live model only has to do judging!
        Host voice guidance:
        \(hostProfile.effectivePersonaInstructions)
        \(themeRule)
        - The Final Peril clue MUST be written as a declarative Jeopardy statement (never a question ending in "?"), be challenging and iconic, and have an unmistakable single answer that was NOT already used earlier in the game.
        - CRITICAL: NEVER include the Final Peril answer (or any distinctive word/surname from it) inside the Final Peril "category" OR inside its "prompt"!
        - For `dialogueScript`, use exact placeholders `{player}`, `{rival}`, `{category}`, `{answer}`, `{score}`, `{count}`, `{gap}`, `{round}` (keep every line brisk, spoken-word natural, 3–14 words max, zero AI clichés; NEVER leak `{answer}` inside `incorrectReboundPool`).
        - Skip mood-setting adverbs like “quietly.” The game handles routine lead changes from the live scores.
        - Make Final Peril test a fresh fact, never the reverse of a previous clue.
        Return ONLY valid JSON:
        {
          "title": "Catchy Episode Title",
          "description": "Playful 1-sentence episode preview",
          "openingIntro": "Crisp 1-sentence opening welcome in character (roster-neutral, NEVER name categories)",
          "doubleRoundIntro": "Crisp 1-sentence Double Peril kickoff without naming categories (may use {selector})",
          "finalPerilTeaser": "Crisp 1-sentence Final Peril stage setter",
          "topicAlignmentCheck": "1-sentence verification that finalClue.category fits the episode theme AND finalClue.prompt + answer directly belong to finalClue.category",
          "dialogueScript": {
            "correctPool": ["6-8 varied crisp confirmations using {player}"],
            "incorrectReboundPool": ["5-6 spoiler-free miss lines using {player} — NEVER include {answer}"],
            "incorrectFinalPool": ["3-4 miss + {answer} reveal lines using {player} and {answer}"],
            "noWinnerPool": ["3-4 triple-stumper reveal lines using {answer}"],
            "phrasingWarningPool": ["2 Single Peril phrasing reminders using {player}"],
            "beMoreSpecificPool": ["2 specificity prompts using {player}"],
            "cutoffRescuePool": ["2 mic-cutoff prompts using {player}"],
            "outOfNegativesPool": ["2 out-of-the-red celebrations using {player} and {score}"],
            "narrativeTemplates": {
              "streak": "Short line with {player} and {count}",
              "cat_sweep": "Short line with {player} and {category}",
              "cat_near_sweep": "Short line with {player} and {category}",
              "cat_perfect3": "Short line with {player} and {category}",
              "cat_specialist": "Short line with {player}, {category}, and {count}",
              "duel": "Short line with {player} and {rival}",
              "lead_seesaw": "Short line with {player} and {count}",
              "first_on_board": "Short line with {player}",
              "cold_snap": "Short line with {player}",
              "tight_race": "Short line with {player}, {rival}, and {gap}",
              "pulling_away": "Short line with {player}",
              "cat_kryptonite": "Short line with {player} and {category}",
              "lead_drop": "Short line with {player} and {rival}",
              "round_pacing": "Short line with {round}"
            }
          },
          "finalClue": {
            "category": "ALL CAPS CATEGORY",
            "prompt": "Declarative clue statement...",
            "answer": "Canonical answer",
            "acceptableAnswers": ["alt1"]
          }
        }
        """

        let avoidLine: String
        if avoidCategoryTitles.isEmpty {
            avoidLine = ""
        } else if trulyRandom {
            avoidLine = "\nTonight's 12 Single & Double Peril Categories (pick a fresh Final Peril category distinct from these, and reference a few in the show title/description): \(avoidCategoryTitles.joined(separator: ", "))"
        } else {
            avoidLine = "\nTonight's 12 Single & Double Peril Categories (pick a fresh Final Peril subtopic/category title distinct from these while STAYING 100% ON THE THEME \"\(theme)\"): \(avoidCategoryTitles.joined(separator: ", "))"
        }
        let avoidAnsLine = avoidAnswers.isEmpty ? "" : "\nDo NOT reuse any of these earlier answers: \(avoidAnswers.joined(separator: ", "))"
        let userPrompt = "Theme: \(theme)\nDifficulty: \(difficulty)\n\(extraInstructions)\(avoidLine)\(avoidAnsLine)"
        let jsonStr = try await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            temperature: 0.65,
            maxTokens: 2400
        )

        guard let data = jsonStr.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(GeneratedFinalPayload.self, from: data),
              var fc = parsed.finalClue else {
            throw LLMError.invalidResponse("Failed to parse Final Peril JSON.")
        }
        fc.category = fc.category.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        fc.prompt = OpenTriviaService.toJeopardyClue(fc.prompt)
        // Guardrail: if Final Peril accidentally leaked its own answer into its category or prompt, repair once while preserving theme!
        if OpenTriviaService.containsAnswerLeak(answer: fc.answer, in: fc.prompt)
            || OpenTriviaService.containsAnswerLeak(answer: fc.answer, in: fc.category, isCategoryTitle: true) {
            let tempCat = [TriviaCategory(title: fc.category.uppercased(), clues: [Clue(value: 1000, prompt: fc.prompt, answer: fc.answer)])]
            let repaired = await repairAnyAnswerLeaks(
                in: tempCat,
                avoidAnswers: avoidAnswers,
                theme: trulyRandom ? nil : theme,
                config: config
            )
            if let fixedCat = repaired.first, let fixedClue = fixedCat.clues.first {
                fc.category = fixedCat.title
                fc.prompt = fixedClue.prompt
                fc.answer = fixedClue.answer
            }
        }
        return (parsed.title, parsed.description, parsed.openingIntro, parsed.doubleRoundIntro, parsed.finalPerilTeaser, parsed.dialogueScript, fc)
    }

    private func placeDailyDoubles(in categories: inout [TriviaCategory], count: Int) {
        guard !categories.isEmpty else { return }
        var chosenCategories = Set<Int>()
        for _ in 0..<min(count, categories.count) {
            let available = categories.indices.filter { !chosenCategories.contains($0) && categories[$0].clues.count >= 3 }
            guard let catIdx = available.randomElement() else { break }
            chosenCategories.insert(catIdx)
            let clueCount = categories[catIdx].clues.count
            let candidateRows = Array(max(0, clueCount - 3)..<clueCount)
            if let rowIdx = candidateRows.randomElement() {
                categories[catIdx].clues[rowIdx].isDailyDouble = true
            }
        }
    }
}
