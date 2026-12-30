import AVFoundation
import CryptoKit
import Foundation

public struct TTSConfig: Sendable {
    public let provider: TTSProviderKind
    public let apiKey: String
    public let voiceId: String
    public let modelId: String
    public let stability: Double
    public let similarityBoost: Double
    public let style: Double
    public let speed: Double
    public let baseURL: String
    public let styleInstructions: String
    public let preferredSystemVoiceName: String?
    public let cacheDirectory: URL

    public init(
        provider: TTSProviderKind = .elevenLabs,
        apiKey: String,
        voiceId: String,
        modelId: String,
        stability: Double,
        similarityBoost: Double,
        style: Double,
        speed: Double = 1.0,
        baseURL: String = "",
        styleInstructions: String = "",
        preferredSystemVoiceName: String? = nil,
        cacheDirectory: URL
    ) {
        self.provider = provider
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.voiceId = voiceId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        switch provider {
        case .elevenLabs:
            self.modelId = trimmedModel.isEmpty ? "eleven_flash_v2_5" : trimmedModel
        case .openAI:
            self.modelId = trimmedModel.isEmpty ? "gpt-audio-mini" : trimmedModel
        case .kokoro:
            self.modelId = trimmedModel.isEmpty ? "kokoro" : trimmedModel
        case .system:
            self.modelId = "system"
        }
        self.stability = stability
        self.similarityBoost = similarityBoost
        self.style = style
        self.speed = min(1.35, max(0.85, speed))
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.styleInstructions = styleInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSys = preferredSystemVoiceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preferredSystemVoiceName = (trimmedSys?.isEmpty == false) ? trimmedSys : nil
        self.cacheDirectory = cacheDirectory
    }

    /// Resolves a distinct TTS configuration for an AI contestant that is guaranteed to use
    /// a different voice from the active host voice (including Kokoro voice blends) AND
    /// different from other AI contestants in the same room.
    public static func resolveAIContestantVoice(
        for player: Player,
        among players: [Player],
        hostConfig: TTSConfig
    ) -> TTSConfig {
        let forbiddenHostTokens: Set<String> = {
            var set: Set<String> = []
            let raw = hostConfig.voiceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !raw.isEmpty {
                set.insert(raw)
                for part in raw.components(separatedBy: CharacterSet(charactersIn: "+, ")) {
                    let clean = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { set.insert(clean) }
                }
            }
            return set
        }()

        let systemHostName = HostAudioService.resolvedDefaultSystemHostVoiceName(excluding: nil)
        let aiPlayers = players.filter(\.isAI)
        let targetIndex = aiPlayers.firstIndex(where: { $0.id == player.id }) ?? 0

        func pickVoice(from pool: [ElevenLabsVoice], for targetPlayer: Player, usedIds: Set<String>) -> String {
            let nonHost = pool.filter { !forbiddenHostTokens.contains($0.id.lowercased()) }
            let candidates = nonHost.isEmpty ? pool : nonHost
            let preferredGender = AIPlayerPreset.preferredGender(forName: targetPlayer.name)

            if let g = preferredGender,
               let match = candidates.first(where: {
                   $0.gender?.caseInsensitiveCompare(g) == .orderedSame && !usedIds.contains($0.id.lowercased())
               }) {
                return match.id
            }
            if let unused = candidates.first(where: { !usedIds.contains($0.id.lowercased()) }) {
                return unused.id
            }
            if let g = preferredGender,
               let match = candidates.first(where: { $0.gender?.caseInsensitiveCompare(g) == .orderedSame }) {
                return match.id
            }
            return candidates.first?.id ?? hostConfig.voiceId
        }

        let systemPool: [(name: String, gender: String)] = [
            ("Samantha", "Female"), ("Karen", "Female"), ("Moira", "Female"), ("Tessa", "Female"),
            ("Serena", "Female"), ("Rishi", "Male"), ("Aaron", "Male"), ("Arthur", "Male"),
            ("Oliver", "Male"), ("Evan", "Male"), ("Fred", "Male"), ("Daniel", "Male")
        ]

        func pickSystemVoice(for targetPlayer: Player, usedNames: Set<String>) -> String {
            let forbiddenHostSys = systemHostName?.lowercased() ?? ""
            let nonHost = systemPool.filter { $0.name.lowercased() != forbiddenHostSys }
            let preferredGender = AIPlayerPreset.preferredGender(forName: targetPlayer.name)
            if let g = preferredGender,
               let match = nonHost.first(where: { $0.gender == g && !usedNames.contains($0.name.lowercased()) }) {
                return match.name
            }
            if let unused = nonHost.first(where: { !usedNames.contains($0.name.lowercased()) }) {
                return unused.name
            }
            return nonHost.first?.name ?? "Samantha"
        }

        // Assign voices deterministically in roster order so sibling AI players never collide
        var usedProviderIds: Set<String> = []
        var usedSystemNames: Set<String> = []
        var chosenVoiceId = hostConfig.voiceId
        var chosenSystemName = "Samantha"

        let providerPool: [ElevenLabsVoice]
        switch hostConfig.provider {
        case .kokoro: providerPool = ElevenLabsVoice.kokoroPresets
        case .openAI: providerPool = ElevenLabsVoice.openAIPresets
        case .elevenLabs: providerPool = ElevenLabsVoice.recommendedPresets
        case .system: providerPool = []
        }

        let sequence = aiPlayers.isEmpty ? [player] : aiPlayers
        for (idx, ai) in sequence.enumerated() {
            let sysPick = pickSystemVoice(for: ai, usedNames: usedSystemNames)
            usedSystemNames.insert(sysPick.lowercased())

            let provPick = providerPool.isEmpty
                ? sysPick
                : pickVoice(from: providerPool, for: ai, usedIds: usedProviderIds)
            usedProviderIds.insert(provPick.lowercased())

            if ai.id == player.id || idx == targetIndex {
                chosenSystemName = sysPick
                chosenVoiceId = provPick
                if ai.id == player.id { break }
            }
        }

        let contestantStyle = (hostConfig.provider == .openAI)
            ? "Speak concisely and naturally as a trivia show contestant named \(player.name). Do not imitate the host persona."
            : ""

        return TTSConfig(
            provider: hostConfig.provider,
            apiKey: hostConfig.apiKey,
            voiceId: chosenVoiceId,
            modelId: hostConfig.modelId,
            stability: hostConfig.stability,
            similarityBoost: hostConfig.similarityBoost,
            style: hostConfig.style,
            speed: max(1.0, hostConfig.speed),
            baseURL: hostConfig.baseURL,
            styleInstructions: contestantStyle,
            preferredSystemVoiceName: chosenSystemName,
            cacheDirectory: hostConfig.cacheDirectory
        )
    }

