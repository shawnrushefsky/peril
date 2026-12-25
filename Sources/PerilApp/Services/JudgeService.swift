import Foundation

public struct JudgeMatchContext: Sendable, Equatable {
    public let canRebound: Bool
    public let allowBeMoreSpecific: Bool
    public let takesLeadIfCorrect: Bool
    public let exitsNegativesIfCorrect: Bool
    public let projectedScoreIfCorrect: Int
    public let currentStreak: Int
    public let completesCategory: Bool

    public var hasDynamicMatchNote: Bool {
        takesLeadIfCorrect || exitsNegativesIfCorrect || currentStreak >= 2 || completesCategory
    }

    public init(
        canRebound: Bool = true,
        allowBeMoreSpecific: Bool = true,
        takesLeadIfCorrect: Bool = false,
        exitsNegativesIfCorrect: Bool = false,
        projectedScoreIfCorrect: Int = 0,
        currentStreak: Int = 0,
        completesCategory: Bool = false
    ) {
        self.canRebound = canRebound
        self.allowBeMoreSpecific = allowBeMoreSpecific
        self.takesLeadIfCorrect = takesLeadIfCorrect
        self.exitsNegativesIfCorrect = exitsNegativesIfCorrect
        self.projectedScoreIfCorrect = projectedScoreIfCorrect
        self.currentStreak = currentStreak
        self.completesCategory = completesCategory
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

    // MARK: - Host Persona Self-Introduction & No-Winner Tidbit Reveals (Lazily Cached!)

    public func generateHostIntro(
        hostProfile: HostProfile,
        boardTitle: String,
        llmConfig: LLMConfig?
    ) async -> String {
        guard hostProfile.introEnabled else {
            return "Welcome to Peril! Here are our categories."
        }
        let fallback = hostProfile.fallbackIntro(boardTitle: boardTitle)
        guard let config = llmConfig, config.isConfigured else {
            return fallback
        }

        let cacheKey = "intro|\(config.provider.rawValue)|\(config.model)|\(hostProfile.cacheSignature)|\(boardTitle.lowercased())"
        if let cached = cache.lookupHostLine(rawKey: cacheKey) {
            return cached
        }

        let systemPrompt = """
        You are \(hostProfile.name), host of "Peril!", a classic Jeopardy-style television quiz show.
        Background: \(hostProfile.background)
        Personality: \(hostProfile.personality)
        Write a crisp, charming opening self-introduction (1-2 short sentences, 14-28 words max) introducing yourself by name (\(hostProfile.name)), welcoming players to Peril (tonight's board: "\(boardTitle)"), and cueing tonight's categories.
        Always keep the poise of a classic Jeopardy host while staying unmistakably in character. Avoid generic AI filler ("delve", "tapestry", "buckle up", "fantastic", "journey").
        Return ONLY valid JSON: {"line": "..."}
        """

        if let jsonStr = try? await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: "Introduce yourself and kick off Single Peril.",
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

    /// Generates an authentic Jeopardy-style reveal when nobody rings in, adding a crisp 1-phrase trivia tidbit!
    public func generateNoWinnerReveal(
        category: String,
        cluePrompt: String,
        expectedAnswer: String,
        hostProfile: HostProfile,
        llmConfig: LLMConfig?
    ) async -> String {
        let fallback = [
            "Nobody? We were looking for \(expectedAnswer).",
            "Time's up—that one was \(expectedAnswer).",
            "Tough clue—we needed \(expectedAnswer)."
        ].randomElement()!

        guard let config = llmConfig, config.isConfigured else {
            return fallback
        }

        let cacheKey = "reveal|\(config.provider.rawValue)|\(config.model)|\(hostProfile.cacheSignature)|\(cluePrompt.lowercased())|\(expectedAnswer.lowercased())"
        if let cached = cache.lookupHostLine(rawKey: cacheKey) {
            return cached
        }

        let rhymeNote = hostProfile.preset == .rhyming
            ? " Phrase it as a crisp rhyming couplet (12-22 words)."
            : " Keep it brisk and spoken-word natural (10-20 words, 1 short sentence)."

        let systemPrompt = """
        You are \(hostProfile.name), host of "Peril!", a classic Jeopardy-style quiz show.
        Background: \(hostProfile.background)
        Personality: \(hostProfile.personality)
        Nobody rang in on this clue. Reveal the canonical answer ("\(expectedAnswer)") and attach ONE brief, genuinely interesting factual trivia tidbit (a year, origin, fun connection, or quick context) just like Alex Trebek or Ken Jennings.\(rhymeNote)
        Never use AI clichés ("delve", "tapestry", "fascinating", "journey", "indeed").
        Return ONLY valid JSON: {"line": "..."}
        """

        let userPrompt = "Category: \(category)\nClue: \(cluePrompt)\nAnswer: \(expectedAnswer)"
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
        config: LLMConfig
    ) async throws -> JudgeResult {
        let phrasingRule = buildPhrasingRule(
            round: round,
            strictness: strictness,
            playerAlreadyUsedWarning: playerAlreadyUsedWarning
        )
        let systemPrompt = buildJudgeSystemPrompt(
            hostProfile: hostProfile,
            phrasingRule: phrasingRule,
            matchContext: matchContext,
            includeTranscriptField: true
        )
        let alts = acceptableAnswers.isEmpty ? "None" : acceptableAnswers.joined(separator: ", ")
        let matchNote = buildMatchNote(matchContext: matchContext, playerName: playerName)
        let userPrompt = """
        Round: \(round.displayTitle) | Cat: \(category)
        Clue: \(cluePrompt)
        Answer: \(expectedAnswer) | Alts: \(alts)
        Player: \(playerName)\(matchNote)
        Listen to the attached audio carefully. Ignore any chimes, beeps, buzzers, or studio sound effects—transcribe ONLY what the human player \(playerName) spoke in "transcript" (empty string if no speech), and judge it. Pay close attention to short proper nouns, names, and words phonetically close to the expected answer (for example, do not mishear a short name like "Toto" as a common word like "talking" when the audio acoustically matches the name—but never fabricate the answer if they clearly said something unrelated).
        """

        let jsonStr = try await llmClient.completeAudioJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            audioData: audioData,
            mimeType: mimeType,
            config: config,
            temperature: 0.30,
            maxTokens: 260
        )

        guard let data = jsonStr.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(LLMJudgePayload.self, from: data) else {
            throw LLMError.invalidResponse("Could not decode multimodal judge JSON: \(jsonStr.prefix(160))")
        }

        let transcript = decoded.transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let result = buildResult(
            from: decoded,
            playerName: playerName,
            transcript: transcript,
            hostProfile: hostProfile,
            matchContext: matchContext
        )
        if !transcript.isEmpty && result.verdict != .needsMoreSpecific && !matchContext.hasDynamicMatchNote {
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
                hostSignature: "v2|\(hostProfile.cacheSignature)|reb:\(matchContext.canRebound)"
            )
            cache.storeJudge(key: cacheKey, result: result, playerName: playerName)
        }
        return result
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
        llmConfig: LLMConfig?
    ) async -> JudgeResult {
        let trimmed = playerTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return JudgeResult(
                verdict: .incorrect,
                confidence: 1.0,
                hostResponse: hostProfile.fallbackIncorrectLine(playerName: playerName),
                reasoning: "Empty response.",
                transcript: "",
                usedFallback: true
            )
        }

