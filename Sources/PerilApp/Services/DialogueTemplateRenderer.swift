import Foundation

/// Structured full-game narrative story motifs detected by `GameNarrativeTracker` so
/// prewritten templated host lines can deliver real match-aware commentary with zero live LLM calls.
public enum NarrativeMotifKind: String, Codable, Sendable, CaseIterable {
    case takesLead = "takes_lead"
    case streak = "streak"
    case categorySweep = "cat_sweep"
    case categoryNearSweep = "cat_near_sweep"
    case categoryPerfect3 = "cat_perfect3"
    case categorySpecialist = "cat_specialist"
    case backAndForthDuel = "duel"
    case leadSeesaw = "lead_seesaw"
    case firstOnBoard = "first_on_board"
    case coldSnap = "cold_snap"
    case tightRace = "tight_race"
    case pullingAway = "pulling_away"
    case categoryKryptonite = "cat_kryptonite"
    case leadDrop = "lead_drop"
    case roundPacing = "round_pacing"
}

public struct NarrativeMotifEvent: Sendable, Equatable {
    public let kind: NarrativeMotifKind
    /// True when this motif should be spoken on a correct/phrasing-warning verdict; false for an incorrect verdict.
    public let appliesToCorrect: Bool
    /// Placeholder values (e.g. `player`, `rival`, `category`, `count`, `gap`, `score`, `round`).
    public let variables: [String: String]
    /// Crisp fallback sentence if neither the board nor the persona defines a template for `kind`.
    public let fallbackLine: String

    public init(
        kind: NarrativeMotifKind,
        appliesToCorrect: Bool,
        variables: [String: String],
        fallbackLine: String
    ) {
        self.kind = kind
        self.appliesToCorrect = appliesToCorrect
        self.variables = variables
        self.fallbackLine = fallbackLine
    }
}

/// Deterministic, <0.1ms template renderer for board-bundled smart-model host dialogue.
/// Lets the fast/small live model do ONLY judging (`{"verdict": ..., "confidence": ...}`),
/// while all spoken host lines come from smart-model-authored (or persona-tailored) templates
/// with `{player}`, `{rival}`, `{category}`, `{answer}`, `{score}`, `{count}`, `{gap}`, and `{selector}` substituted cleanly.
public enum DialogueTemplateRenderer {

    /// Substitutes `{placeholder}` tokens (case-insensitive) and cleans up stray spacing/punctuation.
    public static func render(_ template: String, variables: [String: String]) -> String {
        var result = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        for (rawKey, value) in variables {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            let pattern = "\\{\\s*\(NSRegularExpression.escapedPattern(for: key))\\s*\\}"
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let nsRange = NSRange(result.startIndex..., in: result)
                let escapedVal = NSRegularExpression.escapedTemplate(for: value)
                result = regex.stringByReplacingMatches(in: result, range: nsRange, withTemplate: escapedVal)
            }
        }

