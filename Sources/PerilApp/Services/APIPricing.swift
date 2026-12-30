import Foundation

enum APIPricing {
    static func recordLLM(
        _ data: Data,
        provider: LLMProviderKind,
        model: String,
        audioInput: Bool = false,
        audioOutput: Bool = false,
        endpoint: URL? = nil
    ) {
        guard let meter = APICostTracking.meter, !provider.isLocal else { return }
        if provider == .custom, let endpoint, isLoopback(endpoint) { return }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let requested = model.lowercased().replacingOccurrences(of: "models/", with: "", options: .anchored)
        let reported = (body["model"] as? String ?? body["modelVersion"] as? String)?
            .lowercased().replacingOccurrences(of: "models/", with: "", options: .anchored)
        // A provider may return a dated snapshot for a priced alias.
        let modelID = reported ?? requested
        meter.add(.request(dollars: tokenCost(
            body, provider: provider, model: modelID, audioInput: audioInput, audioOutput: audioOutput
        )))
    }

    static func isLoopback(_ url: URL) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host?.lowercased() ?? "")
    }

    static func tokenCost(
        _ body: [String: Any], provider: LLMProviderKind, model: String,
        audioInput: Bool = false, audioOutput: Bool = false, now: Date = Date()
    ) -> Double? {
        switch provider {
        case .openai:
            guard let usage = body["usage"] as? [String: Any],
                  let input = count(usage, "prompt_tokens"),
                  let output = count(usage, "completion_tokens"),
                  let rate = openAIRate(model, input: input) else { return nil }

            let inputDetails = usage["prompt_tokens_details"] as? [String: Any] ?? [:]
            let outputDetails = usage["completion_tokens_details"] as? [String: Any] ?? [:]
            if audioInput && count(inputDetails, "audio_tokens") == nil { return nil }
            if audioOutput && count(outputDetails, "audio_tokens") == nil { return nil }
            let audioIn = count(inputDetails, "audio_tokens") ?? 0
            let audioOut = count(outputDetails, "audio_tokens") ?? 0
            let cached = count(inputDetails, "cached_tokens") ?? 0
            let written = count(inputDetails, "cache_write_tokens") ?? 0
            let writeDetails = inputDetails["cache_write_tokens_details"] as? [String: Any] ?? [:]
            let longWrites = count(writeDetails, "ttl_12h_tokens") ?? 0
            guard audioIn + cached + written <= input, longWrites <= written, audioOut <= output,
                  (written == 0 || model.hasPrefix("gpt-6")),
                  (audioIn == 0 || rate.audioInput != nil),
                  (audioOut == 0 || rate.audioOutput != nil) else { return nil }

            let writeCost = (Double(written - longWrites) * 1.25 + Double(longWrites) * 2.5) * rate.input
            return (Double(input - audioIn - cached - written) * rate.input + writeCost
                + Double(output - audioOut) * rate.output
                + Double(cached) * rate.cached
                + Double(audioIn) * (rate.audioInput ?? 0)
                + Double(audioOut) * (rate.audioOutput ?? 0)) / 1_000_000

        case .gemini:
            // https://ai.google.dev/gemini-api/docs/pricing
            guard let usage = body["usageMetadata"] as? [String: Any],
                  let input = count(usage, "promptTokenCount") else { return nil }
            let output = (count(usage, "candidatesTokenCount") ?? 0) + (count(usage, "thoughtsTokenCount") ?? 0)
            let cached = min(input, count(usage, "cachedContentTokenCount") ?? 0)
            let rate: Rate
            switch model {
            case "gemini-helium": rate = Rate(1.50, 7.50, cached: 0.075)
            case "gemini-4-carbon": rate = Rate(4, 20, cached: 0.20)
            case "gemini-4-neon": rate = Rate(3, 15, cached: 0.15)
            case "gemini-3.8-flash":
                let promotionEnds = Date(timeIntervalSince1970: 1_798_761_600) // 2027-01-01 UTC
                rate = now < promotionEnds ? Rate(0.75, 3.75, cached: 0.075) : Rate(1.50, 7.50, cached: 0.15)
            // Google routes the legacy 2.5 Flash endpoint to 3.5 Flash-Lite.
            case "gemini-2.5-flash", "gemini-3.5-flash-lite": rate = Rate(0.30, 2.50, cached: 0.03)
            case "gemini-2.5-flash-lite": rate = Rate(0.10, 0.40, cached: 0.01, audioInput: 0.30)
            default: return nil
            }
            var extraAudioCost = 0.0
            if audioInput, let audioRate = rate.audioInput {
                guard let details = usage["promptTokensDetails"] as? [[String: Any]],
                      let audio = details.first(where: { ($0["modality"] as? String) == "AUDIO" }),
                      let tokens = count(audio, "tokenCount"), tokens <= input else { return nil }
                let cacheDetails = usage["cacheTokensDetails"] as? [[String: Any]] ?? []
                let cachedAudio = cacheDetails.first { ($0["modality"] as? String) == "AUDIO" }
                if cached > 0, cacheDetails.isEmpty { return nil }
                let cachedAudioTokens = cachedAudio.flatMap { count($0, "tokenCount") } ?? 0
                guard cachedAudioTokens <= min(tokens, cached), tokens - cachedAudioTokens <= input - cached else { return nil }
                extraAudioCost = Double(tokens - cachedAudioTokens) * (audioRate - rate.input)
                    + Double(cachedAudioTokens) * (audioRate - rate.input) * 0.1
            }
            return (Double(input - cached) * rate.input + Double(cached) * rate.cached
                + Double(output) * rate.output + extraAudioCost) / 1_000_000

        case .anthropic:
            guard let usage = body["usage"] as? [String: Any],
                  let input = count(usage, "input_tokens"),
                  let output = count(usage, "output_tokens"),
                  let rate = claudeRate(model) else { return nil }
            let cached = count(usage, "cache_read_input_tokens") ?? 0
            let written = count(usage, "cache_creation_input_tokens") ?? 0
            let writeDetails = usage["cache_creation"] as? [String: Any] ?? [:]
            let hourWrites = min(written, count(writeDetails, "ephemeral_1h_input_tokens") ?? 0)
            return (Double(input) * rate.input + Double(output) * rate.output
                + Double(cached) * rate.cached
                + (Double(written - hourWrites) * 1.25 + Double(hourWrites) * 2) * rate.input) / 1_000_000

        case .ollama, .lmStudio, .custom:
            return nil
        }
    }

    // https://elevenlabs.io/pricing/api
    static func elevenLabsSpeech(model: String, characters: Int) -> Double? {
        switch model {
        case "eleven_flash_v2", "eleven_flash_v2_5", "eleven_turbo_v2", "eleven_turbo_v2_5":
            return Double(characters) * 0.04 / 1000
        case "eleven_multilingual_v2", "eleven_v3":
            return Double(characters) * 0.08 / 1000
        default:
            return nil
        }
    }

    private struct Rate {
        let input: Double
        let output: Double
        let cached: Double
        let audioInput: Double?
        let audioOutput: Double?

        init(_ input: Double, _ output: Double, cached: Double? = nil,
             audioInput: Double? = nil, audioOutput: Double? = nil) {
            self.input = input
            self.output = output
            self.cached = cached ?? input
            self.audioInput = audioInput
            self.audioOutput = audioOutput
        }
    }

    // Standard API list prices in USD per million tokens.
    // https://developers.openai.com/api/docs/pricing
    private static func openAIRate(_ model: String, input: Int) -> Rate? {
        let long = input > 272_000
        switch model.replacingOccurrences(of: #"-\d{4}-\d{2}-\d{2}$"#, with: "", options: .regularExpression) {
        case "gpt-6.3-astra": return long ? Rate(16, 60, cached: 0.80) : Rate(8, 40, cached: 0.40)
        case "gpt-6-sol": return long ? Rate(4, 15, cached: 0.40) : Rate(2, 10, cached: 0.20)
        case "gpt-6.2-sol", "gpt-6.1-sol": return long ? Rate(4, 15, cached: 0.20) : Rate(2, 10, cached: 0.10)
        case "gpt-6.1-terra": return long ? Rate(2, 7.50, cached: 0.10) : Rate(1, 5, cached: 0.05)
        case "gpt-6-luna": return long ? Rate(0.20, 0.75, cached: 0.02) : Rate(0.10, 0.50, cached: 0.01)
        case "gpt-4o-mini": return Rate(0.15, 0.60, cached: 0.075)
        case "gpt-audio", "gpt-audio-1.5": return Rate(2.50, 10, audioInput: 32, audioOutput: 64)
        case "gpt-audio-mini": return Rate(0.60, 2.40, audioInput: 10, audioOutput: 20)
        default: return nil
        }
    }

    // https://platform.claude.com/docs/en/about-claude/pricing
    private static func claudeRate(_ model: String) -> Rate? {
        switch model.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression) {
        case "claude-sonnet-5-6", "claude-sonnet-5-5": return Rate(2, 10, cached: 0.10)
        case "claude-sonnet-5": return Rate(2, 10, cached: 0.20)
        case "claude-sonnet-4-6", "claude-sonnet-4-5", "claude-sonnet-4": return Rate(3, 15, cached: 0.30)
        case "claude-opus-5-6", "claude-opus-5-5": return Rate(4, 20, cached: 0.20)
        case "claude-opus-5", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-4-5":
            return Rate(5, 25, cached: 0.50)
        case "claude-haiku-4-5": return Rate(1, 5, cached: 0.10)
        default: return nil
        }
    }

    private static func count(_ values: [String: Any], _ key: String) -> Int? {
        guard let value = values[key] as? Int, (0...100_000_000).contains(value) else { return nil }
        return value
    }
}
