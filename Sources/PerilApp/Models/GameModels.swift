import Foundation

// MARK: - Trivia Board Data Models

public enum RoundKind: String, Codable, Sendable, CaseIterable {
    case single = "single"
    case double = "double"
    case final = "final"

    public var displayTitle: String {
        switch self {
        case .single: return "PERIL!"
        case .double: return "DOUBLE PERIL!"
        case .final: return "FINAL PERIL!"
        }
    }

    public var baseValues: [Int] {
        switch self {
        case .single: return [200, 400, 600, 800, 1000]
        case .double: return [400, 800, 1200, 1600, 2000]
        case .final: return []
        }
    }

    public var maxDailyDoubleMinimum: Int {
        switch self {
        case .single: return 1000
        case .double: return 2000
        case .final: return 0
        }
    }
}

public enum ClueMediaKind: String, Codable, Sendable, Equatable {
    case photo = "photo"
    case audio = "audio"
}

public struct ClueMedia: Codable, Sendable, Equatable {
    public var kind: ClueMediaKind
    public var caption: String?
    public var wikipediaTitle: String?
    public var imageURL: String?
    public var melodyNotes: String?
    public var melodyInstrument: String?
    public var audioPrompt: String?

    public init(
        kind: ClueMediaKind,
        caption: String? = nil,
        wikipediaTitle: String? = nil,
        imageURL: String? = nil,
        melodyNotes: String? = nil,
        melodyInstrument: String? = nil,
        audioPrompt: String? = nil
    ) {
        self.kind = kind
        self.caption = caption
        self.wikipediaTitle = wikipediaTitle
        self.imageURL = imageURL
        self.melodyNotes = melodyNotes
        self.melodyInstrument = melodyInstrument
        self.audioPrompt = audioPrompt
    }
}

public struct Clue: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var value: Int
    public var prompt: String
    public var answer: String
    public var acceptableAnswers: [String]
    public var isDailyDouble: Bool
    public var isUsed: Bool
    public var media: ClueMedia?
    /// Optional pre-authored, factually verified trivia tidbit written by the smart Board Writer model
    /// so smaller/faster local live judges can deliver crisp, hallucination-free Jeopardy! micro-banter.
    public var hostTidbit: String?
    /// Optional pre-authored templated host confirmation written by the smart Board Writer model
    /// (supports `{player}`, e.g. "Yes, {player} — the only planet that rotates backward.").
    public var hostCorrectLine: String?
    /// Optional pre-authored triple-stumper / final reveal line written by the smart Board Writer model.
    public var hostNoWinnerLine: String?

    public init(
        id: String = UUID().uuidString,
        value: Int,
        prompt: String,
        answer: String,
        acceptableAnswers: [String] = [],
        isDailyDouble: Bool = false,
        isUsed: Bool = false,
        media: ClueMedia? = nil,
        hostTidbit: String? = nil,
        hostCorrectLine: String? = nil,
        hostNoWinnerLine: String? = nil
    ) {
        self.id = id
        self.value = value
        self.prompt = prompt
        self.answer = answer
        self.acceptableAnswers = acceptableAnswers
        self.isDailyDouble = isDailyDouble
        self.isUsed = isUsed
        self.media = media
        let cleanTidbit = hostTidbit?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hostTidbit = (cleanTidbit?.isEmpty == false) ? cleanTidbit : nil
        let cleanCorrect = hostCorrectLine?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hostCorrectLine = (cleanCorrect?.isEmpty == false) ? cleanCorrect : nil
        let cleanNoWinner = hostNoWinnerLine?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hostNoWinnerLine = (cleanNoWinner?.isEmpty == false) ? cleanNoWinner : nil
    }
}

public struct TriviaCategory: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var title: String
    public var subtitle: String?
    public var clues: [Clue]
    /// Optional short dry broadcast quip authored by the smart Board Writer model (e.g. "Passport stamped.")
    /// for the live host to drop when a player dominates or sweeps this category.
    public var hostQuip: String?

    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String? = nil,
        clues: [Clue],
        hostQuip: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.clues = clues
        let cleanQuip = hostQuip?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hostQuip = (cleanQuip?.isEmpty == false) ? cleanQuip : nil
    }

    /// Returns the explicit category rule note if present, or automatically infers one for classic
    /// Jeopardy wordplay categories (e.g. `"PER"-FECT WORDS`, `BEFORE & AFTER`, `4-LETTER WORDS`, `RHYME TIME`).
    public var resolvedRuleNote: String? {
        if let sub = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty {
            return sub
        }

        let upper = title.uppercased()

        // 1. Quoted letters/substring in title (e.g. "\"PER\"-FECT WORDS", "STARTS WITH \"B\"", "\"CAT\" WALK")
        let quotePatterns = [#""([A-Z]{1,5})""#, #"“([A-Z]{1,5})”"#, #"'([A-Z]{1,5})'"#]
        for pattern in quotePatterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: upper, range: NSRange(upper.startIndex..., in: upper)),
               match.numberOfRanges >= 2,
               let range = Range(match.range(at: 1), in: upper) {
                let token = String(upper[range])
                let spokenToken = token.count <= 4 ? token.map(String.init).joined(separator: ", ") : token
                let letterWord = token.count == 1 ? "the letter \(spokenToken)" : "the letters \(spokenToken)"

                let normalizedAnswers = clues.map { clue -> String in
                    var a = clue.answer.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
                    for art in ["THE ", "A ", "AN "] where a.hasPrefix(art) {
                        a = String(a.dropFirst(art.count))
                    }
                    return a
                }
                let threshold = max(1, normalizedAnswers.count - 1)
                let allStart = !normalizedAnswers.isEmpty && normalizedAnswers.filter { $0.hasPrefix(token) }.count >= threshold
                let allEnd = !normalizedAnswers.isEmpty && normalizedAnswers.filter { $0.hasSuffix(token) }.count >= threshold

                if upper.contains("START") || upper.contains("BEGIN") || allStart {
                    return "Each correct response begins with \(letterWord)."
                } else if upper.contains("END") || allEnd {
                    return "Each correct response ends with \(letterWord)."
                } else {
                    return "Each correct response contains \(letterWord)."
                }
            }
        }

        // 2. Classic Jeopardy structural wordplay categories
        if upper.contains("BEFORE & AFTER") || upper.contains("BEFORE AND AFTER") {
            return "Combine two familiar names or phrases that share an overlapping word."
        }
        if upper.contains("RHYME TIME") || upper.contains("RHYMING") {
            return "Each correct response is a pair of rhyming words."
        }
        if let regex = try? NSRegularExpression(pattern: #"\b([3-9]|1[0-5])[\s-]LETTER\s+WORDS?\b"#),
           let match = regex.firstMatch(in: upper, range: NSRange(upper.startIndex..., in: upper)),
           match.numberOfRanges >= 2,
           let range = Range(match.range(at: 1), in: upper) {
            let n = String(upper[range])
            return "Every correct response is a \(n)-letter word."
        }
        if upper.contains("ANAGRAM") {
            return "Rearrange the letters in each clue to find the correct response."
        }
        if upper.contains("HOMOPHONE") || upper.contains("SOUNDS LIKE") {
            return "Each clue points to words that sound alike."
        }
        if upper.contains("PALINDROME") {
            return "Every correct response is a palindrome reading the same forward and backward."
        }
        if upper.contains("DOUBLE LETTER") {
            return "Every correct response contains consecutive doubled letters."
        }
        if upper.contains("SILENT LETTER") {
            return "Every correct response features a silent letter."
        }
        if upper.contains("COMMON BOND") {
            return "Name what the three items in each clue have in common."
        }
        if upper == "INITIALS" || upper.contains("ACRONYM") {
            return "Every correct response is a well-known set of initials or acronym."
        }
        if upper.contains("NUMBER, PLEASE") || upper.contains("BY THE NUMBERS") {
            return "Every correct response in this category is a number."
        }
        if upper.contains("IN THE CLUE") {
            return "Pay close attention—each correct response is hiding right inside the clue."
        }

        return nil
    }

    /// Spoken broadcast introduction for this category (title + optional rule explanation).
    public var spokenIntroduction: String {
        if let note = resolvedRuleNote {
            return "\(title). \(note)"
        }
        return title
    }
}

public struct FinalClue: Codable, Sendable, Equatable {
    public var category: String
    public var prompt: String
    public var answer: String
    public var acceptableAnswers: [String]

    public init(
        category: String,
        prompt: String,
        answer: String,
        acceptableAnswers: [String] = []
    ) {
        self.category = category
        self.prompt = prompt
        self.answer = answer
        self.acceptableAnswers = acceptableAnswers
    }
}

/// Bundled templated broadcast dialogue script authored by the smart Board Writer model
/// and stored directly inside `GameBoard`, so fast/small live models can do ONLY judging
/// (`{"verdict": ..., "confidence": ...}`) while all spoken host lines come from crisp `{player}` templates!
public struct BoardDialogueHelpers: Codable, Sendable, Equatable {
    /// Optional crisp 1-sentence host opening welcome tailored to the board's vibe (roster-neutral, never names categories).
    public var openingIntro: String?
    /// Crisp 1-sentence host segue into Double Peril tailored to the board's vibe (supports `{selector}`, never names categories).
    public var doubleRoundIntro: String?
    /// Crisp 1-sentence Final Peril stage-setter tailored to the board's finale.
    public var finalPerilTeaser: String?
    /// Optional extra category-level dry quips keyed by UPPERCASED category title (supports `{player}`).
    public var categoryQuips: [String: String]
    /// Varied crisp confirmations with `{player}` (e.g. "Right you are, {player}.").
    public var correctPool: [String]
    /// Varied spoiler-free miss lines when rebounds remain with `{player}` (e.g. "No, sorry, {player}.").
    public var incorrectReboundPool: [String]
    /// Varied miss + answer reveal templates when no rebounds remain with `{player}` & `{answer}`.
    public var incorrectFinalPool: [String]
    /// Varied triple-stumper answer reveals with `{answer}`.
    public var noWinnerPool: [String]
    /// Single Peril phrasing reminder templates with `{player}`.
    public var phrasingWarningPool: [String]
    /// "Be more specific" follow-up templates with `{player}`.
    public var beMoreSpecificPool: [String]
    /// Premature mic cutoff rescue templates with `{player}`.
    public var cutoffRescuePool: [String]
    /// Out-of-the-negatives celebration templates with `{player}` & `{score}`.
    public var outOfNegativesPool: [String]
    /// Full-game narrative commentary templates keyed by `NarrativeMotifKind.rawValue`
    /// using `{player}`, `{rival}`, `{category}`, `{count}`, `{gap}`, `{score}`, `{round}`.
    public var narrativeTemplates: [String: String]
    /// `HostProfile.personaSourceSignature` this dialogue script was authored for (nil = classic broadcast style).
    public var personaSignature: String?

