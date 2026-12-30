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
                config: LLMConfig(provider: .gemini, apiKey: "test", model: "gemini-helium")
            )
        }

        XCTAssertEqual(content, "{}")
        XCTAssertEqual(meter.snapshot.pricedRequests, 2)
        XCTAssertEqual(meter.snapshot.dollars, 0.003915, accuracy: 0.00000001)
    }

    func testCachedSpeechDoesNotAddAnotherCharge() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SpeechCostFixture.self]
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
        let first = Self.attempts.withLock {
            Self.sentFirstResponse.toggle()
            return Self.sentFirstResponse
        }
        let json: [String: Any] = [
            "modelVersion": "gemini-helium",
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

    override func stopLoading() {}
}

private final class SpeechCostFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.elevenlabs.io"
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
        client?.urlProtocol(self, didLoad: Data([1, 2, 3]))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
