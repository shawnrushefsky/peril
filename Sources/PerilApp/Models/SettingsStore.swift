import Foundation
import SwiftUI

private struct PersistedSettings: Codable {
    var llmProvider: String?
    var geminiAPIKey: String?
    var geminiModel: String?
    var openAIAuthMode: String?
    var openAIAPIKey: String?
    var openAIModel: String?
    var chatGPTHostId: String?
    var chatGPTOAuthSession: ChatGPTOAuthSession?
    var anthropicAPIKey: String?
    var anthropicModel: String?
    var ollamaBaseURL: String?
    var ollamaModel: String?
    var lmStudioBaseURL: String?
    var lmStudioModel: String?
    var customLLMBaseURL: String?
    var customLLMAPIKey: String?
    var customLLMModel: String?
    var customLLMAuthStyle: String?
    var useBasetenCLI: Bool?
    var boardWriterMode: String?
    var boardWriterProvider: String?
    var boardWriterModel: String?

    var sttProvider: String?
    var openAISTTModel: String?
    var elevenLabsSTTModel: String?
    var customSTTEndpointURL: String?
    var customSTTAPIKey: String?
    var customSTTModel: String?
    var customSTTAuthStyle: String?

    var ttsProvider: String?
    var elevenLabsAPIKey: String?
    var elevenLabsVoiceId: String?
    var elevenLabsModelId: String?
    var openAITTSVoiceId: String?
    var openAITTSModel: String?
    var kokoroBaseURL: String?
    var kokoroVoiceId: String?
    var kokoroModel: String?
    var voiceStability: Double?
    var voiceSimilarityBoost: Double?
    var voiceStyle: Double?
    var voiceSpeed: Double?
    var hostVoiceEnabled: Bool?

    var hostName: String?
    var hostPersonaPreset: String?
    var hostBackground: String?
    var hostPersonality: String?
    var hostIntroEnabled: Bool?
    var compiledHostPersonaPrompt: String?
    var compiledHostVoiceDirection: String?
    var compiledHostPersonaSignature: String?
    var compiledHostPersonaModel: String?
    var fastJudgingEnabled: Bool?
    var judgeOnlyMode: Bool?

    var questionStrictness: String?
    var buzzerLockoutMs: Int?
    var answerTimeSeconds: Int?
    var groupFinalWagerSeconds: Int?
    var extendedRulingReview: Bool?
    var buzzWindowSeconds: Int?
    var finalPerilSeconds: Int?
    var soundEffectsEnabled: Bool?
    var lobbyMusicEnabled: Bool?
    var sfxVolume: Double?
    var musicVolume: Double?
    var maxPlayers: Int?

    var httpPort: Int?
    var httpsPort: Int?
    var customPublicURL: String?
    var hostedJoinEnabled: Bool?
    var hostedRelayBaseURL: String?
    var hostedRoomId: String?
    var hostedRoomSecret: String?
    var mcpServerEnabled: Bool?
    var mcpAuthToken: String?
}

@MainActor
public final class SettingsStore: ObservableObject {
    private var isBootstrapping = true
    public let persistToDisk: Bool
    /// Optional isolated storage root for tests (defaults to `~/Library/Application Support/Peril`).
    public var appSupportDirectoryOverride: URL? = nil

    // MARK: - LLM Settings
    @Published public var llmProvider: LLMProviderKind { didSet { save() } }
    @Published public var geminiAPIKey: String { didSet { save() } }
    @Published public var geminiModel: String { didSet { save() } }
    @Published public var openAIAuthMode: OpenAIAuthMode { didSet { save() } }
    @Published public var openAIAPIKey: String { didSet { save() } }
    @Published public var openAIModel: String { didSet { save() } }
    @Published public var chatGPTHostId: String { didSet { save() } }
    @Published public var chatGPTOAuthSession: ChatGPTOAuthSession? { didSet { syncChatGPTTokenManager(); save() } }
    @Published public var anthropicAPIKey: String { didSet { save() } }
    @Published public var anthropicModel: String { didSet { save() } }
    @Published public var ollamaBaseURL: String { didSet { save() } }
    @Published public var ollamaModel: String { didSet { save() } }
    @Published public var lmStudioBaseURL: String { didSet { save() } }
    @Published public var lmStudioModel: String { didSet { save() } }
    @Published public var customLLMBaseURL: String { didSet { save() } }
    @Published public var customLLMAPIKey: String { didSet { save() } }
    @Published public var customLLMModel: String { didSet { save() } }
    @Published public var customLLMAuthStyle: CustomAuthHeaderStyle { didSet { save() } }
    @Published public var useBasetenCLI: Bool { didSet { save() } }
    @Published public var boardWriterMode: BoardWriterModelMode { didSet { save() } }
    @Published public var boardWriterProvider: LLMProviderKind { didSet { save() } }
    @Published public var boardWriterModel: String { didSet { save() } }
    @Published public var trussRCImportedProfile: String? = nil

    // MARK: - STT Settings
    @Published public var sttProvider: STTProviderKind { didSet { save() } }
    @Published public var openAISTTModel: String { didSet { save() } }
    @Published public var elevenLabsSTTModel: String { didSet { save() } }
    @Published public var customSTTEndpointURL: String { didSet { save() } }
    @Published public var customSTTAPIKey: String { didSet { save() } }
    @Published public var customSTTModel: String { didSet { save() } }
    @Published public var customSTTAuthStyle: CustomAuthHeaderStyle { didSet { save() } }

