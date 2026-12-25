import AVFoundation
import Foundation

public enum SoundCue: String, CaseIterable, Sendable {
    case lobbyTheme = "lobby_theme"
    case boardFill = "board_fill"
    case buzzOpen = "buzz_open"
    case buzzIn = "buzz_in"
    case dailyDouble = "daily_double"
    case correct = "correct"
    case incorrect = "incorrect"
    case timesUp = "times_up"
    case finalThink = "final_think"
    case applause = "applause"
    case gameWin = "game_win"
    case voiceSelect = "voice_select"
}

/// Multi-instrument procedural game-show audio engine with studio hall reverb, FM brass/marimba,
/// synthesized crowd applause, looping lobby theme & Final Peril clockwork thinking music,
/// plus automatic custom audio override support (`~/Library/Application Support/Peril/Sounds/<cue>.mp3|wav|m4a`).
@MainActor
public final class SoundEffectsEngine {
    private var players: [SoundCue: AVAudioPlayer] = [:]
    private var thinkingPlayer: AVAudioPlayer?
    private var lobbyPlayer: AVAudioPlayer?

    public var isEnabled: Bool = true
    public var lobbyMusicEnabled: Bool = true {
        didSet {
            if !lobbyMusicEnabled { stopLobbyMusic() }
        }
    }
    public var sfxVolume: Float = 0.72 {
        didSet {
            for p in players.values { p.volume = sfxVolume }
        }
    }
    public var musicVolume: Float = 0.36 {
        didSet {
            lobbyPlayer?.volume = musicVolume
            thinkingPlayer?.volume = min(1.0, musicVolume * 1.15)
        }
    }
    public var customSoundsDirectory: URL?

    private let sampleRate = 44100.0

    public init(customSoundsDirectory: URL? = nil) {
        self.customSoundsDirectory = customSoundsDirectory
    }

    @discardableResult
    public func play(_ cue: SoundCue) -> TimeInterval {
        guard isEnabled else { return 0 }
        if cue == .finalThink {
            startThinkingMusic()
            return 0
        }
        if cue == .lobbyTheme {
            startLobbyMusic()
            return 0
        }
        guard let player = player(for: cue) else { return 0 }
        player.volume = sfxVolume
        player.currentTime = 0
        player.play()
        return player.duration
    }

    public func duration(of cue: SoundCue) -> TimeInterval {
        guard isEnabled else { return 0 }
        return player(for: cue)?.duration ?? 0
    }

    public func startLobbyMusic() {
        guard isEnabled, lobbyMusicEnabled else { return }
        if let existing = lobbyPlayer, existing.isPlaying { return }
        stopThinkingMusic()

        let player: AVAudioPlayer?
        if let customURL = customOverrideURL(for: .lobbyTheme) {
            player = try? AVAudioPlayer(contentsOf: customURL)
        } else {
            let wav = synthesizeLobbyTheme()
            player = try? AVAudioPlayer(data: wav)
        }
        guard let p = player else { return }
        p.numberOfLoops = -1
        p.volume = musicVolume
        p.prepareToPlay()
        p.play()
        lobbyPlayer = p
    }

    public func stopLobbyMusic() {
        lobbyPlayer?.stop()
        lobbyPlayer = nil
    }

    public func startThinkingMusic() {
        guard isEnabled else { return }
        stopLobbyMusic()
        stopThinkingMusic()

        let player: AVAudioPlayer?
        if let customURL = customOverrideURL(for: .finalThink) {
            player = try? AVAudioPlayer(contentsOf: customURL)
        } else {
            let wav = synthesizeThinkingTune()
            player = try? AVAudioPlayer(data: wav)
        }
        guard let p = player else { return }
        p.numberOfLoops = -1
        p.volume = min(1.0, musicVolume * 1.15)
        p.prepareToPlay()
        p.play()
        thinkingPlayer = p
    }

    public func stopThinkingMusic() {
        thinkingPlayer?.stop()
        thinkingPlayer = nil
    }

    public func invalidateCache() {
        players.removeAll()
    }

