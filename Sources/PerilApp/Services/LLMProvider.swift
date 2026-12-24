import Foundation

public struct LLMConfig: Sendable {
    public let provider: LLMProviderKind
    public let apiKey: String
    public let model: String
    public let customBaseURL: String?
    public let customAuthStyle: CustomAuthHeaderStyle

    public init(
        provider: LLMProviderKind,
        apiKey: String,
        model: String,
        customBaseURL: String? = nil,
        customAuthStyle: CustomAuthHeaderStyle = .bearer
    ) {
        self.provider = provider
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? provider.defaultModel : model
        self.customBaseURL = customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customAuthStyle = customAuthStyle
    }

    public var isConfigured: Bool {
        if provider.isLocal {
            let url = (customBaseURL ?? provider.defaultBaseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !url.isEmpty
        }
        if provider == .custom {
            guard let url = customBaseURL, !url.isEmpty else { return false }
            if url.hasPrefix("http://localhost") || url.hasPrefix("http://127.0.0.1") { return true }
            return !apiKey.isEmpty
        }
        return !apiKey.isEmpty
    }
}

public enum LLMError: LocalizedError {
    case missingAPIKey(String)
    case httpError(Int, String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider): return "Missing API key for \(provider)."
        case .httpError(let code, let body): return "API error (\(code)): \(body.prefix(240))"
        case .invalidResponse(let msg): return "Invalid LLM response: \(msg)"
        }
    }
}