    // MARK: - Host Voice TTS Settings (ElevenLabs / OpenAI Audio / Kokoro Local / macOS)
    @Published public var ttsProvider: TTSProviderKind { didSet { save() } }
    @Published public var elevenLabsAPIKey: String { didSet { save() } }
    @Published public var elevenLabsVoiceId: String { didSet { save() } }
    @Published public var elevenLabsModelId: String { didSet { save() } }
    @Published public var openAITTSVoiceId: String { didSet { save() } }
    @Published public var openAITTSModel: String { didSet { save() } }
    @Published public var kokoroBaseURL: String { didSet { save() } }
    @Published public var kokoroVoiceId: String { didSet { save() } }
    @Published public var kokoroModel: String { didSet { save() } }
    @Published public var voiceStability: Double { didSet { save() } }
    @Published public var voiceSimilarityBoost: Double { didSet { save() } }
    @Published public var voiceStyle: Double { didSet { save() } }
    @Published public var voiceSpeed: Double { didSet { save() } }
    @Published public var hostVoiceEnabled: Bool { didSet { save() } }

    // MARK: - Host Persona & Judging Speed
    @Published public var hostName: String { didSet { save() } }
    @Published public var hostPersonaPreset: HostPersonaPreset { didSet { save() } }
    @Published public var hostBackground: String { didSet { save() } }
    @Published public var hostPersonality: String { didSet { save() } }
    @Published public var hostIntroEnabled: Bool { didSet { save() } }
    @Published public var compiledHostPersonaPrompt: String { didSet { save() } }
    @Published public var compiledHostVoiceDirection: String { didSet { save() } }
    @Published public var compiledHostPersonaSignature: String { didSet { save() } }
    @Published public var compiledHostPersonaModel: String { didSet { save() } }
    @Published public var fastJudgingEnabled: Bool { didSet { save() } }
    /// When enabled, the live fast/local model performs ONLY judging (`{"verdict": ..., "confidence": ...}`)
    /// while all spoken host dialogue is rendered instantaneously from the board's bundled smart-model templates!
    @Published public var judgeOnlyMode: Bool { didSet { save() } }

    // MARK: - Game Rules & Audio Settings
    @Published public var questionStrictness: QuestionStrictness { didSet { save() } }
    @Published public var buzzerLockoutMs: Int { didSet { save() } }
    @Published public var answerTimeSeconds: Int { didSet { save() } }
    @Published public var groupFinalWagerSeconds: Int { didSet { save() } }
    @Published public var extendedRulingReview: Bool { didSet { save() } }
    @Published public var buzzWindowSeconds: Int { didSet { save() } }
    @Published public var finalPerilSeconds: Int { didSet { save() } }
    @Published public var soundEffectsEnabled: Bool { didSet { save() } }
    @Published public var lobbyMusicEnabled: Bool { didSet { save() } }
    @Published public var sfxVolume: Double { didSet { save() } }
    @Published public var musicVolume: Double { didSet { save() } }
    @Published public var maxPlayers: Int { didSet { save() } }

    // MARK: - Network Settings
    @Published public var httpPort: Int { didSet { save() } }
    @Published public var httpsPort: Int { didSet { save() } }
    @Published public var customPublicURL: String { didSet { save() } }
    @Published public var hostedJoinEnabled: Bool { didSet { save() } }
    @Published public var hostedRelayBaseURL: String { didSet { save() } }
    @Published public var hostedRoomId: String { didSet { save() } }
    @Published public var hostedRoomSecret: String { didSet { save() } }
    @Published public var mcpServerEnabled: Bool { didSet { save() } }
    @Published public var mcpAuthToken: String { didSet { save() } }

    public init(persistToDisk: Bool = true) {
        self.persistToDisk = persistToDisk
        let env = ProcessInfo.processInfo.environment
        let defaults = UserDefaults.standard
        let fileURL = Self.defaultSettingsFileURL()

        // Load from unified settings.json if present; otherwise auto-migrate from UserDefaults!
        let disk: PersistedSettings? = {
            guard persistToDisk, let data = try? Data(contentsOf: fileURL) else { return nil }
            return try? JSONDecoder().decode(PersistedSettings.self, from: data)
        }()

        func str(_ fromDisk: String?, _ udKey: String, _ fallback: String) -> String {
            if let v = fromDisk { return v }
            if let v = defaults.string(forKey: udKey) { return v }
            return fallback
        }
        func dbl(_ fromDisk: Double?, _ udKey: String, _ fallback: Double) -> Double {
            if let v = fromDisk { return v }
            if let v = defaults.object(forKey: udKey) as? Double { return v }
            return fallback
        }
        func integer(_ fromDisk: Int?, _ udKey: String, _ fallback: Int) -> Int {
            if let v = fromDisk { return v }
            if let v = defaults.object(forKey: udKey) as? Int { return v }
            return fallback
        }
        func flag(_ fromDisk: Bool?, _ udKey: String, _ fallback: Bool) -> Bool {
            if let v = fromDisk { return v }
            if let v = defaults.object(forKey: udKey) as? Bool { return v }
            return fallback
        }

        if let savedProvider = LLMProviderKind(rawValue: str(disk?.llmProvider, "peril.llmProvider", "")) {
            self.llmProvider = savedProvider
        } else if persistToDisk, let detectedLocal = Self.detectInstalledLocalJudgeProvider() {
            // Default fresh installs to a fast local judge when Ollama or LM Studio is already installed,
            // while Board & Clue Writer (.smartAuto) automatically uses any configured smart cloud model!
            self.llmProvider = detectedLocal
        } else {
            self.llmProvider = .gemini
        }
        self.geminiAPIKey = str(disk?.geminiAPIKey, "peril.geminiAPIKey", env["GEMINI_API_KEY"] ?? "")
        let loadedGeminiModel = str(disk?.geminiModel, "peril.geminiModel", LLMProviderKind.gemini.defaultModel)
        self.geminiModel = (loadedGeminiModel == "gemini-2.5-flash") ? LLMProviderKind.gemini.defaultModel : loadedGeminiModel

        let loadedOpenAIKey = str(disk?.openAIAPIKey, "peril.openAIAPIKey", env["OPENAI_API_KEY"] ?? "")
        self.openAIAPIKey = loadedOpenAIKey
        let loadedOAuthSession = disk?.chatGPTOAuthSession
        self.chatGPTOAuthSession = loadedOAuthSession
        if let rawAuthMode = disk?.openAIAuthMode, let parsedMode = OpenAIAuthMode(rawValue: rawAuthMode) {
            self.openAIAuthMode = parsedMode
        } else if loadedOAuthSession?.isSignedIn == true {
            self.openAIAuthMode = .chatGPTOAuth
        } else if !loadedOpenAIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.openAIAuthMode = .apiKey
        } else {
            self.openAIAuthMode = .chatGPTOAuth
        }
        let persistedHostId = disk?.chatGPTHostId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.chatGPTHostId = persistedHostId.isEmpty ? "urn:uuid:\(UUID().uuidString.lowercased())" : persistedHostId
        let loadedOpenAIModel = str(disk?.openAIModel, "peril.openAIModel", LLMProviderKind.openai.defaultModel)
        self.openAIModel = (loadedOpenAIModel == "gpt-4o-mini" || loadedOpenAIModel == "gpt-6.1-terra")
            ? LLMProviderKind.openai.defaultModel
            : loadedOpenAIModel

