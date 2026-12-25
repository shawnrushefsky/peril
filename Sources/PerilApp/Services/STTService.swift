import Foundation
import Speech

public struct STTConfig: Sendable {
    public let preferredProvider: STTProviderKind
    public let geminiAPIKey: String
    public let geminiModel: String
    public let openAIAPIKey: String
    public let openAISTTModel: String
    public let elevenLabsAPIKey: String
    public let elevenLabsSTTModel: String
    public let customSTTEndpointURL: String
    public let customSTTAPIKey: String
    public let customSTTModel: String
    public let customSTTAuthStyle: CustomAuthHeaderStyle

    public init(
        preferredProvider: STTProviderKind,
        geminiAPIKey: String,
        geminiModel: String,
        openAIAPIKey: String,
        elevenLabsAPIKey: String,
        openAISTTModel: String = "gpt-transcribe",
        elevenLabsSTTModel: String = "scribe_v2",
        customSTTEndpointURL: String = "",
        customSTTAPIKey: String = "",
        customSTTModel: String = "whisper-large-v3-turbo",
        customSTTAuthStyle: CustomAuthHeaderStyle = .bearer
    ) {
        self.preferredProvider = preferredProvider
        self.geminiAPIKey = geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.geminiModel = geminiModel
        self.openAIAPIKey = openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.openAISTTModel = openAISTTModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "gpt-transcribe" : openAISTTModel
        self.elevenLabsAPIKey = elevenLabsAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.elevenLabsSTTModel = elevenLabsSTTModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "scribe_v2" : elevenLabsSTTModel
        self.customSTTEndpointURL = customSTTEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customSTTAPIKey = customSTTAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customSTTModel = customSTTModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "whisper-large-v3-turbo" : customSTTModel
        self.customSTTAuthStyle = customSTTAuthStyle
    }
}

public enum STTError: LocalizedError {
    case noProviderAvailable
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .noProviderAvailable: return "No speech-to-text provider is configured or authorized."
        case .failed(let msg): return "Transcription failed: \(msg)"
        }
    }
}

public final class STTService: Sendable {
    private let llmClient: LLMClient
    private let session: URLSession

    public init(llmClient: LLMClient = LLMClient(), session: URLSession = LLMClient.makeLowLatencySession()) {
        self.llmClient = llmClient
        self.session = session
    }

    public func transcribe(
        audioData: Data,
        mimeType: String,
        hintPhrases: [String] = [],
        config: STTConfig
    ) async throws -> String {
        let resolved = resolveProvider(config: config)
        do {
            switch resolved {
            case .custom:
                return try await transcribeWithOpenAICompatible(
                    endpointURL: try Self.resolveTranscriptionURL(from: config.customSTTEndpointURL),
                    authStyle: config.customSTTAuthStyle,
                    apiKey: config.customSTTAPIKey,
                    model: config.customSTTModel,
                    audioData: audioData,
                    mimeType: mimeType,
                    hintPhrases: hintPhrases
                )
            case .openai:
                return try await transcribeWithOpenAICompatible(
                    endpointURL: URL(string: "https://api.openai.com/v1/audio/transcriptions")!,
                    authStyle: .bearer,
                    apiKey: config.openAIAPIKey,
                    model: config.openAISTTModel,
                    audioData: audioData,
                    mimeType: mimeType,
                    hintPhrases: hintPhrases
                )
            case .gemini:
                return try await llmClient.transcribeWithGemini(
                    audioData: audioData,
                    mimeType: mimeType,
                    hintPhrases: hintPhrases,
                    apiKey: config.geminiAPIKey,
                    model: config.geminiModel
                )
            case .elevenLabs:
                return try await transcribeWithElevenLabs(
                    audioData: audioData,
                    mimeType: mimeType,
                    modelId: config.elevenLabsSTTModel,
                    apiKey: config.elevenLabsAPIKey
                )
            case .appleSpeech, .auto:
                return try await transcribeWithAppleSpeech(audioData: audioData, mimeType: mimeType, hintPhrases: hintPhrases)
            }
        } catch {
            if resolved != .appleSpeech {
                if let local = try? await transcribeWithAppleSpeech(audioData: audioData, mimeType: mimeType, hintPhrases: hintPhrases), !local.isEmpty {
                    return local
                }
            }
            throw error
        }
    }

    private func resolveProvider(config: STTConfig) -> STTProviderKind {
        if config.preferredProvider != .auto {
            return config.preferredProvider
        }
        if !config.customSTTEndpointURL.isEmpty { return .custom }
        if !config.openAIAPIKey.isEmpty { return .openai }
        if !config.geminiAPIKey.isEmpty { return .gemini }
        if !config.elevenLabsAPIKey.isEmpty { return .elevenLabs }
        return .appleSpeech
    }

    public static func resolveTranscriptionURL(from raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { throw STTError.noProviderAvailable }
        let finalStr: String
        if trimmed.hasSuffix("/audio/transcriptions") || trimmed.hasSuffix("/predict") || trimmed.hasSuffix("/sync") {
            finalStr = trimmed
        } else if trimmed.hasSuffix("/v1") {
            finalStr = "\(trimmed)/audio/transcriptions"
        } else {
            finalStr = "\(trimmed)/v1/audio/transcriptions"
        }
        guard let url = URL(string: finalStr) else {
            throw STTError.failed("Invalid custom STT URL: \(finalStr)")
        }
        return url
    }

    // MARK: - OpenAI / Baseten / Groq Whisper-Compatible Transcriptions