        // Collapse accidental double spaces or double periods left by empty/punctuated values
        result = result
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "..", with: ".")
            .replacingOccurrences(of: "!.", with: "!")
            .replacingOccurrences(of: "?.", with: "?")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    public static func formatScoreForSpeech(_ score: Int) -> String {
        if score == 0 { return "even at $0" }
        return score < 0 ? "-$\(abs(score))" : "$\(score)"
    }

    /// Selects the active dialogue bank for a board: uses the board's bundled smart-model pools when
    /// present and persona-compatible (or fills any missing slots from the host persona's built-in script).
    public static func effectiveHelpers(
        boardHelpers: BoardDialogueHelpers?,
        hostProfile: HostProfile
    ) -> BoardDialogueHelpers {
        let fallback = BoardDialogueHelpers.defaultScript(for: hostProfile)
        guard let board = boardHelpers else { return fallback }

        // If the board was scripted specifically for a different theatrical persona (e.g. Pirate board
        // played with Classic host, or Classic board played with Rhyming host), fall back to the active
        // persona's pools while still preserving factual board-level intros/quips if classic.
        let personaCompatible: Bool
        if let sig = board.personaSignature?.trimmingCharacters(in: .whitespacesAndNewlines), !sig.isEmpty {
            personaCompatible = (sig.lowercased() == hostProfile.personaSourceSignature.lowercased())
                || (sig.lowercased().hasPrefix("\(hostProfile.preset.rawValue)|") && hostProfile.preset == .classic && hostProfile.usesStandardBroadcastStyle)
        } else {
            // Unmarked board helpers are written in classic broadcast style
            personaCompatible = hostProfile.usesStandardBroadcastStyle || hostProfile.preset == .classic
        }

        guard personaCompatible else {
            return fallback
        }

        var mergedNarratives = fallback.narrativeTemplates
        for (k, v) in board.narrativeTemplates where !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            mergedNarratives[k] = v
        }

        return BoardDialogueHelpers(
            openingIntro: board.openingIntro ?? fallback.openingIntro,
            doubleRoundIntro: board.doubleRoundIntro ?? fallback.doubleRoundIntro,
            finalPerilTeaser: board.finalPerilTeaser ?? fallback.finalPerilTeaser,
            categoryQuips: board.categoryQuips,
            correctPool: board.correctPool.isEmpty ? fallback.correctPool : board.correctPool,
            incorrectReboundPool: board.incorrectReboundPool.isEmpty ? fallback.incorrectReboundPool : board.incorrectReboundPool,
            incorrectFinalPool: board.incorrectFinalPool.isEmpty ? fallback.incorrectFinalPool : board.incorrectFinalPool,
            noWinnerPool: board.noWinnerPool.isEmpty ? fallback.noWinnerPool : board.noWinnerPool,
            phrasingWarningPool: board.phrasingWarningPool.isEmpty ? fallback.phrasingWarningPool : board.phrasingWarningPool,
            beMoreSpecificPool: board.beMoreSpecificPool.isEmpty ? fallback.beMoreSpecificPool : board.beMoreSpecificPool,
            cutoffRescuePool: board.cutoffRescuePool.isEmpty ? fallback.cutoffRescuePool : board.cutoffRescuePool,
            outOfNegativesPool: board.outOfNegativesPool.isEmpty ? fallback.outOfNegativesPool : board.outOfNegativesPool,
            narrativeTemplates: mergedNarratives,
            personaSignature: board.personaSignature ?? hostProfile.personaSourceSignature
        )
    }

    private static func pick(from pool: [String], seed: Int, fallback: String) -> String {
        guard !pool.isEmpty else { return fallback }
        let idx = abs(seed) % pool.count
        return pool[idx]
    }

    static func leadChangeLine(playerName: String, seed: Int) -> String {
        // Score changes can happen repeatedly on any board, including older scripted boards.
        let lines = [
            "That puts {player} in the lead.",
            "{player} takes the lead.",
            "We have a new leader in {player}.",
            "And now it's {player} on top.",
            "That's enough for {player} to move ahead.",
            "The lead goes to {player}."
        ]
        let index = Int(seed.magnitude % UInt(lines.count))
        return render(lines[index], variables: ["player": playerName])
    }

    static func openingWords(_ line: String) -> String {
        ClueFact.words(line).prefix(2).joined(separator: " ")
    }

    static func repeatsOpening(_ line: String, in recent: [String]) -> Bool {
        recent.contains { openingWords($0) == openingWords(line) }
    }

    /// Resolves a complete, natural, in-character spoken host line for any judge verdict using
    /// the board's bundled smart-model dialogue script (zero live LLM tokens required).
    public static func resolveHostResponse(
        verdict: JudgeVerdict,
        playerName: String,
        expectedAnswer: String,
        categoryTitle: String,
        hostProfile: HostProfile,
        matchContext: JudgeMatchContext,
        rotationSeed: Int = 0
    ) -> String {
        let helpers = effectiveHelpers(boardHelpers: matchContext.boardDialogueHelpers, hostProfile: hostProfile)
        let scoreStr = formatScoreForSpeech(matchContext.projectedScoreIfCorrect)
        let baseVars: [String: String] = [
            "player": playerName,
            "answer": expectedAnswer,
            "category": categoryTitle,
            "score": scoreStr,
            "count": "\(matchContext.currentStreak + 1)"
        ]

        func pickRuling(_ pool: KeyPath<BoardDialogueHelpers, [String]>, fallback: String) -> String {
            let preferred = helpers[keyPath: pool]
            let first = pick(from: preferred, seed: rotationSeed, fallback: fallback)
            let recent = matchContext.recentHostResponses
            guard repeatsOpening(render(first, variables: baseVars), in: recent) else { return first }

            let alternates = preferred + BoardDialogueHelpers.defaultScript(for: hostProfile)[keyPath: pool]
            guard !alternates.isEmpty else { return first }
            let start = Int(rotationSeed.magnitude % UInt(alternates.count))
            for offset in alternates.indices {
                let template = alternates[(start + offset) % alternates.count]
                if !repeatsOpening(render(template, variables: baseVars), in: recent) { return template }
            }
            // When every option was used recently, prefer the one we heard longest ago.
            return alternates.min { lhs, rhs in
                let left = openingWords(render(lhs, variables: baseVars))
                let right = openingWords(render(rhs, variables: baseVars))
                return (recent.lastIndex { openingWords($0) == left } ?? -1)
                    < (recent.lastIndex { openingWords($0) == right } ?? -1)
            } ?? first
        }

        func renderMotif(_ motif: NarrativeMotifEvent) -> String {
            var vars = baseVars
            for (k, v) in motif.variables { vars[k] = v }
            if let tmpl = helpers.narrativeTemplates[motif.kind.rawValue], !tmpl.isEmpty {
                return render(tmpl, variables: vars)
            }
            return render(motif.fallbackLine, variables: vars)
        }

        switch verdict {
        case .correct:
            if matchContext.exitsNegativesIfCorrect {
                if matchContext.projectedScoreIfCorrect == 0 {
                    return hostProfile.fallbackOutOfNegativesLine(playerName: playerName, newScore: 0)
                }
                let tmpl = pickRuling(\.outOfNegativesPool,
                    fallback: hostProfile.fallbackOutOfNegativesLine(playerName: playerName, newScore: matchContext.projectedScoreIfCorrect)
                )
                return JudgeService.ensureOutOfNegativesMention(
                    render(tmpl, variables: baseVars),
                    newScore: matchContext.projectedScoreIfCorrect
                )
            }

            // If the smart Board Writer pre-authored a custom confirmation line for this standout clue
            // (and the host persona matches), use it directly with `{player}` substituted!
            let baseLine: String
            let usedClueSpecificLine: Bool
            if let clueLine = matchContext.clueCorrectLine,
               !clueLine.isEmpty,
               !repeatsOpening(render(clueLine, variables: baseVars), in: matchContext.recentHostResponses),
               (matchContext.boardDialogueHelpers?.matchesPersona(hostProfile) ?? hostProfile.usesStandardBroadcastStyle) {
                baseLine = render(clueLine, variables: baseVars)
                usedClueSpecificLine = true
            } else {
                let tmpl = pickRuling(\.correctPool,
                    fallback: hostProfile.fallbackCorrectLine(playerName: playerName)
                )
                baseLine = render(tmpl, variables: baseVars)
                usedClueSpecificLine = false
            }

            // Enrich with AT MOST ONE crisp beat (narrative story beat > lead change > streak > category quip > tidbit)
            if let motif = matchContext.narrativeMotif, motif.appliesToCorrect {
                var line = JudgeService.appendDialogueHelper(renderMotif(motif), to: baseLine)
                if matchContext.completesCategory, let quip = matchContext.categoryHostQuip, !quip.isEmpty {
                    line = JudgeService.appendDialogueHelper(render(quip, variables: baseVars), to: line)
                }
                return line
            }
            if let prewrittenBeat = matchContext.prewrittenNarrativeLine, !prewrittenBeat.isEmpty {
                var line = JudgeService.appendDialogueHelper(render(prewrittenBeat, variables: baseVars), to: baseLine)
                if matchContext.completesCategory, let quip = matchContext.categoryHostQuip, !quip.isEmpty {
                    line = JudgeService.appendDialogueHelper(render(quip, variables: baseVars), to: line)
                }
                return line
            }
            if matchContext.takesLeadIfCorrect {
                return JudgeService.appendDialogueHelper(
                    leadChangeLine(playerName: playerName, seed: matchContext.leadRotationSeed),
                    to: baseLine
                )
            }
            if matchContext.currentStreak == 2 || (matchContext.currentStreak > 2 && (matchContext.currentStreak + 1).isMultiple(of: 5)) {
                let streakTmpl = helpers.narrativeTemplates[NarrativeMotifKind.streak.rawValue]
                    ?? "That's {count} in a row!"
                return JudgeService.appendDialogueHelper(render(streakTmpl, variables: baseVars), to: baseLine)
            }
            if matchContext.completesCategory {
                if let quip = matchContext.categoryHostQuip, !quip.isEmpty {
                    return JudgeService.appendDialogueHelper(render(quip, variables: baseVars), to: baseLine)
                }
                return JudgeService.appendDialogueHelper("That finishes off the category.", to: baseLine)
            }
            if !usedClueSpecificLine, let tidbit = matchContext.clueTidbit, !tidbit.isEmpty {
                return JudgeService.appendDialogueHelper(render(tidbit, variables: baseVars), to: baseLine)
            }
            return baseLine

        case .phrasingWarning:
            let tmpl = pickRuling(\.phrasingWarningPool,
                fallback: "We'll give you that one, {player} — just remember your phrasing next time."
            )
            var line = render(tmpl, variables: baseVars)
            if matchContext.exitsNegativesIfCorrect {
                line = JudgeService.ensureOutOfNegativesMention(line, newScore: matchContext.projectedScoreIfCorrect)
            } else if let tidbit = matchContext.clueTidbit, !tidbit.isEmpty {
                line = JudgeService.appendDialogueHelper(render(tidbit, variables: baseVars), to: line)
            }
            return line

        case .needsMoreSpecific:
            let tmpl = pickRuling(\.beMoreSpecificPool,
                fallback: "Be more specific, {player}."
            )
            return render(tmpl, variables: baseVars)

        case .cutOff:
            let tmpl = pickRuling(\.cutoffRescuePool,
                fallback: "Go ahead, {player} — finish your answer."
            )
            return render(tmpl, variables: baseVars)

        case .incorrect:
            if matchContext.canRebound {
                // STRICT ZERO-SPOILER: never reveal the answer or tidbit while rebounds are open!
                let tmpl = pickRuling(\.incorrectReboundPool,
                    fallback: hostProfile.fallbackIncorrectLine(playerName: playerName)
                )
                var line = render(tmpl, variables: baseVars)
                if let motif = matchContext.narrativeMotif, !motif.appliesToCorrect {
                    line = JudgeService.appendDialogueHelper(renderMotif(motif), to: line)
                }
                return line
            } else {
                let tmpl = pickRuling(\.incorrectFinalPool,
                    fallback: "Sorry, {player} — we were looking for {answer}."
                )
                var line = render(tmpl, variables: baseVars)
                if let tidbit = matchContext.clueTidbit, !tidbit.isEmpty {
                    line = JudgeService.appendDialogueHelper(render(tidbit, variables: baseVars), to: line)
                } else if let motif = matchContext.narrativeMotif, !motif.appliesToCorrect {
                    line = JudgeService.appendDialogueHelper(renderMotif(motif), to: line)
                }
                return line
            }
        }
    }

    /// Resolves a zero-LLM triple-stumper reveal from the board's bundled script & clue helpers.
    public static func resolveNoWinnerReveal(
        expectedAnswer: String,
        clueNoWinnerLine: String?,
        clueTidbit: String?,
        boardHelpers: BoardDialogueHelpers?,
        hostProfile: HostProfile,
        rotationSeed: Int = 0,
        recentHostResponses: [String] = []
    ) -> String {
        let variables = ["answer": expectedAnswer]
        let personaMatches = boardHelpers?.matchesPersona(hostProfile) ?? hostProfile.usesStandardBroadcastStyle
        if personaMatches, let customLine = clueNoWinnerLine?.trimmingCharacters(in: .whitespacesAndNewlines), !customLine.isEmpty,
           !repeatsOpening(render(customLine, variables: variables), in: recentHostResponses) {
            return render(customLine, variables: variables)
        }
        let helpers = effectiveHelpers(boardHelpers: boardHelpers, hostProfile: hostProfile)
        let preferred = helpers.noWinnerPool.filter {
            !repeatsOpening(render($0, variables: variables), in: recentHostResponses)
        }
        let alternatives = BoardDialogueHelpers.defaultScript(for: hostProfile).noWinnerPool.filter {
            !repeatsOpening(render($0, variables: variables), in: recentHostResponses)
        }
        let tmpl = pick(
            from: (preferred + alternatives).isEmpty ? helpers.noWinnerPool : (preferred.isEmpty ? alternatives : preferred),
            seed: rotationSeed,
            fallback: "We were looking for {answer}."
        )
        var line = render(tmpl, variables: variables)
        if let tidbit = clueTidbit?.trimmingCharacters(in: .whitespacesAndNewlines), !tidbit.isEmpty {
            line = JudgeService.appendDialogueHelper(tidbit, to: line)
        }
        return line
    }

    /// Builds concrete TTS prefetch lines by expanding the board's templated pools with the active player roster.
    public static func prewarmableTemplatedLines(
        boardHelpers: BoardDialogueHelpers?,
        hostProfile: HostProfile,
        playerNames: [String]
    ) -> [String] {
        let helpers = effectiveHelpers(boardHelpers: boardHelpers, hostProfile: hostProfile)
        let names = playerNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var lines: [String] = []
        var seen = Set<String>()
        func add(_ text: String) {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean).inserted else { return }
            lines.append(clean)
        }
        for name in names.prefix(4) {
            let vars = ["player": name]
            for tmpl in helpers.correctPool.prefix(4) {
                add(render(tmpl, variables: vars))
            }
            for tmpl in helpers.incorrectReboundPool.prefix(3) {
                add(render(tmpl, variables: vars))
            }
            if let specific = helpers.beMoreSpecificPool.first {
                add(render(specific, variables: vars))
            }
            if let cutoff = helpers.cutoffRescuePool.first {
                add(render(cutoff, variables: vars))
            }
        }
        return lines
    }
}
