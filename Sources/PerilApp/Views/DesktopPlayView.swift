import AppKit
import SwiftUI

/// Full native macOS desktop play view: spoiler-free TV game board on top with clickable tiles,
/// paired with a docked native player bar featuring a Spacebar buzzer, automatic Mac microphone
/// answering (with live level meter & silence auto-stop), typed fallback, Daily Double & Final Peril
/// wagering, and quick solo AI opponent setup.
public struct DesktopPlayView: View {
    @ObservedObject public var engine: GameEngine
    @ObservedObject public var settings: SettingsStore
    @ObservedObject public var boardStore: BoardStore
    @Binding public var desktopPlayerId: String?
    public let tournamentGames: Int
    public let onStartGame: () -> Void
    public let onOpenBoardBuilder: () -> Void
    public let onOpenSaveSheet: () -> Void
    public let onSwitchToHostConsole: () -> Void

    private enum MicPurpose: Equatable {
        case none
        case answer
        case boardPick
        case dailyDoubleWager
        case finalAnswer
    }

    @StateObject private var micRecorder = DesktopMicRecorder()
    @State private var micPurpose: MicPurpose = .none
    @State private var playerNameInput: String = ""
    @State private var playerOccupationInput: String = ""
    @State private var typedAnswerInput: String = ""
    @State private var wagerInputText: String = ""
    @State private var finalAnswerInput: String = ""
    @State private var lockoutFlashUntil: Date? = nil
    @State private var keyMonitor: Any? = nil

    private let gold = StudioPalette.gold
    private let emerald = StudioPalette.workspaceSuccess
    private let crimson = StudioPalette.workspaceError
    private let softText = StudioPalette.workspaceMuted

    public init(
        engine: GameEngine,
        settings: SettingsStore,
        boardStore: BoardStore,
        desktopPlayerId: Binding<String?>,
        tournamentGames: Int = 1,
        onStartGame: @escaping () -> Void,
        onOpenBoardBuilder: @escaping () -> Void,
        onOpenSaveSheet: @escaping () -> Void,
        onSwitchToHostConsole: @escaping () -> Void
    ) {
        self.engine = engine
        self.settings = settings
        self.boardStore = boardStore
        self._desktopPlayerId = desktopPlayerId
        self.tournamentGames = tournamentGames
        self.onStartGame = onStartGame
        self.onOpenBoardBuilder = onOpenBoardBuilder
        self.onOpenSaveSheet = onOpenSaveSheet
        self.onSwitchToHostConsole = onSwitchToHostConsole
    }

    private var activeDesktopPlayer: Player? {
        if let pid = desktopPlayerId, let found = engine.player(id: pid) {
            return found
        }
        return engine.players.first(where: { !$0.isAI })
    }

    private var resolvedPlayerId: String? {
        activeDesktopPlayer?.id
    }

