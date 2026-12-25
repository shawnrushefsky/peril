import Foundation

/// Speech-only text normalizer for Kokoro Local TTS (`kokoro-onnx` / `espeak-ng`).
/// Leaves on-screen TV text completely untouched while turning raw trivia digits, dollar scores,
/// years, decades, ordinals, percentages, decimals, and shouting ALL-CAPS category titles into
/// natural spoken English so Kokoro reads them smoothly like a broadcast host.
public enum KokoroSpeechNormalizer {

    private static let ones = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen",
        "seventeen", "eighteen", "nineteen"
    ]

    private static let tens = [
        "", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"
    ]

    private static let ordinalOnes = [
        "zeroth", "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth",
        "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth",
        "seventeenth", "eighteenth", "nineteenth"
    ]

    private static let ordinalTens = [
        "", "", "twentieth", "thirtieth", "fortieth", "fiftieth", "sixtieth", "seventieth", "eightieth", "ninetieth"
    ]

    private static let decadeWords: [Int: String] = [
        0: "hundreds", 10: "tens", 20: "twenties", 30: "thirties", 40: "forties",
        50: "fifties", 60: "sixties", 70: "seventies", 80: "eighties", 90: "nineties"
    ]

    /// Acronyms & initialisms that should remain uppercase (not lowercased when normalizing ALL-CAPS headers).
    private static let preservedAcronyms: Set<String> = [
        "US", "USA", "UK", "UN", "EU", "DC", "NY", "NYC", "LA", "SF",
        "TV", "AI", "DNA", "RNA", "FBI", "CIA", "NSA", "NASA", "NATO", "OPEC", "WHO",
        "NFL", "NBA", "MLB", "NHL", "MLS", "FIFA", "UFC", "PGA", "NCAA",
        "CEO", "CFO", "CTO", "GDP", "IPO", "IRS", "FDA", "FAA", "FCC", "DMV",
        "MTV", "HBO", "BBC", "CNN", "NBC", "CBS", "ABC", "PBS", "NPR", "ESPN",
        "HTML", "CSS", "SQL", "CPU", "GPU", "RAM", "USB", "LED", "LCD", "GPS", "VPN", "API", "URL",
        "UFO", "VIP", "MVP", "SOS", "DIY", "FAQ", "ATM", "PIN", "ID", "IQ", "DJ", "MC", "PR", "HR",
        "CD", "DVD", "VHS", "LP", "EP", "AM", "FM", "PM", "BC", "AD", "BCE", "CE",
        "MIT", "UCLA", "NYU", "USC", "PHD", "MD", "JD", "MBA", "RN",
        "II", "III", "IV", "VI", "VII", "VIII", "IX", "XI", "XII", "XIII", "XIV", "XV", "XVI", "XVII", "XVIII", "XIX", "XX", "XXI"
    ]

    private static let measurementUnits: Set<String> = [
        "feet", "foot", "ft", "miles", "mile", "mi", "meters", "meter", "metres", "metre", "m",
        "kilometers", "kilometer", "kilometres", "km", "yards", "yard", "inches", "inch",
        "pounds", "pound", "lbs", "tons", "ton", "kilograms", "kg", "grams", "gram", "ounces", "oz",
        "acres", "acre", "gallons", "gallon", "liters", "liter", "litres",
        "hours", "hour", "minutes", "minute", "seconds", "second", "days", "day", "weeks", "months", "years",
        "people", "passengers", "soldiers", "troops", "inhabitants", "residents", "students", "members",
        "species", "islands", "stars", "pages", "words", "songs", "episodes", "games", "points",
        "degrees", "calories", "watts", "volts", "megawatts", "hertz", "dollars", "cents", "euros"
    ]

    /// Converts raw trivia/host text into Kokoro-friendly spoken English.
    public static func normalize(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // 1. Clean common punctuation & trivia shorthand
        text = text.replacingOccurrences(of: "’", with: "'")
        text = text.replacingOccurrences(of: #"\s+&\s+"#, with: " and ", options: .regularExpression)
        text = replaceMatches(in: text, pattern: #"\bWWII\b"#) { _ in "World War Two" }
        text = replaceMatches(in: text, pattern: #"\bWWI\b"#) { _ in "World War One" }
        text = replaceMatches(in: text, pattern: #"\bU\.S\.A\."#) { _ in "U. S. A." }
        text = replaceMatches(in: text, pattern: #"\bU\.S\."#) { _ in "U. S." }
        text = replaceMatches(in: text, pattern: #"\bU\.K\."#) { _ in "U. K." }
        text = replaceMatches(in: text, pattern: #"\bD\.C\."#) { _ in "D. C." }

        // 2. Soften shouting ALL-CAPS category titles (so espeak-ng doesn't spell out short words like "ART" or "WAR")
        text = normalizeAllCapsRuns(text)

        // 3. Dollar amounts: -$400, $600, $1,200, $2,000, $19.99
        text = replaceMatches(in: text, pattern: #"(-)?\$\s*(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{2}))?"#) { groups in
            let isNeg = !(groups[1] ?? "").isEmpty
            let wholeStr = (groups[2] ?? "0").replacingOccurrences(of: ",", with: "")
            let whole = Int(wholeStr) ?? 0
            let centsStr = groups[3]

            let prefix = isNeg ? "minus " : ""
            if let centsStr, let cents = Int(centsStr), cents > 0 {
                let dollarWord = whole == 1 ? "dollar" : "dollars"
                let centWord = cents == 1 ? "cent" : "cents"
                return "\(prefix)\(spellCardinal(whole, preferHundreds: true)) \(dollarWord) and \(spellCardinal(cents)) \(centWord)"
            }
            let dollarWord = whole == 1 ? "dollar" : "dollars"
            return "\(prefix)\(spellCardinal(whole, preferHundreds: true)) \(dollarWord)"
        }

        // 4. Decades: 1980s, 1980's, 2000s, '90s
        text = replaceMatches(in: text, pattern: #"\b(1[0-9]|20)([0-9]0)'?s\b"#) { groups in
            guard let century = Int(groups[1] ?? ""), let dec = Int(groups[2] ?? "") else { return groups[0] ?? "" }
            if century == 20 && dec == 0 { return "two thousands" }
            if century == 20 { return "twenty \(decadeWords[dec] ?? "\(dec)s")" }
            return "\(spellCardinal(century)) \(decadeWords[dec] ?? "\(dec)s")"
        }
        text = replaceMatches(in: text, pattern: #"(?<![A-Za-z0-9])'([0-9]0)s\b"#) { groups in
            guard let dec = Int(groups[1] ?? "") else { return groups[0] ?? "" }
            if dec == 0 { return "two thousands" }
            return decadeWords[dec] ?? (groups[0] ?? "")
        }

        // 5. Ordinals: 1st, 2nd, 3rd, 19th-century, 21st
        text = replaceMatches(in: text, pattern: #"\b(\d+)(?:st|nd|rd|th)\b"#, options: [.caseInsensitive]) { groups in
            guard let n = Int(groups[1] ?? ""), n >= 0, n <= 9999 else { return groups[0] ?? "" }
            return spellOrdinal(n)
        }

        // 6. Percentages: 42%, 99.5%
        text = replaceMatches(in: text, pattern: #"(-)?(\d+(?:,\d{3})*)(?:\.(\d+))?%"#) { groups in
            let isNeg = !(groups[1] ?? "").isEmpty
            let whole = Int((groups[2] ?? "0").replacingOccurrences(of: ",", with: "")) ?? 0
            let prefix = isNeg ? "minus " : ""
            if let frac = groups[3], !frac.isEmpty {
                return "\(prefix)\(spellCardinal(whole)) point \(spellDigits(frac)) percent"
            }
            return "\(prefix)\(spellCardinal(whole)) percent"
        }

        // 7. Year ranges: 1939–1945, 1914-1918
        text = replaceMatches(in: text, pattern: #"\b(1[0-9]{3}|20[0-9]{2})\s*[-–—]\s*(1[0-9]{3}|20[0-9]{2})\b"#) { groups in
            guard let y1 = Int(groups[1] ?? ""), let y2 = Int(groups[2] ?? "") else { return groups[0] ?? "" }
            return "\(spellYear(y1)) to \(spellYear(y2))"
        }

        // 8. Decimals: 3.14, 98.6
        text = replaceMatches(in: text, pattern: #"\b(\d+)\.(\d+)\b"#) { groups in
            guard let whole = Int(groups[1] ?? ""), let frac = groups[2] else { return groups[0] ?? "" }
            return "\(spellCardinal(whole)) point \(spellDigits(frac))"
        }

        // 9. Standalone 4-digit years (1001–2099), unless followed by a measurement/count unit
        text = replaceYearTokens(in: text)

        // 10. Remaining comma-formatted or standalone integers (with optional leading minus)
        text = replaceMatches(in: text, pattern: #"(?<![A-Za-z0-9#])(-)?(\d{1,3}(?:,\d{3})+|\d+)\b"#) { groups in
            let isNeg = !(groups[1] ?? "").isEmpty
            let digits = (groups[2] ?? "").replacingOccurrences(of: ",", with: "")
            guard let n = Int(digits), n <= 999_999_999_999 else { return groups[0] ?? "" }
            let prefix = isNeg ? "minus " : ""
            let preferHundreds = (n >= 1100 && n <= 9900 && n % 100 == 0 && n % 1000 != 0)
            return "\(prefix)\(spellCardinal(n, preferHundreds: preferHundreds))"
        }

        // Collapse accidental double spaces
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Spoken Number Formatters

    public static func spellYear(_ year: Int) -> String {
        guard year >= 1000 && year <= 2099 else { return spellCardinal(year) }
        if year == 2000 { return "two thousand" }
        if year > 2000 && year < 2010 {
            return "two thousand \(ones[year - 2000])"
        }
        let high = year / 100
        let low = year % 100
        if low == 0 {
            return "\(spellCardinal(high)) hundred"
        }
        if low < 10 {
            return "\(spellCardinal(high)) oh \(ones[low])"
        }
        return "\(spellCardinal(high)) \(spellUnder100(low))"
    }

    public static func spellCardinal(_ value: Int, preferHundreds: Bool = false) -> String {
        if value < 0 { return "minus \(spellCardinal(-value, preferHundreds: preferHundreds))" }
        if value == 0 { return "zero" }

        // Broadcast style for clean multiples of 100 between 1,100 and 9,900 (e.g. $1,200 -> "twelve hundred")
        if preferHundreds && value >= 1100 && value <= 9900 && value % 100 == 0 && value % 1000 != 0 {
            return "\(spellUnder100(value / 100)) hundred"
        }

        var n = value
        var parts: [String] = []
        let scales: [(Int, String)] = [
            (1_000_000_000, "billion"),
            (1_000_000, "million"),
            (1_000, "thousand")
        ]
        for (unit, label) in scales where n >= unit {
            let chunk = n / unit
            parts.append("\(spellUnder1000(chunk)) \(label)")
            n %= unit
        }
        if n > 0 {
            parts.append(spellUnder1000(n))
        }
        return parts.joined(separator: " ")
    }

    public static func spellOrdinal(_ value: Int) -> String {
        if value < 0 { return "minus \(spellOrdinal(-value))" }
        if value < 20 { return ordinalOnes[value] }
        if value < 100 {
            let t = value / 10
            let o = value % 10
            return o == 0 ? ordinalTens[t] : "\(tens[t])-\(ordinalOnes[o])"
        }
        if value % 100 == 0 {
            return "\(spellCardinal(value))th"
        }
        let prefix = spellCardinal((value / 100) * 100)
        return "\(prefix) \(spellOrdinal(value % 100))"
    }

    private static func spellUnder100(_ n: Int) -> String {
        if n < 20 { return ones[n] }
        let t = n / 10
        let o = n % 10
        return o == 0 ? tens[t] : "\(tens[t])-\(ones[o])"
    }

    private static func spellUnder1000(_ n: Int) -> String {
        if n < 100 { return spellUnder100(n) }
        let h = n / 100
        let rem = n % 100
        return rem == 0 ? "\(ones[h]) hundred" : "\(ones[h]) hundred \(spellUnder100(rem))"
    }

    private static func spellDigits(_ digits: String) -> String {
        digits.compactMap { ch -> String? in
            guard let d = ch.wholeNumberValue, d >= 0, d < 10 else { return nil }
            return ones[d]
        }.joined(separator: " ")
    }

    // MARK: - Year Context & ALL-CAPS Helpers

    private static func replaceYearTokens(in text: String) -> String {
        // Disallow digits/letters before/after and comma-formatted thousands like `1,500`, while allowing normal sentence commas like `1905,`
        guard let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9#$])(?<!\d,)(1[0-9]{3}|20[0-9]{2})(?![A-Za-z0-9])(?!,\d)"#) else {
            return text
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        var output = text
        for match in matches.reversed() {
            let fullRange = match.range(at: 0)
            let token = ns.substring(with: fullRange)
            guard let year = Int(token), year >= 1001, year <= 2099 else { continue }

            // Peek at the next word — if it's a measurement/count unit (e.g. "1500 meters"), keep cardinal phrasing
            let afterIdx = fullRange.location + fullRange.length
            let tail = afterIdx < ns.length ? ns.substring(from: afterIdx) : ""
            let nextWord = tail
                .trimmingCharacters(in: .whitespaces)
                .prefix(while: { $0.isLetter })
                .lowercased()

            let spoken: String
            if measurementUnits.contains(nextWord) {
                let preferHundreds = (year >= 1100 && year <= 1900 && year % 100 == 0)
                spoken = spellCardinal(year, preferHundreds: preferHundreds)
            } else {
                spoken = spellYear(year)
            }

            if let swiftRange = Range(fullRange, in: output) {
                output.replaceSubrange(swiftRange, with: spoken)
            }
        }
        return output
    }

    /// Converts shouting ALL-CAPS category phrases (like `"WORLD CAPITALS"` or `"ART AND LITERATURE"`)
    /// into natural Title Case so `espeak-ng` doesn't spell out short words letter-by-letter,
    /// while leaving acronyms like `NASA`, `FBI`, `USA`, and Roman numerals intact.
    private static func normalizeAllCapsRuns(_ text: String) -> String {
        let tokens = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard !tokens.isEmpty else { return text }

        func coreLetters(of token: String) -> String {
            token.filter { $0.isLetter }
        }

        func isShoutingWord(_ token: String) -> Bool {
            let core = coreLetters(of: token)
            guard core.count >= 2 else { return false }
            guard core == core.uppercased() && core != core.lowercased() else { return false }
            return !preservedAcronyms.contains(core)
        }

        var result = tokens
        var i = 0
        while i < result.count {
            if isShoutingWord(result[i]) {
                var j = i
                let lowercaseJoiners: Set<String> = ["and", "of", "the", "in", "on", "at", "to", "for", "or", "a", "an", "by", "with"]
                while j < result.count {
                    let core = coreLetters(of: result[j])
                    let isUpper = !core.isEmpty && core == core.uppercased() && core != core.lowercased()
                    let isJoiner = core.isEmpty || lowercaseJoiners.contains(core.lowercased())
                    if isUpper || isJoiner {
                        j += 1
                    } else {
                        break
                    }
                }
                let upperCount = (i..<j).filter { idx in
                    let core = coreLetters(of: result[idx])
                    return !core.isEmpty && core == core.uppercased() && core != core.lowercased()
                }.count
                let firstCore = coreLetters(of: result[i])
                if upperCount >= 2 || firstCore.count >= 4 {
                    for k in i..<j {
                        let core = coreLetters(of: result[k])
                        guard !core.isEmpty, !preservedAcronyms.contains(core) else { continue }
                        if k > i && lowercaseJoiners.contains(core.lowercased()) {
                            result[k] = result[k].lowercased()
                        } else if core == core.uppercased() {
                            result[k] = titleCaseToken(result[k])
                        }
                    }
                }
                i = j
            } else {
                i += 1
            }
        }
        return result.joined(separator: " ")
    }

    private static func titleCaseToken(_ token: String) -> String {
        var out = ""
        var capitalizeNext = true
        for ch in token {
            if ch.isLetter {
                if capitalizeNext {
                    out.append(ch.uppercased())
                    capitalizeNext = false
                } else {
                    out.append(ch.lowercased())
                }
            } else {
                out.append(ch)
                if ch == "-" || ch == "/" || ch == "(" || ch == "\"" {
                    capitalizeNext = true
                }
            }
        }
        return out
    }

    private static func replaceMatches(
        in text: String,
        pattern: String,
        options: NSRegularExpression.Options = [],
        transform: ([String?]) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        var output = text
        for match in matches.reversed() {
            var groups: [String?] = []
            for idx in 0..<match.numberOfRanges {
                let r = match.range(at: idx)
                groups.append(r.location != NSNotFound ? ns.substring(with: r) : nil)
            }
            let replacement = transform(groups)
            if let swiftRange = Range(match.range(at: 0), in: output) {
                output.replaceSubrange(swiftRange, with: replacement)
            }
        }
        return output
    }
}
