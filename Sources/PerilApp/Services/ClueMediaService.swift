import CryptoKit
import Foundation

public struct ResolvedClueMedia: Sendable, Equatable {
    public let kind: ClueMediaKind
    public let filename: String
    public let fileURL: URL
    public let mimeType: String
}

/// Resolves, synthesizes, caches, and prefetches Photo ("Look at the monitor") and
/// Musical/Audio ("Listen to this") clues into persistent `MediaCache` storage.
public final class ClueMediaService: Sendable {
    public let cacheDirectory: URL
    private let session: URLSession

    public init(cacheDirectory: URL? = nil, session: URLSession = LLMClient.makeLowLatencySession()) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.cacheDirectory = base.appendingPathComponent("Peril/MediaCache", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
        self.session = session
    }

    public func fileURL(for filename: String) -> URL {
        let safe = filename.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }
        return cacheDirectory.appendingPathComponent(safe)
    }

    public func cachedData(for filename: String) -> (data: Data, mimeType: String)? {
        let safe = filename.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }
        guard !safe.isEmpty, !safe.contains("..") else { return nil }
        let url = cacheDirectory.appendingPathComponent(safe)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return (data, Self.mimeType(for: safe))
    }

    // MARK: - Resolve Media (Photo OR Musical/Audio)

    public func resolve(media: ClueMedia, elevenLabsAPIKey: String) async -> ResolvedClueMedia? {
        switch media.kind {
        case .photo:
            return await resolvePhoto(media: media)
        case .audio:
            return await resolveAudio(media: media, elevenLabsAPIKey: elevenLabsAPIKey)
        }
    }

    public func prefetch(categories: [TriviaCategory], elevenLabsAPIKey: String) {
        let mediaItems = categories.flatMap(\.clues).compactMap(\.media)
        guard !mediaItems.isEmpty else { return }
        let service = self
        let key = elevenLabsAPIKey
        Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                var iterator = mediaItems.makeIterator()
                var active = 0
                while active < 3, let next = iterator.next() {
                    active += 1
                    group.addTask { _ = await service.resolve(media: next, elevenLabsAPIKey: key) }
                }
                while await group.next() != nil {
                    if let next = iterator.next() {
                        group.addTask { _ = await service.resolve(media: next, elevenLabsAPIKey: key) }
                    }
                }
            }
        }
    }

    // MARK: - Photo Clues (Wikipedia REST Summary -> Cached Local Image)

    private func resolvePhoto(media: ClueMedia) async -> ResolvedClueMedia? {
        let seed = media.imageURL?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? media.wikipediaTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? ""
        guard !seed.isEmpty else { return nil }

        let hash = Self.sha256Prefix(seed.lowercased())
        for ext in ["jpg", "png", "webp"] {
            let name = "photo_\(hash).\(ext)"
            let url = cacheDirectory.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url), data.count > 1024 {
                return ResolvedClueMedia(kind: .photo, filename: name, fileURL: url, mimeType: Self.mimeType(for: name))
            }
        }

        // Determine image URL (either direct or via Wikipedia REST summary)
        var targetImageURL: URL?
        if let rawURL = media.imageURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = URL(string: rawURL),
           parsed.scheme == "https" {
            targetImageURL = parsed
        } else if let wikiTitle = media.wikipediaTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !wikiTitle.isEmpty {
            targetImageURL = await fetchWikipediaImageURL(title: wikiTitle)
        }

        guard let imgURL = targetImageURL else { return nil }

        var req = URLRequest(url: imgURL)
        req.setValue("PerilTriviaApp/1.0 (https://github.com/shawnrushefsky/peril)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              data.count > 1024 else {
            return nil
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let ext: String
        if contentType.contains("png") || imgURL.pathExtension.lowercased() == "png" {
            ext = "png"
        } else if contentType.contains("webp") {
            ext = "webp"
        } else {
            ext = "jpg"
        }

        let filename = "photo_\(hash).\(ext)"
        let outURL = cacheDirectory.appendingPathComponent(filename)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: outURL, options: .atomic)
        return ResolvedClueMedia(kind: .photo, filename: filename, fileURL: outURL, mimeType: Self.mimeType(for: filename))
    }

    private func fetchWikipediaImageURL(title: String) async -> URL? {
        let slug = title.replacingOccurrences(of: " ", with: "_")
        guard let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(encoded)") else {
            return nil
        }

        var req = URLRequest(url: url)
        req.setValue("PerilTriviaApp/1.0 (https://github.com/shawnrushefsky/peril)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 12

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        // Prefer Wikipedia's thumbnail (~640-960px wide) scaled cleanly, falling back to originalimage
        if let thumb = root["thumbnail"] as? [String: Any], let src = thumb["source"] as? String {
            // Upgrade small Wikipedia thumbnails (e.g. /320px-) to crisp 960px for 1080p TVs!
            let upgraded = src.replacingOccurrences(
                of: #"/\d+px-"#,
                with: "/960px-",
                options: .regularExpression
            )
            if let u = URL(string: upgraded) { return u }
            if let u = URL(string: src) { return u }
        }
        if let orig = root["originalimage"] as? [String: Any],
           let src = orig["source"] as? String,
           let u = URL(string: src) {
            return u
        }
        return nil
    }

    // MARK: - Musical & Audio Clues (ElevenLabs SFX/Music OR Built-In Offline Studio Melody Synth)

    private func resolveAudio(media: ClueMedia, elevenLabsAPIKey: String) async -> ResolvedClueMedia? {
        // 1. If an ElevenLabs audio prompt is provided & key is configured, lazily generate + cache MP3
        if let prompt = media.audioPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prompt.isEmpty,
           !elevenLabsAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let hash = Self.sha256Prefix("sfx|\(prompt.lowercased())")
            let filename = "audio_\(hash).mp3"
            let outURL = cacheDirectory.appendingPathComponent(filename)
            if let data = try? Data(contentsOf: outURL), data.count > 1024 {
                return ResolvedClueMedia(kind: .audio, filename: filename, fileURL: outURL, mimeType: "audio/mpeg")
            }
            if let mp3 = await generateElevenLabsAudioClip(prompt: prompt, apiKey: elevenLabsAPIKey), mp3.count > 1024 {
                try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
                try? mp3.write(to: outURL, options: .atomic)
                return ResolvedClueMedia(kind: .audio, filename: filename, fileURL: outURL, mimeType: "audio/mpeg")
            }
        }

        // 2. Built-in instant offline studio melody synthesizer (zero API keys, public-domain classical & traditional motifs!)
        if let notes = media.melodyNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            let inst = (media.melodyInstrument ?? "piano").lowercased()
            let hash = Self.sha256Prefix("melody|\(inst)|\(notes)")
            let filename = "melody_\(hash).wav"
            let outURL = cacheDirectory.appendingPathComponent(filename)
            if let existing = try? Data(contentsOf: outURL), existing.count > 128 {
                return ResolvedClueMedia(kind: .audio, filename: filename, fileURL: outURL, mimeType: "audio/wav")
            }
            let wav = Self.synthesizeMelodyWAV(notes: notes, instrument: inst)
            guard wav.count > 128 else { return nil }
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try? wav.write(to: outURL, options: .atomic)
            return ResolvedClueMedia(kind: .audio, filename: filename, fileURL: outURL, mimeType: "audio/wav")
        }

        return nil
    }

    private func generateElevenLabsAudioClip(prompt: String, apiKey: String) async -> Data? {
        guard let url = URL(string: "https://api.elevenlabs.io/v1/sound-generation") else { return nil }
        let payload: [String: Any] = [
            "text": prompt,
            "duration_seconds": 5.5,
            "prompt_influence": 0.55
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        req.setValue(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "xi-api-key")
        req.httpBody = body
        req.timeoutInterval = 28

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        return data
    }

    // MARK: - Studio Musical Melody Synthesizer (Offline 44.1kHz PCM WAV)

    /// Parses compact note notation like `"G4:0.2,G4:0.2,G4:0.2,Eb4:0.85,R:0.15"` and renders
    /// a rich, warm harmonic WAV clip suitable for Jeopardy musical clues (capped at 7.5s).
    public static func synthesizeMelodyWAV(notes: String, instrument: String = "piano") -> Data {
        let sampleRate = 44100.0
        let events = parseNoteEvents(notes)
        guard !events.isEmpty else { return Data() }

        let totalDuration = min(7.5, events.reduce(0.0) { $0 + $1.duration } + 0.35)
        let totalSamples = Int(totalDuration * sampleRate)
        guard totalSamples > 0 else { return Data() }
        var mix = [Double](repeating: 0.0, count: totalSamples)

        var cursor = 0.05
        for ev in events {
            if cursor >= totalDuration - 0.08 { break }
            let dur = min(ev.duration, totalDuration - cursor)
            if let freq = ev.frequency {
                renderNote(
                    into: &mix,
                    freq: freq,
                    startSec: cursor,
                    durationSec: dur,
                    instrument: instrument,
                    sampleRate: sampleRate
                )
            }
            cursor += ev.duration
        }

        // Normalize to crisp studio level (~0.82 peak)
        let peak = mix.reduce(0.0) { max($0, abs($1)) }
        let norm = peak > 0.01 ? min(1.0, 0.82 / peak) : 1.0
        return encodePCM16WAV(samples: mix.map { $0 * norm }, sampleRate: Int(sampleRate))
    }

    private struct NoteEvent {
        let frequency: Double?
        let duration: Double
    }

    private static func parseNoteEvents(_ raw: String) -> [NoteEvent] {
        raw.split(separator: ",").compactMap { token -> NoteEvent? in
            let parts = token.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
            guard let pitchPart = parts.first else { return nil }
            let dur = parts.count >= 2 ? (Double(parts[1]) ?? 0.32) : 0.32
            let clampedDur = min(2.0, max(0.08, dur))
            let pitchStr = String(pitchPart).uppercased()
            if pitchStr == "R" || pitchStr == "REST" || pitchStr == "-" {
                return NoteEvent(frequency: nil, duration: clampedDur)
            }
            guard let freq = noteFrequency(pitchStr) else { return nil }
            return NoteEvent(frequency: freq, duration: clampedDur)
        }
    }

    public static func noteFrequency(_ note: String) -> Double? {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count >= 2, let octaveChar = trimmed.last, let octave = Int(String(octaveChar)) else {
            return nil
        }
        let pitchName = String(trimmed.dropLast())
        let semitoneMap: [String: Int] = [
            "C": 0, "C#": 1, "DB": 1, "D": 2, "D#": 3, "EB": 3,
            "E": 4, "F": 5, "F#": 6, "GB": 6, "G": 7, "G#": 8,
            "AB": 8, "A": 9, "A#": 10, "BB": 10, "B": 11
        ]
        guard let semi = semitoneMap[pitchName] else { return nil }
        let midi = (octave + 1) * 12 + semi
        return 440.0 * pow(2.0, Double(midi - 69) / 12.0)
    }

    private static func renderNote(
        into mix: inout [Double],
        freq: Double,
        startSec: Double,
        durationSec: Double,
        instrument: String,
        sampleRate: Double
    ) {
        let startIdx = max(0, Int(startSec * sampleRate))
        let tailSec: Double = (instrument == "piano" || instrument == "chimes") ? 0.28 : 0.14
        let totalDur = durationSec + tailSec
        let count = Int(totalDur * sampleRate)
        let endIdx = min(mix.count, startIdx + count)
        guard endIdx > startIdx else { return }

        for i in startIdx..<endIdx {
            let t = Double(i - startIdx) / sampleRate
            let env: Double
            let sample: Double

            switch instrument {
            case "strings":
                let attack = min(1.0, t / 0.045)
                let release = t > durationSec ? max(0.0, 1.0 - (t - durationSec) / tailSec) : 1.0
                env = attack * release
                let vib = 1.0 + 0.004 * sin(2.0 * .pi * 5.4 * t)
                let f = freq * vib
                sample = (
                    0.55 * sin(2.0 * .pi * f * t)
                    + 0.24 * sin(2.0 * .pi * f * 2.0 * t)
                    + 0.12 * sin(2.0 * .pi * f * 3.0 * t)
                    + 0.06 * sin(2.0 * .pi * f * 4.0 * t)
                    + 0.03 * sin(2.0 * .pi * f * 5.0 * t)
                )
            case "brass":
                let attack = min(1.0, t / 0.025)
                let release = t > durationSec ? max(0.0, 1.0 - (t - durationSec) / tailSec) : 1.0
                env = attack * release
                sample = (
                    0.50 * sin(2.0 * .pi * freq * t)
                    + 0.28 * sin(2.0 * .pi * freq * 2.0 * t)
                    + 0.16 * sin(2.0 * .pi * freq * 3.0 * t)
                    + 0.08 * sin(2.0 * .pi * freq * 4.0 * t)
                )
            case "organ":
                let attack = min(1.0, t / 0.018)
                let release = t > durationSec ? max(0.0, 1.0 - (t - durationSec) / 0.12) : 1.0
                env = attack * release
                sample = (
                    0.26 * sin(2.0 * .pi * (freq * 0.5) * t)
                    + 0.45 * sin(2.0 * .pi * freq * t)
                    + 0.20 * sin(2.0 * .pi * freq * 2.0 * t)
                    + 0.10 * sin(2.0 * .pi * freq * 3.0 * t)
                    + 0.06 * sin(2.0 * .pi * freq * 4.0 * t)
                )
            case "chimes":
                let attack = min(1.0, t / 0.004)
                let decay = exp(-t * 4.2)
                env = attack * decay
                sample = (
                    0.62 * sin(2.0 * .pi * freq * t)
                    + 0.26 * sin(2.0 * .pi * freq * 2.756 * t)
                    + 0.12 * sin(2.0 * .pi * freq * 5.404 * t)
                )
            default: // warm studio piano
                let attack = min(1.0, t / 0.008)
                let decay = exp(-t * 2.3)
                let release = t > durationSec ? max(0.0, 1.0 - (t - durationSec) / tailSec) : 1.0
                env = attack * (0.35 + 0.65 * decay) * release
                sample = (
                    0.58 * sin(2.0 * .pi * freq * t)
                    + 0.25 * sin(2.0 * .pi * freq * 2.0 * t) * exp(-t * 2.8)
                    + 0.11 * sin(2.0 * .pi * freq * 3.0 * t) * exp(-t * 4.2)
                    + 0.05 * sin(2.0 * .pi * freq * 4.0 * t) * exp(-t * 6.0)
                )
            }

            mix[i] += sample * env * 0.42
        }
    }

    private static func encodePCM16WAV(samples: [Double], sampleRate: Int) -> Data {
        let numSamples = samples.count
        let dataSize = UInt32(numSamples * 2)
        var data = Data(capacity: 44 + Int(dataSize))
        func appendLE<T: FixedWidthInteger>(_ val: T) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36) + dataSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(UInt32(sampleRate))
        appendLE(UInt32(sampleRate * 2))
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        data.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            let i16 = Int16(clamped * 32767.0)
            appendLE(i16)
        }
        return data
    }

    private static func sha256Prefix(_ s: String) -> String {
        let digest = SHA256.hash(data: Data(s.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func mimeType(for filename: String) -> String {
        let lower = filename.lowercased()
        if lower.hasSuffix(".png") { return "image/png" }
        if lower.hasSuffix(".webp") { return "image/webp" }
        if lower.hasSuffix(".wav") { return "audio/wav" }
        if lower.hasSuffix(".mp3") { return "audio/mpeg" }
        return "image/jpeg"
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
