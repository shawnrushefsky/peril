import Foundation

public struct ClueSelectionMatch: Sendable, Equatable {
    public let categoryIndex: Int
    public let clueIndex: Int
    public let transcript: String
}

/// Parses spoken board picks (e.g. "World Capitals for 600", "Same category for a thousand")
/// and spoken wagers (e.g. "Make it a true Daily Double", "Twelve hundred dollars").
/// Uses a fast zero-latency local parser first, with LLM fallback for conversational phrasing.
public final class VoiceCommandParser: Sendable {
    private let llmClient: LLMClient

    public init(llmClient: LLMClient = LLMClient()) {
        self.llmClient = llmClient
    }

    // MARK: - Spoken Clue Selection

    public func parseClueSelection(
        transcript: String,
        categories: [TriviaCategory],
        lastCategoryIndex: Int?,
        llmConfig: LLMConfig?
    ) async -> ClueSelectionMatch? {
        let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        // 1. Instant local fuzzy parser
        if let local = parseClueLocally(transcript: cleaned, categories: categories, lastCategoryIndex: lastCategoryIndex) {
            return local
        }

        // 2. LLM fallback for natural/colloquial requests
        if let config = llmConfig, config.isConfigured {
            if let aiMatch = try? await parseClueWithLLM(
                transcript: cleaned,
                categories: categories,
                lastCategoryIndex: lastCategoryIndex,
                config: config
            ) {
                return aiMatch
            }
        }
        return nil
    }

