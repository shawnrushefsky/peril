import Foundation

public struct AIClueThought: Sendable, Equatable {
    public let willBuzz: Bool
    public let confidence: Double
    public let response: String

    public init(willBuzz: Bool, confidence: Double, response: String) {
        self.willBuzz = willBuzz
        self.confidence = min(1.0, max(0.0, confidence))
        self.response = response.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct AIOpenBoardSlot: Sendable, Equatable {
    public let categoryIndex: Int
    public let clueIndex: Int
    public let categoryTitle: String
    public let value: Int
}

/// Runs genuine, uncrippled LLM inference for AI contestants.
/// By design, NO method in this service accepts a clue's correct answer—AI contestants
/// only ever see what a human player on stage sees (category, clue prompt, scores, and open tiles).
public final class AIContestantService: Sendable {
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

    // MARK: - Clue Thinking (Regular & Daily Double)

    /// Asks the AI contestant's model to genuinely answer a clue from ONLY the category + prompt.
    public func thinkAboutClue(
        playerName: String,
        category: String,
        cluePrompt: String,
        clueValue: Int,
        round: RoundKind,
        mustAnswer: Bool = false,
        llmConfig: LLMConfig
    ) async -> AIClueThought? {
        let buzzGuidance = mustAnswer
            ? "This is YOUR Daily Double—you MUST set will_buzz=true and give your single best Jeopardy-phrased guess."
            : "Set will_buzz=true if you know the answer or have a strong educated guess. If you genuinely don't know and would risk losing $\(clueValue), set will_buzz=false."

        let systemPrompt = """
        You are \(playerName), a real contestant playing on a Jeopardy!-style trivia show.
        Play at your full natural trivia ability—do not hold back and do not pretend to be dumb.
        \(JeopardyTranscriptInsights.aiBuzzerAndResponseGuidance)
        \(buzzGuidance)
        Format your response concisely as a Jeopardy question (1–3 words after "What is"/"Who is", e.g. "What is Rome?" or "Who is Darwin?").
        Respond with ONLY valid JSON:
        {"will_buzz": true, "confidence": 0.85, "response": "What is ...?"}
        """

        let userPrompt = """
        Round: \(round.displayTitle)
        Category: \(category)
        Value: $\(clueValue)
        Clue: \(cluePrompt)
        """

        do {
            let raw = try await completer(systemPrompt, userPrompt, llmConfig, 0.2, 180)
            return Self.parseClueThought(from: raw, mustAnswer: mustAnswer)
        } catch {
            return nil
        }
    }

    // MARK: - Board Clue Selection

    /// Lets the AI contestant's model pick its next open category and dollar amount.
    public func chooseBoardClue(
        playerName: String,
        openSlots: [AIOpenBoardSlot],
        lastCategoryIndex: Int?,
        round: RoundKind,
        playerScore: Int,
        topOpponentScore: Int,
        llmConfig: LLMConfig
    ) async -> (categoryIndex: Int, clueIndex: Int)? {
        guard !openSlots.isEmpty else { return nil }

        // Group open slots by category for compact prompt
        var byCat: [Int: (title: String, values: [(clueIndex: Int, value: Int)])] = [:]
        for slot in openSlots {
            var entry = byCat[slot.categoryIndex] ?? (slot.categoryTitle, [])
            entry.values.append((slot.clueIndex, slot.value))
            byCat[slot.categoryIndex] = entry
        }
        let boardLines = byCat.keys.sorted().map { cIdx -> String in
            let entry = byCat[cIdx]!
            let vals = entry.values.map { "$\($0.value)(row \($0.clueIndex))" }.joined(separator: ", ")
            let marker = (lastCategoryIndex == cIdx) ? " [current]" : ""
            return "cat \(cIdx)\(marker): \(entry.title) -> \(vals)"
        }.joined(separator: "\n")

        let systemPrompt = """
        You are \(playerName), choosing the next clue on a Jeopardy! board.
        Pick any available category_index and clue_index from the open tiles listed.
        \(JeopardyTranscriptInsights.aiBoardSelectionGuidance)
        You may stay in the current category when riding momentum or switch categories and jump to rows 3–5 (clue_index 2–4) to hunt Daily Doubles and maximize scoring.
        Respond with ONLY valid JSON:
        {"category_index": 0, "clue_index": 0}
        """

        let userPrompt = """
        Round: \(round.displayTitle)
        Your score: $\(playerScore) | Top opponent: $\(topOpponentScore)
        Open tiles:
        \(boardLines)
        """

        do {
            let raw = try await completer(systemPrompt, userPrompt, llmConfig, 0.35, 90)
            if let pick = Self.parseBoardPick(from: raw),
               openSlots.contains(where: { $0.categoryIndex == pick.categoryIndex && $0.clueIndex == pick.clueIndex }) {
                return pick
            }
        } catch {
            // Fall through to nil so caller uses clean deterministic fallback
        }
        return nil
    }

    // MARK: - Daily Double Wager

    /// Lets the AI contestant choose its Daily Double wager seeing ONLY the category and scores.
    public func chooseDailyDoubleWager(
        playerName: String,
        category: String,
        playerScore: Int,
        topOpponentScore: Int,
        maxWager: Int,
        round: RoundKind,
        llmConfig: LLMConfig
    ) async -> Int? {
        let systemPrompt = """
        You are \(playerName) and you just hit a Daily Double on a Jeopardy!-style trivia show!
        \(JeopardyTranscriptInsights.aiDailyDoubleWagerGuidance)
        Based ONLY on your confidence in this category and the current scores, choose an integer wager between 5 and \(maxWager) (prefer clean multiples of $100 or $1,000 unless wagering the exact max).
        Respond with ONLY valid JSON:
        {"wager": 1000}
        """

        let userPrompt = """
        Round: \(round.displayTitle)
        Category: \(category)
        Your score: $\(playerScore)
        Top opponent score: $\(topOpponentScore)
        Allowed wager range: $5 to $\(maxWager)
        """

        do {
            let raw = try await completer(systemPrompt, userPrompt, llmConfig, 0.25, 80)
            if let wager = Self.parseWager(from: raw) {
                return min(max(wager, 5), maxWager)
            }
        } catch {}
        return nil
    }

    // MARK: - Final Peril Wager & Response

    /// Lets the AI contestant choose its Final Peril wager seeing ONLY the category and scores.
    public func chooseFinalWager(
        playerName: String,
        category: String,
        playerScore: Int,
        opponentScores: [Int],
        maxWager: Int,
        llmConfig: LLMConfig
    ) async -> Int? {
        let oppStr = opponentScores.isEmpty ? "None" : opponentScores.map { "$\($0)" }.joined(separator: ", ")
        let systemPrompt = """
        You are \(playerName) playing Final Peril (Final Jeopardy).
        \(JeopardyTranscriptInsights.aiFinalWagerGuidance)
        Choose an integer wager between 0 and \(maxWager) based on the scores and how confident you feel in the category.
        Respond with ONLY valid JSON:
        {"wager": 0}
        """

        let userPrompt = """
        Final Category: \(category)
        Your score: $\(playerScore)
        Opponent scores: \(oppStr)
        Allowed wager range: $0 to $\(maxWager)
        """

        do {
            let raw = try await completer(systemPrompt, userPrompt, llmConfig, 0.2, 80)
            if let wager = Self.parseWager(from: raw) {
                return min(max(wager, 0), maxWager)
            }
        } catch {}
        return nil
    }

    /// Lets the AI contestant genuinely answer Final Peril seeing ONLY category + prompt.
    public func answerFinalClue(
        playerName: String,
        category: String,
        cluePrompt: String,
        llmConfig: LLMConfig
    ) async -> String? {
        let systemPrompt = """
        You are \(playerName) answering Final Peril (Final Jeopardy).
        Give your single best concise Jeopardy-phrased response (1–3 words after "Who is"/"What is", e.g. "Who is Darwin?" or "What is Paris?"). Surnames alone are valid for unambiguous people.
        Respond with ONLY valid JSON:
        {"response": "What is ...?"}
        """

        let userPrompt = """
        Final Category: \(category)
        Final Clue: \(cluePrompt)
        """

        do {
            let raw = try await completer(systemPrompt, userPrompt, llmConfig, 0.2, 160)
            return Self.parseFinalResponse(from: raw)
        } catch {
            return nil
        }
    }

    // MARK: - JSON Parsing Helpers

    public static func extractJSONObject(from raw: String) -> String {
        var cleaned = raw.replacingOccurrences(
            of: #"(?s)<think>.*?</think>"#,
            with: "",
            options: .regularExpression
        )
        cleaned = cleaned
            .replacingOccurrences(of: "```json", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}"), start <= end {
            return String(cleaned[start...end])
        }
        return cleaned
    }

    public static func parseClueThought(from raw: String, mustAnswer: Bool = false) -> AIClueThought? {
        let jsonStr = extractJSONObject(from: raw)
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let response = (obj["response"] as? String ?? obj["answer"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let rawBuzz: Bool = {
            if let b = obj["will_buzz"] as? Bool { return b }
            if let b = obj["willBuzz"] as? Bool { return b }
            if let s = obj["will_buzz"] as? String { return s.lowercased() == "true" }
            return !response.isEmpty
        }()

        let confidence: Double = {
            if let d = obj["confidence"] as? Double { return d }
            if let i = obj["confidence"] as? Int { return Double(i) }
            if let s = obj["confidence"] as? String, let d = Double(s) { return d }
            return rawBuzz ? 0.72 : 0.20
        }()

        let willBuzz = mustAnswer ? true : (rawBuzz && !response.isEmpty)
        let finalResp = response.isEmpty ? "What is ... I'm not sure?" : response
        return AIClueThought(willBuzz: willBuzz, confidence: confidence, response: finalResp)
    }

    public static func parseBoardPick(from raw: String) -> (categoryIndex: Int, clueIndex: Int)? {
        let jsonStr = extractJSONObject(from: raw)
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let cat = (obj["category_index"] as? Int)
            ?? (obj["categoryIndex"] as? Int)
            ?? (obj["category_index"] as? String).flatMap(Int.init)
        let clue = (obj["clue_index"] as? Int)
            ?? (obj["clueIndex"] as? Int)
            ?? (obj["clue_index"] as? String).flatMap(Int.init)
        guard let c = cat, let q = clue else { return nil }
        return (c, q)
    }

    public static func parseWager(from raw: String) -> Int? {
        let jsonStr = extractJSONObject(from: raw)
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let i = obj["wager"] as? Int { return i }
        if let d = obj["wager"] as? Double { return Int(d.rounded()) }
        if let s = obj["wager"] as? String {
            let digits = s.filter { $0.isNumber }
            return Int(digits)
        }
        return nil
    }

    public static func parseFinalResponse(from raw: String) -> String? {
        let jsonStr = extractJSONObject(from: raw)
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let resp = (obj["response"] as? String ?? obj["answer"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return resp.isEmpty ? nil : resp
    }
}
