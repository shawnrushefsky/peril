import AVFoundation
import Foundation

/// Structured result parsed from a host's spoken (or typed) board-creation prompt
/// (e.g., "Make a 3-game hard series about 90s sci-fi movies").
public struct ParsedBoardPrompt: Sendable, Equatable {
    public let theme: String
    public let seriesGameCount: Int?
    public let difficulty: String?
    public let mode: BoardGenerationMode?
    public let trulyRandom: Bool
    public let rawTranscript: String

    public init(
        theme: String,
        seriesGameCount: Int? = nil,
        difficulty: String? = nil,
        mode: BoardGenerationMode? = nil,
        trulyRandom: Bool = false,
        rawTranscript: String
    ) {
        self.theme = theme
        self.seriesGameCount = seriesGameCount
        self.difficulty = difficulty
        self.mode = mode
        self.trulyRandom = trulyRandom
        self.rawTranscript = rawTranscript
    }
}

/// Deterministic natural-language parser for spoken host board prompts.
/// Extracts optional series length (1/2/3 games), difficulty, sourcing mode, and truly-random intent,
/// leaving a clean theme string ready for `BoardGeneratorService`.
public enum VoiceBoardPromptParser {
    public static func parse(_ raw: String) -> ParsedBoardPrompt {
        let trimmed = raw
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedBoardPrompt(theme: "", rawTranscript: raw)
        }

        let lower = trimmed.lowercased()

        // 1. Series length (2-game or 3-game Champion of Champions / trilogy)
        var seriesCount: Int? = nil
        if lower.range(of: #"\b(3|three)[\s-]*(game|part|episode|round|show)\b|\btrilogy\b"#, options: .regularExpression) != nil {
            seriesCount = 3
        } else if lower.range(of: #"\b(2|two)[\s-]*(game|part|episode|round|show)\b|\bdouble[\s-]*header\b|\bduology\b"#, options: .regularExpression) != nil {
            seriesCount = 2
        } else if lower.range(of: #"\b(1|one|single)[\s-]*(game|episode|show)\b"#, options: .regularExpression) != nil {
            seriesCount = 1
        }

        // 2. Difficulty
        var difficulty: String? = nil
        if lower.range(of: #"\b(tournament|expert|hard|difficult|challenging|brutal)\b"#, options: .regularExpression) != nil {
            difficulty = "Tournament"
        } else if lower.range(of: #"\b(casual|easy|light|family[\s-]*friendly|kids?|beginner)\b"#, options: .regularExpression) != nil {
            difficulty = "Casual"
        } else if lower.range(of: #"\b(classic|medium|normal|standard)\b"#, options: .regularExpression) != nil {
            difficulty = "Classic"
        }

        // 3. Sourcing mode
        var mode: BoardGenerationMode? = nil
        if lower.range(of: #"\b(offline|bank[\s-]*only|verified[\s-]*bank|no[\s-]*ai)\b"#, options: .regularExpression) != nil {
            mode = .bankOnly
        } else if lower.range(of: #"\b(full[\s-]*ai|100%\s*ai|all[\s-]*ai|from[\s-]*scratch)\b"#, options: .regularExpression) != nil {
            mode = .fullAI
        } else if lower.range(of: #"\bhybrid\b"#, options: .regularExpression) != nil {
            mode = .hybridCurated
        }

        // 4. Truly Random intent
        let trulyRandom = lower.range(
            of: #"\b(truly[\s-]*random|completely[\s-]*random|totally[\s-]*random|random[\s-]*categories|surprise[\s-]*me|anything[\s-]*goes)\b"#,
            options: .regularExpression
        ) != nil

        // 5. Clean theme phrase by stripping polite/command lead-ins, extracted option keywords, and trailing "board/game"
        var cleaned = trimmed
        let stripPatterns = [
            #"^(?:hey\s+peril[,!]?\s+|ok(?:ay)?\s+|please\s+|can\s+you\s+|could\s+you\s+|i(?:'d|\s+would)\s+like\s+to\s+|let(?:'s|\s+us)\s+play\s+|let(?:'s|\s+us)\s+do\s+)?"#,
            #"^(?:make|create|generate|build|start|kick\s+off|give\s+me|deal|do|play)\s+(?:me\s+)?(?:a\s+|an\s+|us\s+a\s+|the\s+)?"#,
            #"\b(?:3|three|2|two|1|one|single)[\s-]*(?:game|part|episode|round|show)\b"#,
            #"\b(?:trilogy|duology|double[\s-]*header|champion\s+of\s+champions)\b"#,
            #"\b(?:offline|bank[\s-]*only|verified[\s-]*bank|full[\s-]*ai|100%\s*ai|all[\s-]*ai|from[\s-]*scratch|hybrid)\b"#,
            #"\b(?:tournament|expert|hard|difficult|challenging|casual|easy|classic|medium|standard)\s+(?:difficulty|level|mode)?\b"#,
            #"\b(?:difficulty|level)\s*[:\-]?\s*(?:tournament|expert|hard|casual|easy|classic|medium)\b"#,
            #"\b(?:custom\s+)?(?:trivia\s+|jeopardy\s+|peril\s+)?(?:series|board|game|episode|show|quiz)\s+(?:about|on|for|themed|around|featuring|of)\b"#,
            #"\b(?:custom\s+)?(?:trivia\s+|jeopardy\s+|peril\s+)?(?:series|board|game|episode|show|quiz)\b$"#,
            #"\bplease\b$"#
        ]

