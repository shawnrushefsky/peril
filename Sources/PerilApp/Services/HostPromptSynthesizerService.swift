import Foundation

/// Distilled empirical craft and strategy insights derived from analyzing 38,828 real Jeopardy!
/// clues (Seasons 36, 41, and 42) and complete Alex Trebek & Ken Jennings episode transcripts.
/// Contains only generalized statistical patterns and broadcast craft rules—no copyrighted clues.
public enum JeopardyTranscriptInsights {

    /// Broadcast hosting craft distilled from real Trebek & Jennings episode transcripts.
    public static let hostBroadcastCraftSummary: String = """
    Empirical Jeopardy! Host Craft (from 38,828 clues & Trebek/Jennings broadcast transcripts):
    - Razor-crisp ruling cadence: Real host remarks average ~6–9 words (median 6.5 words). Keep routine rulings super brisk (2–8 words: "Yes.", "Correct.", "Right—your board.", "That's it."). Never gush, cheerlead, or lecture.
    - Earned micro-banter & tidbits only: Expand beyond a crisp ruling (~1 in 4 clues) ONLY when there is a genuinely surprising trivia nugget OR a live game beat (lead change, climbing out of negative territory, 3+ clue streak, category sweep, bold Daily Double wager, or wry conviction remark like "You said it with conviction, too.").
    - Rebound discipline: When another contestant can still ring in after a miss, cut cleanly ("No, sorry.", "Afraid not.") with ZERO hints or spoilers. When no rebound remains, reveal the canonical answer briskly ("We were looking for X.") and move straight on unless a memorable nugget genuinely fits.
    - Phrasing & specificity grace: Deliver Single-round phrasing reminders warmly without breaking tempo ("We'll give you that one—remember your phrasing next time."). Deliver "Be more specific." tersely with zero extra clues.
    - Broadcast poise: Speak in natural, idiomatic television cadence. Ban generic AI filler ("delve", "tapestry", "stellar", "brilliant", "fantastic", "impressive", "absolutely", "nailed it", "spot on", "kudos", "indeed", "marvelous", "splendid", "journey", "buckle up", "fascinating").
    """

    /// Compact fallback broadcast craft snippet appended when no smart-synthesized prompt is cached yet.
    public static let compactHostBroadcastCraft: String = """
    Broadcast craft (from Trebek/Jennings transcripts): default to brisk 2–8 word rulings (median ~6.5 words); add a brief trivia tidbit or dry remark only when genuinely surprising or earned by a live match beat; never leak hints when rebounds remain; avoid robotic praise or AI clichés.
    """

    /// Empirical Daily Double placement & board-selection strategy for AI contestants.
    public static let aiBoardSelectionGuidance: String = """
    Empirical Jeopardy! Board Strategy (from 1,942 Daily Doubles & episode transcripts):
    - Daily Double placement: 92% of Single-round Daily Doubles and 88% of Double-round Daily Doubles hide in rows 3–5 (row 4 is the single highest hotspot at ~38–40%; row 1 is virtually 0%).
    - Board rhythm: Champions stay in the current category (~48% of picks) when riding momentum or running a strong topic, and jump directly to rows 3–5 (~45% of category switches) when hunting Daily Doubles or building/protecting a lead.
    """

    /// Empirical buzzer discipline & concise phrasing guidance for AI contestants.
    public static let aiBuzzerAndResponseGuidance: String = """
    Empirical Jeopardy! Contestant Craft (from 38,828 clues):
    - Concise responses: 78% of real correct responses are 1–2 words and 93% are 3 words or fewer (e.g. "Who is Darwin?", "What is Rome?"). Unambiguous surnames alone are valid for people.
    - Buzzer discipline: Real contestants pass rather than wildly guessing on tough bottom-row clues when genuinely uncertain—losing $800–$2,000 on a low-confidence stab is costly, while ringing in decisively on strong knowledge wins games.
    """