    public var isConfigured: Bool {
        switch provider {
        case .elevenLabs, .openAI:
            return !apiKey.isEmpty && !voiceId.isEmpty
        case .kokoro:
            return !baseURL.isEmpty && !voiceId.isEmpty
        case .system:
            return false
        }
    }
}

public struct AudioCacheStats: Sendable, Equatable {
    public let clipCount: Int
    public let totalBytes: Int64
}

/// Coalesces concurrent TTS requests for the exact same voice + text so prefetch and live playback never pay twice.
private actor TTSInFlightCoordinator {
    private var inFlight: [String: Task<Data, Error>] = [:]

    func run(key: String, work: @escaping @Sendable () async throws -> Data) async throws -> Data {
        if let existing = inFlight[key] {
            return try await existing.value
        }
        let task = Task { try await work() }
        inFlight[key] = task
        defer { inFlight.removeValue(forKey: key) }
        return try await task.value
    }
}

public final class ElevenLabsService: Sendable {
    private let session: URLSession
    private let inFlight = TTSInFlightCoordinator()

    public init(session: URLSession = LLMClient.makeLowLatencySession()) {
        self.session = session
    }

    public static func normalizedText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    public static func cacheHash(text: String, config: TTSConfig) -> String {
        let norm = normalizedText(text)
        let key: String
        switch config.provider {
        case .kokoro:
            key = "kokoro_v2|\(config.voiceId)|\(config.modelId)|\(norm)"
        case .openAI:
            key = "openai|\(config.voiceId)|\(config.modelId)|\(config.styleInstructions.lowercased())|\(norm)"
        case .elevenLabs, .system:
            key = "\(config.voiceId)|\(config.modelId)|\(String(format: "%.2f", config.stability))|\(String(format: "%.2f", config.similarityBoost))|\(String(format: "%.2f", config.style))|\(norm)"
        }
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Extracts base64-encoded audio bytes from OpenAI Chat Completions audio output (`choices[0].message.audio.data`).
    public static func parseOpenAIAudioData(from responseData: Data) throws -> Data {
        guard let root = try JSONSerialization.jsonObject(with: responseData) as? [String: Any] else {
            throw LLMError.invalidResponse("Non-JSON response from OpenAI Audio")
        }
        if let err = root["error"] as? [String: Any], let msg = err["message"] as? String {
            throw LLMError.invalidResponse(msg)
        }
        guard let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let audioObj = message["audio"] as? [String: Any],
              let b64 = audioObj["data"] as? String,
              let decoded = Data(base64Encoded: b64),
              !decoded.isEmpty else {
            throw LLMError.invalidResponse("OpenAI response did not include audio bytes (choices[0].message.audio.data).")
        }
        return decoded
    }

    /// Resolves any Kokoro base URL (`http://127.0.0.1:8880`, `.../v1`, or full `.../v1/audio/speech`)
    /// into the OpenAI-compatible `/v1/audio/speech` POST URL.
    public static func kokoroSpeechEndpointURL(from rawBaseURL: String) -> URL? {
        var trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasSuffix("/audio/speech") {
            return URL(string: trimmed)
        }
        if trimmed.lowercased().hasSuffix("/v1") {
            return URL(string: "\(trimmed)/audio/speech")
        }
        return URL(string: "\(trimmed)/v1/audio/speech")
    }

    public static func kokoroVoicesEndpointURL(from rawBaseURL: String) -> URL? {
        var trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return nil }
        if let range = trimmed.range(of: "/v1/audio/speech", options: [.caseInsensitive, .anchored, .backwards]) {
            trimmed = String(trimmed[..<range.lowerBound])
        } else if trimmed.lowercased().hasSuffix("/v1") {
            trimmed = String(trimmed.dropLast(3))
        }
        return URL(string: "\(trimmed)/v1/audio/voices")
    }