        self.anthropicAPIKey = str(disk?.anthropicAPIKey, "peril.anthropicAPIKey", env["ANTHROPIC_API_KEY"] ?? "")
        let loadedAnthropicModel = str(disk?.anthropicModel, "peril.anthropicModel", LLMProviderKind.anthropic.defaultModel)
        self.anthropicModel = (loadedAnthropicModel == "claude-sonnet-4-20250514") ? LLMProviderKind.anthropic.defaultModel : loadedAnthropicModel

        self.ollamaBaseURL = str(disk?.ollamaBaseURL, "peril.ollamaBaseURL", env["OLLAMA_HOST"] ?? "http://127.0.0.1:11434")
        self.ollamaModel = str(disk?.ollamaModel, "peril.ollamaModel", LLMProviderKind.ollama.defaultModel)
        self.lmStudioBaseURL = str(disk?.lmStudioBaseURL, "peril.lmStudioBaseURL", env["LM_STUDIO_URL"] ?? "http://127.0.0.1:1234/v1")
        self.lmStudioModel = str(disk?.lmStudioModel, "peril.lmStudioModel", LLMProviderKind.lmStudio.defaultModel)

        let loadedCustomURL = str(disk?.customLLMBaseURL, "peril.customLLMBaseURL", env["BASETEN_BASE_URL"] ?? "https://inference.baseten.co/v1")
        self.customLLMBaseURL = loadedCustomURL
        var loadedCustomKey = str(disk?.customLLMAPIKey, "peril.customLLMAPIKey", env["BASETEN_API_KEY"] ?? "")
        if persistToDisk && loadedCustomKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && loadedCustomURL.lowercased().contains("baseten.co"),
           let trussCred = BasetenTrussCredential.detectLocal() {
            loadedCustomKey = trussCred.apiKey
            self.trussRCImportedProfile = trussCred.profileName
        }
        self.customLLMAPIKey = loadedCustomKey
        self.customLLMModel = str(disk?.customLLMModel, "peril.customLLMModel", LLMProviderKind.custom.defaultModel)
        self.customLLMAuthStyle = CustomAuthHeaderStyle(rawValue: str(disk?.customLLMAuthStyle, "peril.customLLMAuthStyle", "")) ?? .bearer
        if let savedCLI = disk?.useBasetenCLI {
            self.useBasetenCLI = savedCLI
        } else {
            self.useBasetenCLI = persistToDisk
                && loadedCustomKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && loadedCustomURL.lowercased().contains("baseten.co")
                && BasetenCLIService.findBasetenBinary() != nil
        }

        self.boardWriterMode = BoardWriterModelMode(rawValue: str(disk?.boardWriterMode, "peril.boardWriterMode", "")) ?? .smartAuto
        self.boardWriterProvider = LLMProviderKind(rawValue: str(disk?.boardWriterProvider, "peril.boardWriterProvider", "")) ?? .gemini
        self.boardWriterModel = str(disk?.boardWriterModel, "peril.boardWriterModel", "")

        self.sttProvider = STTProviderKind(rawValue: str(disk?.sttProvider, "peril.sttProvider", "")) ?? .auto
        self.openAISTTModel = str(disk?.openAISTTModel, "peril.openAISTTModel", "gpt-transcribe")
        self.elevenLabsSTTModel = str(disk?.elevenLabsSTTModel, "peril.elevenLabsSTTModel", "scribe_v2")
        self.customSTTEndpointURL = str(disk?.customSTTEndpointURL, "peril.customSTTEndpointURL", env["BASETEN_STT_URL"] ?? "")
        self.customSTTAPIKey = str(disk?.customSTTAPIKey, "peril.customSTTAPIKey", "")
        self.customSTTModel = str(disk?.customSTTModel, "peril.customSTTModel", "whisper-large-v3-turbo")
        self.customSTTAuthStyle = CustomAuthHeaderStyle(rawValue: str(disk?.customSTTAuthStyle, "peril.customSTTAuthStyle", "")) ?? .bearer

        self.ttsProvider = TTSProviderKind(rawValue: str(disk?.ttsProvider, "peril.ttsProvider", "")) ?? .elevenLabs
        self.elevenLabsAPIKey = str(disk?.elevenLabsAPIKey, "peril.elevenLabsAPIKey", env["ELEVENLABS_API_KEY"] ?? "")
        self.elevenLabsVoiceId = str(disk?.elevenLabsVoiceId, "peril.elevenLabsVoiceId", ElevenLabsVoice.recommendedPresets[2].id)
        self.elevenLabsModelId = str(disk?.elevenLabsModelId, "peril.elevenLabsModelId", "eleven_flash_v2_5")
        self.openAITTSVoiceId = str(disk?.openAITTSVoiceId, "peril.openAITTSVoiceId", "cedar")
        self.openAITTSModel = str(disk?.openAITTSModel, "peril.openAITTSModel", "gpt-audio-mini")
        self.kokoroBaseURL = str(disk?.kokoroBaseURL, "peril.kokoroBaseURL", env["KOKORO_BASE_URL"] ?? "http://127.0.0.1:8880")
        self.kokoroVoiceId = str(disk?.kokoroVoiceId, "peril.kokoroVoiceId", "am_michael")
        self.kokoroModel = str(disk?.kokoroModel, "peril.kokoroModel", "kokoro")
        self.voiceStability = dbl(disk?.voiceStability, "peril.voiceStability", 0.58)
        self.voiceSimilarityBoost = dbl(disk?.voiceSimilarityBoost, "peril.voiceSimilarityBoost", 0.78)
        self.voiceStyle = dbl(disk?.voiceStyle, "peril.voiceStyle", 0.25)
        self.voiceSpeed = min(1.35, max(0.85, dbl(disk?.voiceSpeed, "peril.voiceSpeed", 1.0)))
        self.hostVoiceEnabled = flag(disk?.hostVoiceEnabled, "peril.hostVoiceEnabled", true)