        for pattern in stripPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                cleaned = regex.stringByReplacingMatches(
                    in: cleaned,
                    range: NSRange(cleaned.startIndex..., in: cleaned),
                    withTemplate: " "
                )
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Collapse punctuation/filler remnants at start & end
        cleaned = cleaned
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.;:-!?\"'")))

        // Strip leading prepositions left behind (e.g. "about 90s sci-fi" -> "90s sci-fi")
        if let leadingPrep = try? NSRegularExpression(pattern: #"^(?:a|an|the|about|on|for|around|themed|with|of)\s+"#, options: [.caseInsensitive]) {
            let next = leadingPrep.stringByReplacingMatches(
                in: cleaned,
                range: NSRange(cleaned.startIndex..., in: cleaned),
                withTemplate: ""
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if !next.isEmpty { cleaned = next }
        }

        if trulyRandom {
            cleaned = ""
        }

        return ParsedBoardPrompt(
            theme: cleaned,
            seriesGameCount: seriesCount,
            difficulty: difficulty,
            mode: mode,
            trulyRandom: trulyRandom,
            rawTranscript: trimmed
        )
    }
}

/// Lightweight native macOS microphone recorder (AVAudioEngine -> 16kHz Mono PCM16 WAV)
/// so the host can speak custom board prompts directly into the Mac desktop app.
@MainActor
public final class DesktopMicRecorder: ObservableObject {
    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var audioLevel: Double = 0.0
    @Published public private(set) var errorMessage: String?

    private var audioEngine: AVAudioEngine?
    private let sampleStore = PCMBufferStore()
    private var inputSampleRate: Double = 44100
    private var autoStopTask: Task<Void, Never>?

    public init() {}

    public func startRecording(
        maxDurationSeconds: TimeInterval = 14.0,
        silenceAutoStopSeconds: TimeInterval = 1.8,
        onAutoFinished: @escaping @MainActor (Data) -> Void
    ) async -> Bool {
        stopRecordingInternal()
        errorMessage = nil

        let granted = await requestMicPermission()
        guard granted else {
            errorMessage = "Microphone permission denied. Allow Peril in System Settings → Privacy & Security → Microphone."
            return false
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 && format.channelCount > 0 else {
            errorMessage = "No active Mac microphone input detected."
            return false
        }

        self.inputSampleRate = format.sampleRate
        sampleStore.reset()

        let store = self.sampleStore
        let startedAt = Date()
        let vadState = VADTracker(startedAt: startedAt)

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let channelData = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0 else { return }
            let samples = Array(UnsafeBufferPointer(start: channelData[0], count: frameCount))
            store.append(samples)

            var sumSq: Float = 0
            for s in samples { sumSq += s * s }
            let rms = Double(sqrt(sumSq / Float(frameCount)))
            let level = min(1.0, rms * 8.0)

            let shouldAutoStop = vadState.observe(
                rms: rms,
                now: Date(),
                silenceAutoStopSeconds: silenceAutoStopSeconds,
                maxDurationSeconds: maxDurationSeconds
            )

            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.audioLevel = level
                if shouldAutoStop {
                    let wav = self.stopRecordingAndExportWAV()
                    onAutoFinished(wav)
                }
            }
        }