    public init(
        openingIntro: String? = nil,
        doubleRoundIntro: String? = nil,
        finalPerilTeaser: String? = nil,
        categoryQuips: [String: String] = [:],
        correctPool: [String] = [],
        incorrectReboundPool: [String] = [],
        incorrectFinalPool: [String] = [],
        noWinnerPool: [String] = [],
        phrasingWarningPool: [String] = [],
        beMoreSpecificPool: [String] = [],
        cutoffRescuePool: [String] = [],
        outOfNegativesPool: [String] = [],
        narrativeTemplates: [String: String] = [:],
        personaSignature: String? = nil
    ) {
        let cleanOpening = openingIntro?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDouble = doubleRoundIntro?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFinal = finalPerilTeaser?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSig = personaSignature?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.openingIntro = (cleanOpening?.isEmpty == false) ? cleanOpening : nil
        self.doubleRoundIntro = (cleanDouble?.isEmpty == false) ? cleanDouble : nil
        self.finalPerilTeaser = (cleanFinal?.isEmpty == false) ? cleanFinal : nil
        self.personaSignature = (cleanSig?.isEmpty == false) ? cleanSig : nil

        var normalizedQuips: [String: String] = [:]
        for (k, v) in categoryQuips {
            let ck = k.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let cv = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ck.isEmpty && !cv.isEmpty { normalizedQuips[ck] = cv }
        }
        self.categoryQuips = normalizedQuips

        func cleanPool(_ items: [String]) -> [String] {
            var seen = Set<String>()
            var out: [String] = []
            for item in items {
                let c = item.trimmingCharacters(in: .whitespacesAndNewlines)
                if !c.isEmpty && seen.insert(c).inserted { out.append(c) }
            }
            return out
        }

        self.correctPool = cleanPool(correctPool)
        self.incorrectReboundPool = cleanPool(incorrectReboundPool)
        self.incorrectFinalPool = cleanPool(incorrectFinalPool)
        self.noWinnerPool = cleanPool(noWinnerPool)
        self.phrasingWarningPool = cleanPool(phrasingWarningPool)
        self.beMoreSpecificPool = cleanPool(beMoreSpecificPool)
        self.cutoffRescuePool = cleanPool(cutoffRescuePool)
        self.outOfNegativesPool = cleanPool(outOfNegativesPool)

        var normalizedNarratives: [String: String] = [:]
        for (k, v) in narrativeTemplates {
            let ck = k.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cv = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ck.isEmpty && !cv.isEmpty { normalizedNarratives[ck] = cv }
        }
        self.narrativeTemplates = normalizedNarratives
    }

    private enum CodingKeys: String, CodingKey {
        case openingIntro, doubleRoundIntro, finalPerilTeaser, categoryQuips
        case correctPool, incorrectReboundPool, incorrectFinalPool, noWinnerPool
        case phrasingWarningPool, beMoreSpecificPool, cutoffRescuePool, outOfNegativesPool
        case narrativeTemplates, personaSignature
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            openingIntro: try c.decodeIfPresent(String.self, forKey: .openingIntro),
            doubleRoundIntro: try c.decodeIfPresent(String.self, forKey: .doubleRoundIntro),
            finalPerilTeaser: try c.decodeIfPresent(String.self, forKey: .finalPerilTeaser),
            categoryQuips: try c.decodeIfPresent([String: String].self, forKey: .categoryQuips) ?? [:],
            correctPool: try c.decodeIfPresent([String].self, forKey: .correctPool) ?? [],
            incorrectReboundPool: try c.decodeIfPresent([String].self, forKey: .incorrectReboundPool) ?? [],
            incorrectFinalPool: try c.decodeIfPresent([String].self, forKey: .incorrectFinalPool) ?? [],
            noWinnerPool: try c.decodeIfPresent([String].self, forKey: .noWinnerPool) ?? [],
            phrasingWarningPool: try c.decodeIfPresent([String].self, forKey: .phrasingWarningPool) ?? [],
            beMoreSpecificPool: try c.decodeIfPresent([String].self, forKey: .beMoreSpecificPool) ?? [],
            cutoffRescuePool: try c.decodeIfPresent([String].self, forKey: .cutoffRescuePool) ?? [],
            outOfNegativesPool: try c.decodeIfPresent([String].self, forKey: .outOfNegativesPool) ?? [],
            narrativeTemplates: try c.decodeIfPresent([String: String].self, forKey: .narrativeTemplates) ?? [:],
            personaSignature: try c.decodeIfPresent(String.self, forKey: .personaSignature)
        )
    }

    public var isEmpty: Bool {
        openingIntro == nil
            && doubleRoundIntro == nil
            && finalPerilTeaser == nil
            && categoryQuips.isEmpty
            && correctPool.isEmpty
            && incorrectReboundPool.isEmpty
            && incorrectFinalPool.isEmpty
            && noWinnerPool.isEmpty
            && narrativeTemplates.isEmpty
    }

    public var hasTemplatedDialoguePools: Bool {
        !correctPool.isEmpty && !incorrectReboundPool.isEmpty
    }

    public func matchesPersona(_ hostProfile: HostProfile) -> Bool {
        if let sig = personaSignature, !sig.isEmpty {
            return sig.lowercased() == hostProfile.personaSourceSignature.lowercased()
                || (sig.lowercased().hasPrefix("\(hostProfile.preset.rawValue)|") && hostProfile.preset == .classic && hostProfile.usesStandardBroadcastStyle)
        }
        return hostProfile.usesStandardBroadcastStyle || hostProfile.preset == .classic
    }

    public func quip(forCategory title: String) -> String? {
        categoryQuips[title.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()]
    }

    /// Handcrafted persona-matched templated dialogue script used as fallback for bundled/offline boards
    /// or any template slots omitted during generation, enabling 100% Judge-Only Mode for all 7 host personas.
    public static func defaultScript(for hostProfile: HostProfile) -> BoardDialogueHelpers {
        let baseNarratives: [String: String] = [
            "streak": "That's {count} in a row for {player}!",
            "cat_sweep": "Five for five — {player} runs {category}!",
            "cat_near_sweep": "Four out of five in {category} for {player}.",
            "cat_perfect3": "Three for three in {category}, {player}.",
            "cat_specialist": "{player} is thriving in {category} at {count}!",
            "duel": "Steady back and forth between {player} and {rival}!",
            "lead_seesaw": "Lead change number {count} — {player} moves back in front.",
            "first_on_board": "{player} is on the board!",
            "cold_snap": "Back in the groove, {player}.",
            "tight_race": "Tight race — {gap} separating {player} and {rival}.",
            "pulling_away": "{player} is starting to pull away.",
            "cat_kryptonite": "{category} has been a rough spot for {player}.",
            "lead_drop": "That miss drops {player} behind {rival}.",
            "round_pacing": "Just three clues left in {round}."
        ]

        switch hostProfile.preset {
        case .classic, .custom:
            return BoardDialogueHelpers(
                correctPool: [
                    "Yes, {player}.",
                    "Correct, {player}.",
                    "Right you are, {player}.",
                    "That's it, {player}.",
                    "Good, {player} — your board.",
                    "You got it, {player}.",
                    "Spot on — go again, {player}."
                ],
                incorrectReboundPool: [
                    "No, sorry, {player}.",
                    "Not quite, {player}.",
                    "Sorry, {player} — anyone else?",
                    "No, that's not it, {player}.",
                    "Incorrect, {player}."
                ],
                incorrectFinalPool: [
                    "No, sorry, {player} — we were looking for {answer}.",
                    "Not quite, {player}. We needed {answer}.",
                    "Sorry, {player} — the correct response is {answer}."
                ],
                noWinnerPool: [
                    "Nobody? We were looking for {answer}.",
                    "Time's up — that one was {answer}.",
                    "Tough clue — we needed {answer}."
                ],
                phrasingWarningPool: [
                    "We'll give you that one, {player} — just remember your phrasing next time.",
                    "That's right, {player}, though don't forget to phrase it as a question next time."
                ],
                beMoreSpecificPool: [
                    "Be more specific, {player}.",
                    "Can you be more specific, {player}?"
                ],
                cutoffRescuePool: [
                    "Go ahead, {player} — finish your answer.",
                    "Keep going, {player} — mic is still open."
                ],
                outOfNegativesPool: [
                    "Yes, {player} — out of the red and up to {score}!",
                    "Right you are, {player} — back in the black at {score}!"
                ],
                narrativeTemplates: baseNarratives,
                personaSignature: hostProfile.personaSourceSignature
            )
        case .ghost:
            return BoardDialogueHelpers(
                correctPool: [
                    "Splendidly answered from beyond the veil, {player}.",
                    "Correct, {player} — a hauntingly sharp response.",
                    "Quite right, {player}. The board remains yours.",
                    "Well played, mortal {player}."
                ],
                incorrectReboundPool: [
                    "Alas, {player} — a chilling miss.",
                    "Not quite, {player}. Dare another mortal try?",
                    "No, {player} — the spirits shake their heads."
                ],
                incorrectFinalPool: [
                    "Alas, {player} — we sought {answer}.",
                    "No, {player}. The spectral answer was {answer}."
                ],
                noWinnerPool: [
                    "Dead silence! We were looking for {answer}.",
                    "No takers from the living — that one was {answer}."
                ],
                phrasingWarningPool: [
                    "I shall grant it, {player}, though Victorian etiquette demands a question next time."
                ],
                beMoreSpecificPool: ["Be more specific, {player}."],
                cutoffRescuePool: ["Speak up from the shadows, {player} — finish your thought."],
                outOfNegativesPool: ["Splendid, {player} — you've risen out of the red to {score}!"],
                narrativeTemplates: baseNarratives,
                personaSignature: hostProfile.personaSourceSignature
            )
        case .pirate:
            return BoardDialogueHelpers(
                correctPool: [
                    "Aye, {player} — right on course!",
                    "Dead right, {player}! The helm is yours.",
                    "Well navigated, {player}.",
                    "Spot on, {player} — claim your treasure!"
                ],
                incorrectReboundPool: [
                    "Nay, {player} — off course there.",
                    "Afraid not, {player}. Any other hands on deck?",
                    "Missed the mark, {player}."
                ],
                incorrectFinalPool: [
                    "Nay, {player} — the chart called for {answer}.",
                    "Off course, {player} — we were after {answer}."
                ],
                noWinnerPool: [
                    "All hands stumped! We were looking for {answer}.",
                    "Becalmed on that one — it was {answer}."
                ],
                phrasingWarningPool: [
                    "Aye, I'll grant the booty, {player} — just phrase it as a question next time!"
                ],
                beMoreSpecificPool: ["Chart it sharper, {player} — be more specific!"],
                cutoffRescuePool: ["Speak clear over the wind, {player} — finish that!"],
                outOfNegativesPool: ["Aye, {player} — back above the waterline at {score}!"],
                narrativeTemplates: baseNarratives,
                personaSignature: hostProfile.personaSourceSignature
            )
        case .rhyming:
            return BoardDialogueHelpers(
                correctPool: [
                    "Right you are, {player}, sharp and true — the board belongs once more to you!",
                    "Correct, {player}, you hit the mark — you've lit tonight's trivia spark!",
                    "Well done, {player}, that answer's gold — pick the next clue, brave and bold!"
                ],
                incorrectReboundPool: [
                    "Not quite right, {player}, sorry to say — does another player know the way?",
                    "No, {player}, that missed the beat — who else is ready to compete?"
                ],
                incorrectFinalPool: [
                    "Sorry, {player}, that's not the key — {answer} is what we hoped to see.",
                    "Not quite, {player}, though nice try — {answer} was the answer nigh."
                ],
                noWinnerPool: [
                    "Silence falls across the stage — {answer} was on the page!",
                    "Time has ticked and slipped away — {answer} won the day!"
                ],
                phrasingWarningPool: [
                    "We'll count it, {player}, this single time — phrase as a question next in line!"
                ],
                beMoreSpecificPool: ["A bit too broad, {player}, let's be clear — give us a sharper answer here!"],
                cutoffRescuePool: ["Cut off too soon, {player}, don't despair — finish your answer on the air!"],
                outOfNegativesPool: ["Well done, {player}, no more in red — you're at {score} with the board ahead!"],
                narrativeTemplates: baseNarratives,
                personaSignature: hostProfile.personaSourceSignature
            )
        case .noir:
            return BoardDialogueHelpers(
                correctPool: [
                    "That checks out, {player}.",
                    "Right on the money, {player}. Your lead.",
                    "Clean hit, {player}. Pick your next lead.",
                    "Case closed, {player}."
                ],
                incorrectReboundPool: [
                    "Cold trail, {player}.",
                    "Not buying it, {player}. Anybody else?",
                    "Wrong suspect, {player}."
                ],
                incorrectFinalPool: [
                    "Dead end, {player} — we were looking for {answer}.",
                    "No dice, {player}. The real answer was {answer}."
                ],
                noWinnerPool: [
                    "Nobody cracked it — the answer was {answer}.",
                    "Cold case. We were looking for {answer}."
                ],
                phrasingWarningPool: [
                    "I'll let it slide once, {player} — next time give it to me as a question."
                ],
                beMoreSpecificPool: ["Narrow it down, {player} — be more specific."],
                cutoffRescuePool: ["Don't trail off, {player} — finish your statement."],
                outOfNegativesPool: ["That's the ticket, {player} — out of the red and sitting at {score}."],
                narrativeTemplates: baseNarratives,
                personaSignature: hostProfile.personaSourceSignature
            )
        case .shakespeare:
            return BoardDialogueHelpers(
                correctPool: [
                    "Well struck, {player}! The stage is thine.",
                    "True words, {player} — most nobly answered.",
                    "Aye, {player}, thou hast the truth of it.",
                    "Bravo, {player}! Command the board anew."
                ],
                incorrectReboundPool: [
                    "Alas, {player}, 'tis wide of the mark.",
                    "Nay, {player} — shall another challenger speak?",
                    "Not so, good {player}."
                ],
                incorrectFinalPool: [
                    "Alas, {player} — the answer we sought was {answer}.",
                    "Nay, {player}; 'twas {answer} all along."
                ],
                noWinnerPool: [
                    "All tongues are still! The answer was {answer}.",
                    "A riddle uncracked — we sought {answer}."
                ],
                phrasingWarningPool: [
                    "We grant thee mercy once, {player} — frame thy next reply as a question!"
                ],
                beMoreSpecificPool: ["Speak with finer aim, {player} — be more specific!"],
                cutoffRescuePool: ["Stay thy exit, {player} — complete thy verse!"],
                outOfNegativesPool: ["Well struck, {player}! Out of the red and risen to {score}!"],
                narrativeTemplates: baseNarratives,
                personaSignature: hostProfile.personaSourceSignature
            )
        }
    }
}