    private func transcribeWithOpenAICompatible(
        endpointURL: URL,
        authStyle: CustomAuthHeaderStyle,
        apiKey: String,
        model: String,
        audioData: Data,
        mimeType: String,
        hintPhrases: [String]
    ) async throws -> String {
        let boundary = "Boundary-\(UUID().uuidString)"
        let ext = Self.fileExtension(for: mimeType)

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("model", model)
        appendField("language", "en")
        if !hintPhrases.isEmpty {
            let cleanHints = hintPhrases
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(20)
                .joined(separator: ", ")
            appendField("prompt", cleanHints)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"speech.\(ext)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        authStyle.apply(key: apiKey, to: &request)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 18

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown STT error"
            throw STTError.failed(msg)
        }
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let text = root["text"] as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let output = root["output"] as? String { return output.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let transcript = root["transcript"] as? String { return transcript.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        throw STTError.failed("Unrecognized STT JSON response.")
    }

    // MARK: - ElevenLabs Scribe STT

    private func transcribeWithElevenLabs(
        audioData: Data,
        mimeType: String,
        modelId: String,
        apiKey: String
    ) async throws -> String {
        guard !apiKey.isEmpty else { throw STTError.noProviderAvailable }
        let url = URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!
        let boundary = "Boundary-\(UUID().uuidString)"
        let ext = Self.fileExtension(for: mimeType)

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"model_id\"\r\n\r\n".data(using: .utf8)!)
        body.append("\(modelId)\r\n".data(using: .utf8)!)

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"language_code\"\r\n\r\n".data(using: .utf8)!)
        body.append("eng\r\n".data(using: .utf8)!)

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"speech.\(ext)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 18

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown ElevenLabs STT error"
            throw STTError.failed(msg)
        }
        struct Resp: Codable { let text: String }
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        return decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Apple On-Device Speech Framework Fallback & Live Preview

    /// Proactively requests macOS Speech Recognition permission at app launch (only if `.notDetermined`)
    /// so contestants are never interrupted by a system privacy prompt mid-game.
    public static func requestSpeechPermissionOnLaunchIfNeeded() {
        guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else { return }
        SFSpeechRecognizer.requestAuthorization { _ in }
    }

    /// Fast, $0 local on-device transcription on the Mac used to stream live interim captions
    /// back to iOS Safari phones & the TV while a contestant is still speaking.
    public func transcribeOnDevicePreview(
        audioData: Data,
        mimeType: String,
        hintPhrases: [String] = []
    ) async -> String? {
        guard !audioData.isEmpty else { return nil }
        let text = try? await transcribeWithAppleSpeech(
            audioData: audioData,
            mimeType: mimeType,
            hintPhrases: hintPhrases
        )
        let clean = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return clean.isEmpty ? nil : clean
    }

    private func transcribeWithAppleSpeech(
        audioData: Data,
        mimeType: String,
        hintPhrases: [String] = []
    ) async throws -> String {
        let currentStatus = SFSpeechRecognizer.authorizationStatus()
        let authStatus: SFSpeechRecognizerAuthorizationStatus
        if currentStatus == .notDetermined {
            authStatus = await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { status in
                    cont.resume(returning: status)
                }
            }
        } else {
            authStatus = currentStatus
        }
        guard authStatus == .authorized else {
            throw STTError.failed("Apple Speech recognition not authorized in System Settings > Privacy.")
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.isAvailable else {
            throw STTError.failed("Apple Speech recognizer unavailable.")
        }

        let ext = Self.fileExtension(for: mimeType)
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("peril-stt-\(UUID().uuidString).\(ext)")
        try audioData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let request = SFSpeechURLRecognitionRequest(url: tempURL)
        request.shouldReportPartialResults = false
        request.taskHint = .search
        let cleanedHints = hintPhrases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanedHints.isEmpty {
            request.contextualStrings = Array(cleanedHints.prefix(40))
        }

        return try await withCheckedThrowingContinuation { cont in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let error = error {
                    resumed = true
                    cont.resume(throwing: STTError.failed(error.localizedDescription))
                } else if let result = result, result.isFinal {
                    resumed = true
                    let candidates = result.transcriptions.prefix(6).map {
                        $0.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    let chosen = Self.pickBestCandidate(candidates, hintPhrases: cleanedHints)
                        ?? result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    cont.resume(returning: chosen)
                }
            }
        }
    }

    /// Selects the highest-ranked acoustic hypothesis that matches an expected proper-noun hint
    /// (preventing common English words like "talking" from beating a lower-frequency proper noun like "Toto"
    /// when both are in the recognizer's top acoustic N-best list).
    public static func pickBestCandidate(_ candidates: [String], hintPhrases: [String]) -> String? {
        guard !candidates.isEmpty else { return nil }
        let genericPrefixes: Set<String> = ["what is", "who is", "where is", "what are", "who are", "same category"]
        let substantiveHints = hintPhrases
            .map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 && !genericPrefixes.contains($0) }

        if !substantiveHints.isEmpty {
            for candidate in candidates {
                let lower = candidate.lowercased()
                if substantiveHints.contains(where: { hint in
                    lower.range(of: "\\b\(NSRegularExpression.escapedPattern(for: hint))\\b", options: .regularExpression) != nil
                }) {
                    return candidate
                }
            }
        }
        return candidates.first
    }

    private static func fileExtension(for mimeType: String) -> String {
        let lower = mimeType.lowercased()
        if lower.contains("wav") { return "wav" }
        if lower.contains("mp4") || lower.contains("m4a") { return "m4a" }
        if lower.contains("webm") { return "webm" }
        if lower.contains("ogg") { return "ogg" }
        return "wav"
    }
}