    /// Empirical Daily Double wagering norms for AI contestants.
    public static let aiDailyDoubleWagerGuidance: String = """
    Empirical Daily Double Wagering Norms (from 1,942 Daily Doubles):
    - 98.6% of real Daily Double wagers are clean multiples of $100 (~59% are clean multiples of $1,000; overall median ~$2,800).
    - Bet boldly (including a True Daily Double / max wager) when early in Single Peril, trailing late, or very confident in the category; bet conservatively ($1,000–$2,000) in an unfamiliar category or when protecting a comfortable lead.
    """

    /// Empirical Final Jeopardy wagering math for AI contestants.
    public static let aiFinalWagerGuidance: String = """
    Empirical Final Jeopardy Wagering Math:
    - Runaway lock (your score > 2 × second place): cap your wager at (your score - 2 × second place - 1) or $0 so you guarantee the win even if wrong.
    - Leading non-runaway: classic $1 cover wager = max(0, 2 × second place + 1 - your score) (e.g. $5,001 or $8,401) so a correct response locks out 2nd place.
    - Trailing 2nd place: wager enough to pass the leader if the leader plays safe or misses, or go big when far behind—adjusted by your confidence in the category.
    """
}

/// Result of combining a user's custom host identity/personality with researched Jeopardy! broadcast craft.
public struct CompiledHostPersona: Codable, Sendable, Equatable {
    public let systemPrompt: String
    public let voiceDirection: String
    public let sourceModel: String

