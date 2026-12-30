import Foundation

public struct StudioAudioSpec: Sendable {
    public let cue: SoundCue
    public let displayName: String
    public let isMusic: Bool
    public let durationSeconds: Double
    public let loop: Bool
    public let prompt: String
}

/// Generates broadcast-grade Jeopardy-homage studio sound effects & music using
/// ElevenLabs Sound Generation (`/v1/sound-generation`) and Music (`/v1/music`) APIs,
/// caching every MP3 permanently in `~/Library/Application Support/Peril/Sounds/<cue>.mp3`
/// so cues are generated lazily once and replayed instantaneously forever.
public final class StudioAudioGenerator: Sendable {
    private let session: URLSession

    public init(session: URLSession = LLMClient.makeLowLatencySession()) {
        self.session = session
    }

    public static let studioPackSpecs: [StudioAudioSpec] = [
        StudioAudioSpec(
            cue: .boardFill,
            displayName: "Board Fill Cascade",
            isMusic: false,
            durationSeconds: 1.8,
            loop: false,
            prompt: "Classic 1990s primetime television trivia quiz show electronic board fill sound effect, rapid rhythmic shimmering laser-like synth bleeps and chimes cascading across tiles into a bright broadcast sparkle, clean studio acoustics, no speech"
        ),
        StudioAudioSpec(
            cue: .dailyDouble,
            displayName: "Daily Double Reveal",
            isMusic: false,
            durationSeconds: 2.4,
            loop: false,
            prompt: "Classic television trivia game show bonus reveal sound effect, rapid staccato ascending electronic sci-fi laser chirps building excitement into a bright studio chime, followed by warm live studio audience applause, crisp broadcast mix, no speech"
        ),
        StudioAudioSpec(
            cue: .timesUp,
            displayName: "Time's Up Triple Beep",
            isMusic: false,
            durationSeconds: 1.1,
            loop: false,
            prompt: "Classic TV trivia quiz show time's up buzzer sound effect, three rapid crisp mid-low electronic beeps in quick succession beep-beep-beep, clean broadcast studio audio, no speech"
        ),
        StudioAudioSpec(
            cue: .buzzIn,
            displayName: "Contestant Buzz-In",
            isMusic: false,
            durationSeconds: 0.6,
            loop: false,
            prompt: "Crisp television quiz show contestant podium buzzer ring-in chime, clean bright electronic studio ding, no speech"
        ),
        StudioAudioSpec(
            cue: .buzzOpen,
            displayName: "Buzzers Open Tick",
            isMusic: false,
            durationSeconds: 0.5,
            loop: false,
            prompt: "Subtle crisp high studio electronic unlock tick cue for a television quiz show, minimal clean broadcast sound, no speech"
        ),
        StudioAudioSpec(
            cue: .correct,
            displayName: "Correct Answer Chime",
            isMusic: false,
            durationSeconds: 0.9,
            loop: false,
            prompt: "Bright classy television quiz show correct answer bell chime, warm glockenspiel and soft brass sparkle, crisp broadcast mix, no speech"
        ),
        StudioAudioSpec(
            cue: .incorrect,
            displayName: "Wrong Answer Tone",
            isMusic: false,
            durationSeconds: 0.8,
            loop: false,
            prompt: "Polite short television quiz show wrong answer tone, soft low electronic wooden buzz, gentle not harsh, clean studio audio, no speech"
        ),
        StudioAudioSpec(
            cue: .applause,
            displayName: "Studio Audience Applause",
            isMusic: false,
            durationSeconds: 3.0,
            loop: false,
            prompt: "Warm enthusiastic television studio live audience applause and light cheering for a primetime quiz show, clean broadcast microphones, no speech"
        ),
        StudioAudioSpec(
            cue: .gameWin,
            displayName: "Champion Fanfare",
            isMusic: false,
            durationSeconds: 4.0,
            loop: false,
            prompt: "Triumphant primetime television quiz show champion fanfare with crisp jazz-orchestra brass hits, sparkling chimes, and enthusiastic studio audience applause, purely instrumental, no speech"
        ),
        StudioAudioSpec(
            cue: .lobbyTheme,
            displayName: "Show Theme (Lobby Music)",
            isMusic: true,
            durationSeconds: 30.0,
            loop: true,
            prompt: "Classy upbeat primetime television trivia game show opening theme music, polished jazz-fusion studio orchestra with punchy bright brass hits, groovy walking electric bass, sparkling vibraphone, crisp brushed drums, seamless broadcast feel, purely instrumental, no vocals"
        ),
        StudioAudioSpec(
            cue: .finalThink,
            displayName: "Final Peril 30s Think Music",
            isMusic: true,
            durationSeconds: 30.0,
            loop: true,
            prompt: "Classic playful 30-second television trivia quiz show final countdown thinking music, steady rhythmic clockwork woodblock tick-tock pulse at 120 BPM, charming pizzicato strings, warm clarinet and xylophone melody building light tension with a classic final brass cadence, purely instrumental, no vocals"
        )
    ]