public struct GameBoard: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var title: String
    public var description: String
    public var difficulty: String
    public var isBundled: Bool
    public var createdAt: Date
    public var singleRound: [TriviaCategory]
    public var doubleRound: [TriviaCategory]
    public var finalClue: FinalClue
    public var seriesId: String?
    public var seriesTitle: String?
    public var seriesIndex: Int?
    public var seriesTotal: Int?
    public var dialogueHelpers: BoardDialogueHelpers?
    public var generationCost: APICost?

    public init(
        id: String = UUID().uuidString,
        title: String,
        description: String,
        difficulty: String = "Classic",
        isBundled: Bool = false,
        createdAt: Date = Date(),
        singleRound: [TriviaCategory],
        doubleRound: [TriviaCategory],
        finalClue: FinalClue,
        seriesId: String? = nil,
        seriesTitle: String? = nil,
        seriesIndex: Int? = nil,
        seriesTotal: Int? = nil,
        dialogueHelpers: BoardDialogueHelpers? = nil
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.difficulty = difficulty
        self.isBundled = isBundled
        self.createdAt = createdAt
        self.singleRound = singleRound
        self.doubleRound = doubleRound
        self.finalClue = finalClue
        self.seriesId = seriesId
        self.seriesTitle = seriesTitle
        self.seriesIndex = seriesIndex
        self.seriesTotal = seriesTotal
        self.dialogueHelpers = (dialogueHelpers?.isEmpty == false) ? dialogueHelpers : nil
    }

    /// Resolves a category's pre-authored host quip (checking `TriviaCategory.hostQuip` first, then `dialogueHelpers`).
    public func hostQuip(forCategory title: String) -> String? {
        let key = title.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let cat = (singleRound + doubleRound).first(where: { $0.title.uppercased() == key }),
           let q = cat.hostQuip, !q.isEmpty {
            return q
        }
        return dialogueHelpers?.quip(forCategory: key)
    }

    public var totalClueCount: Int {
        singleRound.reduce(0) { $0 + $1.clues.count }
            + doubleRound.reduce(0) { $0 + $1.clues.count }
            + 1
    }
}

// MARK: - Player Models

/// Controls only an AI contestant's human-like buzzer reflex window — never artificially
/// limits or handicaps the AI model's trivia knowledge.
public enum AIPlayerDifficulty: String, Codable, CaseIterable, Identifiable, Sendable {
    case casual
    case club
    case champion

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .casual: return "Relaxed Buzzer"
        case .club: return "Balanced Buzzer"
        case .champion: return "Quick Draw"
        }
    }

    public var shortBadge: String {
        switch self {
        case .casual: return "Relaxed"
        case .club: return "Balanced"
        case .champion: return "Quick"
        }
    }

    /// Fallback accuracy used ONLY when zero local/cloud LLMs are configured at all.
    public var baseKnowledgeRate: Double {
        switch self {
        case .casual: return 0.50
        case .club: return 0.68
        case .champion: return 0.84
        }
    }

    /// Fallback bluff rate used ONLY when zero local/cloud LLMs are configured at all.
    public var bluffBuzzRate: Double {
        switch self {
        case .casual: return 0.16
        case .club: return 0.14
        case .champion: return 0.10
        }
    }

    /// Human-like buzzer reaction window (milliseconds) after buzzers open.
    /// Higher model confidence shifts toward the faster end of the range.
    public var reactionRangeMs: ClosedRange<Int> {
        switch self {
        case .casual: return 1250...2850
        case .club: return 650...1650
        case .champion: return 280...920
        }
    }
}

public struct AIPlayerPreset: Sendable, Equatable {
    public let name: String
    public let occupation: String
    public let colorHex: String
    public let gender: String

    public static let roster: [AIPlayerPreset] = [
        AIPlayerPreset(name: "Kenji", occupation: "Archivist from Portland, Oregon", colorHex: "#00D2FF", gender: "Male"),
        AIPlayerPreset(name: "Margo", occupation: "Crossword editor from Chicago, Illinois", colorHex: "#FF5A7E", gender: "Female"),
        AIPlayerPreset(name: "Devon", occupation: "History teacher from Austin, Texas", colorHex: "#4EE198", gender: "Male"),
        AIPlayerPreset(name: "Nadia", occupation: "Marine biologist from Monterey, California", colorHex: "#B47BFF", gender: "Female"),
        AIPlayerPreset(name: "Arthur", occupation: "Bookshop owner from Burlington, Vermont", colorHex: "#FF944D", gender: "Male"),
        AIPlayerPreset(name: "Priya", occupation: "Astrophysics grad student from Pasadena, California", colorHex: "#F5B700", gender: "Female")
    ]

    public static func preferredGender(forName name: String) -> String? {
        roster.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.gender
    }
}