        let loadedPreset = HostPersonaPreset(rawValue: str(disk?.hostPersonaPreset, "peril.hostPersonaPreset", "")) ?? .classic
        self.hostPersonaPreset = loadedPreset
        self.hostName = str(disk?.hostName, "peril.hostName", loadedPreset.defaultName)
        self.hostBackground = str(disk?.hostBackground, "peril.hostBackground", loadedPreset.defaultBackground)
        self.hostPersonality = str(disk?.hostPersonality, "peril.hostPersonality", loadedPreset.defaultPersonality)
        self.hostIntroEnabled = flag(disk?.hostIntroEnabled, "peril.hostIntroEnabled", true)
        self.compiledHostPersonaPrompt = str(disk?.compiledHostPersonaPrompt, "peril.compiledHostPersonaPrompt", "")
        self.compiledHostVoiceDirection = str(disk?.compiledHostVoiceDirection, "peril.compiledHostVoiceDirection", "")
        self.compiledHostPersonaSignature = str(disk?.compiledHostPersonaSignature, "peril.compiledHostPersonaSignature", "")
        self.compiledHostPersonaModel = str(disk?.compiledHostPersonaModel, "peril.compiledHostPersonaModel", "")
        self.fastJudgingEnabled = flag(disk?.fastJudgingEnabled, "peril.fastJudgingEnabled", true)
        self.judgeOnlyMode = flag(disk?.judgeOnlyMode, "peril.judgeOnlyMode", true)

        self.questionStrictness = QuestionStrictness(rawValue: str(disk?.questionStrictness, "peril.questionStrictness", "")) ?? .authentic
        self.buzzerLockoutMs = integer(disk?.buzzerLockoutMs, "peril.buzzerLockoutMs", 250)
        self.answerTimeSeconds = integer(disk?.answerTimeSeconds, "peril.answerTimeSeconds", 8)
        self.groupFinalWagerSeconds = max(0, min(120, disk?.groupFinalWagerSeconds ?? 45))
        self.extendedRulingReview = disk?.extendedRulingReview ?? false
        self.buzzWindowSeconds = integer(disk?.buzzWindowSeconds, "peril.buzzWindowSeconds", 6)
        self.finalPerilSeconds = integer(disk?.finalPerilSeconds, "peril.finalPerilSeconds", 30)
        self.soundEffectsEnabled = flag(disk?.soundEffectsEnabled, "peril.soundEffectsEnabled", true)
        self.lobbyMusicEnabled = flag(disk?.lobbyMusicEnabled, "peril.lobbyMusicEnabled", true)
        self.sfxVolume = dbl(disk?.sfxVolume, "peril.sfxVolume", 0.72)
        self.musicVolume = dbl(disk?.musicVolume, "peril.musicVolume", 0.34)
        self.maxPlayers = integer(disk?.maxPlayers, "peril.maxPlayers", 6)

        self.httpPort = integer(disk?.httpPort, "peril.httpPort", 8080)
        self.httpsPort = integer(disk?.httpsPort, "peril.httpsPort", 8443)
        self.customPublicURL = str(disk?.customPublicURL, "peril.customPublicURL", "")
        self.hostedJoinEnabled = flag(disk?.hostedJoinEnabled, "peril.hostedJoinEnabled", true)
        let savedRelay = str(disk?.hostedRelayBaseURL, "peril.hostedRelayBaseURL", "https://play.whatisperil.tv")
        self.hostedRelayBaseURL = savedRelay.isEmpty ? "https://play.whatisperil.tv" : savedRelay
        let existingRoom = str(disk?.hostedRoomId, "peril.hostedRoomId", "")
        self.hostedRoomId = existingRoom.count >= 6 ? existingRoom : Self.generateHostedToken(length: 8)
        let existingSecret = str(disk?.hostedRoomSecret, "peril.hostedRoomSecret", "")
        self.hostedRoomSecret = existingSecret.count >= 16 ? existingSecret : Self.generateHostedToken(length: 32)
        self.mcpServerEnabled = flag(disk?.mcpServerEnabled, "peril.mcpServerEnabled", false)
        let existingMCPToken = str(disk?.mcpAuthToken, "peril.mcpAuthToken", "")
        self.mcpAuthToken = existingMCPToken.count >= 16 ? existingMCPToken : Self.generateHostedToken(length: 32)

