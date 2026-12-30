import Foundation
import XCTest
@testable import PerilApp

final class APICostTests: XCTestCase {
    func testOpenAIPricesCachedTextAndGeneratedAudio() throws {
        let response: [String: Any] = [
            "usage": [
                "prompt_tokens": 200,
                "completion_tokens": 130,
                "prompt_tokens_details": ["cached_tokens": 50, "audio_tokens": 0],
                "completion_tokens_details": ["audio_tokens": 100]
            ]
        ]
        let estimate = try XCTUnwrap(APIPricing.tokenCost(
            response, provider: .openai, model: "gpt-audio-1.5", audioOutput: true
        ))
        XCTAssertEqual(estimate, 0.0072, accuracy: 0.00000001)
        XCTAssertNil(APIPricing.tokenCost(response, provider: .openai, model: "unlisted-model"))
        XCTAssertNil(APIPricing.tokenCost(
            ["usage": ["prompt_tokens": 200, "completion_tokens": 130]],
            provider: .openai, model: "gpt-audio-1.5", audioOutput: true
        ))
    }

    func testOpenAIPricesCacheWritesByRetention() throws {
        let response: [String: Any] = [
            "usage": [
                "prompt_tokens": 4000,
                "completion_tokens": 500,
                "prompt_tokens_details": [
                    "cached_tokens": 1000,
                    "cache_write_tokens": 2000,
                    "cache_write_tokens_details": ["ttl_30m_tokens": 1500, "ttl_12h_tokens": 500]
                ]
            ]
        ]
        let estimate = try XCTUnwrap(APIPricing.tokenCost(
            response, provider: .openai, model: "gpt-6.3-astra"
        ))
        XCTAssertEqual(estimate, 0.0534, accuracy: 0.00000001)
    }

    func testClaudePricesCacheWritesAndReads() throws {
        let response: [String: Any] = [
            "usage": [
                "input_tokens": 1000,
                "output_tokens": 500,
                "cache_read_input_tokens": 2000,
                "cache_creation_input_tokens": 1000,
                "cache_creation": ["ephemeral_1h_input_tokens": 250]
            ]
        ]
        let estimate = try XCTUnwrap(APIPricing.tokenCost(
            response, provider: .anthropic, model: "claude-sonnet-5-6"
        ))
        XCTAssertEqual(estimate, 0.010075, accuracy: 0.00000001)
    }

    func testGeminiRetryIncludesUsageFromBothResponses() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GeminiCostFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = LLMClient(session: session)
        let meter = APICostTracking.Meter(activity: .board)
        let content = try await APICostTracking.$meter.withValue(meter) {
            try await client.completeJSON(
                systemPrompt: "Fixture",
                userPrompt: "Fixture",
                config: LLMConfig(provider: .gemini, apiKey: "test", model: "gemini-4-carbon")
            )
        }

