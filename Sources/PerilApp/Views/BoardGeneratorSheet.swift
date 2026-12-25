import SwiftUI

public struct BoardGeneratorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject public var settings: SettingsStore
    @ObservedObject public var boardStore: BoardStore
    @ObservedObject public var questionBank: QuestionBankStore
    public var onBoardCreated: (GameBoard) -> Void

    @State private var mode: BoardGenerationMode = .hybridCurated
    @State private var seriesGameCount: Int = 1
    @State private var trulyRandom: Bool = false
    @State private var theme: String = ""
    @State private var difficulty: String = "Classic"
    @State private var extraNotes: String = ""
    @State private var isGenerating: Bool = false
    @State private var progressText: String = ""
    @State private var errorMessage: String?

    private let generator = BoardGeneratorService()
    private let difficulties = ["Casual", "Classic", "Tournament"]
    private let exampleThemes = [
        "Science, Space & History",
        "Movies, Music & TV",
        "World Travel & Food",
        "Literature, Art & Tech"
    ]

    public var body: some View {
        ZStack {
            StudioBackdrop(animated: false)
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("CREATE CUSTOM PERIL BOARD")
                            .font(.system(size: 20, weight: .black, design: .rounded))
                            .tracking(1.5)
                            .foregroundStyle(StudioPalette.goldGradient)
                        Text("Curate from pre-validated open trivia clues, blend with AI, or generate 100% original clues.")
                            .font(.subheadline)
                            .foregroundStyle(StudioPalette.softText.opacity(0.85))
                    }
                    Spacer()
                    Button("Close") { dismiss() }
                        .buttonStyle(StudioGlassButtonStyle())
                }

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
                Text("Board Sourcing Mode").font(.headline)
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

            if mode != .bankOnly && !settings.hasConfiguredLLM {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text("No \(settings.activeLLMDisplayLabel) credentials configured — switch to \"Verified Bank Only\" to curate offline, or configure an LLM (or Sign in with ChatGPT) in Settings.")
                        .font(.caption)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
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
                    .disabled(isGenerating || (mode != .bankOnly && !settings.hasConfiguredLLM))
                }
            }
            .padding(22)
        }
        .preferredColorScheme(.dark)
        .frame(width: 660, height: 645)
    }

    private func generate() {
        isGenerating = true
        errorMessage = nil
        progressText = seriesGameCount > 1
            ? "Planning \(seriesGameCount)-game story arc & selecting clues..."
            : "Selecting top matching pre-validated clues..."

        let cfg: LLMConfig? = settings.hasConfiguredLLM ? settings.makeActiveLLMConfig() : nil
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
