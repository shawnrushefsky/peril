import SwiftUI

/// Interactive Host Casting Studio: browse & audition ElevenLabs voices with one click
/// right alongside editing your host's name, background, and Jeopardy personality.
public struct HostStudioView: View {
    @ObservedObject public var settings: SettingsStore
    @ObservedObject private var kokoroRuntime = KokoroRuntimeManager.shared
    public let hostAudio: HostAudioService
    public let engine: GameEngine
    public var showHeaderBar: Bool = false
    public var onDismiss: (() -> Void)? = nil

    @State private var fetchedVoices: [ElevenLabsVoice] = []
    @State private var kokoroVoices: [ElevenLabsVoice] = []
    @State private var isFetchingVoices = false
    @State private var searchText = ""
    @StateObject private var previewAudio = HostAudioService()
    @State private var auditionTask: Task<Void, Never>?
    @State private var auditioningVoiceId: String? = nil
    @State private var isAuditioningIntro = false
    @State private var isSynthesizingPrompt = false
    @State private var showCompiledPromptPreview = false
    @State private var statusBanner: String? = nil
    @State private var customAuditionLine = ""
    @State private var showAdvancedVoiceTuning = false
    @State private var audioCacheStats = AudioCacheStats(clipCount: 0, totalBytes: 0)

    private let elevenLabs = ElevenLabsService()
    private let judgeService = JudgeService()
    private let promptSynthesizer = HostPromptSynthesizerService()
    private let elevenLabsKeysURL = URL(string: "https://elevenlabs.io/app/developers/api-keys")!
    private let openAIKeysURL = URL(string: "https://platform.openai.com/api-keys")!

    private let flavorChips: [(label: String, snippet: String)] = [
        ("+ Occasional tidbits", "Share a brief trivia tidbit only when there's a genuinely surprising nugget; keep most rulings brisk."),
        ("+ Dry wit", "Use dry, deadpan raised-eyebrow wit."),
        ("+ Always rhymes", "Speak every intro and ruling in a crisp rhyming couplet."),
        ("+ Spooky poise", "Speak with polite, eerie Victorian theatricality."),
        ("+ Pirate flair", "Sprinkle subtle Golden-Age nautical banter and treasure metaphors."),
        ("+ Crisp Trebek pace", "Keep rulings brisk, authoritative, and broadcast-polished.")
    ]

