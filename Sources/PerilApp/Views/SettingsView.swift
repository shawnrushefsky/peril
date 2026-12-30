import AppKit
import SwiftUI

public struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject public var settings: SettingsStore
    @ObservedObject public var server: LocalGameServer
    public let hostAudio: HostAudioService
    public let engine: GameEngine

    @ObservedObject private var costHistory = APICostHistory.shared

    @State private var fetchedVoices: [ElevenLabsVoice] = []
    @State private var fetchedModels: [String] = []
    @State private var voiceStatus: String?
    @State private var llmStatus: String?
    @State private var isTestingVoice = false
    @State private var isTestingLLM = false
    @State private var isFetchingModels = false
    @State private var isSigningInChatGPT = false
    @State private var chatGPTAuthStatus: String? = nil
    @State private var chatGPTAuthIsError = false
    @State private var chatGPTSignInTask: Task<Void, Never>?
    @State private var basetenCLIStatus: BasetenCLIAuthStatus? = nil
    @State private var isInstallingBasetenCLI = false
    @State private var isSigningInBasetenCLI = false
    @State private var basetenCLITask: Task<Void, Never>?
    @State private var localServerReachable: Bool? = nil
    @State private var isDownloadingLocalModel = false
    @State private var localDownloadStatus: String? = nil
    @State private var localDownloadProgress: Double? = nil
    @State private var localDownloadTask: Task<Void, Never>?
    @State private var isGeneratingAudioPack = false
    @State private var audioPackStatus: String?
    @State private var customCuePresence: [SoundCue: Bool] = [:]
    @State private var audioCacheStats: AudioCacheStats = AudioCacheStats(clipCount: 0, totalBytes: 0)
    @State private var genCacheStats: GenerativeCacheStats = GenerativeCacheStats(judgeEntries: 0, cluePolishEntries: 0, totalBytes: 0)
    @State private var mcpCopyFeedback: String? = nil

    private let elevenLabs = ElevenLabsService()
    private let studioAudioGen = StudioAudioGenerator()
    private let llmClient = LLMClient()
    private let chatGPTOAuth = ChatGPTOAuthService()
    private let basetenCLI = BasetenCLIService()
    private let judgeService = JudgeService()

    private let elevenLabsKeysURL = URL(string: "https://elevenlabs.io/app/developers/api-keys")!
    private let groqKeysURL = URL(string: "https://console.groq.com/keys")!

    private enum Area: String, CaseIterable, Identifiable {
        case voice = "Host voice"
        case answers = "Answers and board writing"
        case rules = "Play rules and sound"
        case devices = "Displays and devices"
        case costs = "API costs"

        var id: Self { self }
        var icon: String {
            switch self {
            case .voice: return "waveform"
            case .answers: return "checkmark.bubble"
            case .rules: return "slider.horizontal.3"
            case .devices: return "tv"
            case .costs: return "dollarsign.circle"
            }
        }
    }

    @State private var area: Area = .rules

    public var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: "Settings", subtitle: "Changes save automatically.") {
                Button("Done") { dismiss() }
                    .buttonStyle(StudioGoldButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Area.allCases) { item in
                            Button {
                                area = item
                            } label: {
                                Label(item.rawValue, systemImage: item.icon)
                                    .font(.system(size: 14, weight: item == area ? .bold : .medium))
                                    .foregroundStyle(item == area ? StudioPalette.gold : StudioPalette.workspaceText)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(item == area ? StudioPalette.workspacePanel : .clear, in: RoundedRectangle(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(item == area ? .isSelected : [])
                        }
                    }
                    .padding(13)
                }
                .frame(width: 205)
                .background(StudioPalette.workspace)

                VStack(spacing: 0) {
                    if area != .voice {
                        Text(area.rawValue)
                            .font(.system(size: 27, weight: .heavy))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 24)
                            .padding(.top, 20)
                            .padding(.bottom, 8)
                    }
                    switch area {
                    case .voice:
                        HostStudioView(settings: settings, hostAudio: hostAudio, engine: engine)
                    case .answers:
                        aiJudgeTab
                    case .rules:
                        rulesTab
                    case .devices:
                        networkTab
                    case .costs:
                        apiCostsTab
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioPalette.workspacePanel)
            }
        }
        .foregroundStyle(StudioPalette.workspaceText)
        .tint(StudioPalette.boardBlueTop)
        .preferredColorScheme(.dark)
        .frame(minWidth: 970, idealWidth: 1040, minHeight: 650, idealHeight: 710)
        .onAppear {
            refreshCacheStats()
            if settings.llmProvider.isLocal {
                probeActiveLocalServer()
            } else if settings.llmProvider == .custom {
                autoDiscoverBasetenIfApplicable(silent: true)
            }
        }
    }

    private var apiCostsTab: some View {
        Form {
            Section {
                Text("Estimates use observed usage and published API rates in USD. Free tiers, plan credits, and negotiated rates can change what you pay.")
                Text("Local processing, cached results, and built-in sounds have no API cost.")
                    .foregroundStyle(.secondary)
            }

            ForEach(APICostActivity.allCases, id: \.self) { activity in
                Section(activity.rawValue) {
                    if let summary = costHistory.activities[activity] {
                        LabeledContent("Tracked total", value: summary.total.label)
                            .monospacedDigit()
                        if summary.total.unpricedRequests > 0 {
                            Text("Some requests lack usage data or a published rate.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if summary.total.planRequests > 0 {
                            Text("ChatGPT plan usage is tracked without a per-request API charge.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        DisclosureGroup("Recent activity") {
                            ForEach(summary.recent) { entry in
                                LabeledContent {
                                    Text(entry.cost.label).monospacedDigit()
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title)
                                        Text(entry.date, format: .dateTime.month().day().hour().minute())
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } else {
                        Text("No activity recorded yet.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func refreshCacheStats() {
        audioCacheStats = ElevenLabsService.cacheStats(in: settings.audioCacheDirectory)
        genCacheStats = GenerativeCache.shared.stats()
        var presence: [SoundCue: Bool] = [:]
        for spec in StudioAudioGenerator.studioPackSpecs {
            presence[spec.cue] = StudioAudioGenerator.hasCachedCustomAudio(for: spec.cue, in: settings.customSoundsDirectory)
        }
        customCuePresence = presence
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Host Voice (ElevenLabs)

    private var hostVoiceTab: some View {
        Form {
            Section("Host Persona & Identity") {
                Picker("Host Style Preset", selection: Binding(
                    get: { settings.hostPersonaPreset },
                    set: { settings.applyHostPreset($0) }
                )) {
                    ForEach(HostPersonaPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                HStack {
                    TextField("Host Name (e.g. Alex, Captain Sterling, Barnabas)", text: $settings.hostName)
                        .textFieldStyle(.roundedBorder)
                    Toggle("Self-Intro at Start", isOn: $settings.hostIntroEnabled)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Host Background")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    TextField("Who is your host?", text: $settings.hostBackground, axis: .vertical)
                        .lineLimit(2...4)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Personality & Delivery Style (Always Jeopardy Host Framing)")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    TextField("e.g. Always rhyme in crisp couplets, spooky Victorian ghost wit, pirate banter...", text: $settings.hostPersonality, axis: .vertical)
                        .lineLimit(2...4)
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Button {
                        testHostIntro()
                    } label: {
                        Label(isTestingVoice ? "Speaking..." : "Test Host Intro", systemImage: "person.wave.2.fill")
                    }
                    .disabled(isTestingVoice)
                    Text("Speaks an in-character introduction as \(settings.hostName.isEmpty ? "Host" : settings.hostName).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Host Voice Engine (ElevenLabs / OpenAI Audio / Kokoro Local / macOS)") {
                Toggle("Enable Spoken Host Voice", isOn: $settings.hostVoiceEnabled)

                Picker("TTS Provider", selection: $settings.ttsProvider) {
                    ForEach(TTSProviderKind.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .pickerStyle(.segmented)

                if settings.ttsProvider == .openAI {
                    HStack {
                        SecureField("OpenAI API Key (sk-...)", text: $settings.openAIAPIKey)
                            .textFieldStyle(.roundedBorder)
                        Link("Get Key ↗", destination: LLMProviderKind.openai.apiKeyURL)
                            .font(.callout.bold())
                    }

                    Picker("OpenAI Audio Voice", selection: $settings.openAITTSVoiceId) {
                        ForEach(ElevenLabsVoice.openAIPresets) { v in
                            Text("\(v.name) — \(v.description)").tag(v.id)
                        }
                    }

                    Picker("OpenAI Audio Model", selection: $settings.openAITTSModel) {
                        Text("gpt-audio-mini (Fast — Recommended)").tag("gpt-audio-mini")
                        Text("gpt-audio-1.5 (Highest Fidelity)").tag("gpt-audio-1.5")
                    }

                    Text("Uses OpenAI's audio-native Chat Completions models steered by your host personality and cached on disk. Requires a standard OpenAI API key (`sk-...`).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if settings.ttsProvider == .kokoro {
                    HStack {
                        TextField("Kokoro Server URL", text: $settings.kokoroBaseURL)
                            .textFieldStyle(.roundedBorder)
                        Button("FastAPI :8880") {
                            settings.kokoroBaseURL = "http://127.0.0.1:8880"
                            settings.kokoroModel = "kokoro"
                        }
                        .controlSize(.small)
                        Button("MLX-Audio :8000") {
                            settings.kokoroBaseURL = "http://127.0.0.1:8000"
                            settings.kokoroModel = "mlx-community/Kokoro-82M-bf16"
                        }
                        .controlSize(.small)
                    }

                    Picker("Kokoro Voice", selection: $settings.kokoroVoiceId) {
                        ForEach(ElevenLabsVoice.kokoroPresets) { v in
                            Text("\(v.name) (\(v.id)) — \(v.description)").tag(v.id)
                        }
                    }

                    TextField("Voice ID or Blend (e.g. am_michael or am_michael(2)+bm_george(1))", text: $settings.kokoroVoiceId)
                        .textFieldStyle(.roundedBorder)

                    TextField("Kokoro Model ID", text: $settings.kokoroModel)
                        .textFieldStyle(.roundedBorder)

                    Text("Runs 100% locally at $0. Choosing Kokoro in Host Studio automatically downloads & starts Peril's built-in Kokoro-ONNX voice engine (or connects to an already-running Kokoro-FastAPI :8880 / MLX-Audio :8000 server). Cached on disk and prefetched just like ElevenLabs!")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if settings.ttsProvider == .elevenLabs {
                    HStack {
                        SecureField("ElevenLabs API Key", text: $settings.elevenLabsAPIKey)
                            .textFieldStyle(.roundedBorder)
                        Link("Get Key ↗", destination: elevenLabsKeysURL)
                            .font(.callout.bold())
                    }

                    HStack {
                        TextField("Voice ID", text: $settings.elevenLabsVoiceId)
                            .textFieldStyle(.roundedBorder)
                        Button("Fetch My Voices") { fetchElevenLabsVoices() }
                            .disabled(!settings.hasElevenLabsKey)
                    }

                    Picker("Recommended Classic Host Presets", selection: $settings.elevenLabsVoiceId) {
                        ForEach(ElevenLabsVoice.recommendedPresets) { v in
                            Text("\(v.name) — \(v.description)").tag(v.id)
                        }
                        if !fetchedVoices.isEmpty {
                            Divider()
                            ForEach(fetchedVoices) { v in
                                Text("Account: \(v.name)").tag(v.id)
                            }
                        }
                    }

                    Picker("ElevenLabs Model (Latency)", selection: $settings.elevenLabsModelId) {
                        Text("Flash v2.5 (Fastest ~75ms — Recommended)").tag("eleven_flash_v2_5")
                        Text("Turbo v2.5 (Balanced)").tag("eleven_turbo_v2_5")
                        Text("Multilingual v2 (Richest, Slower)").tag("eleven_multilingual_v2")
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("Stability (poised broadcast cadence)")
                            Spacer()
                            Text(String(format: "%.2f", settings.voiceStability)).monospacedDigit()
                        }
                        Slider(value: $settings.voiceStability, in: 0.1...1.0)
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("Similarity Boost")
                            Spacer()
                            Text(String(format: "%.2f", settings.voiceSimilarityBoost)).monospacedDigit()
                        }
                        Slider(value: $settings.voiceSimilarityBoost, in: 0.1...1.0)
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("Style Expressiveness")
                            Spacer()
                            Text(String(format: "%.2f", settings.voiceStyle)).monospacedDigit()
                        }
                        Slider(value: $settings.voiceStyle, in: 0.0...0.8)
                    }

                    Text("Without an ElevenLabs API key, Peril falls back cleanly to macOS native speech so you can play immediately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Using macOS built-in System Voice (offline, zero setup).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading) {
                    HStack {
                        Text("Host Delivery Speed")
                        Spacer()
                        Text(String(format: "%.2f×", settings.voiceSpeed)).monospacedDigit()
                    }
                    Slider(value: Binding(
                        get: { settings.voiceSpeed },
                        set: { engine.updateHostSpeechSpeed($0) }
                    ), in: 0.85...1.35, step: 0.05)
                    Text("Speeds up or slows down ElevenLabs, Kokoro Local (including cached clips at zero extra cost), and macOS Speech.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button {
                        testHostVoice()
                    } label: {
                        Label(isTestingVoice ? "Speaking..." : "Test Host Voice", systemImage: "play.circle.fill")
                    }
                    .disabled(isTestingVoice)

                    if let status = voiceStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Section("Lazy Voice Audio Cache") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(audioCacheStats.clipCount) cached host audio clips (\(formatBytes(audioCacheStats.totalBytes)))")
                            .font(.callout.bold())
                        Text("Every generated line is saved permanently by host voice + settings + clue text so repeat clues never regenerate.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Clear Audio Cache") {
                        ElevenLabsService.clearCache(in: settings.audioCacheDirectory)
                        refreshCacheStats()
                    }
                    .disabled(audioCacheStats.clipCount == 0)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - AI Judge & Speech-to-Text

    private var aiJudgeTab: some View {
        Form {
            Section("Live Answer Judge & Host Banter (Fast Model)") {
                Text("Runs live on every buzz-in and voice pick — a fast local model (Ollama / LM Studio) or fast cloud model keeps gameplay responsive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Live Judge Provider", selection: $settings.llmProvider) {
                    ForEach(LLMProviderKind.allCases) { p in
                        Text(p.shortLabel).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: settings.llmProvider) { _, newProvider in
                    fetchedModels = []
                    llmStatus = nil
                    localServerReachable = nil
                    if newProvider.isLocal {
                        probeActiveLocalServer()
                    } else if newProvider == .custom {
                        autoDiscoverBasetenIfApplicable(silent: false)
                    }
                }

                if settings.llmProvider == .gemini {
                    HStack {
                        SecureField("Google Gemini API Key", text: $settings.geminiAPIKey)
                        Link(LLMProviderKind.gemini.apiKeyLinkLabel, destination: LLMProviderKind.gemini.apiKeyURL)
                            .font(.callout.bold())
                    }
                    modelFieldRow(binding: $settings.geminiModel, label: "Gemini Model")
                    HStack(spacing: 6) {
                        Text("Presets:").font(.caption).foregroundStyle(.secondary)
                        Button("Helium (Fast)") { settings.geminiModel = "gemini-helium" }
                        Button("Neon") { settings.geminiModel = "gemini-4-neon" }
                        Button("Carbon") { settings.geminiModel = "gemini-4-carbon" }
                        Button("Flash 3.8") { settings.geminiModel = "gemini-3.8-flash" }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if settings.llmProvider == .openai {
                    Picker("OpenAI Authentication", selection: $settings.openAIAuthMode) {
                        ForEach(OpenAIAuthMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: settings.openAIAuthMode) { _, _ in
                        fetchedModels = []
                        llmStatus = nil
                    }

                    if settings.openAIAuthMode == .chatGPTOAuth {
                        if let session = settings.chatGPTOAuthSession, session.isSignedIn {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 9, height: 9)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Signed in as \(session.displayIdentity)")
                                        .font(.callout.bold())
                                    Text("Uses your ChatGPT plan allowance via OAuth — no API key needed.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                Button("Reconnect") { startChatGPTSignIn() }
                                    .disabled(isSigningInChatGPT)
                                    .controlSize(.small)
                                Button("Sign Out", role: .destructive) {
                                    settings.signOutChatGPT()
                                    fetchedModels = []
                                    llmStatus = "Signed out of ChatGPT."
                                }
                                .disabled(isSigningInChatGPT)
                                .controlSize(.small)
                            }
                        } else {
                            HStack(spacing: 10) {
                                Button {
                                    startChatGPTSignIn()
                                } label: {
                                    Label(
                                        isSigningInChatGPT ? "Waiting for Browser Sign-In..." : "Sign in with ChatGPT",
                                        systemImage: "person.badge.key.fill"
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(isSigningInChatGPT)

                                if isSigningInChatGPT {
                                    Button("Cancel") {
                                        chatGPTSignInTask?.cancel()
                                        chatGPTSignInTask = nil
                                        isSigningInChatGPT = false
                                        chatGPTAuthIsError = false
                                        chatGPTAuthStatus = "ChatGPT sign-in cancelled."
                                        llmStatus = "ChatGPT sign-in cancelled."
                                    }
                                    .controlSize(.small)
                                }
                            }
                            if let authStatus = chatGPTAuthStatus {
                                HStack(alignment: .top, spacing: 8) {
                                    Text(authStatus)
                                        .font(.caption.bold())
                                        .foregroundStyle(chatGPTAuthIsError ? StudioPalette.workspaceError : StudioPalette.gold)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if chatGPTAuthIsError {
                                        Button("Copy") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(authStatus, forType: .string)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                }
                            }
                            Text("Opens your browser to connect an eligible paid ChatGPT Plus or Pro plan directly — zero API key setup (ChatGPT Free plans aren't supported by OpenAI's plan-usage OAuth). You can set a weekly app usage cap in ChatGPT Settings. (Powers LLM judging & board generation; use Apple Speech for STT and Kokoro, macOS, or ElevenLabs for host voice.)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        HStack {
                            SecureField("OpenAI API Key", text: $settings.openAIAPIKey)
                            Link(LLMProviderKind.openai.apiKeyLinkLabel, destination: LLMProviderKind.openai.apiKeyURL)
                                .font(.callout.bold())
                        }
                    }

                    modelFieldRow(binding: $settings.openAIModel, label: "OpenAI / ChatGPT Model")
                    HStack(spacing: 6) {
                        Text("Presets:").font(.caption).foregroundStyle(.secondary)
                        Button("GPT-6 Luna (Fast)") { settings.openAIModel = "gpt-6-luna" }
                        Button("GPT-6 Sol") { settings.openAIModel = "gpt-6-sol" }
                        Button("GPT-6.3 Astra") { settings.openAIModel = "gpt-6.3-astra" }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if settings.llmProvider == .anthropic {
                    HStack {
                        SecureField("Anthropic API Key", text: $settings.anthropicAPIKey)
                        Link(LLMProviderKind.anthropic.apiKeyLinkLabel, destination: LLMProviderKind.anthropic.apiKeyURL)
                            .font(.callout.bold())
                    }
                    modelFieldRow(binding: $settings.anthropicModel, label: "Anthropic Model")
                } else if settings.llmProvider == .ollama {
                    let rec = LocalModelRecommender.recommendedFastJudge(for: .ollama)
                    localProviderControls(
                        provider: .ollama,
                        urlBinding: $settings.ollamaBaseURL,
                        modelBinding: $settings.ollamaModel,
                        defaultURL: "http://127.0.0.1:11434",
                        recommendation: rec,
                        setupHint: "Runs 100% locally with zero API key for fast live judging. Launch Ollama (or run `ollama pull \(rec.modelId)`), then click Scan Models."
                    )
                } else if settings.llmProvider == .lmStudio {
                    let rec = LocalModelRecommender.recommendedFastJudge(for: .lmStudio)
                    localProviderControls(
                        provider: .lmStudio,
                        urlBinding: $settings.lmStudioBaseURL,
                        modelBinding: $settings.lmStudioModel,
                        defaultURL: "http://127.0.0.1:1234/v1",
                        recommendation: rec,
                        setupHint: "Runs 100% locally with zero API key for fast live judging. Open LM Studio → Developer tab → load a fast Qwen/MLX model → Start Server."
                    )
                } else {
                    basetenCLIControls

                    HStack(spacing: 6) {
                        Text("Presets:").font(.caption).foregroundStyle(.secondary)
                        Button("Baseten Model API") {
                            settings.customLLMBaseURL = "https://inference.baseten.co/v1"
                            settings.customLLMAuthStyle = .bearer
                            if basetenCLIStatus?.isAuthenticated == true {
                                settings.useBasetenCLI = true
                            } else if settings.customLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                _ = settings.importBasetenFromTrussRC()
                            }
                            if settings.hasConfiguredLLM {
                                fetchProviderModels(autoSelectIfNeeded: true)
                            }
                        }
                        Button("Baseten Audio (Muse Spark)") {
                            settings.customLLMBaseURL = "https://inference.baseten.co/v1"
                            settings.customLLMModel = "meta-models/muse-spark-open"
                            settings.customLLMAuthStyle = .bearer
                            if basetenCLIStatus?.isAuthenticated == true {
                                settings.useBasetenCLI = true
                            } else if settings.customLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                _ = settings.importBasetenFromTrussRC()
                            }
                            if settings.hasConfiguredLLM {
                                fetchProviderModels(autoSelectIfNeeded: false)
                            }
                        }
                        Button("Baseten Truss") {
                            settings.useBasetenCLI = false
                            settings.customLLMBaseURL = "https://model-YOUR_MODEL_ID.api.baseten.co/environments/production/sync/v1"
                            settings.customLLMAuthStyle = .apiKey
                        }
                        Button("Groq") {
                            settings.useBasetenCLI = false
                            settings.customLLMBaseURL = "https://api.groq.com/openai/v1"
                            settings.customLLMModel = "llama-3.3-70b-versatile"
                            settings.customLLMAuthStyle = .bearer
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if !settings.useBasetenCLI {
                        if let activeProfile = settings.trussRCImportedProfile {
                            HStack(spacing: 8) {
                                Circle().fill(Color.green).frame(width: 8, height: 8)
                                Text("Loaded Baseten key from ~/.trussrc [\(activeProfile)]")
                                    .font(.caption.bold())
                                Spacer()
                                Button("Reload") {
                                    if let cred = settings.importBasetenFromTrussRC() {
                                        llmStatus = "Reloaded Baseten key from ~/.trussrc [\(cred.profileName)]."
                                        fetchProviderModels(autoSelectIfNeeded: true)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        } else if let truss = BasetenTrussCredential.detectLocal() {
                            HStack(spacing: 8) {
                                Image(systemName: "key.fill").foregroundStyle(StudioPalette.gold)
                                Text("Legacy ~/.trussrc key found ([\(truss.profileName)])")
                                    .font(.caption.bold())
                                Spacer()
                                Button("Import") {
                                    if let cred = settings.importBasetenFromTrussRC() {
                                        llmStatus = "Imported Baseten key from ~/.trussrc [\(cred.profileName)]."
                                        fetchProviderModels(autoSelectIfNeeded: true)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }

                        TextField("Base URL (or full /chat/completions URL)", text: $settings.customLLMBaseURL)
                        HStack {
                            SecureField("Endpoint API Key (optional for localhost)", text: $settings.customLLMAPIKey)
                            Link("Baseten Keys ↗", destination: LLMProviderKind.custom.apiKeyURL)
                                .font(.callout.bold())
                            Link("Groq ↗", destination: groqKeysURL)
                                .font(.callout.bold())
                        }
                        Picker("Auth Header", selection: $settings.customLLMAuthStyle) {
                            ForEach(CustomAuthHeaderStyle.allCases) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                    }

                    modelFieldRow(binding: $settings.customLLMModel, label: settings.useBasetenCLI ? "Baseten Model API Slug" : "Model Name / ID")

                    if settings.makeActiveLLMConfig().supportsDirectAudioJudging {
                        HStack(spacing: 6) {
                            Image(systemName: "waveform.badge.magnifyingglass")
                                .foregroundStyle(.green)
                            Text("Single-shot audio judging active — contestant WAV clips go directly to Baseten via audio_url (skipping separate STT).")
                                .font(.caption)
                                .foregroundStyle(.green)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if !fetchedModels.isEmpty {
                    Picker("Select From Live Account Models", selection: activeModelBinding) {
                        ForEach(fetchedModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                }

                HStack {
                    Button(isTestingLLM ? "Testing..." : "Test Active LLM") { testLLM() }
                        .disabled(isTestingLLM || !settings.hasConfiguredLLM)
                    Spacer()
                }
                if let llmStatus {
                    Text(llmStatus)
                        .font(.caption)
                        .foregroundStyle(llmStatus.hasPrefix("Connected") || llmStatus.hasPrefix("Loaded") ? Color.green : Color.orange)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Board & Clue Writer (Smart Model)") {
                Picker("Clue Writer Mode", selection: $settings.boardWriterMode) {
                    ForEach(BoardWriterModelMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(settings.hasConfiguredBoardWriterLLM ? Color.green : Color.secondary)
                    Text("Active Clue Writer: \(settings.activeBoardWriterDisplayLabel)")
                        .font(.callout.bold())
                    Spacer()
                }

                if settings.boardWriterMode == .smartAuto {
                    Text("Automatically uses your smartest configured cloud model (e.g. Claude, GPT-6.3 Astra, or Gemini 4 Neon) for writing 61-clue boards—even while your Live Judge runs on a fast local model!")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if settings.boardWriterMode == .custom {
                    Picker("Clue Writer Provider", selection: $settings.boardWriterProvider) {
                        ForEach(LLMProviderKind.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    TextField(
                        "Clue Writer Model (blank = \(settings.boardWriterProvider.defaultBoardWriterModel))",
                        text: $settings.boardWriterModel
                    )
                    HStack(spacing: 6) {
                        Text("Smart Presets:").font(.caption).foregroundStyle(.secondary)
                        Button("Gemini 4 Neon") {
                            settings.boardWriterProvider = .gemini
                            settings.boardWriterModel = "gemini-4-neon"
                        }
                        Button("GPT-6.3 Astra") {
                            settings.boardWriterProvider = .openai
                            settings.boardWriterModel = "gpt-6.3-astra"
                        }
                        Button("Claude Sonnet") {
                            settings.boardWriterProvider = .anthropic
                            settings.boardWriterModel = "claude-sonnet-5-6"
                        }
                        Button("Qwen 4 35B") {
                            settings.boardWriterProvider = .ollama
                            settings.boardWriterModel = "qwen4:35b-a3b"
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if !settings.isProviderConfigured(settings.boardWriterProvider) {
                        Text("⚠️ \(settings.boardWriterProvider.displayName) isn't configured yet — enter its key/sign-in in the section above.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                if let writerWarning = settings.smallModelBoardWarning {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                            .padding(.top, 1)
                        Text(writerWarning)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            Section("Player Voice Transcription (STT)") {
                Picker("STT Provider", selection: $settings.sttProvider) {
                    ForEach(STTProviderKind.allCases) { s in
                        Text(s.displayName).tag(s)
                    }
                }
                if settings.sttProvider == .openai {
                    TextField("OpenAI STT Model", text: $settings.openAISTTModel)
                } else if settings.sttProvider == .elevenLabs {
                    TextField("ElevenLabs STT Model", text: $settings.elevenLabsSTTModel)
                } else if settings.sttProvider == .custom || !settings.customSTTEndpointURL.isEmpty {
                    TextField("Custom STT URL (e.g. Baseten Whisper / Groq /audio/transcriptions)", text: $settings.customSTTEndpointURL)
                    SecureField("Custom STT API Key (blank = reuse Custom LLM key)", text: $settings.customSTTAPIKey)
                    TextField("STT Model (e.g. whisper-large-v3-turbo)", text: $settings.customSTTModel)
                    Picker("STT Auth Header", selection: $settings.customSTTAuthStyle) {
                        ForEach(CustomAuthHeaderStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                }
                Text("Auto picks Custom/Baseten Whisper, OpenAI (\(settings.openAISTTModel)), Gemini Audio, ElevenLabs (\(settings.elevenLabsSTTModel)), or Apple On-Device Speech.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Judging Speed") {
                Toggle("Judge-Only Fast Mode (Use Board-Bundled Templated Dialogue)", isOn: $settings.judgeOnlyMode)
                Text("The smart Board Writer pre-writes all host dialogue with {player} templates bundled right into the board, so the fast/local live model only outputs a compact verdict JSON (~5–8× faster, zero hallucinated banter).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Ultra-Fast Judging (Single-Shot Direct Audio + Instant Exact Matches)", isOn: $settings.fastJudgingEnabled)
                Text("With Gemini or Baseten audio-capable models (e.g. meta-models/muse-spark-open), skips the separate STT round-trip by sending contestant WAV clips directly to the judge (~1.5–2s faster). Also resolves crystal-clear exact matches immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Lazy Generative LLM Cache") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(genCacheStats.judgeEntries) cached rulings • \(genCacheStats.cluePolishEntries) cached clue rewrites (\(formatBytes(genCacheStats.totalBytes)))")
                            .font(.callout.bold())
                        Text("LLM judgments and AI-polished clues are lazily cached on disk so repeated work returns instantly at zero cost.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Clear LLM Cache") {
                        GenerativeCache.shared.clearAll()
                        refreshCacheStats()
                    }
                    .disabled(genCacheStats.totalEntries == 0)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func localProviderControls(
        provider: LLMProviderKind,
        urlBinding: Binding<String>,
        modelBinding: Binding<String>,
        defaultURL: String,
        recommendation: LocalModelRecommendation,
        setupHint: String
    ) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(localServerReachable == true ? Color.green : (localServerReachable == false ? Color.orange : Color.secondary))
                .frame(width: 9, height: 9)
            Text(
                localServerReachable == true
                ? "\(provider.shortLabel) Server Connected (\(fetchedModels.count) model\(fetchedModels.count == 1 ? "" : "s"))"
                : (localServerReachable == false ? "\(provider.shortLabel) Not Running" : "Checking local server...")
            )
            .font(.callout.bold())
            Spacer()
            Link(provider.apiKeyLinkLabel, destination: provider.apiKeyURL)
                .font(.caption.bold())
        }

        // Hardware-aware Qwen recommendation banner
        HStack(spacing: 8) {
            Image(systemName: "memorychip")
                .foregroundStyle(StudioPalette.gold)
            Text(recommendation.note)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Use \(recommendation.modelId)") {
                modelBinding.wrappedValue = recommendation.modelId
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }

        HStack {
            TextField("\(provider.shortLabel) Server URL", text: urlBinding)
            Button("Default") { urlBinding.wrappedValue = defaultURL }
                .controlSize(.small)
        }

        HStack {
            TextField("\(provider.shortLabel) Model (or pick any installed model below)", text: modelBinding)
            Button(isFetchingModels ? "Scanning..." : "Scan Models") {
                probeActiveLocalServer()
            }
            .disabled(isFetchingModels || isDownloadingLocalModel)
        }

        // Inline one-click model downloader when the requested Ollama / LM Studio model isn't available locally yet!
        let requestedModel = modelBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelMissingLocally = (localServerReachable == true)
            && !requestedModel.isEmpty
            && requestedModel != "local-model"
            && !LLMClient.isLocalModelInstalled(requestedModel, in: fetchedModels)

        if isDownloadingLocalModel {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(localDownloadStatus ?? "Downloading \(requestedModel)...")
                        .font(.caption.bold())
                        .foregroundStyle(StudioPalette.gold)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Cancel") {
                        localDownloadTask?.cancel()
                        localDownloadTask = nil
                        isDownloadingLocalModel = false
                        localDownloadProgress = nil
                        localDownloadStatus = nil
                        llmStatus = "Model download cancelled."
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                if let frac = localDownloadProgress {
                    ProgressView(value: min(max(frac, 0.01), 1.0))
                        .tint(StudioPalette.boardBlueTop)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(StudioPalette.boardBlueTop)
                }
            }
            .padding(8)
            .background(StudioPalette.gold.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        } else if modelMissingLocally {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(StudioPalette.gold)
                Text("`\(requestedModel)` isn't downloaded in \(provider.shortLabel) yet.")
                    .font(.caption.bold())
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Download \(requestedModel)") {
                    startLocalModelDownload(provider: provider, baseURL: urlBinding.wrappedValue, model: requestedModel)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(8)
            .background(StudioPalette.gold.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }

        if provider == .ollama {
            HStack(spacing: 6) {
                Text("Qwen Presets:").font(.caption).foregroundStyle(.secondary)
                Button("qwen4:35b-a3b") { settings.ollamaModel = "qwen4:35b-a3b" }
                Button("qwen3.8:27b") { settings.ollamaModel = "qwen3.8:27b" }
                Button("qwen3.5:14b") { settings.ollamaModel = "qwen3.5:14b" }
                Button("qwen3.5:9b") { settings.ollamaModel = "qwen3.5:9b" }
                Button("qwen3.5:4b") { settings.ollamaModel = "qwen3.5:4b" }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }

        if let boardWarning = LocalModelRecommender.boardGenerationWarning(provider: provider, modelId: requestedModel) {
            if settings.smallModelBoardWarning == nil {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "bolt.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                        .padding(.top, 1)
                    Text("Great for fast live judging — Peril will automatically use \(settings.activeBoardWriterDisplayLabel) to write boards.")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                        .padding(.top, 1)
                    Text(boardWarning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }
        }

        Text(setupHint + " Tip: If a model isn't installed yet, click Download (or Test Active LLM) and Peril will pull it automatically.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func startLocalModelDownload(provider: LLMProviderKind, baseURL: String, model: String, testAfter: Bool = false) {
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else { return }
        localDownloadTask?.cancel()
        isDownloadingLocalModel = true
        localDownloadProgress = nil
        localDownloadStatus = "Starting \(provider.shortLabel) download for \(cleanModel)..."
        llmStatus = "Downloading \(cleanModel) via \(provider.shortLabel)..."

        localDownloadTask = Task {
            do {
                try await llmClient.pullLocalModel(provider: provider, baseURL: baseURL, model: cleanModel) { progress in
                    Task { @MainActor in
                        localDownloadStatus = progress.formattedDetail
                        localDownloadProgress = progress.fraction
                        llmStatus = progress.formattedDetail
                    }
                }
                let probe = await llmClient.probeLocalServer(provider: provider, baseURL: baseURL)
                await MainActor.run {
                    isDownloadingLocalModel = false
                    localDownloadTask = nil
                    localDownloadProgress = nil
                    localDownloadStatus = nil
                    localServerReachable = probe.reachable
                    fetchedModels = probe.models
                    llmStatus = "Downloaded \(cleanModel) in \(provider.shortLabel)!"
                    if testAfter {
                        testLLM()
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    isDownloadingLocalModel = false
                    localDownloadTask = nil
                    localDownloadProgress = nil
                    localDownloadStatus = nil
                }
            } catch {
                await MainActor.run {
                    isDownloadingLocalModel = false
                    localDownloadTask = nil
                    localDownloadProgress = nil
                    localDownloadStatus = nil
                    llmStatus = "Download failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func probeActiveLocalServer() {
        let provider = settings.llmProvider
        guard provider.isLocal else { return }
        let baseURL = (provider == .ollama) ? settings.ollamaBaseURL : settings.lmStudioBaseURL
        isFetchingModels = true
        localServerReachable = nil
        Task {
            let probe = await llmClient.probeLocalServer(provider: provider, baseURL: baseURL)
            await MainActor.run {
                isFetchingModels = false
                localServerReachable = probe.reachable
                fetchedModels = probe.models
                if probe.reachable {
                    let current = (provider == .ollama) ? settings.ollamaModel : settings.lmStudioModel
                    // If the saved model isn't installed locally yet, auto-select the best fitting Qwen 4 / Qwen / available model!
                    if (current.isEmpty || current == "local-model" || !probe.models.contains(current)),
                       let best = LocalModelRecommender.selectBestInstalled(from: probe.models) {
                        if provider == .ollama { settings.ollamaModel = best }
                        else { settings.lmStudioModel = best }
                    }
                    llmStatus = probe.models.isEmpty
                        ? "Connected to \(provider.shortLabel), but no models are loaded yet."
                        : "Loaded \(probe.models.count) local \(provider.shortLabel) model\(probe.models.count == 1 ? "" : "s"). Pick any model in the dropdown above."
                } else {
                    llmStatus = provider == .ollama
                        ? "Ollama not detected at \(baseURL). Start Ollama (or run `ollama serve`) and click Scan Models."
                        : "LM Studio not detected at \(baseURL). Open LM Studio → Developer tab → Start Server and click Scan Models."
                }
            }
        }
    }

    private func modelFieldRow(binding: Binding<String>, label: String) -> some View {
        HStack {
            TextField(label, text: binding)
            Button(isFetchingModels ? "Fetching..." : "Fetch Models") {
                fetchProviderModels()
            }
            .disabled(isFetchingModels || !settings.hasConfiguredLLM)
        }
    }

    private var activeModelBinding: Binding<String> {
        switch settings.llmProvider {
        case .gemini: return $settings.geminiModel
        case .openai: return $settings.openAIModel
        case .anthropic: return $settings.anthropicModel
        case .ollama: return $settings.ollamaModel
        case .lmStudio: return $settings.lmStudioModel
        case .custom: return $settings.customLLMModel
        }
    }

    // MARK: - Game Rules & Studio Audio

    private var rulesTab: some View {
        Form {
            Section("Jeopardy-Style Rules") {
                Picker("\"Form of a Question\" Rule", selection: $settings.questionStrictness) {
                    ForEach(QuestionStrictness.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Stepper("Early Buzz Lockout: \(settings.buzzerLockoutMs) ms", value: $settings.buzzerLockoutMs, in: 100...1000, step: 50)
                Stepper("Buzz Window After Clue: \(settings.buzzWindowSeconds) sec", value: $settings.buzzWindowSeconds, in: 3...15)
                Stepper("Spoken Answer Limit: \(settings.answerTimeSeconds) sec", value: $settings.answerTimeSeconds, in: 4...20)
                Stepper("Final Peril Timer: \(settings.finalPerilSeconds) sec", value: $settings.finalPerilSeconds, in: 15...60, step: 5)
                Picker("Phone group Final wager time", selection: $settings.groupFinalWagerSeconds) {
                    Text("Untimed").tag(0)
                    Text("30 seconds").tag(30)
                    Text("45 seconds").tag(45)
                    Text("60 seconds").tag(60)
                    Text("90 seconds").tag(90)
                    Text("120 seconds").tag(120)
                }
                Toggle("Allow extra time for ruling challenges", isOn: $settings.extendedRulingReview)
                Stepper("Max Couch Players: \(settings.maxPlayers)", value: $settings.maxPlayers, in: 1...8)
            }

            Section("Studio Music & Sound Effects") {
                Toggle("Enable Studio Sound Effects & Music", isOn: $settings.soundEffectsEnabled)
                    .onChange(of: settings.soundEffectsEnabled) { _, _ in engine.syncAudioSettings(autoStartLobby: true) }

                Toggle("Play Lobby Theme Music While Players Join", isOn: $settings.lobbyMusicEnabled)
                    .disabled(!settings.soundEffectsEnabled)
                    .onChange(of: settings.lobbyMusicEnabled) { _, _ in engine.syncAudioSettings(autoStartLobby: true) }

                VStack(alignment: .leading) {
                    HStack {
                        Text("Sound Effects Volume")
                        Spacer()
                        Text("\(Int(settings.sfxVolume * 100))%").monospacedDigit()
                    }
                    Slider(value: $settings.sfxVolume, in: 0.0...1.0)
                        .onChange(of: settings.sfxVolume) { _, _ in engine.syncAudioSettings(autoStartLobby: false) }
                }

                VStack(alignment: .leading) {
                    HStack {
                        Text("Music Volume (Lobby & Final Peril)")
                        Spacer()
                        Text("\(Int(settings.musicVolume * 100))%").monospacedDigit()
                    }
                    Slider(value: $settings.musicVolume, in: 0.0...1.0)
                        .onChange(of: settings.musicVolume) { _, _ in engine.syncAudioSettings(autoStartLobby: false) }
                }

                HStack(spacing: 8) {
                    Button("Preview Board Fill") { engine.sfx.play(.boardFill) }
                    Button("Preview Daily Double") { engine.sfx.play(.dailyDouble) }
                    Button("Preview Time's Up") { engine.sfx.play(.timesUp) }
                    Button("Stop Music") {
                        engine.sfx.stopLobbyMusic()
                        engine.sfx.stopThinkingMusic()
                    }
                }
                .controlSize(.small)

                HStack {
                    Button {
                        NSWorkspace.shared.open(settings.customSoundsDirectory)
                    } label: {
                        Label("Open Custom Sounds Folder", systemImage: "folder")
                    }
                    Text("All ElevenLabs-generated & custom .mp3/.wav files live here and stay cached permanently.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section("ElevenLabs Jeopardy Studio Sound & Music Pack") {
                HStack(spacing: 10) {
                    Button {
                        generateStudioAudioPack(overwriteAll: false)
                    } label: {
                        Label(
                            isGeneratingAudioPack ? "Generating..." : "Generate Missing Studio SFX & Music",
                            systemImage: "wand.and.stars"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isGeneratingAudioPack || !settings.hasElevenLabsKey)

                    Button("Regenerate All") {
                        generateStudioAudioPack(overwriteAll: true)
                    }
                    .disabled(isGeneratingAudioPack || !settings.hasElevenLabsKey)
                }

                if !settings.hasElevenLabsKey {
                    Text("Add your ElevenLabs API key in the Host Voice tab to generate authentic TV quiz-show SFX & 30s thinking/lobby music.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let latest = costHistory.activities[.studio]?.recent.first {
                    LabeledContent("Last generation · \(latest.title)", value: latest.cost.label)
                        .monospacedDigit()
                }

                if let status = audioPackStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(status.hasPrefix("Error") ? Color.orange : Color.green)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ForEach(StudioAudioGenerator.studioPackSpecs, id: \.cue) { spec in
                    let hasCustom = customCuePresence[spec.cue] ?? false
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(spec.displayName).font(.callout.bold())
                            Text(spec.isMusic ? "Music Track (\(Int(spec.durationSeconds))s)" : "SFX (\(String(format: "%.1f", spec.durationSeconds))s)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(hasCustom ? "ElevenLabs" : "Synth")
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((hasCustom ? Color.green : Color.secondary).opacity(0.16), in: Capsule())
                            .foregroundStyle(hasCustom ? Color.green : Color.secondary)

                        Button {
                            previewStudioCue(spec.cue)
                        } label: {
                            Image(systemName: "play.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(hasCustom ? "Regen" : "Gen") {
                            generateSingleStudioCue(spec.cue)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isGeneratingAudioPack || !settings.hasElevenLabsKey)

                        if hasCustom {
                            Button {
                                StudioAudioGenerator.removeCustomAudio(for: spec.cue, in: settings.customSoundsDirectory)
                                engine.sfx.invalidateCache()
                                refreshCacheStats()
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                            }
                            .buttonStyle(.borderless)
                            .help("Revert to built-in synth")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Network & Casting

    private var networkTab: some View {
        Form {
            Section("Validated HTTPS Join (Direct-LAN WebRTC)") {
                if server.localOnly {
                    LabeledContent("Phone join", value: "Local Wi-Fi for this build")
                } else {
                    Toggle("Use play.whatisperil.tv for zero-warning HTTPS phone join", isOn: $settings.hostedJoinEnabled)
                        .onChange(of: settings.hostedJoinEnabled) { _, _ in
                            server.syncHostedRelayConnection()
                        }

                    LabeledContent("Hosted Join Status", value: server.hostedRelayStatus)
                    if server.hostedRelayConnected, let url = server.hostedRelay.hostedJoinURL {
                        LabeledContent("Live HTTPS Link", value: url)
                    }
                    HStack(spacing: 8) {
                        Button("New Room Link") {
                            server.rotateHostedRoomAndReconnect()
                        }
                        .disabled(!settings.hostedJoinEnabled)
                        Text("Cloudflare handles only the 1-second WebRTC handshake; buzzes, audio & photos run directly over your local Wi-Fi.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Local Wi-Fi Server") {
                LabeledContent("Mac LAN IP", value: server.lanIP)
                LabeledContent("Server Status", value: server.statusMessage)
                LabeledContent("Local LAN HTTPS Fallback", value: server.tlsEnabled ? "Active (:\(server.activeHTTPSPort ?? 8443))" : "Unavailable")

                HStack {
                    TextField("HTTP Port", value: $settings.httpPort, format: .number)
                    TextField("HTTPS Port", value: $settings.httpsPort, format: .number)
                    Button("Restart Server") { server.start() }
                }

                TextField("Optional Custom Tunnel URL (overrides play.whatisperil.tv)", text: $settings.customPublicURL)
                    .textFieldStyle(.roundedBorder)
                    .disabled(server.localOnly)
                    .onChange(of: settings.customPublicURL) { _, _ in server.syncHostedRelayConnection() }

                HStack {
                    Button("Reveal settings.json in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([settings.settingsFileURL])
                    }
                    Text("Owner-only (0600) config shared by Peril.app and CLI.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Local MCP Server (AI Agent Control)") {
                Toggle("Enable Local MCP Server (localhost only)", isOn: $settings.mcpServerEnabled)
                LabeledContent("Streamable HTTP Endpoint", value: settings.mcpEndpointURL(activeHTTPPort: server.activeHTTPPort))
                LabeledContent("Auth Token") {
                    HStack(spacing: 6) {
                        Text("\(settings.mcpAuthToken.prefix(6))••••••••\(settings.mcpAuthToken.suffix(4))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Button("Copy Token") {
                            copyToClipboard(settings.mcpAuthToken, label: "Copied MCP bearer token.")
                        }
                        .controlSize(.small)
                        Button("Rotate") {
                            settings.rotateMCPToken()
                            mcpCopyFeedback = "Rotated MCP bearer token."
                        }
                        .controlSize(.small)
                    }
                }
                HStack(spacing: 8) {
                    Button {
                        copyToClipboard(
                            settings.mcpClientConfigJSON(activeHTTPPort: server.activeHTTPPort),
                            label: "Copied MCP JSON config for Antigravity / Cursor / Claude / Codex."
                        )
                    } label: {
                        Label("Copy MCP Config JSON", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        let cmd = "claude mcp add --transport http peril \(settings.mcpEndpointURL(activeHTTPPort: server.activeHTTPPort)) --header \"Authorization: Bearer \(settings.mcpAuthToken)\""
                        copyToClipboard(cmd, label: "Copied 'claude mcp add' command.")
                    } label: {
                        Label("Copy Claude Code CLI", systemImage: "terminal")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if let feedback = mcpCopyFeedback {
                    Text(feedback)
                        .font(.caption2.bold())
                        .foregroundStyle(.green)
                }
                Text("Strictly restricted to localhost (127.0.0.1 / ::1) with bearer token auth. Lets AI agents design 61-clue boards, edit clues, tune host personas & rules, speak custom host lines, and control live games. API keys and OAuth tokens are never exposed.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Casting Guide") {
                Text("• Apple TV (AirPlay): Connect your Apple TV in macOS Control Center → Screen Mirroring → Use as Separate Display (or System Settings → Displays → +). Then click Launch TV → Full-Screen on your Apple TV, and pick your Apple TV in the top-bar Audio menu.")
                    .font(.caption)
                HStack(spacing: 8) {
                    Button("Open Displays Settings…") {
                        TVWindowManager.openDisplaysSettings()
                    }
                    Button("Open Sound Settings…") {
                        AudioOutputManager.openSoundSettings()
                    }
                }
                Text("• Chromecast: Open the local /tv URL in Google Chrome and choose Cast → Cast Tab → your Chromecast device, then click 'Enable TV Audio & SFX'.")
                    .font(.caption)
                Text("• Mobile Microphones: Phones scan the HTTPS QR code and accept the local certificate once in Safari/Chrome so the microphone works over Wi-Fi.")
                    .font(.caption)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Actions

    private func copyToClipboard(_ value: String, label: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        mcpCopyFeedback = label
    }

    private func fetchElevenLabsVoices() {
        voiceStatus = "Loading voices..."
        let key = settings.elevenLabsAPIKey
        Task {
            do {
                let voices = try await elevenLabs.fetchVoices(apiKey: key)
                await MainActor.run {
                    fetchedVoices = voices
                    voiceStatus = "Loaded \(voices.count) account voices."
                }
            } catch {
                await MainActor.run {
                    voiceStatus = error.localizedDescription
                }
            }
        }
    }

    private func startChatGPTSignIn() {
        chatGPTSignInTask?.cancel()
        isSigningInChatGPT = true
        chatGPTAuthIsError = false
        chatGPTAuthStatus = "Opening browser for Sign in with ChatGPT..."
        llmStatus = "Opening browser for Sign in with ChatGPT..."
        let existingClientId = settings.chatGPTOAuthSession?.clientId
        let hostId = settings.chatGPTHostId

        chatGPTSignInTask = Task {
            do {
                let session = try await chatGPTOAuth.signIn(
                    existingClientId: existingClientId,
                    hostId: hostId
                ) { progress in
                    Task { @MainActor in
                        chatGPTAuthIsError = false
                        chatGPTAuthStatus = progress
                        llmStatus = progress
                    }
                }
                await MainActor.run {
                    settings.applyChatGPTOAuthSession(session)
                    isSigningInChatGPT = false
                    chatGPTSignInTask = nil
                    chatGPTAuthIsError = false
                    chatGPTAuthStatus = "Connected as \(session.displayIdentity)!"
                    llmStatus = "Connected to ChatGPT as \(session.displayIdentity). Fetching your plan models..."
                }
                // Automatically fetch the user's live ChatGPT plan models!
                let cfg = await MainActor.run { settings.makeActiveLLMConfig() }
                if let models = try? await llmClient.fetchAvailableModels(config: cfg), !models.isEmpty {
                    await MainActor.run {
                        fetchedModels = models
                        if !models.contains(settings.openAIModel) {
                            let preferred = models.first(where: { $0.contains("gpt-6") && $0.contains("luna") })
                                ?? models.first(where: { $0.contains("gpt-6") && $0.contains("sol") })
                                ?? models.first(where: { $0.contains("gpt-6") })
                                ?? models.first
                            if let preferred {
                                settings.openAIModel = preferred
                            }
                        }
                        llmStatus = "Connected to ChatGPT as \(session.displayIdentity) (\(models.count) live models loaded)."
                    }
                }
            } catch {
                await MainActor.run {
                    isSigningInChatGPT = false
                    chatGPTSignInTask = nil
                    chatGPTAuthIsError = true
                    chatGPTAuthStatus = error.localizedDescription
                    llmStatus = error.localizedDescription
                }
            }
        }
    }

    @ViewBuilder
    private var basetenCLIControls: some View {
        let cliInstalled = basetenCLIStatus?.isInstalled ?? (BasetenCLIService.findBasetenBinary() != nil)
        let cliAuthed = basetenCLIStatus?.isAuthenticated ?? false
        let hasBrew = BasetenCLIService.findHomebrewBinary() != nil

        if cliInstalled {
            Toggle("Use Baseten CLI Auth (`baseten` — no API key needed)", isOn: $settings.useBasetenCLI)
                .onChange(of: settings.useBasetenCLI) { _, enabled in
                    fetchedModels = []
                    if enabled {
                        autoDiscoverBasetenIfApplicable(silent: false)
                    }
                }

            HStack(spacing: 8) {
                Circle()
                    .fill(cliAuthed ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(basetenCLIStatus?.summary ?? "Checking Baseten CLI auth...")
                    .font(.caption.bold())
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if isSigningInBasetenCLI {
                    Button("Cancel") {
                        basetenCLITask?.cancel()
                        basetenCLITask = nil
                        isSigningInBasetenCLI = false
                        llmStatus = "Baseten CLI sign-in cancelled."
                    }
                    .controlSize(.small)
                } else {
                    Button(cliAuthed ? "Re-login" : "Sign in with Baseten CLI") {
                        startBasetenCLILogin()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            if settings.useBasetenCLI {
                Text("Routes Model API discovery and inference (including Muse Spark audio judging) through `baseten model-api`, reusing your CLI OAuth session with zero API keys stored.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Baseten CLI Not Installed")
                        .font(.caption.bold())
                    Text(hasBrew
                         ? "Install the official Baseten CLI via Homebrew to sign in via browser with zero API keys."
                         : "Install Homebrew (brew.sh) + Baseten CLI for browser login, or paste an API key below.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if hasBrew {
                    if isInstallingBasetenCLI {
                        Button("Cancel") {
                            basetenCLITask?.cancel()
                            basetenCLITask = nil
                            isInstallingBasetenCLI = false
                            llmStatus = "Baseten CLI install cancelled."
                        }
                        .controlSize(.small)
                    } else {
                        Button {
                            installBasetenCLIViaHomebrew()
                        } label: {
                            Label("Install via Homebrew", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func installBasetenCLIViaHomebrew() {
        basetenCLITask?.cancel()
        isInstallingBasetenCLI = true
        llmStatus = "Installing Baseten CLI via Homebrew..."
        basetenCLITask = Task {
            do {
                _ = try await basetenCLI.installViaHomebrew { progress in
                    Task { @MainActor in
                        llmStatus = progress
                    }
                }
                let status = await basetenCLI.checkAuthStatus()
                await MainActor.run {
                    isInstallingBasetenCLI = false
                    basetenCLITask = nil
                    basetenCLIStatus = status
                    settings.useBasetenCLI = true
                    llmStatus = status.isAuthenticated
                        ? "Connected: Baseten CLI installed and already signed in!"
                        : "Loaded: Baseten CLI installed! Click \"Sign in with Baseten CLI\" to open browser login."
                }
                if status.isAuthenticated {
                    await MainActor.run { fetchProviderModels(autoSelectIfNeeded: true) }
                }
            } catch {
                await MainActor.run {
                    isInstallingBasetenCLI = false
                    basetenCLITask = nil
                    llmStatus = error.localizedDescription
                }
            }
        }
    }

    private func startBasetenCLILogin() {
        basetenCLITask?.cancel()
        isSigningInBasetenCLI = true
        llmStatus = "Launching `baseten auth login --web`..."
        basetenCLITask = Task {
            do {
                let status = try await basetenCLI.loginWithBrowser { progress in
                    Task { @MainActor in
                        llmStatus = progress
                    }
                }
                await MainActor.run {
                    isSigningInBasetenCLI = false
                    basetenCLITask = nil
                    basetenCLIStatus = status
                    if status.isAuthenticated {
                        settings.useBasetenCLI = true
                        settings.llmProvider = .custom
                        llmStatus = "Connected via Baseten CLI! Discovering your Model APIs..."
                        fetchProviderModels(autoSelectIfNeeded: true)
                    } else {
                        llmStatus = status.summary
                    }
                }
            } catch {
                await MainActor.run {
                    isSigningInBasetenCLI = false
                    basetenCLITask = nil
                    llmStatus = error.localizedDescription
                }
            }
        }
    }

    private func autoDiscoverBasetenIfApplicable(silent: Bool) {
        guard settings.llmProvider == .custom else { return }
        Task {
            let status = await basetenCLI.checkAuthStatus()
            await MainActor.run {
                basetenCLIStatus = status
                if status.isInstalled && status.isAuthenticated && settings.customLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    settings.useBasetenCLI = true
                }
                if settings.useBasetenCLI {
                    if status.isInstalled && status.isAuthenticated && fetchedModels.isEmpty {
                        fetchProviderModels(autoSelectIfNeeded: true)
                    }
                    return
                }
                let isBaseten = settings.customLLMBaseURL.lowercased().contains("baseten.co")
                if isBaseten && settings.customLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if let cred = settings.importBasetenFromTrussRC(), !silent {
                        llmStatus = "Auto-imported Baseten key from ~/.trussrc [\(cred.profileName)]. Discovering models..."
                    }
                }
                if isBaseten && settings.hasConfiguredLLM && fetchedModels.isEmpty {
                    fetchProviderModels(autoSelectIfNeeded: true)
                }
            }
        }
    }

    private func fetchProviderModels(autoSelectIfNeeded: Bool = false) {
        isFetchingModels = true
        llmStatus = "Fetching models from \(settings.activeLLMDisplayLabel)..."
        let cfg = settings.makeActiveLLMConfig()
        Task {
            do {
                let models = try await llmClient.fetchAvailableModels(config: cfg)
                await MainActor.run {
                    isFetchingModels = false
                    fetchedModels = models
                    if autoSelectIfNeeded, !models.isEmpty, !models.contains(activeModelBinding.wrappedValue) {
                        let preferred = models.first(where: { $0.lowercased().contains("muse-spark") })
                            ?? models.first(where: { $0.lowercased().contains("deepseek") || $0.lowercased().contains("qwen") || $0.lowercased().contains("llama") })
                            ?? models.first
                        if let preferred {
                            activeModelBinding.wrappedValue = preferred
                        }
                    }
                    llmStatus = models.isEmpty ? "No models returned by endpoint." : "Loaded \(models.count) live models."
                }
            } catch {
                await MainActor.run {
                    isFetchingModels = false
                    llmStatus = error.localizedDescription
                }
            }
        }
    }

    private func testHostIntro() {
        isTestingVoice = true
        voiceStatus = "Preparing \(settings.hostName)'s intro..."
        let profile = settings.activeHostProfile
        let llmCfg = settings.makeActiveLLMConfig()
        let ttsCfg = settings.makeActiveTTSConfig()
        Task {
            let line = await judgeService.generateHostIntro(
                hostProfile: profile,
                boardTitle: engine.selectedBoard.title,
                llmConfig: llmCfg.isConfigured ? llmCfg : nil
            )
            await MainActor.run { voiceStatus = "Speaking: \"\(line)\"" }
            _ = await hostAudio.speak(line, enabled: true, config: ttsCfg)
            await MainActor.run {
                isTestingVoice = false
                voiceStatus = hostAudio.lastTTSError ?? "\"\(line)\""
                refreshCacheStats()
            }
        }
    }

    private func previewStudioCue(_ cue: SoundCue) {
        engine.sfx.invalidateCache()
        if cue == .lobbyTheme {
            engine.sfx.startLobbyMusic()
        } else if cue == .finalThink {
            engine.sfx.startThinkingMusic()
        } else {
            engine.sfx.stopLobbyMusic()
            engine.sfx.stopThinkingMusic()
            engine.sfx.play(cue)
        }
    }

    private func generateSingleStudioCue(_ cue: SoundCue) {
        guard !isGeneratingAudioPack else { return }
        isGeneratingAudioPack = true
        let name = StudioAudioGenerator.spec(for: cue)?.displayName ?? cue.rawValue
        audioPackStatus = "Generating \(name) via ElevenLabs..."
        let key = settings.elevenLabsAPIKey
        let outDir = settings.customSoundsDirectory
        Task {
            do {
                _ = try await studioAudioGen.generateCue(cue, apiKey: key, outputDirectory: outDir, overwrite: true)
                await MainActor.run {
                    isGeneratingAudioPack = false
                    engine.sfx.invalidateCache()
                    refreshCacheStats()
                    audioPackStatus = "Generated & cached \(name)!"
                    previewStudioCue(cue)
                }
            } catch {
                await MainActor.run {
                    isGeneratingAudioPack = false
                    audioPackStatus = "Error (\(name)): \(error.localizedDescription)"
                }
            }
        }
    }

    private func generateStudioAudioPack(overwriteAll: Bool) {
        guard !isGeneratingAudioPack else { return }
        isGeneratingAudioPack = true
        audioPackStatus = "Starting ElevenLabs studio audio pack..."
        let key = settings.elevenLabsAPIKey
        let outDir = settings.customSoundsDirectory
        Task {
            do {
                let count = try await studioAudioGen.generateMissingStudioPack(
                    apiKey: key,
                    outputDirectory: outDir,
                    overwriteAll: overwriteAll
                ) { current, total, label in
                    Task { @MainActor in
                        audioPackStatus = "[\(current)/\(total)] \(label)"
                        refreshCacheStats()
                    }
                }
                await MainActor.run {
                    isGeneratingAudioPack = false
                    engine.sfx.invalidateCache()
                    refreshCacheStats()
                    audioPackStatus = count > 0
                        ? "Generated & cached \(count) ElevenLabs studio audio files!"
                        : "All 11 studio audio files are already cached."
                }
            } catch {
                await MainActor.run {
                    isGeneratingAudioPack = false
                    audioPackStatus = "Error: \(error.localizedDescription)"
                }
            }
        }
    }

    private func testHostVoice() {
        isTestingVoice = true
        voiceStatus = "Synthesizing..."
        let cfg = settings.makeActiveTTSConfig()
        Task {
            _ = await hostAudio.speak(
                "Good evening, and welcome to Peril! Here are tonight's categories.",
                enabled: true,
                config: cfg
            )
            await MainActor.run {
                isTestingVoice = false
                voiceStatus = hostAudio.lastTTSError ?? (cfg.isConfigured ? "Played via \(cfg.provider.displayName)!" : "Played via macOS voice fallback.")
            }
        }
    }

    private func testLLM() {
        let cfg = settings.makeActiveLLMConfig()
        if cfg.provider.isLocal && localServerReachable == true
            && !cfg.model.isEmpty && cfg.model != "local-model"
            && !LLMClient.isLocalModelInstalled(cfg.model, in: fetchedModels) {
            let base = (cfg.provider == .ollama) ? settings.ollamaBaseURL : settings.lmStudioBaseURL
            startLocalModelDownload(provider: cfg.provider, baseURL: base, model: cfg.model, testAfter: true)
            return
        }
        isTestingLLM = true
        llmStatus = "Testing \(settings.activeLLMDisplayLabel)..."
        Task {
            do {
                let resp = try await llmClient.testConnection(config: cfg)
                await MainActor.run {
                    isTestingLLM = false
                    llmStatus = "Connected: \(resp.prefix(60))"
                }
            } catch {
                await MainActor.run {
                    isTestingLLM = false
                    llmStatus = error.localizedDescription
                }
            }
        }
    }
}