    public func parseClueLocally(
        transcript: String,
        categories: [TriviaCategory],
        lastCategoryIndex: Int?
    ) -> ClueSelectionMatch? {
        let lower = transcript.lowercased()
        let normalized = JudgeService.normalizeAnswer(transcript)

        // Extract requested dollar value
        let requestedValue = Self.extractDollarAmount(from: lower)

        // Check for "same category" / "stay there" / "continue"
        let wantsSameCategory = lower.contains("same category")
            || lower.contains("same one")
            || lower.contains("stay there")
            || lower.contains("stick with")
            || lower.contains("keep going")
            || lower.contains("finish the category")
            || lower.contains("next one")

        var bestCatIndex: Int?
        var bestCatScore = 0.0
        var secondBestCatScore = 0.0
        var bestTitleCoverage = 0.0

        if wantsSameCategory, let last = lastCategoryIndex, categories.indices.contains(last),
           categories[last].clues.contains(where: { !$0.isUsed }) {
            bestCatIndex = last
            bestCatScore = 1.0
            bestTitleCoverage = 1.0
        } else {
            // Strip dollar words from transcript before comparing against category titles
            let strippedForCat = Self.stripDollarWords(from: normalized)
            let fillerStopwords: Set<String> = [
                "the", "a", "an", "of", "in", "on", "at", "to", "and", "or", "with", "by", "from", "about", "that", "this"
            ]
            let allSpokenWords = strippedForCat.split(separator: " ").map(String.init)
            let spokenContentWords = allSpokenWords.filter { !fillerStopwords.contains($0) }
            let effectiveSpoken = spokenContentWords.isEmpty ? allSpokenWords : spokenContentWords

            func phoneticKey(_ raw: String) -> String {
                var s = raw.lowercased()
                if s.isEmpty { return "" }
                // Common English silent/homophone consonant & vowel equivalences
                if s.hasPrefix("kn") { s = "n" + s.dropFirst(2) }
                if s.hasPrefix("wr") { s = "r" + s.dropFirst(2) }
                if s.hasPrefix("ps") { s = "s" + s.dropFirst(2) }
                s = s.replacingOccurrences(of: "rh", with: "r")
                s = s.replacingOccurrences(of: "ph", with: "f")
                s = s.replacingOccurrences(of: "wh", with: "w")
                s = s.replacingOccurrences(of: "ck", with: "k")
                s = s.replacingOccurrences(of: "qu", with: "kw")
                // Soft c -> s, hard c -> k
                var cOut = ""
                let chars = Array(s)
                for i in chars.indices {
                    let ch = chars[i]
                    if ch == "c" {
                        let next = (i + 1 < chars.count) ? chars[i + 1] : " "
                        cOut.append("eiy".contains(next) ? "s" : "k")
                    } else if ch == "y" && i > 0 {
                        cOut.append("i")
                    } else {
                        cOut.append(ch)
                    }
                }
                // Collapse repeated adjacent letters (e.g. "tt" -> "t", "ll" -> "l")
                var collapsed = ""
                for ch in cOut {
                    if collapsed.last != ch { collapsed.append(ch) }
                }
                return collapsed
            }

            func wordMatchScore(_ a: String, _ b: String) -> Double {
                if a == b { return 1.0 }
                if min(a.count, b.count) >= 4 && (a.hasPrefix(b) || b.hasPrefix(a)) {
                    return 0.90
                }
                let rawSim = JudgeService.normalizedSimilarity(a, b)
                if rawSim >= 0.78 { return rawSim }
                let pa = phoneticKey(a)
                let pb = phoneticKey(b)
                if min(pa.count, pb.count) >= 3 {
                    if pa == pb { return 0.94 }
                    let pSim = JudgeService.normalizedSimilarity(pa, pb)
                    if pSim >= 0.78 { return pSim * 0.96 }
                }
                return 0.0
            }

            func compoundMatchScore(_ a: String, _ b: String) -> Double {
                // No prefix matching here — a single word ("holiday") must NOT match a two-word pair ("holidaymovies")!
                if a == b { return 1.0 }
                let rawSim = JudgeService.normalizedSimilarity(a, b)
                if rawSim >= 0.78 { return rawSim }
                let pa = phoneticKey(a)
                let pb = phoneticKey(b)
                if min(pa.count, pb.count) >= 5 {
                    if pa == pb { return 0.94 }
                    let pSim = JudgeService.normalizedSimilarity(pa, pb)
                    if pSim >= 0.78 { return pSim * 0.96 }
                }
                return 0.0
            }

            // Build adjacent spoken bigrams so STT splitting a 1-word title (e.g. "sound track" -> "SOUNDTRACK") still matches
            var spokenBigrams: [String] = []
            if allSpokenWords.count >= 2 {
                for i in 0..<(allSpokenWords.count - 1) {
                    spokenBigrams.append(allSpokenWords[i] + allSpokenWords[i + 1])
                }
            }
            let joinedSpoken = allSpokenWords.joined()
            let joinedSpokenPhonetic = phoneticKey(joinedSpoken)

            for (idx, cat) in categories.enumerated() {
                guard cat.clues.contains(where: { !$0.isUsed }) else { continue }
                let normTitle = JudgeService.normalizeAnswer(cat.title)
                if normTitle.isEmpty { continue }

                var score = 0.0
                var titleCoverage = 0.0
                if strippedForCat.contains(normTitle) || normalized.contains(normTitle) {
                    score = 1.0
                    titleCoverage = 1.0
                } else {
                    let titleWords = normTitle.split(separator: " ").map(String.init)
                    var titleWordBest = Array(repeating: 0.0, count: titleWords.count)
                    for (tIdx, tw) in titleWords.enumerated() {
                        let singleBest = allSpokenWords.map { wordMatchScore(tw, $0) }.max() ?? 0.0
                        let bigramBest = spokenBigrams.map { compoundMatchScore(tw, $0) }.max() ?? 0.0
                        titleWordBest[tIdx] = max(singleBest, bigramBest)
                    }

                    // Also match spoken compounds against adjacent title word pairs (e.g. "primetime" -> "rhyme" + "time")
                    var titlePairs: [String] = []
                    if titleWords.count >= 2 {
                        for i in 0..<(titleWords.count - 1) {
                            let pair = titleWords[i] + titleWords[i + 1]
                            titlePairs.append(pair)
                            if let best = allSpokenWords.map({ compoundMatchScore(pair, $0) }).max(), best >= 0.78 {
                                titleWordBest[i] = max(titleWordBest[i], best)
                                titleWordBest[i + 1] = max(titleWordBest[i + 1], best)
                            }
                        }
                    }

                    if !titleWords.isEmpty {
                        titleCoverage = titleWordBest.reduce(0, +) / Double(titleWords.count)
                        score = titleCoverage
                    }
                    let wholeSim = JudgeService.normalizedSimilarity(strippedForCat, normTitle)
                    score = max(score, wholeSim)

                    // Space-stripped & phonetic whole-title similarity (e.g. "primetime" <-> "rhymetime" -> 0.89!)
                    let joinedTitle = titleWords.joined()
                    if joinedSpoken.count >= 4 && joinedTitle.count >= 4 {
                        let rawJoinedSim = JudgeService.normalizedSimilarity(joinedSpoken, joinedTitle)
                        let phonJoinedSim = JudgeService.normalizedSimilarity(joinedSpokenPhonetic, phoneticKey(joinedTitle))
                        let bestJoined = max(rawJoinedSim, phonJoinedSim * 0.96)
                        if bestJoined >= 0.76 {
                            score = max(score, bestJoined)
                            titleCoverage = max(titleCoverage, bestJoined)
                        }
                    }

                    // Spoken-keyword precision boost: lets contestants use authentic Jeopardy shorthand
                    // like "soundtrack 2000" or "sound track 2000" for "HOLIDAY PREP SOUNDTRACK"
                    // or "primetime 400" for "RHYME TIME"!
                    if !effectiveSpoken.isEmpty && !titleWords.isEmpty {
                        var spokenBest = Array(repeating: 0.0, count: effectiveSpoken.count)
                        var substantiveHits = 0
                        for (sIdx, sw) in effectiveSpoken.enumerated() {
                            let singleBest = titleWords.map { wordMatchScore($0, sw) }.max() ?? 0.0
                            let pairBest = titlePairs.map { compoundMatchScore($0, sw) }.max() ?? 0.0
                            spokenBest[sIdx] = max(singleBest, pairBest)
                        }
                        if effectiveSpoken.count >= 2 {
                            for i in 0..<(effectiveSpoken.count - 1) {
                                let merged = effectiveSpoken[i] + effectiveSpoken[i + 1]
                                if let best = titleWords.map({ compoundMatchScore($0, merged) }).max(), best >= 0.80 {
                                    spokenBest[i] = max(spokenBest[i], best)
                                    spokenBest[i + 1] = max(spokenBest[i + 1], best)
                                }
                            }
                        }
                        for (sIdx, sw) in effectiveSpoken.enumerated() {
                            let best = spokenBest[sIdx]
                            if best > 0 && (sw.count >= 4 || (sw.count == 3 && best == 1.0)) {
                                substantiveHits += 1
                            }
                        }
                        let spokenPrecision = spokenBest.reduce(0, +) / Double(effectiveSpoken.count)
                        if spokenPrecision >= 0.75 && substantiveHits >= 1 {
                            let keywordScore = 0.62 + 0.28 * titleCoverage
                            score = max(score, keywordScore)
                        }
                    }
                }

                // Also allow "category 1" / "first category"
                let ordinalWords = ["first", "second", "third", "fourth", "fifth", "sixth"]
                if lower.contains("category \(idx + 1)") || (idx < ordinalWords.count && lower.contains("\(ordinalWords[idx]) category")) {
                    score = max(score, 0.95)
                    titleCoverage = max(titleCoverage, 0.95)
                }

                if score > bestCatScore {
                    secondBestCatScore = bestCatScore
                    bestCatScore = score
                    bestCatIndex = idx
                    bestTitleCoverage = titleCoverage
                } else if score > secondBestCatScore {
                    secondBestCatScore = score
                }
            }
        }

        // If the match relied on a partial shorthand keyword (e.g. just "holiday") and two open categories
        // tie closely, don't guess blindly — let LLM fallback or mic retry clarify!
        if bestTitleCoverage < 0.80 && (bestCatScore - secondBestCatScore) < 0.10 {
            return nil
        }

        guard let catIdx = bestCatIndex, bestCatScore >= 0.45 else {
            return nil
        }

        let clues = categories[catIdx].clues
        // Match exact value if spoken (also accept classic shorthand: "Capitals for 6" -> $600, "for 12" -> $1200)
        if let val = requestedValue {
            if let clueIdx = clues.firstIndex(where: { !$0.isUsed && $0.value == val }) {
                return ClueSelectionMatch(categoryIndex: catIdx, clueIndex: clueIdx, transcript: transcript)
            }
            if val <= 20, let clueIdx = clues.firstIndex(where: { !$0.isUsed && $0.value == val * 100 }) {
                return ClueSelectionMatch(categoryIndex: catIdx, clueIndex: clueIdx, transcript: transcript)
            }
        }

        // Check "top" / "bottom" / "lowest" / "highest" / "finish"
        if lower.contains("bottom") || lower.contains("highest") || lower.contains("most") {
            if let clueIdx = clues.lastIndex(where: { !$0.isUsed }) {
                return ClueSelectionMatch(categoryIndex: catIdx, clueIndex: clueIdx, transcript: transcript)
            }
        }
        if lower.contains("top") || lower.contains("lowest") || lower.contains("next") || lower.contains("finish") {
            if let clueIdx = clues.firstIndex(where: { !$0.isUsed }) {
                return ClueSelectionMatch(categoryIndex: catIdx, clueIndex: clueIdx, transcript: transcript)
            }
        }

        // If only ONE unused clue remains in that category, select it even without a value!
        let remainingIndices = clues.indices.filter { !clues[$0].isUsed }
        if remainingIndices.count == 1 {
            return ClueSelectionMatch(categoryIndex: catIdx, clueIndex: remainingIndices[0], transcript: transcript)
        }

        // If the player was clearly cut off mid-selection OR said "for <garbled word>" where no value parsed,
        // do NOT silently guess the lowest ($200) row — let LLM fallback / mic retry handle it!
        let trimmedWords = lower
            .replacingOccurrences(of: #"[^a-z0-9'\s]"#, with: " ", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        let trailingCutoffWords: Set<String> = ["for", "um", "uh", "umm", "uhh", "the", "a", "dollar", "dollars"]
        let hadTrailingForPhrase: Bool = {
            guard requestedValue == nil, let lastForIdx = trimmedWords.lastIndex(of: "for") else { return false }
            let wordsAfterFor = trimmedWords.count - 1 - lastForIdx
            return wordsAfterFor >= 0 && wordsAfterFor <= 3
        }()
        let endedMidPick = requestedValue == nil && (
            hadTrailingForPhrase || (trimmedWords.last.map { trailingCutoffWords.contains($0) } ?? false)
        )

        // If the player said a clear category name + no value (e.g. "Let's start World Capitals"), pick the lowest remaining
        if requestedValue == nil && !endedMidPick && bestCatScore >= 0.85, let firstUnused = remainingIndices.first {
            return ClueSelectionMatch(categoryIndex: catIdx, clueIndex: firstUnused, transcript: transcript)
        }

        return nil
    }

    private struct LLMCluePickPayload: Codable {
        let categoryIndex: Int?
        let clueIndex: Int?
    }

    private func parseClueWithLLM(
        transcript: String,
        categories: [TriviaCategory],
        lastCategoryIndex: Int?,
        config: LLMConfig
    ) async throws -> ClueSelectionMatch? {
        var boardDesc = ""
        for (cIdx, cat) in categories.enumerated() {
            let openClues = cat.clues.enumerated()
                .filter { !$0.element.isUsed }
                .map { "clueIndex \($0.offset) = $\($0.element.value)" }
                .joined(separator: ", ")
            if !openClues.isEmpty {
                boardDesc += "categoryIndex \(cIdx): \"\(cat.title)\" -> [\(openClues)]\n"
            }
        }

        let lastCatNote = lastCategoryIndex.map { "Last played categoryIndex was \($0) (\"\(categories[$0].title)\")." } ?? ""
        let systemPrompt = """
        Map a trivia contestant's spoken board pick to an available (unused) tile on the board.
        Correct obvious speech-to-text number homophones (e.g. "for sex" or "sex hundred" -> $600, "for ate" -> $800, "for fore" -> $400, "for to" -> $200) and phonetic/compound category slips (e.g. "primetime" or "prime time" -> "RHYME TIME", "sound track" -> "SOUNDTRACK").
        Return ONLY valid JSON: {"categoryIndex": <int or null>, "clueIndex": <int or null>}.
        Only choose from the available unused tiles listed. If unclear or unavailable, return nulls.
        """
        let userPrompt = """
        Available board tiles:
        \(boardDesc)
        \(lastCatNote)
        Player said: "\(transcript)"
        """

        let jsonStr = try await llmClient.completeJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            config: config,
            temperature: 0.0,
            maxTokens: 80
        )
        guard let data = jsonStr.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(LLMCluePickPayload.self, from: data),
              let cIdx = parsed.categoryIndex,
              let qIdx = parsed.clueIndex,
              categories.indices.contains(cIdx),
              categories[cIdx].clues.indices.contains(qIdx),
              !categories[cIdx].clues[qIdx].isUsed else {
            return nil
        }
        return ClueSelectionMatch(categoryIndex: cIdx, clueIndex: qIdx, transcript: transcript)
    }

