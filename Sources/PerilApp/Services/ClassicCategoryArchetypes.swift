import Foundation

public enum CategoryArchetypeBucket: String, Sendable, CaseIterable {
    case wordplay
    case knowledge
    case popCultureAndLife
    case multimedia
}

public struct CategoryArchetype: Sendable, Equatable, Hashable {
    public let titleHint: String
    public let bucket: CategoryArchetypeBucket
    public let description: String
    public let spokenRuleHint: String?
    public let prefersMediaKind: ClueMediaKind?

    public init(
        titleHint: String,
        bucket: CategoryArchetypeBucket,
        description: String,
        spokenRuleHint: String? = nil,
        prefersMediaKind: ClueMediaKind? = nil
    ) {
        self.titleHint = titleHint
        self.bucket = bucket
        self.description = description
        self.spokenRuleHint = spokenRuleHint
        self.prefersMediaKind = prefersMediaKind
    }
}

public struct EpisodeCategoryBlueprint: Sendable, Equatable {
    public let singleRound: [CategoryArchetype]
    public let doubleRound: [CategoryArchetype]
}

/// Curated, 100% IP-clean deck of classic television quiz-show category archetypes
/// (wordplay formats, broad knowledge staples, pop-culture/lifestyle angles, and visual/musical clues)
/// used to give AI, Hybrid, and Truly Random boards authentic broadcast variety and craft.
public enum ClassicCategoryArchetypes {
    public static let wordplay: [CategoryArchetype] = [
        CategoryArchetype(
            titleHint: "QUOTED-LETTER WORDS (e.g. \"CAR\" POOL, \"SUN\" SHINE, \"ART\" HOUSE)",
            bucket: .wordplay,
            description: "Pick a punchy 2-3 letter sequence in quotes; every answer begins with or contains those exact letters.",
            spokenRuleHint: "Each correct response begins with/contains the spelled-out letters."
        ),
        CategoryArchetype(
            titleHint: "BEFORE & AFTER",
            bucket: .wordplay,
            description: "Combine two familiar names, titles, or phrases that share a middle overlapping word (e.g. 'Wheel of Fortune Cookie').",
            spokenRuleHint: "Combine two familiar names or phrases that share an overlapping word."
        ),
        CategoryArchetype(
            titleHint: "RHYME TIME",
            bucket: .wordplay,
            description: "Every correct response is a clever two-word rhyming pair (e.g. 'Snail Mail', 'Fake Lake').",
            spokenRuleHint: "Each correct response is a pair of rhyming words."
        ),
        CategoryArchetype(
            titleHint: "4-LETTER WORDS",
            bucket: .wordplay,
            description: "Every correct response is a crisp 4-letter English word.",
            spokenRuleHint: "Every correct response is a 4-letter word."
        ),
        CategoryArchetype(
            titleHint: "5-LETTER WORDS",
            bucket: .wordplay,
            description: "Every correct response is a 5-letter English word.",
            spokenRuleHint: "Every correct response is a 5-letter word."
        ),
        CategoryArchetype(
            titleHint: "DOUBLE LETTERS",
            bucket: .wordplay,
            description: "Every correct response contains consecutive doubled letters (e.g. 'balloon', 'coffee', 'bookkeeper').",
            spokenRuleHint: "Every correct response contains consecutive doubled letters."
        ),
        CategoryArchetype(
            titleHint: "PALINDROMES",
            bucket: .wordplay,
            description: "Every correct response reads the exact same forward and backward (e.g. 'kayak', 'civic', 'radar').",
            spokenRuleHint: "Every correct response is a palindrome reading the same forward and backward."
        ),
        CategoryArchetype(
            titleHint: "ANAGRAMS",
            bucket: .wordplay,
            description: "Rearrange the letters of a highlighted word/phrase in each clue to form the correct response.",
            spokenRuleHint: "Rearrange the letters in each clue to find the correct response."
        ),
        CategoryArchetype(
            titleHint: "HOMOPHONES",
            bucket: .wordplay,
            description: "Each clue plays on two English words that sound alike but have different spellings and meanings.",
            spokenRuleHint: "Each clue points to words that sound alike."
        ),
        CategoryArchetype(
            titleHint: "SILENT LETTERS",
            bucket: .wordplay,
            description: "Every correct response starts with or features a silent letter (e.g. 'knight', 'pneumonia', 'gnocchi').",
            spokenRuleHint: "Every correct response features a silent letter."
        ),
        CategoryArchetype(
            titleHint: "THE ANSWER'S IN THE CLUE",
            bucket: .wordplay,
            description: "Playful hiding-in-plain-sight clues where the canonical answer literally appears inside the clue wording.",
            spokenRuleHint: "Pay close attention—each correct response is hiding right inside the clue."
        ),
        CategoryArchetype(
            titleHint: "COMMON BONDS",
            bucket: .wordplay,
            description: "List three seemingly unrelated items; contestants name the single category, word, or trait they all share.",
            spokenRuleHint: "Name what the three items in each clue have in common."
        ),
        CategoryArchetype(
            titleHint: "INITIALS",
            bucket: .wordplay,
            description: "Every correct response is a famous 3- or 4-letter acronym or initialism (e.g. NASA, DNA, RSVP, OPEC).",
            spokenRuleHint: "Every correct response is a well-known set of initials or acronym."
        ),
        CategoryArchetype(
            titleHint: "NUMBER, PLEASE",
            bucket: .wordplay,
            description: "Every correct response is a specific number.",
            spokenRuleHint: "Every correct response in this category is a number."
        )
    ]