public struct Player: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var spokenName: String?
    public var occupation: String?
    public var colorHex: String
    public var score: Int
    public var isConnected: Bool
    public var signatureDataURL: String?
    public var usedSingleRoundPhrasingWarning: Bool
    public var stats: PlayerStats
    public var isAI: Bool
    public var aiDifficulty: AIPlayerDifficulty?
    public var aiLLMProvider: LLMProviderKind?
    public var aiLLMModel: String?

    public var aiModelShortLabel: String? {
        guard isAI else { return nil }
        let trimmed = aiLLMModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        }
        return aiLLMProvider?.shortLabel
    }

    public var effectiveSpokenName: String {
        let trimmed = spokenName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? name : trimmed
    }

    public var hasOccupation: Bool {
        let trimmed = occupation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !trimmed.isEmpty
    }

    /// Formats the player's career/bio into classic broadcast announcer phrasing
    /// (e.g. "Software engineer from Seattle" -> "A software engineer from Seattle",
    /// "AI researcher" -> "An AI researcher", "From Austin, Texas" -> "From Austin, Texas").
    public var formattedOccupationPhrase: String? {
        Self.formatOccupationPhrase(occupation, capitalizeStart: true)
    }

    /// Same broadcast phrase with a lowercase lead-in for "...and a software engineer from Seattle".
    public var formattedOccupationPhraseLowercased: String? {
        Self.formatOccupationPhrase(occupation, capitalizeStart: false)
    }

    public static func expandIntroAbbreviations(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        func regexReplace(
            _ input: String,
            pattern: String,
            options: NSRegularExpression.Options = [],
            transform: ([String?]) -> String
        ) -> String {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return input }
            let ns = input as NSString
            let matches = regex.matches(in: input, options: [], range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { return input }
            var out = input
            for match in matches.reversed() {
                var groups: [String?] = []
                for idx in 0..<match.numberOfRanges {
                    let r = match.range(at: idx)
                    groups.append(r.location != NSNotFound ? ns.substring(with: r) : nil)
                }
                let replacement = transform(groups)
                if let swiftRange = Range(match.range, in: out) {
                    out.replaceSubrange(swiftRange, with: replacement)
                }
            }
            return out
        }

        let regionCodes: [String: String] = [
            // US States & Territories
            "AL": "Alabama", "AK": "Alaska", "AZ": "Arizona", "AR": "Arkansas", "CA": "California",
            "CO": "Colorado", "CT": "Connecticut", "DE": "Delaware", "FL": "Florida", "GA": "Georgia",
            "HI": "Hawaii", "ID": "Idaho", "IL": "Illinois", "IN": "Indiana", "IA": "Iowa",
            "KS": "Kansas", "KY": "Kentucky", "LA": "Louisiana", "ME": "Maine", "MD": "Maryland",
            "MA": "Massachusetts", "MI": "Michigan", "MN": "Minnesota", "MS": "Mississippi", "MO": "Missouri",
            "MT": "Montana", "NE": "Nebraska", "NV": "Nevada", "NH": "New Hampshire", "NJ": "New Jersey",
            "NM": "New Mexico", "NY": "New York", "NC": "North Carolina", "ND": "North Dakota", "OH": "Ohio",
            "OK": "Oklahoma", "OR": "Oregon", "PA": "Pennsylvania", "RI": "Rhode Island", "SC": "South Carolina",
            "SD": "South Dakota", "TN": "Tennessee", "TX": "Texas", "UT": "Utah", "VT": "Vermont",
            "VA": "Virginia", "WA": "Washington", "WV": "West Virginia", "WI": "Wisconsin", "WY": "Wyoming",
            "DC": "D.C.", "PR": "Puerto Rico",
            // Canadian Provinces & Territories
            "AB": "Alberta", "BC": "British Columbia", "MB": "Manitoba", "NB": "New Brunswick",
            "NL": "Newfoundland and Labrador", "NS": "Nova Scotia", "NT": "Northwest Territories",
            "NU": "Nunavut", "ON": "Ontario", "PE": "Prince Edward Island", "QC": "Quebec",
            "SK": "Saskatchewan", "YT": "Yukon",
            // Countries
            "UK": "United Kingdom", "US": "United States", "USA": "United States"
        ]

        let dottedStateMap: [String: String] = [
            "ala": "Alabama", "ariz": "Arizona", "ark": "Arkansas", "calif": "California",
            "colo": "Colorado", "conn": "Connecticut", "del": "Delaware", "fla": "Florida",
            "ga": "Georgia", "ill": "Illinois", "ind": "Indiana", "kan": "Kansas", "kans": "Kansas",
            "ky": "Kentucky", "la": "Louisiana", "mass": "Massachusetts", "md": "Maryland",
            "mich": "Michigan", "minn": "Minnesota", "miss": "Mississippi", "mo": "Missouri",
            "mont": "Montana", "neb": "Nebraska", "nebr": "Nebraska", "nev": "Nevada",
            "okla": "Oklahoma", "ore": "Oregon", "oreg": "Oregon", "pa": "Pennsylvania",
            "penn": "Pennsylvania", "tenn": "Tennessee", "tex": "Texas", "va": "Virginia",
            "wash": "Washington", "wis": "Wisconsin", "wisc": "Wisconsin", "wyo": "Wyoming",
            "n.y": "New York", "n.j": "New Jersey", "n.c": "North Carolina", "s.c": "South Carolina",
            "n.h": "New Hampshire", "n.m": "New Mexico", "n.d": "North Dakota", "s.d": "South Dakota",
            "r.i": "Rhode Island", "w.va": "West Virginia", "d.c": "D.C."
        ]

        // Clean shorthand connectors
        text = regexReplace(text, pattern: #"\s+&\s+"#) { _ in " and " }
        text = regexReplace(text, pattern: #"(?i)\bw/\s*"#) { _ in "with " }

        // 1. Expand state/province/country abbreviations after a comma at end of phrase (e.g. "Austin, TX" / "austin, tx" / "Portland, OR" / "Toronto, ON")
        text = regexReplace(
            text,
            pattern: #",\s*([A-Za-z]{2,3})(?=(?:\s*,\s*(?:USA?|United States|Canada))?\s*$)"#
        ) { groups in
            let rawCode = groups[1] ?? ""
            if let full = regionCodes[rawCode.uppercased()] {
                return ", \(full)"
            }
            return groups[0] ?? ""
        }

        // 2. Expand traditional dotted state names after comma or "from/in" (e.g. "San Francisco, Calif.", "Boston, Mass.")
        text = regexReplace(
            text,
            pattern: #"(,\s*|\b(?:from|in)\s+)([A-Za-z]{1,2}\.[A-Za-z]{1,2}|[A-Za-z]{2,5})\."#,
            options: [.caseInsensitive]
        ) { groups in
            let prefix = groups[1] ?? ""
            let abbr = (groups[2] ?? "").lowercased()
            if let full = dottedStateMap[abbr] {
                return "\(prefix)\(full)"
            }
            return groups[0] ?? ""
        }

        // 3. Expand un-comma'd ALL-CAPS 2-letter state code after "from/in <City>" at end (e.g. "from Austin TX", "in Seattle WA")
        text = regexReplace(
            text,
            pattern: #"(\b(?:from|in)\s+[A-Z][A-Za-z.\-']+(?:\s+[A-Z][A-Za-z.\-']+){0,2})\s+([A-Z]{2})\b(?=\s*$)"#
        ) { groups in
            let cityPart = groups[1] ?? ""
            let code = groups[2] ?? ""
            if let full = regionCodes[code] {
                return "\(cityPart), \(full)"
            }
            return groups[0] ?? ""
        }

        // 4. City & geographic shorthand (after region expansion so ", LA" already became ", Louisiana"!)
        text = regexReplace(text, pattern: #"\bN\.?Y\.?C\.?(?=\s*,\s*New York\b)"#) { _ in "New York City" }
        text = regexReplace(text, pattern: #"\bNew York City\s*,\s*New York\b"#) { _ in "New York City" }
        text = regexReplace(text, pattern: #"\bN\.?Y\.?C\.?\b"#) { _ in "New York City" }
        text = regexReplace(text, pattern: #"(\b(?:from|in)\s+)S\.?F\.?\b"#) { groups in "\(groups[1] ?? "")San Francisco" }
        text = regexReplace(text, pattern: #"(\b(?:from|in)\s+)L\.?A\.?\b"#) { groups in "\(groups[1] ?? "")Los Angeles" }
        text = regexReplace(text, pattern: #"(\b(?:from|in)\s+)D\.?C\.?\b"#) { groups in "\(groups[1] ?? "")Washington, D.C." }
        text = regexReplace(text, pattern: #"\bPhila\."#, options: [.caseInsensitive]) { _ in "Philadelphia" }
        text = regexReplace(text, pattern: #"\bSt\.\s+(?=[A-Z])"#) { _ in "Saint " }
        text = regexReplace(text, pattern: #"\bFt\.\s+(?=[A-Z])"#) { _ in "Fort " }
        text = regexReplace(text, pattern: #"\bMt\.\s+(?=[A-Z])"#) { _ in "Mount " }

        // 5. Common career, title & role abbreviations
        text = regexReplace(text, pattern: #"\bof\s+Eng\."#, options: [.caseInsensitive]) { _ in "of engineering" }
        text = regexReplace(text, pattern: #"\bof\s+Eng\b"#, options: [.caseInsensitive]) { _ in "of engineering" }

        let titleReplacements: [(String, NSRegularExpression.Options, String)] = [
            (#"\bSr\.\s+"#, [.caseInsensitive], "senior "),
            (#"\bSr\s+(?=[A-Za-z])"#, [], "senior "),
            (#"\bJr\.\s+"#, [.caseInsensitive], "junior "),
            (#"\bJr\s+(?=[A-Za-z])"#, [], "junior "),
            (#"\bDr\.\s*"#, [.caseInsensitive], "doctor "),
            (#"\bProf\.\s*"#, [.caseInsensitive], "professor "),
            (#"\bAsst\.\s*"#, [.caseInsensitive], "assistant "),
            (#"\bAsst\s+(?=[A-Za-z])"#, [.caseInsensitive], "assistant "),
            (#"\bAssoc\.\s*"#, [.caseInsensitive], "associate "),
            (#"\bExec\.\s*"#, [.caseInsensitive], "executive "),
            (#"\bAdmin\.\s*"#, [.caseInsensitive], "administrator "),
            (#"\bMgr\.?"#, [.caseInsensitive], "manager"),
            (#"\bDir\."#, [.caseInsensitive], "director"),
            (#"\bEngr?\."#, [.caseInsensitive], "engineer"),
            (#"\bAcct\."#, [.caseInsensitive], "accountant"),
            (#"\bAtty\."#, [.caseInsensitive], "attorney"),
            (#"\bUniv\."#, [.caseInsensitive], "university"),
            (#"\bDept\."#, [.caseInsensitive], "department"),
            (#"\bInt'?l\.?"#, [.caseInsensitive], "international"),
            (#"\bNat'?l\.?"#, [.caseInsensitive], "national"),
            (#"\bCapt\.\s*"#, [.caseInsensitive], "captain "),
            (#"\bLt\.\s*"#, [.caseInsensitive], "lieutenant "),
            (#"\bSgt\.\s*"#, [.caseInsensitive], "sergeant "),
            (#"\bCol\.\s*"#, [.caseInsensitive], "colonel "),
            (#"\bGen\.\s*"#, [.caseInsensitive], "general "),
            (#"\bGov\.\s*"#, [.caseInsensitive], "governor "),
            (#"\bSen\.\s*"#, [.caseInsensitive], "senator "),
            (#"\bRep\.\s*"#, [.caseInsensitive], "representative "),
            (#"\bH\.?S\.?\s+(?=(?:teacher|coach|student|principal|counselor|math|science|history|english|band|music|art)\b)"#, [.caseInsensitive], "high school "),
            (#"\bSWE\b"#, [], "software engineer"),
            (#"\bTPM\b"#, [], "technical program manager"),
            (#"(?<!\d\s)\bPM\b"#, [], "product manager"),
            (#"\bSVP\b"#, [], "senior vice president"),
            (#"\bEVP\b"#, [], "executive vice president"),
            (#"\bVP\b"#, [], "vice president"),
            (#"\bRN\b"#, [], "registered nurse"),
            (#"\bNP\b"#, [], "nurse practitioner"),
            (#"\bLPN\b"#, [], "licensed practical nurse"),
            (#"\bDev\b"#, [.caseInsensitive], "developer")
        ]

        for (pattern, opts, replacement) in titleReplacements {
            text = regexReplace(text, pattern: pattern, options: opts) { _ in replacement }
        }

        // Collapse any extra spaces introduced by replacements
        text = regexReplace(text, pattern: #"\s{2,}"#) { _ in " " }
        text = regexReplace(text, pattern: #"\s+,"#) { _ in "," }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func formatOccupationPhrase(_ raw: String?, capitalizeStart: Bool = true) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        while let last = trimmed.last, "!,".contains(last) {
            trimmed.removeLast()
        }
        trimmed = expandIntroAbbreviations(trimmed)
        while let last = trimmed.last, "!,".contains(last) || (last == "." && !trimmed.hasSuffix("D.C.")) {
            trimmed.removeLast()
        }
        trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        let skipArticlePrefixes = [
            "a ", "an ", "the ", "our ", "your ", "my ", "this ",
            "from ", "originally ", "currently ", "hailing from ", "based in ", "living in ", "born in "
        ]
        if skipArticlePrefixes.contains(where: { lower.hasPrefix($0) }) {
            if capitalizeStart {
                return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
            } else {
                return trimmed.prefix(1).lowercased() + trimmed.dropFirst()
            }
        }

        let firstWord = String(trimmed.split(separator: " ").first ?? Substring(trimmed))
        let firstWordLetters = firstWord.filter(\.isLetter)
        let uppercaseCount = firstWordLetters.filter(\.isUppercase).count
        let preserveFirstWordCase = uppercaseCount >= 2 || (firstWordLetters.count >= 2 && firstWordLetters.dropFirst().contains(where: \.isUppercase))

        let useAn: Bool
        if uppercaseCount >= 2 && firstWordLetters == firstWordLetters.uppercased() {
            // Spelled-out acronym (e.g. AI, HR, IT, MBA, MD, RN, EMT vs UX, UI, CEO, VP, DJ)
            let vowelSoundAcronymStarts: Set<Character> = ["A", "E", "F", "H", "I", "L", "M", "N", "O", "R", "S", "X"]
            useAn = firstWordLetters.first.map { vowelSoundAcronymStarts.contains($0) } ?? false
        } else {
            let lw = firstWordLetters.lowercased()
            let consonantSoundVowelPrefixes = ["uni", "use", "usu", "euro", "one", "once", "ubiq", "utop", "ukulel"]
            let silentHPrefixes = ["honest", "honor", "honour", "hour", "heir"]
            if silentHPrefixes.contains(where: { lw.hasPrefix($0) }) {
                useAn = true
            } else if consonantSoundVowelPrefixes.contains(where: { lw.hasPrefix($0) })
                        && !lw.hasPrefix("unid") && !lw.hasPrefix("unim") && !lw.hasPrefix("unin") && !lw.hasPrefix("unem") {
                useAn = false
            } else if let first = lw.first {
                useAn = "aeiou".contains(first)
            } else {
                useAn = false
            }
        }

        let article = useAn ? (capitalizeStart ? "An" : "an") : (capitalizeStart ? "A" : "a")
        let body: String
        if preserveFirstWordCase {
            body = trimmed
        } else {
            body = trimmed.prefix(1).lowercased() + trimmed.dropFirst()
        }
        return "\(article) \(body)"
    }

    /// Builds contestant introductions, with an optional roll call for players without bios.
    public static func buildContestantIntroSequence(
        players: [Player],
        includeWithoutBio: Bool = false
    ) -> [(playerId: String?, line: String)] {
        guard !players.isEmpty, includeWithoutBio || players.contains(where: { $0.hasOccupation }) else {
            return []
        }

        var beats: [(playerId: String?, line: String)] = []
        let opener = players.count == 1
            ? "This is Peril! Let's meet tonight's contestant!"
            : "This is Peril! Let's meet tonight's contestants!"
        beats.append((playerId: nil, line: opener))

        let ordinals = ["one", "two", "three", "four", "five", "six"]
        for (idx, p) in players.enumerated() {
            let podiumWord = idx < ordinals.count ? ordinals[idx] : "\(idx + 1)"
            let isLastOfMultiple = players.count >= 2 && idx == players.count - 1
            let line: String
            if isLastOfMultiple {
                if let bio = p.formattedOccupationPhraseLowercased {
                    line = "And \(bio) — \(p.name)!"
                } else {
                    line = "And competing at podium \(podiumWord) — \(p.name)!"
                }
            } else {
                if let bio = p.formattedOccupationPhrase {
                    line = "\(bio) — \(p.name)!"
                } else {
                    line = "Competing at podium \(podiumWord) — \(p.name)!"
                }
            }
            beats.append((playerId: p.id, line: line))
        }
        return beats
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        spokenName: String? = nil,
        occupation: String? = nil,
        colorHex: String = "#F5B700",
        score: Int = 0,
        isConnected: Bool = true,
        signatureDataURL: String? = nil,
        usedSingleRoundPhrasingWarning: Bool = false,
        stats: PlayerStats = PlayerStats(),
        isAI: Bool = false,
        aiDifficulty: AIPlayerDifficulty? = nil,
        aiLLMProvider: LLMProviderKind? = nil,
        aiLLMModel: String? = nil
    ) {
        self.id = id
        self.name = name
        let cleanSpoken = spokenName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.spokenName = (cleanSpoken?.isEmpty == false) ? cleanSpoken : nil
        let cleanOcc = occupation?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.occupation = (cleanOcc?.isEmpty == false) ? String(cleanOcc!.prefix(60)) : nil
        self.colorHex = colorHex
        self.score = score
        self.isConnected = isConnected
        self.signatureDataURL = signatureDataURL
        self.usedSingleRoundPhrasingWarning = usedSingleRoundPhrasingWarning
        self.stats = stats
        self.isAI = isAI
        self.aiDifficulty = isAI ? (aiDifficulty ?? .club) : nil
        self.aiLLMProvider = isAI ? aiLLMProvider : nil
        let cleanModel = aiLLMModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.aiLLMModel = (isAI && cleanModel?.isEmpty == false) ? cleanModel : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, spokenName, occupation, colorHex, score, isConnected,
             signatureDataURL, usedSingleRoundPhrasingWarning, stats, isAI, aiDifficulty,
             aiLLMProvider, aiLLMModel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.spokenName = try c.decodeIfPresent(String.self, forKey: .spokenName)
        self.occupation = try c.decodeIfPresent(String.self, forKey: .occupation)
        self.colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? "#F5B700"
        self.score = try c.decodeIfPresent(Int.self, forKey: .score) ?? 0
        self.isConnected = try c.decodeIfPresent(Bool.self, forKey: .isConnected) ?? true
        self.signatureDataURL = try c.decodeIfPresent(String.self, forKey: .signatureDataURL)
        self.usedSingleRoundPhrasingWarning = try c.decodeIfPresent(Bool.self, forKey: .usedSingleRoundPhrasingWarning) ?? false
        self.stats = try c.decodeIfPresent(PlayerStats.self, forKey: .stats) ?? PlayerStats()
        let aiFlag = try c.decodeIfPresent(Bool.self, forKey: .isAI) ?? false
        self.isAI = aiFlag
        self.aiDifficulty = aiFlag ? (try c.decodeIfPresent(AIPlayerDifficulty.self, forKey: .aiDifficulty) ?? .club) : nil
        self.aiLLMProvider = aiFlag ? (try c.decodeIfPresent(LLMProviderKind.self, forKey: .aiLLMProvider)) : nil
        let decodedModel = aiFlag ? (try c.decodeIfPresent(String.self, forKey: .aiLLMModel)) : nil
        self.aiLLMModel = (decodedModel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? decodedModel : nil
    }

    /// Replaces whole-word occurrences of any player's display name with their phonetic `spokenName`
    /// right before TTS synthesis so the TV always shows the real spelling while the host says it right.
    public static func applySpokenNameSubstitutions(to text: String, players: [Player]) -> String {
        let overrides = players
            .compactMap { p -> (display: String, spoken: String)? in
                let display = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let spoken = p.spokenName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !display.isEmpty, !spoken.isEmpty, display.lowercased() != spoken.lowercased() else { return nil }
                return (display, spoken)
            }
            .sorted { $0.display.count > $1.display.count }

        guard !overrides.isEmpty else { return text }

        var output = text
        for entry in overrides {
            let escaped = NSRegularExpression.escapedPattern(for: entry.display)
            let pattern = #"(?<![A-Za-z0-9])\#(escaped)(?![A-Za-z0-9])"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(output.startIndex..., in: output)
            let safeReplacement = NSRegularExpression.escapedTemplate(for: entry.spoken)
            output = regex.stringByReplacingMatches(in: output, options: [], range: range, withTemplate: safeReplacement)
        }
        return output
    }
}

public struct PlayerStats: Codable, Sendable, Equatable {
    public var correctCount: Int = 0
    public var incorrectCount: Int = 0
    public var buzzWins: Int = 0
    public var earlyBuzzLockouts: Int = 0
    public var fastestBuzzMs: Int?

    public init() {}
}

// MARK: - Judging & AI Models

public enum JudgeVerdict: String, Codable, Sendable {
    case correct
    case incorrect
    case phrasingWarning = "phrasing_warning"
    case needsMoreSpecific = "needs_more_specific"
    case cutOff = "cut_off"
}

public struct JudgeResult: Codable, Sendable, Equatable {
    public var verdict: JudgeVerdict
    public var confidence: Double
    public var hostResponse: String
    public var reasoning: String
    public var transcript: String
    public var usedFallback: Bool

    public init(
        verdict: JudgeVerdict,
        confidence: Double,
        hostResponse: String,
        reasoning: String,
        transcript: String,
        usedFallback: Bool = false
    ) {
        self.verdict = verdict
        self.confidence = confidence
        self.hostResponse = hostResponse
        self.reasoning = reasoning
        self.transcript = transcript
        self.usedFallback = usedFallback
    }
}

// MARK: - Final Peril Submissions

public struct FinalSubmission: Codable, Sendable, Equatable {
    public var playerId: String
    public var wager: Int?
    public var responseText: String?
    public var wasSpoken: Bool?
    public var judgeResult: JudgeResult?
    public var isRevealed: Bool
    /// Two-stage authentic Jeopardy! reveal: first reveal the player's answer (`isRevealed = true`),
    /// then reveal their wager & apply the score change (`isWagerRevealed = true`) to build suspense!
    public var isWagerRevealed: Bool

    public init(
        playerId: String,
        wager: Int? = nil,
        responseText: String? = nil,
        judgeResult: JudgeResult? = nil,
        isRevealed: Bool = false,
        isWagerRevealed: Bool = false
    ) {
        self.playerId = playerId
        self.wager = wager
        self.responseText = responseText
        self.judgeResult = judgeResult
        self.isRevealed = isRevealed
        self.isWagerRevealed = isWagerRevealed
    }

    private enum CodingKeys: String, CodingKey {
        case playerId, wager, responseText, judgeResult, isRevealed, isWagerRevealed, wasSpoken
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.playerId = try c.decode(String.self, forKey: .playerId)
        self.wager = try c.decodeIfPresent(Int.self, forKey: .wager)
        self.responseText = try c.decodeIfPresent(String.self, forKey: .responseText)
        self.wasSpoken = try c.decodeIfPresent(Bool.self, forKey: .wasSpoken)
        self.judgeResult = try c.decodeIfPresent(JudgeResult.self, forKey: .judgeResult)
        let revealed = try c.decodeIfPresent(Bool.self, forKey: .isRevealed) ?? false
        self.isRevealed = revealed
        self.isWagerRevealed = try c.decodeIfPresent(Bool.self, forKey: .isWagerRevealed) ?? revealed
    }
}

// MARK: - Provider & Rule Configuration Enums

public enum OpenAIAuthMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case chatGPTOAuth = "chatgpt_oauth"
    case apiKey = "api_key"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chatGPTOAuth: return "Sign in with ChatGPT"
        case .apiKey: return "OpenAI API Key"
        }
    }
}

public enum LLMProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case gemini = "gemini"
    case openai = "openai"
    case anthropic = "anthropic"
    case ollama = "ollama"
    case lmStudio = "lm_studio"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .openai: return "ChatGPT / OpenAI"
        case .anthropic: return "Anthropic Claude"
        case .ollama: return "Ollama (Local)"
        case .lmStudio: return "LM Studio (Local)"
        case .custom: return "Custom / Baseten"
        }
    }

    public var shortLabel: String {
        switch self {
        case .gemini: return "Gemini"
        case .openai: return "ChatGPT"
        case .anthropic: return "Claude"
        case .ollama: return "Ollama"
        case .lmStudio: return "LM Studio"
        case .custom: return "Custom"
        }
    }

    public var isLocal: Bool {
        self == .ollama || self == .lmStudio
    }

    public var defaultModel: String {
        switch self {
        case .gemini: return "gemini-helium"
        case .openai: return "gpt-6-luna"
        case .anthropic: return "claude-sonnet-5-6"
        case .ollama: return LocalModelRecommender.recommendedFastJudge(for: .ollama).modelId
        case .lmStudio: return LocalModelRecommender.recommendedFastJudge(for: .lmStudio).modelId
        case .custom: return "meta-llama/Llama-3.3-70B-Instruct"
        }
    }

    /// Frontier / smarter model default used specifically for writing 61-clue trivia boards,
    /// while `defaultModel` prioritizes low-latency live judging & voice parsing.
    public var defaultBoardWriterModel: String {
        switch self {
        case .gemini: return "gemini-4-neon"
        case .openai: return "gpt-6.3-astra"
        case .anthropic: return "claude-sonnet-5-6"
        case .ollama: return LocalModelRecommender.recommendedDefault(for: .ollama).modelId
        case .lmStudio: return LocalModelRecommender.recommendedDefault(for: .lmStudio).modelId
        case .custom: return "meta-llama/Llama-3.3-70B-Instruct"
        }
    }

    public var defaultBaseURL: String? {
        switch self {
        case .ollama: return "http://127.0.0.1:11434"
        case .lmStudio: return "http://127.0.0.1:1234/v1"
        case .custom: return "https://inference.baseten.co/v1"
        default: return nil
        }
    }

    public var apiKeyURL: URL {
        switch self {
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")!
        case .openai: return URL(string: "https://platform.openai.com/api-keys")!
        case .anthropic: return URL(string: "https://console.anthropic.com/settings/keys")!
        case .ollama: return URL(string: "https://ollama.com/download")!
        case .lmStudio: return URL(string: "https://lmstudio.ai")!
        case .custom: return URL(string: "https://app.baseten.co/settings/api_keys")!
        }
    }

    public var apiKeyLinkLabel: String {
        switch self {
        case .gemini: return "Get Gemini Key (AI Studio) ↗"
        case .openai: return "Get OpenAI Key ↗"
        case .anthropic: return "Get Anthropic Key ↗"
        case .ollama: return "Download Ollama ↗"
        case .lmStudio: return "Download LM Studio ↗"
        case .custom: return "Get Baseten Key ↗"
        }
    }
}

public enum BoardWriterModelMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case smartAuto = "smart_auto"
    case sameAsJudge = "same_as_judge"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smartAuto: return "Auto (Smartest)"
        case .sameAsJudge: return "Same as Judge"
        case .custom: return "Custom"
        }
    }
}

public struct LocalModelRecommendation: Sendable, Equatable {
    public let modelId: String
    public let memoryGB: Int
    public let note: String
}

/// Hardware-aware Qwen 4 / Qwen local model recommender for Ollama & LM Studio.
/// Defaults to the best Qwen 4 (or fitting Qwen) model for the current Mac's unified memory,
/// while letting users freely pick any model they have installed.
public enum LocalModelRecommender {
    public static var currentMacMemoryGB: Int {
        max(8, Int(round(Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0)))
    }

    /// Fast local model recommendation tuned for <1s live answer judging, voice parsing & host banter.
    /// Prefers MoE (3B active params) on 48GB+ Macs, 9B on 16–32GB Macs, and 4B on <16GB Macs.
    public static func recommendedFastJudge(
        for provider: LLMProviderKind,
        memoryGB: Int = LocalModelRecommender.currentMacMemoryGB
    ) -> LocalModelRecommendation {
        let isLMStudio = (provider == .lmStudio)
        if memoryGB >= 48 {
            return LocalModelRecommendation(
                modelId: isLMStudio ? "qwen/qwen4-35b-a3b" : "qwen4:35b-a3b",
                memoryGB: memoryGB,
                note: "\(memoryGB) GB RAM detected — Qwen 4 35B-A3B MoE activates only 3B params per token (ultra-fast judging + smart!)."
            )
        } else if memoryGB >= 16 {
            return LocalModelRecommendation(
                modelId: isLMStudio ? "qwen/qwen3.5-9b" : "qwen3.5:9b",
                memoryGB: memoryGB,
                note: "\(memoryGB) GB RAM detected — Qwen 3.5 9B (~6 GB) gives snappy <1s live judging & banter."
            )
        } else {
            return LocalModelRecommendation(
                modelId: isLMStudio ? "qwen/qwen3.5-4b" : "qwen3.5:4b",
                memoryGB: memoryGB,
                note: "\(memoryGB) GB RAM detected — Qwen 3.5 4B (~3 GB) gives ultra-fast local judging."
            )
        }
    }

    public static func recommendedDefault(
        for provider: LLMProviderKind,
        memoryGB: Int = LocalModelRecommender.currentMacMemoryGB
    ) -> LocalModelRecommendation {
        let isLMStudio = (provider == .lmStudio)
        if memoryGB >= 140 {
            return LocalModelRecommendation(
                modelId: isLMStudio ? "qwen/qwen4-35b-a3b" : "qwen4:35b-a3b-bf16",
                memoryGB: memoryGB,
                note: "\(memoryGB) GB RAM detected — fits Qwen 4 35B-A3B (full precision or Q4)."
            )
        } else if memoryGB >= 48 {
            return LocalModelRecommendation(
                modelId: isLMStudio ? "qwen/qwen4-35b-a3b" : "qwen4:35b-a3b",
                memoryGB: memoryGB,
                note: "\(memoryGB) GB RAM detected — fits Qwen 4 35B-A3B MoE (~37 GB Q4, 3B active)."
            )
        } else if memoryGB >= 32 {
            return LocalModelRecommendation(
                modelId: isLMStudio ? "qwen/qwen3.8-27b" : "qwen3.8:27b",
                memoryGB: memoryGB,
                note: "\(memoryGB) GB RAM detected — Qwen 4 35B-A3B needs ~42 GB; best fitting Qwen is 27B (~17 GB)."
            )
        } else if memoryGB >= 24 {
            return LocalModelRecommendation(
                modelId: isLMStudio ? "qwen/qwen3.5-14b" : "qwen3.5:14b",
                memoryGB: memoryGB,
                note: "\(memoryGB) GB RAM detected — Qwen 4 35B-A3B needs ~42 GB; best fitting Qwen is 14B (~9 GB)."
            )
        } else if memoryGB >= 16 {
            return LocalModelRecommendation(
                modelId: isLMStudio ? "qwen/qwen3.5-9b" : "qwen3.5:9b",
                memoryGB: memoryGB,
                note: "\(memoryGB) GB RAM detected — Qwen 4 35B-A3B needs ~42 GB; best fitting Qwen is 9B (~6 GB)."
            )
        } else {
            return LocalModelRecommendation(
                modelId: isLMStudio ? "qwen/qwen3.5-4b" : "qwen3.5:4b",
                memoryGB: memoryGB,
                note: "\(memoryGB) GB RAM detected — best fitting lightweight Qwen is 4B (~3 GB)."
            )
        }
    }

    /// Parses the approximate total parameter count (in billions) from a model identifier
    /// (e.g. `"qwen4:35b-a3b"` -> 35.0, `"mixtral:8x7b"` -> 56.0, `"qwen3.5:4b"` -> 4.0, `"phi4-mini"` -> 3.8).
    public static func estimatedParametersB(for modelId: String) -> Double? {
        let lower = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }

        // MoE multiplier form like "8x7b" or "8x22b"
        if let moeRegex = try? NSRegularExpression(pattern: #"(?:^|[^0-9])(\d+)x(\d+(?:\.\d+)?)b(?:\b|[^a-z])"#),
           let match = moeRegex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           match.numberOfRanges >= 3,
           let r1 = Range(match.range(at: 1), in: lower),
           let r2 = Range(match.range(at: 2), in: lower),
           let count = Double(lower[r1]),
           let each = Double(lower[r2]) {
            return count * each
        }

        // Standard size tag like "35b", "27b", "14b", "9b", "8b", "4b", "1.5b", "0.8b"
        // (First match captures total params on MoE tags like "qwen4:35b-a3b" -> 35.0)
        if let regex = try? NSRegularExpression(pattern: #"(?:^|[^0-9a-z])(\d+(?:\.\d+)?)b(?:\b|[^a-z])"#),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           match.numberOfRanges >= 2,
           let range = Range(match.range(at: 1), in: lower),
           let paramsB = Double(lower[range]) {
            return paramsB
        }

        // Known untagged local model families
        if lower == "qwen4" || lower == "qwen4:latest" { return 35.0 }
        if lower.contains("tinyllama") { return 1.1 }
        if lower.contains("smollm") { return 1.7 }
        if lower.contains("phi4-mini") || lower.contains("phi-4-mini") || lower.contains("phi3-mini") || lower.contains("phi-3-mini") || lower == "phi3" || lower == "phi3:latest" { return 3.8 }
        if lower == "llama3.2" || lower == "llama3.2:latest" { return 3.0 }
        if lower == "gemma3" || lower == "gemma3:latest" { return 4.0 }
        if lower == "mistral" || lower == "mistral:latest" || lower == "qwen2.5" || lower == "qwen2.5:latest" || lower == "deepseek-r1" || lower == "deepseek-r1:latest" { return 7.0 }
        if lower == "llama3" || lower == "llama3:latest" || lower == "llama3.1" || lower == "llama3.1:latest" || lower == "qwen3" || lower == "qwen3:latest" { return 8.0 }

        return nil
    }

    /// Returns a user-facing warning when the selected model is too small (<14B params) for reliable
    /// 61-clue board generation, while reassuring users it still works great for live judging & banter.
    public static func boardGenerationWarning(provider: LLMProviderKind, modelId: String) -> String? {
        let clean = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        guard let paramsB = estimatedParametersB(for: clean), paramsB < 14.0 else {
            return nil
        }

        let sizeLabel = paramsB == floor(paramsB) ? "\(Int(paramsB))B" : String(format: "%.1fB", paramsB)
        if paramsB <= 9.5 {
            return "Small model (\(clean), ~\(sizeLabel)): great for fast live judging & banter, but models under 14B often hallucinate facts, leak answers, or repeat clues when generating 61-clue boards. For best boards, use Verified Bank Only, a 14B+ local model, or a cloud LLM."
        }
        return "Compact model (\(clean), ~\(sizeLabel)): works well for live judging, though 14B+ local models, cloud LLMs, or Verified Bank Only produce more accurate 61-clue boards."
    }

    /// Estimates memory footprint (GB) of a local model tag from its parameter size & quantization.
    public static func estimatedMemoryGB(for modelId: String) -> Double {
        let lower = modelId.lowercased()
        let isBF16 = lower.contains("bf16") || lower.contains("fp16") || lower.contains("f16")
        let isQ8 = lower.contains("q8") || lower.contains("fp8")

        // Qwen4-35B-A3B includes a large PLE n-gram embedding table (~42 GB at Q4, ~128 GB at BF16)
        if lower.contains("qwen4") && lower.contains("35b") {
            if isBF16 { return 128.0 }
            if isQ8 { return 68.0 }
            return 42.0
        }

        // Parse parameter size like "35b", "27b", "14b", "9b", "8b", "4b", "0.8b"
        if let regex = try? NSRegularExpression(pattern: #"(?:^|[^0-9])(\d+(?:\.\d+)?)b(?:\b|[^a-z])"#),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           match.numberOfRanges >= 2,
           let range = Range(match.range(at: 1), in: lower),
           let paramsB = Double(lower[range]) {
            let bytesPerParam = isBF16 ? 2.1 : (isQ8 ? 1.15 : 0.68)
            return max(1.5, paramsB * bytesPerParam + 1.5)
        }

        // Default Qwen4 tag (`qwen4` / `qwen4:latest`) tracks 35b-a3b Q4 (~42 GB)
        if lower == "qwen4" || lower == "qwen4:latest" {
            return 42.0
        }
        return 6.0
    }

    /// Picks the best fitting Qwen 4 (or Qwen / available chat) model from a user's live installed models list.
    public static func selectBestInstalled(
        from models: [String],
        memoryGB: Int = LocalModelRecommender.currentMacMemoryGB
    ) -> String? {
        guard !models.isEmpty else { return nil }
        let usableBudget = Double(memoryGB) * 0.90

        func score(_ id: String) -> (fits: Int, familyRank: Int, sizeScore: Double) {
            let lower = id.lowercased()
            let estGB = estimatedMemoryGB(for: lower)
            let fits = estGB <= usableBudget ? 1 : 0

            let familyRank: Int
            if lower.contains("qwen4") || lower.contains("qwen-4") {
                familyRank = 4
            } else if lower.contains("qwen3.8") || lower.contains("qwen3.6") || lower.contains("qwen3.5") || lower.contains("qwen3") {
                familyRank = 3
            } else if lower.contains("qwen") {
                familyRank = 2
            } else {
                familyRank = 1
            }

            // Among models that fit, prefer the largest/highest-quality one; if none fit, prefer the smallest!
            let sizeScore = (fits == 1) ? estGB : -estGB
            return (fits, familyRank, sizeScore)
        }

        return models.max { a, b in
            let sa = score(a)
            let sb = score(b)
            if sa.fits != sb.fits { return sa.fits < sb.fits }
            if sa.familyRank != sb.familyRank { return sa.familyRank < sb.familyRank }
            if sa.sizeScore != sb.sizeScore { return sa.sizeScore < sb.sizeScore }
            return a > b
        }
    }
}

public enum CustomAuthHeaderStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case bearer = "bearer"
    case apiKey = "api_key"
    case xApiKey = "x_api_key"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bearer: return "Authorization: Bearer <key>"
        case .apiKey: return "Authorization: Api-Key <key> (Baseten Truss)"
        case .xApiKey: return "x-api-key: <key>"
        }
    }

    public func apply(key: String, to request: inout URLRequest) {
        guard !key.isEmpty else { return }
        switch self {
        case .bearer:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .apiKey:
            request.setValue("Api-Key \(key)", forHTTPHeaderField: "Authorization")
        case .xApiKey:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        }
    }
}

public enum STTProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto = "auto"
    case custom = "custom"
    case gemini = "gemini"
    case openai = "openai"
    case elevenLabs = "elevenlabs"
    case appleSpeech = "apple_speech"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Fastest Configured)"
        case .custom: return "Custom / Baseten Whisper"
        case .gemini: return "Gemini Audio"
        case .openai: return "OpenAI Transcribe"
        case .elevenLabs: return "ElevenLabs Scribe"
        case .appleSpeech: return "Apple On-Device Speech"
        }
    }
}

public enum QuestionStrictness: String, Codable, CaseIterable, Sendable, Identifiable {
    case authentic = "authentic"
    case strict = "strict"
    case relaxed = "relaxed"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .authentic: return "Authentic (Warn in Single, Strict in Double & Final)"
        case .strict: return "Strict (Always Require \"What is...\")"
        case .relaxed: return "Relaxed (Factual Accuracy Only)"
        }
    }
}

public enum HostPersonaPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case classic = "classic"
    case ghost = "ghost"
    case pirate = "pirate"
    case rhyming = "rhyming"
    case noir = "noir"
    case shakespeare = "shakespeare"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classic: return "Classic Quizmaster"
        case .ghost: return "Victorian Studio Ghost"
        case .pirate: return "Cultured Pirate Captain"
        case .rhyming: return "Always-Rhyming Host"
        case .noir: return "1940s Noir Detective"
        case .shakespeare: return "Elizabethan Bard"
        case .custom: return "Custom Persona"
        }
    }

    public var defaultName: String {
        switch self {
        case .classic: return "Alex"
        case .ghost: return "Barnabas"
        case .pirate: return "Captain Sterling"
        case .rhyming: return "Evelyn Verse"
        case .noir: return "Marlowe"
        case .shakespeare: return "Lady Beatrice"
        case .custom: return "Alex"
        }
    }

    public var defaultBackground: String {
        switch self {
        case .classic:
            return "A beloved veteran television quizmaster with decades behind the podium and effortless broadcast poise."
        case .ghost:
            return "A refined 19th-century Victorian phantom who has haunted Studio 10 for 130 years and insists on strict quiz-show etiquette from beyond the veil."
        case .pirate:
            return "A surprisingly scholarly Golden-Age pirate captain who traded cannonballs for trivia podiums and treats every dollar value like pieces of eight."
        case .rhyming:
            return "A razor-sharp primetime quizmaster who speaks exclusively in crisp, clever rhyming couplets while running a tight trivia broadcast."
        case .noir:
            return "A rain-soaked 1940s private eye who somehow ended up hosting a primetime trivia show in a dimly lit studio full of suspects."
        case .shakespeare:
            return "A witty Elizabethan stage impresario from the Globe Theatre hosting a high-stakes evening of royal trivia."
        case .custom:
            return "A charismatic primetime television quiz host with a distinct personal flair."
        }
    }

    public var defaultPersonality: String {
        switch self {
        case .classic:
            return "Warm, poised, dryly funny with quiet Canadian wit—understated raised-eyebrow charm, brisk pacing, never loud or corny."
        case .ghost:
            return "Dignified classic Jeopardy cadence with dry, slightly spooky Victorian wit, subtle spectral puns, and polite chills—never campy."
        case .pirate:
            return "Classic quizmaster poise blended with dry nautical banter, brief pirate turns of phrase ('aye', 'steady as she goes', 'plunder'), brisk and witty."
        case .rhyming:
            return "ALWAYS respond in a crisp, clever rhyming couplet (two short rhyming lines, 8-18 words total) while keeping classic Jeopardy host elegance."
        case .noir:
            return "Deadpan 1940s hardboiled detective cadence—terse, wry metaphors about clues, alibis, and long shots, delivered with smooth broadcast cool."
        case .shakespeare:
            return "Brisk, playful Elizabethan wit ('well struck', 'alas', 'forsooth') delivered with crisp game-show timing so rulings stay punchy."
        case .custom:
            return "Poised classic Jeopardy host style with dry wit and brisk, natural spoken delivery."
        }
    }
}

public struct HostProfile: Codable, Sendable, Equatable {
    public var name: String
    public var preset: HostPersonaPreset
    public var background: String
    public var personality: String
    public var introEnabled: Bool
    /// Optional smart-model synthesized host prompt combining the user's personality inputs
    /// with empirical Jeopardy! transcript broadcast insights.
    public var compiledPersonaPrompt: String?
    /// Optional smart-model synthesized vocal delivery direction for audio-native TTS models.
    public var compiledVoiceDirection: String?

    public init(
        name: String = HostPersonaPreset.classic.defaultName,
        preset: HostPersonaPreset = .classic,
        background: String = HostPersonaPreset.classic.defaultBackground,
        personality: String = HostPersonaPreset.classic.defaultPersonality,
        introEnabled: Bool = true,
        compiledPersonaPrompt: String? = nil,
        compiledVoiceDirection: String? = nil
    ) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? preset.defaultName : name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preset = preset
        self.background = background.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? preset.defaultBackground : background.trimmingCharacters(in: .whitespacesAndNewlines)
        self.personality = personality.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? preset.defaultPersonality : personality.trimmingCharacters(in: .whitespacesAndNewlines)
        self.introEnabled = introEnabled
        let cleanCompiled = compiledPersonaPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.compiledPersonaPrompt = (cleanCompiled?.isEmpty == false) ? cleanCompiled : nil
        let cleanVoice = compiledVoiceDirection?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.compiledVoiceDirection = (cleanVoice?.isEmpty == false) ? cleanVoice : nil
    }

    /// Stable fingerprint of the raw user-editable host inputs (used to detect when a compiled
    /// smart-model prompt is fresh vs. stale after the user edits name, preset, background, or personality).
    public var personaSourceSignature: String {
        "\(preset.rawValue)|\(name.lowercased())|\(background.lowercased())|\(personality.lowercased())"
    }

    /// True when the host uses the standard classic broadcast voice without theatrical or custom persona overrides
    /// (allowing routine intros, exact-match rulings, and no-winner reveals to use instant 0ms prewritten dialogue).
    public var usesStandardBroadcastStyle: Bool {
        guard preset == .classic else { return false }
        let defaultBg = HostPersonaPreset.classic.defaultBackground.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let defaultPers = HostPersonaPreset.classic.defaultPersonality.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return background.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == defaultBg
            && personality.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == defaultPers
    }

    /// Stable cache fingerprint so cached judge rulings & intros never leak between different host personas
    /// or before/after compiling a smart-model personality prompt.
    public var cacheSignature: String {
        if let compiled = compiledPersonaPrompt {
            return "\(personaSourceSignature)|compiled:\(compiled.count):\(compiled.prefix(32).lowercased())"
        }
        return personaSourceSignature
    }

    /// Ready-to-inject persona prompt for live judging, host intros, and reveals: uses the smart-model
    /// synthesized prompt when available, otherwise falls back to the research-backed broadcast template.
    public var effectivePersonaInstructions: String {
        if let compiled = compiledPersonaPrompt, !compiled.isEmpty {
            return compiled
        }
        return HostPromptSynthesizerService.deterministicCompiledPersona(for: self).systemPrompt
    }

    /// Vocal delivery direction for expressive TTS engines (e.g., OpenAI Audio `styleInstructions`).
    public var effectiveVoiceDirection: String {
        if let dir = compiledVoiceDirection, !dir.isEmpty {
            return dir
        }
        return HostPromptSynthesizerService.deterministicCompiledPersona(for: self).voiceDirection
    }

    /// Handcrafted instant offline/fallback introduction tailored to the host's name and persona.
    public func fallbackIntro(boardTitle: String) -> String {
        switch preset {
        case .classic:
            return "Good evening, I'm \(name), and welcome to Peril! Tonight we're playing \(boardTitle). Let's take a look at our categories."
        case .ghost:
            return "Good evening, mortals. I'm \(name), your spectral host here in Studio Ten, and welcome to Peril! Let's conjure tonight's categories."
        case .pirate:
            return "Ahoy and good evening! I'm \(name), captain of this trivia vessel, and welcome aboard Peril! Let's chart tonight's categories."
        case .rhyming:
            return "Good evening, friends, I'm \(name) on the stage—welcome to Peril, let's turn the first page! Here are our categories."
        case .noir:
            return "It was a quiet night until the studio lights came on. I'm \(name), and this is Peril. Let's look over tonight's lineup of categories."
        case .shakespeare:
            return "Good morrow, noble players! I am \(name), master of tonight's revels on Peril! Behold our six fair categories."
        case .custom:
            return "Good evening, I'm \(name), and welcome to Peril! Tonight's board is \(boardTitle). Here are our categories."
        }
    }

    public func fallbackDailyDoubleIntro(playerName: String, category: String, maxWager: Int) -> String {
        switch preset {
        case .classic:
            return "Answer... Daily Double. \(playerName), the category is \(category). You can wager up to \(maxWager) dollars—how much will it be?"
        case .ghost:
            return "A chilling turn of fate—Daily Double in \(category)! \(playerName), you may risk up to \(maxWager) dollars from beyond. What's your wager?"
        case .pirate:
            return "Shiver me timbers—buried treasure! Daily Double in \(category), \(playerName). Up to \(maxWager) dollars in the chest. What'll you stake?"
        case .rhyming:
            return "A Daily Double in \(category) appears! \(playerName), risk up to \(maxWager) dollars—conquer your fears! What's your wager?"
        case .noir:
            return "Looks like you tripped a wire, \(playerName)—Daily Double in \(category). Up to \(maxWager) dollars on the table. How deep are you going?"
        case .shakespeare:
            return "Hark! A Daily Double in \(category)! \(playerName), thou mayst venture up to \(maxWager) dollars. Name thy wager!"
        case .custom:
            return "Daily Double in \(category)! \(playerName), you can risk up to \(maxWager) dollars. What's the wager?"
        }
    }

    public func fallbackLastClueIntro(roundTitle: String, category: String, value: Int) -> String {
        switch preset {
        case .classic:
            return [
                "Just one clue left in \(roundTitle) — \(category) for \(value) dollars.",
                "Last clue on the board: \(category) for \(value) dollars. Here we go.",
                "Only one clue left — \(category) for \(value) dollars."
            ].randomElement()!
        case .ghost:
            return "One final clue lingers in \(roundTitle) — \(category) for \(value) dollars."
        case .pirate:
            return "One last clue left in the chest — \(category) for \(value) dollars. Eyes sharp!"
        case .rhyming:
            return "One last clue remains on the wall — \(category) for \(value) dollars, ready for all!"
        case .noir:
            return "Down to the last clue of \(roundTitle) — \(category) for \(value) dollars. Let's close it out."
        case .shakespeare:
            return "One final clue awaits in \(roundTitle) — \(category) for \(value) dollars!"
        case .custom:
            return "Just one clue left in \(roundTitle) — \(category) for \(value) dollars."
        }
    }

    public func fallbackOutOfNegativesLine(playerName: String, newScore: Int) -> String {
        if newScore == 0 {
            switch preset {
            case .classic, .custom:
                return "Yes, \(playerName)—and that gets you out of the red and back to even!"
            case .ghost:
                return "Well done, \(playerName)—you've risen out of the red and back to even!"
            case .pirate:
                return "Aye, \(playerName)—back above the waterline and even at zero!"
            case .rhyming:
                return "Right you are, \(playerName), no longer in the red—back to even with the board ahead!"
            case .noir:
                return "That's the ticket, \(playerName)—you're out of the red and back to even."
            case .shakespeare:
                return "Well struck, \(playerName)! Out of the red and even once more!"
            }
        } else {
            switch preset {
            case .classic, .custom:
                return "Yes, \(playerName)—and you're out of the red, up to $\(newScore)!"
            case .ghost:
                return "Spookily sharp, \(playerName)—you've escaped the red and climbed to $\(newScore)!"
            case .pirate:
                return "Aye, \(playerName)—out of Davy Jones's red and back in the black at $\(newScore)!"
            case .rhyming:
                return "Right on cue, \(playerName), you're out of the red—$\(newScore) on the board and moving ahead!"
            case .noir:
                return "Nice work, \(playerName)—you're out of the red and back in the black at $\(newScore)."
            case .shakespeare:
                return "Huzzah, \(playerName)! Out of the red and into the black at $\(newScore)!"
            }
        }
    }

    public func fallbackCorrectLines(playerName: String) -> [String] {
        switch preset {
        case .classic:
            return ["That's it, \(playerName). Your board.", "Right you are, \(playerName).", "Yes—well played, \(playerName)."]
        case .ghost:
            return ["Spookily accurate, \(playerName). Your board.", "Spirited answer, \(playerName)—the board is yours.", "Right from beyond the veil, \(playerName)."]
        case .pirate:
            return ["Aye, dead on the mark, \(playerName). Your helm.", "Fair winds and fine trivia, \(playerName)—claim the board.", "Right you are, \(playerName)—the treasure is yours."]
        case .rhyming:
            return ["Right on the mark, \(playerName) brings the spark—pick your next clue!", "Clean and true, \(playerName), the points go to you!"]
        case .noir:
            return ["Case closed, \(playerName). The board's yours.", "Sharp eye, \(playerName)—that checks out."]
        case .shakespeare:
            return ["Well struck, \(playerName)! The board is thine.", "True indeed, \(playerName)—choose thy next clue."]
        case .custom:
            return ["That's it, \(playerName). Your board.", "Right you are, \(playerName)."]
        }
    }

    public func fallbackCorrectLine(playerName: String) -> String {
        fallbackCorrectLines(playerName: playerName).randomElement()!
    }

    public func fallbackIncorrectLines(playerName: String) -> [String] {
        switch preset {
        case .classic:
            return ["Ooh, no—sorry, \(playerName).", "Not quite, \(playerName).", "Afraid not, \(playerName)."]
        case .ghost:
            return ["Alas, \(playerName)—that answer vanishes into thin air.", "Ooh, a ghostly miss, \(playerName)."]
        case .pirate:
            return ["Blast—off course, \(playerName).", "Nay, \(playerName), that one missed the harbor."]
        case .rhyming:
            return ["Oh, sorry \(playerName), that missed the beat—let's see who else can take the seat.", "Not quite right, \(playerName), tonight—who wants a shot?"]
        case .noir:
            return ["Cold trail, \(playerName). Sorry.", "Wrong suspect, \(playerName)."]
        case .shakespeare:
            return ["Alas, \(playerName), 'tis not the answer we seek.", "Nay, \(playerName)—fortune frowns upon that guess."]
        case .custom:
            return ["Ooh, no—sorry, \(playerName).", "Not quite, \(playerName)."]
        }
    }

    public func fallbackIncorrectLine(playerName: String) -> String {
        fallbackIncorrectLines(playerName: playerName).randomElement()!
    }

    /// Common studio rulings & player-personalized reactions to pre-generate into the disk audio cache
    /// so exact-match rulings and studio moments play in ~0 ms even on local Kokoro TTS.
    public func prewarmableStudioLines(playerNames: [String]) -> [String] {
        var lines: [String] = [
            "Daily Double!",
            "How much would you like to wager?",
            "Be more specific.",
            "Please remember to phrase your answer in the form of a question."
        ]
        for rawName in playerNames.prefix(4) {
            let clean = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            lines.append(contentsOf: fallbackCorrectLines(playerName: clean))
            lines.append(contentsOf: fallbackIncorrectLines(playerName: clean).prefix(2))
        }
        return lines
    }
}

public enum TTSProviderKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case elevenLabs = "elevenlabs"
    case openAI = "openai"
    case kokoro = "kokoro"
    case system = "system"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .elevenLabs: return "ElevenLabs (Cloud)"
        case .openAI: return "OpenAI Audio (Cloud)"
        case .kokoro: return "Kokoro (Local)"
        case .system: return "macOS System Voice"
        }
    }

    public var shortLabel: String {
        switch self {
        case .elevenLabs: return "11Labs"
        case .openAI: return "OpenAI"
        case .kokoro: return "Kokoro"
        case .system: return "macOS"
        }
    }
}

public struct ElevenLabsVoice: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let description: String
    public let category: String?
    public let accent: String?
    public let gender: String?
    public let previewURL: String?

    public init(
        id: String,
        name: String,
        description: String,
        category: String? = nil,
        accent: String? = nil,
        gender: String? = nil,
        previewURL: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.category = category
        self.accent = accent
        self.gender = gender
        self.previewURL = previewURL
    }

    public var badgeSummary: String {
        [accent, gender, category]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { $0.capitalized }
            .joined(separator: " • ")
    }

    /// Popular ElevenLabs pre-made voice IDs tuned for classic & theatrical quiz hosting (male & female).
    public static let recommendedPresets: [ElevenLabsVoice] = [
        ElevenLabsVoice(id: "nPczCjzI2devNBz1zQrb", name: "Brian", description: "Smooth, reassuring, classic quiz-host warmth", category: "premade", accent: "American", gender: "Male"),
        ElevenLabsVoice(id: "onwK4e9ZLuTAKqWW03F9", name: "Daniel", description: "Composed, resonant British broadcast authority", category: "premade", accent: "British", gender: "Male"),
        ElevenLabsVoice(id: "JBFqnCBsd6RMkjVDRZzb", name: "George", description: "Warm, theatrical British narrator — great for Ghost, Pirate & Bard", category: "premade", accent: "British", gender: "Male"),
        ElevenLabsVoice(id: "pNInz6obpgDQGcFmaJgB", name: "Adam", description: "Deep, clear primetime announcer cadence", category: "premade", accent: "American", gender: "Male"),
        ElevenLabsVoice(id: "cjVigY5qzO86Huf0OWal", name: "Eric", description: "Approachable, crisp modern studio host", category: "premade", accent: "American", gender: "Male"),
        ElevenLabsVoice(id: "Xb7hH8MSUJpSbSDYk0k2", name: "Alice", description: "Confident, articulate British presenter — sharp & poised", category: "premade", accent: "British", gender: "Female"),
        ElevenLabsVoice(id: "XrExE9yKIg1WjnnlVkGX", name: "Matilda", description: "Warm, upbeat American host with natural sparkle", category: "premade", accent: "American", gender: "Female"),
        ElevenLabsVoice(id: "XB0fDUnXU5powFXDhCwa", name: "Charlotte", description: "Velvety, mysterious cadence — ideal for Noir & Victorian Ghost", category: "premade", accent: "Swedish-English", gender: "Female")
    ]

    /// Curated local Kokoro-82M voices (works with Kokoro-FastAPI :8880, MLX-Audio :8000, or any OpenAI-compatible local TTS server).
    public static let kokoroPresets: [ElevenLabsVoice] = [
        ElevenLabsVoice(id: "am_michael", name: "Michael", description: "Authoritative, warm American quiz-show host — classic Trebek/Jennings feel", category: "kokoro", accent: "American", gender: "Male"),
        ElevenLabsVoice(id: "bm_george", name: "George", description: "Crisp, dignified British quizmaster — ideal for Classic, Ghost, Pirate & Bard", category: "kokoro", accent: "British", gender: "Male"),
        ElevenLabsVoice(id: "af_heart", name: "Heart", description: "Kokoro's flagship expressive American host voice", category: "kokoro", accent: "American", gender: "Female"),
        ElevenLabsVoice(id: "af_bella", name: "Bella", description: "Warm, clear primetime studio presenter", category: "kokoro", accent: "American", gender: "Female"),
        ElevenLabsVoice(id: "am_fenrir", name: "Fenrir", description: "Deep, resonant primetime broadcast announcer", category: "kokoro", accent: "American", gender: "Male"),
        ElevenLabsVoice(id: "bf_emma", name: "Emma", description: "Articulate, charming British television presenter", category: "kokoro", accent: "British", gender: "Female"),
        ElevenLabsVoice(id: "bm_lewis", name: "Lewis", description: "Smooth, composed British studio baritone", category: "kokoro", accent: "British", gender: "Male"),
        ElevenLabsVoice(id: "am_adam", name: "Adam", description: "Clean, conversational American narration voice", category: "kokoro", accent: "American", gender: "Male"),
        ElevenLabsVoice(id: "af_nova", name: "Nova", description: "Upbeat, modern American host with bright energy", category: "kokoro", accent: "American", gender: "Female"),
        ElevenLabsVoice(id: "bm_fable", name: "Fable", description: "Theatrical British storyteller — great for Ghost & Shakespeare", category: "kokoro", accent: "British", gender: "Male"),
        ElevenLabsVoice(id: "am_onyx", name: "Onyx", description: "Velvety, deadpan low voice — great for Film Noir", category: "kokoro", accent: "American", gender: "Male"),
        ElevenLabsVoice(id: "af_sky", name: "Sky", description: "Light, friendly American presenter voice", category: "kokoro", accent: "American", gender: "Female")
    ]

    /// OpenAI audio-native voices for `gpt-audio-mini` and `gpt-audio-1.5` (persona-steered via Chat Completions audio output).
    public static let openAIPresets: [ElevenLabsVoice] = [
        ElevenLabsVoice(id: "cedar", name: "Cedar", description: "OpenAI's flagship warm, poised studio quizmaster voice (Recommended)", category: "openai", accent: "American", gender: "Male"),
        ElevenLabsVoice(id: "marin", name: "Marin", description: "Natural, expressive modern presenter voice (Recommended)", category: "openai", accent: "American", gender: "Female"),
        ElevenLabsVoice(id: "alloy", name: "Alloy", description: "Crisp, balanced, neutral broadcast announcer", category: "openai", accent: "American", gender: "Neutral"),
        ElevenLabsVoice(id: "ash", name: "Ash", description: "Confident, authoritative primetime host cadence", category: "openai", accent: "American", gender: "Male"),
        ElevenLabsVoice(id: "ballad", name: "Ballad", description: "Rich, theatrical storytelling tone — great for Ghost, Pirate & Bard", category: "openai", accent: "British", gender: "Male"),
        ElevenLabsVoice(id: "coral", name: "Coral", description: "Bright, warm, approachable studio presenter", category: "openai", accent: "American", gender: "Female"),
        ElevenLabsVoice(id: "echo", name: "Echo", description: "Smooth, resonant classic baritone announcer", category: "openai", accent: "American", gender: "Male"),
        ElevenLabsVoice(id: "sage", name: "Sage", description: "Calm, articulate, scholarly quizmaster delivery", category: "openai", accent: "American", gender: "Female"),
        ElevenLabsVoice(id: "shimmer", name: "Shimmer", description: "Upbeat, clear, lively television host voice", category: "openai", accent: "American", gender: "Female"),
        ElevenLabsVoice(id: "verse", name: "Verse", description: "Dynamic, expressive cadence — ideal for Rhyming & Noir personas", category: "openai", accent: "American", gender: "Male")
    ]

    /// Parses a Kokoro voice ID (e.g. `af_heart`, `bm_george`, `am_michael`) into a labeled voice card.
    public static func fromKokoroVoiceId(_ rawId: String) -> ElevenLabsVoice {
        let id = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        if let preset = kokoroPresets.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) {
            return preset
        }
        let parts = id.split(separator: "_", maxSplits: 1).map(String.init)
        let prefix = parts.count == 2 ? parts[0].lowercased() : ""
        let rawName = parts.count == 2 ? parts[1] : id
        let displayName = rawName.replacingOccurrences(of: "_", with: " ").capitalized

        let accent: String?
        switch prefix.first {
        case "a": accent = "American"
        case "b": accent = "British"
        case "e": accent = "Spanish"
        case "f": accent = "French"
        case "h": accent = "Hindi"
        case "i": accent = "Italian"
        case "j": accent = "Japanese"
        case "p": accent = "Portuguese"
        case "z": accent = "Mandarin"
        default: accent = nil
        }

        let gender: String?
        switch prefix.dropFirst().first {
        case "f": gender = "Female"
        case "m": gender = "Male"
        default: gender = nil
        }

        return ElevenLabsVoice(
            id: id,
            name: displayName,
            description: "Local Kokoro-82M voice (\(id))",
            category: "kokoro",
            accent: accent,
            gender: gender,
            previewURL: nil
        )
    }
}