    // MARK: - Spoken Wager Parsing (Daily Double & Final Peril)

    public func parseWager(
        transcript: String,
        minWager: Int,
        maxWager: Int,
        llmConfig: LLMConfig?
    ) async -> Int? {
        let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        if let local = parseWagerLocally(transcript: cleaned, minWager: minWager, maxWager: maxWager) {
            return local
        }

        if let config = llmConfig, config.isConfigured {
            struct WagerPayload: Codable { let wager: Int? }
            let systemPrompt = """
            Extract the integer dollar wager from a trivia player's spoken utterance.
            Allowed range: \(minWager) to \(maxWager).
            Phrases like "true daily double", "all in", "everything", "the max" mean \(maxWager).
            Return ONLY JSON: {"wager": <int or null>}.
            """
            if let json = try? await llmClient.completeJSON(
                systemPrompt: systemPrompt,
                userPrompt: "Player said: \"\(cleaned)\"",
                config: config,
                temperature: 0.0,
                maxTokens: 60
            ),
               let data = json.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(WagerPayload.self, from: data),
               let w = decoded.wager {
                return min(max(w, minWager), maxWager)
            }
        }
        return nil
    }

    public func parseWagerLocally(transcript: String, minWager: Int, maxWager: Int) -> Int? {
        let lower = transcript.lowercased()

        // Classic Jeopardy phrases
        if lower.contains("true daily double") || lower.contains("all in") || lower.contains("everything")
            || lower.contains("all of it") || lower.contains("maximum") || lower.contains("the max")
            || lower.contains("bet it all") || lower.contains("risk it all") {
            return maxWager
        }
        if lower.contains("minimum") || lower.contains("the min") {
            return minWager
        }
        if lower.contains("zero") || lower.contains("nothing") || lower.contains("none") {
            return minWager
        }
        if lower.contains("half") {
            return min(max(maxWager / 2, minWager), maxWager)
        }

        if let amount = Self.extractDollarAmount(from: lower) {
            return min(max(amount, minWager), maxWager)
        }
        return nil
    }