    public static let knowledge: [CategoryArchetype] = [
        CategoryArchetype(titleHint: "WORLD CAPITALS", bucket: .knowledge, description: "National capitals and civic landmarks across the globe."),
        CategoryArchetype(titleHint: "BODIES OF WATER", bucket: .knowledge, description: "Rivers, straits, seas, gulfs, and great lakes."),
        CategoryArchetype(titleHint: "ISLANDS OF THE WORLD", bucket: .knowledge, description: "Notable islands, archipelagos, and island nations."),
        CategoryArchetype(titleHint: "MOUNTAINS & VOLCANOES", bucket: .knowledge, description: "Iconic peaks, ranges, and volcanic eruptions."),
        CategoryArchetype(titleHint: "U.S. GEOGRAPHY", bucket: .knowledge, description: "States, capitals, national parks, and American regions."),
        CategoryArchetype(titleHint: "ANCIENT CIVILIZATIONS", bucket: .knowledge, description: "Egypt, Greece, Rome, Mesopotamia, Maya, and Inca history."),
        CategoryArchetype(titleHint: "TURNING POINTS IN HISTORY", bucket: .knowledge, description: "Pivotal treaties, revolutions, and world-changing dates."),
        CategoryArchetype(titleHint: "U.S. PRESIDENTS", bucket: .knowledge, description: "American presidents, elections, and White House history."),
        CategoryArchetype(titleHint: "ROYALTY & EMPIRES", bucket: .knowledge, description: "Monarchs, dynasties, and historic empires worldwide."),
        CategoryArchetype(titleHint: "EXPLORERS & VOYAGES", bucket: .knowledge, description: "Historic expeditions across land, sea, poles, and space."),
        CategoryArchetype(titleHint: "BOOKS & AUTHORS", bucket: .knowledge, description: "Classic and modern literature, novelists, and memorable characters."),
        CategoryArchetype(titleHint: "SHAKESPEARE", bucket: .knowledge, description: "The Bard's plays, characters, quotes, and stage settings."),
        CategoryArchetype(titleHint: "MYTHOLOGY", bucket: .knowledge, description: "Greek, Roman, Norse, Egyptian, and world myths."),
        CategoryArchetype(titleHint: "PHILOSOPHY & BIG IDEAS", bucket: .knowledge, description: "Great thinkers, schools of thought, and economic or political concepts."),
        CategoryArchetype(titleHint: "THE HUMAN BODY", bucket: .knowledge, description: "Anatomy, organs, medicine, and biology."),
        CategoryArchetype(titleHint: "SPACE & ASTRONOMY", bucket: .knowledge, description: "Planets, moons, stars, telescopes, and spaceflight."),
        CategoryArchetype(titleHint: "THE PERIODIC TABLE", bucket: .knowledge, description: "Chemical elements, symbols, compounds, and everyday chemistry."),
        CategoryArchetype(titleHint: "WILD KINGDOM", bucket: .knowledge, description: "Animals, ecosystems, marine life, and evolution."),
        CategoryArchetype(titleHint: "INVENTIONS & DISCOVERIES", bucket: .knowledge, description: "Breakthrough technologies, scientists, and everyday origins."),
        CategoryArchetype(titleHint: "WEATHER & EARTH SCIENCE", bucket: .knowledge, description: "Geology, meteorology, climate phenomena, and minerals.")
    ]

