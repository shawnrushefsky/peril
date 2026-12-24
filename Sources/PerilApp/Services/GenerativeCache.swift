import CryptoKit
import Foundation

public struct GenerativeCacheStats: Sendable, Equatable {
    public let judgeEntries: Int
    public let cluePolishEntries: Int
    public let totalBytes: Int64

    public var totalEntries: Int { judgeEntries + cluePolishEntries }
}

/// Persistent lazy disk cache for generative LLM outputs (answer judgments & AI-polished clues)
/// so repeated clues, answers, or board generations reuse cached work with 0ms latency and $0 cost.
public final class GenerativeCache: @unchecked Sendable {
    public static let shared = GenerativeCache()

    public struct CachedJudgeEntry: Codable, Sendable {
        public let verdict: JudgeVerdict
        public let confidence: Double
        /// Uses `{{PLAYER}}` placeholder wherever the original player's name appeared so cache hits personalize cleanly.
        public let hostResponseTemplate: String
        public let reasoning: String
        public let cachedAt: Date
    }

    private struct DiskPayload: Codable {
        var judgeCache: [String: CachedJudgeEntry]
        var cluePolishCache: [String: String]
        var hostLineCache: [String: String]?
    }

    private let lock = NSLock()
    private let fileURL: URL
    private var judgeCache: [String: CachedJudgeEntry] = [:]
    private var cluePolishCache: [String: String] = [:]
    private var hostLineCache: [String: String] = [:]
    private let maxJudgeEntries = 2000
    private let maxPolishEntries = 8000

    public init(directory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            baseDir = appSupport.appendingPathComponent("Peril/Cache", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.fileURL = baseDir.appendingPathComponent("generative_cache.json")
        loadFromDisk()
    }

    // MARK: - Judge Verdict Lazy Cache

    public func judgeKey(
        provider: LLMProviderKind,
        model: String,
        cluePrompt: String,
        expectedAnswer: String,
        acceptableAnswers: [String],
        playerTranscript: String,
        round: RoundKind,
        strictness: QuestionStrictness,
        playerAlreadyUsedWarning: Bool,
        hostSignature: String = "classic"
    ) -> String {
        let normTranscript = playerTranscript
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let normPrompt = cluePrompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let alts = acceptableAnswers.map { $0.lowercased() }.sorted().joined(separator: ",")
        let raw = "\(provider.rawValue)|\(model)|\(hostSignature)|\(round.rawValue)|\(strictness.rawValue)|\(playerAlreadyUsedWarning)|\(normPrompt)|\(expectedAnswer.lowercased())|\(alts)|\(normTranscript)"
        return Self.sha256Hex(raw)
    }

    public func lookupJudge(key: String, playerName: String, transcript: String) -> JudgeResult? {
        lock.lock()
        let entry = judgeCache[key]
        lock.unlock()
        guard let entry else { return nil }
        let personalized = entry.hostResponseTemplate.replacingOccurrences(of: "{{PLAYER}}", with: playerName)
        return JudgeResult(
            verdict: entry.verdict,
            confidence: entry.confidence,
            hostResponse: personalized,
            reasoning: "\(entry.reasoning) (cached)",
            transcript: transcript,
            usedFallback: false
        )
    }

    public func storeJudge(key: String, result: JudgeResult, playerName: String) {
        let templated = playerName.isEmpty
            ? result.hostResponse
            : result.hostResponse.replacingOccurrences(of: playerName, with: "{{PLAYER}}", options: .caseInsensitive)

        let entry = CachedJudgeEntry(
            verdict: result.verdict,
            confidence: result.confidence,
            hostResponseTemplate: templated,
            reasoning: result.reasoning,
            cachedAt: Date()
        )
        lock.lock()
        judgeCache[key] = entry
        if judgeCache.count > maxJudgeEntries {
            let sorted = judgeCache.sorted { $0.value.cachedAt < $1.value.cachedAt }
            for (oldKey, _) in sorted.prefix(judgeCache.count - maxJudgeEntries) {
                judgeCache.removeValue(forKey: oldKey)
            }
        }
        saveLocked()
        lock.unlock()
    }

    // MARK: - Clue Translation / AI Polish Lazy Cache

    public func lookupPolishedClue(rawKey: String) -> String? {
        let norm = Self.sha256Hex(rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        lock.lock()
        let val = cluePolishCache[norm]
        lock.unlock()
        return val
    }

    public func storePolishedClue(rawKey: String, polishedPrompt: String) {
        let clean = polishedPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 12 else { return }
        let norm = Self.sha256Hex(rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        lock.lock()
        cluePolishCache[norm] = clean
        if cluePolishCache.count > maxPolishEntries, let firstKey = cluePolishCache.keys.first {
            cluePolishCache.removeValue(forKey: firstKey)
        }
        saveLocked()
        lock.unlock()
    }

    // MARK: - Host Persona Line Lazy Cache (Intros, Transitions)

    public func lookupHostLine(rawKey: String) -> String? {
        let norm = Self.sha256Hex(rawKey)
        lock.lock()
        let val = hostLineCache[norm]
        lock.unlock()
        return val
    }

    public func storeHostLine(rawKey: String, line: String) {
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let norm = Self.sha256Hex(rawKey)
        lock.lock()
        hostLineCache[norm] = clean
        saveLocked()
        lock.unlock()
    }

    // MARK: - Maintenance & Stats

    public func stats() -> GenerativeCacheStats {
        lock.lock()
        let jCount = judgeCache.count
        let pCount = cluePolishCache.count + hostLineCache.count
        lock.unlock()
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return GenerativeCacheStats(judgeEntries: jCount, cluePolishEntries: pCount, totalBytes: bytes)
    }

    public func clearAll() {
        lock.lock()
        judgeCache.removeAll()
        cluePolishCache.removeAll()
        hostLineCache.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
        lock.unlock()
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(DiskPayload.self, from: data) else {
            return
        }
        lock.lock()
        judgeCache = decoded.judgeCache
        cluePolishCache = decoded.cluePolishCache
        hostLineCache = decoded.hostLineCache ?? [:]
        lock.unlock()
    }

    private func saveLocked() {
        let payload = DiskPayload(judgeCache: judgeCache, cluePolishCache: cluePolishCache, hostLineCache: hostLineCache)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
