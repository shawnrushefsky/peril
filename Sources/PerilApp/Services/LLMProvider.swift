import Foundation

public struct LLMConfig: Sendable {
    public let provider: LLMProviderKind
    public let apiKey: String
    public let model: String
    public let customBaseURL: String?
    public let customAuthStyle: CustomAuthHeaderStyle
    public let openAIAuthMode: OpenAIAuthMode
    public let hasRefreshToken: Bool
    public let useBasetenCLI: Bool

    public init(
        provider: LLMProviderKind,
        apiKey: String,
        model: String,
        customBaseURL: String? = nil,
        customAuthStyle: CustomAuthHeaderStyle = .bearer,
        openAIAuthMode: OpenAIAuthMode = .apiKey,
        hasRefreshToken: Bool = false,
        useBasetenCLI: Bool = false
    ) {
        self.provider = provider
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? provider.defaultModel : model
        self.customBaseURL = customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customAuthStyle = customAuthStyle
        self.openAIAuthMode = openAIAuthMode
        self.hasRefreshToken = hasRefreshToken
        self.useBasetenCLI = useBasetenCLI
    }

    public var isConfigured: Bool {
        if provider.isLocal {
            let url = (customBaseURL ?? provider.defaultBaseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !url.isEmpty
        }
        if provider == .custom {
            if useBasetenCLI { return true }
            guard let url = customBaseURL, !url.isEmpty else { return false }
            if url.hasPrefix("http://localhost") || url.hasPrefix("http://127.0.0.1") { return true }
            return !apiKey.isEmpty
        }
        if provider == .openai && openAIAuthMode == .chatGPTOAuth {
            return !apiKey.isEmpty || hasRefreshToken
        }
        return !apiKey.isEmpty
    }

    var usesOllamaCloud: Bool {
        guard provider == .ollama else { return false }
        let modelName = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host = customBaseURL.flatMap { URL(string: $0)?.host?.lowercased() }
        return modelName.hasSuffix(":cloud") || modelName.hasSuffix("-cloud") || host == "ollama.com"
    }

    /// True when the active LLM can accept contestant WAV audio directly in one single multimodal call
    /// (Gemini native inline audio, or Baseten Model APIs audio-capable models like `meta-models/muse-spark-open`).
    public var supportsDirectAudioJudging: Bool {
        guard isConfigured else { return false }
        if provider == .gemini { return true }
        if provider == .custom {
            let isBaseten = useBasetenCLI || (customBaseURL ?? "").lowercased().contains("baseten.co")
            let lowerModel = model.lowercased()
            return isBaseten
                && (lowerModel.contains("muse-spark") || lowerModel.contains("audio") || lowerModel.contains("omni"))
        }
        return false
    }
}

/// Live progress updates emitted while pulling a missing local model in Ollama or LM Studio.
public struct LocalModelDownloadProgress: Sendable, Equatable {
    public let status: String
    public let fraction: Double?
    public let downloadedBytes: Int64?
    public let totalBytes: Int64?

    public init(status: String, fraction: Double? = nil, downloadedBytes: Int64? = nil, totalBytes: Int64? = nil) {
        self.status = status
        self.fraction = fraction
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
    }

    public var formattedDetail: String {
        if let done = downloadedBytes, let total = totalBytes, total > 0 {
            let doneStr = ByteCountFormatter.string(fromByteCount: done, countStyle: .file)
            let totalStr = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            let pct = Int((min(1.0, max(0.0, Double(done) / Double(total))) * 100.0).rounded())
            return "\(status) — \(doneStr) / \(totalStr) (\(pct)%)"
        }
        if let frac = fraction {
            return "\(status) (\(Int((min(1.0, max(0.0, frac)) * 100.0).rounded()))%)"
        }
        return status
    }
}

/// Reads local Baseten Truss CLI credentials from `~/.trussrc` (written by `truss login --browser` / `baseten auth login`).
public struct BasetenTrussCredential: Sendable, Equatable {
    public let profileName: String
    public let apiKey: String
    public let sourcePath: String

    public init(profileName: String, apiKey: String, sourcePath: String) {
        self.profileName = profileName
        self.apiKey = apiKey
        self.sourcePath = sourcePath
    }