    public static func spec(for cue: SoundCue) -> StudioAudioSpec? {
        studioPackSpecs.first { $0.cue == cue }
    }

    public static func cachedFileURL(for cue: SoundCue, in directory: URL) -> URL {
        directory.appendingPathComponent("\(cue.rawValue).mp3")
    }

    public static func hasCachedCustomAudio(for cue: SoundCue, in directory: URL) -> Bool {
        for ext in ["mp3", "wav", "m4a", "aiff"] {
            let url = directory.appendingPathComponent("\(cue.rawValue).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                return true
            }
        }
        return false
    }

    public static func removeCustomAudio(for cue: SoundCue, in directory: URL) {
        for ext in ["mp3", "wav", "m4a", "aiff"] {
            let url = directory.appendingPathComponent("\(cue.rawValue).\(ext)")
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Generates a single sound effect or music track and caches it permanently as `<cue>.mp3`.
    @discardableResult
    public func generateCue(
        _ cue: SoundCue,
        apiKey: String,
        outputDirectory: URL,
        overwrite: Bool = false
    ) async throws -> URL {
        return try await APICostTracking.track(
            .studio, title: Self.spec(for: cue)?.displayName ?? "Studio cue", recordFree: false
        ) {
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { throw LLMError.missingAPIKey("ElevenLabs") }
            guard let spec = Self.spec(for: cue) else {
                throw LLMError.invalidResponse("Unsupported sound cue: \(cue.rawValue)")
            }

            let outURL = Self.cachedFileURL(for: cue, in: outputDirectory)
            if !overwrite && FileManager.default.fileExists(atPath: outURL.path) {
                return outURL
            }

            let audioData: Data
            if spec.isMusic {
                // Try ElevenLabs Music API (`/v1/music`) first; if plan lacks Music API access, gracefully fall back to looping Sound Generation!
                do {
                    audioData = try await callMusicAPI(prompt: spec.prompt, lengthMs: Int(spec.durationSeconds * 1000), apiKey: key)
                } catch {
                    audioData = try await callSoundGenerationAPI(
                        prompt: spec.prompt,
                        durationSeconds: min(22.0, spec.durationSeconds),
                        loop: true,
                        apiKey: key
                    )
                }
            } else {
                audioData = try await callSoundGenerationAPI(
                    prompt: spec.prompt,
                    durationSeconds: spec.durationSeconds,
                    loop: spec.loop,
                    apiKey: key
                )
            }

            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            try audioData.write(to: outURL, options: .atomic)
            return outURL
        }
    }

    /// Generates all uncached studio SFX & music cues sequentially with live progress updates.
    public func generateMissingStudioPack(
        apiKey: String,
        outputDirectory: URL,
        overwriteAll: Bool = false,
        onProgress: @escaping @Sendable (Int, Int, String) -> Void
    ) async throws -> Int {
        return try await APICostTracking.track(.studio, title: "Studio audio pack", recordFree: false) {
            let specs = Self.studioPackSpecs
            var generated = 0
            for (idx, spec) in specs.enumerated() {
                if !overwriteAll && Self.hasCachedCustomAudio(for: spec.cue, in: outputDirectory) {
                    onProgress(idx + 1, specs.count, "Cached: \(spec.displayName)")
                    continue
                }
                onProgress(idx + 1, specs.count, "Generating \(spec.displayName)...")
                _ = try await generateCue(spec.cue, apiKey: apiKey, outputDirectory: outputDirectory, overwrite: overwriteAll)
                generated += 1
            }
            return generated
        }
    }

    // MARK: - ElevenLabs REST API Calls

    private func callSoundGenerationAPI(
        prompt: String,
        durationSeconds: Double,
        loop: Bool,
        apiKey: String
    ) async throws -> Data {
        let url = URL(string: "https://api.elevenlabs.io/v1/sound-generation")!
        let payload: [String: Any] = [
            "text": prompt,
            "duration_seconds": max(0.5, min(30.0, durationSeconds)),
            "prompt_influence": 0.45,
            "loop": loop
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 60

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse("No HTTP response from ElevenLabs Sound Generation")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        APICostTracking.meter?.add(.request(dollars: max(0.5, min(30.0, durationSeconds)) * 0.12 / 60))
        return data
    }

    private func callMusicAPI(
        prompt: String,
        lengthMs: Int,
        apiKey: String
    ) async throws -> Data {
        let url = URL(string: "https://api.elevenlabs.io/v1/music")!
        let payload: [String: Any] = [
            "prompt": prompt,
            "music_length_ms": max(10_000, min(60_000, lengthMs))
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 90

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse("No HTTP response from ElevenLabs Music API")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        APICostTracking.meter?.add(.request(dollars: Double(max(10_000, min(60_000, lengthMs))) * 0.15 / 60_000))
        return data
    }
}