    /// Re-binds cached AVAudioPlayer instances and any active looping studio music after the macOS audio
    /// output device switches (e.g., to an Apple TV AirPlay receiver or HDMI TV).
    public func handleAudioOutputDeviceChanged() {
        let wasLobbyPlaying = lobbyPlayer?.isPlaying == true
        let wasThinkingPlaying = thinkingPlayer?.isPlaying == true
        invalidateCache()
        if wasLobbyPlaying {
            stopLobbyMusic()
            startLobbyMusic()
        } else if wasThinkingPlaying {
            stopThinkingMusic()
            startThinkingMusic()
        }
    }

    /// Generates raw WAV data for any cue (also useful for testing).
    public func synthesizeWAV(for cue: SoundCue) -> Data {
        switch cue {
        case .lobbyTheme: return synthesizeLobbyTheme()
        case .finalThink: return synthesizeThinkingTune()
        default: return synthesizeSFX(cue: cue)
        }
    }

    private func customOverrideURL(for cue: SoundCue) -> URL? {
        guard let dir = customSoundsDirectory else { return nil }
        for ext in ["mp3", "wav", "m4a", "aiff"] {
            let url = dir.appendingPathComponent("\(cue.rawValue).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private func player(for cue: SoundCue) -> AVAudioPlayer? {
        if let customURL = customOverrideURL(for: cue),
           let customPlayer = try? AVAudioPlayer(contentsOf: customURL) {
            customPlayer.prepareToPlay()
            return customPlayer
        }
        if let cached = players[cue] { return cached }
        let wav = synthesizeSFX(cue: cue)
        guard let p = try? AVAudioPlayer(data: wav) else { return nil }
        p.volume = sfxVolume
        p.prepareToPlay()
        players[cue] = p
        return p
    }

    // MARK: - Rich Multi-Instrument Procedural Synthesis

    private enum VoiceType {
        case fmMarimba      // Warm percussive wooden/bell attack
        case warmBrass      // Rich layered game-show horn stab
        case electricBass   // Punchy studio bass
        case crystalChime   // Shimmering metallic bell
        case squareBeep     // Classic studio countdown beep
        case lowBuzzer      // Classic game-show wrong buzz
    }

    private struct NoteEvent {
        let freq: Double
        let start: Double
        let length: Double
        let voice: VoiceType
        let gain: Double
    }

    private func synthesizeSFX(cue: SoundCue) -> Data {
        switch cue {
        case .boardFill:
            // Iconic staggered electronic "pew-pew-pew" board lighting cascade + bright final chord!
            let duration = 1.45
            var buf = [Double](repeating: 0, count: Int(duration * sampleRate))
            let pentatonic: [Double] = [392.0, 440.0, 493.88, 587.33, 659.25, 783.99, 880.0, 987.77, 1174.66, 1318.51]
            // 18 rapid staggered electronic tile pops
            for i in 0..<18 {
                let t0 = Double(i) * 0.052
                let f = pentatonic[(i * 3 + (i / 5)) % pentatonic.count]
                addTilePop(to: &buf, start: t0, freq: f, length: 0.085, gain: 0.24)
            }
            // Studio resolution shimmer chord
            let chord: [NoteEvent] = [
                NoteEvent(freq: 523.25, start: 0.96, length: 0.44, voice: .crystalChime, gain: 0.22),
                NoteEvent(freq: 659.25, start: 0.98, length: 0.42, voice: .crystalChime, gain: 0.22),
                NoteEvent(freq: 783.99, start: 1.00, length: 0.40, voice: .warmBrass, gain: 0.20),
                NoteEvent(freq: 1046.50, start: 1.02, length: 0.38, voice: .crystalChime, gain: 0.20)
            ]
            mixNotes(chord, into: &buf)
            applyStudioReverb(to: &buf, wet: 0.22)
            return encodeWAV(samples: buf)

        case .buzzOpen:
            // Crisp, subtle glass studio unlock click
            var buf = [Double](repeating: 0, count: Int(0.14 * sampleRate))
            mixNotes([
                NoteEvent(freq: 1174.66, start: 0.0, length: 0.08, voice: .crystalChime, gain: 0.34),
                NoteEvent(freq: 1760.00, start: 0.01, length: 0.07, voice: .crystalChime, gain: 0.20)
            ], into: &buf)
            return encodeWAV(samples: buf)

        case .buzzIn:
            // Crisp responsive podium ring-in
            var buf = [Double](repeating: 0, count: Int(0.32 * sampleRate))
            mixNotes([
                NoteEvent(freq: 659.25, start: 0.00, length: 0.12, voice: .crystalChime, gain: 0.42),
                NoteEvent(freq: 987.77, start: 0.04, length: 0.22, voice: .crystalChime, gain: 0.48),
                NoteEvent(freq: 1318.51, start: 0.04, length: 0.18, voice: .fmMarimba, gain: 0.24)
            ], into: &buf)
            applyStudioReverb(to: &buf, wet: 0.18)
            return encodeWAV(samples: buf)

        case .voiceSelect:
            // Clean futuristic studio tile-lock blip
            var buf = [Double](repeating: 0, count: Int(0.28 * sampleRate))
            mixNotes([
                NoteEvent(freq: 587.33, start: 0.00, length: 0.09, voice: .fmMarimba, gain: 0.36),
                NoteEvent(freq: 880.00, start: 0.055, length: 0.16, voice: .crystalChime, gain: 0.40)
            ], into: &buf)
            return encodeWAV(samples: buf)

        case .dailyDouble:
            // Classic Jeopardy-style rapid staccato laser-chirp cluster + studio chime + applause!
            let duration = 2.0
            var buf = [Double](repeating: 0, count: Int(duration * sampleRate))
            // 9 rapid ascending staccato electronic laser pulses ("pew-pew-pew-pew-pew!")
            let pulseStarts: [Double] = [0.00, 0.095, 0.19, 0.285, 0.38, 0.475, 0.57, 0.665, 0.76]
            let baseFreqs: [Double] = [520, 610, 720, 820, 950, 1080, 1240, 1420, 1650]
            for (idx, t0) in pulseStarts.enumerated() {
                let startIdx = Int(t0 * sampleRate)
                let len = Int(0.082 * sampleRate)
                var phase = 0.0
                for j in 0..<len where (startIdx + j) < buf.count {
                    let t = Double(j) / sampleRate
                    let p = Double(j) / Double(len)
                    // Sharp downward laser chirp inside an ascending cluster!
                    let f = baseFreqs[idx] * (1.35 - 0.52 * p) + 45.0 * sin(2.0 * .pi * 42.0 * t)
                    phase += 2.0 * .pi * f / sampleRate
                    let env = min(1.0, t / 0.004) * exp(-t * 14.0)
                    buf[startIdx + j] += (0.65 * sin(phase) + 0.25 * sin(phase * 2.0) + 0.10 * sin(phase * 3.0)) * env * 0.44
                }
            }
            // Bright resolved studio brass + chime hit
            mixNotes([
                NoteEvent(freq: 261.63, start: 0.88, length: 0.55, voice: .warmBrass, gain: 0.22),
                NoteEvent(freq: 392.00, start: 0.88, length: 0.55, voice: .warmBrass, gain: 0.20),
                NoteEvent(freq: 523.25, start: 0.88, length: 0.55, voice: .warmBrass, gain: 0.24),
                NoteEvent(freq: 1046.50, start: 0.88, length: 0.60, voice: .crystalChime, gain: 0.24)
            ], into: &buf)
            addApplauseSwell(to: &buf, start: 0.80, duration: 1.15, gain: 0.24)
            applyStudioReverb(to: &buf, wet: 0.26)
            return encodeWAV(samples: buf)

        case .correct:
            // Bright warm major-9th studio chime + subtle quick applause sparkle
            var buf = [Double](repeating: 0, count: Int(0.68 * sampleRate))
            mixNotes([
                NoteEvent(freq: 523.25, start: 0.00, length: 0.24, voice: .fmMarimba, gain: 0.34),
                NoteEvent(freq: 659.25, start: 0.06, length: 0.28, voice: .crystalChime, gain: 0.34),
                NoteEvent(freq: 783.99, start: 0.12, length: 0.34, voice: .crystalChime, gain: 0.36),
                NoteEvent(freq: 1174.66, start: 0.18, length: 0.42, voice: .crystalChime, gain: 0.26)
            ], into: &buf)
            applyStudioReverb(to: &buf, wet: 0.22)
            return encodeWAV(samples: buf)

        case .incorrect:
            // Warm authoritative studio double-buzzer
            var buf = [Double](repeating: 0, count: Int(0.48 * sampleRate))
            mixNotes([
                NoteEvent(freq: 196.0, start: 0.00, length: 0.16, voice: .lowBuzzer, gain: 0.30),
                NoteEvent(freq: 155.56, start: 0.17, length: 0.26, voice: .lowBuzzer, gain: 0.32)
            ], into: &buf)
            return encodeWAV(samples: buf)

        case .timesUp:
            // Classic Jeopardy sharp rapid triple-beep ("beep-beep-beep!")
            var buf = [Double](repeating: 0, count: Int(0.68 * sampleRate))
            mixNotes([
                NoteEvent(freq: 370.0, start: 0.00, length: 0.115, voice: .squareBeep, gain: 0.26),
                NoteEvent(freq: 370.0, start: 0.165, length: 0.115, voice: .squareBeep, gain: 0.26),
                NoteEvent(freq: 370.0, start: 0.33, length: 0.14, voice: .squareBeep, gain: 0.28)
            ], into: &buf)
            applyStudioReverb(to: &buf, wet: 0.14)
            return encodeWAV(samples: buf)

        case .applause:
            var buf = [Double](repeating: 0, count: Int(2.2 * sampleRate))
            addApplauseSwell(to: &buf, start: 0.0, duration: 2.1, gain: 0.34)
            applyStudioReverb(to: &buf, wet: 0.25)
            return encodeWAV(samples: buf)

        case .gameWin:
            // Grand studio brass fanfare + audience celebration!
            var buf = [Double](repeating: 0, count: Int(2.8 * sampleRate))
            let fanfare: [NoteEvent] = [
                NoteEvent(freq: 523.25, start: 0.00, length: 0.18, voice: .warmBrass, gain: 0.28),
                NoteEvent(freq: 659.25, start: 0.16, length: 0.18, voice: .warmBrass, gain: 0.28),
                NoteEvent(freq: 783.99, start: 0.32, length: 0.18, voice: .warmBrass, gain: 0.30),
                // Big resolved Cmaj9 chord
                NoteEvent(freq: 130.81, start: 0.52, length: 1.25, voice: .electricBass, gain: 0.30),
                NoteEvent(freq: 523.25, start: 0.52, length: 1.20, voice: .warmBrass, gain: 0.24),
                NoteEvent(freq: 659.25, start: 0.52, length: 1.20, voice: .warmBrass, gain: 0.22),
                NoteEvent(freq: 783.99, start: 0.52, length: 1.20, voice: .warmBrass, gain: 0.24),
                NoteEvent(freq: 1046.50, start: 0.52, length: 1.25, voice: .crystalChime, gain: 0.28),
                NoteEvent(freq: 1174.66, start: 0.58, length: 1.15, voice: .crystalChime, gain: 0.16)
            ]
            mixNotes(fanfare, into: &buf)
            addApplauseSwell(to: &buf, start: 0.45, duration: 2.25, gain: 0.32)
            applyStudioReverb(to: &buf, wet: 0.30)
            return encodeWAV(samples: buf)

        case .lobbyTheme:
            return synthesizeLobbyTheme()
        case .finalThink:
            return synthesizeThinkingTune()
        }
    }

    /// Upbeat, classy 8-bar funky quiz-show lobby theme (112 BPM) that loops seamlessly while players join!
    private func synthesizeLobbyTheme() -> Data {
        let beat = 60.0 / 112.0 // ~0.5357s
        let totalBeats = 16.0
        let duration = totalBeats * beat
        var buf = [Double](repeating: 0, count: Int(duration * sampleRate))
        var events: [NoteEvent] = []

        // Smooth walking electric bassline (Fmaj7 -> Dm7 -> Gm7 -> C9 groove)
        let bassLine: [(Double, Double)] = [
            (174.61, 0.0), (174.61, 1.5), (220.00, 2.0), (261.63, 3.0),
            (146.83, 4.0), (146.83, 5.5), (174.61, 6.0), (220.00, 7.0),
            (196.00, 8.0), (196.00, 9.5), (233.08, 10.0), (293.66, 11.0),
            (130.81, 12.0), (164.81, 13.0), (196.00, 14.0), (233.08, 15.0)
        ]
        for (f, b) in bassLine {
            events.append(NoteEvent(freq: f, start: b * beat, length: 0.42 * beat, voice: .electricBass, gain: 0.22))
        }

        // Warm jazz-funk electric piano/vibraphone chords
        let chords: [([Double], Double)] = [
            ([349.23, 440.00, 523.25, 659.25], 0.0),  // Fmaj7
            ([349.23, 440.00, 523.25, 659.25], 2.5),
            ([293.66, 349.23, 440.00, 523.25], 4.0),  // Dm7
            ([293.66, 349.23, 440.00, 523.25], 6.5),
            ([392.00, 466.16, 587.33, 698.46], 8.0),  // Gm7
            ([392.00, 466.16, 587.33, 698.46], 10.5),
            ([261.63, 329.63, 466.16, 587.33], 12.0), // C9
            ([261.63, 329.63, 466.16, 587.33], 14.5)
        ]
        for (notes, b) in chords {
            for (idx, f) in notes.enumerated() {
                events.append(NoteEvent(freq: f, start: (b + Double(idx) * 0.04) * beat, length: 1.15 * beat, voice: .fmMarimba, gain: 0.085))
            }
        }

        // Playful broadcast brass lead motif
        let lead: [(Double, Double, Double)] = [
            (659.25, 0.5, 0.4), (698.46, 1.0, 0.4), (880.00, 1.5, 0.8),
            (783.99, 3.0, 0.7), (698.46, 4.5, 0.5), (659.25, 5.0, 0.8),
            (587.33, 8.5, 0.4), (698.46, 9.0, 0.4), (783.99, 9.5, 0.9),
            (880.00, 11.0, 0.7), (783.99, 12.5, 0.5), (659.25, 13.5, 0.8), (587.33, 14.5, 0.6)
        ]
        for (f, b, len) in lead {
            events.append(NoteEvent(freq: f, start: b * beat, length: len * beat, voice: .warmBrass, gain: 0.10))
        }

        mixNotes(events, into: &buf)

        // Subtle crisp studio hi-hat groove on 8th notes & soft snare brush on 2 and 4
        for step in 0..<32 {
            let t = Double(step) * (beat * 0.5)
            addHiHatTick(to: &buf, start: t, gain: (step % 2 == 0) ? 0.045 : 0.025)
            if step % 8 == 2 || step % 8 == 6 {
                addSoftSnare(to: &buf, start: t, gain: 0.055)
            }
        }

        applyStudioReverb(to: &buf, wet: 0.22)
        return encodeWAV(samples: buf)
    }

    /// Upgraded Final Peril 30-second thinking theme: bouncy marimba + brass harmony + clockwork ticks!
    private func synthesizeThinkingTune() -> Data {
        let beat = 0.5 // 120 BPM
        let duration = 16.0 * beat
        var buf = [Double](repeating: 0, count: Int(duration * sampleRate))
        var events: [NoteEvent] = []

        let melody: [(Double, Double, Double)] = [
            // Bar 1
            (392.00, 0.0, 0.65), (523.25, 1.0, 0.65), (392.00, 2.0, 0.65), (329.63, 3.0, 0.65),
            // Bar 2
            (392.00, 4.0, 0.65), (523.25, 5.0, 0.65), (587.33, 6.0, 1.45),
            // Bar 3
            (440.00, 8.0, 0.65), (587.33, 9.0, 0.65), (493.88, 10.0, 0.65), (392.00, 11.0, 0.65),
            // Bar 4
            (440.00, 12.0, 0.55), (493.88, 13.0, 0.55), (523.25, 14.0, 1.50)
        ]
        for (f, b, len) in melody {
            events.append(NoteEvent(freq: f, start: b * beat, length: len * beat, voice: .fmMarimba, gain: 0.22))
            events.append(NoteEvent(freq: f * 2.0, start: b * beat, length: len * beat * 0.6, voice: .crystalChime, gain: 0.07))
        }

        let bassNotes: [Double] = [
            130.81, 196.00, 130.81, 196.00, 146.83, 196.00, 196.00, 146.83,
            174.61, 146.83, 196.00, 146.83, 174.61, 196.00, 130.81, 196.00
        ]
        for (i, f) in bassNotes.enumerated() {
            events.append(NoteEvent(freq: f, start: Double(i) * beat, length: 0.45 * beat, voice: .electricBass, gain: 0.20))
        }

        mixNotes(events, into: &buf)

        // Crisp clockwork woodblock / hi-hat tick every half-beat to build suspense!
        for step in 0..<32 {
            let t = Double(step) * (beat * 0.5)
            addHiHatTick(to: &buf, start: t, gain: (step % 2 == 0) ? 0.075 : 0.035)
        }

        applyStudioReverb(to: &buf, wet: 0.20)
        return encodeWAV(samples: buf)
    }

    // MARK: - Low-Level DSP Building Blocks

    private func mixNotes(_ events: [NoteEvent], into buffer: inout [Double]) {
        let count = buffer.count
        for ev in events {
            let startIdx = max(0, Int(ev.start * sampleRate))
            let endIdx = min(count, Int((ev.start + ev.length) * sampleRate))
            let len = max(1, endIdx - startIdx)
            for i in startIdx..<endIdx {
                let t = Double(i - startIdx) / sampleRate
                let progress = Double(i - startIdx) / Double(len)
                let w = 2.0 * .pi * ev.freq * t
                let sample: Double
                switch ev.voice {
                case .fmMarimba:
                    let env = min(1.0, t / 0.006) * exp(-t * 4.2) * min(1.0, (1.0 - progress) / 0.12)
                    let mod = 1.6 * exp(-t * 14.0) * sin(w * 4.0)
                    sample = sin(w + mod) * env
                case .warmBrass:
                    let env = min(1.0, t / 0.035) * (0.78 + 0.22 * exp(-t * 3.0)) * min(1.0, (1.0 - progress) / 0.20)
                    sample = (0.52 * sin(w) + 0.28 * sin(w * 2.0) + 0.14 * sin(w * 3.0) + 0.06 * sin(w * 4.0)) * env
                case .electricBass:
                    let env = min(1.0, t / 0.008) * exp(-t * 3.2) * min(1.0, (1.0 - progress) / 0.15)
                    sample = (0.72 * sin(w) + 0.28 * sin(w * 2.0)) * env
                case .crystalChime:
                    let env = min(1.0, t / 0.004) * exp(-t * 5.0) * min(1.0, (1.0 - progress) / 0.15)
                    sample = (0.65 * sin(w) + 0.25 * sin(w * 2.756) + 0.10 * sin(w * 5.404)) * env
                case .squareBeep:
                    let env = min(1.0, t / 0.006) * min(1.0, (1.0 - progress) / 0.12)
                    sample = (sin(w) >= 0 ? 0.85 : -0.85) * env
                case .lowBuzzer:
                    let env = min(1.0, t / 0.01) * min(1.0, (1.0 - progress) / 0.18)
                    let saw1 = 2.0 * (t * ev.freq - floor(t * ev.freq + 0.5))
                    let saw2 = 2.0 * (t * (ev.freq * 1.015) - floor(t * (ev.freq * 1.015) + 0.5))
                    sample = 0.5 * (saw1 + saw2) * env
                }
                buffer[i] += sample * ev.gain
            }
        }
    }

    private func addTilePop(to buffer: inout [Double], start: Double, freq: Double, length: Double, gain: Double) {
        let startIdx = max(0, Int(start * sampleRate))
        let endIdx = min(buffer.count, Int((start + length) * sampleRate))
        var phase = 0.0
        for i in startIdx..<endIdx {
            let t = Double(i - startIdx) / sampleRate
            let p = t / length
            let sweepFreq = freq * (1.0 + 0.35 * (1.0 - p))
            phase += 2.0 * .pi * sweepFreq / sampleRate
            let env = min(1.0, t / 0.004) * exp(-t * 28.0)
            buffer[i] += (0.7 * sin(phase) + 0.3 * sin(phase * 2.0)) * env * gain
        }
    }

    private func addHiHatTick(to buffer: inout [Double], start: Double, gain: Double) {
        let startIdx = max(0, Int(start * sampleRate))
        let endIdx = min(buffer.count, startIdx + Int(0.032 * sampleRate))
        var rng: UInt64 = UInt64(startIdx &+ 1337) &* 6364136223846793005
        var prev = 0.0
        for i in startIdx..<endIdx {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(Int64(bitPattern: rng) >> 33) / Double(Int32.max)
            let hp = white - prev // simple 1-pole highpass for crisp cymbal tick
            prev = white
            let t = Double(i - startIdx) / sampleRate
            buffer[i] += hp * exp(-t * 140.0) * gain
        }
    }

    private func addSoftSnare(to buffer: inout [Double], start: Double, gain: Double) {
        let startIdx = max(0, Int(start * sampleRate))
        let endIdx = min(buffer.count, startIdx + Int(0.11 * sampleRate))
        var rng: UInt64 = UInt64(startIdx &+ 9001) &* 6364136223846793005
        for i in startIdx..<endIdx {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(Int64(bitPattern: rng) >> 33) / Double(Int32.max)
            let t = Double(i - startIdx) / sampleRate
            let body = sin(2.0 * .pi * 185.0 * t) * exp(-t * 32.0)
            let noise = white * exp(-t * 24.0)
            buffer[i] += (0.35 * body + 0.65 * noise) * gain
        }
    }

    /// Synthesizes warm, realistic studio audience applause using staggered bandpass-shaped noise clap bursts.
    private func addApplauseSwell(to buffer: inout [Double], start: Double, duration: Double, gain: Double) {
        let startIdx = max(0, Int(start * sampleRate))
        let endIdx = min(buffer.count, Int((start + duration) * sampleRate))
        var rng: UInt64 = 0x517CC1B727220A95
        var lp = 0.0
        var prev = 0.0

        for i in startIdx..<endIdx {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(Int64(bitPattern: rng) >> 33) / Double(Int32.max)
            // Bandpass ~1kHz-4kHz for realistic handclap texture
            lp = lp + 0.32 * (white - lp)
            let bp = lp - 0.72 * prev
            prev = lp

            let t = Double(i - startIdx) / sampleRate
            let p = t / max(0.05, duration)
            // Organic swell + subtle rhythmic crowd clap modulation
            let swell = min(1.0, p / 0.18) * min(1.0, (1.0 - p) / 0.38)
            let flutter = 0.78 + 0.22 * sin(2.0 * .pi * 7.3 * t) * sin(2.0 * .pi * 11.7 * t)
            buffer[i] += bp * swell * flutter * gain
        }
    }

    private func applyStudioReverb(to buffer: inout [Double], wet: Double) {
        let taps: [(delayMs: Double, decay: Double)] = [
            (29.0, 0.34), (47.0, 0.26), (73.0, 0.18), (111.0, 0.12)
        ]
        let dry = buffer
        for tap in taps {
            let offset = Int((tap.delayMs / 1000.0) * sampleRate)
            guard offset < buffer.count else { continue }
            let scale = wet * tap.decay
            for i in offset..<buffer.count {
                buffer[i] += dry[i - offset] * scale
            }
        }
    }

    private func encodeWAV(samples: [Double]) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let sr = UInt32(sampleRate)
        let byteRate = sr * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * 2)
        let chunkSize = 36 + dataSize

        var data = Data(capacity: Int(44 + dataSize))
        data.append(contentsOf: "RIFF".utf8)
        data.append(littleEndian: chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.append(littleEndian: UInt32(16))
        data.append(littleEndian: UInt16(1))
        data.append(littleEndian: numChannels)
        data.append(littleEndian: sr)
        data.append(littleEndian: byteRate)
        data.append(littleEndian: blockAlign)
        data.append(littleEndian: bitsPerSample)
        data.append(contentsOf: "data".utf8)
        data.append(littleEndian: dataSize)

        for s in samples {
            // Soft limiter (tanh) so layered chords never harshly clip!
            let limited = tanh(s * 1.15)
            let clamped = max(-1.0, min(1.0, limited))
            let int16 = Int16(clamped * Double(Int16.max))
            data.append(littleEndian: int16)
        }
        return data
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