    /// Parses an INI-formatted `.trussrc` string, preferring `[baseten]` or any section with `remote_provider = baseten`.
    public static func parseTrussRC(_ raw: String, sourcePath: String = "~/.trussrc") -> BasetenTrussCredential? {
        struct Section {
            let name: String
            var values: [String: String] = [:]
        }
        var sections: [Section] = []
        var currentIndex: Int? = nil

        for rawLine in raw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix(";") { continue }
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                let name = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    sections.append(Section(name: name))
                    currentIndex = sections.count - 1
                }
                continue
            }
            guard let idx = currentIndex, let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var val = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                if val.count >= 2 { val = String(val.dropFirst().dropLast()) }
            }
            if !key.isEmpty && !val.isEmpty {
                sections[idx].values[key] = val
            }
        }

        let candidates = sections.filter {
            !($0.values["api_key"] ?? "").isEmpty
        }
        guard !candidates.isEmpty else { return nil }

        let chosen = candidates.first(where: { $0.name.lowercased() == "baseten" })
            ?? candidates.first(where: { $0.values["remote_provider"]?.lowercased() == "baseten" })
            ?? candidates.first!
        return BasetenTrussCredential(
            profileName: chosen.name,
            apiKey: chosen.values["api_key"] ?? "",
            sourcePath: sourcePath
        )
    }

    public static func detectLocal(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> BasetenTrussCredential? {
        let url = homeDirectory.appendingPathComponent(".trussrc")
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parseTrussRC(content, sourcePath: url.path)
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
            if config.openAIAuthMode == .chatGPTOAuth {
                raw = try await callOpenAIResponsesWithChatGPTOAuth(
                    systemPrompt: systemPrompt,
                    userPrompt: userPrompt,
                    config: config,
                    expectJSON: true,
                    maxTokens: maxTokens
                )
            } else {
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
            }
        case .ollama:
            let base = (config.customBaseURL?.isEmpty == false) ? config.customBaseURL! : (LLMProviderKind.ollama.defaultBaseURL ?? "http://127.0.0.1:11434")
            raw = try await callOllamaNativeChat(
                baseURL: base,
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
            if config.useBasetenCLI {
                raw = try await callBasetenCLI(
                    systemPrompt: systemPrompt,
                    userPrompt: userPrompt,
                    config: config,
                    temperature: temperature,
                    maxTokens: maxTokens,
                    expectJSON: true
                )
            } else {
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
            }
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

    /// Single-shot multimodal audio + JSON completion for Gemini AND Baseten Model APIs (`audio_url`, e.g. `meta-models/muse-spark-open`)!
    /// Eliminates a full STT round-trip by having the multimodal model listen to the WAV audio and judge in ONE request.
    public func completeAudioJSON(
        systemPrompt: String,
        userPrompt: String,
        audioData: Data,
        mimeType: String,
        config: LLMConfig,
        temperature: Double = 0.2,
        maxTokens: Int = 256
    ) async throws -> String {
        guard config.isConfigured else {
            throw LLMError.missingAPIKey(config.provider.displayName)
        }
        if config.provider == .gemini {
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
        if config.provider == .custom && config.supportsDirectAudioJudging {
            if config.useBasetenCLI {
                let raw = try await callBasetenCLIAudio(
                    systemPrompt: systemPrompt,
                    userPrompt: userPrompt,
                    audioData: audioData,
                    mimeType: mimeType,
                    config: config,
                    temperature: temperature,
                    maxTokens: maxTokens,
                    expectJSON: true
                )
                return Self.extractJSON(from: raw)
            }
            let endpoint = try Self.resolveChatCompletionsURL(from: config.customBaseURL ?? "")
            let raw = try await callOpenAICompatibleAudio(
                endpointURL: endpoint,
                authStyle: config.customAuthStyle,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                audioData: audioData,
                mimeType: mimeType,
                config: config,
                temperature: temperature,
                maxTokens: maxTokens,
                expectJSON: true
            )
            return Self.extractJSON(from: raw)
        }
        throw LLMError.invalidResponse("Direct audio judging is not supported for \(config.provider.displayName) (\(config.model)).")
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
            if config.openAIAuthMode == .chatGPTOAuth {
                return try await fetchChatGPTPlanModels(config: config)
            }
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
            if config.useBasetenCLI {
                return try await BasetenCLIService().listModels()
            }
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
                if let slug = m["slug"] as? String {
                    if let vis = m["visibility"] as? String, vis != "list" {
                        return nil
                    }
                    return slug
                }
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

    /// Normalizes a local Ollama / LM Studio base URL to its scheme+host+port root (without `/v1` or `/chat/completions`).
    public static func resolveLocalServerRootURL(from raw: String) throws -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else {
            throw LLMError.invalidResponse("Local server URL is empty.")
        }
        if trimmed.hasSuffix("/v1/chat/completions") {
            trimmed = String(trimmed.dropLast("/v1/chat/completions".count))
        } else if trimmed.hasSuffix("/v1") {
            trimmed = String(trimmed.dropLast("/v1".count))
        }
        if !trimmed.hasPrefix("http://") && !trimmed.hasPrefix("https://") {
            trimmed = "http://\(trimmed)"
        }
        return trimmed
    }

    /// Normalizes an Ollama host URL (e.g. `http://127.0.0.1:11434` or `http://localhost:11434/v1`) into `/api/tags`.
    public static func resolveOllamaTagsURL(from raw: String) throws -> URL {
        let root = try resolveLocalServerRootURL(from: raw)
        guard let url = URL(string: "\(root)/api/tags") else {
            throw LLMError.invalidResponse("Invalid Ollama URL: \(root)")
        }
        return url
    }

    /// Normalizes an Ollama host URL into `POST /api/chat`.
    public static func resolveOllamaChatURL(from raw: String) throws -> URL {
        let root = try resolveLocalServerRootURL(from: raw)
        guard let url = URL(string: "\(root)/api/chat") else {
            throw LLMError.invalidResponse("Invalid Ollama chat URL: \(root)/api/chat")
        }
        return url
    }

    /// Normalizes an Ollama host URL into `POST /api/pull`.
    public static func resolveOllamaPullURL(from raw: String) throws -> URL {
        let root = try resolveLocalServerRootURL(from: raw)
        guard let url = URL(string: "\(root)/api/pull") else {
            throw LLMError.invalidResponse("Invalid Ollama pull URL: \(root)")
        }
        return url
    }

    /// Normalizes an LM Studio host URL into `POST /api/v1/models/download`.
    public static func resolveLMStudioDownloadURL(from raw: String) throws -> URL {
        let root = try resolveLocalServerRootURL(from: raw)
        guard let url = URL(string: "\(root)/api/v1/models/download") else {
            throw LLMError.invalidResponse("Invalid LM Studio download URL: \(root)")
        }
        return url
    }

    /// Normalizes an LM Studio host URL into `GET /api/v1/models/download/status/<jobId>`.
    public static func resolveLMStudioDownloadStatusURL(from raw: String, jobId: String) throws -> URL {
        let root = try resolveLocalServerRootURL(from: raw)
        let encoded = jobId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobId
        guard let url = URL(string: "\(root)/api/v1/models/download/status/\(encoded)") else {
            throw LLMError.invalidResponse("Invalid LM Studio download status URL: \(root)")
        }
        return url
    }

    /// Normalizes an LM Studio host URL into `POST /api/v1/models/load`.
    public static func resolveLMStudioLoadURL(from raw: String) throws -> URL {
        let root = try resolveLocalServerRootURL(from: raw)
        guard let url = URL(string: "\(root)/api/v1/models/load") else {
            throw LLMError.invalidResponse("Invalid LM Studio load URL: \(root)")
        }
        return url
    }

    /// Checks whether a requested local model ID is already installed in Ollama / LM Studio.
    public static func isLocalModelInstalled(_ requested: String, in installed: [String]) -> Bool {
        let clean = requested.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, clean != "local-model" else { return !installed.isEmpty }
        for item in installed {
            let candidate = item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if candidate == clean { return true }
            if !clean.contains(":"), candidate == "\(clean):latest" { return true }
            if clean.hasSuffix(":latest"), String(clean.dropLast(":latest".count)) == candidate { return true }
            // LM Studio often prefixes repo orgs (e.g. `lmstudio-community/qwen3.5-9b` or `qwen/qwen3.5-9b`)
            if let lastSegment = candidate.split(separator: "/").last,
               String(lastSegment) == clean || candidate.contains(clean) {
                return true
            }
        }
        return false
    }

    /// Kicks off and monitors a local model download in Ollama (`POST /api/pull`) or LM Studio
    /// (`POST /api/v1/models/download` + status polling + auto-load, with `lms get` CLI fallback).
    public func pullLocalModel(
        provider: LLMProviderKind,
        baseURL: String,
        model: String,
        onProgress: @escaping @Sendable (LocalModelDownloadProgress) -> Void
    ) async throws {
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else {
            throw LLMError.invalidResponse("Enter a model name to download first.")
        }

        switch provider {
        case .ollama:
            try await pullOllamaModel(baseURL: baseURL, model: cleanModel, onProgress: onProgress)
        case .lmStudio:
            try await pullLMStudioModel(baseURL: baseURL, model: cleanModel, onProgress: onProgress)
        default:
            throw LLMError.invalidResponse("Automatic model downloads apply to local Ollama and LM Studio servers.")
        }
    }

    private func pullOllamaModel(
        baseURL: String,
        model: String,
        onProgress: @escaping @Sendable (LocalModelDownloadProgress) -> Void
    ) async throws {
        let url = try Self.resolveOllamaPullURL(from: baseURL)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": model,
            "stream": true
        ])

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 3600
        let pullSession = URLSession(configuration: cfg)
        defer { pullSession.invalidateAndCancel() }

        onProgress(LocalModelDownloadProgress(status: "Requesting Ollama pull for \(model)..."))
        let (bytes, response) = try await pullSession.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse("No HTTP response from Ollama at \(baseURL).")
        }
        guard (200..<300).contains(http.statusCode) else {
            var errBody = ""
            for try await line in bytes.lines {
                errBody += line
                if errBody.count > 400 { break }
            }
            throw LLMError.httpError(http.statusCode, errBody.isEmpty ? "Ollama pull failed for \(model)" : errBody)
        }

        for try await line in bytes.lines {
            try Task.checkCancellation()
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            if let err = obj["error"] as? String, !err.isEmpty {
                throw LLMError.invalidResponse("Ollama pull error: \(err)")
            }
            let status = (obj["status"] as? String) ?? "Downloading \(model)"
            let completed = (obj["completed"] as? NSNumber)?.int64Value
            let total = (obj["total"] as? NSNumber)?.int64Value
            let fraction: Double?
            if let c = completed, let t = total, t > 0 {
                fraction = min(1.0, max(0.0, Double(c) / Double(t)))
            } else if status.lowercased() == "success" {
                fraction = 1.0
            } else {
                fraction = nil
            }
            onProgress(LocalModelDownloadProgress(
                status: status,
                fraction: fraction,
                downloadedBytes: completed,
                totalBytes: total
            ))
        }
    }

    private func pullLMStudioModel(
        baseURL: String,
        model: String,
        onProgress: @escaping @Sendable (LocalModelDownloadProgress) -> Void
    ) async throws {
        let downloadURL = try Self.resolveLMStudioDownloadURL(from: baseURL)
        var req = URLRequest(url: downloadURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": model])
        req.timeoutInterval = 30

        onProgress(LocalModelDownloadProgress(status: "Requesting LM Studio download for \(model)..."))
        let (data, resp) = try await performLocalAwareRequest(req, provider: .lmStudio, baseURL: baseURL)
        guard let http = resp as? HTTPURLResponse else {
            throw LLMError.invalidResponse("No HTTP response from LM Studio at \(baseURL).")
        }

        // Older LM Studio (<0.4.0) doesn't expose `/api/v1/models/download` — fall back to `lms get` CLI if available!
        if http.statusCode == 404 || http.statusCode == 405 || http.statusCode == 501 {
            if let lmsBin = Self.findLMStudioCLI() {
                try await pullViaLMStudioCLI(lmsPath: lmsBin, model: model, onProgress: onProgress)
                return
            }
            throw LLMError.invalidResponse("This version of LM Studio doesn't expose `/api/v1/models/download` and the `lms` CLI wasn't found. Update LM Studio (0.4+) or download \(model) in LM Studio's Discover tab.")
        }

        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.httpError(http.statusCode, body.isEmpty ? "LM Studio download request failed for \(model)" : body)
        }

        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let initialStatus = (json["status"] as? String)?.lowercased() ?? ""
        let jobId = json["job_id"] as? String

        if initialStatus == "failed" {
            let errMsg = (json["error"] as? String) ?? "LM Studio could not download \(model)."
            throw LLMError.invalidResponse(errMsg)
        }

        if initialStatus != "already_downloaded" && initialStatus != "completed", let jobId, !jobId.isEmpty {
            let statusURL = try Self.resolveLMStudioDownloadStatusURL(from: baseURL, jobId: jobId)
            onProgress(LocalModelDownloadProgress(status: "Downloading \(model) in LM Studio..."))

            while true {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 750_000_000)

                var pollReq = URLRequest(url: statusURL)
                pollReq.httpMethod = "GET"
                pollReq.timeoutInterval = 15
                let (pollData, pollResp) = try await session.data(for: pollReq)
                guard let pollHTTP = pollResp as? HTTPURLResponse, (200..<300).contains(pollHTTP.statusCode),
                      let statusObj = try? JSONSerialization.jsonObject(with: pollData) as? [String: Any] else {
                    continue
                }

                let state = (statusObj["status"] as? String)?.lowercased() ?? "downloading"
                let done = (statusObj["downloaded_bytes"] as? NSNumber)?.int64Value
                let total = (statusObj["total_size_bytes"] as? NSNumber)?.int64Value
                let frac: Double? = (done != nil && total != nil && total! > 0)
                    ? min(1.0, max(0.0, Double(done!) / Double(total!)))
                    : nil

                if state == "completed" || state == "already_downloaded" {
                    onProgress(LocalModelDownloadProgress(status: "Downloaded \(model)", fraction: 1.0, downloadedBytes: done, totalBytes: total))
                    break
                } else if state == "failed" || state == "cancelled" {
                    let msg = (statusObj["error"] as? String) ?? "LM Studio download \(state) for \(model)."
                    throw LLMError.invalidResponse(msg)
                } else {
                    onProgress(LocalModelDownloadProgress(status: "Downloading \(model)", fraction: frac, downloadedBytes: done, totalBytes: total))
                }
            }
        }

        // Best-effort load so LM Studio immediately has the model ready for chat completions
        if let loadURL = try? Self.resolveLMStudioLoadURL(from: baseURL) {
            onProgress(LocalModelDownloadProgress(status: "Loading \(model) in LM Studio...", fraction: 0.98))
            var loadReq = URLRequest(url: loadURL)
            loadReq.httpMethod = "POST"
            loadReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            loadReq.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model])
            loadReq.timeoutInterval = 60
            _ = try? await session.data(for: loadReq)
        }
        onProgress(LocalModelDownloadProgress(status: "\(model) is ready in LM Studio!", fraction: 1.0))
    }

    public static func findLMStudioCLI(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let localLMS = homeDirectory.appendingPathComponent(".lmstudio/bin/lms").path
        if FileManager.default.isExecutableFile(atPath: localLMS) {
            return localLMS
        }
        return BasetenCLIService.findBinary(named: "lms", homeDirectory: homeDirectory)
    }

    private func pullViaLMStudioCLI(
        lmsPath: String,
        model: String,
        onProgress: @escaping @Sendable (LocalModelDownloadProgress) -> Void
    ) async throws {
        onProgress(LocalModelDownloadProgress(status: "Running `lms get \(model)`..."))
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: lmsPath)
        proc.arguments = ["get", model, "--yes"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            let line = chunk.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .last(where: { !$0.isEmpty })
            if let line {
                onProgress(LocalModelDownloadProgress(status: line))
            }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                proc.terminationHandler = { p in
                    pipe.fileHandleForReading.readabilityHandler = nil
                    if p.terminationStatus == 0 {
                        cont.resume()
                    } else {
                        cont.resume(throwing: LLMError.invalidResponse("`lms get \(model)` exited with code \(p.terminationStatus)."))
                    }
                }
                do {
                    try proc.run()
                } catch {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    cont.resume(throwing: error)
                }
            }
        } onCancel: {
            if proc.isRunning { proc.terminate() }
        }
        onProgress(LocalModelDownloadProgress(status: "Downloaded \(model) via LM Studio CLI.", fraction: 1.0))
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

        var payload: [String: Any] = [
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
        if Self.disablesGeminiCacheWrites(model: targetModel) {
            payload["cacheControl"] = ["mode": "OFF"]
        }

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

        APIPricing.recordLLM(data, provider: .gemini, model: targetModel, audioInput: true)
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

    // These stateless requests keep cache reads but opt out of Gemini 4's paid writes.
    // https://aistudio.google.com/docs/caching?generate-content=true#opt-out-cache-writes
    private static func disablesGeminiCacheWrites(model: String) -> Bool {
        let name = model.lowercased()
        return name.hasPrefix("gemini-4-") || name == "gemini-helium"
    }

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

            var payload: [String: Any] = [
                "systemInstruction": [
                    "parts": [["text": systemPrompt]]
                ],
                "contents": [
                    ["role": "user", "parts": userParts]
                ],
                "generationConfig": genConfig
            ]
            if Self.disablesGeminiCacheWrites(model: cleanModel) {
                payload["cacheControl"] = ["mode": "OFF"]
            }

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

        APIPricing.recordLLM(data, provider: .gemini, model: cleanModel, audioInput: audioAttachment != nil)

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
                APIPricing.recordLLM(retryData, provider: .gemini, model: cleanModel, audioInput: audioAttachment != nil)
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

    /// Pre-loads a local Ollama or LM Studio model into GPU memory ahead of gameplay
    /// and pins Ollama weights via `keep_alive: "30m"` so live turns never hit a cold load.
    @discardableResult
    public func warmUpLocalModel(config: LLMConfig) async -> Bool {
        guard config.provider.isLocal, config.isConfigured else { return false }
        let base = (config.customBaseURL?.isEmpty == false)
            ? config.customBaseURL!
            : (config.provider.defaultBaseURL ?? "")
        guard !base.isEmpty else { return false }

        switch config.provider {
        case .ollama:
            guard let chatURL = try? Self.resolveOllamaChatURL(from: base) else { return false }
            let payload: [String: Any] = [
                "model": config.model,
                "messages": [],
                "keep_alive": "30m"
            ]
            var req = URLRequest(url: chatURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            req.timeoutInterval = 45
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode) {
                return true
            }
            return false

        case .lmStudio:
            var targetModel = config.model
            if targetModel.isEmpty || targetModel == "local-model" {
                if let discovered = try? await fetchAvailableModels(config: config),
                   let best = LocalModelRecommender.selectBestInstalled(from: discovered) {
                    targetModel = best
                }
            }
            if let loadURL = try? Self.resolveLMStudioLoadURL(from: base), !targetModel.isEmpty {
                var loadReq = URLRequest(url: loadURL)
                loadReq.httpMethod = "POST"
                loadReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                loadReq.httpBody = try? JSONSerialization.data(withJSONObject: ["model": targetModel])
                loadReq.timeoutInterval = 45
                if let (_, resp) = try? await session.data(for: loadReq),
                   let http = resp as? HTTPURLResponse,
                   (200..<300).contains(http.statusCode) {
                    return true
                }
            }
            // Fallback for older LM Studio builds: 1-token chat ping with thinking disabled
            guard let chatURL = try? Self.resolveChatCompletionsURL(from: base) else { return false }
            let pingPayload: [String: Any] = [
                "model": targetModel,
                "max_tokens": 1,
                "temperature": 0.0,
                "reasoning_effort": "none",
                "chat_template_kwargs": ["enable_thinking": false],
                "messages": [["role": "user", "content": "hi"]]
            ]
            var pingReq = URLRequest(url: chatURL)
            pingReq.httpMethod = "POST"
            pingReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            pingReq.httpBody = try? JSONSerialization.data(withJSONObject: pingPayload)
            pingReq.timeoutInterval = 45
            if let (_, resp) = try? await session.data(for: pingReq),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode) {
                return true
            }
            return false

        default:
            return false
        }
    }

    /// Calls Ollama's native `/api/chat` endpoint directly so we can explicitly pass
    /// `"think": false` (disabling slow Qwen 3/3.5/4 chain-of-thought loops!) and `"keep_alive": "30m"`.
    private func callOllamaNativeChat(
        baseURL: String,
        systemPrompt: String,
        userPrompt: String,
        config: LLMConfig,
        temperature: Double,
        maxTokens: Int,
        expectJSON: Bool
    ) async throws -> String {
        let endpointURL = try Self.resolveOllamaChatURL(from: baseURL)

        func execute(disableThinking: Bool, useJSONFormat: Bool) async throws -> (Data, HTTPURLResponse) {
            var payload: [String: Any] = [
                "model": config.model,
                "stream": false,
                "keep_alive": "30m",
                "options": [
                    "temperature": temperature,
                    "num_predict": maxTokens
                ],
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userPrompt]
                ]
            ]
            if disableThinking {
                payload["think"] = false
            }
            if useJSONFormat {
                payload["format"] = "json"
            }

            var request = URLRequest(url: endpointURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            request.timeoutInterval = maxTokens > 1000 ? 95 : 22

            let (data, response) = try await performLocalAwareRequest(
                request,
                provider: .ollama,
                baseURL: baseURL
            )
            guard let http = response as? HTTPURLResponse else {
                throw LLMError.invalidResponse("No HTTP response from Ollama")
            }
            return (data, http)
        }

        var (data, http) = try await execute(disableThinking: true, useJSONFormat: expectJSON)

        // If Ollama reports model not found, automatically pull it and retry once
        if http.statusCode == 404 {
            let errLower = (String(data: data, encoding: .utf8) ?? "").lowercased()
            if errLower.contains("not found") || errLower.contains("pull") {
                try? await pullLocalModel(provider: .ollama, baseURL: baseURL, model: config.model) { _ in }
                (data, http) = try await execute(disableThinking: true, useJSONFormat: expectJSON)
            }
        }
        // Older Ollama versions (<0.9) may reject `"think": false` with 400; retry cleanly without it
        if http.statusCode == 400 || http.statusCode == 422 {
            (data, http) = try await execute(disableThinking: false, useJSONFormat: expectJSON)
        }
        if expectJSON && (http.statusCode == 400 || http.statusCode == 422) {
            (data, http) = try await execute(disableThinking: false, useJSONFormat: false)
        }

        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.invalidResponse("Non-JSON response from Ollama /api/chat")
        }
        if let err = root["error"] as? String, !err.isEmpty {
            throw LLMError.invalidResponse(err)
        }
        if config.usesOllamaCloud || (root["remote_host"] as? String)?.isEmpty == false {
            APICostTracking.meter?.add(.request(dollars: nil))
        }
        if let message = root["message"] as? [String: Any],
           let content = message["content"] as? String,
           !content.isEmpty {
            return content
        }
        if let responseText = root["response"] as? String, !responseText.isEmpty {
            return responseText
        }
        throw LLMError.invalidResponse("Missing message.content in Ollama /api/chat response")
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
        let isFastLocalTurn = config.provider.isLocal && maxTokens <= 512
        let isLocalQwen = config.provider.isLocal && config.model.lowercased().contains("qwen")
        let effectiveSystemPrompt = (isFastLocalTurn && isLocalQwen && !systemPrompt.contains("/no_think"))
            ? "\(systemPrompt)\n/no_think"
            : systemPrompt

        func execute(withResponseFormat: Bool, withNoThinkHints: Bool) async throws -> (Data, HTTPURLResponse) {
            var payload: [String: Any] = [
                "model": config.model,
                "temperature": temperature,
                "max_tokens": maxTokens,
                "messages": [
                    ["role": "system", "content": effectiveSystemPrompt],
                    ["role": "user", "content": userPrompt]
                ]
            ]
            if withResponseFormat {
                payload["response_format"] = ["type": "json_object"]
            }
            if withNoThinkHints && config.provider.isLocal {
                payload["reasoning_effort"] = "none"
                payload["chat_template_kwargs"] = ["enable_thinking": false]
            }

            var request = URLRequest(url: endpointURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            authStyle.apply(key: config.apiKey, to: &request)
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            // Keep live local turns snappy (22s) while allowing generous time (95s) for 61-clue board generation
            if config.provider.isLocal {
                request.timeoutInterval = maxTokens > 1000 ? 95 : 22
            } else {
                request.timeoutInterval = 45
            }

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

        var (data, http) = try await execute(withResponseFormat: expectJSON, withNoThinkHints: config.provider.isLocal)
        // If Ollama or LM Studio says the requested model isn't downloaded/loaded yet, automatically pull it and retry!
        if config.provider.isLocal && (http.statusCode == 404 || http.statusCode == 400) {
            let errLower = (String(data: data, encoding: .utf8) ?? "").lowercased()
            let missingModel = http.statusCode == 404
                || errLower.contains("not found")
                || errLower.contains("model_not_found")
                || errLower.contains("no models loaded")
            if missingModel {
                let localBase = config.customBaseURL ?? endpointURL.absoluteString
                try? await pullLocalModel(provider: config.provider, baseURL: localBase, model: config.model) { _ in }
                (data, http) = try await execute(withResponseFormat: expectJSON, withNoThinkHints: config.provider.isLocal)
            }
        }
        // Some local/custom endpoints reject `chat_template_kwargs` / `reasoning_effort` or `response_format` with 400/422; auto-retry cleanly!
        if (http.statusCode == 400 || http.statusCode == 422) && config.provider.isLocal {
            (data, http) = try await execute(withResponseFormat: expectJSON, withNoThinkHints: false)
        }
        if expectJSON && (http.statusCode == 400 || http.statusCode == 422) && (config.provider == .custom || config.provider.isLocal) {
            (data, http) = try await execute(withResponseFormat: false, withNoThinkHints: false)
        }

        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        APIPricing.recordLLM(data, provider: config.provider, model: config.model, endpoint: endpointURL)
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

    /// Sends a multimodal audio + text chat completion using Baseten Model APIs' `audio_url` Base64 data URI format
    /// (supported by models like `meta-models/muse-spark-open` on `https://inference.baseten.co/v1`).
    public static func makeAudioURLChatPayload(
        model: String,
        systemPrompt: String,
        userPrompt: String,
        audioData: Data,
        mimeType: String,
        temperature: Double,
        maxTokens: Int,
        includeJSONFormat: Bool
    ) -> [String: Any] {
        let cleanMime = mimeType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "audio/wav" : mimeType
        let dataURI = "data:\(cleanMime);base64,\(audioData.base64EncodedString())"
        var payload: [String: Any] = [
            "model": model,
            "temperature": temperature,
            "max_tokens": maxTokens,
            "messages": [
                ["role": "system", "content": systemPrompt],
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": userPrompt],
                        ["type": "audio_url", "audio_url": ["url": dataURI]]
                    ]
                ]
            ]
        ]
        if includeJSONFormat {
            payload["response_format"] = ["type": "json_object"]
        }
        return payload
    }

    private func callOpenAICompatibleAudio(
        endpointURL: URL,
        authStyle: CustomAuthHeaderStyle,
        systemPrompt: String,
        userPrompt: String,
        audioData: Data,
        mimeType: String,
        config: LLMConfig,
        temperature: Double,
        maxTokens: Int,
        expectJSON: Bool
    ) async throws -> String {
        func execute(withResponseFormat: Bool) async throws -> (Data, HTTPURLResponse) {
            let payload = Self.makeAudioURLChatPayload(
                model: config.model,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                audioData: audioData,
                mimeType: mimeType,
                temperature: temperature,
                maxTokens: maxTokens,
                includeJSONFormat: withResponseFormat
            )
            var request = URLRequest(url: endpointURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            authStyle.apply(key: config.apiKey, to: &request)
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            request.timeoutInterval = 45

            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LLMError.invalidResponse("No HTTP response")
            }
            return (data, http)
        }

        var (data, http) = try await execute(withResponseFormat: expectJSON)
        if expectJSON && (http.statusCode == 400 || http.statusCode == 422) {
            (data, http) = try await execute(withResponseFormat: false)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        APIPricing.recordLLM(data, provider: config.provider, model: config.model, audioInput: true, endpoint: endpointURL)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.invalidResponse("Non-JSON body from audio endpoint")
        }
        if let choices = root["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content
        }
        if let output = root["output"] as? String { return output }
        if let text = root["text"] as? String { return text }
        throw LLMError.invalidResponse("Missing choices/content in audio response")
    }

    // MARK: - Baseten CLI Inference (`baseten model-api predict --file - --output json`)

    private func callBasetenCLI(
        systemPrompt: String,
        userPrompt: String,
        config: LLMConfig,
        temperature: Double,
        maxTokens: Int,
        expectJSON: Bool
    ) async throws -> String {
        let cli = BasetenCLIService()
        func run(includeJSONFormat: Bool) async throws -> Data {
            var payload: [String: Any] = [
                "model": config.model,
                "temperature": temperature,
                "max_tokens": maxTokens,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userPrompt]
                ]
            ]
            if includeJSONFormat {
                payload["response_format"] = ["type": "json_object"]
            }
            let data = try JSONSerialization.data(withJSONObject: payload)
            return try await cli.predictModelAPI(payloadData: data, timeoutSeconds: maxTokens > 1000 ? 110 : 60)
        }

        let responseData: Data
        do {
            responseData = try await run(includeJSONFormat: expectJSON)
        } catch {
            if expectJSON {
                responseData = try await run(includeJSONFormat: false)
            } else {
                throw error
            }
        }
        APICostTracking.meter?.add(.request(dollars: nil))
        return try Self.extractBasetenCLIText(from: responseData)
    }

    private func callBasetenCLIAudio(
        systemPrompt: String,
        userPrompt: String,
        audioData: Data,
        mimeType: String,
        config: LLMConfig,
        temperature: Double,
        maxTokens: Int,
        expectJSON: Bool
    ) async throws -> String {
        let cli = BasetenCLIService()
        func run(includeJSONFormat: Bool) async throws -> Data {
            let payload = Self.makeAudioURLChatPayload(
                model: config.model,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                audioData: audioData,
                mimeType: mimeType,
                temperature: temperature,
                maxTokens: maxTokens,
                includeJSONFormat: includeJSONFormat
            )
            let data = try JSONSerialization.data(withJSONObject: payload)
            return try await cli.predictModelAPI(payloadData: data, timeoutSeconds: 60)
        }

        let responseData: Data
        do {
            responseData = try await run(includeJSONFormat: expectJSON)
        } catch {
            if expectJSON {
                responseData = try await run(includeJSONFormat: false)
            } else {
                throw error
            }
        }
        APICostTracking.meter?.add(.request(dollars: nil))
        return try Self.extractBasetenCLIText(from: responseData)
    }

    public static func extractBasetenCLIText(from data: Data) throws -> String {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let choices = root["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any],
               let content = message["content"] as? String {
                return content
            }
            if let output = root["output"] as? String { return output }
            if let text = root["text"] as? String { return text }
            if let content = root["content"] as? String { return content }
            if let err = root["error"] as? [String: Any], let msg = err["message"] as? String {
                throw LLMError.invalidResponse(msg)
            }
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        throw LLMError.invalidResponse("Empty response from Baseten CLI")
    }

    // MARK: - Sign in with ChatGPT (OpenAI Responses API + Auto-Refreshing OAuth)

    private func resolveChatGPTOAuthToken(config: LLMConfig, forceRefresh: Bool = false) async throws -> String {
        if await ChatGPTOAuthTokenManager.shared.currentSession()?.isSignedIn == true {
            return try await ChatGPTOAuthTokenManager.shared.validAccessToken(forceRefresh: forceRefresh)
        }
        if !forceRefresh && !config.apiKey.isEmpty {
            return config.apiKey
        }
        throw ChatGPTOAuthError.notSignedIn
    }

    private func fetchChatGPTPlanModels(config: LLMConfig) async throws -> [String] {
        func execute(token: String) async throws -> (Data, HTTPURLResponse) {
            var req = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            req.httpMethod = "GET"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.timeoutInterval = 15
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw LLMError.invalidResponse("No HTTP response")
            }
            return (data, http)
        }

        let token = try await resolveChatGPTOAuthToken(config: config, forceRefresh: false)
        var (data, http) = try await execute(token: token)
        if http.statusCode == 401 {
            let refreshed = try await resolveChatGPTOAuthToken(config: config, forceRefresh: true)
            (data, http) = try await execute(token: refreshed)
        }

        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        return Self.parseOpenAIModelsPayload(data: data)
    }

    public static func parseOpenAIModelsPayload(data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        // Sign in with ChatGPT plan catalog schema: { "models": [{ "slug": "...", "visibility": "list" }] }
        if let modelsArr = root["models"] as? [[String: Any]] {
            let listed = modelsArr.compactMap { m -> String? in
                guard let slug = (m["slug"] as? String) ?? (m["id"] as? String) else { return nil }
                if let visibility = m["visibility"] as? String, visibility != "list" {
                    return nil
                }
                return slug
            }
            if !listed.isEmpty {
                return listed
            }
            let fallback = modelsArr.compactMap { ($0["slug"] as? String) ?? ($0["id"] as? String) }
            if !fallback.isEmpty {
                return fallback
            }
        }
        // Standard OpenAI API schema: { "data": [{ "id": "..." }] }
        if let dataArr = root["data"] as? [[String: Any]] {
            return dataArr.compactMap { $0["id"] as? String }.sorted()
        }
        return []
    }

    private func callOpenAIResponsesWithChatGPTOAuth(
        systemPrompt: String,
        userPrompt: String,
        config: LLMConfig,
        expectJSON: Bool,
        maxTokens: Int
    ) async throws -> String {
        let url = URL(string: "https://api.openai.com/v1/responses")!

        func execute(token: String, includeJSONFormat: Bool) async throws -> (Data, HTTPURLResponse) {
            var payload: [String: Any] = [
                "model": config.model,
                "instructions": systemPrompt,
                "input": [
                    [
                        "role": "user",
                        "content": [
                            ["type": "input_text", "text": userPrompt]
                        ]
                    ]
                ],
                "store": false,
                "stream": true
            ]
            if includeJSONFormat {
                payload["text"] = ["format": ["type": "json_object"]]
            }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            request.timeoutInterval = maxTokens > 1000 ? 95 : 45

            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LLMError.invalidResponse("No HTTP response")
            }
            return (data, http)
        }

        var token = try await resolveChatGPTOAuthToken(config: config, forceRefresh: false)
        var (data, http) = try await execute(token: token, includeJSONFormat: expectJSON)

        // Auto-refresh expired OAuth token on 401 and retry once seamlessly!
        if http.statusCode == 401 {
            token = try await resolveChatGPTOAuthToken(config: config, forceRefresh: true)
            (data, http) = try await execute(token: token, includeJSONFormat: expectJSON)
        }

        // If a specific ChatGPT plan model rejects `text.format = json_object`, retry with prompt-enforced JSON.
        if expectJSON && (http.statusCode == 400 || http.statusCode == 422) {
            (data, http) = try await execute(token: token, includeJSONFormat: false)
        }

        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            if body.contains("subscription_sharing_usage_limit_exceeded") {
                throw LLMError.invalidResponse("ChatGPT plan third-party app usage limit reached. Adjust your weekly app cap in ChatGPT Settings or switch to an API key.")
            }
            throw LLMError.httpError(http.statusCode, body)
        }

        APICostTracking.meter?.add(.chatGPTPlan)

        // Responses API returns SSE (`text/event-stream`) when `stream: true`, or plain JSON if non-streaming.
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let rawText = String(data: data, encoding: .utf8) ?? ""
        if contentType.contains("event-stream") || rawText.contains("\ndata:") || rawText.hasPrefix("data:") || rawText.hasPrefix("event:") {
            return try Self.parseResponsesSSE(from: rawText)
        }
        return try Self.parseResponsesJSON(data: data)
    }

    /// Parses OpenAI Responses API Server-Sent Events (`stream: true`) into the complete assistant output text.
    public static func parseResponsesSSE(from rawSSE: String) throws -> String {
        var accumulatedDelta = ""
        var doneText: String?
        var completedFallbackText: String?

        let normalized = rawSSE.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalized.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }
            let payloadStr = trimmed.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
            if payloadStr.isEmpty || payloadStr == "[DONE]" { continue }

            guard let data = payloadStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            let eventType = obj["type"] as? String ?? ""

            if eventType == "response.failed" || eventType == "error" {
                let errObj = (obj["error"] as? [String: Any])
                    ?? ((obj["response"] as? [String: Any])?["error"] as? [String: Any])
                let code = errObj?["code"] as? String ?? ""
                let msg = errObj?["message"] as? String ?? "Responses stream failed"
                if code == "subscription_sharing_usage_limit_exceeded" || msg.contains("subscription_sharing_usage_limit_exceeded") {
                    throw LLMError.invalidResponse("ChatGPT plan third-party app usage limit reached. Adjust your weekly app cap in ChatGPT Settings or switch to an API key.")
                }
                throw LLMError.invalidResponse(msg)
            }

            if eventType == "response.output_text.delta", let delta = obj["delta"] as? String {
                accumulatedDelta += delta
            } else if eventType == "response.output_text.done", let text = obj["text"] as? String, !text.isEmpty {
                doneText = text
            } else if eventType == "response.completed", let respObj = obj["response"] as? [String: Any] {
                if let extracted = extractTextFromResponseObject(respObj), !extracted.isEmpty {
                    completedFallbackText = extracted
                }
            } else if eventType.isEmpty, let delta = obj["delta"] as? String {
                accumulatedDelta += delta
            }
        }

        if let done = doneText, !done.isEmpty {
            return done
        }
        if !accumulatedDelta.isEmpty {
            return accumulatedDelta
        }
        if let completed = completedFallbackText, !completed.isEmpty {
            return completed
        }
        throw LLMError.invalidResponse("Empty Responses API SSE stream")
    }

    public static func parseResponsesJSON(data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.invalidResponse("Non-JSON response from OpenAI Responses API")
        }
        if let err = root["error"] as? [String: Any], let msg = err["message"] as? String {
            throw LLMError.invalidResponse(msg)
        }
        if let text = extractTextFromResponseObject(root), !text.isEmpty {
            return text
        }
        throw LLMError.invalidResponse("Missing output text in OpenAI Responses API payload")
    }

    private static func extractTextFromResponseObject(_ root: [String: Any]) -> String? {
        if let outputText = root["output_text"] as? String, !outputText.isEmpty {
            return outputText
        }
        if let output = root["output"] as? [[String: Any]] {
            var chunks: [String] = []
            for item in output {
                if let content = item["content"] as? [[String: Any]] {
                    for part in content {
                        if let text = part["text"] as? String {
                            chunks.append(text)
                        }
                    }
                }
            }
            let joined = chunks.joined()
            if !joined.isEmpty { return joined }
        }
        return nil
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

        APIPricing.recordLLM(data, provider: .anthropic, model: config.model)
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
