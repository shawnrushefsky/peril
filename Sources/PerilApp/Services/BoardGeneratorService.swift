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
            let media: ClueMedia?
        }
        let boardTitle: String?
        let boardDescription: String?
        let categories: [GenCategory]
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
        let finalBankId: String?
        let finalClue: FinalClue?
    }

    public func generateBoard(
        theme: String,
        difficulty: String,
        extraInstructions: String,
        mode: BoardGenerationMode = .hybridCurated,
        trulyRandom: Bool = false,
        bankCandidates: [BankClue] = [],
        config: LLMConfig?,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> GameBoard {
        let trimmedTheme = theme.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRandom = trulyRandom || trimmedTheme.isEmpty || trimmedTheme.caseInsensitiveCompare("Truly Random") == .orderedSame
        let cleanTheme = isRandom ? "Truly Random" : trimmedTheme

        // Bank-Only offline path if no LLM key is configured
        if mode == .bankOnly && (config == nil || config?.isConfigured == false) {
            onProgress(isRandom
                ? "Dealing 61 truly random pre-validated clues from local Question Bank..."
                : "Curating 61 pre-validated clues from local Question Bank...")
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
                trulyRandom: isRandom,
                difficulty: difficulty,
                extraInstructions: extraInstructions,
                config: config,
                onProgress: onProgress
            )
        }

        // Hybrid OR AI-Curated Bank-Only path!
        return try await generateCuratedBoard(
            theme: cleanTheme,
            trulyRandom: isRandom,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            allowOriginalGapFill: (mode == .hybridCurated),
            candidates: bankCandidates,
            config: config,
            onProgress: onProgress
        )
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
        config: LLMConfig,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> GameBoard {
        let lookup = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })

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
            avoidCategoryTitles: [],
            excludedBankIds: [],
            excludedAnswers: [],
            avoidAnswerLabels: [],
            config: config
        )

        let singleTitles = singleResult.categories.map(\.title)
        let singleAnswerLabels = singleResult.categories.flatMap(\.clues).map(\.answer)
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
        var bankCount = singleResult.bankClueCount + doubleResult.bankClueCount
        var aiCount = singleResult.aiClueCount + doubleResult.aiClueCount

        // In themed Hybrid mode, only pull Final Peril from the bank if it genuinely matches the theme;
        // otherwise author a dedicated on-theme Final Peril so the finale fits the episode!
        let bestBankFinal: BankClue?
        if let candidate = remainingHard.first {
            if allowOriginalGapFill && !themeTokens.isEmpty {
                let rel = QuestionBankStore.themeRelevanceScore(clue: candidate, tokens: themeTokens)
                bestBankFinal = rel >= 2.5 ? candidate : nil
            } else {
                bestBankFinal = candidate
            }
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
                difficulty: difficulty,
                extraInstructions: extraInstructions,
                avoidCategoryTitles: Array(usedCatTitles),
                avoidAnswers: allBoardAnswers,
                config: config
            )
            aiCount += 1
            finalClue = finalMeta.finalClue
            finalMetaTitle = finalMeta.title
            finalMetaDescription = finalMeta.description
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

        return GameBoard(
            title: resolvedTitle,
            description: resolvedDescription,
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
        let usedAnswerKeys: Set<String>
        let bankClueCount: Int
        let aiClueCount: Int
        let boardTitle: String?
        let boardDescription: String?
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
        - ZERO DUPLICATE ANSWERS: Every single clue across the entire board MUST have a completely unique canonical answer—NEVER use the same person, place, title, or answer twice in this round or repeat any answer from Single Peril!
        - Never reuse the same bankId twice.
        - Order the 5 clues in each category from easiest (\(values[0])) to hardest (\(values[4])).
        - OCCASIONAL PHOTO OR MUSICAL CLUES (1-2 clues total in this round, optional):
          * For a visual landmark, painting, animal, planet, or musical instrument with NO text spoilers in the image (NEVER movie posters, book covers, or logos with text!), you may set `"media": {"kind":"photo","caption":"LOOK AT THE MONITOR","wikipediaTitle":"<exact English Wikipedia article title>"}` and begin the clue with `"Seen here, ..."` or `"Pictured here, ..."`.
          * For a musical/sound clue, you may set `"media": {"kind":"audio","caption":"LISTEN TO THIS","audioPrompt":"<5-second instrumental/sound description>","melodyNotes":"<optional public-domain note string like 'G4:0.2,G4:0.2,G4:0.2,Eb4:0.85'>","melodyInstrument":"piano|strings|brass|organ|chimes"}` and begin with `"Listen to this..."`.
          * Leave `"media": null` on all other clues.
        - If a category is wordplay or letter-constrained (e.g. "\"PER\"-FECT WORDS", "BEFORE & AFTER", "4-LETTER WORDS"), include a crisp "subtitle" explaining the rule for the host to announce during category intros (e.g. "Each correct response contains the letters P, E, R."). Otherwise omit "subtitle" or set it to null.
        Return ONLY valid JSON:
        {
        \(titleMetaFields)
          "categories": [
            {
              "title": "CLEVER CATEGORY TITLE",
              "subtitle": null,
              "clues": [
                {"bankId": "<id or null>", "value": \(values[0]), "prompt": "<optional polished clue>", "answer": "<only if bankId is null>", "acceptableAnswers": [], "media": null}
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
                                media: Self.sanitizeGeneratedMedia(g.media)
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
                                media: Self.sanitizeGeneratedMedia(g.media)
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
            return TriviaCategory(title: upperTitle, subtitle: cat.subtitle, clues: builtClues)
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
            boardDescription: payload.boardDescription
        )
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
        trulyRandom: Bool,
        difficulty: String,
        extraInstructions: String,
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
            avoidCategoryTitles: [],
            config: config
        )

        let singleTitles = singleCategories.map(\.title)
        let singleAnswers = singleCategories.flatMap(\.clues).map(\.answer)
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
            config: config
        )

        let allTitles = singleTitles + doubleCategories.map(\.title)
        let allAnswers = singleAnswers + doubleCategories.flatMap(\.clues).map(\.answer)
        onProgress("Writing Final Peril & placing Daily Doubles...")

        let finalMeta = try await generateFinal(
            theme: trulyRandom ? "Eclectic General Trivia" : theme,
            difficulty: difficulty,
            extraInstructions: extraInstructions,
            avoidCategoryTitles: allTitles,
            avoidAnswers: allAnswers,
            config: config
        )

        placeDailyDoubles(in: &singleCategories, count: 1)
        placeDailyDoubles(in: &doubleCategories, count: 2)

        return GameBoard(
            title: finalMeta.title?.isEmpty == false ? finalMeta.title! : (trulyRandom ? "Random Mix Peril" : "\(theme) Peril"),
            description: finalMeta.description?.isEmpty == false ? finalMeta.description! : "AI-crafted \(difficulty) board.",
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
        trulyRandom: Bool,
        difficulty: String,
        extraInstructions: String,
        archetypes: [CategoryArchetype] = [],
        avoidCategoryTitles: [String] = [],
        avoidAnswers: [String] = [],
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
        Return ONLY valid JSON matching:
        {
          "categories": [
            {
              "title": "CATEGORY TITLE",
              "subtitle": null,
              "clues": [
                {"value": \(values[0]), "prompt": "...", "answer": "...", "acceptableAnswers": ["..."], "media": null}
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
                        media: Self.sanitizeGeneratedMedia(c.media)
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

        let systemPrompt = """
        You are the quality editor for "Peril!", a Jeopardy-style trivia show.
        Each clue listed below accidentally gives away its own answer inside the clue prompt or category title.
        Fix each item cleanly:
        - Either rewrite the declarative "prompt" so it contains ZERO words from "answer", OR replace the clue with a fresh factual clue & unique answer that fits the category without appearing in the category title or prompt.
        - If the category title itself spoils an answer, you may also provide a cleaner, spoiler-free ALL-CAPS "newCategoryTitle" (or null if the existing title is fine after replacing the clue).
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
        difficulty: String,
        extraInstructions: String,
        avoidCategoryTitles: [String] = [],
        avoidAnswers: [String] = [],
        config: LLMConfig
    ) async throws -> (title: String?, description: String?, finalClue: FinalClue) {
        let systemPrompt = """
        Write a memorable Final Peril clue plus a catchy 2-5 word show title and crisp, playful 1-sentence TV-guide episode description (highlighting a few of tonight's categories—no clue counts or AI clichés).
        The Final Peril clue MUST clearly fit the episode's theme, be challenging and clever, and have an unmistakable, iconic single answer that was NOT already used earlier in the game.
        CRITICAL: NEVER include the Final Peril answer (or any distinctive word/surname from it) inside the Final Peril "category" OR inside its "prompt"!
        Return ONLY valid JSON:
        {
          "title": "Catchy Episode Title",
          "description": "Playful 1-sentence episode preview",
          "finalClue": {
            "category": "ALL CAPS CATEGORY",
            "prompt": "Clue statement...",
            "answer": "Canonical answer",
            "acceptableAnswers": ["alt1"]
          }
        }
        """

        let avoidLine = avoidCategoryTitles.isEmpty ? "" : "\nTonight's 12 Single & Double Peril Categories (use a fresh Final Peril category distinct from these, and reference a few in the show title/description): \(avoidCategoryTitles.joined(separator: ", "))"
        let avoidAnsLine = avoidAnswers.isEmpty ? "" : "\nDo NOT reuse any of these earlier answers: \(avoidAnswers.joined(separator: ", "))"
        let userPrompt = "Theme: \(theme)\nDifficulty: \(difficulty)\n\(extraInstructions)\(avoidLine)\(avoidAnsLine)"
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
        // Guardrail: if Final Peril accidentally leaked its own answer into its category or prompt, repair once!
        if OpenTriviaService.containsAnswerLeak(answer: fc.answer, in: fc.prompt)
            || OpenTriviaService.containsAnswerLeak(answer: fc.answer, in: fc.category, isCategoryTitle: true) {
            let tempCat = [TriviaCategory(title: fc.category.uppercased(), clues: [Clue(value: 1000, prompt: fc.prompt, answer: fc.answer)])]
            let repaired = await repairAnyAnswerLeaks(in: tempCat, avoidAnswers: avoidAnswers, config: config)
            if let fixedCat = repaired.first, let fixedClue = fixedCat.clues.first {
                fc.category = fixedCat.title
                fc.prompt = fixedClue.prompt
                fc.answer = fixedClue.answer
            }
        }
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
