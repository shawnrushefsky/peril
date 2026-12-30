import SwiftUI

public struct BoardGeneratorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject public var settings: SettingsStore
    @ObservedObject public var boardStore: BoardStore
    @ObservedObject public var questionBank: QuestionBankStore
    public var autoStartVoice: Bool = false
    public var onBoardCreated: (GameBoard) -> Void

    @StateObject private var micRecorder = DesktopMicRecorder()
    @State private var mode: BoardGenerationMode = .hybridCurated
    @State private var seriesGameCount: Int = 1
    @State private var trulyRandom: Bool = false
    @State private var theme: String = ""
    @State private var difficulty: String = "Classic"
    @State private var extraNotes: String = ""
    @State private var isGenerating: Bool = false
    @State private var isTranscribingVoice: Bool = false
    @State private var autoBuildAfterVoice: Bool = false
    @State private var voiceStatusText: String?
    @State private var progressText: String = ""
    @State private var errorMessage: String?

    private let generator = BoardGeneratorService()
    private let sttService = STTService()

    public init(
        settings: SettingsStore,
        boardStore: BoardStore,
        questionBank: QuestionBankStore,
        autoStartVoice: Bool = false,
        onBoardCreated: @escaping (GameBoard) -> Void
    ) {
        self.settings = settings
        self.boardStore = boardStore
        self.questionBank = questionBank
        self.autoStartVoice = autoStartVoice
        self.onBoardCreated = onBoardCreated
        _autoBuildAfterVoice = State(initialValue: autoStartVoice)
    }
    private let difficulties = ["Casual", "Classic", "Tournament"]
    private let exampleThemes = [
        "Science, Space & History",
        "Movies, Music & TV",
        "World Travel & Food",
        "Literature, Art & Tech"
    ]

    public var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: "Create a board", subtitle: "Choose a theme and how you want to build the clues.") {
                Button("Close") { dismiss() }
                    .buttonStyle(StudioGoldButtonStyle())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
            // Local Pre-Validated Question Bank Status Bar
            HStack(spacing: 10) {
                Image(systemName: "books.vertical.fill")
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pre-Validated Question Bank: \(questionBank.totalCount) clues across \(questionBank.categoryCount) categories")
                        .font(.callout.bold())
                    if let status = questionBank.bankStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(questionBank.isGrowingBank ? "Indexing..." : "Grow Bank (+500)") {
                    Task { _ = await questionBank.growBankFromOpenSources() }
                }
                .controlSize(.small)
                .disabled(questionBank.isGrowingBank || isGenerating)
            }
            .padding(10)
            .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))

            // Voice Prompt Studio Bar (Mac Microphone -> STT -> Auto-fill / Auto-Build!)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Button {
                        toggleDesktopVoicePrompt()
                    } label: {
                        Label(
                            micRecorder.isRecording
                                ? "Listening... Click to Finish"
                                : (isTranscribingVoice ? "Transcribing..." : "Speak Board Prompt"),
                            systemImage: micRecorder.isRecording ? "stop.circle.fill" : "mic.fill"
                        )
                    }
                    .buttonStyle(StudioGlassButtonStyle(accent: micRecorder.isRecording ? StudioPalette.crimson : StudioPalette.gold))
                    .disabled(isGenerating || isTranscribingVoice)

                    if micRecorder.isRecording {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.14))
                                Capsule()
                                    .fill(LinearGradient(colors: [StudioPalette.emerald, StudioPalette.gold, StudioPalette.crimson], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(8, geo.size.width * micRecorder.audioLevel))
                            }
                        }
                        .frame(width: 90, height: 10)
                    }

                    Spacer()

                    Toggle("Auto-Build After Speaking", isOn: $autoBuildAfterVoice)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                if let vStatus = voiceStatusText ?? micRecorder.errorMessage {
                    Text(vStatus)
                        .font(.caption)
                        .foregroundStyle(micRecorder.errorMessage != nil ? Color.orange : StudioPalette.workspaceText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Say e.g. \"Make a 3-game hard series about 90s sci-fi movies\" or \"Winter holidays board\" — auto-fills theme, series length & difficulty!")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(micRecorder.isRecording ? StudioPalette.crimson.opacity(0.16) : StudioPalette.gold.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(micRecorder.isRecording ? StudioPalette.crimson.opacity(0.75) : StudioPalette.gold.opacity(0.35), lineWidth: 1.2)
            )

            // Series / Episode Length Selector
            VStack(alignment: .leading, spacing: 6) {
                Text("Episode Format").font(.headline)
                Picker("Format", selection: $seriesGameCount) {
                    Text("Single Show (61 clues)").tag(1)
                    Text("2-Game Series (122 clues)").tag(2)
                    Text("3-Game Series (183 clues)").tag(3)
                }
                .pickerStyle(.segmented)
                Text(seriesGameCount == 1
                     ? "Builds one complete 61-clue board (Single, Double & Final Peril)."
                     : "Showrunner plans a cohesive \(seriesGameCount)-chapter story arc around your theme with 0 repeated categories or answers, and auto-queues all \(seriesGameCount) games for a Champion of Champions tournament!")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Generation Mode Selector
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Board Sourcing Mode").font(.headline)
                    Spacer()
                    if mode != .bankOnly && settings.hasConfiguredBoardWriterLLM {
                        Label("Writer: \(settings.activeBoardWriterDisplayLabel)", systemImage: "sparkles")
                            .font(.caption2.bold())
                            .foregroundStyle(StudioPalette.workspaceSuccess)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(StudioPalette.emerald.opacity(0.14), in: Capsule())
                    }
                }
                Picker("Mode", selection: $mode) {
                    ForEach(BoardGenerationMode.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                Text(mode.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if mode != .bankOnly && !settings.hasConfiguredBoardWriterLLM {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text("No Board Writer LLM credentials configured — switch to \"Verified Bank Only\" to curate offline, or configure an LLM (or Sign in with ChatGPT) in Settings.")
                        .font(.caption)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            } else if mode != .bankOnly, let smallWarning = settings.smallModelBoardWarning {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(smallWarning)
                            .font(.caption)
                            .foregroundStyle(StudioPalette.workspaceText)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Switch to Verified Bank Only (6,106 curated clues)") {
                            mode = .bankOnly
                        }
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.55), lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("General Theme & Inspiration").font(.headline)
                    Spacer()
                    Toggle("🎲 Truly Random Categories", isOn: $trulyRandom)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                TextField(
                    trulyRandom
                        ? "Truly Random — all 12 categories will be chosen randomly!"
                        : "Episode theme (e.g. Winter Holidays, 90s Cinema, Science & Space, Cozy Night In)...",
                    text: $theme
                )
                .textFieldStyle(.roundedBorder)
                .disabled(trulyRandom)
                .opacity(trulyRandom ? 0.55 : 1.0)
                Text(
                    trulyRandom
                        ? "Zero theme constraints — picks 12 completely random, unrelated categories (plus occasional Photo & Musical clues!)."
                        : "Guides the whole board — Peril builds varied Jeopardy angles, themed wordplay, Final Peril, and Photo/Musical clues around your theme."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button("🎲 Truly Random") {
                        trulyRandom = true
                        theme = ""
                    }
                    .buttonStyle(.bordered)
                    .tint(trulyRandom ? StudioPalette.gold : nil)
                    .controlSize(.small)

                    ForEach(exampleThemes, id: \.self) { ex in
                        Button(ex) {
                            trulyRandom = false
                            theme = ex
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Difficulty").font(.headline)
                    Picker("Difficulty", selection: $difficulty) {
                        ForEach(difficulties, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }

            if mode != .bankOnly {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Optional Producer Notes").font(.headline)
                    TextField("e.g. Give categories punny titles, family-friendly...", text: $extraNotes)
                        .textFieldStyle(.roundedBorder)
                }
            }

            if let err = errorMessage {
                Text(err)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }

            Text(boardCostNote)
                .font(.caption)
                .foregroundStyle(.secondary)

            if isGenerating {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(progressText.isEmpty ? "Building 61-clue board..." : progressText)
                        .font(.callout.bold())
                }
            }

            Spacer()

                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(StudioGlassButtonStyle())
                        .disabled(isGenerating)
                    Button {
                        generate()
                    } label: {
                        Label(
                            isGenerating
                                ? "Building..."
                                : (seriesGameCount > 1 ? "Build \(seriesGameCount)-Game Series (\(seriesGameCount * 61) Clues)" : "Build 61-Clue Board"),
                            systemImage: seriesGameCount > 1 ? "trophy.fill" : (mode == .bankOnly ? "books.vertical" : "sparkles")
                        )
                    }
                    .buttonStyle(StudioGoldButtonStyle())
                    .disabled(isGenerating || (mode != .bankOnly && !settings.hasConfiguredBoardWriterLLM))
                }
                }
                .padding(24)
            }
        }
        .foregroundStyle(StudioPalette.workspaceText)
        .background(StudioPalette.workspace)
        .tint(StudioPalette.boardBlueTop)
        .preferredColorScheme(.dark)
        .frame(width: 680, height: 735)
        .onAppear {
            if autoStartVoice && !micRecorder.isRecording && !isGenerating {
                startDesktopVoiceRecording()
            }
        }
        .onDisappear {
            micRecorder.cancelRecording()
        }
    }

    private func toggleDesktopVoicePrompt() {
        if micRecorder.isRecording {
            let wav = micRecorder.stopRecordingAndExportWAV()
            processDesktopVoiceWAV(wav)
        } else {
            startDesktopVoiceRecording()
        }
    }

    private func startDesktopVoiceRecording() {
        errorMessage = nil
        voiceStatusText = "🎙️ Listening on Mac mic — speak your board theme (auto-stops when you pause)..."
        Task {
            _ = await micRecorder.startRecording(maxDurationSeconds: 14.0, silenceAutoStopSeconds: 1.8) { wav in
                self.processDesktopVoiceWAV(wav)
            }
        }
    }

    private func processDesktopVoiceWAV(_ wav: Data) {
        guard !wav.isEmpty else {
            voiceStatusText = "Didn't catch any audio — click Speak Board Prompt to try again."
            return
        }
        isTranscribingVoice = true
        voiceStatusText = "✨ Transcribing your voice prompt..."

        let sttKey = settings.customSTTAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let sttCfg = STTConfig(
            preferredProvider: settings.sttProvider,
            geminiAPIKey: settings.geminiAPIKey,
            geminiModel: settings.geminiModel,
            openAIAPIKey: settings.openAIAPIKey,
            elevenLabsAPIKey: settings.elevenLabsAPIKey,
            openAISTTModel: settings.openAISTTModel,
            elevenLabsSTTModel: settings.elevenLabsSTTModel,
            customSTTEndpointURL: settings.customSTTEndpointURL,
            customSTTAPIKey: sttKey.isEmpty ? settings.customLLMAPIKey : sttKey,
            customSTTModel: settings.customSTTModel,
            customSTTAuthStyle: settings.customSTTAuthStyle
        )

        Task {
            do {
                let transcript = try await sttService.transcribe(
                    audioData: wav,
                    mimeType: "audio/wav",
                    hintPhrases: ["Peril", "Jeopardy", "Champion of Champions", "truly random", "trilogy", "2-game", "3-game", "hybrid", "offline", "casual", "classic", "tournament"],
                    config: sttCfg,
                    costTitle: "Board prompt transcription"
                ).trimmingCharacters(in: .whitespacesAndNewlines)

                await MainActor.run {
                    isTranscribingVoice = false
                    guard !transcript.isEmpty else {
                        voiceStatusText = "Didn't catch any words — click Speak Board Prompt to try again."
                        return
                    }
                    let parsed = VoiceBoardPromptParser.parse(transcript)
                    if let c = parsed.seriesGameCount { seriesGameCount = c }
                    if let d = parsed.difficulty { difficulty = d }
                    if let m = parsed.mode { mode = m }
                    if parsed.trulyRandom {
                        trulyRandom = true
                        theme = ""
                    } else if !parsed.theme.isEmpty {
                        trulyRandom = false
                        theme = parsed.theme
                    }
                    if mode != .bankOnly && !settings.hasConfiguredBoardWriterLLM {
                        mode = .bankOnly
                    }
                    voiceStatusText = "🎙️ Heard: \"\(parsed.rawTranscript)\""
                    if autoBuildAfterVoice && (trulyRandom || !theme.isEmpty) {
                        generate()
                    }
                }
            } catch {
                await MainActor.run {
                    isTranscribingVoice = false
                    voiceStatusText = nil
                    errorMessage = "Voice transcription failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private var boardCostNote: String {
        let config = settings.makeBoardWriterLLMConfig()
        guard let config, config.isConfigured else {
            return mode == .bankOnly ? "No API cost for a local Question Bank board." : "Cloud costs appear after a board is generated."
        }
        let localEndpoint = config.provider == .custom && !config.useBasetenCLI
            && (config.customBaseURL.flatMap { URL(string: $0) }.map(APIPricing.isLoopback) ?? false)
        if (config.provider.isLocal && !config.usesOllamaCloud) || localEndpoint {
            return "No API cost for local board generation."
        }
        if config.provider == .openai && config.openAIAuthMode == .chatGPTOAuth {
            return "Board generation uses your ChatGPT plan."
        }
        return "Review the estimated generation cost on the board card or in Settings → API costs."
    }

    private func generate() {
        isGenerating = true
        errorMessage = nil
        progressText = seriesGameCount > 1
            ? "Planning \(seriesGameCount)-game story arc & selecting clues..."
            : "Selecting top matching pre-validated clues..."

        let cfg: LLMConfig? = settings.makeBoardWriterLLMConfig()
        let topic = trulyRandom ? "" : theme
        let isRandom = trulyRandom
        let diff = difficulty
        let notes = extraNotes
        let chosenMode = mode
        let count = seriesGameCount
        let candidateLimit = count > 1 ? max(360, count * 160) : 190
        let candidates = questionBank.candidateSnapshot(forTheme: topic, difficulty: diff, limit: candidateLimit, trulyRandom: isRandom)

        Task {
            do {
                if count > 1 {
                    let boards = try await generator.generateTournamentSeries(
                        gameCount: count,
                        theme: topic,
                        difficulty: diff,
                        extraInstructions: notes,
                        mode: chosenMode,
                        trulyRandom: isRandom,
                        bankCandidates: candidates,
                        recentClues: questionBank.recentlyPlayedClues,
                        hostProfile: settings.activeHostProfile,
                        config: cfg
                    ) { status in
                        Task { @MainActor in
                            progressText = status
                        }
                    }
                    await MainActor.run {
                        for b in boards {
                            try? boardStore.saveCustomBoard(b)
                        }
                        if let first = boards.first {
                            onBoardCreated(first)
                        }
                        isGenerating = false
                        dismiss()
                    }
                } else {
                    let board = try await generator.generateBoard(
                        theme: topic,
                        difficulty: diff,
                        extraInstructions: notes,
                        mode: chosenMode,
                        trulyRandom: isRandom,
                        bankCandidates: candidates,
                        recentClues: questionBank.recentlyPlayedClues,
                        hostProfile: settings.activeHostProfile,
                        config: cfg
                    ) { status in
                        Task { @MainActor in
                            progressText = status
                        }
                    }
                    await MainActor.run {
                        try? boardStore.saveCustomBoard(board)
                        onBoardCreated(board)
                        isGenerating = false
                        dismiss()
                    }
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isGenerating = false
                }
            }
        }
    }
}
