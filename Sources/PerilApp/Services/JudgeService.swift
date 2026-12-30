import Foundation

public struct JudgeMatchContext: Sendable, Equatable {
    public let canRebound: Bool
    public let allowBeMoreSpecific: Bool
    public let allowCutoffRetry: Bool
    public let takesLeadIfCorrect: Bool
    public let exitsNegativesIfCorrect: Bool
    public let projectedScoreIfCorrect: Int
    public let currentStreak: Int
    public let completesCategory: Bool
    /// Compact live scoreboard & round progress summary so the host knows the exact match state.
    public let scoreboardSummary: String
    /// Curated, non-repeating full-game story beats (e.g. back-and-forth duel, category specialist vs.
    /// weaker categories, category sweep, lead-change seesaw, first points on the board).
    public let narrativeBeats: [String]
    /// Optional pre-authored, factually verified trivia tidbit from the smart Board Writer model.
    public let clueTidbit: String?
    /// Optional pre-authored templated confirmation line for this clue (`{player}`).
    public let clueCorrectLine: String?
    /// Optional pre-authored triple-stumper / final reveal line for this clue.
    public let clueNoWinnerLine: String?
    /// Optional short dry broadcast quip for this category from the smart Board Writer model.
    public let categoryHostQuip: String?
    /// Optional ready-to-speak full-game narrative line (e.g. duel, category specialist, sweep)
    /// so unambiguous exact matches can deliver live commentary in <1ms with zero LLM calls.
    public let prewrittenNarrativeLine: String?
    /// Structured full-game narrative motif + template variables for board-bundled dialogue rendering.
    public let narrativeMotif: NarrativeMotifEvent?
    /// Full board-bundled smart-model dialogue script (pools + narrative templates + intros).
    public let boardDialogueHelpers: BoardDialogueHelpers?
    /// True when the active board carries smart-model `BoardDialogueHelpers`, meaning clues without
    /// `clueTidbit` were deliberately left crisp and can skip live LLM calls on no-winner reveals.
    public let boardHasDialogueHelpers: Bool
    /// Rotating turn counter so consecutive clues cycle smoothly through the board's template pools.
    public let rotationSeed: Int
    public let leadRotationSeed: Int
    public let recentHostResponses: [String]

    public var hasDynamicMatchNote: Bool {
        takesLeadIfCorrect || exitsNegativesIfCorrect || currentStreak >= 2 || completesCategory || !narrativeBeats.isEmpty
    }

    public init(
        canRebound: Bool = true,
        allowBeMoreSpecific: Bool = true,
        allowCutoffRetry: Bool = false,
        takesLeadIfCorrect: Bool = false,
        exitsNegativesIfCorrect: Bool = false,
        projectedScoreIfCorrect: Int = 0,
        currentStreak: Int = 0,
        completesCategory: Bool = false,
        scoreboardSummary: String = "",
        narrativeBeats: [String] = [],
        clueTidbit: String? = nil,
        clueCorrectLine: String? = nil,
        clueNoWinnerLine: String? = nil,
        categoryHostQuip: String? = nil,
        prewrittenNarrativeLine: String? = nil,
        narrativeMotif: NarrativeMotifEvent? = nil,
        boardDialogueHelpers: BoardDialogueHelpers? = nil,
        boardHasDialogueHelpers: Bool = false,
        rotationSeed: Int = 0,
        leadRotationSeed: Int = 0,
        recentHostResponses: [String] = []
    ) {
        self.canRebound = canRebound
        self.allowBeMoreSpecific = allowBeMoreSpecific
        self.allowCutoffRetry = allowCutoffRetry
        self.takesLeadIfCorrect = takesLeadIfCorrect
        self.exitsNegativesIfCorrect = exitsNegativesIfCorrect
        self.projectedScoreIfCorrect = projectedScoreIfCorrect
        self.currentStreak = currentStreak
        self.completesCategory = completesCategory
        self.scoreboardSummary = scoreboardSummary
        self.narrativeBeats = narrativeBeats
        let cleanTidbit = clueTidbit?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clueTidbit = (cleanTidbit?.isEmpty == false) ? cleanTidbit : nil
        let cleanCorrect = clueCorrectLine?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clueCorrectLine = (cleanCorrect?.isEmpty == false) ? cleanCorrect : nil
        let cleanNoWinner = clueNoWinnerLine?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clueNoWinnerLine = (cleanNoWinner?.isEmpty == false) ? cleanNoWinner : nil
        let cleanQuip = categoryHostQuip?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.categoryHostQuip = (cleanQuip?.isEmpty == false) ? cleanQuip : nil
        let cleanNarrative = prewrittenNarrativeLine?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.prewrittenNarrativeLine = (cleanNarrative?.isEmpty == false) ? cleanNarrative : nil
        self.narrativeMotif = narrativeMotif
        self.boardDialogueHelpers = boardDialogueHelpers
        self.boardHasDialogueHelpers = boardHasDialogueHelpers || (boardDialogueHelpers != nil)
        self.rotationSeed = rotationSeed
        self.leadRotationSeed = leadRotationSeed
        self.recentHostResponses = recentHostResponses
    }
}

public final class JudgeService: Sendable {
    private let llmClient: LLMClient
    private let cache: GenerativeCache

    public init(llmClient: LLMClient = LLMClient(), cache: GenerativeCache = .shared) {
        self.llmClient = llmClient
        self.cache = cache
    }

    private struct LLMJudgePayload: Codable {
        let transcript: String?
        let verdict: String
        let confidence: Double?
        let host_response: String?
        let reasoning: String?
    }

    private struct HostLinePayload: Codable {
        let line: String
    }

    public struct NamePronunciationResolution: Sendable, Equatable {
        public let spokenName: String
        public let heardText: String?

        public init(spokenName: String, heardText: String?) {
            self.spokenName = spokenName
            self.heardText = heardText
        }
    }

    private struct NamePronunciationPayload: Codable {
        let heard: String?
        let phonetic: String?
    }

    /// Cleans a spoken pronunciation cue or phonetic respelling (e.g. `"It's pronounced Shuh-vawn."` -> `"Shuh-vawn"`).
    public static func cleanPhoneticRespelling(_ raw: String, fallback: String) -> String {
        var text = raw
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let prefixPatterns = [
            #"^(?:actually\s+)?(?:it'?s\s+)?(?:pronounced|pronounce\s+it|said|spelled|sounds)\s+(?:like\s+|as\s+)?"#,
            #"^(?:my\s+name\s+is|call\s+me|say\s+it\s+like|say\s+it|it\s+is)\s+"#
        ]
        for pattern in prefixPatterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Strip trailing rhyme explanations if no LLM rewrote it (e.g. "Shuh-vawn, rhymes with dawn" -> "Shuh-vawn")
        if let rhymeRange = text.range(of: #",?\s*(?:it\s+)?rhymes?\s+with\b.*$"#, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(rhymeRange)
        }

        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”.,!?;:() "))
        let filtered = String(text.filter { $0.isLetter || $0 == " " || $0 == "-" || $0 == "'" })
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let capped = String(filtered.prefix(36)).trimmingCharacters(in: .whitespacesAndNewlines)
        return capped.isEmpty ? fallback : capped
    }