    private var isLockedOutNow: Bool {
        if let until = lockoutFlashUntil, Date() < until { return true }
        if let pid = resolvedPlayerId,
           let lockMs = engine.buzzerLockoutUntilEpochMs[pid],
           GameEngine.nowEpochMs() < lockMs {
            return true
        }
        return false
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Spoiler-free full studio game stage (tiles clickable on .board when it's your turn!)
            TVBoardView(
                engine: engine,
                interactivePlayerId: resolvedPlayerId,
                onSelectClue: { catIdx, clueIdx in
                    guard let pid = resolvedPlayerId else { return }
                    cancelMic()
                    engine.selectClue(categoryIndex: catIdx, clueIndex: clueIdx, byPlayerId: pid)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.colorScheme, .dark)

            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [gold.opacity(0.65), StudioPalette.cyanGlow.opacity(0.35), gold.opacity(0.45)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 1.5)

            desktopPlayerDock
        }
        .onAppear {
            syncDesktopPlayerInputs()
            installSpacebarMonitor()
            autoArmAnswerMicIfReady()
        }
        .onDisappear {
            removeSpacebarMonitor()
            cancelMic()
        }
        .onChange(of: engine.phase) { _, newPhase in
            handlePhaseChange(newPhase)
        }
        .onChange(of: engine.selectingPlayerId) { _, picker in
            if micPurpose == .boardPick && picker != resolvedPlayerId { cancelMic() }
        }
        .onChange(of: engine.activeClue?.micReady) { _, _ in
            autoArmAnswerMicIfReady()
        }
        .onChange(of: engine.activeClue?.activeBuzzerPlayerId) { _, _ in
            autoArmAnswerMicIfReady()
        }
        .onChange(of: engine.voiceRetryNonce) { _, _ in
            autoArmAnswerMicIfReady()
        }
        .onChange(of: micRecorder.audioLevel) { _, level in
            if level > 0.1, let id = desktopPlayerId {
                engine.noteMicActivity(playerId: id)
            }
        }
        .onChange(of: engine.isPaused) { _, paused in
            if paused {
                cancelMic()
            } else {
                autoArmAnswerMicIfReady()
            }
        }
    }

    // MARK: - Bottom Desktop Player Control Dock

    private var desktopPlayerDock: some View {
        HStack(spacing: 14) {
            // Left: Active Desktop Player identity pill
            desktopIdentityBadge

            Divider()
                .frame(height: 46)
                .overlay(StudioPalette.workspaceBorder)

            // Center: Context-sensitive phase controls (Buzzer / Mic / Wager / Lobby / Final)
            Group {
                switch engine.phase {
                case .lobby:
                    lobbyDockControls
                case .roundIntro:
                    roundIntroDockControls
                case .board:
                    boardDockControls
                case .dailyDoubleIntro, .dailyDoubleWager:
                    dailyDoubleDockControls
                case .clueReading, .buzzersOpen, .reboundPause:
                    buzzerDockControls
                case .playerAnswering:
                    answeringDockControls
                case .judging, .clueResult:
                    resultDockControls
                case .finalCategoryWager:
                    finalWagerDockControls
                case .finalClueAnswering:
                    finalAnswerDockControls
                case .finalReveal:
                    finalRevealDockControls
                case .gameOver:
                    gameOverDockControls
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right: Compact spoiler-free utility actions
            utilityDockControls
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 82)
        .background(StudioPalette.workspace)
        .foregroundStyle(StudioPalette.workspaceText)
        .environment(\.colorScheme, .dark)
    }

    private var desktopIdentityBadge: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let player = activeDesktopPlayer {
                let accent = Color(hex: player.colorHex) ?? gold
                HStack(spacing: 6) {
                    Circle()
                        .fill(accent)
                        .frame(width: 9, height: 9)
                        .shadow(color: accent.opacity(0.9), radius: 4)
                    Text(player.name)
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .foregroundStyle(StudioPalette.workspaceText)
                        .lineLimit(1)
                }
                Text(formatMoney(player.score))
                    .font(.system(size: 13, weight: .black, design: .monospaced))
                    .foregroundStyle(player.score < 0 ? crimson : gold)
            } else if engine.isAllAIGame {
                HStack(spacing: 6) {
                    Image(systemName: "cpu.fill")
                        .font(.caption.bold())
                        .foregroundStyle(StudioPalette.gold)
                    Text("ALL-AI MATCH")
                        .font(.system(size: 12, weight: .black, design: .rounded))
                        .foregroundStyle(StudioPalette.gold)
                }
                Text("\(engine.players.count) AI Contestant\(engine.players.count == 1 ? "" : "s")")
                    .font(.caption2.bold())
                    .foregroundStyle(softText.opacity(0.85))
            } else {
                Button {
                    registerDefaultDesktopPlayer()
                } label: {
                    Label("Join on Mac", systemImage: "person.badge.plus")
                        .font(.caption.bold())
                }
                .buttonStyle(StudioGoldButtonStyle())
            }
        }
        .frame(minWidth: 112, alignment: .leading)
    }

    // MARK: - Phase Controls

    private var lobbyDockControls: some View {
        HStack(spacing: 10) {
            if engine.isAllAIGame {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles.tv.fill")
                        .foregroundStyle(StudioPalette.gold)
                    Text("Spectating All-AI Exhibition — add or swap models, or join in anytime.")
                        .font(.callout.bold())
                        .foregroundStyle(StudioPalette.workspaceText)
                        .lineLimit(1)
                }

                Button("Join as Human") {
                    registerDefaultDesktopPlayer()
                }
                .buttonStyle(StudioGlassButtonStyle())
                .controlSize(.small)
                .disabled(engine.players.count >= settings.maxPlayers)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text("YOUR NAME")
                        .font(.system(size: 9, weight: .black))
                        .foregroundStyle(softText.opacity(0.75))
                    TextField("Your name", text: $playerNameInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 125)
                        .onSubmit { applyDesktopProfile() }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("JOB / HOMETOWN (OPTIONAL)")
                        .font(.system(size: 9, weight: .black))
                        .foregroundStyle(softText.opacity(0.75))
                    TextField("e.g. Designer from Austin, TX", text: $playerOccupationInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 185)
                        .onSubmit { applyDesktopProfile() }
                }

                Button("Update") {
                    applyDesktopProfile()
                }
                .buttonStyle(StudioGlassButtonStyle())
                .controlSize(.small)
            }

            // AI Opponents menu (works solo OR alongside multiple human players joined via QR!)
            Menu {
                let modelOpts = settings.availableAIModelOptions()
                let canAdd = engine.canAddAIPlayerNow
                if modelOpts.isEmpty {
                    Button("Add AI Opponent (Offline Fallback)") {
                        engine.addAIPlayer(difficulty: .club)
                    }
                    .disabled(!canAdd)
                } else {
                    Section("Add AI Model (\(engine.players.count)/\(settings.maxPlayers) Podiums)") {
                        ForEach(modelOpts) { opt in
                            Button("Add AI — \(opt.label)") {
                                engine.addAIPlayer(difficulty: .club, llmProvider: opt.provider, llmModel: opt.model)
                            }
                            .disabled(!canAdd)
                        }
                    }
                }
                if engine.players.count < 3 {
                    Divider()
                    Button("Fill Open Podiums to 3 Players") {
                        engine.fillWithAIPlayers(targetCount: 3, difficulty: .club)
                    }
                }
                if engine.phase == .lobby && !engine.isAllAIGame {
                    Divider()
                    Button("Switch to All-AI Exhibition (3 AIs)") {
                        desktopPlayerId = nil
                        engine.setUpAllAIExhibition(count: 3, difficulty: .club)
                    }
                }
                let currentAIs = engine.players.filter(\.isAI)
                if !currentAIs.isEmpty {
                    Divider()
                    Section("Remove AI Opponent") {
                        ForEach(currentAIs) { ai in
                            Button("Remove \(ai.name) (\(ai.aiModelShortLabel ?? "AI"))", role: .destructive) {
                                engine.removePlayer(ai.id)
                            }
                        }
                    }
                }
            } label: {
                Label("AI (\(engine.players.filter(\.isAI).count))", systemImage: "cpu.fill")
                    .font(.caption.bold())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(StudioPalette.cyanGlow.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(StudioPalette.cyanGlow.opacity(0.45), lineWidth: 1))
            .foregroundStyle(StudioPalette.gold)
            .help("Add or remove AI opponents alongside solo or group human players (up to \(settings.maxPlayers) total)")

            Button {
                onOpenBoardBuilder()
            } label: {
                Label("Boards", systemImage: "sparkles")
            }
            .buttonStyle(StudioGlassButtonStyle(accent: gold))

            Spacer(minLength: 4)

            Button {
                if !engine.isAllAIGame {
                    applyDesktopProfile()
                    if engine.players.count == 1 {
                        engine.fillWithAIPlayers(targetCount: 3, difficulty: .club)
                    }
                }
                onStartGame()
            } label: {
                Label(
                    engine.isAllAIGame
                        ? (tournamentGames > 1 ? "Watch \(tournamentGames)-Game AI Match" : "Watch All-AI Match")
                        : (tournamentGames > 1 ? "Start \(tournamentGames)-Game Match" : "Start Game"),
                    systemImage: "play.fill"
                )
                .font(.system(size: 14, weight: .black, design: .rounded))
            }
            .buttonStyle(StudioGoldButtonStyle())
        }
    }