        self.isBootstrapping = false
        syncChatGPTTokenManager()
        // Persist migrated UserDefaults immediately into settings.json (0600 permissions)
        if disk == nil {
            save()
        }
    }

    private func syncChatGPTTokenManager() {
        guard persistToDisk else { return }
        let current = chatGPTOAuthSession
        let updater: @Sendable (ChatGPTOAuthSession?) -> Void = { [weak self] updated in
            Task { @MainActor in
                guard let self else { return }
                if self.chatGPTOAuthSession != updated {
                    self.chatGPTOAuthSession = updated
                }
            }
        }
        Task {
            await ChatGPTOAuthTokenManager.shared.configure(session: current, onSessionUpdated: updater)
        }
    }

    public func applyChatGPTOAuthSession(_ session: ChatGPTOAuthSession) {
        self.chatGPTOAuthSession = session
        self.openAIAuthMode = .chatGPTOAuth
        self.llmProvider = .openai
    }

    public func signOutChatGPT() {
        self.chatGPTOAuthSession = nil
    }

    public var isSignedInWithChatGPT: Bool {
        chatGPTOAuthSession?.isSignedIn == true
    }

    /// Reads `~/.trussrc` (from `truss login --browser` / `baseten auth login`) and applies the Baseten API key.
    @discardableResult
    public func importBasetenFromTrussRC(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> BasetenTrussCredential? {
        guard let cred = BasetenTrussCredential.detectLocal(homeDirectory: homeDirectory) else {
            return nil
        }
        if customLLMBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            customLLMBaseURL = "https://inference.baseten.co/v1"
        }
        customLLMAPIKey = cred.apiKey
        if customLLMBaseURL.lowercased().contains("inference.baseten.co") {
            customLLMAuthStyle = .bearer
        }
        trussRCImportedProfile = cred.profileName
        return cred
    }

    private func save() {
        guard !isBootstrapping, persistToDisk else { return }
        let payload = PersistedSettings(
            llmProvider: llmProvider.rawValue,
            geminiAPIKey: geminiAPIKey,
            geminiModel: geminiModel,
            openAIAuthMode: openAIAuthMode.rawValue,
            openAIAPIKey: openAIAPIKey,
            openAIModel: openAIModel,
            chatGPTHostId: chatGPTHostId,
            chatGPTOAuthSession: chatGPTOAuthSession,
            anthropicAPIKey: anthropicAPIKey,
            anthropicModel: anthropicModel,
            ollamaBaseURL: ollamaBaseURL,
            ollamaModel: ollamaModel,
            lmStudioBaseURL: lmStudioBaseURL,
            lmStudioModel: lmStudioModel,
            customLLMBaseURL: customLLMBaseURL,
            customLLMAPIKey: customLLMAPIKey,
            customLLMModel: customLLMModel,
            customLLMAuthStyle: customLLMAuthStyle.rawValue,
            useBasetenCLI: useBasetenCLI,
            boardWriterMode: boardWriterMode.rawValue,
            boardWriterProvider: boardWriterProvider.rawValue,
            boardWriterModel: boardWriterModel,
            sttProvider: sttProvider.rawValue,
            openAISTTModel: openAISTTModel,
            elevenLabsSTTModel: elevenLabsSTTModel,
            customSTTEndpointURL: customSTTEndpointURL,
            customSTTAPIKey: customSTTAPIKey,
            customSTTModel: customSTTModel,
            customSTTAuthStyle: customSTTAuthStyle.rawValue,
            ttsProvider: ttsProvider.rawValue,
            elevenLabsAPIKey: elevenLabsAPIKey,
            elevenLabsVoiceId: elevenLabsVoiceId,
            elevenLabsModelId: elevenLabsModelId,
            openAITTSVoiceId: openAITTSVoiceId,
            openAITTSModel: openAITTSModel,
            kokoroBaseURL: kokoroBaseURL,
            kokoroVoiceId: kokoroVoiceId,
            kokoroModel: kokoroModel,
            voiceStability: voiceStability,
            voiceSimilarityBoost: voiceSimilarityBoost,
            voiceStyle: voiceStyle,
            voiceSpeed: voiceSpeed,
            hostVoiceEnabled: hostVoiceEnabled,
            hostName: hostName,
            hostPersonaPreset: hostPersonaPreset.rawValue,
            hostBackground: hostBackground,
            hostPersonality: hostPersonality,
            hostIntroEnabled: hostIntroEnabled,
            compiledHostPersonaPrompt: compiledHostPersonaPrompt,
            compiledHostVoiceDirection: compiledHostVoiceDirection,
            compiledHostPersonaSignature: compiledHostPersonaSignature,
            compiledHostPersonaModel: compiledHostPersonaModel,
            fastJudgingEnabled: fastJudgingEnabled,
            judgeOnlyMode: judgeOnlyMode,
            questionStrictness: questionStrictness.rawValue,
            buzzerLockoutMs: buzzerLockoutMs,
            answerTimeSeconds: answerTimeSeconds,
            groupFinalWagerSeconds: groupFinalWagerSeconds,
            extendedRulingReview: extendedRulingReview,
            buzzWindowSeconds: buzzWindowSeconds,
            finalPerilSeconds: finalPerilSeconds,
            soundEffectsEnabled: soundEffectsEnabled,
            lobbyMusicEnabled: lobbyMusicEnabled,
            sfxVolume: sfxVolume,
            musicVolume: musicVolume,
            maxPlayers: maxPlayers,
            httpPort: httpPort,
            httpsPort: httpsPort,
            customPublicURL: customPublicURL,
            hostedJoinEnabled: hostedJoinEnabled,
            hostedRelayBaseURL: hostedRelayBaseURL,
            hostedRoomId: hostedRoomId,
            hostedRoomSecret: hostedRoomSecret,
            mcpServerEnabled: mcpServerEnabled,
            mcpAuthToken: mcpAuthToken
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        let url = settingsFileURL
        try? data.write(to: url, options: .atomic)
        // Lock permissions to owner read/write only (0600) since API keys live here
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public var activeLLMAPIKey: String {
        switch llmProvider {
        case .gemini: return geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        case .openai:
            if openAIAuthMode == .chatGPTOAuth {
                return chatGPTOAuthSession?.accessToken.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            return openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        case .anthropic: return anthropicAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        case .ollama, .lmStudio: return ""
        case .custom: return customLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public var activeLLMDisplayLabel: String {
        if llmProvider == .openai && openAIAuthMode == .chatGPTOAuth {
            return isSignedInWithChatGPT ? "ChatGPT Plan" : "ChatGPT (Sign In)"
        }
        if llmProvider == .custom && useBasetenCLI {
            return "Baseten CLI"
        }
        return llmProvider.displayName
    }

    public var activeLLMModel: String {
        switch llmProvider {
        case .gemini: return geminiModel.isEmpty ? LLMProviderKind.gemini.defaultModel : geminiModel
        case .openai: return openAIModel.isEmpty ? LLMProviderKind.openai.defaultModel : openAIModel
        case .anthropic: return anthropicModel.isEmpty ? LLMProviderKind.anthropic.defaultModel : anthropicModel
        case .ollama: return ollamaModel.isEmpty ? LLMProviderKind.ollama.defaultModel : ollamaModel
        case .lmStudio: return lmStudioModel.isEmpty ? LLMProviderKind.lmStudio.defaultModel : lmStudioModel
        case .custom: return customLLMModel.isEmpty ? LLMProviderKind.custom.defaultModel : customLLMModel
        }
    }

    public func isProviderConfigured(_ provider: LLMProviderKind) -> Bool {
        switch provider {
        case .ollama:
            return !ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .lmStudio:
            return !lmStudioBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .custom:
            if useBasetenCLI {
                return BasetenCLIService.findBasetenBinary() != nil
            }
            let url = customLLMBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if url.hasPrefix("http://localhost") || url.hasPrefix("http://127.0.0.1") {
                return !url.isEmpty
            }
            return !url.isEmpty && !customLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .openai:
            if openAIAuthMode == .chatGPTOAuth {
                return isSignedInWithChatGPT
            }
            return !openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .gemini:
            return !geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .anthropic:
            return !anthropicAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public var hasConfiguredLLM: Bool {
        isProviderConfigured(llmProvider)
    }

    public func makeLLMConfig(for provider: LLMProviderKind, modelOverride: String? = nil) -> LLMConfig {
        let baseURL: String?
        let apiKey: String
        let defaultModelForProvider: String
        switch provider {
        case .gemini:
            baseURL = nil
            apiKey = geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            defaultModelForProvider = geminiModel
        case .openai:
            baseURL = nil
            apiKey = openAIAuthMode == .chatGPTOAuth
                ? (chatGPTOAuthSession?.accessToken.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                : openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            defaultModelForProvider = openAIModel
        case .anthropic:
            baseURL = nil
            apiKey = anthropicAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            defaultModelForProvider = anthropicModel
        case .ollama:
            baseURL = ollamaBaseURL
            apiKey = ""
            defaultModelForProvider = ollamaModel
        case .lmStudio:
            baseURL = lmStudioBaseURL
            apiKey = ""
            defaultModelForProvider = lmStudioModel
        case .custom:
            baseURL = customLLMBaseURL
            apiKey = customLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            defaultModelForProvider = customLLMModel
        }
        let chosenModel: String = {
            let trimmed = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? defaultModelForProvider : trimmed
        }()
        return LLMConfig(
            provider: provider,
            apiKey: apiKey,
            model: chosenModel,
            customBaseURL: baseURL,
            customAuthStyle: provider.isLocal ? .bearer : customLLMAuthStyle,
            openAIAuthMode: openAIAuthMode,
            hasRefreshToken: provider == .openai && openAIAuthMode == .chatGPTOAuth && !(chatGPTOAuthSession?.refreshToken.isEmpty ?? true),
            useBasetenCLI: provider == .custom && useBasetenCLI
        )
    }

    /// Resolves the LLM used specifically for writing 61-clue trivia boards & multi-game series.
    /// Defaults to `.smartAuto`, which picks the smartest configured cloud/frontier model (even when
    /// your live judge is a fast local Ollama/LM Studio model!) and upgrades fast cloud judge models
    /// like `gemini-helium` or `gpt-6-luna` to `gemini-4-neon` / `gpt-6.3-astra` for clue writing.
    public func makeBoardWriterLLMConfig() -> LLMConfig? {
        switch boardWriterMode {
        case .sameAsJudge:
            return hasConfiguredLLM ? makeActiveLLMConfig() : nil

        case .custom:
            guard isProviderConfigured(boardWriterProvider) else { return nil }
            let trimmed = boardWriterModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetModel = trimmed.isEmpty ? boardWriterProvider.defaultBoardWriterModel : trimmed
            return makeLLMConfig(for: boardWriterProvider, modelOverride: targetModel)

        case .smartAuto:
            // 1. If the active judge is already a configured cloud provider, use it — upgrading fast judge
            // defaults to that provider's frontier board-writing model automatically.
            if !llmProvider.isLocal && isProviderConfigured(llmProvider) {
                let fastJudgeUpgradeSet: Set<String> = ["gemini-helium", "gemini-3.8-flash", "gpt-6-luna"]
                let currentLower = activeLLMModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let upgradedModel = fastJudgeUpgradeSet.contains(currentLower)
                    ? llmProvider.defaultBoardWriterModel
                    : activeLLMModel
                return makeLLMConfig(for: llmProvider, modelOverride: upgradedModel)
            }

            // 2. Active judge is a fast local model (or unconfigured): prefer any configured frontier cloud
            // provider for writing boards so you get blazing-fast local judging + smart cloud clue writing!
            let cloudPriority: [LLMProviderKind] = [.anthropic, .openai, .gemini, .custom]
            for cloud in cloudPriority where isProviderConfigured(cloud) {
                let targetModel = (cloud == .custom)
                    ? (customLLMModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cloud.defaultBoardWriterModel : customLLMModel)
                    : cloud.defaultBoardWriterModel
                return makeLLMConfig(for: cloud, modelOverride: targetModel)
            }

            // 3. 100% local setup (zero cloud credentials): fall back to active local model
            return hasConfiguredLLM ? makeActiveLLMConfig() : nil
        }
    }

    public var hasConfiguredBoardWriterLLM: Bool {
        makeBoardWriterLLMConfig()?.isConfigured == true
    }

    public var activeBoardWriterDisplayLabel: String {
        guard let cfg = makeBoardWriterLLMConfig() else {
            return "Offline Bank Only"
        }
        let providerLabel: String = {
            if cfg.provider == .openai && openAIAuthMode == .chatGPTOAuth {
                return "ChatGPT"
            }
            if cfg.provider == .custom && cfg.useBasetenCLI {
                return "Baseten CLI"
            }
            return cfg.provider.shortLabel
        }()
        return "\(providerLabel) (\(cfg.model))"
    }

    public var smallModelBoardWarning: String? {
        guard let writer = makeBoardWriterLLMConfig() else { return nil }
        return LocalModelRecommender.boardGenerationWarning(provider: writer.provider, modelId: writer.model)
    }

    public func makeActiveLLMConfig() -> LLMConfig {
        makeLLMConfig(for: llmProvider)
    }

    public struct AIModelOption: Identifiable, Sendable, Equatable {
        public let provider: LLMProviderKind
        public let model: String
        public let label: String
        public var id: String { "\(provider.rawValue)|\(model)" }
    }

    /// Returns all currently-configured provider+model choices available for AI contestants,
    /// starting with the active Live Judge model and Smart Board Writer model.
    public func availableAIModelOptions() -> [AIModelOption] {
        var options: [AIModelOption] = []
        var seen = Set<String>()

        func appendIfConfigured(_ provider: LLMProviderKind, model: String) {
            guard isProviderConfigured(provider) else { return }
            let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanModel.isEmpty else { return }
            let key = "\(provider.rawValue)|\(cleanModel.lowercased())"
            guard seen.insert(key).inserted else { return }
            let providerName: String = {
                if provider == .openai && openAIAuthMode == .chatGPTOAuth { return "ChatGPT" }
                if provider == .custom && useBasetenCLI { return "Baseten" }
                return provider.shortLabel
            }()
            options.append(AIModelOption(provider: provider, model: cleanModel, label: "\(providerName) · \(cleanModel)"))
        }

        // 1. Active judge & smart board writer first
        if hasConfiguredLLM {
            let active = makeActiveLLMConfig()
            appendIfConfigured(active.provider, model: active.model)
        }
        if let writer = makeBoardWriterLLMConfig() {
            appendIfConfigured(writer.provider, model: writer.model)
        }

        // 2. Every other configured provider's default & smart model
        // (Skip un-selected local servers whose default localhost URL wasn't installed/chosen so
        // cloud-only or offline users aren't assigned an unreachable localhost Ollama/LM Studio model.)
        for provider in LLMProviderKind.allCases where isProviderConfigured(provider) {
            if provider.isLocal && provider != llmProvider {
                let installedLocal = persistToDisk && Self.isLocalProviderInstalled(provider)
                let chosenForWriter = (boardWriterMode == .custom && boardWriterProvider == provider)
                guard installedLocal || chosenForWriter else { continue }
            }
            let cfg = makeLLMConfig(for: provider)
            appendIfConfigured(provider, model: cfg.model)
            appendIfConfigured(provider, model: provider.defaultBoardWriterModel)
        }
        return options
    }

    /// Resolves the LLM configuration used by a specific AI contestant.
    /// Respects any per-player provider/model override; otherwise falls back to the active LLM or Board Writer LLM.
    public func resolveLLMConfig(forAIPlayer player: Player) -> LLMConfig? {
        if let explicitProvider = player.aiLLMProvider, isProviderConfigured(explicitProvider) {
            let cfg = makeLLMConfig(for: explicitProvider, modelOverride: player.aiLLMModel)
            if cfg.isConfigured { return cfg }
        }
        if hasConfiguredLLM {
            let active = makeActiveLLMConfig()
            if active.isConfigured { return active }
        }
        if let writer = makeBoardWriterLLMConfig(), writer.isConfigured {
            return writer
        }
        return nil
    }

    /// Raw host profile reflecting the user's current inputs without attaching compiled synthesis text.
    public var rawHostProfile: HostProfile {
        HostProfile(
            name: hostName,
            preset: hostPersonaPreset,
            background: hostBackground,
            personality: hostPersonality,
            introEnabled: hostIntroEnabled
        )
    }

    /// True when a smart-model synthesized host prompt exists and matches the user's current host inputs.
    public var isHostPromptCompiledForCurrentProfile: Bool {
        let trimmed = compiledHostPersonaPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && compiledHostPersonaSignature == rawHostProfile.personaSourceSignature
    }

    /// Resolves the smartest available LLM for synthesizing host personality prompts from the user's
    /// notes + Jeopardy! transcript insights (prefers the smart Board Writer model, falling back to active LLM).
    public func makeSmartPromptSynthesisLLMConfig() -> LLMConfig? {
        if let smart = makeBoardWriterLLMConfig(), smart.isConfigured {
            return smart
        }
        if hasConfiguredLLM {
            let active = makeActiveLLMConfig()
            if active.isConfigured { return active }
        }
        return nil
    }

    public var smartPromptSynthesizerDisplayLabel: String {
        guard let cfg = makeSmartPromptSynthesisLLMConfig() else {
            return "No Smart Model Configured"
        }
        let providerLabel: String = {
            if cfg.provider == .openai && openAIAuthMode == .chatGPTOAuth {
                return "ChatGPT"
            }
            if cfg.provider == .custom && cfg.useBasetenCLI {
                return "Baseten CLI"
            }
            return cfg.provider.shortLabel
        }()
        return "\(providerLabel) (\(cfg.model))"
    }

    public func applyCompiledHostPersona(_ compiled: CompiledHostPersona, for profile: HostProfile) {
        compiledHostPersonaPrompt = compiled.systemPrompt
        compiledHostVoiceDirection = compiled.voiceDirection
        compiledHostPersonaSignature = profile.personaSourceSignature
        compiledHostPersonaModel = compiled.sourceModel
    }

    public func clearCompiledHostPersona() {
        compiledHostPersonaPrompt = ""
        compiledHostVoiceDirection = ""
        compiledHostPersonaSignature = ""
        compiledHostPersonaModel = ""
    }

    public var activeHostProfile: HostProfile {
        let raw = rawHostProfile
        let isFresh = isHostPromptCompiledForCurrentProfile
        return HostProfile(
            name: raw.name,
            preset: raw.preset,
            background: raw.background,
            personality: raw.personality,
            introEnabled: raw.introEnabled,
            compiledPersonaPrompt: isFresh ? compiledHostPersonaPrompt : nil,
            compiledVoiceDirection: isFresh ? compiledHostVoiceDirection : nil
        )
    }

    public func applyHostPreset(_ preset: HostPersonaPreset) {
        hostPersonaPreset = preset
        if preset != .custom {
            hostName = preset.defaultName
            hostBackground = preset.defaultBackground
            hostPersonality = preset.defaultPersonality
        }
    }

    public var hasElevenLabsKey: Bool {
        !elevenLabsAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var hasOpenAIAPIKey: Bool {
        !openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var hasConfiguredTTS: Bool {
        makeActiveTTSConfig().isConfigured
    }

    public var activeTTSBadgeLabel: String {
        switch ttsProvider {
        case .kokoro: return "Kokoro"
        case .openAI: return hasOpenAIAPIKey ? "OpenAI" : "macOS"
        case .elevenLabs: return hasElevenLabsKey ? "11Labs" : "macOS"
        case .system: return "macOS"
        }
    }

    public func makeActiveTTSConfig(overrideVoiceId: String? = nil) -> TTSConfig {
        switch ttsProvider {
        case .openAI:
            return TTSConfig(
                provider: .openAI,
                apiKey: openAIAPIKey,
                voiceId: overrideVoiceId ?? openAITTSVoiceId,
                modelId: openAITTSModel,
                stability: 0.5,
                similarityBoost: 0.75,
                style: 0.0,
                speed: voiceSpeed,
                baseURL: "",
                styleInstructions: activeHostProfile.effectiveVoiceDirection,
                cacheDirectory: audioCacheDirectory
            )
        case .kokoro:
            return TTSConfig(
                provider: .kokoro,
                apiKey: "",
                voiceId: overrideVoiceId ?? kokoroVoiceId,
                modelId: kokoroModel,
                stability: 0.5,
                similarityBoost: 0.75,
                style: 0.0,
                speed: voiceSpeed,
                baseURL: kokoroBaseURL,
                cacheDirectory: audioCacheDirectory
            )
        case .elevenLabs:
            return TTSConfig(
                provider: .elevenLabs,
                apiKey: elevenLabsAPIKey,
                voiceId: overrideVoiceId ?? elevenLabsVoiceId,
                modelId: elevenLabsModelId,
                stability: voiceStability,
                similarityBoost: voiceSimilarityBoost,
                style: voiceStyle,
                speed: voiceSpeed,
                baseURL: "",
                cacheDirectory: audioCacheDirectory
            )
        case .system:
            return TTSConfig(
                provider: .system,
                apiKey: "",
                voiceId: "",
                modelId: "system",
                stability: 0.5,
                similarityBoost: 0.75,
                style: 0.0,
                speed: voiceSpeed,
                baseURL: "",
                cacheDirectory: audioCacheDirectory
            )
        }
    }

    public static func defaultAppSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("Peril", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func defaultSettingsFileURL() -> URL {
        defaultAppSupportDirectory().appendingPathComponent("settings.json")
    }

    public static func isLocalProviderInstalled(_ provider: LLMProviderKind) -> Bool {
        let fm = FileManager.default
        switch provider {
        case .ollama:
            let ollamaPaths = [
                "/Applications/Ollama.app",
                "/usr/local/bin/ollama",
                "/opt/homebrew/bin/ollama",
                (NSHomeDirectory() as NSString).appendingPathComponent("Applications/Ollama.app")
            ]
            return ollamaPaths.contains(where: { fm.fileExists(atPath: $0) })
        case .lmStudio:
            let lmStudioPaths = [
                "/Applications/LM Studio.app",
                (NSHomeDirectory() as NSString).appendingPathComponent("Applications/LM Studio.app")
            ]
            return lmStudioPaths.contains(where: { fm.fileExists(atPath: $0) })
        default:
            return false
        }
    }

    public static func detectInstalledLocalJudgeProvider() -> LLMProviderKind? {
        if isLocalProviderInstalled(.ollama) { return .ollama }
        if isLocalProviderInstalled(.lmStudio) { return .lmStudio }
        return nil
    }

    public var appSupportDirectory: URL {
        if let override = appSupportDirectoryOverride {
            try? FileManager.default.createDirectory(at: override, withIntermediateDirectories: true)
            return override
        }
        return Self.defaultAppSupportDirectory()
    }

    public var settingsFileURL: URL { Self.defaultSettingsFileURL() }

    public var customBoardsDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("Boards", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public var audioCacheDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("AudioCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public var tlsDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("TLS", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public var customSoundsDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("Sounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public func rotateHostedRoom() {
        hostedRoomId = Self.generateHostedToken(length: 8)
        hostedRoomSecret = Self.generateHostedToken(length: 32)
    }

    public func rotateMCPToken() {
        mcpAuthToken = Self.generateHostedToken(length: 32)
    }

    public func mcpEndpointURL(activeHTTPPort: Int? = nil) -> String {
        let port = activeHTTPPort ?? httpPort
        return "http://127.0.0.1:\(port)/mcp"
    }

    public func mcpClientConfigJSON(activeHTTPPort: Int? = nil) -> String {
        let url = mcpEndpointURL(activeHTTPPort: activeHTTPPort)
        return """
        {
          "mcpServers": {
            "peril": {
              "type": "http",
              "url": "\(url)",
              "headers": {
                "Authorization": "Bearer \(mcpAuthToken)"
              }
            }
          }
        }
        """
    }

    public static func generateHostedToken(length: Int) -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        var result = ""
        result.reserveCapacity(length)
        for _ in 0..<length {
            result.append(chars[Int.random(in: 0..<chars.count)])
        }
        return result
    }
}