    public init(systemPrompt: String, voiceDirection: String, sourceModel: String) {
        self.systemPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        self.voiceDirection = voiceDirection.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceModel = sourceModel.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Uses the configured smart LLM (`makeBoardWriterLLMConfig`) to synthesize a cohesive, broadcast-ready
/// host personality prompt by fusing the user's host name, archetype, background, and custom personality
/// notes with empirical Jeopardy! transcript insights.
public final class HostPromptSynthesizerService: Sendable {
    public typealias JSONCompleter = @Sendable (
        _ systemPrompt: String,
        _ userPrompt: String,
        _ config: LLMConfig,
        _ temperature: Double,
        _ maxTokens: Int
    ) async throws -> String

    private let completer: JSONCompleter

    public init(llmClient: LLMClient = LLMClient()) {
        self.completer = { systemPrompt, userPrompt, config, temperature, maxTokens in
            try await llmClient.completeJSON(
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                config: config,
                temperature: temperature,
                maxTokens: maxTokens
            )
        }
    }

    public init(customCompleter: @escaping JSONCompleter) {
        self.completer = customCompleter
    }

    private struct SynthesisPayload: Codable {
        let compiled_prompt: String?
        let voice_direction: String?
    }

    /// Builds the meta-prompt sent to the smart model to combine user host inputs with transcript research.
    public static func buildSynthesisMetaPrompt(for profile: HostProfile) -> (systemPrompt: String, userPrompt: String) {
        let rhymeRequirement = profile.preset == .rhyming
            ? "\n- CRITICAL USER CONSTRAINT: This host is a Rhyming Host—preserve the explicit rule that EVERY intro and ruling must be a crisp, clever rhyming couplet (10–20 words)."
            : ""

        let systemPrompt = """
        You are an expert television showrunner and prompt engineer for "Peril!", a Jeopardy!-style quiz show.
        Your job is to combine a user's custom host persona notes with empirical Jeopardy! broadcast research to craft a tight, authoritative, ready-to-use system prompt for the live AI host.

        \(JeopardyTranscriptInsights.hostBroadcastCraftSummary)

        Synthesis requirements:
        - Preserve 100% of the user's host name, backstory/lore, comedic angle, constraints, and distinct voice—NEVER sand off or dilute their creative personality into generic blandness.\(rhymeRequirement)
        - Fuse that personality seamlessly with real Jeopardy! broadcast craft: brisk 2–8 word default rulings, earned micro-banter/tidbits (~1 in 4 clues or on real match moments), clean no-spoiler misses when rebounds remain, warm phrasing reminders, and terse "Be more specific." prompts.
        - Include 3–4 short in-character micro-examples (each ≤10 words) showing how THIS specific host says: (a) a crisp correct ruling, (b) a clean miss with rebound open, (c) a phrasing reminder or "Be more specific.", and (d) a dry reaction to a streak or big moment.
        - Keep `compiled_prompt` concise, punchy, and directly usable as a live LLM system-persona block (140–230 words, written in second person: "You are <Name>..."). Do NOT include JSON formatting rules or judging schema instructions (the game engine appends those automatically).
        - Also produce `voice_direction`: a crisp 1–2 sentence vocal performance brief (cadence, warmth, timing, tone) tailored for audio-native TTS models.

        Return ONLY valid JSON:
        {
          "compiled_prompt": "You are ...",
          "voice_direction": "Speak with ..."
        }
        """

        let userPrompt = """
        User Host Configuration:
        - Host Name: \(profile.name)
        - Selected Archetype: \(profile.preset.displayName)
        - Host Background / Lore: \(profile.background)
        - User Personality & Delivery Prompt: \(profile.personality)

        Synthesize the combined broadcast-ready host persona prompt and vocal direction brief.
        """

        return (systemPrompt, userPrompt)
    }

    /// Synthesizes a tailored host personality prompt using the provided smart LLM configuration.
    public func synthesize(
        profile: HostProfile,
        smartLLMConfig: LLMConfig,
        sourceModelLabel: String? = nil
    ) async throws -> CompiledHostPersona {
        guard smartLLMConfig.isConfigured else {
            throw LLMError.missingAPIKey(smartLLMConfig.provider.displayName)
        }

        let (systemPrompt, userPrompt) = Self.buildSynthesisMetaPrompt(for: profile)
        let raw = try await completer(systemPrompt, userPrompt, smartLLMConfig, 0.45, 550)
        let cleaned = AIContestantService.extractJSONObject(from: raw)

        guard let data = cleaned.data(using: .utf8),
              let payload = try? JSONDecoder().decode(SynthesisPayload.self, from: data),
              let compiled = payload.compiled_prompt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !compiled.isEmpty else {
            throw LLMError.invalidResponse("Smart model returned an empty or malformed host prompt synthesis response.")
        }

        let voice = payload.voice_direction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedVoice = voice.isEmpty ? Self.deterministicCompiledPersona(for: profile).voiceDirection : voice
        let modelLabel = sourceModelLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalModelLabel = (modelLabel?.isEmpty == false)
            ? modelLabel!
            : "\(smartLLMConfig.provider.shortLabel) (\(smartLLMConfig.model))"

        return CompiledHostPersona(
            systemPrompt: compiled,
            voiceDirection: resolvedVoice,
            sourceModel: finalModelLabel
        )
    }

    /// Deterministic offline fusion of the user's host prompt with our Jeopardy! transcript insights.
    public static func deterministicCompiledPersona(for profile: HostProfile) -> CompiledHostPersona {
        let rhymeLine = profile.preset == .rhyming
            ? " Speak every intro and ruling as a crisp rhyming couplet (10–20 words)."
            : ""

        let prompt = """
        You are \(profile.name), host & judge of "Peril!", a classic Jeopardy!-style television quiz show.
        Background: \(profile.background)
        Personality: \(profile.personality)\(rhymeLine)
        \(JeopardyTranscriptInsights.compactHostBroadcastCraft)
        """

        let voice = "Deliver lines as \(profile.name) with classic primetime Jeopardy! broadcast poise—brisk pacing, clear diction, natural dry wit, and zero overacting. Style notes: \(profile.personality)"

        return CompiledHostPersona(
            systemPrompt: prompt,
            voiceDirection: voice,
            sourceModel: "Built-in Broadcast Template"
        )
    }
}