    private var roundIntroDockControls: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles.tv.fill")
                .foregroundStyle(gold)
            Text("Introducing tonight's contestants & categories…")
                .font(.callout.bold())
                .foregroundStyle(StudioPalette.workspaceText)
            Spacer()
            Button {
                engine.skipRoundIntro()
            } label: {
                Label("Skip Intro  [Space]", systemImage: "forward.end.fill")
            }
            .buttonStyle(StudioGoldButtonStyle())
        }
    }

    private var boardDockControls: some View {
        let isMyTurn = (resolvedPlayerId != nil && engine.selectingPlayerId == resolvedPlayerId)
        return HStack(spacing: 12) {
            if isMyTurn {
                if micRecorder.isRecording && micPurpose == .boardPick {
                    micLiveStrip(
                        label: "Listening for your category & dollar pick… (Space to send)",
                        onSubmitNow: { stopAndSubmitBoardPickMic() },
                        onCancel: { cancelMic() }
                    )
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your board — click any open dollar tile above, or speak your pick.")
                            .font(.callout.bold())
                            .foregroundStyle(StudioPalette.workspaceText)
                        if let err = micRecorder.errorMessage {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(crimson)
                        }
                    }
                    Spacer()
                    Button {
                        startBoardPickMic()
                    } label: {
                        Label("Speak Pick  [Space]", systemImage: "mic.fill")
                    }
                    .buttonStyle(StudioGoldButtonStyle())
                    .disabled(engine.isPaused || engine.isProcessingVoiceCommand)
                }
            } else {
                let selectorName = engine.player(id: engine.selectingPlayerId)?.name ?? "Contestant"
                Image(systemName: "mic.fill")
                    .foregroundStyle(gold)
                Text("\(selectorName) has the board and is choosing the next clue…")
                    .font(.callout.bold())
                    .foregroundStyle(softText)
                Spacer()
                if let pid = resolvedPlayerId {
                    Button("Take Control") {
                        engine.hostGiveBoardControl(toPlayerId: pid)
                    }
                    .buttonStyle(StudioGlassButtonStyle())
                    .controlSize(.small)
                }
            }
        }
    }

    private var dailyDoubleDockControls: some View {
        let isMyDD = (resolvedPlayerId != nil && engine.activeClue?.dailyDoublePlayerId == resolvedPlayerId)
        let maxW = engine.currentMaxDailyDoubleWager ?? engine.round.maxDailyDoubleMinimum
        return HStack(spacing: 10) {
            if isMyDD, let pid = resolvedPlayerId {
                if micRecorder.isRecording && micPurpose == .dailyDoubleWager {
                    micLiveStrip(
                        label: "Speak your Daily Double wager (e.g. '1000' or 'True Daily Double')…",
                        onSubmitNow: { stopAndSubmitDailyDoubleWagerMic(playerId: pid) },
                        onCancel: { cancelMic() }
                    )
                } else {
                    Text("DAILY DOUBLE WAGER ($5–$\(maxW)):")
                        .font(.caption.weight(.black))
                        .foregroundStyle(gold)

                    let quickVals: [(String, Int)] = [
                        ("$500", min(500, maxW)),
                        ("$1000", min(1000, maxW)),
                        ("Half", max(5, (maxW / 2 / 100) * 100)),
                        ("True DD", maxW)
                    ]
                    ForEach(quickVals, id: \.0) { label, amount in
                        Button(label) {
                            wagerInputText = "\(amount)"
                        }
                        .buttonStyle(StudioGlassButtonStyle(accent: gold))
                        .controlSize(.small)
                    }

                    TextField("Wager", text: $wagerInputText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 82)
                        .onSubmit { submitTypedDailyDoubleWager(playerId: pid, maxWager: maxW) }

                    Button {
                        submitTypedDailyDoubleWager(playerId: pid, maxWager: maxW)
                    } label: {
                        Label("Lock Wager", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(StudioGoldButtonStyle())

                    Button {
                        startDailyDoubleWagerMic(playerId: pid)
                    } label: {
                        Image(systemName: "mic.fill")
                    }
                    .buttonStyle(StudioGlassButtonStyle(accent: StudioPalette.cyanGlow))
                    .help("Speak your Daily Double wager with Mac mic")
                }
            } else {
                let ddName = engine.player(id: engine.activeClue?.dailyDoublePlayerId)?.name ?? "Contestant"
                Image(systemName: "star.fill")
                    .foregroundStyle(gold)
                Text("Daily Double! Waiting for \(ddName) to lock in a wager…")
                    .font(.callout.bold())
                    .foregroundStyle(StudioPalette.workspaceText)
                Spacer()
            }
        }
    }

    private var buzzerDockControls: some View {
        let alreadyTried = resolvedPlayerId.map { engine.activeClue?.attemptedPlayerIds.contains($0) == true } ?? false
        let open = (engine.phase == .buzzersOpen)
        let locked = isLockedOutNow

        return HStack(spacing: 14) {
            if engine.isAllAIGame {
                HStack(spacing: 10) {
                    Image(systemName: open ? "bolt.fill" : "cpu.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(StudioPalette.gold)
                    Text(
                        open
                            ? "All-AI Exhibition — Buzzers open! Waiting for AI models to ring in…"
                            : (engine.phase == .reboundPause
                                ? "All-AI Exhibition — Rebound opening shortly…"
                                : "All-AI Exhibition — Host reading clue while AI models think…")
                    )
                    .font(.callout.bold())
                    .foregroundStyle(StudioPalette.workspaceText)
                    Spacer()
                }
                if engine.phase == .clueReading || engine.phase == .reboundPause {
                    Button("Open Now") {
                        engine.hostForceOpenBuzzers()
                    }
                    .buttonStyle(StudioGlassButtonStyle())
                    .controlSize(.small)
                }
            } else {
                Button {
                    triggerDesktopBuzz()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: locked ? "lock.fill" : (open ? "bolt.fill" : "hand.raised.fill"))
                            .font(.system(size: 18, weight: .black))
                        Text(
                            locked
                                ? "LOCKED OUT (250ms)"
                                : (alreadyTried
                                    ? "ALREADY ATTEMPTED"
                                    : (open ? "BUZZ IN!   [SPACE]" : "WAIT FOR HOST…   [SPACE]"))
                        )
                        .font(.system(size: 16, weight: .black, design: .rounded))
                        .tracking(1.0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(locked ? .white : (open ? StudioPalette.stageDeep : StudioPalette.workspaceText))
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                locked
                                    ? AnyShapeStyle(crimson)
                                    : (open
                                        ? AnyShapeStyle(Color.white)
                                        : AnyShapeStyle(StudioPalette.workspacePanel))
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(open ? Color.white : StudioPalette.workspaceBorder, lineWidth: open ? 3 : 1)
                    )
                    .shadow(color: open ? gold.opacity(0.55) : .clear, radius: 14)
                }
                .buttonStyle(.plain)
                .disabled(resolvedPlayerId == nil || alreadyTried || engine.isPaused)

                if engine.phase == .clueReading || engine.phase == .reboundPause {
                    Button("Open Now") {
                        engine.hostForceOpenBuzzers()
                    }
                    .buttonStyle(StudioGlassButtonStyle())
                    .controlSize(.small)
                    .help("Skip remaining host read and open buzzers immediately")
                }
            }
        }
    }

    private var answeringDockControls: some View {
        let isMyTurn = (resolvedPlayerId != nil && engine.activeClue?.activeBuzzerPlayerId == resolvedPlayerId)
        return HStack(spacing: 10) {
            if isMyTurn, let pid = resolvedPlayerId {
                if engine.activeClue?.micReady == false {
                    ProgressView().controlSize(.small)
                    Text("Buzz-in chime playing… get ready to speak!")
                        .font(.callout.bold())
                        .foregroundStyle(gold)
                    Spacer()
                } else {
                    if micRecorder.isRecording && micPurpose == .answer {
                        micLiveStrip(
                            label: "Listening… speak your answer (Space to submit)",
                            onSubmitNow: { stopAndSubmitAnswerMic(playerId: pid) },
                            onCancel: { cancelMic() }
                        )
                    } else {
                        Button {
                            startAnswerMic(playerId: pid)
                        } label: {
                            Label("Speak Answer", systemImage: "mic.fill")
                        }
                        .buttonStyle(StudioGoldButtonStyle())
                    }

                    TextField("Or type answer & press Return…", text: $typedAnswerInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 180, maxWidth: 260)
                        .onSubmit {
                            submitTypedAnswer(playerId: pid)
                        }

                    Button("Send") {
                        submitTypedAnswer(playerId: pid)
                    }
                    .buttonStyle(StudioGlassButtonStyle(accent: emerald))
                    .disabled(typedAnswerInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                let who = engine.player(id: engine.activeClue?.activeBuzzerPlayerId)?.name ?? "Contestant"
                Image(systemName: "waveform")
                    .foregroundStyle(StudioPalette.gold)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(who) buzzed in!")
                        .font(.callout.bold())
                        .foregroundStyle(StudioPalette.workspaceText)
                }
                Spacer()
            }
        }
    }

    private var resultDockControls: some View {
        HStack(spacing: 10) {
            if engine.phase == .judging {
                ProgressView().controlSize(.small)
                Text("Judging response…")
                    .font(.callout.bold())
                    .foregroundStyle(gold)
            } else if let verdict = engine.activeClue?.lastJudgeResult?.verdict {
                let ok = (verdict == .correct || verdict == .phrasingWarning)
                Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(ok ? emerald : crimson)
                Text(engine.activeClue?.lastJudgeResult?.hostResponse ?? (ok ? "Correct!" : "Incorrect."))
                    .font(.callout.bold())
                    .foregroundStyle(StudioPalette.workspaceText)
                    .lineLimit(2)
            } else {
                Text(engine.hostBannerText ?? "Returning to the board…")
                    .font(.callout.bold())
                    .foregroundStyle(softText)
                    .lineLimit(2)
            }

            Spacer()

            if let pid = resolvedPlayerId,
               engine.activeClue?.lastAnsweredPlayerId == pid,
               engine.activeClue?.lastJudgeResult?.verdict == .incorrect {
                Button("Try Again") {
                    engine.hostRetryLastAnswer(playerId: pid)
                }
                .buttonStyle(StudioGlassButtonStyle(accent: gold))
                .controlSize(.small)
                .help("Reopen your mic if speech recognition misheard you")

                Button("Credit Me") {
                    engine.hostOverrideLastVerdict(accept: true, playerId: pid)
                }
                .buttonStyle(StudioGlassButtonStyle(accent: emerald))
                .controlSize(.small)
                .help("Override an incorrect ruling in your favor")
            }

            Button("Board") {
                engine.hostReturnToBoard()
            }
            .buttonStyle(StudioGlassButtonStyle())
            .controlSize(.small)
        }
    }

    private var finalWagerDockControls: some View {
        let pid = resolvedPlayerId
        let eligible = pid.map { engine.finalContext?.eligiblePlayerIds.contains($0) == true } ?? false
        let alreadyLocked = pid.map { engine.finalContext?.submissions[$0]?.wager != nil } ?? false
        let maxW = pid.map { engine.maxFinalWager(for: $0) } ?? 0

        return HStack(spacing: 10) {
            if engine.finalWagersWaitingForReviews {
                Label("Final wagers open once the ruling is settled.", systemImage: "clock")
                    .foregroundStyle(StudioPalette.workspaceText)
            } else if let pid, eligible, !alreadyLocked {
                Text("FINAL WAGER ($0–$\(maxW)):")
                    .font(.caption.weight(.black))
                    .foregroundStyle(gold)

                ForEach([("$0", 0), ("Half", maxW / 2), ("All In", maxW)], id: \.0) { label, val in
                    Button(label) { wagerInputText = "\(val)" }
                        .buttonStyle(StudioGlassButtonStyle(accent: gold))
                        .controlSize(.small)
                }

                TextField("Wager", text: $wagerInputText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 86)
                    .onSubmit { submitTypedFinalWager(playerId: pid, maxWager: maxW) }

                Button {
                    submitTypedFinalWager(playerId: pid, maxWager: maxW)
                } label: {
                    Label("Lock Final Wager", systemImage: "lock.fill")
                }
                .buttonStyle(StudioGoldButtonStyle())
            } else {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(emerald)
                Text(alreadyLocked ? "Final wager locked! Waiting for other contestants…" : "Final Peril wagering in progress…")
                    .font(.callout.bold())
                    .foregroundStyle(StudioPalette.workspaceText)
                Spacer()
                Button("Start Final Clue") {
                    engine.startFinalPerilClue()
                }
                .buttonStyle(StudioGlassButtonStyle(accent: gold))
                .controlSize(.small)
            }
        }
    }

    private var finalAnswerDockControls: some View {
        let pid = resolvedPlayerId
        let eligible = pid.map { engine.finalContext?.eligiblePlayerIds.contains($0) == true } ?? false
        let alreadyAnswered = pid.map { engine.finalContext?.submissions[$0]?.responseText != nil } ?? false

        return HStack(spacing: 10) {
            if let pid, eligible, !alreadyAnswered {
                if micRecorder.isRecording && micPurpose == .finalAnswer {
                    micLiveStrip(
                        label: "Speak your Final Peril answer…",
                        onSubmitNow: { stopAndSubmitFinalMic(playerId: pid) },
                        onCancel: { cancelMic() }
                    )
                } else {
                    TextField("Your Final Peril answer (e.g. What is ...?)", text: $finalAnswerInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 380)
                        .onSubmit { submitTypedFinalAnswer(playerId: pid) }

                    Button {
                        submitTypedFinalAnswer(playerId: pid)
                    } label: {
                        Label("Submit Final Answer", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(StudioGoldButtonStyle())

                    Button {
                        startFinalAnswerMic(playerId: pid)
                    } label: {
                        Image(systemName: "mic.fill")
                    }
                    .buttonStyle(StudioGlassButtonStyle(accent: StudioPalette.cyanGlow))
                    .help("Speak your Final Peril response with Mac mic")
                }
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(emerald)
                Text(alreadyAnswered ? "Final response locked in! Waiting for the reveal…" : "Final Peril underway…")
                    .font(.callout.bold())
                    .foregroundStyle(StudioPalette.workspaceText)
                Spacer()
            }
        }
    }

    private var finalRevealDockControls: some View {
        HStack(spacing: 12) {
            Text("Final Peril Reveal")
                .font(.callout.bold())
                .foregroundStyle(gold)
            Spacer()
            Button {
                engine.revealNextFinalPlayer()
            } label: {
                Label(
                    engine.isAwaitingFinalWagerReveal ? "Reveal Wager  [Space]" : "Reveal Next Contestant  [Space]",
                    systemImage: "sparkles"
                )
            }
            .buttonStyle(StudioGoldButtonStyle())
        }
    }

    private var gameOverDockControls: some View {
        HStack(spacing: 10) {
            if engine.hasActiveRulingReviews {
                Text("Scores under review")
                    .font(.callout.bold())
                    .foregroundStyle(StudioPalette.workspaceText)
            } else if let winner = engine.players.max(by: { $0.score < $1.score }) {
                Image(systemName: "trophy.fill")
                    .foregroundStyle(gold)
                Text("Winner: \(winner.name) (\(formatMoney(winner.score)))")
                    .font(.callout.bold())
                    .foregroundStyle(StudioPalette.workspaceText)
            }
            Spacer()
            if let t = engine.tournament, !t.isComplete {
                Button {
                    engine.startNextTournamentGame()
                } label: {
                    Label("Start Game \(t.currentGameNumber + 1) of \(t.totalGames)", systemImage: "trophy.fill")
                }
                .buttonStyle(StudioGoldButtonStyle())
                .disabled(engine.hasActiveRulingReviews)
            } else {
                Button {
                    engine.resetToLobby(keepPlayers: true)
                    onStartGame()
                } label: {
                    Label("Play Again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(StudioGoldButtonStyle())
            }
            Button("Lobby") {
                engine.resetToLobby(keepPlayers: true)
            }
            .buttonStyle(StudioGlassButtonStyle())
        }
    }

    private var utilityDockControls: some View {
        HStack(spacing: 6) {
            if engine.canPause {
                Button {
                    engine.togglePause()
                } label: {
                    Image(systemName: engine.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(StudioGlassButtonStyle(accent: engine.isPaused ? emerald : gold))
                .help(engine.isPaused ? "Resume Game" : "Pause Game")
            }

            if engine.canSaveGame {
                Button {
                    onOpenSaveSheet()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .buttonStyle(StudioGlassButtonStyle(accent: StudioPalette.cyanGlow))
                .help("Save Game")
            }

            Button {
                onSwitchToHostConsole()
            } label: {
                Label("Host", systemImage: "slider.horizontal.3")
                    .font(.caption.bold())
            }
            .buttonStyle(StudioGlassButtonStyle())
            .help("Switch to the full Host Console (boards, AI models, voices, overrides, Apple TV)")
        }
    }

    // MARK: - Mic Live Meter Strip

    private func micLiveStrip(
        label: String,
        onSubmitNow: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(crimson)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.caption.bold())
                    .foregroundStyle(StudioPalette.workspaceText)
                    .lineLimit(1)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(StudioPalette.workspaceBorder)
                        Capsule()
                            .fill(LinearGradient(colors: [emerald, gold], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(8, g.size.width * min(1.0, micRecorder.audioLevel)))
                    }
                }
                .frame(height: 6)
            }
            .frame(maxWidth: 280)

            Button {
                onSubmitNow()
            } label: {
                Label("Submit", systemImage: "checkmark.circle.fill")
            }
            .buttonStyle(StudioGoldButtonStyle())
            .controlSize(.small)

            Button {
                onCancel()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(StudioGlassButtonStyle())
            .controlSize(.small)
        }
    }

    // MARK: - Spacebar Monitor & Actions

    private func installSpacebarMonitor() {
        removeSpacebarMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Ignore Spacebar if user is actively typing in any text field / editor
            if NSApp.keyWindow?.firstResponder is NSTextView {
                return event
            }
            guard event.keyCode == 49, !event.isARepeat,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                return event
            }
            Task { @MainActor in
                handleSpacebarPress()
            }
            return nil
        }
    }

    private func removeSpacebarMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleSpacebarPress() {
        guard !engine.isPaused else { return }
        switch engine.phase {
        case .clueReading, .buzzersOpen, .reboundPause:
            triggerDesktopBuzz()
        case .playerAnswering:
            if let pid = resolvedPlayerId,
               engine.activeClue?.activeBuzzerPlayerId == pid,
               micRecorder.isRecording && micPurpose == .answer {
                stopAndSubmitAnswerMic(playerId: pid)
            }
        case .board:
            guard let pid = resolvedPlayerId, engine.selectingPlayerId == pid else { return }
            if micRecorder.isRecording && micPurpose == .boardPick {
                stopAndSubmitBoardPickMic()
            } else if !engine.isProcessingVoiceCommand {
                startBoardPickMic()
            }
        case .roundIntro:
            engine.skipRoundIntro()
        case .finalReveal:
            engine.revealNextFinalPlayer()
        default:
            break
        }
    }

    private func triggerDesktopBuzz() {
        guard let pid = resolvedPlayerId, !engine.isPaused else { return }
        if engine.phase == .clueReading {
            lockoutFlashUntil = Date().addingTimeInterval(Double(settings.buzzerLockoutMs) / 1000.0)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(settings.buzzerLockoutMs + 40))
                lockoutFlashUntil = nil
            }
        }
        engine.handleBuzz(playerId: pid)
    }

    // MARK: - Mic Lifecycle Helpers

    private func handlePhaseChange(_ newPhase: GamePhase) {
        if newPhase != .playerAnswering && micPurpose == .answer { cancelMic() }
        if newPhase != .board && micPurpose == .boardPick { cancelMic() }
        if newPhase != .dailyDoubleWager && newPhase != .dailyDoubleIntro && micPurpose == .dailyDoubleWager { cancelMic() }
        if newPhase != .finalClueAnswering && micPurpose == .finalAnswer { cancelMic() }

        if newPhase == .playerAnswering {
            typedAnswerInput = ""
            autoArmAnswerMicIfReady()
        } else if newPhase == .dailyDoubleIntro || newPhase == .dailyDoubleWager {
            let maxW = engine.currentMaxDailyDoubleWager ?? engine.round.maxDailyDoubleMinimum
            wagerInputText = "\(min(1000, maxW))"
        } else if newPhase == .finalCategoryWager {
            let maxW = resolvedPlayerId.map { engine.maxFinalWager(for: $0) } ?? 0
            wagerInputText = "\(maxW / 2)"
        } else if newPhase == .finalClueAnswering {
            finalAnswerInput = ""
        }
    }

    private func autoArmAnswerMicIfReady() {
        guard engine.phase == .playerAnswering,
              !engine.isPaused,
              let pid = resolvedPlayerId,
              engine.activeClue?.activeBuzzerPlayerId == pid,
              engine.activeClue?.micReady == true else { return }
        if micRecorder.isRecording && micPurpose == .answer { return }
        startAnswerMic(playerId: pid)
    }

    private func startAnswerMic(playerId: String) {
        micPurpose = .answer
        Task { @MainActor in
            let maxSecs: Double = {
                if let deadline = engine.activeClue?.answerDeadlineEpochMs {
                    let rem = Double(deadline - GameEngine.nowEpochMs()) / 1000.0 - 0.15
                    return min(max(1.0, rem), max(4.0, Double(settings.answerTimeSeconds)))
                }
                return max(4.0, Double(settings.answerTimeSeconds))
            }()
            let started = await micRecorder.startRecording(
                maxDurationSeconds: maxSecs,
                silenceAutoStopSeconds: 1.4
            ) { wav in
                guard micPurpose == .answer else { return }
                micPurpose = .none
                if !wav.isEmpty && engine.phase == .playerAnswering && engine.activeClue?.activeBuzzerPlayerId == playerId {
                    engine.evaluatePlayerResponse(playerId: playerId, audioData: wav, mimeType: "audio/wav", textAnswer: nil)
                }
            }
            if !started {
                micPurpose = .none
            }
        }
    }

    private func stopAndSubmitAnswerMic(playerId: String) {
        let wav = micRecorder.stopRecordingAndExportWAV()
        micPurpose = .none
        guard !wav.isEmpty else { return }
        engine.evaluatePlayerResponse(playerId: playerId, audioData: wav, mimeType: "audio/wav", textAnswer: nil)
    }

    private func submitTypedAnswer(playerId: String) {
        let clean = typedAnswerInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        cancelMic()
        typedAnswerInput = ""
        engine.evaluatePlayerResponse(playerId: playerId, audioData: nil, mimeType: nil, textAnswer: clean)
    }

    private func startBoardPickMic() {
        guard let pid = resolvedPlayerId else { return }
        micPurpose = .boardPick
        Task { @MainActor in
            let started = await micRecorder.startRecording(
                maxDurationSeconds: 7.0,
                silenceAutoStopSeconds: 1.3
            ) { wav in
                guard micPurpose == .boardPick else { return }
                micPurpose = .none
                if !wav.isEmpty && engine.phase == .board {
                    engine.handleVoiceClueSelection(playerId: pid, audioData: wav, mimeType: "audio/wav", textFallback: nil)
                }
            }
            if !started { micPurpose = .none }
        }
    }

    private func stopAndSubmitBoardPickMic() {
        guard let pid = resolvedPlayerId else { return }
        let wav = micRecorder.stopRecordingAndExportWAV()
        micPurpose = .none
        guard !wav.isEmpty else { return }
        engine.handleVoiceClueSelection(playerId: pid, audioData: wav, mimeType: "audio/wav", textFallback: nil)
    }

    private func startDailyDoubleWagerMic(playerId: String) {
        micPurpose = .dailyDoubleWager
        Task { @MainActor in
            let started = await micRecorder.startRecording(
                maxDurationSeconds: 7.0,
                silenceAutoStopSeconds: 1.3
            ) { wav in
                guard micPurpose == .dailyDoubleWager else { return }
                micPurpose = .none
                if !wav.isEmpty {
                    engine.handleVoiceWager(playerId: playerId, audioData: wav, mimeType: "audio/wav", textFallback: nil)
                }
            }
            if !started { micPurpose = .none }
        }
    }

    private func stopAndSubmitDailyDoubleWagerMic(playerId: String) {
        let wav = micRecorder.stopRecordingAndExportWAV()
        micPurpose = .none
        guard !wav.isEmpty else { return }
        engine.handleVoiceWager(playerId: playerId, audioData: wav, mimeType: "audio/wav", textFallback: nil)
    }

    private func submitTypedDailyDoubleWager(playerId: String, maxWager: Int) {
        let digits = wagerInputText.filter { $0.isNumber }
        let amount = min(max(Int(digits) ?? min(1000, maxWager), 5), maxWager)
        cancelMic()
        engine.submitDailyDoubleWager(playerId: playerId, wager: amount)
    }

    private func submitTypedFinalWager(playerId: String, maxWager: Int) {
        let digits = wagerInputText.filter { $0.isNumber }
        let amount = min(max(Int(digits) ?? 0, 0), maxWager)
        engine.submitFinalWager(playerId: playerId, wager: amount)
    }

    private func startFinalAnswerMic(playerId: String) {
        micPurpose = .finalAnswer
        Task { @MainActor in
            let started = await micRecorder.startRecording(
                maxDurationSeconds: 12.0,
                silenceAutoStopSeconds: 1.5
            ) { wav in
                guard micPurpose == .finalAnswer else { return }
                micPurpose = .none
                if !wav.isEmpty && engine.phase == .finalClueAnswering {
                    engine.submitFinalResponse(playerId: playerId, audioData: wav, mimeType: "audio/wav", textAnswer: nil)
                }
            }
            if !started { micPurpose = .none }
        }
    }

    private func stopAndSubmitFinalMic(playerId: String) {
        let wav = micRecorder.stopRecordingAndExportWAV()
        micPurpose = .none
        guard !wav.isEmpty else { return }
        engine.submitFinalResponse(playerId: playerId, audioData: wav, mimeType: "audio/wav", textAnswer: nil)
    }

    private func submitTypedFinalAnswer(playerId: String) {
        let clean = finalAnswerInput.trimmingCharacters(in: .whitespacesAndNewlines)
        cancelMic()
        finalAnswerInput = ""
        engine.submitFinalResponse(playerId: playerId, audioData: nil, mimeType: nil, textAnswer: clean)
    }

    private func cancelMic() {
        micPurpose = .none
        micRecorder.cancelRecording()
    }

    // MARK: - Player Registration Helpers

    private func syncDesktopPlayerInputs() {
        if let p = activeDesktopPlayer {
            desktopPlayerId = p.id
            if playerNameInput.isEmpty { playerNameInput = p.name }
            if playerOccupationInput.isEmpty, let occ = p.occupation { playerOccupationInput = occ }
        } else if playerNameInput.isEmpty {
            let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
            playerNameInput = first.isEmpty ? "Player 1" : String(first.prefix(20))
        }
    }

    private func registerDefaultDesktopPlayer() {
        let rawName = playerNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = NSFullUserName().split(separator: " ").first.map(String.init) ?? "Player 1"
        let name = rawName.isEmpty ? fallback : rawName
        let occ = playerOccupationInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .success(let p) = engine.registerOrReconnectPlayer(
            existingId: resolvedPlayerId,
            name: name,
            colorHex: "#F5B700",
            signatureDataURL: nil,
            occupation: occ.isEmpty ? nil : occ
        ) {
            desktopPlayerId = p.id
            playerNameInput = p.name
        }
    }

    private func applyDesktopProfile() {
        registerDefaultDesktopPlayer()
    }

    private func formatMoney(_ amount: Int) -> String {
        amount < 0 ? "-$\(abs(amount))" : "$\(amount)"
    }
}