    public static let popCultureAndLife: [CategoryArchetype] = [
        CategoryArchetype(titleHint: "AT THE MOVIES", bucket: .popCultureAndLife, description: "Beloved films, directors, iconic quotes, and cinema history."),
        CategoryArchetype(titleHint: "GOLDEN AGE OF TV", bucket: .popCultureAndLife, description: "Classic sitcoms, prestige dramas, and iconic television moments."),
        CategoryArchetype(titleHint: "POP & ROCK", bucket: .popCultureAndLife, description: "Chart-topping bands, albums, lyrics, and music legends."),
        CategoryArchetype(titleHint: "BROADWAY & THEATER", bucket: .popCultureAndLife, description: "Stage musicals, playwrights, and Tony-winning shows."),
        CategoryArchetype(titleHint: "VIDEO GAMES", bucket: .popCultureAndLife, description: "Arcade classics, consoles, iconic characters, and gaming milestones."),
        CategoryArchetype(titleHint: "FOOD & DRINK", bucket: .popCultureAndLife, description: "World cuisines, spices, culinary techniques, and famous dishes."),
        CategoryArchetype(titleHint: "COCKTAILS & SPIRITS", bucket: .popCultureAndLife, description: "Classic cocktails, wines, brewing, coffee, and tea."),
        CategoryArchetype(titleHint: "SPORTS LEGENDS", bucket: .popCultureAndLife, description: "Olympics, championships, records, and sporting rules."),
        CategoryArchetype(titleHint: "GAMES & TOYS", bucket: .popCultureAndLife, description: "Board games, puzzles, card games, and childhood classics."),
        CategoryArchetype(titleHint: "BRANDS & SLOGANS", bucket: .popCultureAndLife, description: "Famous companies, ad taglines, and business history."),
        CategoryArchetype(titleHint: "FIRST LINES", bucket: .popCultureAndLife, description: "Identify the famous novel, speech, or song from its opening line."),
        CategoryArchetype(titleHint: "WHO SAID IT?", bucket: .popCultureAndLife, description: "Match memorable historical or cultural quotes to their speakers."),
        CategoryArchetype(titleHint: "NAME THE DECADE", bucket: .popCultureAndLife, description: "Pinpoint the decade (e.g. 'the 1960s') of iconic cultural milestones."),
        CategoryArchetype(titleHint: "COLORFUL PHRASES", bucket: .popCultureAndLife, description: "Idioms and expressions containing a color word."),
        CategoryArchetype(titleHint: "POTPOURRI", bucket: .popCultureAndLife, description: "A lively grab-bag of quirky general knowledge.")
    ]