    // MARK: - Spoken Number & Dollar Extractor

    public static func extractDollarAmount(from lower: String) -> Int? {
        // 1. Direct digits (handles "$1,200", "600", "2000", "1200", and shorthand "for 6")
        let sanitized = lower.replacingOccurrences(of: ",", with: "")
        if let regex = try? NSRegularExpression(pattern: #"\$?\b(\d{1,6})\b"#) {
            let matches = regex.matches(in: sanitized, range: NSRange(sanitized.startIndex..., in: sanitized))
            // Prefer the last number in the utterance (e.g., "Category 2 for 600" -> 600, not 2!)
            if let match = matches.last,
               let range = Range(match.range(at: 1), in: sanitized),
               let num = Int(sanitized[range]) {
                if num <= 20 && lower.contains("hundred") {
                    return num * 100
                }
                if num <= 20 && (lower.contains("thousand") || lower.contains("grand")) {
                    return num * 1000
                }
                return num
            }
        }

        // 2. Spoken English numbers (e.g., "twelve hundred", "one thousand four hundred", "a grand", "six hundred", "two thousand")
        let cleaned = lower
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "?", with: " ")
            .replacingOccurrences(of: "!", with: " ")

        if cleaned.contains("a grand") || cleaned.contains("one grand") {
            return 1000
        }
        if cleaned.contains("two grand") {
            return 2000
        }

