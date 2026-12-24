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

public final class BoardGeneratorService: Sendable {
    private let llmClient: LLMClient

    public init(llmClient: LLMClient = LLMClient()) {
        self.llmClient = llmClient
    }

    private struct GeneratedRoundPayload: Codable {
        struct GenCategory: Codable {
            let title: String
            let subtitle: String?
            let clues: [GenClue]
        }
        struct GenClue: Codable {
            let bankId: String?
            let value: Int?
            let prompt: String?
            let answer: String?
            let acceptableAnswers: [String]?
        }
        let categories: [GenCategory]
    }

    private struct GeneratedFinalPayload: Codable {
        let title: String?
        let description: String?
        let finalBankId: String?
        let finalClue: FinalClue?
    }

    public func generateBoard(
        theme: String,
        difficulty: String,
        extraInstructions: String,
        mode: BoardGenerationMode = .hybridCurated,
        bankCandidates: [BankClue] = [],
        config: LLMConfig?,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> GameBoard {
        let cleanTheme = theme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "General Knowledge Mix"
            : theme.trimmingCharacters(in: .whitespacesAndNewlines)

        // Bank-Only offline path if no LLM key is configured
        if mode == .bankOnly && (config == nil || config?.isConfigured == false) {
            onProgress("Curating 61 pre-validated clues from local Question Bank...")
            return try assembleLocalBankBoard(
                candidates: bankCandidates,
                theme: cleanTheme,
                difficulty: difficulty
            )
        }

        guard let config, config.isConfigured else {
            throw LLMError.missingAPIKey(config?.provider.displayName ?? "LLM")
        }

        if mode == .fullAI || bankCandidates.count < 15 {
            return try await generateFullAIBoard(
                theme: cleanTheme,
                difficulty: difficulty,
                extraInstructions: extraInstructions,
                config: config,
                onProgress: onProgress
            )
        }

        // Hybrid OR AI-Curated Bank-Only path!
        return try await generateCuratedBoard(
            theme: cleanTheme,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            allowOriginalGapFill: (mode == .hybridCurated),
            candidates: bankCandidates,
            config: config,
            onProgress: onProgress
        )
    }

    // MARK: - Hybrid / Bank-Curated AI Producer Mode

    private func generateCuratedBoard(
        theme: String,
        difficulty: String,
        extraInstructions: String,
        allowOriginalGapFill: Bool,
        candidates: [BankClue],
        config: LLMConfig,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> GameBoard {
        let lookup = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })

        // Split candidate pool cleanly so Single & Double Peril don't duplicate clues!
        let shuffled = candidates.shuffled()
        let mid = max(1, shuffled.count / 2)
        let singlePool = Array(shuffled.prefix(mid))
        let doublePool = Array(shuffled.dropFirst(mid))

        onProgress("AI Producer curating Single & Double Peril from \(candidates.count) pre-validated clues...")

        async let singleTask = curateRound(
            round: .single,
            theme: theme,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            allowOriginalGapFill: allowOriginalGapFill,
            pool: singlePool,
            lookup: lookup,
            config: config
        )
        async let doubleTask = curateRound(
            round: .double,
            theme: theme,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            allowOriginalGapFill: allowOriginalGapFill,
            pool: doublePool.count >= 15 ? doublePool : shuffled,
            lookup: lookup,
            config: config
        )

        let singleResult = try await singleTask
        let doubleResult = try await doubleTask

        var singleCats = singleResult.categories
        var doubleCats = doubleResult.categories
        var usedBankIds = singleResult.usedBankIds.union(doubleResult.usedBankIds)

        // Pick a challenging unused bank clue (or generate one in hybrid mode) for Final Peril
        onProgress("Selecting Final Peril & placing Daily Doubles...")
        let remainingHard = candidates
            .filter { !usedBankIds.contains($0.id) }
            .sorted { $0.difficultyRank > $1.difficultyRank }

        let finalClue: FinalClue
        var bankCount = singleResult.bankClueCount + doubleResult.bankClueCount
        var aiCount = singleResult.aiClueCount + doubleResult.aiClueCount

        if let pickedFinal = remainingHard.first {
            usedBankIds.insert(pickedFinal.id)
            bankCount += 1
            finalClue = FinalClue(
                category: pickedFinal.category.uppercased(),
                prompt: OpenTriviaService.toJeopardyClue(pickedFinal.prompt),
                answer: pickedFinal.answer
            )
        } else {
            let finalMeta = try await generateFinal(theme: theme, difficulty: difficulty, extraInstructions: extraInstructions, config: config)
            aiCount += 1
            finalClue = finalMeta.finalClue
        }

        placeDailyDoubles(in: &singleCats, count: 1)
        placeDailyDoubles(in: &doubleCats, count: 2)

        let provenance = aiCount == 0
            ? "100% pre-validated (\(bankCount) open-bank clues curated by \(config.provider.displayName))."
            : "Hybrid board: \(bankCount) pre-validated bank clues + \(aiCount) AI-authored clues (\(config.provider.displayName))."

        return GameBoard(
            title: "\(theme) Peril",
            description: provenance,
            difficulty: difficulty,
            isBundled: false,
            createdAt: Date(),
            singleRound: singleCats,
            doubleRound: doubleCats,
            finalClue: finalClue
        )
    }

