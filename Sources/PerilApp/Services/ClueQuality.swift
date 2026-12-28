import Foundation

/// The factual content of a clue, independent of board, category, dollar value, or source ID.
public struct ClueFact: Codable, Sendable {
    public let prompt: String
    public let answer: String
    public let aliases: [String]

    public init(prompt: String, answer: String, aliases: [String] = []) {
        self.prompt = prompt
        self.answer = answer
        self.aliases = aliases
    }

    init(_ clue: Clue) {
        self.init(prompt: clue.prompt, answer: clue.answer, aliases: clue.acceptableAnswers)
    }

    init(_ clue: FinalClue) {
        self.init(prompt: clue.prompt, answer: clue.answer, aliases: clue.acceptableAnswers)
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func answerWords(_ text: String) -> [String] {
        var words = words(text)
        if words.count > 2, ["what", "who", "where", "when"].contains(words[0]), ["is", "are", "was", "were"].contains(words[1]) {
            words.removeFirst(2)
        }
        if words.count > 1, ["the", "a", "an"].contains(words[0]) { words.removeFirst() }
        return words
    }

    var promptKey: String { Self.words(prompt).joined() }
    var answerKeys: Set<String> {
        Set(([answer] + aliases).map { Self.answerWords($0).joined() }.filter { !$0.isEmpty })
    }
}

/// Accepts one copy of an answer or prompt. Reciprocal answer mentions also rule out a pair
/// (e.g. France → Paris and Paris → France), with whole-word matching to avoid substring collisions.
struct ClueQualityIndex {
    private struct Entry {
        let prompt: String
        let phrase: String
    }

    private var prompts: Set<String> = []
    private var answers: Set<String> = []
    private var answersByFirstWord: [String: [Entry]] = [:]

    init(_ facts: [ClueFact] = []) {
        for fact in facts { insert(fact) }
    }

    func repeats(_ fact: ClueFact) -> Bool {
        prompts.contains(fact.promptKey) || !answers.isDisjoint(with: fact.answerKeys)
    }

    func permits(_ fact: ClueFact) -> Bool {
        guard !fact.promptKey.isEmpty, !ClueFact.answerWords(fact.answer).isEmpty, !repeats(fact) else { return false }
        let promptWords = ClueFact.words(fact.prompt)
        let prompt = " " + promptWords.joined(separator: " ") + " "
        let phrases = Self.answerPhrases(fact)
        return !Set(promptWords).contains { word in
            answersByFirstWord[word]?.contains { earlier in
                prompt.contains(earlier.phrase) && phrases.contains { earlier.prompt.contains($0.phrase) }
            } ?? false
        }
    }

    mutating func insert(_ fact: ClueFact) {
        prompts.insert(fact.promptKey)
        answers.formUnion(fact.answerKeys)
        let prompt = " " + ClueFact.words(fact.prompt).joined(separator: " ") + " "
        for (word, phrase) in Self.answerPhrases(fact) {
            answersByFirstWord[word, default: []].append(Entry(prompt: prompt, phrase: phrase))
        }
    }

    private static func answerPhrases(_ fact: ClueFact) -> [(firstWord: String, phrase: String)] {
        ([fact.answer] + fact.aliases).compactMap { answer in
            let words = ClueFact.answerWords(answer)
            guard let firstWord = words.first, words.joined().count >= 2 else { return nil }
            return (firstWord, " " + words.joined(separator: " ") + " ")
        }
    }
}

extension GameBoard {
    var clueFacts: [ClueFact] {
        (singleRound + doubleRound).flatMap(\.clues).map(ClueFact.init) + [ClueFact(finalClue)]
    }
}