    public static let multimedia: [CategoryArchetype] = [
        CategoryArchetype(
            titleHint: "ON THE MAP (PHOTO CLUE)",
            bucket: .multimedia,
            description: "Iconic landmarks and natural wonders—great for a 'Look at the Monitor' photo clue.",
            prefersMediaKind: .photo
        ),
        CategoryArchetype(
            titleHint: "CANVAS & SCULPTURE (PHOTO CLUE)",
            bucket: .multimedia,
            description: "Famous paintings, frescoes, and sculptures—great for a 'Look at the Monitor' photo clue.",
            prefersMediaKind: .photo
        ),
        CategoryArchetype(
            titleHint: "ARCHITECTURAL WONDERS (PHOTO CLUE)",
            bucket: .multimedia,
            description: "World-famous bridges, cathedrals, towers, and palaces—great for a photo clue.",
            prefersMediaKind: .photo
        ),
        CategoryArchetype(
            titleHint: "CREATURES GREAT & SMALL (PHOTO CLUE)",
            bucket: .multimedia,
            description: "Distinctive animals and wildlife—great for a 'Look at the Monitor' photo clue.",
            prefersMediaKind: .photo
        ),
        CategoryArchetype(
            titleHint: "CLASSICAL MASTERWORKS (MUSICAL CLUE)",
            bucket: .multimedia,
            description: "Iconic symphonies, concertos, and operas—great for a playable 'Listen to This' musical clue.",
            prefersMediaKind: .audio
        ),
        CategoryArchetype(
            titleHint: "SOUNDS & INSTRUMENTS (MUSICAL CLUE)",
            bucket: .multimedia,
            description: "Distinctive musical instruments and world genres—great for a 'Listen to This' audio clue.",
            prefersMediaKind: .audio
        )
    ]

    public static var all: [CategoryArchetype] {
        wordplay + knowledge + popCultureAndLife + multimedia
    }

    /// Samples a balanced 12-slot TV episode blueprint (6 Single Peril + 6 Double Peril)
    /// with 100% disjoint archetypes across both rounds, guaranteeing classic Jeopardy variety:
    /// - 1 signature wordplay format per round (2 different formats total)
    /// - 1 multimedia-friendly visual/musical slot per round (1 photo + 1 musical across the episode)
    /// - Balanced mix of broad knowledge & playful pop culture/lifestyle categories
    public static func sampleEpisodeBlueprint() -> EpisodeCategoryBlueprint {
        var wp = wordplay.shuffled()
        var kn = knowledge.shuffled()
        var pc = popCultureAndLife.shuffled()
        let photoMedia = multimedia.filter { $0.prefersMediaKind == .photo }.shuffled()
        let audioMedia = multimedia.filter { $0.prefersMediaKind == .audio }.shuffled()

        let single: [CategoryArchetype] = [
            kn.removeFirst(),
            kn.removeFirst(),
            pc.removeFirst(),
            pc.removeFirst(),
            photoMedia.first ?? kn.removeFirst(),
            wp.removeFirst()
        ].shuffled()

        let double: [CategoryArchetype] = [
            kn.removeFirst(),
            kn.removeFirst(),
            kn.removeFirst(),
            pc.removeFirst(),
            audioMedia.first ?? kn.removeFirst(),
            wp.removeFirst()
        ].shuffled()

        return EpisodeCategoryBlueprint(singleRound: single, doubleRound: double)
    }

    /// Formats a blueprint round into concise prompt bullets for the AI Producer.
    public static func formatPromptGuide(for archetypes: [CategoryArchetype], trulyRandom: Bool) -> String {
        let header = trulyRandom
            ? "Classic Quiz-Show Episode Blueprint (use this exact balanced mix of 6 eclectic archetypes—invent punchy ALL-CAPS titles for each):"
            : "Optional Format Lenses (apply 1–2 of these Jeopardy category FORMATS through the lens of the theme — e.g. themed wordplay or a themed Photo/Musical clue — NEVER let these pull categories off-theme):"
        // For themed boards, only offer format-based wordplay & multimedia lenses rather than unrelated subject buckets!
        let slice: [CategoryArchetype]
        if trulyRandom {
            slice = archetypes
        } else {
            let lenses = archetypes.filter { $0.bucket == .wordplay || $0.bucket == .multimedia }
            slice = lenses.isEmpty ? Array(archetypes.prefix(2)) : Array(lenses.prefix(2))
        }
        let lines = slice.enumerated().map { idx, a in
            let ruleNote = a.spokenRuleHint.map { " [Host Rule Subtitle: \($0)]" } ?? ""
            return "  \(idx + 1). \(a.titleHint) — \(a.description)\(ruleNote)"
        }.joined(separator: "\n")
        return "\(header)\n\(lines)"
    }
}