    /// Resolves any Kokoro base URL into Peril's low-latency chunked PCM streaming endpoint (`/v1/audio/speech/stream`).
    public static func kokoroStreamEndpointURL(from rawBaseURL: String) -> URL? {
        var trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return nil }
        if let range = trimmed.range(of: "/v1/audio/speech/stream", options: [.caseInsensitive, .anchored, .backwards]) {
            trimmed = String(trimmed[..<range.lowerBound])
        } else if let range = trimmed.range(of: "/v1/audio/speech", options: [.caseInsensitive, .anchored, .backwards]) {
            trimmed = String(trimmed[..<range.lowerBound])
        } else if trimmed.lowercased().hasSuffix("/v1") {
            trimmed = String(trimmed.dropLast(3))
        }
        return URL(string: "\(trimmed)/v1/audio/speech/stream")
    }

    /// Wraps raw signed 16-bit little-endian PCM audio bytes in a standard 44-byte RIFF/WAVE header
    /// so streamed Kokoro audio can be cached cleanly on disk and served to `/tv` clients.
    public static func wrapPCM16AsWAV(_ pcm16Data: Data, sampleRate: Int = 24000, channels: Int = 1) -> Data {
        let safeRate = UInt32(max(8000, sampleRate))
        let safeChannels = UInt16(max(1, min(channels, 2)))
        let bitsPerSample: UInt16 = 16
        let blockAlign = safeChannels * (bitsPerSample / 8)
        let byteRate = safeRate * UInt32(blockAlign)
        let dataSize = UInt32(min(pcm16Data.count, Int(UInt32.max - 36)))
        let riffSize = UInt32(36) + dataSize

        var wav = Data(capacity: 44 + pcm16Data.count)
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }

        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(riffSize)
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(UInt32(16))                             // PCM fmt chunk size
        appendLE(UInt16(1))                              // AudioFormat = 1 (PCM)
        appendLE(safeChannels)
        appendLE(safeRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(dataSize)
        wav.append(pcm16Data)
        return wav
    }

    /// Probes a local Kokoro server (Kokoro-FastAPI on :8880, MLX-Audio on :8000, etc.)
    /// and returns reachability plus any live voice list exposed at `/v1/audio/voices`.
    public func probeKokoroServer(baseURL: String) async -> (reachable: Bool, voices: [ElevenLabsVoice]) {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return (false, []) }

        // 1. Try `/v1/audio/voices` (Kokoro-FastAPI returns `{"voices": ["af_heart", ...]}`)
        if let voicesURL = Self.kokoroVoicesEndpointURL(from: trimmed) {
            var req = URLRequest(url: voicesURL)
            req.timeoutInterval = 3.0
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode) {
                struct KokoroVoicesResp: Codable { let voices: [String]? }
                if let decoded = try? JSONDecoder().decode(KokoroVoicesResp.self, from: data),
                   let ids = decoded.voices, !ids.isEmpty {
                    let parsed = ids.map { ElevenLabsVoice.fromKokoroVoiceId($0) }
                    return (true, parsed)
                }
                if let rawArray = try? JSONDecoder().decode([String].self, from: data), !rawArray.isEmpty {
                    return (true, rawArray.map { ElevenLabsVoice.fromKokoroVoiceId($0) })
                }
                return (true, [])
            }
        }

        // 2. Fallback health check (`/health` or `/v1/models` — works for mlx-audio & generic OpenAI TTS servers!)
        let baseRoot: String
        if let range = trimmed.range(of: "/v1/audio/speech", options: [.caseInsensitive, .anchored, .backwards]) {
            baseRoot = String(trimmed[..<range.lowerBound])
        } else if trimmed.lowercased().hasSuffix("/v1") {
            baseRoot = String(trimmed.dropLast(3))
        } else {
            baseRoot = trimmed
        }
        for path in ["/health", "/v1/models", "/"] {
            if let url = URL(string: "\(baseRoot)\(path)") {
                var req = URLRequest(url: url)
                req.timeoutInterval = 2.5
                if let (_, resp) = try? await session.data(for: req),
                   let http = resp as? HTTPURLResponse,
                   (200..<500).contains(http.statusCode) {
                    return (true, [])
                }
            }
        }
        return (false, [])
    }

    public static func cacheURL(for text: String, config: TTSConfig) -> URL {
        config.cacheDirectory.appendingPathComponent("\(cacheHash(text: text, config: config)).mp3")
    }

    public static func hasCachedAudio(for text: String, config: TTSConfig) -> Bool {
        let url = cacheURL(for: text, config: config)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.intValue > 0
    }

    public static func cacheStats(in directory: URL) -> AudioCacheStats {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return AudioCacheStats(clipCount: 0, totalBytes: 0)
        }
        var count = 0
        var bytes: Int64 = 0
        for f in files where f.pathExtension.lowercased() == "mp3" {
            count += 1
            if let size = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                bytes += Int64(size)
            }
        }
        return AudioCacheStats(clipCount: count, totalBytes: bytes)
    }

    public static func clearCache(in directory: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension.lowercased() == "mp3" {
            try? FileManager.default.removeItem(at: f)
        }
    }

    /// Synthesizes text to MP3 bytes via ElevenLabs OR local Kokoro (`/v1/audio/speech`)
    /// with persistent disk caching keyed on provider + voice + settings + text
    /// and in-flight request deduplication so a given voice+clue is never generated twice.
    public func synthesize(text: String, config: TTSConfig) async throws -> Data {
        return try await APICostTracking.track(.voice, title: "\(config.provider.displayName) speech") {
            guard config.isConfigured else {
                throw LLMError.missingAPIKey(config.provider.displayName)
            }

            let normText = Self.normalizedText(text)
            let cacheKey = Self.cacheHash(text: normText, config: config)
            let cacheURL = config.cacheDirectory.appendingPathComponent("\(cacheKey).mp3")
            if let cached = try? Data(contentsOf: cacheURL), !cached.isEmpty {
                return cached
            }

            let sessionRef = self.session
            return try await inFlight.run(key: cacheKey) {
                if let cached = try? Data(contentsOf: cacheURL), !cached.isEmpty {
                    return cached
                }

                let data: Data
                switch config.provider {
                case .kokoro:
                    guard let url = Self.kokoroSpeechEndpointURL(from: config.baseURL) else {
                        throw LLMError.invalidResponse("Malformed Kokoro server URL: \(config.baseURL)")
                    }
                    let spokenText = KokoroSpeechNormalizer.normalize(normText)
                    let payload: [String: Any] = [
                        "model": config.modelId,
                        "input": spokenText.isEmpty ? normText : spokenText,
                        "voice": config.voiceId,
                        "response_format": "mp3",
                        "speed": 1.0
                    ]
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("audio/mpeg, audio/wav, */*", forHTTPHeaderField: "Accept")
                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)
                    request.timeoutInterval = 30

                    let (respData, response) = try await sessionRef.data(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw LLMError.invalidResponse("No HTTP response from local Kokoro server at \(url.absoluteString)")
                    }
                    guard (200..<300).contains(http.statusCode), !respData.isEmpty else {
                        let body = String(data: respData, encoding: .utf8) ?? ""
                        throw LLMError.httpError(http.statusCode, body.isEmpty ? "Kokoro server error" : body)
                    }
                    if !KokoroRuntimeManager.isLocalEndpoint(http.url ?? url) {
                        APICostTracking.meter?.add(.request(dollars: nil))
                    }
                    data = respData

                case .openAI:
                    let url = URL(string: "https://api.openai.com/v1/chat/completions")!
                    let styleCue = config.styleInstructions.isEmpty
                        ? "Warm, poised, crisp television quiz-show host."
                        : config.styleInstructions
                    let systemPrompt = "You are a studio voice narrator for a classic television quiz show. Read ONLY the exact user text verbatim — never add greetings, commentary, or extra words, and never omit or paraphrase anything. Delivery style: \(styleCue)"

                    func requestOpenAIAudio(format: String) async throws -> (Data, HTTPURLResponse) {
                        let payload: [String: Any] = [
                            "model": config.modelId,
                            "modalities": ["text", "audio"],
                            "audio": [
                                "voice": config.voiceId.lowercased(),
                                "format": format
                            ],
                            "messages": [
                                ["role": "system", "content": systemPrompt],
                                ["role": "user", "content": normText]
                            ]
                        ]
                        var req = URLRequest(url: url)
                        req.httpMethod = "POST"
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
                        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
                        req.timeoutInterval = 30
                        let (respData, resp) = try await sessionRef.data(for: req)
                        guard let http = resp as? HTTPURLResponse else {
                            throw LLMError.invalidResponse("No HTTP response from OpenAI Audio")
                        }
                        return (respData, http)
                    }

                    var (respData, http) = try await requestOpenAIAudio(format: "mp3")
                    // Some audio snapshots prefer `wav` over `mp3` — retry once seamlessly (AVAudioPlayer plays both!).
                    if http.statusCode == 400 {
                        (respData, http) = try await requestOpenAIAudio(format: "wav")
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        let body = String(data: respData, encoding: .utf8) ?? ""
                        throw LLMError.httpError(http.statusCode, body.isEmpty ? "OpenAI Audio error" : body)
                    }
                    APIPricing.recordLLM(respData, provider: .openai, model: config.modelId, audioOutput: true)
                    data = try Self.parseOpenAIAudioData(from: respData)

                case .elevenLabs:
                    let encodedVoice = config.voiceId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? config.voiceId
                    guard let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(encodedVoice)?output_format=mp3_44100_128&optimize_streaming_latency=3") else {
                        throw LLMError.invalidResponse("Malformed ElevenLabs URL")
                    }

                    let payload: [String: Any] = [
                        "text": normText,
                        "model_id": config.modelId,
                        "voice_settings": [
                            "stability": config.stability,
                            "similarity_boost": config.similarityBoost,
                            "style": config.style,
                            "use_speaker_boost": true
                        ]
                    ]

                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
                    request.setValue(config.apiKey, forHTTPHeaderField: "xi-api-key")
                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)
                    request.timeoutInterval = 25

                    let (respData, response) = try await sessionRef.data(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw LLMError.invalidResponse("No HTTP response from ElevenLabs")
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        let body = String(data: respData, encoding: .utf8) ?? ""
                        throw LLMError.httpError(http.statusCode, body)
                    }
                    let cost = APIPricing.elevenLabsSpeech(model: config.modelId, characters: normText.unicodeScalars.count)
                    APICostTracking.meter?.add(.request(dollars: cost))
                    data = respData

                case .system:
                    throw LLMError.invalidResponse("System voice does not use remote synthesis")
                }

                try? FileManager.default.createDirectory(at: config.cacheDirectory, withIntermediateDirectories: true)
                try? data.write(to: cacheURL, options: .atomic)
                return data
            }
        }
    }

    public func fetchVoices(apiKey: String) async throws -> [ElevenLabsVoice] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw LLMError.missingAPIKey("ElevenLabs") }

        let url = URL(string: "https://api.elevenlabs.io/v1/voices")!
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError((response as? HTTPURLResponse)?.statusCode ?? 0, String(data: data, encoding: .utf8) ?? "")
        }

        struct VoicesResp: Codable {
            struct V: Codable {
                let voice_id: String
                let name: String
                let category: String?
                let description: String?
                let preview_url: String?
                let labels: [String: String]?
            }
            let voices: [V]
        }

        let decoded = try JSONDecoder().decode(VoicesResp.self, from: data)
        return decoded.voices.map { v in
            let desc = v.description?.trimmingCharacters(in: .whitespacesAndNewlines)
            let labelDesc = v.labels?["description"] ?? v.labels?["use_case"]
            return ElevenLabsVoice(
                id: v.voice_id,
                name: v.name,
                description: (desc?.isEmpty == false ? desc! : (labelDesc?.capitalized ?? "ElevenLabs voice")),
                category: v.category,
                accent: v.labels?["accent"],
                gender: v.labels?["gender"],
                previewURL: v.preview_url
            )
        }
    }

    /// Downloads & lazily caches a voice's free built-in `preview_url` MP3 for instant zero-credit auditioning!
    public func fetchPreviewAudio(from previewURLString: String, voiceId: String, cacheDirectory: URL) async throws -> Data {
        let previewDir = cacheDirectory.appendingPathComponent("VoicePreviews", isDirectory: true)
        let safeId = voiceId.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let fileURL = previewDir.appendingPathComponent("\(safeId).mp3")
        if let cached = try? Data(contentsOf: fileURL), !cached.isEmpty {
            return cached
        }
        guard let url = URL(string: previewURLString) else {
            throw LLMError.invalidResponse("Invalid preview URL")
        }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
            throw LLMError.httpError((response as? HTTPURLResponse)?.statusCode ?? 0, "Could not load voice sample")
        }
        try? FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
        return data
    }
}