        let words = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let small: [String: Int] = [
            "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4,
            "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
            "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
            "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
            "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
            "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
        ]
        // Context-aware STT homophones (e.g. Apple Speech hearing "for six" as "for sex" or "eight" as "ate")
        let contextualHomophones: [String: Int] = [
            "won": 1,
            "to": 2, "too": 2, "tu": 2,
            "for": 4, "fore": 4,
            "sex": 6, "sicks": 6, "sics": 6, "secs": 6, "sixes": 6, "sax": 6,
            "ate": 8, "ait": 8,
            "tin": 10,
            "sexteen": 16
        ]

        var total = 0
        var current = 0
        var foundNumber = false

        for (i, word) in words.enumerated() {
            let prev = (i > 0) ? words[i - 1] : ""
            let next = (i + 1 < words.count) ? words[i + 1] : ""
            let nextIsMultiplier = (next == "hundred" || next == "thousand" || next == "grand" || next == "dollar" || next == "dollars")
            let prevIsValueCue = (prev == "for" || prev == "at")

            if word == "a" {
                if next == "hundred" || next == "thousand" || next == "grand" {
                    current = 1
                    foundNumber = true
                }
                continue
            }
            if let val = small[word] {
                current += val
                foundNumber = true
            } else if let homophoneVal = contextualHomophones[word], (nextIsMultiplier || prevIsValueCue) {
                current += homophoneVal
                foundNumber = true
            } else if word == "hundred" {
                current = max(1, current) * 100
                foundNumber = true
            } else if word == "thousand" || word == "grand" {
                total += max(1, current) * 1000
                current = 0
                foundNumber = true
            } else if word == "and" {
                continue
            } else if foundNumber {
                // Stop accumulating once non-number words appear after a number
                break
            }
        }