        XCTAssertEqual(content, "{}")
        XCTAssertEqual(meter.snapshot.pricedRequests, 2)
        XCTAssertEqual(meter.snapshot.dollars, 0.01044, accuracy: 0.00000001)
    }

    func testCachedSpeechDoesNotAddAnotherCharge() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CostServiceFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let speech = ElevenLabsService(session: session)
        let voice = TTSConfig(
            apiKey: "test", voiceId: "fixture", modelId: "eleven_flash_v2_5",
            stability: 0.5, similarityBoost: 0.5, style: 0, cacheDirectory: directory
        )
        let meter = APICostTracking.Meter(activity: .voice)
        try await APICostTracking.$meter.withValue(meter) {
            let fresh = try await speech.synthesize(text: "Test", config: voice)
            let cached = try await speech.synthesize(text: "Test", config: voice)
            XCTAssertEqual(fresh, cached)
        }
        XCTAssertEqual(meter.snapshot.pricedRequests, 1)
        XCTAssertEqual(meter.snapshot.dollars, 0.00016, accuracy: 0.00000001)
    }

    func testRemoteKokoroIsUnpricedButCacheHitsAreFree() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CostServiceFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let speech = ElevenLabsService(session: session)
        let voice = TTSConfig(
            provider: .kokoro, apiKey: "", voiceId: "fixture", modelId: "kokoro",
            stability: 0.5, similarityBoost: 0.5, style: 0, baseURL: "https://kokoro.example",
            cacheDirectory: directory
        )
        let meter = APICostTracking.Meter(activity: .voice)
        try await APICostTracking.$meter.withValue(meter) {
            _ = try await speech.synthesize(text: "Test", config: voice)
            _ = try await speech.synthesize(text: "Test", config: voice)
        }
        XCTAssertEqual(meter.snapshot.unpricedRequests, 1)
        XCTAssertEqual(meter.snapshot.pricedRequests, 0)
    }

    @MainActor
    func testStandaloneCloudTranscriptionAppearsInHistory() async throws {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [CostServiceFixture.self]
        let session = URLSession(configuration: sessionConfig)
        defer { session.invalidateAndCancel() }
        let config = STTConfig(
            preferredProvider: .custom, geminiAPIKey: "", geminiModel: "", openAIAPIKey: "",
            elevenLabsAPIKey: "", customSTTEndpointURL: "https://stt.example",
            customSTTAPIKey: "fixture"
        )
        let title = "Board prompt transcription \(UUID())"
        let result = try await STTService(session: session).transcribe(
            audioData: Data([1, 2, 3]), mimeType: "audio/wav", config: config, costTitle: title
        )
        XCTAssertEqual(result, "Fixture")
        let latest = APICostHistory.shared.activities[.transcription]?.recent.first
        XCTAssertEqual(latest?.title, title)
        XCTAssertEqual(latest?.cost.unpricedRequests, 1)
    }

    @MainActor
    func testCachedStudioPackKeepsLastGenerationCost() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for spec in StudioAudioGenerator.studioPackSpecs {
            try Data([1]).write(to: StudioAudioGenerator.cachedFileURL(for: spec.cue, in: directory))
        }
        let last = APICostHistory.shared.activities[.studio]?.recent.first?.id
        let generated = try await StudioAudioGenerator().generateMissingStudioPack(
            apiKey: "", outputDirectory: directory, onProgress: { _, _, _ in }
        )
        XCTAssertEqual(generated, 0)
        XCTAssertEqual(APICostHistory.shared.activities[.studio]?.recent.first?.id, last)
    }

    func testOllamaCloudCompletionIsUnpriced() async throws {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [CostServiceFixture.self]
        let session = URLSession(configuration: sessionConfig)
        defer { session.invalidateAndCancel() }
        let client = LLMClient(session: session)
        let meter = APICostTracking.Meter(activity: .judging)
        try await APICostTracking.$meter.withValue(meter) {
            for model in ["gemma4:cloud", "gemma4:local"] {
                let result = try await client.completeJSON(
                    systemPrompt: "Fixture", userPrompt: "Fixture",
                    config: LLMConfig(provider: .ollama, apiKey: "", model: model, customBaseURL: "http://localhost:43198")
                )
                XCTAssertEqual(result, "{}")
            }
        }
        XCTAssertEqual(meter.snapshot.unpricedRequests, 1)
    }

    @MainActor
    func testHistoryPersistsTotalsAndKeepsRecentEntriesBounded() throws {
        let suite = "PerilAPICostTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = APICostHistory(defaults: defaults)
        for index in 0..<17 {
            history.record(APICostEntry(title: "Board \(index)", cost: .request(dollars: 0.01)), activity: .board)
        }
        history.record(APICostEntry(title: "Custom board", cost: .request(dollars: nil)), activity: .board)

        let reloaded = try XCTUnwrap(APICostHistory(defaults: defaults).activities[.board])
        XCTAssertEqual(reloaded.recent.count, 15)
        XCTAssertEqual(reloaded.recent.first?.title, "Custom board")
        XCTAssertEqual(reloaded.recent.first?.cost.label, "Cost unavailable")
        XCTAssertEqual(reloaded.total.dollars, 0.17, accuracy: 0.00000001)
        XCTAssertEqual(reloaded.total.unpricedRequests, 1)
        XCTAssertEqual(APICost().label, "Free ($0 API cost)")
    }
}

private final class GeminiCostFixture: URLProtocol {
    private static let attempts = NSLock()
    private static var sentFirstResponse = false

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "generativelanguage.googleapis.com"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let body = requestBody(),
              let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let cacheControl = payload["cacheControl"] as? [String: String],
              cacheControl["mode"] == "OFF" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let first = Self.attempts.withLock {
            Self.sentFirstResponse.toggle()
            return Self.sentFirstResponse
        }
        let json: [String: Any] = [
            "modelVersion": "gemini-4-carbon",
            "usageMetadata": [
                "promptTokenCount": 1000, "cachedContentTokenCount": 100,
                "candidatesTokenCount": 20, "thoughtsTokenCount": 60
            ],
            "candidates": [
                ["finishReason": first ? "MAX_TOKENS" : "STOP", "content": ["parts": [["text": "{}"]]]]
            ]
        ]
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
              ),
              let data = try? JSONSerialization.data(withJSONObject: json) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func requestBody() -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count == 0 { return data }
            if count < 0 { return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    override func stopLoading() {}
}

private final class CostServiceFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url else { return false }
        return ["api.elevenlabs.io", "kokoro.example", "stt.example"].contains(url.host ?? "")
            || url.port == 43198
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "audio/mpeg"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let data: Data
        switch url.host {
        case "stt.example": data = Data(#"{"text":"Fixture"}"#.utf8)
        case "localhost": data = Data(#"{"message":{"content":"{}"}}"#.utf8)
        default: data = Data([1, 2, 3])
        }
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