    /// Converts a player's verbal pronunciation clip (e.g. saying their name aloud or explaining "pronounced Shuh-vawn, rhymes with dawn")
    /// into a clean English phonetic respelling that works across Kokoro, ElevenLabs, OpenAI Audio, and macOS Speech.
    public func resolveNamePronunciation(
        displayName: String,
        audioData: Data?,
        mimeType: String,
        transcriptHint: String?,
        sttService: STTService,
        sttConfig: STTConfig,
        llmConfig: LLMConfig?
    ) async -> NamePronunciationResolution {
        let cleanDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = cleanDisplay.isEmpty ? "Player" : cleanDisplay

        // Path A: Direct multimodal audio LLM (Gemini or Baseten audio) hears the exact vowels & stress directly!
        if let audioData, !audioData.isEmpty,
           let config = llmConfig, config.isConfigured,
           config.supportsDirectAudioJudging {
            let systemPrompt = """
            You are a pronunciation coach for a television quiz-show host's text-to-speech engine.
            Listen carefully to how the contestant pronounces their name ("\(fallback)").
            They may simply say their name aloud OR explain it (e.g., "It's pronounced Shuh-vawn, rhymes with dawn").
            Return ONLY valid JSON: {"heard": "<short transcript of what they said>", "phonetic": "<simple English phonetic respelling>"}.
            Rules for "phonetic":
            - Use plain English spelling/syllables with optional hyphens (e.g., "Shuh-vawn" for Siobhan, "Neeve" for Niamh, "Wah-keen" for Joaquin, "Win" for Nguyen).
            - NEVER use IPA symbols, brackets, slashes, or explanations — ONLY the speakable phonetic name (1-4 words max).
            """
            if let jsonStr = try? await llmClient.completeAudioJSON(
                systemPrompt: systemPrompt,
                userPrompt: "Written name: \(fallback). Listen to the attached audio and return the best English TTS phonetic respelling.",
                audioData: audioData,
                mimeType: mimeType,
                config: config,
                temperature: 0.1,
                maxTokens: 120
            ),
               let data = jsonStr.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(NamePronunciationPayload.self, from: data),
               let phonetic = parsed.phonetic,
               !phonetic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let cleaned = Self.cleanPhoneticRespelling(phonetic, fallback: fallback)
                return NamePronunciationResolution(
                    spokenName: cleaned,
                    heardText: parsed.heard?.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }

        // Path B: Transcribe WITHOUT biasing STT toward `displayName` so STT writes down what it actually heard phonetically!
        var heard = transcriptHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let audioData, !audioData.isEmpty {
            if let sttText = try? await sttService.transcribe(
                audioData: audioData,
                mimeType: mimeType,
                hintPhrases: [],
                config: sttConfig
            ), !sttText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                heard = sttText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        guard !heard.isEmpty else {
            return NamePronunciationResolution(spokenName: fallback, heardText: nil)
        }
        let finalHeard = heard

        // Refine spoken cue (e.g. "rhymes with dawn", "like yawn with a J", or phonetic STT) via LLM if available
        if let config = llmConfig, config.isConfigured {
            let systemPrompt = """
            You are a pronunciation coach for a text-to-speech engine.
            A contestant's written name is "\(fallback)".
            Their voice input about how to pronounce their name transcribed as: "\(finalHeard)".
            Return ONLY valid JSON: {"phonetic": "<simple English phonetic respelling>"}.
            Rules:
            - Output ONLY a plain English phonetic respelling (letters, spaces, hyphens — NO IPA symbols, NO explanations, 1-4 words max) that a standard English TTS voice will pronounce accurately.
            - If they gave a rhyme or cue (e.g. "rhymes with dawn", "like Sean", "soft G"), apply it accurately.
            """
            let work: @Sendable () async -> String? = { [llmClient] in
                if let jsonStr = try? await llmClient.completeJSON(
                    systemPrompt: systemPrompt,
                    userPrompt: "Written name: \(fallback)\nSpoken cue: \(finalHeard)",
                    config: config,
                    temperature: 0.1,
                    maxTokens: 90
                ),
                   let data = jsonStr.data(using: .utf8),
                   let parsed = try? JSONDecoder().decode(NamePronunciationPayload.self, from: data),
                   let phonetic = parsed.phonetic,
                   !phonetic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return Self.cleanPhoneticRespelling(phonetic, fallback: fallback)
                }
                return nil
            }
            let resolved: String?
            if config.provider.isLocal {
                resolved = await Self.withLatencyBudget(seconds: 6.0, fallback: nil, operation: work)
            } else {
                resolved = await work()
            }
            if let resolved, !resolved.isEmpty {
                return NamePronunciationResolution(spokenName: resolved, heardText: finalHeard)
            }
        }

        return NamePronunciationResolution(
            spokenName: Self.cleanPhoneticRespelling(finalHeard, fallback: fallback),
            heardText: finalHeard
        )
    }

    // MARK: - Local Model Pre-Warming & Latency Budget Helper

    @discardableResult
    public func warmUpLocalModel(config: LLMConfig) async -> Bool {
        await llmClient.warmUpLocalModel(config: config)
    }

    /// Runs `operation` with a hard wall-clock budget, returning `fallback` immediately if the budget expires.
    private static func withLatencyBudget<T: Sendable>(
        seconds: Double,
        fallback: T,
        operation: @escaping @Sendable () async -> T
    ) async -> T {
        await withTaskGroup(of: T.self) { group in
            group.addTask {
                await operation()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, seconds) * 1_000_000_000))
                return fallback
            }
            let first = await group.next() ?? fallback
            group.cancelAll()
            return first
        }
    }

    // MARK: - Host Persona Self-Introduction & No-Winner Tidbit Reveals (Lazily Cached!)

    public static func buildHostIntroPrompt(
        hostProfile: HostProfile,
        boardTitle: String,
        playerNames: [String],
        contestantsAlreadyIntroduced: Bool = false
    ) -> String {
        let cleanNames = playerNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let rosterRule: String
        if contestantsAlreadyIntroduced {
            if cleanNames.count == 1 {
                rosterRule = "The announcer just introduced our solo contestant (\(cleanNames[0])) with their career bio. Give a crisp, warm handoff (e.g. 'Thank you!'), introduce yourself, welcome them to Peril, and cue tonight's categories — do NOT repeat their career or say 'contestants' plural."
            } else if cleanNames.count >= 2 {
                rosterRule = "The announcer just introduced tonight's \(cleanNames.count) contestants with their career bios. Give a crisp, warm handoff (e.g. 'Thank you!'), introduce yourself, welcome everyone (plural) to Peril, and cue tonight's categories — do NOT re-list all their jobs."
            } else {
                rosterRule = "The announcer just introduced tonight's players. Introduce yourself warmly and cue tonight's categories."
            }
        } else if cleanNames.count == 1 {
            rosterRule = "Tonight there is 1 solo contestant: \(cleanNames[0]). You may welcome them by name, and do NOT say 'contestants' plural."
        } else if cleanNames.count >= 2 {
            let formattedNames: String
            if cleanNames.count == 2 {
                formattedNames = "\(cleanNames[0]) and \(cleanNames[1])"
            } else {
                formattedNames = cleanNames.dropLast().joined(separator: ", ") + ", and " + cleanNames.last!
            }
            rosterRule = "Tonight there are \(cleanNames.count) contestants competing: \(formattedNames). Address them as a group (plural) — NEVER say 'lone contestant', 'solo challenger', or singular 'contestant'."
        } else {
            rosterRule = "Do NOT mention a specific number of contestants and NEVER say 'lone contestant' or 'solo player' — welcome everyone generally."
        }

        return """
        \(hostProfile.effectivePersonaInstructions)

        Task: Write a crisp, charming opening self-introduction (1-2 short sentences, 14-28 words max) introducing yourself by name (\(hostProfile.name)), welcoming players to Peril (tonight's board: "\(boardTitle)"), and handing off to the category reveal (e.g. "Let's take a look at tonight's categories.").
        CRITICAL: NEVER name, list, guess, or invent any specific category titles or trivia topics in this intro — the real board categories will be revealed and read aloud immediately after you finish speaking.
        \(rosterRule)
        Always keep the poise of a classic Jeopardy host while staying unmistakably in character. Avoid generic AI filler ("delve", "tapestry", "buckle up", "fantastic", "journey").
        Return ONLY valid JSON: {"line": "..."}
        """
    }

    public func generateHostIntro(
        hostProfile: HostProfile,
        boardTitle: String,
        playerNames: [String] = [],
        contestantsAlreadyIntroduced: Bool = false,
        prewrittenIntro: String? = nil,
        boardDialogueHelpers: BoardDialogueHelpers? = nil,
        judgeOnlyMode: Bool = false,
        llmConfig: LLMConfig?,
        maxWaitSeconds: Double? = nil
    ) async -> String {
        guard hostProfile.introEnabled else {
            return "Welcome to Peril! Here are our categories."
        }
        // Zero-LLM fast-path: if the smart Board Writer pre-authored a crisp opening welcome in this
        // host persona (or Judge-Only Mode is active), speak it immediately with zero live LLM latency!
        let personaAllowsPrewritten = hostProfile.usesStandardBroadcastStyle
            || (boardDialogueHelpers?.matchesPersona(hostProfile) == true)
        if personaAllowsPrewritten,
           let pre = (prewrittenIntro ?? boardDialogueHelpers?.openingIntro)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pre.isEmpty {
            let punctuated = (pre.hasSuffix(".") || pre.hasSuffix("!") || pre.hasSuffix("?")) ? pre : "\(pre)."
            return contestantsAlreadyIntroduced ? "Thank you! \(punctuated)" : punctuated
        }
        let fallback = hostProfile.fallbackIntro(boardTitle: boardTitle)
        if judgeOnlyMode {
            return contestantsAlreadyIntroduced ? "Thank you! \(fallback)" : fallback
        }
        guard let config = llmConfig, config.isConfigured else {
            return fallback
        }

        let rosterKey = playerNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
            .sorted()
            .joined(separator: ",")
        let rollCallFlag = contestantsAlreadyIntroduced ? "1" : "0"
        let cacheKey = "intro_v3|\(config.provider.rawValue)|\(config.model)|\(hostProfile.cacheSignature)|\(boardTitle.lowercased())|roster:\(rosterKey)|rc:\(rollCallFlag)"
        if let cached = cache.lookupHostLine(rawKey: cacheKey) {
            return cached
        }

        let systemPrompt = Self.buildHostIntroPrompt(
            hostProfile: hostProfile,
            boardTitle: boardTitle,
            playerNames: playerNames,
            contestantsAlreadyIntroduced: contestantsAlreadyIntroduced
        )

        let work: @Sendable () async -> String = { [llmClient, cache] in
            if let jsonStr = try? await llmClient.completeJSON(
                systemPrompt: systemPrompt,
                userPrompt: "Introduce yourself and kick off Single Peril without naming any categories.",
                config: config,
                temperature: 0.65,
                maxTokens: 160
            ),
               let data = jsonStr.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(HostLinePayload.self, from: data),
               !parsed.line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let clean = parsed.line.trimmingCharacters(in: .whitespacesAndNewlines)
                cache.storeHostLine(rawKey: cacheKey, line: clean)
                return clean
            }
            return fallback
        }

        if let budget = maxWaitSeconds {
            return await Self.withLatencyBudget(seconds: budget, fallback: fallback, operation: work)
        }
        return await work()
    }

    /// Generates an authentic Jeopardy-style reveal when nobody rings in.
    /// Zero-LLM fast-path: when `judgeOnlyMode` is enabled OR the board carries smart-model dialogue helpers
    /// matching the host persona, renders immediately in 0ms from the board's bundled script with ZERO live LLM call!
    public func generateNoWinnerReveal(
        category: String,
        cluePrompt: String,
        expectedAnswer: String,
        hostProfile: HostProfile,
        clueTidbit: String? = nil,
        clueNoWinnerLine: String? = nil,
        boardDialogueHelpers: BoardDialogueHelpers? = nil,
        boardHasDialogueHelpers: Bool = false,
        judgeOnlyMode: Bool = false,
        rotationSeed: Int = 0,
        recentHostResponses: [String] = [],
        llmConfig: LLMConfig?
    ) async -> String {
        let cleanTidbit = clueTidbit?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTidbit = (cleanTidbit?.isEmpty == false)
        let hasCustomReveal = (clueNoWinnerLine?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        let hasHelpers = boardHasDialogueHelpers || (boardDialogueHelpers != nil)

        if judgeOnlyMode || (hostProfile.usesStandardBroadcastStyle && (hasTidbit || hasCustomReveal || hasHelpers)) {
            return DialogueTemplateRenderer.resolveNoWinnerReveal(
                expectedAnswer: expectedAnswer,
                clueNoWinnerLine: clueNoWinnerLine,
                clueTidbit: cleanTidbit,
                boardHelpers: boardDialogueHelpers,
                hostProfile: hostProfile,
                rotationSeed: rotationSeed,
                recentHostResponses: recentHostResponses
            )
        }

        let fallback = DialogueTemplateRenderer.resolveNoWinnerReveal(
            expectedAnswer: expectedAnswer,
            clueNoWinnerLine: clueNoWinnerLine,
            clueTidbit: cleanTidbit,
            boardHelpers: boardDialogueHelpers,
            hostProfile: hostProfile,
            rotationSeed: rotationSeed,
            recentHostResponses: recentHostResponses
        )

        guard let config = llmConfig, config.isConfigured else {
            return fallback
        }

        let tidbitSig = hasTidbit ? (cleanTidbit ?? "") : "none"
        let cacheKey = "reveal_v3|\(config.provider.rawValue)|\(config.model)|\(hostProfile.cacheSignature)|\(cluePrompt.lowercased())|\(expectedAnswer.lowercased())|tid:\(tidbitSig)"
        if let cached = cache.lookupHostLine(rawKey: cacheKey) {
            return DialogueTemplateRenderer.repeatsOpening(cached, in: recentHostResponses) ? fallback : cached
        }

        let rhymeNote = hostProfile.preset == .rhyming
            ? " Phrase it as a crisp rhyming couplet (10-20 words)."
            : " Keep it brisk and spoken-word natural (5-20 words, 1-2 short sentences)."

        let tidbitGuidance: String
        if let tidbit = cleanTidbit, !tidbit.isEmpty {
            tidbitGuidance = "A show writer already verified this brief tidbit for this clue: \"\(tidbit)\". Weave it in smoothly right after revealing \"\(expectedAnswer)\" — do NOT invent extra facts beyond it."
        } else {
            tidbitGuidance = "ONLY attach a brief extra trivia tidbit if there is a genuinely surprising, little-known, or memorable nugget about the answer — do NOT pad routine clues with obvious textbook filler. Most of the time, simply give the answer cleanly and move on."
        }

        let systemPrompt = """
        \(hostProfile.effectivePersonaInstructions)

        Task: Nobody rang in on this clue. Reveal the canonical answer ("\(expectedAnswer)") cleanly and briskly (e.g. "We were looking for \(expectedAnswer).").
        \(tidbitGuidance)
        Use a different opening from these recent ones: \(recentHostResponses.map(DialogueTemplateRenderer.openingWords).joined(separator: ", ")).\(rhymeNote)
        Never use AI clichés ("delve", "tapestry", "fascinating", "journey", "indeed").
        Return ONLY valid JSON: {"line": "..."}
        """

        let userPrompt = "Category: \(category)\nClue: \(cluePrompt)\nAnswer: \(expectedAnswer)"
        let work: @Sendable () async -> String = { [llmClient, cache] in
            if let jsonStr = try? await llmClient.completeJSON(
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                config: config,
                temperature: 0.45,
                maxTokens: 150
            ),
               let data = jsonStr.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(HostLinePayload.self, from: data),
               !parsed.line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let clean = parsed.line.trimmingCharacters(in: .whitespacesAndNewlines)
                cache.storeHostLine(rawKey: cacheKey, line: clean)
                return clean
            }
            return fallback
        }
        // Keep no-winner reveals snappy so a cold/busy LLM never introduces awkward dead air or hangs the board
        let budgetSeconds = config.provider.isLocal ? 2.0 : 4.5
        return await Self.withLatencyBudget(seconds: budgetSeconds, fallback: fallback, operation: work)
    }

    public static func appendDialogueHelper(_ helper: String, to line: String) -> String {
        let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
        var trimmedHelper = helper.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHelper.isEmpty else { return trimmedLine }
        if !trimmedHelper.hasSuffix(".") && !trimmedHelper.hasSuffix("!") && !trimmedHelper.hasSuffix("?") {
            trimmedHelper += "."
        }
        if trimmedLine.hasSuffix(".") || trimmedLine.hasSuffix("!") || trimmedLine.hasSuffix("?") {
            return "\(trimmedLine) \(trimmedHelper)"
        }
        return "\(trimmedLine) — \(trimmedHelper)"
    }

    // MARK: - Single-Shot Multimodal Audio Judging (Gemini Ultra-Fast Path!)

    /// Transcribes AND judges a contestant's spoken WAV audio in ONE single Gemini API call,
    /// eliminating an entire network round-trip (~1.2-2.0s faster!) while delivering authentic Jeopardy tidbits & rulings.
    public func evaluateAudioDirectlyWithGemini(
        category: String,
        cluePrompt: String,
        expectedAnswer: String,
        acceptableAnswers: [String],
        playerName: String,
        audioData: Data,
        mimeType: String,
        round: RoundKind,
        strictness: QuestionStrictness,
        playerAlreadyUsedWarning: Bool,
        hostProfile: HostProfile = HostProfile(),
        matchContext: JudgeMatchContext = JudgeMatchContext(),
        judgeOnlyMode: Bool = false,
        config: LLMConfig
    ) async throws -> JudgeResult {
        return try await APICostTracking.track(.judging, title: "Spoken answer ruling") {
            let phrasingRule = buildPhrasingRule(
                round: round,
                strictness: strictness,
                playerAlreadyUsedWarning: playerAlreadyUsedWarning
            )
            let alts = acceptableAnswers.isEmpty ? "None" : acceptableAnswers.joined(separator: ", ")

            let systemPrompt: String
            let userPrompt: String
            let temperature: Double
            let maxTokens: Int
            if judgeOnlyMode {
                systemPrompt = buildJudgeOnlySystemPrompt(
                    phrasingRule: phrasingRule,
                    matchContext: matchContext,
                    includeTranscriptField: true
                )
                userPrompt = """
                Round: \(round.displayTitle) | Cat: \(category)
                Clue: \(cluePrompt)
                Answer: \(expectedAnswer) | Alts: \(alts)
                Listen to the attached audio carefully. Ignore studio chimes/beeps—transcribe ONLY what the player spoke in "transcript" (empty string if no speech), and output the verdict JSON only.
                """
                temperature = 0.0
                maxTokens = 120
            } else {
                systemPrompt = buildJudgeSystemPrompt(
                    hostProfile: hostProfile,
                    phrasingRule: phrasingRule,
                    matchContext: matchContext,
                    includeTranscriptField: true
                )
                let matchNote = buildMatchNote(matchContext: matchContext, playerName: playerName)
                userPrompt = """
                Round: \(round.displayTitle) | Cat: \(category)
                Clue: \(cluePrompt)
                Answer: \(expectedAnswer) | Alts: \(alts)
                Player: \(playerName)\(matchNote)
                Listen to the attached audio carefully. Ignore any chimes, beeps, buzzers, or studio sound effects—transcribe ONLY what the human player \(playerName) spoke in "transcript" (empty string if no speech), and judge it. Pay close attention to short proper nouns, names, and words phonetically close to the expected answer (for example, do not mishear a short name like "Toto" as a common word like "talking" when the audio acoustically matches the name—but never fabricate the answer if they clearly said something unrelated).
                """
                temperature = 0.30
                maxTokens = 260
            }

            let jsonStr = try await llmClient.completeAudioJSON(
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                audioData: audioData,
                mimeType: mimeType,
                config: config,
                temperature: temperature,
                maxTokens: maxTokens
            )

            guard let data = jsonStr.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(LLMJudgePayload.self, from: data) else {
                throw LLMError.invalidResponse("Could not decode multimodal judge JSON: \(jsonStr.prefix(160))")
            }

            let transcript = decoded.transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let result = buildResult(
                from: decoded,
                playerName: playerName,
                expectedAnswer: expectedAnswer,
                categoryTitle: category,
                transcript: transcript,
                hostProfile: hostProfile,
                matchContext: matchContext,
                judgeOnlyMode: judgeOnlyMode
            )
            if !transcript.isEmpty && result.verdict != .needsMoreSpecific && result.verdict != .cutOff && !matchContext.hasDynamicMatchNote {
                let cacheKey = cache.judgeKey(
                    provider: config.provider,
                    model: config.model,
                    cluePrompt: cluePrompt,
                    expectedAnswer: expectedAnswer,
                    acceptableAnswers: acceptableAnswers,
                    playerTranscript: transcript,
                    round: round,
                    strictness: strictness,
                    playerAlreadyUsedWarning: playerAlreadyUsedWarning,
                    hostSignature: "v3|\(hostProfile.cacheSignature)|reb:\(matchContext.canRebound)|tid:\(matchContext.clueTidbit ?? "")"
                )
                cache.storeJudge(key: cacheKey, result: result, playerName: playerName)
            }
            return result
        }
    }

    // MARK: - Text Transcript Judging (with Lazy Cache & Offline Fallback)

    public func evaluateAnswer(
        category: String,
        cluePrompt: String,
        expectedAnswer: String,
        acceptableAnswers: [String],
        playerName: String,
        playerTranscript: String,
        round: RoundKind,
        strictness: QuestionStrictness,
        playerAlreadyUsedWarning: Bool,
        hostProfile: HostProfile = HostProfile(),
        matchContext: JudgeMatchContext = JudgeMatchContext(),
        fastExactMatchEnabled: Bool = false,
        judgeOnlyMode: Bool = false,
        llmConfig: LLMConfig?
    ) async -> JudgeResult {
        return await APICostTracking.track(.judging, title: round == .final ? "Final Peril ruling" : "Answer ruling") {
            let trimmed = playerTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                let line: String
                if judgeOnlyMode {
                    line = DialogueTemplateRenderer.resolveHostResponse(
                        verdict: .incorrect,
                        playerName: playerName,
                        expectedAnswer: expectedAnswer,
                        categoryTitle: category,
                        hostProfile: hostProfile,
                        matchContext: matchContext,
                        rotationSeed: matchContext.rotationSeed
                    )
                } else {
                    var fallbackLine = hostProfile.fallbackIncorrectLine(playerName: playerName)
                    if !matchContext.canRebound && hostProfile.usesStandardBroadcastStyle {
                        fallbackLine = Self.appendDialogueHelper("We were looking for \(expectedAnswer).", to: fallbackLine)
                        if let tidbit = matchContext.clueTidbit, !tidbit.isEmpty {
                            fallbackLine = Self.appendDialogueHelper(tidbit, to: fallbackLine)
                        }
                    }
                    line = fallbackLine
                }
                return JudgeResult(
                    verdict: .incorrect,
                    confidence: 1.0,
                    hostResponse: line,
                    reasoning: "Empty response.",
                    transcript: "",
                    usedFallback: true
                )
            }

            // Tier-1 <1ms zero-LLM fast-path: resolves unambiguous exact matches instantaneously using
            // bundled smart-model templates, verified tidbits/quips, and live narrative beats!
            let hasLiveLLM = (llmConfig?.isConfigured == true)
            let canUsePrewrittenExactPath = judgeOnlyMode
                || (llmConfig == nil || llmConfig?.isConfigured == false || llmConfig?.provider.isLocal == true || hostProfile.usesStandardBroadcastStyle)
            let hasUnwrittenNarrativeForLiveLLM = !judgeOnlyMode
                && hasLiveLLM
                && !matchContext.narrativeBeats.isEmpty
                && !(hostProfile.usesStandardBroadcastStyle && matchContext.prewrittenNarrativeLine != nil)
            if canUsePrewrittenExactPath,
               fastExactMatchEnabled,
               !hasUnwrittenNarrativeForLiveLLM,
               let instant = tryInstantExactMatch(
                    category: category,
                    expectedAnswer: expectedAnswer,
                    acceptableAnswers: acceptableAnswers,
                    playerName: playerName,
                    playerTranscript: trimmed,
                    round: round,
                    strictness: strictness,
                    playerAlreadyUsedWarning: playerAlreadyUsedWarning,
                    hostProfile: hostProfile,
                    matchContext: matchContext,
                    judgeOnlyMode: judgeOnlyMode
               ) {
                return instant
            }

            if let config = llmConfig, config.isConfigured {
                do {
                    return try await evaluateWithLLM(
                        category: category,
                        cluePrompt: cluePrompt,
                        expectedAnswer: expectedAnswer,
                        acceptableAnswers: acceptableAnswers,
                        playerName: playerName,
                        playerTranscript: trimmed,
                        round: round,
                        strictness: strictness,
                        playerAlreadyUsedWarning: playerAlreadyUsedWarning,
                        hostProfile: hostProfile,
                        matchContext: matchContext,
                        judgeOnlyMode: judgeOnlyMode,
                        config: config
                    )
                } catch {
                    var fallback = evaluateLocally(
                        category: category,
                        expectedAnswer: expectedAnswer,
                        acceptableAnswers: acceptableAnswers,
                        playerName: playerName,
                        playerTranscript: trimmed,
                        round: round,
                        strictness: strictness,
                        playerAlreadyUsedWarning: playerAlreadyUsedWarning,
                        hostProfile: hostProfile,
                        matchContext: matchContext,
                        judgeOnlyMode: judgeOnlyMode
                    )
                    fallback.reasoning += " (LLM fallback due to: \(error.localizedDescription))"
                    return fallback
                }
            }

            return evaluateLocally(
                category: category,
                expectedAnswer: expectedAnswer,
                acceptableAnswers: acceptableAnswers,
                playerName: playerName,
                playerTranscript: trimmed,
                round: round,
                strictness: strictness,
                playerAlreadyUsedWarning: playerAlreadyUsedWarning,
                hostProfile: hostProfile,
                matchContext: matchContext,
                judgeOnlyMode: judgeOnlyMode
            )
        }
    }

    private func tryInstantExactMatch(
        category: String,
        expectedAnswer: String,
        acceptableAnswers: [String],
        playerName: String,
        playerTranscript: String,
        round: RoundKind,
        strictness: QuestionStrictness,
        playerAlreadyUsedWarning: Bool,
        hostProfile: HostProfile,
        matchContext: JudgeMatchContext,
        judgeOnlyMode: Bool
    ) -> JudgeResult? {
        let stripped = Self.normalizeAnswer(Self.stripQuestionPrefix(playerTranscript))
        let candidates = ([expectedAnswer] + acceptableAnswers).map(Self.normalizeAnswer).filter { !$0.isEmpty }
        guard !stripped.isEmpty, candidates.contains(stripped) else { return nil }

        let hasQ = Self.isInFormOfQuestion(playerTranscript)
        if hasQ || strictness == .relaxed {
            let line: String
            if judgeOnlyMode || matchContext.boardDialogueHelpers?.hasTemplatedDialoguePools == true || !matchContext.recentHostResponses.isEmpty {
                line = DialogueTemplateRenderer.resolveHostResponse(
                    verdict: .correct,
                    playerName: playerName,
                    expectedAnswer: expectedAnswer,
                    categoryTitle: category,
                    hostProfile: hostProfile,
                    matchContext: matchContext,
                    rotationSeed: matchContext.rotationSeed
                )
            } else {
                var built: String
                if matchContext.exitsNegativesIfCorrect {
                    built = hostProfile.fallbackOutOfNegativesLine(playerName: playerName, newScore: matchContext.projectedScoreIfCorrect)
                } else {
                    built = hostProfile.fallbackCorrectLine(playerName: playerName)
                    if let prewrittenBeat = matchContext.prewrittenNarrativeLine, !prewrittenBeat.isEmpty {
                        built = Self.appendDialogueHelper(prewrittenBeat, to: built)
                        if matchContext.completesCategory, let quip = matchContext.categoryHostQuip, !quip.isEmpty {
                            built = Self.appendDialogueHelper(quip, to: built)
                        }
                    } else if matchContext.takesLeadIfCorrect {
                        built = Self.appendDialogueHelper(
                            DialogueTemplateRenderer.leadChangeLine(playerName: playerName, seed: matchContext.leadRotationSeed),
                            to: built
                        )
                    } else if matchContext.currentStreak >= 2 {
                        built += " That's \(matchContext.currentStreak + 1) in a row!"
                    } else if matchContext.completesCategory {
                        if let quip = matchContext.categoryHostQuip, !quip.isEmpty {
                            built = Self.appendDialogueHelper(quip, to: built)
                        } else {
                            built += " That finishes off the category."
                        }
                    } else if let tidbit = matchContext.clueTidbit, !tidbit.isEmpty {
                        built = Self.appendDialogueHelper(tidbit, to: built)
                    }
                }
                line = built
            }
            return JudgeResult(
                verdict: .correct,
                confidence: 1.0,
                hostResponse: line,
                reasoning: "Instant exact match.",
                transcript: playerTranscript,
                usedFallback: false
            )
        } else if strictness == .authentic && round == .single && !playerAlreadyUsedWarning && (judgeOnlyMode || hostProfile.usesStandardBroadcastStyle) {
            let warnLine = DialogueTemplateRenderer.resolveHostResponse(
                verdict: .phrasingWarning,
                playerName: playerName,
                expectedAnswer: expectedAnswer,
                categoryTitle: category,
                hostProfile: hostProfile,
                matchContext: matchContext,
                rotationSeed: matchContext.rotationSeed
            )
            return JudgeResult(
                verdict: .phrasingWarning,
                confidence: 1.0,
                hostResponse: warnLine,
                reasoning: "Instant exact match (Single Peril phrasing reminder).",
                transcript: playerTranscript,
                usedFallback: false
            )
        }
        return nil
    }

    private func evaluateWithLLM(
        category: String,
        cluePrompt: String,
        expectedAnswer: String,
        acceptableAnswers: [String],
        playerName: String,
        playerTranscript: String,
        round: RoundKind,
        strictness: QuestionStrictness,
        playerAlreadyUsedWarning: Bool,
        hostProfile: HostProfile,
        matchContext: JudgeMatchContext,
        judgeOnlyMode: Bool,
        config: LLMConfig
    ) async throws -> JudgeResult {
        // Check persistent lazy cache first. In judgeOnlyMode, the verdict depends ONLY on the answer & rules
        // (never dynamic match state!), so we can reuse cached verdicts and dynamically re-render templated dialogue!
        let cacheSig = judgeOnlyMode
            ? "judge_only_v1|spec:\(matchContext.allowBeMoreSpecific)|cut:\(matchContext.allowCutoffRetry)"
            : "v3|\(hostProfile.cacheSignature)|reb:\(matchContext.canRebound)|tid:\(matchContext.clueTidbit ?? "")"
        let cacheKey = cache.judgeKey(
            provider: config.provider,
            model: config.model,
            cluePrompt: cluePrompt,
            expectedAnswer: expectedAnswer,
            acceptableAnswers: acceptableAnswers,
            playerTranscript: playerTranscript,
            round: round,
            strictness: strictness,
            playerAlreadyUsedWarning: playerAlreadyUsedWarning,
            hostSignature: cacheSig
        )
        if (judgeOnlyMode || !matchContext.hasDynamicMatchNote),
           var cached = cache.lookupJudge(key: cacheKey, playerName: playerName, transcript: playerTranscript) {
            if judgeOnlyMode || DialogueTemplateRenderer.repeatsOpening(cached.hostResponse, in: matchContext.recentHostResponses) {
                cached.hostResponse = DialogueTemplateRenderer.resolveHostResponse(
                    verdict: cached.verdict,
                    playerName: playerName,
                    expectedAnswer: expectedAnswer,
                    categoryTitle: category,
                    hostProfile: hostProfile,
                    matchContext: matchContext,
                    rotationSeed: matchContext.rotationSeed
                )
            }
            return cached
        }

        let phrasingRule = buildPhrasingRule(
            round: round,
            strictness: strictness,
            playerAlreadyUsedWarning: playerAlreadyUsedWarning
        )
        let alts = acceptableAnswers.isEmpty ? "None" : acceptableAnswers.joined(separator: ", ")

        let systemPrompt: String
        let userPrompt: String
        let temperature: Double
        let maxTokens: Int
        if judgeOnlyMode {
            systemPrompt = buildJudgeOnlySystemPrompt(
                phrasingRule: phrasingRule,
                matchContext: matchContext,
                includeTranscriptField: false
            )
            userPrompt = """
            Round: \(round.displayTitle) | Cat: \(category)
            Clue: \(cluePrompt)
            Answer: \(expectedAnswer) | Alts: \(alts)
            Player Said: "\(playerTranscript)"
            """
            temperature = 0.0
            maxTokens = 64
        } else {
            systemPrompt = buildJudgeSystemPrompt(
                hostProfile: hostProfile,
                phrasingRule: phrasingRule,
                matchContext: matchContext,
                includeTranscriptField: false
            )
            let matchNote = buildMatchNote(matchContext: matchContext, playerName: playerName)
            userPrompt = """
            Round: \(round.displayTitle) | Cat: \(category)
            Clue: \(cluePrompt)
            Answer: \(expectedAnswer) | Alts: \(alts)
            Player: \(playerName) | Said: "\(playerTranscript)"\(matchNote)
            """
            temperature = 0.32
            maxTokens = 230
        }

        let jsonStr = try await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            temperature: temperature,
            maxTokens: maxTokens
        )

        guard let data = jsonStr.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(LLMJudgePayload.self, from: data) else {
            throw LLMError.invalidResponse("Could not decode judge JSON: \(jsonStr.prefix(160))")
        }

        let result = buildResult(
            from: decoded,
            playerName: playerName,
            expectedAnswer: expectedAnswer,
            categoryTitle: category,
            transcript: playerTranscript,
            hostProfile: hostProfile,
            matchContext: matchContext,
            judgeOnlyMode: judgeOnlyMode
        )
        if result.verdict != .needsMoreSpecific && result.verdict != .cutOff && (judgeOnlyMode || !matchContext.hasDynamicMatchNote) {
            cache.storeJudge(key: cacheKey, result: result, playerName: playerName)
        }
        return result
    }

    func buildMatchNote(matchContext: JudgeMatchContext, playerName: String) -> String {
        var lines: [String] = []
        if !matchContext.scoreboardSummary.isEmpty {
            lines.append("Scoreboard: \(matchContext.scoreboardSummary)")
        }
        var parts: [String] = []
        if matchContext.exitsNegativesIfCorrect {
            if matchContext.projectedScoreIfCorrect == 0 {
                parts.append("IMPORTANT: \(playerName) was in the negative and gets OUT of the red (back to even at $0) if correct — celebrate them coming out of the negative!")
            } else {
                parts.append("IMPORTANT: \(playerName) was in the negative and gets OUT of the red (back in positive territory at $\(matchContext.projectedScoreIfCorrect)) if correct — celebrate them coming out of the negatives!")
            }
        }
        if matchContext.takesLeadIfCorrect { parts.append("takes lead if correct") }
        if matchContext.currentStreak >= 2 { parts.append("on a \(matchContext.currentStreak + 1)-clue streak if correct") }
        if matchContext.completesCategory { parts.append("this is the final clue of the category") }
        parts.append(contentsOf: matchContext.narrativeBeats)
        if !parts.isEmpty {
            lines.append("Match Context: \(parts.joined(separator: "; "))")
        }
        if let tidbit = matchContext.clueTidbit, !tidbit.isEmpty {
            lines.append("Verified Clue Tidbit (pre-written by show writer — weave in smoothly ONLY if correct or if no rebound remains; NEVER reveal when rebounds are open): \"\(tidbit)\"")
        }
        let hasCategoryMoment = matchContext.completesCategory || matchContext.narrativeBeats.contains(where: {
            let lower = $0.lowercased()
            return lower.contains("category") || lower.contains("sweep") || lower.contains("sweeping") || lower.contains("in \"")
        })
        if hasCategoryMoment, let quip = matchContext.categoryHostQuip, !quip.isEmpty {
            lines.append("Category Quip Helper (optional dry aside for this category): \"\(quip)\"")
        }
        return lines.isEmpty ? "" : "\n" + lines.joined(separator: "\n")
    }

    private func buildPhrasingRule(
        round: RoundKind,
        strictness: QuestionStrictness,
        playerAlreadyUsedWarning: Bool
    ) -> String {
        switch strictness {
        case .relaxed:
            return "Judge factual accuracy only; question phrasing not required."
        case .strict:
            return "ALWAYS require question phrasing ('What is/Who is/Where is...'). Missing phrasing = 'incorrect'."
        case .authentic:
            if round == .single && !playerAlreadyUsedWarning {
                return "Single Peril first reminder: if factually right WITHOUT question phrasing, return 'phrasing_warning' (counts as correct!) and remind them."
            } else {
                return "Question phrasing ('What is/Who is/Where is...') IS strictly required now; missing phrasing = 'incorrect'."
            }
        }
    }

    /// Ultra-compact Judge-Only system prompt for fast/small local models: zero host persona or
    /// dialogue generation — outputs ONLY `{"verdict": ..., "confidence": ...}` (~12 tokens!) so
    /// all spoken dialogue comes from the board's bundled smart-model templates.
    public func buildJudgeOnlySystemPrompt(
        phrasingRule: String,
        matchContext: JudgeMatchContext,
        includeTranscriptField: Bool
    ) -> String {
        let transcriptField = includeTranscriptField ? "\n  \"transcript\": \"verbatim words player spoke\"," : ""
        let specificityRule = matchContext.allowBeMoreSpecific
            ? "- Ambiguous but on the right track (e.g. 'Roosevelt' when Teddy vs. Franklin matters, or 'Carolina' instead of 'North Carolina'): return \"needs_more_specific\"."
            : "- Do NOT return \"needs_more_specific\"; rule definitively \"correct\" or \"incorrect\"."
        let cutoffRule = matchContext.allowCutoffRetry
            ? "- Clearly cut off mid-sentence/mid-word or bare starter ('What is...', 'Um...', silence/chime only): return \"cut_off\"."
            : "- Do NOT return \"cut_off\"."
        let verdictList = matchContext.allowCutoffRetry
            ? "\"correct\" | \"incorrect\" | \"phrasing_warning\" | \"needs_more_specific\" | \"cut_off\""
            : "\"correct\" | \"incorrect\" | \"phrasing_warning\" | \"needs_more_specific\""

        return """
        You are a strict, fast trivia judge. Do NOT write host commentary or explanations.
        Rules:
        - Tolerate minor speech-to-text slips/homophones; accept unambiguous surnames, standard synonyms, equivalent titles.
        - Phrasing: \(phrasingRule)
        \(specificityRule)
        \(cutoffRule)
        Return ONLY valid JSON:
        {\(transcriptField)
          "verdict": \(verdictList),
          "confidence": 0.95
        }
        """
    }

    func buildJudgeSystemPrompt(
        hostProfile: HostProfile,
        phrasingRule: String,
        matchContext: JudgeMatchContext,
        includeTranscriptField: Bool
    ) -> String {
        let transcriptField = includeTranscriptField ? "\n  \"transcript\": \"verbatim words player spoke\"," : ""
        let specificityRule = matchContext.allowBeMoreSpecific
            ? "- If the player is on the right track but ambiguous (e.g. 'Roosevelt' when Teddy vs. Franklin matters, 'Carolina' instead of 'North Carolina', or too broad a title), return verdict \"needs_more_specific\" and prompt them briskly ('Be more specific, <name>.')."
            : "- Do NOT return \"needs_more_specific\" (they already had a follow-up); rule definitively \"correct\" or \"incorrect\"."

        let cutoffRule = matchContext.allowCutoffRetry
            ? "- Premature mic cutoff rescue: if the recording or transcript clearly cut off the contestant mid-sentence or mid-word (for example: only a buzzer chime/cough/silence with no human speech, just a bare starter like 'What is...' / 'Who is the...' / 'Um...', or audio clipped right in the middle of a word before they finished answering), return verdict \"cut_off\" with a super brisk 3-6 word prompt ('Go ahead, <name>—finish that!') so we reopen their mic without docking points. Do NOT use \"cut_off\" for a complete wrong guess."
            : "- Do NOT return \"cut_off\"."

        let verdictList = matchContext.allowCutoffRetry
            ? "\"correct\" | \"incorrect\" | \"phrasing_warning\" | \"needs_more_specific\" | \"cut_off\""
            : "\"correct\" | \"incorrect\" | \"phrasing_warning\" | \"needs_more_specific\""

        let incorrectEtiquette = matchContext.canRebound
            ? "- When \"incorrect\", OTHER PLAYERS CAN STILL REBOUND BUZZ: NEVER reveal or hint at the canonical answer (and NEVER reveal any Verified Clue Tidbit!). Keep it crisp and immediate (e.g. 'No, sorry.' or a tiny non-spoiler aside like 'No, wrong Roosevelt—anyone else?')."
            : "- When \"incorrect\", NO ONE ELSE CAN BUZZ: smoothly reveal the canonical answer cleanly (e.g. 'No—we were looking for Mercury.'). If a Verified Clue Tidbit is provided, you may weave it in briskly; otherwise omit trivia filler on routine clues."

        let styleRule = hostProfile.preset == .rhyming
            ? "- Stay in character as \(hostProfile.name) AND ALWAYS reply as a crisp rhyming couplet (10-20 words total) while delivering the verdict (only weave in an extra tidbit when it's genuinely intriguing)."
            : "- Stay in character as \(hostProfile.name) with classic Jeopardy broadcast poise (like Alex Trebek or Ken Jennings). Default to super-brisk, natural 2-8 word rulings; only stretch up to ~20 words when you have a Verified Clue Tidbit, Category Quip Helper, or Match Context note."

        let correctMatchGuidance: String
        if matchContext.exitsNegativesIfCorrect {
            correctMatchGuidance = "AND because Match Context notes they are coming OUT of the negatives, explicitly comment on getting out of the red / back in the black (ONLY if verdict is \"correct\" or \"phrasing_warning\"; never invent streak numbers)."
        } else if matchContext.hasDynamicMatchNote {
            correctMatchGuidance = "AND you may weave ONE brief, natural broadcast observation (~4–10 words) referencing a matching Match Context story beat (or Category Quip Helper when provided) ONLY when it matches the actual verdict — never invent stats, streaks, or category counts not listed in Match Context."
        } else {
            correctMatchGuidance = "Do NOT mention or invent any streak count, 'in a row', category record, or score/lead change."
        }

        let tidbitPromptRule: String
        if matchContext.clueTidbit != nil {
            tidbitPromptRule = "A Verified Clue Tidbit was pre-written by the show writer: prefer weaving it naturally into your \"correct\" ruling (or non-rebound reveal) rather than inventing facts from memory."
        } else {
            tidbitPromptRule = "ONLY weave in a brief extra trivia tidbit (~1 in 4 clues) when there is a genuinely surprising, quirky, or little-known fact worth sharing (like \"Right—the only planet that rotates backward.\"); do NOT force a routine factoid, obvious date, or filler on every question!"
        }

        return """
        \(hostProfile.effectivePersonaInstructions)

        Judging rules:
        - Tolerate minor speech-to-text slips/homophones; accept unambiguous surnames, standard synonyms, equivalent titles.
        - Phrasing rule: \(phrasingRule)
        \(specificityRule)
        \(cutoffRule)

        Authentic Jeopardy host_response craft:
        \(styleRule)
        - Vary how you open and alternate short rulings with an observation when there's a real change in the match. Recent openings to avoid: \(matchContext.recentHostResponses.map(DialogueTemplateRenderer.openingWords).joined(separator: " / ")).
        - When "correct": usually just confirm briskly and naturally (e.g. "Yes.", "Correct.", "Right you are.", "Good—your board.", "That's it."). \(tidbitPromptRule) \(correctMatchGuidance) Never lecture or add fluff.
        \(incorrectEtiquette)
        - Avoid AI clichés ("delve", "tapestry", "stellar", "brilliant", "fantastic", "impressive", "absolutely", "nailed it", "spot on", "kudos", "indeed", "marvelous", "splendid", "journey", "buckle up", "chef's kiss", "fascinating").

        Return ONLY valid JSON:
        {\(transcriptField)
          "verdict": \(verdictList),
          "confidence": 0.95,
          "host_response": "Brisk in-character ruling (usually short; add a brief tidbit ONLY if genuinely surprising)",
          "reasoning": "Brief note"
        }
        """
    }

    private func buildResult(
        from decoded: LLMJudgePayload,
        playerName: String,
        expectedAnswer: String = "",
        categoryTitle: String = "",
        transcript: String,
        hostProfile: HostProfile,
        matchContext: JudgeMatchContext,
        judgeOnlyMode: Bool = false
    ) -> JudgeResult {
        let verdict: JudgeVerdict
        switch decoded.verdict.lowercased() {
        case "correct": verdict = .correct
        case "phrasing_warning": verdict = .phrasingWarning
        case "needs_more_specific": verdict = matchContext.allowBeMoreSpecific ? .needsMoreSpecific : .incorrect
        case "cut_off", "cutoff", "incomplete": verdict = matchContext.allowCutoffRetry ? .cutOff : .incorrect
        default: verdict = .incorrect
        }

        if judgeOnlyMode {
            let scriptedLine = DialogueTemplateRenderer.resolveHostResponse(
                verdict: verdict,
                playerName: playerName,
                expectedAnswer: expectedAnswer,
                categoryTitle: categoryTitle,
                hostProfile: hostProfile,
                matchContext: matchContext,
                rotationSeed: matchContext.rotationSeed
            )
            return JudgeResult(
                verdict: verdict,
                confidence: decoded.confidence ?? 0.9,
                hostResponse: scriptedLine,
                reasoning: decoded.reasoning ?? "Judged in Judge-Only Mode.",
                transcript: transcript,
                usedFallback: false
            )
        }

        let fallbackHostLine: String
        switch verdict {
        case .correct:
            fallbackHostLine = matchContext.exitsNegativesIfCorrect
                ? hostProfile.fallbackOutOfNegativesLine(playerName: playerName, newScore: matchContext.projectedScoreIfCorrect)
                : hostProfile.fallbackCorrectLine(playerName: playerName)
        case .phrasingWarning:
            fallbackHostLine = matchContext.exitsNegativesIfCorrect
                ? "We'll give you that one, \(playerName)—that gets you out of the red, just remember your phrasing next time."
                : "We'll give you that one, \(playerName)—just remember your phrasing next time."
        case .needsMoreSpecific:
            fallbackHostLine = "Be more specific, \(playerName)."
        case .cutOff:
            fallbackHostLine = "Go ahead, \(playerName)—finish your answer."
        case .incorrect:
            fallbackHostLine = hostProfile.fallbackIncorrectLine(playerName: playerName)
        }

        var response = decoded.host_response?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if response.isEmpty {
            response = fallbackHostLine
        } else if matchContext.exitsNegativesIfCorrect && (verdict == .correct || verdict == .phrasingWarning) {
            response = Self.ensureOutOfNegativesMention(response, newScore: matchContext.projectedScoreIfCorrect)
        }

        if DialogueTemplateRenderer.repeatsOpening(response, in: matchContext.recentHostResponses) {
            response = DialogueTemplateRenderer.resolveHostResponse(
                verdict: verdict, playerName: playerName, expectedAnswer: expectedAnswer, categoryTitle: categoryTitle,
                hostProfile: hostProfile, matchContext: matchContext, rotationSeed: matchContext.rotationSeed
            )
        }

        return JudgeResult(
            verdict: verdict,
            confidence: decoded.confidence ?? 0.9,
            hostResponse: response,
            reasoning: decoded.reasoning ?? "Judged by LLM.",
            transcript: transcript,
            usedFallback: false
        )
    }

    public static func ensureOutOfNegativesMention(_ line: String, newScore: Int) -> String {
        let lower = line.lowercased()
        let indicators = [
            "out of the red", "in the red", "in the black", "back in black",
            "negative", "minus", "out of the hole", "back to even", "even at",
            "positive", "above zero", "back to zero", "waterline", "deficit", "ledger"
        ]
        if indicators.contains(where: { lower.contains($0) }) {
            return line
        }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let separator = trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") ? " " : " — "
        let kicker = newScore == 0
            ? "And that gets you out of the red and back to even!"
            : "And you're out of the red, up to $\(newScore)!"
        return trimmed + separator + kicker
    }

    // MARK: - Local Deterministic Fallback Judge (Works Offline / Without Keys)

    public func evaluateLocally(
        category: String = "",
        expectedAnswer: String,
        acceptableAnswers: [String],
        playerName: String,
        playerTranscript: String,
        round: RoundKind,
        strictness: QuestionStrictness,
        playerAlreadyUsedWarning: Bool,
        hostProfile: HostProfile = HostProfile(),
        matchContext: JudgeMatchContext = JudgeMatchContext(),
        judgeOnlyMode: Bool = false
    ) -> JudgeResult {
        let hasQuestionForm = Self.isInFormOfQuestion(playerTranscript)
        let strippedPlayer = Self.normalizeAnswer(Self.stripQuestionPrefix(playerTranscript))
        let candidates = ([expectedAnswer] + acceptableAnswers).map(Self.normalizeAnswer).filter { !$0.isEmpty }

        var bestScore = 0.0
        for candidate in candidates {
            if strippedPlayer == candidate {
                bestScore = 1.0
                break
            }
            if !strippedPlayer.isEmpty && (strippedPlayer.contains(candidate) || candidate.contains(strippedPlayer)) {
                let ratio = Double(min(strippedPlayer.count, candidate.count)) / Double(max(strippedPlayer.count, candidate.count))
                if ratio >= 0.55 {
                    bestScore = max(bestScore, 0.88)
                }
            }
            let candTokens = candidate.split(separator: " ").map(String.init)
            let playerTokens = strippedPlayer.split(separator: " ").map(String.init)
            if let lastToken = candTokens.last, lastToken.count >= 4, playerTokens.contains(lastToken) {
                bestScore = max(bestScore, 0.86)
            }
            let sim = Self.normalizedSimilarity(strippedPlayer, candidate)
            bestScore = max(bestScore, sim)
        }

        let factuallyCorrect = bestScore >= 0.78

        if !factuallyCorrect {
            let line = judgeOnlyMode || !matchContext.recentHostResponses.isEmpty
                ? DialogueTemplateRenderer.resolveHostResponse(
                    verdict: .incorrect,
                    playerName: playerName,
                    expectedAnswer: expectedAnswer,
                    categoryTitle: category,
                    hostProfile: hostProfile,
                    matchContext: matchContext,
                    rotationSeed: matchContext.rotationSeed
                )
                : hostProfile.fallbackIncorrectLine(playerName: playerName)
            return JudgeResult(
                verdict: .incorrect,
                confidence: max(0.6, 1.0 - bestScore),
                hostResponse: line,
                reasoning: "Local matcher similarity \(Int(bestScore * 100))% for '\(strippedPlayer)'.",
                transcript: playerTranscript,
                usedFallback: true
            )
        }

        let correctHostLine: String
        if judgeOnlyMode || matchContext.boardDialogueHelpers?.hasTemplatedDialoguePools == true || !matchContext.recentHostResponses.isEmpty {
            correctHostLine = DialogueTemplateRenderer.resolveHostResponse(
                verdict: .correct,
                playerName: playerName,
                expectedAnswer: expectedAnswer,
                categoryTitle: category,
                hostProfile: hostProfile,
                matchContext: matchContext,
                rotationSeed: matchContext.rotationSeed
            )
        } else {
            var built = matchContext.exitsNegativesIfCorrect
                ? hostProfile.fallbackOutOfNegativesLine(playerName: playerName, newScore: matchContext.projectedScoreIfCorrect)
                : hostProfile.fallbackCorrectLine(playerName: playerName)
            if !matchContext.exitsNegativesIfCorrect {
                if matchContext.takesLeadIfCorrect {
                    built = Self.appendDialogueHelper(
                        DialogueTemplateRenderer.leadChangeLine(playerName: playerName, seed: matchContext.leadRotationSeed),
                        to: built
                    )
                } else if matchContext.completesCategory, let quip = matchContext.categoryHostQuip, !quip.isEmpty {
                    built = Self.appendDialogueHelper(quip, to: built)
                } else if let tidbit = matchContext.clueTidbit, !tidbit.isEmpty {
                    built = Self.appendDialogueHelper(tidbit, to: built)
                }
            }
            correctHostLine = built
        }

        switch strictness {
        case .relaxed:
            return JudgeResult(
                verdict: .correct,
                confidence: bestScore,
                hostResponse: correctHostLine,
                reasoning: "Local match (\(Int(bestScore * 100))%), relaxed phrasing.",
                transcript: playerTranscript,
                usedFallback: true
            )
        case .strict:
            if hasQuestionForm {
                return JudgeResult(
                    verdict: .correct,
                    confidence: bestScore,
                    hostResponse: correctHostLine,
                    reasoning: "Local match (\(Int(bestScore * 100))%) with question form.",
                    transcript: playerTranscript,
                    usedFallback: true
                )
            } else {
                return JudgeResult(
                    verdict: .incorrect,
                    confidence: 0.95,
                    hostResponse: "Right answer, wrong phrasing—sorry, \(playerName), we needed a question.",
                    reasoning: "Factually right, but missing question phrasing (strict mode).",
                    transcript: playerTranscript,
                    usedFallback: true
                )
            }
        case .authentic:
            if hasQuestionForm {
                return JudgeResult(
                    verdict: .correct,
                    confidence: bestScore,
                    hostResponse: correctHostLine,
                    reasoning: "Local match (\(Int(bestScore * 100))%) with question form.",
                    transcript: playerTranscript,
                    usedFallback: true
                )
            } else if round == .single && !playerAlreadyUsedWarning {
                let warnLine = matchContext.exitsNegativesIfCorrect
                    ? "We'll give you that one, \(playerName)—that gets you out of the red, just don't forget your phrasing next time."
                    : "We'll give you that one, \(playerName), just don't forget your phrasing next time."
                return JudgeResult(
                    verdict: .phrasingWarning,
                    confidence: bestScore,
                    hostResponse: warnLine,
                    reasoning: "Single Peril first phrasing reminder.",
                    transcript: playerTranscript,
                    usedFallback: true
                )
            } else {
                return JudgeResult(
                    verdict: .incorrect,
                    confidence: 0.95,
                    hostResponse: "Oh, tough break, \(playerName)—we have to rule against you on phrasing.",
                    reasoning: "Missing question phrasing after warning or in Double/Final Peril.",
                    transcript: playerTranscript,
                    usedFallback: true
                )
            }
        }
    }

    /// Detects when VAD cut off a contestant prematurely (empty/noise-only audio, hesitation fillers,
    /// a bare question starter like "What is..." / "Who is the...", or a trailing mid-word cutoff).
    /// Checks expected/acceptable answers so short valid answers (like single letters) are never misclassified.
    public static func detectPrematureCutoff(
        transcript: String,
        expectedAnswer: String = "",
        acceptableAnswers: [String] = []
    ) -> Bool {
        let rawTrimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawTrimmed.isEmpty { return true }

        // Explicit mid-word cutoff punctuation (e.g. "What is Mich-" or "Who is Albe—")
        if rawTrimmed.hasSuffix("-") || rawTrimmed.hasSuffix("—") {
            return true
        }

        // Strip bracketed/parenthesized non-speech tags like [chime], (beep), [silence], (music)
        let withoutTags = rawTrimmed
            .replacingOccurrences(of: #"\[[^\]]*\]|\([^\)]*\)"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if withoutTags.isEmpty { return true }

        // Tokenize alphanumeric words (preserving apostrophes inside contractions like "what's")
        let lower = withoutTags.lowercased()
        let tokens = lower
            .replacingOccurrences(of: #"[^a-z0-9'\s]"#, with: " ", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        if tokens.isEmpty { return true }

        let fillers: Set<String> = [
            "um", "uh", "umm", "uhh", "uhm", "er", "err", "hm", "hmm", "hmmm",
            "ah", "oh", "well", "like", "wait", "hold", "sorry", "beep", "ding", "chime", "buzz"
        ]
        let multiWordFillers: Set<String> = [
            "hold on", "one second", "one sec", "let me think", "just a second", "wait a second", "hang on"
        ]
        let joinedTokens = tokens.joined(separator: " ")
        if multiWordFillers.contains(joinedTokens) || tokens.allSatisfy({ fillers.contains($0) }) {
            return true
        }

        // Strip leading fillers so "uh what is" is inspected cleanly
        var rest = tokens
        while let first = rest.first, fillers.contains(first) {
            rest.removeFirst()
        }
        if rest.isEmpty { return true }

        // Strip question starters ("what", "what is", "what's", "who was", etc.)
        let qWords: Set<String> = ["what", "who", "where", "when", "which", "how"]
        let qContractions: Set<String> = ["what's", "whats", "who's", "whos", "where's", "wheres", "when's", "which's", "how's"]
        let qVerbs: Set<String> = ["is", "are", "was", "were", "the"]

        var hadQuestionStarter = false
        if let first = rest.first, qContractions.contains(first) {
            hadQuestionStarter = true
            rest.removeFirst()
        } else if let first = rest.first, qWords.contains(first) {
            hadQuestionStarter = true
            rest.removeFirst()
            if let next = rest.first, qVerbs.contains(next), next != "the" {
                rest.removeFirst()
            }
        }

        // Strip fillers immediately after starter ("what is um...")
        while let first = rest.first, fillers.contains(first) {
            rest.removeFirst()
        }

        // Bare question starter with nothing after it ("What is...", "Who...")
        if hadQuestionStarter && rest.isEmpty {
            return true
        }

        // Trailing dangling article/preposition/filler with no real answer content ("What is the", "Who is a")
        let danglingTokens: Set<String> = [
            "the", "a", "an", "of", "in", "on", "at", "to", "for", "and", "or", "this", "that", "my", "his", "her"
        ]
        let expectedNormalized = Set(([expectedAnswer] + acceptableAnswers).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty })

        if hadQuestionStarter && rest.allSatisfy({ danglingTokens.contains($0) || fillers.contains($0) }) {
            let candidate = rest.joined(separator: " ")
            if !expectedNormalized.contains(candidate) {
                return true
            }
        }

        return false
    }

    /// Combines an earlier partial starter (e.g. "What is" or "Who is the") with the contestant's continuation
    /// ("Paris") without duplicating if they repeated the full question ("What is Paris").
    public static func mergePartialTranscript(prior: String?, continuation: String) -> String {
        let cleanCont = continuation.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrior = (prior ?? "")
            .replacingOccurrences(of: #"\[[^\]]*\]|\([^\)]*\)"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-—…"))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if cleanPrior.isEmpty { return cleanCont }
        if cleanCont.isEmpty { return cleanPrior }

        // If the player restarted cleanly with a full question ("What is ...") or already included the prior text, keep continuation as-is
        if isInFormOfQuestion(cleanCont) || cleanCont.lowercased().hasPrefix(cleanPrior.lowercased()) {
            return cleanCont
        }
        // Only prepend prior if it actually carries a question starter or meaningful leading words (not just "um"/"uh")
        let priorLower = cleanPrior.lowercased()
        let pureFillers: Set<String> = ["um", "uh", "umm", "uhh", "er", "hm", "hmm", "wait", "sorry"]
        let priorTokens = priorLower.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if priorTokens.allSatisfy({ pureFillers.contains($0) }) {
            return cleanCont
        }
        return "\(cleanPrior) \(cleanCont)"
    }

    public static func isInFormOfQuestion(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefixes = [
            "what is", "what's", "whats", "what are", "what were", "what was",
            "who is", "who's", "whos", "who are", "who were", "who was",
            "where is", "where's", "wheres", "where are", "where were", "where was",
            "when is", "when was", "when were",
            "which is", "which are", "which was",
            "how is", "how are"
        ]
        for p in prefixes {
            if lower.hasPrefix(p + " ") || lower == p {
                return true
            }
        }
        return lower.hasSuffix("?")
    }

    public static func stripQuestionPrefix(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pattern = #"^(what|who|where|when|which|how)(\s+(is|are|was|were|'s)|'s|s)\s+"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(lower.startIndex..., in: lower)
            let stripped = regex.stringByReplacingMatches(in: lower, range: range, withTemplate: "")
            return stripped
        }
        return lower
    }

    public static func normalizeAnswer(_ raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let allowed = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || CharacterSet.whitespaces.contains($0) ? Character($0) : " " }
        let collapsed = String(allowed)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !["the", "a", "an"].contains($0) }
        return collapsed.joined(separator: " ")
    }

    public static func normalizedSimilarity(_ a: String, _ b: String) -> Double {
        let s1 = Array(a)
        let s2 = Array(b)
        if s1.isEmpty && s2.isEmpty { return 1.0 }
        if s1.isEmpty || s2.isEmpty { return 0.0 }
        var prev = Array(0...s2.count)
        var curr = [Int](repeating: 0, count: s2.count + 1)
        for i in 1...s1.count {
            curr[0] = i
            for j in 1...s2.count {
                let cost = s1[i - 1] == s2[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        let dist = prev[s2.count]
        return 1.0 - (Double(dist) / Double(max(s1.count, s2.count)))
    }
}