        let result = total + current
        return foundNumber && result > 0 ? result : nil
    }

    private static func stripDollarWords(from normalized: String) -> String {
        let dropWords: Set<String> = [
            "for", "dollars", "dollar", "hundred", "thousand", "grand",
            "two", "four", "six", "eight", "ten", "twelve", "sixteen", "twenty", "one",
            "200", "400", "600", "800", "1000", "1200", "1600", "2000",
            "please", "ill", "take", "give", "me", "lets", "do", "try", "go", "with", "pick", "uh", "um", "okay", "category"
        ]
        let homophoneDrop: Set<String> = ["sex", "sicks", "sics", "secs", "sixes", "sax", "sexteen", "ate", "ait", "fore"]
        let tokens = normalized.split(separator: " ").map(String.init)
        var kept: [String] = []
        for (i, tok) in tokens.enumerated() {
            if dropWords.contains(tok) { continue }
            let prev = i > 0 ? tokens[i - 1] : ""
            let next = i + 1 < tokens.count ? tokens[i + 1] : ""
            if homophoneDrop.contains(tok) && (prev == "for" || next == "hundred" || next == "thousand" || next == "dollars" || next == "dollar") {
                continue
            }
            kept.append(tok)
        }
        return kept.joined(separator: " ")
    }
}