public final class LLMClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = LLMClient.makeLowLatencySession()) {
        self.session = session
    }

    /// Persistent HTTP/2 keep-alive session to keep TLS handshakes warm between clues.
    public static func makeLowLatencySession() -> URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.timeoutIntervalForRequest = 30
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }

    public func completeJSON(
        systemPrompt: String,
        userPrompt: String,
        config: LLMConfig,
        temperature: Double = 0.2,
        maxTokens: Int = 1200
    ) async throws -> String {
        guard config.isConfigured else {
            throw LLMError.missingAPIKey(config.provider.displayName)
        }

        let raw: String
        switch config.provider {
        case .gemini:
            raw = try await callGemini(
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                config: config,
                temperature: temperature,
                maxTokens: maxTokens,
                expectJSON: true
            )
        case .openai:
            raw = try await callOpenAICompatible(
                endpointURL: URL(string: "https://api.openai.com/v1/chat/completions")!,
                authStyle: .bearer,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                config: config,
                temperature: temperature,
                maxTokens: maxTokens,
                expectJSON: true
            )
        case .ollama:
            let base = (config.customBaseURL?.isEmpty == false) ? config.customBaseURL! : (LLMProviderKind.ollama.defaultBaseURL ?? "http://127.0.0.1:11434")
            let endpoint = try Self.resolveChatCompletionsURL(from: base)
            raw = try await callOpenAICompatible(
                endpointURL: endpoint,
                authStyle: .bearer,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                config: config,
                temperature: temperature,
                maxTokens: maxTokens,
                expectJSON: true
            )
        case .lmStudio:
            let base = (config.customBaseURL?.isEmpty == false) ? config.customBaseURL! : (LLMProviderKind.lmStudio.defaultBaseURL ?? "http://127.0.0.1:1234/v1")
            let endpoint = try Self.resolveChatCompletionsURL(from: base)
            // LM Studio often rejects `response_format: {"type": "json_object"}` (requiring json_schema); prompt-enforced JSON + extractJSON works cleanly on all loaded GGUF/MLX models!
            var effectiveConfig = config
            if effectiveConfig.model.isEmpty || effectiveConfig.model == "local-model" {
                if let discovered = try? await fetchAvailableModels(config: config),
                   let best = LocalModelRecommender.selectBestInstalled(from: discovered) {
                    effectiveConfig = LLMConfig(
                        provider: .lmStudio,
                        apiKey: config.apiKey,
                        model: best,
                        customBaseURL: base,
                        customAuthStyle: .bearer
                    )
                }
            }
            raw = try await callOpenAICompatible(
                endpointURL: endpoint,
                authStyle: .bearer,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                config: effectiveConfig,
                temperature: temperature,
                maxTokens: maxTokens,
                expectJSON: false
            )
        case .custom:
            let endpoint = try Self.resolveChatCompletionsURL(from: config.customBaseURL ?? "")
            raw = try await callOpenAICompatible(
                endpointURL: endpoint,
                authStyle: config.customAuthStyle,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                config: config,
                temperature: temperature,
                maxTokens: maxTokens,
                expectJSON: true
            )
        case .anthropic:
            raw = try await callAnthropic(
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                config: config,
                temperature: temperature,
                maxTokens: maxTokens
            )
        }
        return Self.extractJSON(from: raw)
    }

    /// Single-shot multimodal audio + JSON completion for Gemini!
    /// Eliminates a full STT round-trip by having Gemini listen to the WAV audio and judge in ONE request.
    public func completeAudioJSON(
        systemPrompt: String,
        userPrompt: String,
        audioData: Data,
        mimeType: String,
        config: LLMConfig,
        temperature: Double = 0.2,
        maxTokens: Int = 256
    ) async throws -> String {
        guard config.provider == .gemini, config.isConfigured else {
            throw LLMError.missingAPIKey("Gemini")
        }
        let raw = try await callGemini(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            audioAttachment: (audioData, mimeType),
            config: config,
            temperature: temperature,
            maxTokens: maxTokens,
            expectJSON: true
        )
        return Self.extractJSON(from: raw)
    }

    public func testConnection(config: LLMConfig) async throws -> String {
        let json = try await completeJSON(
            systemPrompt: "Respond with a short JSON object: {\"ok\": true, \"message\": \"Ready for Peril!\"}.",
            userPrompt: "Ping",
            config: config,
            temperature: 0.0,
            maxTokens: 256
        )
        return json
    }

    /// Queries the active provider's live `/models` endpoint so the host can pick from currently available account models.
    public func fetchAvailableModels(config: LLMConfig) async throws -> [String] {
        guard config.isConfigured else {
            throw LLMError.missingAPIKey(config.provider.displayName)
        }

        var request: URLRequest
        switch config.provider {
        case .gemini:
            let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!
            request = URLRequest(url: url)
            request.setValue(config.apiKey, forHTTPHeaderField: "x-goog-api-key")
        case .openai:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        case .anthropic:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
            request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .ollama:
            let base = (config.customBaseURL?.isEmpty == false) ? config.customBaseURL! : "http://127.0.0.1:11434"
            // Try OpenAI-compatible /v1/models first, then fall back to native Ollama /api/tags
            if let v1URL = try? Self.resolveModelsURL(from: base),
               let v1Models = try? await fetchModelsArray(from: v1URL, timeout: 5), !v1Models.isEmpty {
                return v1Models
            }
            let tagsURL = try Self.resolveOllamaTagsURL(from: base)
            var tagsReq = URLRequest(url: tagsURL)
            tagsReq.httpMethod = "GET"
            tagsReq.timeoutInterval = 6
            let (tagsData, tagsResp) = try await performLocalAwareRequest(tagsReq, provider: .ollama, baseURL: base)
            guard let http = tagsResp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw LLMError.httpError((tagsResp as? HTTPURLResponse)?.statusCode ?? 0, String(data: tagsData, encoding: .utf8) ?? "")
            }
            if let root = try JSONSerialization.jsonObject(with: tagsData) as? [String: Any],
               let modelsArr = root["models"] as? [[String: Any]] {
                return modelsArr.compactMap { $0["name"] as? String }.sorted()
            }
            return []
        case .lmStudio:
            let base = (config.customBaseURL?.isEmpty == false) ? config.customBaseURL! : "http://127.0.0.1:1234/v1"
            let modelsURL = try Self.resolveModelsURL(from: base)
            var lmReq = URLRequest(url: modelsURL)
            lmReq.httpMethod = "GET"
            lmReq.timeoutInterval = 6
            let (lmData, lmResp) = try await performLocalAwareRequest(lmReq, provider: .lmStudio, baseURL: base)
            guard let http = lmResp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw LLMError.httpError((lmResp as? HTTPURLResponse)?.statusCode ?? 0, String(data: lmData, encoding: .utf8) ?? "")
            }
            if let root = try JSONSerialization.jsonObject(with: lmData) as? [String: Any],
               let dataArr = root["data"] as? [[String: Any]] {
                let all = dataArr.compactMap { $0["id"] as? String }
                // Put chat/instruct models ahead of embedding models
                let chat = all.filter { !$0.lowercased().contains("embed") }.sorted()
                return chat.isEmpty ? all.sorted() : chat
            }
            return []
        case .custom:
            let modelsURL = try Self.resolveModelsURL(from: config.customBaseURL ?? "")
            request = URLRequest(url: modelsURL)
            config.customAuthStyle.apply(key: config.apiKey, to: &request)
        }

        request.httpMethod = "GET"
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError((response as? HTTPURLResponse)?.statusCode ?? 0, String(data: data, encoding: .utf8) ?? "")
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        if let dataArr = root["data"] as? [[String: Any]] {
            return dataArr.compactMap { $0["id"] as? String }.sorted()
        }
        if let modelsArr = root["models"] as? [[String: Any]] {
            return modelsArr.compactMap { m -> String? in
                if let methods = m["supportedGenerationMethods"] as? [String],
                   !methods.contains("generateContent") {
                    return nil
                }
                return (m["name"] as? String)?.replacingOccurrences(of: "models/", with: "")
            }.sorted()
        }
        return []
    }

    /// Fast non-throwing health check for local Ollama / LM Studio servers (used for live status lamps in Settings).
    public func probeLocalServer(provider: LLMProviderKind, baseURL: String) async -> (reachable: Bool, models: [String]) {
        guard provider.isLocal else { return (false, []) }
        let cfg = LLMConfig(provider: provider, apiKey: "", model: provider.defaultModel, customBaseURL: baseURL)
        do {
            let models = try await fetchAvailableModels(config: cfg)
            return (true, models)
        } catch {
            return (false, [])
        }
    }

    private func fetchModelsArray(from url: URL, timeout: TimeInterval) async throws -> [String] {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataArr = root["data"] as? [[String: Any]] else {
            return []
        }
        return dataArr.compactMap { $0["id"] as? String }.sorted()
    }

    private func performLocalAwareRequest(_ request: URLRequest, provider: LLMProviderKind, baseURL: String) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch {
            if provider == .ollama {
                throw LLMError.invalidResponse("Ollama isn't reachable at \(baseURL). Launch the Ollama app (or run `ollama serve`) and try again.")
            } else if provider == .lmStudio {
                throw LLMError.invalidResponse("LM Studio isn't reachable at \(baseURL). Open LM Studio → Developer tab → load a model & click Start Server.")
            }
            throw error
        }
    }

    /// Normalizes a local or custom base URL into its `/models` endpoint URL.
    public static func resolveModelsURL(from raw: String) throws -> URL {
        let chatURL = try resolveChatCompletionsURL(from: raw)
        let str = chatURL.absoluteString.replacingOccurrences(of: "/chat/completions", with: "/models")
        guard let url = URL(string: str) else {
            throw LLMError.invalidResponse("Invalid models URL: \(str)")
        }
        return url
    }

    /// Normalizes an Ollama host URL (e.g. `http://127.0.0.1:11434` or `http://localhost:11434/v1`) into `/api/tags`.
    public static func resolveOllamaTagsURL(from raw: String) throws -> URL {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.hasSuffix("/v1/chat/completions") {
            trimmed = String(trimmed.dropLast("/v1/chat/completions".count))
        } else if trimmed.hasSuffix("/v1") {
            trimmed = String(trimmed.dropLast("/v1".count))
        }
        if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") {
            trimmed = "http://\(trimmed)"
        }
        guard let url = URL(string: "\(trimmed)/api/tags") else {
            throw LLMError.invalidResponse("Invalid Ollama URL: \(trimmed)")
        }
        return url
    }

    public func transcribeWithGemini(
        audioData: Data,
        mimeType: String,
        hintPhrases: [String],
        apiKey: String,
        model: String
    ) async throws -> String {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw LLMError.missingAPIKey("Gemini") }

        let rawModel = model.isEmpty ? LLMProviderKind.gemini.defaultModel : model
        let targetModel = rawModel.hasPrefix("models/") ? String(rawModel.dropFirst("models/".count)) : rawModel
        let encodedModel = targetModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? targetModel
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
            throw LLMError.invalidResponse("Malformed Gemini URL")
        }

        let hints = hintPhrases.isEmpty ? "" : " Likely trivia vocabulary / proper nouns: \(hintPhrases.prefix(24).joined(separator: ", "))."
        let prompt = "Transcribe the exact spoken words from this trivia contestant's mic. Ignore any chimes, buzzers, beeps, or background SFX—output ONLY the human speaker's spoken words (or an empty string if there is no speech). Pay careful attention to short proper nouns and names in the vocabulary list.\(hints)"

        let payload: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": prompt],
                        [
                            "inlineData": [
                                "mimeType": mimeType,
                                "data": audioData.base64EncodedString()
                            ]
                        ]
                    ]
                ]
            ],
            "generationConfig": [
                "temperature": 0.0,
                "maxOutputTokens": 1024
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(cleanKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 18

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse("Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        let text = try Self.parseGeminiText(data: data)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - URL Normalization for Baseten & Custom Endpoints

    /// Accepts either a base URL (`https://inference.baseten.co/v1`, `https://model-xyz.api.baseten.co/environments/production/sync/v1`,
    /// `http://localhost:11434/v1`) OR a full `/chat/completions` endpoint URL.
    public static func resolveChatCompletionsURL(from raw: String) throws -> URL {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else {
            throw LLMError.invalidResponse("Endpoint URL is empty.")
        }
        if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") {
            trimmed = "http://\(trimmed)"
        }
        let finalStr: String
        if trimmed.hasSuffix("/chat/completions") || trimmed.hasSuffix("/predict") || trimmed.hasSuffix("/sync") {
            finalStr = trimmed
        } else if trimmed.hasSuffix("/v1") || trimmed.hasSuffix("/openai") {
            finalStr = "\(trimmed)/chat/completions"
        } else {
            finalStr = "\(trimmed)/v1/chat/completions"
        }
        guard let url = URL(string: finalStr) else {
            throw LLMError.invalidResponse("Invalid endpoint URL: \(finalStr)")
        }
        return url
    }

    // MARK: - Provider Implementations

    private func callGemini(
        systemPrompt: String,
        userPrompt: String,
        audioAttachment: (data: Data, mimeType: String)? = nil,
        config: LLMConfig,
        temperature: Double,
        maxTokens: Int,
        expectJSON: Bool
    ) async throws -> String {
        let cleanModel = config.model.hasPrefix("models/")
            ? String(config.model.dropFirst("models/".count))
            : config.model
        let encodedModel = cleanModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanModel
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
            throw LLMError.invalidResponse("Malformed Gemini URL")
        }

        // Gemini thinking models count internal thinking tokens toward `maxOutputTokens`.
        // Give generous headroom so internal reasoning never truncates large 30-clue JSON boards!
        let effectiveMaxTokens = maxTokens <= 512 ? max(maxTokens, 2048) : max(maxTokens * 2, 16384)
        let lowerModel = cleanModel.lowercased()
        let supportsThinkingLevel = lowerModel.contains("gemini-4")
            || lowerModel.contains("gemini-helium")
            || lowerModel.contains("gemini-3")
        let supportsThinkingBudget = lowerModel.contains("gemini-2.5")

        var userParts: [[String: Any]] = [["text": userPrompt]]
        if let audio = audioAttachment {
            userParts.append([
                "inlineData": [
                    "mimeType": audio.mimeType,
                    "data": audio.data.base64EncodedString()
                ]
            ])
        }

        func execute(thinkingMode: String?, includeResponseMime: Bool, tokenLimit: Int = effectiveMaxTokens) async throws -> (Data, HTTPURLResponse) {
            var genConfig: [String: Any] = [
                "temperature": temperature,
                "maxOutputTokens": tokenLimit
            ]
            if includeResponseMime && expectJSON {
                genConfig["responseMimeType"] = "application/json"
            }
            if let mode = thinkingMode {
                if mode == "budget_zero" {
                    genConfig["thinkingConfig"] = ["thinkingBudget": 0]
                } else if mode == "budget_low" {
                    genConfig["thinkingConfig"] = ["thinkingBudget": 512]
                } else {
                    genConfig["thinkingConfig"] = ["thinkingLevel": mode]
                }
            }

            let payload: [String: Any] = [
                "systemInstruction": [
                    "parts": [["text": systemPrompt]]
                ],
                "contents": [
                    ["role": "user", "parts": userParts]
                ],
                "generationConfig": genConfig
            ]

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(config.apiKey, forHTTPHeaderField: "x-goog-api-key")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            request.timeoutInterval = maxTokens > 1000 ? 95 : 45

            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LLMError.invalidResponse("No HTTP response")
            }
            return (data, http)
        }

        // Keep thinking snappy & bounded: "minimal"/0 for quick rulings, "low"/512 for full board generation!
        let initialThinking: String?
        if supportsThinkingLevel {
            initialThinking = (maxTokens <= 512) ? "minimal" : "low"
        } else if supportsThinkingBudget {
            initialThinking = (maxTokens <= 512) ? "budget_zero" : "budget_low"
        } else {
            initialThinking = nil
        }

        var (data, http) = try await execute(thinkingMode: initialThinking, includeResponseMime: expectJSON)

        // Graceful fallback ladder if a specific model variant doesn't support "minimal" or thinkingConfig or responseMimeType
        if http.statusCode == 400 && initialThinking == "minimal" {
            (data, http) = try await execute(thinkingMode: "low", includeResponseMime: expectJSON)
        }
        if http.statusCode == 400 && initialThinking != nil {
            (data, http) = try await execute(thinkingMode: nil, includeResponseMime: expectJSON)
        }
        if http.statusCode == 400 && expectJSON {
            (data, http) = try await execute(thinkingMode: nil, includeResponseMime: false)
        }

        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        // If a reasoning model still hit MAX_TOKENS on a big generation, retry once with 32,768 output tokens!
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let candidates = root["candidates"] as? [[String: Any]],
           (candidates.first?["finishReason"] as? String) == "MAX_TOKENS",
           effectiveMaxTokens < 32768 {
            let (retryData, retryHTTP) = try await execute(
                thinkingMode: supportsThinkingLevel ? "low" : nil,
                includeResponseMime: expectJSON,
                tokenLimit: 32768
            )
            if (200..<300).contains(retryHTTP.statusCode) {
                return try Self.parseGeminiText(data: retryData)
            }
        }

        return try Self.parseGeminiText(data: data)
    }

    public static func parseGeminiText(data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.invalidResponse("Non-JSON response from Gemini")
        }
        if let err = root["error"] as? [String: Any], let msg = err["message"] as? String {
            throw LLMError.invalidResponse(msg)
        }
        guard let candidates = root["candidates"] as? [[String: Any]], let first = candidates.first else {
            if let fb = root["promptFeedback"] as? [String: Any], let block = fb["blockReason"] as? String {
                throw LLMError.invalidResponse("Blocked by Gemini (\(block))")
            }
            throw LLMError.invalidResponse("Missing Gemini candidates")
        }
        let finishReason = first["finishReason"] as? String ?? "UNKNOWN"
        guard let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw LLMError.invalidResponse("Empty Gemini content (finishReason: \(finishReason))")
        }
        // Filter out internal reasoning parts (`"thought": true`) returned by Gemini thinking models
        let visibleParts = parts.filter { ($0["thought"] as? Bool) != true }
        let text = visibleParts.compactMap { $0["text"] as? String }.joined()
        if text.isEmpty {
            let fallbackText = parts.compactMap { $0["text"] as? String }.joined()
            if fallbackText.isEmpty {
                throw LLMError.invalidResponse("Empty Gemini response (finishReason: \(finishReason))")
            }
            return fallbackText
        }
        return text
    }

    private func callOpenAICompatible(
        endpointURL: URL,
        authStyle: CustomAuthHeaderStyle,
        systemPrompt: String,
        userPrompt: String,
        config: LLMConfig,
        temperature: Double,
        maxTokens: Int,
        expectJSON: Bool
    ) async throws -> String {
        func execute(withResponseFormat: Bool) async throws -> (Data, HTTPURLResponse) {
            var payload: [String: Any] = [
                "model": config.model,
                "temperature": temperature,
                "max_tokens": maxTokens,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userPrompt]
                ]
            ]
            if withResponseFormat {
                payload["response_format"] = ["type": "json_object"]
            }

            var request = URLRequest(url: endpointURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            authStyle.apply(key: config.apiKey, to: &request)
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            // Local Apple Silicon models (Ollama / LM Studio) may take extra seconds on cold weight load
            request.timeoutInterval = config.provider.isLocal ? 95 : 45

            let (data, response) = try await performLocalAwareRequest(
                request,
                provider: config.provider,
                baseURL: config.customBaseURL ?? endpointURL.absoluteString
            )
            guard let http = response as? HTTPURLResponse else {
                throw LLMError.invalidResponse("No HTTP response")
            }
            return (data, http)
        }

        var (data, http) = try await execute(withResponseFormat: expectJSON)
        // Some local/custom endpoints (Ollama, LM Studio, vLLM, Baseten Truss) reject `response_format` with 400/422; auto-retry cleanly!
        if expectJSON && (http.statusCode == 400 || http.statusCode == 422) && (config.provider == .custom || config.provider.isLocal) {
            (data, http) = try await execute(withResponseFormat: false)
        }

        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.invalidResponse("Non-JSON body from endpoint")
        }

        // Standard OpenAI chat completions response
        if let choices = root["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content
        }
        // Fallback for custom Baseten Truss JSON wrappers (`{"output": "..."}` or `{"text": "..."}`)
        if let output = root["output"] as? String { return output }
        if let text = root["text"] as? String { return text }

        throw LLMError.invalidResponse("Missing choices/content in response")
    }

    private func callAnthropic(
        systemPrompt: String,
        userPrompt: String,
        config: LLMConfig,
        temperature: Double,
        maxTokens: Int
    ) async throws -> String {
        let url = URL(string: "https://api.anthropic.com/v1/messages")!
        let payload: [String: Any] = [
            "model": config.model,
            "max_tokens": maxTokens,
            "temperature": temperature,
            "system": systemPrompt,
            "messages": [
                ["role": "user", "content": userPrompt]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 45

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LLMError.invalidResponse("No HTTP response") }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contentBlocks = root["content"] as? [[String: Any]] else {
            throw LLMError.invalidResponse("Missing Anthropic content")
        }
        let text = contentBlocks.compactMap { $0["text"] as? String }.joined()
        if text.isEmpty { throw LLMError.invalidResponse("Empty Anthropic response") }
        return text
    }

    public static func extractJSON(from text: String) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip <think>...</think> reasoning blocks if returned by DeepSeek/Qwen reasoning models
        if let regex = try? NSRegularExpression(pattern: #"<think>[\s\S]*?</think>"#, options: [.caseInsensitive]) {
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned), withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if cleaned.hasSuffix("```") {
                cleaned = String(cleaned.dropLast(3))
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            return String(cleaned[start...end])
        }
        return cleaned
    }
}