        // Only short-circuit locally when NO LLM is configured (so LLM hosts always deliver authentic Jeopardy tidbits & banter!)
        if (llmConfig == nil || llmConfig?.isConfigured == false),
           fastExactMatchEnabled,
           let instant = tryInstantExactMatch(
                expectedAnswer: expectedAnswer,
                acceptableAnswers: acceptableAnswers,
                playerName: playerName,
                playerTranscript: trimmed,
                round: round,
                strictness: strictness,
                playerAlreadyUsedWarning: playerAlreadyUsedWarning,
                hostProfile: hostProfile,
                matchContext: matchContext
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
                    config: config
                )
            } catch {
                var fallback = evaluateLocally(
                    expectedAnswer: expectedAnswer,
                    acceptableAnswers: acceptableAnswers,
                    playerName: playerName,
                    playerTranscript: trimmed,
                    round: round,
                    strictness: strictness,
                    playerAlreadyUsedWarning: playerAlreadyUsedWarning,
                    hostProfile: hostProfile,
                    matchContext: matchContext
                )
                fallback.reasoning += " (LLM fallback due to: \(error.localizedDescription))"
                return fallback
            }
        }

        return evaluateLocally(
            expectedAnswer: expectedAnswer,
            acceptableAnswers: acceptableAnswers,
            playerName: playerName,
            playerTranscript: trimmed,
            round: round,
            strictness: strictness,
            playerAlreadyUsedWarning: playerAlreadyUsedWarning,
            hostProfile: hostProfile,
            matchContext: matchContext
        )
    }

    private func tryInstantExactMatch(
        expectedAnswer: String,
        acceptableAnswers: [String],
        playerName: String,
        playerTranscript: String,
        round: RoundKind,
        strictness: QuestionStrictness,
        playerAlreadyUsedWarning: Bool,
        hostProfile: HostProfile,
        matchContext: JudgeMatchContext
    ) -> JudgeResult? {
        let stripped = Self.normalizeAnswer(Self.stripQuestionPrefix(playerTranscript))
        let candidates = ([expectedAnswer] + acceptableAnswers).map(Self.normalizeAnswer).filter { !$0.isEmpty }
        guard !stripped.isEmpty, candidates.contains(stripped) else { return nil }

        let hasQ = Self.isInFormOfQuestion(playerTranscript)
        if hasQ || strictness == .relaxed {
            let line = matchContext.exitsNegativesIfCorrect
                ? hostProfile.fallbackOutOfNegativesLine(playerName: playerName, newScore: matchContext.projectedScoreIfCorrect)
                : hostProfile.fallbackCorrectLine(playerName: playerName)
            return JudgeResult(
                verdict: .correct,
                confidence: 1.0,
                hostResponse: line,
                reasoning: "Instant exact match.",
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
        config: LLMConfig
    ) async throws -> JudgeResult {
        // Check persistent lazy cache first (skip when dynamic match context like streaks/lead changes is active
        // so streak commentary is always live and never replayed out of context!)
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
            hostSignature: "v2|\(hostProfile.cacheSignature)|reb:\(matchContext.canRebound)"
        )
        if !matchContext.hasDynamicMatchNote,
           let cached = cache.lookupJudge(key: cacheKey, playerName: playerName, transcript: playerTranscript) {
            return cached
        }

        let phrasingRule = buildPhrasingRule(
            round: round,
            strictness: strictness,
            playerAlreadyUsedWarning: playerAlreadyUsedWarning
        )
        let systemPrompt = buildJudgeSystemPrompt(
            hostProfile: hostProfile,
            phrasingRule: phrasingRule,
            matchContext: matchContext,
            includeTranscriptField: false
        )

        let alts = acceptableAnswers.isEmpty ? "None" : acceptableAnswers.joined(separator: ", ")
        let matchNote = buildMatchNote(matchContext: matchContext, playerName: playerName)
        let userPrompt = """
        Round: \(round.displayTitle) | Cat: \(category)
        Clue: \(cluePrompt)
        Answer: \(expectedAnswer) | Alts: \(alts)
        Player: \(playerName) | Said: "\(playerTranscript)"\(matchNote)
        """

        let jsonStr = try await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            temperature: 0.32,
            maxTokens: 230
        )

        guard let data = jsonStr.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(LLMJudgePayload.self, from: data) else {
            throw LLMError.invalidResponse("Could not decode judge JSON: \(jsonStr.prefix(160))")
        }

        let result = buildResult(
            from: decoded,
            playerName: playerName,
            transcript: playerTranscript,
            hostProfile: hostProfile,
            matchContext: matchContext
        )
        if result.verdict != .needsMoreSpecific && !matchContext.hasDynamicMatchNote {
            cache.storeJudge(key: cacheKey, result: result, playerName: playerName)
        }
        return result
    }

    private func buildMatchNote(matchContext: JudgeMatchContext, playerName: String) -> String {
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
        return parts.isEmpty ? "" : "\nMatch Context: \(parts.joined(separator: "; "))"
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

    private func buildJudgeSystemPrompt(
        hostProfile: HostProfile,
        phrasingRule: String,
        matchContext: JudgeMatchContext,
        includeTranscriptField: Bool
    ) -> String {
        let transcriptField = includeTranscriptField ? "\n  \"transcript\": \"verbatim words player spoke\"," : ""
        let specificityRule = matchContext.allowBeMoreSpecific
            ? "- If the player is on the right track but ambiguous (e.g. 'Roosevelt' when Teddy vs. Franklin matters, 'Carolina' instead of 'North Carolina', or too broad a title), return verdict \"needs_more_specific\" and prompt them briskly ('Be more specific, <name>.')."
            : "- Do NOT return \"needs_more_specific\" (they already had a follow-up); rule definitively \"correct\" or \"incorrect\"."

        let incorrectEtiquette = matchContext.canRebound
            ? "- When \"incorrect\", OTHER PLAYERS CAN STILL REBOUND BUZZ: NEVER reveal or hint at the canonical answer! Keep it crisp and immediate (e.g. 'No, sorry.' or a tiny non-spoiler aside like 'No, wrong Roosevelt—anyone else?')."
            : "- When \"incorrect\", NO ONE ELSE CAN BUZZ: smoothly reveal the canonical answer AND attach ONE ultra-brief factual trivia tidbit (e.g. 'No—we were looking for Mercury, just 36 million miles from the Sun.')."

        let styleRule = hostProfile.preset == .rhyming
            ? "- Stay in character as \(hostProfile.name) AND ALWAYS reply as a crisp rhyming couplet (10-22 words total) while delivering the verdict + quick trivia tidbit."
            : "- Stay in character as \(hostProfile.name) with classic Jeopardy broadcast poise (like Alex Trebek or Ken Jennings). Keep every line brisk and spoken-word natural: 8-22 words max, 1-2 tight clauses."

        let correctMatchGuidance: String
        if matchContext.exitsNegativesIfCorrect {
            correctMatchGuidance = "AND because Match Context notes they are coming OUT of the negatives, explicitly comment on getting out of the red / back in the black (ONLY if verdict is \"correct\" or \"phrasing_warning\"; never invent streak numbers)."
        } else if matchContext.hasDynamicMatchNote {
            correctMatchGuidance = "OR briefly acknowledge the exact Match Context note provided below (never exaggerate or invent numbers)."
        } else {
            correctMatchGuidance = "Do NOT mention or invent any streak count, 'in a row', or score/lead change."
        }

        return """
        You are \(hostProfile.name), host & judge of "Peril!" (a classic Jeopardy-style quiz show).
        Host background: \(hostProfile.background)
        Host personality: \(hostProfile.personality)

        Judging rules:
        - Tolerate minor speech-to-text slips/homophones; accept unambiguous surnames, standard synonyms, equivalent titles.
        - Phrasing rule: \(phrasingRule)
        \(specificityRule)

        Authentic Jeopardy host_response craft:
        \(styleRule)
        - When "correct": confirm cleanly AND weave in ONE punchy, real factual micro-tidbit about the answer (a year, origin, quirk, or quick context — e.g. "Yes—opened in 1889 for the World's Fair. Your board." or "Right, the only planet that rotates backward.") \(correctMatchGuidance) Never lecture or add fluff.
        \(incorrectEtiquette)
        - Avoid AI clichés ("delve", "tapestry", "stellar", "brilliant", "fantastic", "impressive", "absolutely", "nailed it", "spot on", "kudos", "indeed", "marvelous", "splendid", "journey", "buckle up", "chef's kiss", "fascinating").

        Return ONLY valid JSON:
        {\(transcriptField)
          "verdict": "correct" | "incorrect" | "phrasing_warning" | "needs_more_specific",
          "confidence": 0.95,
          "host_response": "Brisk in-character ruling + brief trivia tidbit",
          "reasoning": "Brief note"
        }
        """
    }

    private func buildResult(
        from decoded: LLMJudgePayload,
        playerName: String,
        transcript: String,
        hostProfile: HostProfile,
        matchContext: JudgeMatchContext
    ) -> JudgeResult {
        let verdict: JudgeVerdict
        switch decoded.verdict.lowercased() {
        case "correct": verdict = .correct
        case "phrasing_warning": verdict = .phrasingWarning
        case "needs_more_specific": verdict = matchContext.allowBeMoreSpecific ? .needsMoreSpecific : .incorrect
        default: verdict = .incorrect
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
        case .incorrect:
            fallbackHostLine = hostProfile.fallbackIncorrectLine(playerName: playerName)
        }

        var response = decoded.host_response?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if response.isEmpty {
            response = fallbackHostLine
        } else if matchContext.exitsNegativesIfCorrect && (verdict == .correct || verdict == .phrasingWarning) {
            response = Self.ensureOutOfNegativesMention(response, newScore: matchContext.projectedScoreIfCorrect)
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
        expectedAnswer: String,
        acceptableAnswers: [String],
        playerName: String,
        playerTranscript: String,
        round: RoundKind,
        strictness: QuestionStrictness,
        playerAlreadyUsedWarning: Bool,
        hostProfile: HostProfile = HostProfile(),
        matchContext: JudgeMatchContext = JudgeMatchContext()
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
            return JudgeResult(
                verdict: .incorrect,
                confidence: max(0.6, 1.0 - bestScore),
                hostResponse: hostProfile.fallbackIncorrectLine(playerName: playerName),
                reasoning: "Local matcher similarity \(Int(bestScore * 100))% for '\(strippedPlayer)'.",
                transcript: playerTranscript,
                usedFallback: true
            )
        }

        let correctHostLine = matchContext.exitsNegativesIfCorrect
            ? hostProfile.fallbackOutOfNegativesLine(playerName: playerName, newScore: matchContext.projectedScoreIfCorrect)
            : hostProfile.fallbackCorrectLine(playerName: playerName)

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