        do {
            engine.prepare()
            try engine.start()
            self.audioEngine = engine
            self.isRecording = true

            autoStopTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(maxDurationSeconds * 1000) + 300))
                guard let self, self.isRecording, !Task.isCancelled else { return }
                let wav = self.stopRecordingAndExportWAV()
                onAutoFinished(wav)
            }
            return true
        } catch {
            inputNode.removeTap(onBus: 0)
            errorMessage = "Could not start Mac microphone: \(error.localizedDescription)"
            return false
        }
    }

    public func stopRecordingAndExportWAV() -> Data {
        let samples = sampleStore.drain()
        let rate = inputSampleRate
        stopRecordingInternal()
        guard !samples.isEmpty else { return Data() }
        return Self.encodePCM16WAV(samples: samples, inputSampleRate: rate, targetSampleRate: 16000)
    }

    public func cancelRecording() {
        sampleStore.reset()
        stopRecordingInternal()
    }

    private func stopRecordingInternal() {
        autoStopTask?.cancel()
        autoStopTask = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
        isRecording = false
        audioLevel = 0.0
    }

    private func requestMicPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    cont.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    /// Trims leading/trailing silence, applies gentle couch-mic auto-gain, downsamples with boxcar anti-aliasing,
    /// and encodes standard 16kHz mono 16-bit PCM WAV bytes.
    public nonisolated static func encodePCM16WAV(
        samples: [Float],
        inputSampleRate: Double,
        targetSampleRate: Int = 16000
    ) -> Data {
        guard !samples.isEmpty, inputSampleRate > 0 else { return Data() }

        let padSamples = Int(inputSampleRate * 0.25)
        let silenceThresh: Float = 0.005
        var startIdx = 0
        while startIdx < samples.count && abs(samples[startIdx]) < silenceThresh { startIdx += 1 }
        var endIdx = samples.count - 1
        while endIdx > startIdx && abs(samples[endIdx]) < silenceThresh { endIdx -= 1 }

        let sliceStart = startIdx < endIdx ? max(0, startIdx - padSamples) : 0
        let sliceEnd = startIdx < endIdx ? min(samples.count, endIdx + padSamples) : samples.count
        let trimmed = samples[sliceStart..<sliceEnd]
        guard !trimmed.isEmpty else { return Data() }

        var peak: Float = 0
        for s in trimmed {
            let a = abs(s)
            if a > peak { peak = a }
        }
        let gain: Float = (peak > 0.015 && peak < 0.45) ? min(3.5, 0.78 / peak) : 1.0

        let ratio = max(1.0, inputSampleRate / Double(targetSampleRate))
        let outCount = max(1, Int(Double(trimmed.count) / ratio))
        var pcm = [Int16](repeating: 0, count: outCount)
        let baseIdx = trimmed.startIndex
        for i in 0..<outCount {
            let wStart = Int(Double(i) * ratio)
            let wEnd = min(trimmed.count, max(wStart + 1, Int(Double(i + 1) * ratio)))
            var acc: Float = 0
            for j in wStart..<wEnd {
                acc += trimmed[baseIdx + j]
            }
            let avg = (acc / Float(wEnd - wStart)) * gain
            let clamped = max(-1.0, min(1.0, avg))
            pcm[i] = clamped < 0 ? Int16(clamped * 32768.0) : Int16(clamped * 32767.0)
        }

        let dataByteCount = pcm.count * 2
        var wav = Data(capacity: 44 + dataByteCount)

        func appendUInt32LE(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendUInt16LE(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }

        wav.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(UInt32(36 + dataByteCount))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(16)
        appendUInt16LE(1) // PCM
        appendUInt16LE(1) // Mono
        appendUInt32LE(UInt32(targetSampleRate))
        appendUInt32LE(UInt32(targetSampleRate * 2))
        appendUInt16LE(2)
        appendUInt16LE(16)
        wav.append(contentsOf: "data".utf8)
        appendUInt32LE(UInt32(dataByteCount))
        pcm.withUnsafeBufferPointer { buf in
            for sample in buf {
                var le = sample.littleEndian
                withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
            }
        }
        return wav
    }
}

private final class PCMBufferStore: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []

    func reset() {
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func append(_ chunk: [Float]) {
        lock.lock()
        samples.append(contentsOf: chunk)
        lock.unlock()
    }

    func drain() -> [Float] {
        lock.lock()
        let out = samples
        samples.removeAll(keepingCapacity: false)
        lock.unlock()
        return out
    }
}

private final class VADTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let startedAt: Date
    private var ambientFloor: Double = 0.008
    private var floorSamples: Int = 0
    private var speechFrames: Int = 0
    private var heardSpeech: Bool = false
    private var lastSpeechAt: Date
    private var triggered: Bool = false

    init(startedAt: Date) {
        self.startedAt = startedAt
        self.lastSpeechAt = startedAt
    }

    func observe(
        rms: Double,
        now: Date,
        silenceAutoStopSeconds: TimeInterval,
        maxDurationSeconds: TimeInterval
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !triggered else { return false }

        let elapsed = now.timeIntervalSince(startedAt)
        if elapsed >= maxDurationSeconds {
            triggered = true
            return true
        }
        if floorSamples < 5 {
            ambientFloor = (ambientFloor * Double(floorSamples) + min(rms, 0.035)) / Double(floorSamples + 1)
            floorSamples += 1
        }
        let startThresh = max(0.016, ambientFloor * 2.5)
        let holdThresh = max(0.011, ambientFloor * 1.65)
        if rms > startThresh {
            speechFrames += 1
            lastSpeechAt = now
            if speechFrames >= 4 { heardSpeech = true }
        } else if heardSpeech && rms > holdThresh {
            lastSpeechAt = now
        } else if !heardSpeech {
            speechFrames = max(0, speechFrames - 1)
            ambientFloor = ambientFloor * 0.96 + min(rms, 0.03) * 0.04
        }

        if heardSpeech && elapsed > 1.3 && now.timeIntervalSince(lastSpeechAt) >= silenceAutoStopSeconds {
            triggered = true
            return true
        }
        return false
    }
}