/// Manages playing ElevenLabs MP3 audio on macOS (routes via AirPlay automatically),
/// stores recent clips so the `/tv` Chromecast web view can also stream them,
/// and provides a graceful AVSpeechSynthesizer fallback when no ElevenLabs key is set.
@MainActor
public final class HostAudioService: NSObject, ObservableObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    @Published public private(set) var isSpeaking: Bool = false
    @Published public private(set) var latestClipId: String?
    @Published public private(set) var lastTTSError: String?

    private let elevenLabs = ElevenLabsService()
    private var audioPlayer: AVAudioPlayer?
    private var activeStreamSession: KokoroStreamingSession?
    private var activeStreamClipHandler: ((String) -> Void)?
    private let speechSynthesizer = AVSpeechSynthesizer()
    private var playbackContinuation: CheckedContinuation<Void, Never>?
    private var speechContinuation: CheckedContinuation<Void, Never>?
    private var prefetchTask: Task<Void, Never>?

    /// Streams raw chunked `pcm_s16le` bytes from Peril's local Kokoro server directly into
    /// `AVAudioEngine` + `AVAudioPlayerNode` + `AVAudioUnitTimePitch` so speech begins as soon
    /// as the first sentence/clause synthesizes while simultaneously accumulating the full WAV for caching.
    private final class KokoroStreamingSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        enum Outcome: Sendable {
            case played
            case cancelled
            case fallbackNeeded(String)
        }

        private let lock = NSLock()
        private let url: URL
        private let payload: Data
        private let onCompleteWAV: @Sendable (Data) -> Void
        private var currentRate: Float

        private var session: URLSession?
        private var task: URLSessionDataTask?
        private var continuation: CheckedContinuation<Outcome, Never>?

        private var engine: AVAudioEngine?
        private var playerNode: AVAudioPlayerNode?
        private var timePitch: AVAudioUnitTimePitch?
        private var audioFormat: AVAudioFormat?
        private var configChangeObserver: NSObjectProtocol?
        private var drainWatchdog: DispatchSourceTimer?

        private var sampleRate: Int = 24000
        private var channels: Int = 1
        private var pcmAccumulator = Data()
        private var leftoverBytes = Data()
        private var pendingBuffers = 0
        private var streamFinished = false
        private var startedAudio = false
        private var finished = false
        private var remoteRequestAccepted = false

        var didAcceptRemoteRequest: Bool { lock.withLock { remoteRequestAccepted } }

        init(
            url: URL,
            payload: Data,
            initialRate: Double,
            onCompleteWAV: @escaping @Sendable (Data) -> Void
        ) {
            self.url = url
            self.payload = payload
            self.currentRate = Float(min(1.35, max(0.85, initialRate)))
            self.onCompleteWAV = onCompleteWAV
        }

        func run() async -> Outcome {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 120
            let sess = URLSession(configuration: config, delegate: self, delegateQueue: nil)

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.httpBody = payload
            let dataTask = sess.dataTask(with: request)

            lock.withLock {
                self.session = sess
                self.task = dataTask
            }

            return await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
                    let shouldStart = self.lock.withLock { () -> Bool in
                        if self.finished { return false }
                        self.continuation = cont
                        return true
                    }
                    if shouldStart {
                        dataTask.resume()
                    } else {
                        cont.resume(returning: .cancelled)
                    }
                }
            } onCancel: {
                self.stop()
            }
        }

        func setLiveRate(_ speed: Double) {
            let clamped = Float(min(1.35, max(0.85, speed)))
            lock.withLock {
                currentRate = clamped
                timePitch?.rate = clamped
            }
        }

        func stop() {
            complete(with: .cancelled, cancelNetwork: true)
        }

        private final class AudioTeardownBox: @unchecked Sendable {
            let player: AVAudioPlayerNode?
            let engine: AVAudioEngine?
            init(player: AVAudioPlayerNode?, engine: AVAudioEngine?) {
                self.player = player
                self.engine = engine
            }
            func stopAll() {
                player?.stop()
                engine?.stop()
            }
        }

        private func complete(with outcome: Outcome, cancelNetwork: Bool) {
            let resources = lock.withLock { () -> (
                URLSessionDataTask?,
                URLSession?,
                AudioTeardownBox?,
                DispatchSourceTimer?,
                NSObjectProtocol?,
                CheckedContinuation<Outcome, Never>?
            ) in
                guard !finished else { return (nil, nil, nil, nil, nil, nil) }
                finished = true
                let t = task
                let s = session
                let teardown = (playerNode != nil || engine != nil)
                    ? AudioTeardownBox(player: playerNode, engine: engine)
                    : nil
                let w = drainWatchdog
                let obs = configChangeObserver
                let c = continuation
                task = nil
                session = nil
                playerNode = nil
                engine = nil
                timePitch = nil
                drainWatchdog = nil
                configChangeObserver = nil
                continuation = nil
                return (t, s, teardown, w, obs, c)
            }
            resources.3?.cancel()
            if let obs = resources.4 {
                NotificationCenter.default.removeObserver(obs)
            }
            if cancelNetwork {
                resources.0?.cancel()
                resources.1?.invalidateAndCancel()
            } else {
                resources.1?.finishTasksAndInvalidate()
            }
            // Resume caller BEFORE tearing down CoreAudio so playback progression can never block on audio teardown.
            resources.5?.resume(returning: outcome)
            if let teardown = resources.2 {
                DispatchQueue.global(qos: .userInitiated).async {
                    teardown.stopAll()
                }
            }
        }

        private func handleBufferRendered() {
            let shouldComplete = lock.withLock { () -> Bool in
                guard !finished else { return false }
                pendingBuffers = max(0, pendingBuffers - 1)
                return streamFinished && pendingBuffers == 0
            }
            if shouldComplete {
                complete(with: .played, cancelNetwork: false)
            }
        }

        private func armDrainWatchdogLocked(totalPCMBytes: Int) {
            drainWatchdog?.cancel()
            let bytesPerSecond = max(1, sampleRate * channels * 2)
            let totalAudioSeconds = Double(totalPCMBytes) / Double(bytesPerSecond)
            let rate = max(0.85, Double(currentRate))
            let timeoutSeconds = max(2.5, (totalAudioSeconds / rate) + 2.5)
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler { [weak self] in
                self?.complete(with: .played, cancelNetwork: false)
            }
            drainWatchdog = timer
            timer.resume()
        }

        private func ensureAudioEngineLocked() throws -> (AVAudioPlayerNode, AVAudioFormat) {
            if let existingPlayer = playerNode, let existingFormat = audioFormat {
                return (existingPlayer, existingFormat)
            }
            guard let format = AVAudioFormat(
                standardFormatWithSampleRate: Double(sampleRate),
                channels: AVAudioChannelCount(channels)
            ) else {
                throw LLMError.invalidResponse("Unsupported Kokoro PCM audio format (\(sampleRate) Hz, \(channels) ch)")
            }

            let eng = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let pitch = AVAudioUnitTimePitch()
            pitch.rate = currentRate
            pitch.pitch = 0

            eng.attach(player)
            eng.attach(pitch)
            eng.connect(player, to: pitch, format: format)
            eng.connect(pitch, to: eng.mainMixerNode, format: format)
            eng.prepare()
            try eng.start()
            player.play()

            // If macOS changes the audio route (e.g. AirPlay switch) mid-utterance, AVAudioEngine stops
            // and pending render callbacks may never fire — finish cleanly instead of hanging!
            configChangeObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: eng,
                queue: nil
            ) { [weak self] _ in
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let self else { return }
                    let started = self.lock.withLock { self.startedAudio }
                    if started {
                        self.complete(with: .played, cancelNetwork: false)
                    } else {
                        self.complete(with: .fallbackNeeded("Audio route changed"), cancelNetwork: true)
                    }
                }
            }

            self.engine = eng
            self.playerNode = player
            self.timePitch = pitch
            self.audioFormat = format
            return (player, format)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            if let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode), !KokoroRuntimeManager.isLocalEndpoint(http.url ?? url) {
                lock.withLock { remoteRequestAccepted = true }
            }
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  http.value(forHTTPHeaderField: "X-Sample-Format")?.lowercased() == "pcm_s16le" else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                completionHandler(.cancel)
                complete(with: .fallbackNeeded("Streaming endpoint unavailable (HTTP \(code))"), cancelNetwork: true)
                return
            }

            let sr = Int(http.value(forHTTPHeaderField: "X-Sample-Rate") ?? "") ?? 24000
            let ch = Int(http.value(forHTTPHeaderField: "X-Channels") ?? "") ?? 1
            let shouldAllow = lock.withLock { () -> Bool in
                guard !finished else { return false }
                sampleRate = max(8000, sr)
                channels = max(1, min(ch, 2))
                return true
            }
            completionHandler(shouldAllow ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !data.isEmpty else { return }

            let schedulePayload: (AVAudioPlayerNode, AVAudioPCMBuffer)?
            do {
                schedulePayload = try lock.withLock { () -> (AVAudioPlayerNode, AVAudioPCMBuffer)? in
                    guard !finished else { return nil }

                    let frameBytes = channels * 2
                    var combined: Data
                    if !leftoverBytes.isEmpty {
                        combined = Data(capacity: leftoverBytes.count + data.count)
                        combined.append(leftoverBytes)
                        combined.append(data)
                        leftoverBytes.removeAll(keepingCapacity: true)
                    } else {
                        combined = data
                    }

                    let remainder = combined.count % frameBytes
                    if remainder != 0 {
                        leftoverBytes = Data(combined.suffix(remainder))
                        combined.removeLast(remainder)
                    }
                    guard !combined.isEmpty else { return nil }

                    pcmAccumulator.append(combined)

                    let (player, format) = try ensureAudioEngineLocked()
                    let frameCount = combined.count / frameBytes
                    guard frameCount > 0,
                          let pcmBuffer = AVAudioPCMBuffer(
                              pcmFormat: format,
                              frameCapacity: AVAudioFrameCount(frameCount)
                          ),
                          let channelData = pcmBuffer.floatChannelData else {
                        return nil
                    }
                    pcmBuffer.frameLength = AVAudioFrameCount(frameCount)

                    let chCount = channels
                    combined.withUnsafeBytes { rawBuf in
                        let bytes = rawBuf.bindMemory(to: UInt8.self)
                        if chCount == 1 {
                            let dst = channelData[0]
                            for i in 0..<frameCount {
                                let lo = UInt16(bytes[i * 2])
                                let hi = UInt16(bytes[i * 2 + 1]) << 8
                                let sample = Int16(bitPattern: lo | hi)
                                dst[i] = Float(sample) / 32768.0
                            }
                        } else {
                            for frame in 0..<frameCount {
                                for ch in 0..<chCount {
                                    let idx = (frame * chCount + ch) * 2
                                    let lo = UInt16(bytes[idx])
                                    let hi = UInt16(bytes[idx + 1]) << 8
                                    let sample = Int16(bitPattern: lo | hi)
                                    channelData[ch][frame] = Float(sample) / 32768.0
                                }
                            }
                        }
                    }

                    pendingBuffers += 1
                    startedAudio = true
                    return (player, pcmBuffer)
                }
            } catch {
                let alreadyStarted = lock.withLock { startedAudio }
                if !alreadyStarted {
                    complete(with: .fallbackNeeded(error.localizedDescription), cancelNetwork: true)
                } else {
                    complete(with: .played, cancelNetwork: true)
                }
                return
            }

            if let (player, buffer) = schedulePayload {
                // Use `.dataRendered` (avoids AirPlay HAL acknowledgement hangs) and ALWAYS hop off
                // CoreAudio's internal callback thread before touching locks or stopping the player!
                player.scheduleBuffer(buffer, completionCallbackType: .dataRendered) { [weak self] _ in
                    DispatchQueue.global(qos: .userInitiated).async {
                        self?.handleBufferRendered()
                    }
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                if (error as NSError).code == NSURLErrorCancelled {
                    complete(with: .cancelled, cancelNetwork: true)
                    return
                }
                let state = lock.withLock { () -> (finished: Bool, started: Bool, pending: Int) in
                    if finished { return (true, startedAudio, pendingBuffers) }
                    streamFinished = true
                    if startedAudio && pendingBuffers > 0 {
                        armDrainWatchdogLocked(totalPCMBytes: pcmAccumulator.count)
                    }
                    return (false, startedAudio, pendingBuffers)
                }
                guard !state.finished else { return }
                if !state.started {
                    complete(with: .fallbackNeeded(error.localizedDescription), cancelNetwork: true)
                } else if state.pending == 0 {
                    complete(with: .played, cancelNetwork: false)
                }
                return
            }

            let completionInfo = lock.withLock { () -> (finished: Bool, started: Bool, pending: Int, wav: Data?) in
                if finished { return (true, startedAudio, pendingBuffers, nil) }
                streamFinished = true
                let wav: Data? = pcmAccumulator.isEmpty
                    ? nil
                    : ElevenLabsService.wrapPCM16AsWAV(pcmAccumulator, sampleRate: sampleRate, channels: channels)
                if startedAudio && pendingBuffers > 0 {
                    armDrainWatchdogLocked(totalPCMBytes: pcmAccumulator.count)
                }
                return (false, startedAudio, pendingBuffers, wav)
            }
            guard !completionInfo.finished else { return }

            if let wav = completionInfo.wav, completionInfo.started {
                onCompleteWAV(wav)
                if completionInfo.pending == 0 {
                    complete(with: .played, cancelNetwork: false)
                }
            } else {
                complete(with: .fallbackNeeded("Kokoro stream returned no audio"), cancelNetwork: false)
            }
        }
    }

    private final class LiveSpeechActivity: @unchecked Sendable {
        private let lock = NSLock()
        private var activeCount = 0
        func begin() { lock.withLock { activeCount += 1 } }
        func end() { lock.withLock { activeCount = max(0, activeCount - 1) } }
        var isActive: Bool { lock.withLock { activeCount > 0 } }
    }

    private let liveSpeechActivity = LiveSpeechActivity()

    /// Thread-safe cache of recent MP3 clips served at `/audio/<clipId>.mp3` for Chromecast TV view.
    private final class ClipCache: @unchecked Sendable {
        private let lock = NSLock()
        private var recentClips: [String: Data] = [:]
        private var clipOrder: [String] = []

        func data(forId id: String) -> Data? {
            lock.lock()
            defer { lock.unlock() }
            return recentClips[id]
        }

        func store(_ data: Data) -> String {
            let clipId = UUID().uuidString.lowercased()
            lock.lock()
            recentClips[clipId] = data
            clipOrder.append(clipId)
            if clipOrder.count > 24, let oldest = clipOrder.first {
                clipOrder.removeFirst()
                recentClips.removeValue(forKey: oldest)
            }
            lock.unlock()
            return clipId
        }
    }

    private let clipCache = ClipCache()

    public override init() {
        super.init()
        speechSynthesizer.delegate = self
    }

    public nonisolated func clipData(forId id: String) -> Data? {
        clipCache.data(forId: id)
    }

    private func storeClip(_ data: Data) -> String {
        let clipId = clipCache.store(data)
        latestClipId = clipId
        return clipId
    }

    public func stop() {
        activeStreamSession?.stop()
        activeStreamSession = nil
        activeStreamClipHandler = nil
        audioPlayer?.stop()
        audioPlayer = nil
        if let cont = playbackContinuation {
            playbackContinuation = nil
            cont.resume()
        }
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        if let cont = speechContinuation {
            speechContinuation = nil
            cont.resume()
        }
        isSpeaking = false
    }

    /// Adjusts the active audio playback rate live mid-sentence with zero credit cost.
    public func setLivePlaybackRate(_ speed: Double) {
        activeStreamSession?.setLiveRate(speed)
        let clamped = Float(min(1.35, max(0.85, speed)))
        if let player = audioPlayer, player.isPlaying {
            player.enableRate = true
            player.rate = clamped
        }
    }

    /// Plays a raw MP3 preview buffer (e.g. an ElevenLabs voice's free `preview_url` sample).
    public func playPreviewMP3(_ data: Data, rate: Double = 1.0) async {
        guard !Task.isCancelled else { return }
        stop()
        isSpeaking = true
        liveSpeechActivity.begin()
        defer {
            liveSpeechActivity.end()
            isSpeaking = false
        }
        await playMP3(data, rate: rate)
    }

    /// Speaks a host line and awaits completion. Returns clipId if studio TTS audio was generated.
    @discardableResult
    public func speak(
        _ text: String,
        enabled: Bool,
        config: TTSConfig,
        onClipReady: ((String) -> Void)? = nil
    ) async -> String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !clean.isEmpty, !Task.isCancelled else { return nil }

        stop()
        isSpeaking = true
        liveSpeechActivity.begin()
        defer {
            liveSpeechActivity.end()
            isSpeaking = false
        }

        if config.isConfigured {
            // Low-latency chunked streaming path for uncached local Kokoro lines:
            // starts playback on the very first synthesized sentence/clause while caching the full WAV on disk.
            if config.provider == .kokoro,
               !ElevenLabsService.hasCachedAudio(for: clean, config: config),
               let streamURL = ElevenLabsService.kokoroStreamEndpointURL(from: config.baseURL) {
                let normText = ElevenLabsService.normalizedText(clean)
                let cacheURL = ElevenLabsService.cacheURL(for: normText, config: config)
                let cacheDir = config.cacheDirectory
                let clipCacheRef = self.clipCache
                let clipIdBox = ClipIdBox()

                let spokenText = KokoroSpeechNormalizer.normalize(normText)
                let payloadObj: [String: Any] = [
                    "model": config.modelId,
                    "input": spokenText.isEmpty ? normText : spokenText,
                    "voice": config.voiceId,
                    "speed": 1.0
                ]
                if let payloadData = try? JSONSerialization.data(withJSONObject: payloadObj) {
                    self.activeStreamClipHandler = onClipReady
                    let streamSession = KokoroStreamingSession(
                        url: streamURL,
                        payload: payloadData,
                        initialRate: config.speed
                    ) { [weak self] wavData in
                        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                        try? wavData.write(to: cacheURL, options: .atomic)
                        let clipId = clipCacheRef.store(wavData)
                        clipIdBox.set(clipId)
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.latestClipId = clipId
                            self.activeStreamClipHandler?(clipId)
                        }
                    }
                    self.activeStreamSession = streamSession
                    let outcome = await streamSession.run()
                    if streamSession.didAcceptRemoteRequest {
                        APICostHistory.current.record(
                            APICostEntry(title: "Kokoro speech", cost: .request(dollars: nil)), activity: .voice
                        )
                    }
                    if self.activeStreamSession === streamSession {
                        self.activeStreamSession = nil
                        self.activeStreamClipHandler = nil
                    }

                    switch outcome {
                    case .played:
                        lastTTSError = nil
                        if !streamSession.didAcceptRemoteRequest {
                            APICostHistory.current.record(APICostEntry(title: "Kokoro speech", cost: APICost()), activity: .voice)
                        }
                        return clipIdBox.get()
                    case .cancelled:
                        return nil
                    case .fallbackNeeded:
                        // External Kokoro server (e.g., Kokoro-FastAPI / MLX-Audio) without /stream — fall back cleanly.
                        break
                    }
                }
            }

            do {
                let mp3Data = try await elevenLabs.synthesize(text: clean, config: config)
                guard !Task.isCancelled else { return nil }
                lastTTSError = nil
                let clipId = storeClip(mp3Data)
                onClipReady?(clipId)
                await playMP3(mp3Data, rate: config.speed)
                return clipId
            } catch {
                guard !Task.isCancelled else { return nil }
                lastTTSError = error.localizedDescription
                // Fall back to macOS native voice so the show goes on!
            }
        }

        await speakWithSystemVoice(
            clean,
            speed: config.speed,
            preferredVoiceName: config.preferredSystemVoiceName
        )
        if !config.isConfigured || config.provider == .kokoro {
            APICostHistory.current.record(APICostEntry(title: "macOS speech", cost: APICost()), activity: .voice)
        }
        return nil
    }

    private final class ClipIdBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        func set(_ id: String) { lock.withLock { value = id } }
        func get() -> String? { lock.withLock { value } }
    }

    public func cancelPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    /// Synchronously (async-awaitable) synthesizes a single line into the persistent disk cache ahead of airtime.
    /// Used by the pre-show studio warm-up so the opening monologue & first category intros play with 0ms latency.
    public func warmClip(_ text: String, config: TTSConfig) async {
        guard config.isConfigured else { return }
        let norm = ElevenLabsService.normalizedText(text)
        guard !norm.isEmpty, !ElevenLabsService.hasCachedAudio(for: norm, config: config) else { return }
        _ = try? await elevenLabs.synthesize(text: norm, config: config)
    }

    /// Pre-generates TTS audio into the persistent disk cache using bounded concurrency (up to 3 parallel workers).
    /// Skips any clips already cached on disk so repeated lines cost zero latency and zero credits.
    public func prefetch(
        texts: [String],
        config: TTSConfig,
        maxConcurrent: Int = 3,
        replaceExisting: Bool = false
    ) {
        guard config.isConfigured, !texts.isEmpty else { return }
        var seen = Set<String>()
        let missing = texts.compactMap { raw -> String? in
            let norm = ElevenLabsService.normalizedText(raw)
            guard !norm.isEmpty, seen.insert(norm).inserted else { return nil }
            guard !ElevenLabsService.hasCachedAudio(for: norm, config: config) else { return nil }
            return norm
        }
        guard !missing.isEmpty else { return }

        if replaceExisting {
            prefetchTask?.cancel()
        }
        let service = elevenLabs
        let speechGate = liveSpeechActivity
        let isLocalKokoro = (config.provider == .kokoro)
        // Local Kokoro shares a single ONNX synthesis lock — keep background prefetch gentle (1 worker)
        // and yield whenever live host speech is actively speaking so intros/clues never queue behind prefetch.
        let concurrency = isLocalKokoro ? 1 : max(1, min(maxConcurrent, 4))
        let task = Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                var iterator = missing.makeIterator()
                var active = 0
                func spawnNext() {
                    guard !Task.isCancelled, let next = iterator.next() else { return }
                    active += 1
                    group.addTask {
                        if isLocalKokoro {
                            while speechGate.isActive && !Task.isCancelled {
                                try? await Task.sleep(for: .milliseconds(150))
                            }
                            if Task.isCancelled { return }
                        }
                        _ = try? await service.synthesize(text: next, config: config)
                    }
                }
                while active < concurrency {
                    let before = active
                    spawnNext()
                    if active == before { break }
                }
                while await group.next() != nil {
                    active = max(0, active - 1)
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    spawnNext()
                }
            }
        }
        if replaceExisting {
            prefetchTask = task
        }
    }

    private func playMP3(_ data: Data, rate: Double = 1.0) async {
        guard !Task.isCancelled else { return }
        guard let player = try? AVAudioPlayer(data: data) else { return }
        player.delegate = self
        player.volume = 1.0
        player.enableRate = true
        player.rate = Float(min(1.35, max(0.85, rate)))
        player.prepareToPlay()
        self.audioPlayer = player

        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                self.playbackContinuation = cont
                if Task.isCancelled || !player.play() {
                    self.playbackContinuation = nil
                    cont.resume()
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.stop()
            }
        }
    }

    public nonisolated static let preferredSystemHostVoiceNames = ["Daniel", "Alex", "Aaron", "Arthur", "Oliver", "Evan"]

    public nonisolated static func resolvedDefaultSystemHostVoiceName(excluding excludedName: String?) -> String? {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        let excludedLower = excludedName?.lowercased()
        for name in preferredSystemHostVoiceNames {
            if let excludedLower, name.lowercased() == excludedLower { continue }
            if let match = voices.first(where: { $0.name.contains(name) }) {
                return match.name
            }
        }
        return voices.first(where: { v in
            guard let excludedLower else { return true }
            return !v.name.lowercased().contains(excludedLower)
        })?.name ?? preferredSystemHostVoiceNames.first
    }

    private func speakWithSystemVoice(_ text: String, speed: Double = 1.0, preferredVoiceName: String? = nil) async {
        guard !Task.isCancelled else { return }
        let utterance = AVSpeechUtterance(string: text)
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        let hostDefaultName = Self.resolvedDefaultSystemHostVoiceName(excluding: nil)

        if let preferred = preferredVoiceName?.trimmingCharacters(in: .whitespacesAndNewlines), !preferred.isEmpty {
            if let exact = voices.first(where: { $0.name.localizedCaseInsensitiveContains(preferred) }) {
                utterance.voice = exact
            } else if let distinct = voices.first(where: {
                guard let hostName = hostDefaultName else { return true }
                return $0.name.caseInsensitiveCompare(hostName) != .orderedSame
            }) {
                utterance.voice = distinct
            } else {
                utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            }
            utterance.pitchMultiplier = 1.04
        } else {
            // Prefer a poised, warm English host voice if available on macOS
            if let match = Self.preferredSystemHostVoiceNames.compactMap({ name in voices.first(where: { $0.name.contains(name) }) }).first {
                utterance.voice = match
            } else {
                utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            }
            utterance.pitchMultiplier = 0.96
        }
        let clampedSpeed = min(1.35, max(0.85, speed))
        utterance.rate = Float(min(0.68, max(0.38, 0.50 * clampedSpeed)))

        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                self.speechContinuation = cont
                if Task.isCancelled {
                    self.speechContinuation = nil
                    cont.resume()
                    return
                }
                self.speechSynthesizer.speak(utterance)
            }
        } onCancel: {
            Task { @MainActor in
                self.stop()
            }
        }
    }

    // MARK: - Delegates

    public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if let cont = self.playbackContinuation {
                self.playbackContinuation = nil
                cont.resume()
            }
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if let cont = self.speechContinuation {
                self.speechContinuation = nil
                cont.resume()
            }
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if let cont = self.speechContinuation {
                self.speechContinuation = nil
                cont.resume()
            }
        }
    }
}