    public init(
        settings: SettingsStore,
        hostAudio: HostAudioService,
        engine: GameEngine,
        showHeaderBar: Bool = false,
        onDismiss: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.hostAudio = hostAudio
        self.engine = engine
        self.showHeaderBar = showHeaderBar
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            if showHeaderBar {
                StudioSheetHeader(title: "Host Studio", subtitle: "Voice and personality") {
                    Button("Done") {
                        stopAudition()
                        onDismiss?()
                    }
                    .buttonStyle(StudioGoldButtonStyle())
                    .keyboardShortcut(.cancelAction)
                }
            }

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Make the host your own")
                        .font(.system(size: 32, weight: .heavy))
                        .tracking(-1)
                    Text("Pick a voice, then hear how it sounds with your host’s style.")
                        .font(.system(size: 15))
                        .foregroundStyle(StudioPalette.workspaceMuted)
                }
                Spacer()
                Button("Stop audio", action: stopAudition)
                    .buttonStyle(StudioGlassButtonStyle())
                    .disabled(!previewAudio.isSpeaking && auditioningVoiceId == nil && !isAuditioningIntro)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 19)

            HStack(alignment: .top, spacing: 18) {
                ScrollView {
                    voiceDeckColumn
                }
                .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(StudioPalette.workspaceBorder))

                personaWorkshopColumn
                    .frame(minWidth: 375, maxWidth: .infinity, maxHeight: .infinity)
                    .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(StudioPalette.workspaceBorder))
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
        }
        .foregroundStyle(StudioPalette.workspaceText)
        .background(StudioPalette.workspace)
        .environment(\.colorScheme, .dark)
        .tint(StudioPalette.boardBlueTop)
        .onDisappear { stopAudition() }
        .onChange(of: engine.phase) { _, _ in stopAudition() }
        .onAppear {
            refreshStats()
            if settings.ttsProvider == .elevenLabs && settings.hasElevenLabsKey && fetchedVoices.isEmpty {
                fetchAccountVoices(silent: true)
            } else if settings.ttsProvider == .kokoro {
                kokoroRuntime.ensureReady(for: settings)
            }
        }
        .onChange(of: settings.ttsProvider) { _, newProvider in
            if newProvider == .kokoro {
                kokoroRuntime.ensureReady(for: settings)
            } else if newProvider == .elevenLabs && settings.hasElevenLabsKey && fetchedVoices.isEmpty {
                fetchAccountVoices(silent: true)
            }
        }
        .onChange(of: kokoroRuntime.liveVoices) { _, voices in
            if !voices.isEmpty {
                kokoroVoices = voices
            }
        }
    }

    // MARK: - Left Column: Voice Audition Deck

    private var voiceDeckColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Voice")
                    .font(.system(size: 22, weight: .heavy))
                Spacer()
                Toggle("Spoken host", isOn: $settings.hostVoiceEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Enable Spoken Host Voice")
            }

            // Voice Engine Switcher (ElevenLabs / OpenAI Audio / Kokoro Local / macOS)
            Picker("Voice provider", selection: $settings.ttsProvider) {
                Text("ElevenLabs").tag(TTSProviderKind.elevenLabs)
                Text("OpenAI").tag(TTSProviderKind.openAI)
                Text("Kokoro").tag(TTSProviderKind.kokoro)
                Text("macOS").tag(TTSProviderKind.system)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)

            if settings.ttsProvider == .elevenLabs {
                // API key quick bar
                HStack(spacing: 6) {
                    SecureField("ElevenLabs API Key", text: $settings.elevenLabsAPIKey)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    Link("Key ↗", destination: elevenLabsKeysURL)
                        .font(.caption.bold())
                }

                // Search + Refresh Account Voices
                HStack(spacing: 6) {
                    TextField("Filter voices (name, British, female...)", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    Button {
                        fetchAccountVoices(silent: false)
                    } label: {
                        if isFetchingVoices {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("Sync", systemImage: "arrow.clockwise")
                        }
                    }
                    .controlSize(.small)
                    .disabled(!settings.hasElevenLabsKey || isFetchingVoices)
                    .help("Load all voices (with free audio previews) from your ElevenLabs account")
                }
            } else if settings.ttsProvider == .openAI {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(settings.hasOpenAIAPIKey ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(settings.hasOpenAIAPIKey ? "OpenAI API Key Ready" : "OpenAI API Key Needed")
                            .font(.caption.bold())
                        Spacer()
                        Link("Get Key ↗", destination: openAIKeysURL)
                            .font(.caption.bold())
                    }
                    SecureField("OpenAI API Key (sk-...)", text: $settings.openAIAPIKey)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    Picker("Audio Model", selection: $settings.openAITTSModel) {
                        Text("gpt-audio-mini (Fast — Recommended)").tag("gpt-audio-mini")
                        Text("gpt-audio-1.5 (Highest Fidelity)").tag("gpt-audio-1.5")
                    }
                    .controlSize(.small)
                    Text("Expressive audio-native OpenAI voices steered by your host personality & cached on disk. (Requires an OpenAI API key; Sign in with ChatGPT OAuth is text-only.)")
                        .font(.caption2)
                        .foregroundStyle(StudioPalette.workspaceMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    TextField("Filter OpenAI voices (Cedar, Marin, British...)", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            } else if settings.ttsProvider == .kokoro {
                // Automatic Zero-Config Kokoro Local Engine status panel
                VStack(alignment: .leading, spacing: 6) {
                    switch kokoroRuntime.state {
                    case .ready(let managed, let voiceCount):
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 8, height: 8)
                            Text(kokoroReadyLabel(managed: managed, voiceCount: voiceCount))
                                .font(.caption.bold())
                            Spacer()
                            Button {
                                kokoroRuntime.ensureReady(for: settings)
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help("Refresh Kokoro server & voice list")
                        }

                    case .installing(let step, let progress):
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("Setting up Kokoro automatically...")
                                    .font(.caption.bold())
                                    .foregroundStyle(StudioPalette.gold)
                                Spacer()
                                Button("Cancel") {
                                    kokoroRuntime.cancelSetup()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            ProgressView(value: min(max(progress, 0.02), 1.0))
                                .tint(StudioPalette.gold)
                            Text(step)
                                .font(.caption2)
                                .foregroundStyle(StudioPalette.workspaceMuted)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("One-time automatic install (~196 MB). macOS Speech plays smoothly until ready.")
                                .font(.caption2)
                                .foregroundStyle(StudioPalette.workspaceMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .background(StudioPalette.gold.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                    case .checking, .starting:
                        let stepText: String = {
                            if case .starting(let s) = kokoroRuntime.state { return s }
                            return "Checking local Kokoro voice engine..."
                        }()
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(stepText)
                                .font(.caption.bold())
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                        }
                        .padding(7)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                    case .failed(let message):
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Circle().fill(Color.orange).frame(width: 8, height: 8)
                                Text("Kokoro Setup Paused")
                                    .font(.caption.bold())
                                Spacer()
                                Button("Retry Setup") {
                                    kokoroRuntime.ensureReady(for: settings)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            }
                            Text(message)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))

                    case .idle:
                        HStack(spacing: 6) {
                            Circle().fill(Color.secondary).frame(width: 8, height: 8)
                            Text(isLocalKokoro ? "Kokoro Local ($0, automatic setup)" : "Kokoro server")
                                .font(.caption.bold())
                            Spacer()
                            Button("Start Kokoro") {
                                kokoroRuntime.ensureReady(for: settings)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }
                    }

                    TextField("Filter Kokoro voices (Michael, British, female...)", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            } else {
                Text("Using macOS built-in System Voice (offline, zero setup). Switch to Kokoro Local or ElevenLabs anytime for studio-grade neural voices.")
                    .font(.caption)
                    .foregroundStyle(StudioPalette.workspaceMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Scrollable Voice Cards
            if settings.ttsProvider != .system {
                LazyVStack(spacing: 6) {
                    ForEach(displayedVoices) { voice in
                        voiceCard(voice)
                    }
                }
            } else {
                Button("Preview macOS voice") { auditionCurrentHostIntro() }
                    .buttonStyle(StudioGlassButtonStyle())
            }

            Divider()

            // Always-Visible Delivery Speed Control
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("Delivery Speed", systemImage: "gauge.with.needle.fill")
                        .font(.caption.bold())
                    Spacer()
                    Text(String(format: "%.2f×", settings.voiceSpeed))
                        .font(.caption.bold())
                        .monospacedDigit()
                        .foregroundStyle(StudioPalette.gold)
                    if abs(settings.voiceSpeed - 1.0) > 0.01 {
                        Button("Reset") {
                            engine.updateHostSpeechSpeed(1.0)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption2.bold())
                    }
                }
                Slider(value: Binding(
                    get: { settings.voiceSpeed },
                    set: {
                        engine.updateHostSpeechSpeed($0)
                        hostAudio.setLivePlaybackRate($0)
                    }
                ), in: 0.85...1.35, step: 0.05)
                    .controlSize(.small)
                HStack(spacing: 6) {
                    ForEach([0.90, 1.00, 1.10, 1.20, 1.30], id: \.self) { pace in
                        Button(String(format: "%.2g×", pace)) {
                            engine.updateHostSpeechSpeed(pace)
                            hostAudio.setLivePlaybackRate(pace)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    Spacer()
                }
            }

            // Expandable Voice Tuning & Cache
            DisclosureGroup("Voice Tuning, Model & Audio Cache (\(audioCacheStats.clipCount) clips)", isExpanded: $showAdvancedVoiceTuning) {
                VStack(alignment: .leading, spacing: 8) {
                    if settings.ttsProvider == .kokoro {
                        HStack {
                            Text("Voice / Blend").font(.caption).foregroundStyle(StudioPalette.workspaceMuted)
                            TextField("e.g. am_michael or am_michael(2)+bm_george(1)", text: $settings.kokoroVoiceId)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                        }
                        HStack {
                            Text("Server URL").font(.caption).foregroundStyle(StudioPalette.workspaceMuted)
                            TextField("http://127.0.0.1:8880", text: $settings.kokoroBaseURL)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                            Button("Connect") {
                                kokoroRuntime.ensureReady(for: settings)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        HStack(spacing: 6) {
                            Button("Built-in :8880") {
                                settings.kokoroBaseURL = "http://127.0.0.1:8880"
                                settings.kokoroModel = "kokoro"
                                kokoroRuntime.ensureReady(for: settings)
                            }
                            Button("MLX :8000") {
                                settings.kokoroBaseURL = "http://127.0.0.1:8000"
                                settings.kokoroModel = "mlx-community/Kokoro-82M-bf16"
                                kokoroRuntime.ensureReady(for: settings)
                            }
                            if kokoroRuntime.isRuntimeInstalled {
                                Button("Reinstall") {
                                    kokoroRuntime.ensureReady(for: settings, forceReinstall: true)
                                }
                                Button("Remove Models", role: .destructive) {
                                    kokoroRuntime.uninstallRuntime()
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        HStack {
                            Text("Model").font(.caption).foregroundStyle(StudioPalette.workspaceMuted)
                            TextField("kokoro", text: $settings.kokoroModel)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                        }
                        Text("Tip: Supports custom voice blends like am_michael(2)+bm_george(1). Peril auto-installs and manages Kokoro locally, or connects to an existing server if one is already running.")
                            .font(.caption2)
                            .foregroundStyle(StudioPalette.workspaceMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if settings.ttsProvider == .openAI {
                        HStack {
                            Text("Voice").font(.caption).foregroundStyle(StudioPalette.workspaceMuted)
                            TextField("cedar", text: $settings.openAITTSVoiceId)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                        }
                        HStack {
                            Text("Model").font(.caption).foregroundStyle(StudioPalette.workspaceMuted)
                            TextField("gpt-audio-mini", text: $settings.openAITTSModel)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                        }
                        Text("Uses OpenAI Chat Completions audio output steered by your Host Personality above — cached permanently by voice + persona + clue.")
                            .font(.caption2)
                            .foregroundStyle(StudioPalette.workspaceMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if settings.ttsProvider == .elevenLabs {
                        HStack {
                            Text("Voice ID").font(.caption).foregroundStyle(StudioPalette.workspaceMuted)
                            TextField("Voice ID", text: $settings.elevenLabsVoiceId)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                        }

                        Picker("Model", selection: $settings.elevenLabsModelId) {
                            Text("Flash v2.5 (~75ms, Fastest)").tag("eleven_flash_v2_5")
                            Text("Turbo v2.5 (Balanced)").tag("eleven_turbo_v2_5")
                            Text("Multilingual v2 (Richest)").tag("eleven_multilingual_v2")
                        }
                        .controlSize(.small)

                        sliderRow("Stability", value: $settings.voiceStability, range: 0.1...1.0)
                        sliderRow("Similarity", value: $settings.voiceSimilarityBoost, range: 0.1...1.0)
                        sliderRow("Expressiveness", value: $settings.voiceStyle, range: 0.0...0.8)
                    }

                    HStack {
                        Text("Cache: \(audioCacheStats.clipCount) clips (\(ByteCountFormatter.string(fromByteCount: audioCacheStats.totalBytes, countStyle: .file)))")
                            .font(.caption2)
                            .foregroundStyle(StudioPalette.workspaceMuted)
                        Spacer()
                        Button("Clear Cache") {
                            ElevenLabsService.clearCache(in: settings.audioCacheDirectory)
                            refreshStats()
                        }
                        .controlSize(.mini)
                        .disabled(audioCacheStats.clipCount == 0)
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption.bold())
        }
        .padding(14)
    }

    private var activeVoiceId: String {
        switch settings.ttsProvider {
        case .kokoro: return settings.kokoroVoiceId
        case .openAI: return settings.openAITTSVoiceId
        case .elevenLabs, .system: return settings.elevenLabsVoiceId
        }
    }

    private func selectVoiceId(_ id: String) {
        switch settings.ttsProvider {
        case .kokoro:
            settings.kokoroVoiceId = id
        case .openAI:
            settings.openAITTSVoiceId = id
        case .elevenLabs, .system:
            settings.elevenLabsVoiceId = id
        }
    }

    private var isLocalKokoro: Bool {
        ElevenLabsService.kokoroSpeechEndpointURL(from: settings.kokoroBaseURL).map(KokoroRuntimeManager.isLocalEndpoint) ?? false
    }

    private func kokoroReadyLabel(managed: Bool, voiceCount: Int) -> String {
        guard isLocalKokoro else { return "Kokoro server connected" }
        if managed {
            return "Built-in Kokoro Ready ($0 • \(max(voiceCount, ElevenLabsVoice.kokoroPresets.count)) voices)"
        }
        return "Kokoro Local Connected ($0)"
    }

    private func voiceCard(_ voice: ElevenLabsVoice) -> some View {
        let isSelected = activeVoiceId == voice.id
        let isPlayingThis = auditioningVoiceId == voice.id
        let hasFreePreview = settings.ttsProvider == .kokoro ? isLocalKokoro : voice.previewURL?.isEmpty == false

        return HStack(spacing: 10) {
            // One-click Preview Play / Stop button
            Button {
                if isPlayingThis {
                    stopAudition()
                } else {
                    auditionVoice(voice, useHostIntro: false)
                }
            } label: {
                Image(systemName: isPlayingThis ? "stop.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderedProminent)
            .tint(isPlayingThis ? .orange : (isSelected ? .green : .accentColor))
            .clipShape(Circle())
            .help(hasFreePreview ? "Play free built-in voice preview (0 credits)" : "Preview this voice")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(voice.name)
                        .font(.callout.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    if isSelected {
                        Text("Selected")
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.20), in: Capsule())
                            .foregroundStyle(StudioPalette.workspaceSuccess)
                    }
                    if hasFreePreview {
                        Text(settings.ttsProvider == .kokoro ? "LOCAL $0" : "FREE SAMPLE")
                            .font(.system(size: 8, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.14), in: Capsule())
                            .foregroundStyle(StudioPalette.workspaceText)
                    }
                }
                if !voice.badgeSummary.isEmpty {
                    Text(voice.badgeSummary)
                        .font(.caption2.bold())
                        .foregroundStyle(StudioPalette.workspaceMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(voice.description)
                    .font(.caption2)
                    .foregroundStyle(StudioPalette.workspaceMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            // Audition THIS voice speaking your actual host persona's intro!
            Button {
                selectVoiceId(voice.id)
                auditionVoice(voice, useHostIntro: true)
            } label: {
                Image(systemName: "theatermasks")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Cast \(voice.name) & read \(settings.hostName)'s in-character intro")
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? StudioPalette.boardBlueTop : StudioPalette.workspace)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? StudioPalette.boardBlueTop : StudioPalette.workspaceBorder)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectVoiceId(voice.id)
        }
    }

    // MARK: - Right Column: Host Identity & Personality Workshop

    private var personaWorkshopColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Personality").font(.system(size: 22, weight: .heavy))
                // Live On-Air Casting Card
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(personaEmoji(settings.hostPersonaPreset))
                                    .font(.title2)
                                Text(settings.hostName.isEmpty ? "Unnamed Host" : settings.hostName)
                                    .font(.title3.bold())
                                Text("• \(settings.hostPersonaPreset.displayName)")
                                    .font(.caption.bold())
                                    .foregroundStyle(StudioPalette.workspaceMuted)
                            }
                            Text("Voice: \(activeVoiceDisplayName)")
                                .font(.caption)
                                .foregroundStyle(StudioPalette.workspaceMuted)
                        }
                        Spacer()
                        Button {
                            auditionCurrentHostIntro()
                        } label: {
                            Label(isAuditioningIntro ? "Playing preview…" : "Preview opening", systemImage: "play.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isAuditioningIntro)
                    }

                    if let status = statusBanner {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(StudioPalette.workspaceText)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 8))
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .background(StudioPalette.workspace, in: RoundedRectangle(cornerRadius: 10))

                // Persona Preset Cards Grid
                VStack(alignment: .leading, spacing: 6) {
                    Text("Host style")
                        .font(.caption.bold())
                        .foregroundStyle(StudioPalette.workspaceMuted)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                        ForEach(HostPersonaPreset.allCases) { preset in
                            let selected = settings.hostPersonaPreset == preset
                            Button {
                                settings.applyHostPreset(preset)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(personaEmoji(preset))
                                    Text(preset.displayName)
                                        .font(.caption.bold())
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Name & Intro Toggle
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Host Name")
                            .font(.caption.bold())
                            .foregroundStyle(StudioPalette.workspaceMuted)
                        TextField("e.g. Alex, Barnabas, Captain Sterling", text: $settings.hostName)
                            .textFieldStyle(.roundedBorder)
                    }
                    Toggle("Introduce at Game Start", isOn: $settings.hostIntroEnabled)
                        .padding(.top, 16)
                }

                // Host Background
                VStack(alignment: .leading, spacing: 4) {
                    Text("Background")
                        .font(.caption.bold())
                        .foregroundStyle(StudioPalette.workspaceMuted)
                    TextEditor(text: $settings.hostBackground)
                        .font(.callout)
                        .frame(minHeight: 58, maxHeight: 74)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                }

                // Personality & Delivery Style + Quick Flavor Chips
                VStack(alignment: .leading, spacing: 6) {
                    Text("Personality and delivery")
                        .font(.caption.bold())
                        .foregroundStyle(StudioPalette.workspaceMuted)
                    TextEditor(text: $settings.hostPersonality)
                        .font(.callout)
                        .frame(minHeight: 64, maxHeight: 84)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25), lineWidth: 1))

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 6)], spacing: 6) {
                        ForEach(flavorChips, id: \.label) { chip in
                            Button(chip.label) {
                                appendPersonalitySnippet(chip.snippet)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }

                // Smart-Model Broadcast Prompt Compiler (User Prompt + Jeopardy! Transcript Research)
                DisclosureGroup("Advanced prompt editor") {
                    smartHostPromptCard.padding(.top, 8)
                }

                Divider()

                // Quick Sample Audition Bar
                VStack(alignment: .leading, spacing: 6) {
                    Text("Quick Line Audition")
                        .font(.caption.bold())
                        .foregroundStyle(StudioPalette.workspaceMuted)
                    HStack(spacing: 6) {
                        TextField("Type any line to hear \(activeVoiceDisplayName) read it...", text: $customAuditionLine)
                            .textFieldStyle(.roundedBorder)
                        Button("Speak") {
                            let line = customAuditionLine.trimmingCharacters(in: .whitespacesAndNewlines)
                            speakSampleText(line.isEmpty ? settings.activeHostProfile.fallbackIntro(boardTitle: engine.selectedBoard.title) : line)
                        }
                        .disabled(isAuditioningIntro)
                    }
                    HStack(spacing: 6) {
                        Button("Sample: Daily Double") {
                            let line = settings.activeHostProfile.fallbackDailyDoubleIntro(playerName: "Sam", category: "WORLD CAPITALS", maxWager: 2000)
                            customAuditionLine = line
                            speakSampleText(line)
                        }
                        Button("Sample: Correct + Tidbit") {
                            let line = "Yes—opened in 1889 for the World's Fair. Your board, Sam."
                            customAuditionLine = line
                            speakSampleText(line)
                        }
                        Button("Sample: Be More Specific") {
                            let line = "Be more specific, Sam."
                            customAuditionLine = line
                            speakSampleText(line)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            .padding(14)
        }
    }

    // MARK: - Helpers & Actions

    private var displayedVoices: [ElevenLabsVoice] {
        // Merge fetched account voices (which include free preview_urls!) with recommended presets, deduplicating by ID
        var merged: [ElevenLabsVoice] = []
        var seen = Set<String>()
        let fetchedById = Dictionary(uniqueKeysWithValues: fetchedVoices.map { ($0.id, $0) })

        if settings.ttsProvider == .openAI {
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return ElevenLabsVoice.openAIPresets }
            return ElevenLabsVoice.openAIPresets.filter {
                $0.name.lowercased().contains(q)
                || $0.id.lowercased().contains(q)
                || $0.description.lowercased().contains(q)
                || ($0.accent?.lowercased().contains(q) ?? false)
                || ($0.gender?.lowercased().contains(q) ?? false)
            }
        }

        if settings.ttsProvider == .kokoro {
            var merged: [ElevenLabsVoice] = []
            var seen = Set<String>()
            for preset in ElevenLabsVoice.kokoroPresets {
                merged.append(preset)
                seen.insert(preset.id.lowercased())
            }
            let liveList = kokoroRuntime.liveVoices.isEmpty ? kokoroVoices : kokoroRuntime.liveVoices
            for live in liveList where !seen.contains(live.id.lowercased()) {
                merged.append(live)
                seen.insert(live.id.lowercased())
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return merged }
            return merged.filter {
                $0.name.lowercased().contains(q)
                || $0.id.lowercased().contains(q)
                || $0.description.lowercased().contains(q)
                || ($0.accent?.lowercased().contains(q) ?? false)
                || ($0.gender?.lowercased().contains(q) ?? false)
            }
        }

        for preset in ElevenLabsVoice.recommendedPresets {
            if let live = fetchedById[preset.id] {
                // Keep our rich host description while attaching the live free preview_url!
                merged.append(ElevenLabsVoice(
                    id: preset.id,
                    name: live.name,
                    description: preset.description,
                    category: live.category ?? preset.category,
                    accent: live.accent ?? preset.accent,
                    gender: live.gender ?? preset.gender,
                    previewURL: live.previewURL
                ))
            } else {
                merged.append(preset)
            }
            seen.insert(preset.id)
        }
        for v in fetchedVoices where !seen.contains(v.id) {
            merged.append(v)
            seen.insert(v.id)
        }

        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return merged }
        return merged.filter {
            $0.name.lowercased().contains(q)
            || $0.description.lowercased().contains(q)
            || ($0.accent?.lowercased().contains(q) ?? false)
            || ($0.gender?.lowercased().contains(q) ?? false)
            || ($0.category?.lowercased().contains(q) ?? false)
        }
    }

    private var activeVoiceDisplayName: String {
        if settings.ttsProvider == .system {
            return "macOS System Voice"
        }
        if let found = displayedVoices.first(where: { $0.id == activeVoiceId }) {
            switch settings.ttsProvider {
            case .kokoro: return "\(found.name) (Kokoro Local)"
            case .openAI: return "\(found.name) (OpenAI Audio)"
            case .elevenLabs, .system: return found.name
            }
        }
        if settings.ttsProvider == .kokoro {
            return "\(settings.kokoroVoiceId) (Kokoro Local)"
        }
        if settings.ttsProvider == .openAI {
            return settings.hasOpenAIAPIKey ? "\(settings.openAITTSVoiceId.capitalized) (OpenAI Audio)" : "macOS System Voice (Fallback)"
        }
        return settings.hasElevenLabsKey ? settings.elevenLabsVoiceId : "macOS System Voice (Fallback)"
    }

    private func personaEmoji(_ preset: HostPersonaPreset) -> String {
        switch preset {
        case .classic: return "🎙️"
        case .ghost: return "👻"
        case .pirate: return "🏴‍☠️"
        case .rhyming: return "🎭"
        case .noir: return "🕵️"
        case .shakespeare: return "🪶"
        case .custom: return "✨"
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption2).foregroundStyle(StudioPalette.workspaceMuted)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue)).font(.caption2.monospacedDigit())
            }
            Slider(value: value, in: range).controlSize(.small)
        }
    }

    private func appendPersonalitySnippet(_ snippet: String) {
        if settings.hostPersonality.localizedCaseInsensitiveContains(snippet) { return }
        let trimmed = settings.hostPersonality.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.hostPersonality = trimmed.isEmpty ? snippet : "\(trimmed) \(snippet)"
    }

    private func refreshStats() {
        audioCacheStats = ElevenLabsService.cacheStats(in: settings.audioCacheDirectory)
    }

    private func stopAudition() {
        auditionTask?.cancel()
        auditionTask = nil
        previewAudio.stop()
        auditioningVoiceId = nil
        isAuditioningIntro = false
    }

    private func fetchAccountVoices(silent: Bool) {
        guard settings.hasElevenLabsKey, !isFetchingVoices else { return }
        isFetchingVoices = true
        if !silent { statusBanner = "Loading voices & free samples from ElevenLabs..." }
        let key = settings.elevenLabsAPIKey
        Task {
            do {
                let voices = try await elevenLabs.fetchVoices(apiKey: key)
                await MainActor.run {
                    isFetchingVoices = false
                    fetchedVoices = voices
                    if !silent { statusBanner = "Loaded \(voices.count) voices from your ElevenLabs account (click ▶ on any voice to audition)." }
                }
            } catch {
                await MainActor.run {
                    isFetchingVoices = false
                    if !silent { statusBanner = "Could not load voices: \(error.localizedDescription)" }
                }
            }
        }
    }

    private func auditionVoice(_ voice: ElevenLabsVoice, useHostIntro: Bool) {
        stopAudition()
        auditioningVoiceId = voice.id

        // If user clicked ▶ and we have a free built-in ElevenLabs sample URL, play it instantly (0 credits!)
        if !useHostIntro, let previewURL = voice.previewURL, !previewURL.isEmpty {
            statusBanner = "Auditioning \(voice.name)'s free voice sample..."
            let cacheDir = settings.audioCacheDirectory
            auditionTask = Task {
                do {
                    let mp3 = try await elevenLabs.fetchPreviewAudio(from: previewURL, voiceId: voice.id, cacheDirectory: cacheDir)
                    guard !Task.isCancelled else { return }
                    await previewAudio.playPreviewMP3(mp3, rate: settings.voiceSpeed)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        if auditioningVoiceId == voice.id { auditioningVoiceId = nil }
                    }
                } catch {
                    // Fallback to synthesizing a short line with this voice
                    await speakWithSpecificVoice(voiceId: voice.id, voiceName: voice.name, text: "Good evening, and welcome to Peril! Here are tonight's categories.")
                }
            }
            return
        }

        // Synthesize in-character host intro (or short classic sample) with this specific voice
        let profile = settings.activeHostProfile
        let llmCfg = settings.makeActiveLLMConfig()
        let boardTitle = engine.selectedBoard.title
        auditionTask = Task {
            let line: String
            if useHostIntro {
                await MainActor.run { statusBanner = "Writing \(profile.name)'s intro for \(voice.name)..." }
                line = await judgeService.generateHostIntro(
                    hostProfile: profile,
                    boardTitle: boardTitle,
                    llmConfig: llmCfg.isConfigured ? llmCfg : nil
                )
            } else {
                line = "Good evening, I'm \(profile.name), and welcome to Peril!"
            }
            await speakWithSpecificVoice(voiceId: voice.id, voiceName: voice.name, text: line)
        }
    }

    private func auditionCurrentHostIntro() {
        stopAudition()
        isAuditioningIntro = true
        let smartCfg = settings.makeSmartPromptSynthesisLLMConfig()
        let needsCompile = !settings.isHostPromptCompiledForCurrentProfile && smartCfg != nil
        let rawProfile = settings.rawHostProfile
        let smartLabel = settings.smartPromptSynthesizerDisplayLabel
        let llmCfg = settings.makeActiveLLMConfig()
        let boardTitle = engine.selectedBoard.title
        let voiceId = activeVoiceId
        let voiceName = activeVoiceDisplayName
        statusBanner = needsCompile
            ? "Combining \(rawProfile.name)'s prompt with Jeopardy! transcript craft via \(smartLabel)..."
            : "Writing \(rawProfile.name)'s in-character intro..."

        auditionTask = Task {
            if needsCompile, let smartCfg {
                if let compiled = try? await promptSynthesizer.synthesize(
                    profile: rawProfile,
                    smartLLMConfig: smartCfg,
                    sourceModelLabel: smartLabel
                ) {
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        if settings.rawHostProfile.personaSourceSignature == rawProfile.personaSourceSignature {
                            settings.applyCompiledHostPersona(compiled, for: rawProfile)
                        }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            let activeProfile = await MainActor.run { settings.activeHostProfile }
            await MainActor.run { statusBanner = "Writing \(activeProfile.name)'s in-character intro..." }
            let line = await judgeService.generateHostIntro(
                hostProfile: activeProfile,
                boardTitle: boardTitle,
                llmConfig: llmCfg.isConfigured ? llmCfg : nil
            )
            await speakWithSpecificVoice(voiceId: voiceId, voiceName: voiceName, text: line)
            guard !Task.isCancelled else { return }
            await MainActor.run { isAuditioningIntro = false }
        }
    }

    private var smartHostPromptCard: some View {
        let isCompiled = settings.isHostPromptCompiledForCurrentProfile
        let hasSmartModel = settings.makeSmartPromptSynthesisLLMConfig() != nil
        let badgeText: String = isCompiled
            ? "COMPILED"
            : (hasSmartModel ? "NEEDS COMPILE" : "BUILT-IN TEMPLATE")
        let badgeColor: Color = isCompiled ? .green : (hasSmartModel ? .orange : .secondary)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Broadcast Prompt Compiler", systemImage: "sparkles")
                    .font(.caption.bold())
                Text(badgeText)
                    .font(.system(size: 9, weight: .black))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(badgeColor.opacity(0.18), in: Capsule())
                    .foregroundStyle(badgeColor)
                Spacer()
                if isCompiled {
                    Button("Reset") {
                        settings.clearCompiledHostPersona()
                        statusBanner = "Cleared compiled host prompt; using built-in broadcast template until recompiled."
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                Button {
                    synthesizeHostPromptWithSmartModel()
                } label: {
                    if isSynthesizingPrompt {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("Compiling...")
                        }
                    } else {
                        Label(isCompiled ? "Recompile" : "Compile with Smart Model", systemImage: "wand.and.stars")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .disabled(!hasSmartModel || isSynthesizingPrompt)
            }

            Text(isCompiled
                 ? "Fused your host prompt with Jeopardy! transcript craft (brisk ~6-word rulings, earned banter, no-spoiler misses) using \(settings.compiledHostPersonaModel)."
                 : (hasSmartModel
                    ? "Combines your host notes above with researched Jeopardy! broadcast craft using \(settings.smartPromptSynthesizerDisplayLabel). Also compiles automatically when a game starts."
                    : "Configure an AI model in Settings to let a smart model synthesize your custom host prompt with Jeopardy! transcript craft. Currently using the built-in broadcast template."))
                .font(.caption2)
                .foregroundStyle(StudioPalette.workspaceMuted)
                .fixedSize(horizontal: false, vertical: true)

            DisclosureGroup("View Active Broadcast Prompt", isExpanded: $showCompiledPromptPreview) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(settings.activeHostProfile.effectivePersonaInstructions)
                        .font(.caption2)
                        .foregroundStyle(.primary.opacity(0.92))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Voice Direction: \(settings.activeHostProfile.effectiveVoiceDirection)")
                        .font(.caption2)
                        .foregroundStyle(StudioPalette.workspaceMuted)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(StudioPalette.workspace, in: RoundedRectangle(cornerRadius: 8))
            }
            .font(.caption2.bold())
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isCompiled ? Color.green.opacity(0.32) : Color.secondary.opacity(0.20), lineWidth: 1)
        )
    }

    private func synthesizeHostPromptWithSmartModel() {
        guard !isSynthesizingPrompt, let smartCfg = settings.makeSmartPromptSynthesisLLMConfig() else { return }
        let rawProfile = settings.rawHostProfile
        let smartLabel = settings.smartPromptSynthesizerDisplayLabel
        isSynthesizingPrompt = true
        statusBanner = "Synthesizing \(rawProfile.name)'s broadcast host prompt with \(smartLabel)..."

        Task {
            do {
                let compiled = try await promptSynthesizer.synthesize(
                    profile: rawProfile,
                    smartLLMConfig: smartCfg,
                    sourceModelLabel: smartLabel
                )
                await MainActor.run {
                    isSynthesizingPrompt = false
                    if settings.rawHostProfile.personaSourceSignature == rawProfile.personaSourceSignature {
                        settings.applyCompiledHostPersona(compiled, for: rawProfile)
                        showCompiledPromptPreview = true
                        statusBanner = "Compiled \(rawProfile.name)'s broadcast host prompt with \(compiled.sourceModel)."
                    } else {
                        statusBanner = "Host notes changed during compilation—click Compile again to update."
                    }
                }
            } catch {
                await MainActor.run {
                    isSynthesizingPrompt = false
                    statusBanner = "Prompt synthesis failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func speakSampleText(_ text: String) {
        stopAudition()
        isAuditioningIntro = true
        let voiceId = activeVoiceId
        let voiceName = activeVoiceDisplayName
        auditionTask = Task {
            await speakWithSpecificVoice(voiceId: voiceId, voiceName: voiceName, text: text)
            guard !Task.isCancelled else { return }
            await MainActor.run { isAuditioningIntro = false }
        }
    }

    private func speakWithSpecificVoice(voiceId: String, voiceName: String, text: String) async {
        guard !Task.isCancelled else { return }
        await MainActor.run { statusBanner = "Voice preview · \(voiceName): \"\(text)\"" }
        let cfg = settings.makeActiveTTSConfig(overrideVoiceId: voiceId)
        _ = await previewAudio.speak(text, enabled: true, config: cfg)
        guard !Task.isCancelled else { return }
        await MainActor.run {
            if auditioningVoiceId == voiceId { auditioningVoiceId = nil }
            if let err = previewAudio.lastTTSError {
                statusBanner = "\(cfg.provider.displayName) error (used macOS fallback): \(err)"
            }
            refreshStats()
        }
    }
}