    private struct CuratedRoundOutcome {
        let categories: [TriviaCategory]
        let usedBankIds: Set<String>
        let bankClueCount: Int
        let aiClueCount: Int
    }

    private func curateRound(
        round: RoundKind,
        theme: String,
        difficulty: String,
        extraInstructions: String,
        allowOriginalGapFill: Bool,
        pool: [BankClue],
        lookup: [String: BankClue],
        config: LLMConfig
    ) async throws -> CuratedRoundOutcome {
        let values = round.baseValues
        let valuesList = values.map { "$\($0)" }.joined(separator: ", ")

        let catalogLines = pool.prefix(75).map { c in
            "[\(c.id)] (cat:\(c.category), diff:\(c.difficultyRank)) Q: \(c.prompt) | A: \(c.answer)"
        }.joined(separator: "\n")

        let gapRule = allowOriginalGapFill
            ? "PREFER selecting pre-validated clues from the catalog by setting \"bankId\". Polish \"prompt\" into crisp, authentic Jeopardy declarative style (an answer statement—NEVER a question with \"?\") while keeping the exact verified fact/answer. Only omit \"bankId\" and write an original declarative \"prompt\" + \"answer\" if the catalog lacks enough clues for the requested theme."
            : "EVERY clue MUST reference a valid \"bankId\" from the catalog below. Do NOT invent new clues or change factual answers. Group bank clues into clever ALL-CAPS category titles and ensure every \"prompt\" is phrased in crisp Jeopardy declarative style (a statement, NEVER a question ending in \"?\")."

        let systemPrompt = """
        You are the head producer of "Peril!", a classic Jeopardy-style quiz show.
        Build 6 punchy ALL-CAPS categories with 5 escalating clues each (\(valuesList)) for \(round.displayTitle).
        \(gapRule)
        Rules:
        - EVERY clue prompt MUST be written as a declarative statement (the "answer" presented on screen so contestants respond in the form of a question like "What is...?" or "Who is...?"). NEVER phrase a clue as a question or end it with "?".
        - Never reuse the same bankId twice.
        - Order the 5 clues in each category from easiest (\(values[0])) to hardest (\(values[4])).
        - If a category is wordplay or letter-constrained (e.g. "\"PER\"-FECT WORDS", "BEFORE & AFTER", "4-LETTER WORDS"), include a crisp "subtitle" explaining the rule for the host to read aloud (e.g. "Each correct response contains the letters P, E, R."). Otherwise omit "subtitle" or set it to null.
        Return ONLY valid JSON:
        {
          "categories": [
            {
              "title": "CLEVER CATEGORY TITLE",
              "subtitle": null,
              "clues": [
                {"bankId": "<id or null>", "value": \(values[0]), "prompt": "<optional polished clue>", "answer": "<only if bankId is null>", "acceptableAnswers": []}
              ]
            }
          ]
        }
        """

        let notes = extraInstructions.isEmpty ? "" : "\nExtra notes: \(extraInstructions)"
        let userPrompt = """
        Theme: \(theme)
        Difficulty: \(difficulty)\(notes)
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

        var usedIds = Set<String>()
        var bankCount = 0
        var aiCount = 0
        var fallbackQueue = pool.shuffled()

        func nextUnusedFallback() -> BankClue? {
            while !fallbackQueue.isEmpty {
                let candidate = fallbackQueue.removeFirst()
                if !usedIds.contains(candidate.id) {
                    usedIds.insert(candidate.id)
                    return candidate
                }
            }
            return nil
        }

        var categories: [TriviaCategory] = payload.categories.prefix(6).map { cat in
            let builtClues: [Clue] = values.enumerated().map { idx, expectedVal in
                if idx < cat.clues.count {
                    let g = cat.clues[idx]
                    if let bid = g.bankId, !bid.isEmpty, let verified = lookup[bid], !usedIds.contains(bid) {
                        usedIds.insert(bid)
                        bankCount += 1
                        // Lock in verified answer from the bank; enforce declarative Jeopardy phrasing & lazy-cache AI rewrites!
                        let rawPrompt = (g.prompt?.trimmingCharacters(in: .whitespacesAndNewlines).count ?? 0) >= 12
                            ? g.prompt!.trimmingCharacters(in: .whitespacesAndNewlines)
                            : verified.prompt
                        let finalPrompt = OpenTriviaService.toJeopardyClue(rawPrompt)
                        if finalPrompt != verified.prompt {
                            GenerativeCache.shared.storePolishedClue(rawKey: verified.prompt, polishedPrompt: finalPrompt)
                        }
                        return Clue(
                            value: expectedVal,
                            prompt: finalPrompt,
                            answer: verified.answer,
                            acceptableAnswers: g.acceptableAnswers ?? []
                        )
                    } else if allowOriginalGapFill,
                              let p = g.prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty,
                              let a = g.answer?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty {
                        aiCount += 1
                        return Clue(
                            value: expectedVal,
                            prompt: OpenTriviaService.toJeopardyClue(p),
                            answer: a,
                            acceptableAnswers: g.acceptableAnswers ?? []
                        )
                    }
                }
                if let fb = nextUnusedFallback() {
                    bankCount += 1
                    return Clue(value: expectedVal, prompt: OpenTriviaService.toJeopardyClue(fb.prompt), answer: fb.answer)
                }
                aiCount += 1
                return Clue(value: expectedVal, prompt: "Bonus clue in \(cat.title).", answer: cat.title)
            }
            return TriviaCategory(title: cat.title.uppercased(), subtitle: cat.subtitle, clues: builtClues)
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

        return CuratedRoundOutcome(categories: categories, usedBankIds: usedIds, bankClueCount: bankCount, aiClueCount: aiCount)
    }

    // MARK: - Local Zero-API-Key Curated Bank Board

    public func assembleLocalBankBoard(
        candidates: [BankClue],
        theme: String,
        difficulty: String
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
        return try OpenTriviaService.assembleBoard(
            from: buckets,
            title: "\(theme) (Verified Bank)",
            description: "100% pre-validated 61-clue board assembled locally from your Question Bank (no LLM required).",
            difficulty: difficulty,
            idPrefix: "bank-curated"
        )
    }

    // MARK: - Full AI Original Generation

    private func generateFullAIBoard(
        theme: String,
        difficulty: String,
        extraInstructions: String,
        config: LLMConfig,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> GameBoard {
        onProgress("Writing original Single Peril & Double Peril boards...")

        async let singleTask = generateRound(
            round: .single,
            theme: theme,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            config: config
        )
        async let doubleTask = generateRound(
            round: .double,
            theme: theme,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            config: config
        )
        async let finalTask = generateFinal(
            theme: theme,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            config: config
        )

        var singleCategories = try await singleTask
        var doubleCategories = try await doubleTask
        let finalMeta = try await finalTask

        onProgress("Placing Daily Doubles & finalizing board...")

        placeDailyDoubles(in: &singleCategories, count: 1)
        placeDailyDoubles(in: &doubleCategories, count: 2)

        return GameBoard(
            title: finalMeta.title?.isEmpty == false ? finalMeta.title! : "\(theme) Peril",
            description: finalMeta.description?.isEmpty == false ? finalMeta.description! : "AI-crafted \(difficulty) board on \(theme).",
            difficulty: difficulty,
            isBundled: false,
            createdAt: Date(),
            singleRound: singleCategories,
            doubleRound: doubleCategories,
            finalClue: finalMeta.finalClue
        )
    }

    private func generateRound(
        round: RoundKind,
        theme: String,
        difficulty: String,
        extraInstructions: String,
        config: LLMConfig
    ) async throws -> [TriviaCategory] {
        let values = round.baseValues
        let valuesList = values.map { "$\($0)" }.joined(separator: ", ")

        let systemPrompt = """
        You are a head writer for "Peril!", a classic Jeopardy-style trivia show.
        Write 6 clever, crisp, distinct categories with 5 escalating clues each (values: \(valuesList)).
        Rules:
        - Every clue is written as a declarative statement (the "answer") that contestants respond to with a question ("What is ...?").
        - Every "answer" field must be the concise canonical answer (e.g. "Paris", "The Magna Carta", "Alan Turing")—do NOT include "What is".
        - Ensure 100% factual accuracy and unambiguous answers.
        - Categories should have punchy ALL-CAPS titles (2-4 words).
        - Clues must escalate genuinely in difficulty from row 1 to row 5.
        - If a category uses wordplay or letter rules (like quoted letters, Before & After, or Rhyme Time), include a concise "subtitle" explaining the rule for the host to announce during category intros (spell out short letter sequences with commas, e.g. "P, E, R").
        Return ONLY valid JSON matching:
        {
          "categories": [
            {
              "title": "CATEGORY TITLE",
              "subtitle": null,
              "clues": [
                {"value": \(values[0]), "prompt": "...", "answer": "...", "acceptableAnswers": ["..."]}
              ]
            }
          ]
        }
        """

        let notes = extraInstructions.isEmpty ? "" : "\nAdditional guidance: \(extraInstructions)"
        let userPrompt = """
        Round: \(round.displayTitle)
        Theme / Topics: \(theme)
        Difficulty: \(difficulty)\(notes)
        Generate exactly 6 categories with 5 clues each (30 clues total).
        """

        let jsonStr = try await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            temperature: 0.7,
            maxTokens: 8192
        )

        guard let data = jsonStr.data(using: .utf8),
              let payload = try? JSONDecoder().decode(GeneratedRoundPayload.self, from: data),
              !payload.categories.isEmpty else {
            throw LLMError.invalidResponse("Failed to parse generated \(round.displayTitle) board JSON.")
        }

        return payload.categories.prefix(6).map { cat in
            let normalizedClues: [Clue] = values.enumerated().map { idx, expectedValue in
                if idx < cat.clues.count {
                    let c = cat.clues[idx]
                    return Clue(
                        value: expectedValue,
                        prompt: OpenTriviaService.toJeopardyClue(c.prompt ?? "Bonus clue in \(cat.title)."),
                        answer: c.answer ?? cat.title,
                        acceptableAnswers: c.acceptableAnswers ?? []
                    )
                } else {
                    return Clue(
                        value: expectedValue,
                        prompt: "Bonus clue in \(cat.title).",
                        answer: cat.title
                    )
                }
            }
            return TriviaCategory(title: cat.title.uppercased(), subtitle: cat.subtitle, clues: normalizedClues)
        }
    }

    private func generateFinal(
        theme: String,
        difficulty: String,
        extraInstructions: String,
        config: LLMConfig
    ) async throws -> (title: String?, description: String?, finalClue: FinalClue) {
        let systemPrompt = """
        Write a memorable Final Peril clue plus a catchy show title and 1-sentence description for a Jeopardy-style game.
        The Final Peril clue should be challenging, clever, and have an unmistakable, iconic single answer.
        Return ONLY valid JSON:
        {
          "title": "Show Title",
          "description": "One-sentence description",
          "finalClue": {
            "category": "ALL CAPS CATEGORY",
            "prompt": "Clue statement...",
            "answer": "Canonical answer",
            "acceptableAnswers": ["alt1"]
          }
        }
        """

        let userPrompt = "Theme: \(theme)\nDifficulty: \(difficulty)\n\(extraInstructions)"
        let jsonStr = try await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            temperature: 0.7,
            maxTokens: 1024
        )

        guard let data = jsonStr.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(GeneratedFinalPayload.self, from: data),
              var fc = parsed.finalClue else {
            throw LLMError.invalidResponse("Failed to parse Final Peril JSON.")
        }
        fc.prompt = OpenTriviaService.toJeopardyClue(fc.prompt)
        return (parsed.title, parsed.description, fc)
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
