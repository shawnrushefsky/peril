import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct HostDashboardView: View {
    @ObservedObject public var engine: GameEngine
    @ObservedObject public var server: LocalGameServer
    @ObservedObject public var boardStore: BoardStore
    @ObservedObject public var settings: SettingsStore
    @ObservedObject public var tvManager: TVWindowManager
    @ObservedObject public var audioOutput: AudioOutputManager

    public init(
        engine: GameEngine,
        server: LocalGameServer,
        boardStore: BoardStore,
        settings: SettingsStore,
        tvManager: TVWindowManager,
        audioOutput: AudioOutputManager? = nil
    ) {
        self.engine = engine
        self.server = server
        self.boardStore = boardStore
        self.settings = settings
        self.tvManager = tvManager
        self.audioOutput = audioOutput ?? AudioOutputManager()
    }

    @State private var showAnswerDetails = false
    @State private var showActivityLog = false
    @State private var showBoardLibrary = false
    @State private var landingPage: PlayLandingView.Page = .play
    @State private var showDirectorTools = false
    @State private var showSettings = false
    @State private var showHostStudio = false
    @State private var showHostRemotePopover = false
    @State private var showEndGameConfirm = false
    @State private var showEarlyStartConfirm = false
    @State private var showSaveSheet = false
    @State private var saveSlotNameInput: String = ""
    @State private var showGenerator = false
    @State private var generatorAutoStartVoice = false
    @State private var showOpenTrivia = false
    @State private var copiedToast: String?
    @State private var simVoiceInput: String = ""
    @State private var simAnswerInput: String = ""
    @State private var tournamentGames: Int = 1
    @State private var isDesktopPlayMode: Bool = false
    @State private var desktopPlayerId: String? = nil

    private let gold = StudioPalette.gold
    private let emerald = StudioPalette.emerald
    private let crimson = StudioPalette.crimson
    private let softText = StudioPalette.softText

    public var body: some View {
        ZStack {
            StudioPalette.workspace.ignoresSafeArea()

            if engine.phase == .lobby && !isDesktopPlayMode && !showDirectorTools {
                PlayLandingView(
                    engine: engine, boardStore: boardStore, page: $landingPage,
                    games: $tournamentGames,
                    startOnMac: {
                        engine.disableGroupStart()
                        if !engine.isAllAIGame { ensureDesktopPlayerExists(fillAIsIfSolo: false) }
                        else { desktopPlayerId = nil }
                        isDesktopPlayMode = true
                    },
                    prepareTV: {
                        landingPage = .television
                        tvManager.openTVWindow(engine: engine)
                        if !engine.isAllAIGame { refreshTVSetup(force: true) }
                    },
                    startNow: requestTVStart,
                    resume: resumeLandingSave,
                    openSettings: { showSettings = true },
                    openHostTools: { showDirectorTools = true },
                    openTrivia: { showOpenTrivia = true },
                    importBoards: importBoardJSON,
                    createBoard: {
                        generatorAutoStartVoice = false
                        showGenerator = true
                    },
                    copyInvite: { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(engine.joinURL, forType: .string) },
                    openDisplaySettings: TVWindowManager.openDisplaysSettings
                )
            } else {
            VStack(spacing: 0) {
                Group {
                    if showDirectorTools || isDesktopPlayMode || engine.phase == .lobby {
                        studioToolbar
                    } else {
                        gameToolbar
                    }
                }
                .environment(\.colorScheme, .dark)
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [gold.opacity(0.65), StudioPalette.cyanGlow.opacity(0.25), gold.opacity(0.45)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 1.5)

                if isDesktopPlayMode {
                    DesktopPlayView(
                        engine: engine,
                        settings: settings,
                        boardStore: boardStore,
                        desktopPlayerId: $desktopPlayerId,
                        tournamentGames: tournamentGames,
                        onStartGame: { startCurrentBoard(openTVWindow: false) },
                        onOpenBoardBuilder: {
                            generatorAutoStartVoice = false
                            showGenerator = true
                        },
                        onOpenSaveSheet: {
                            saveSlotNameInput = engine.defaultSaveSlotName
                            showSaveSheet = true
                        },
                        onSwitchToHostConsole: {
                            isDesktopPlayMode = false
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    if engine.phase == .lobby || showDirectorTools {
                        HSplitView {
                            leftSidebar
                                .frame(minWidth: 280, maxWidth: 340, maxHeight: .infinity, alignment: .top)
                            mainStageConsole
                                .frame(minWidth: 580, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        }
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            ScrollView { liveGameConsole }
                            Divider()
                            ScrollView { gamePlayers }
                                .frame(width: 270)
                        }
                    }
                }
            }
            }
        }
        .preferredColorScheme(.dark)
        .frame(minWidth: 980, minHeight: 660)
        .sheet(isPresented: $showSettings) {
            SettingsView(settings: settings, server: server, hostAudio: engine.hostAudio, engine: engine)
        }
        .sheet(isPresented: $showHostStudio) {
            HostStudioView(
                settings: settings,
                hostAudio: engine.hostAudio,
                engine: engine,
                showHeaderBar: true,
                onDismiss: { showHostStudio = false }
            )
            .frame(width: 820, height: 640)
        }
        .sheet(isPresented: $showGenerator) {
            BoardGeneratorSheet(
                settings: settings,
                boardStore: boardStore,
                questionBank: boardStore.questionBank,
                autoStartVoice: generatorAutoStartVoice
            ) { newBoard in
                engine.selectBoard(newBoard)
                let series = boardStore.seriesBoards(for: newBoard)
                if series.count >= 2 {
                    tournamentGames = min(3, series.count)
                    showToast("Created & queued \(series.count)-game series: \(newBoard.seriesTitle ?? newBoard.title)!")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            showAnswerDetails = false
            showActivityLog = false
        }
        .onChange(of: engine.activeClue?.clue.id) { _, _ in showAnswerDetails = false }
        .onChange(of: engine.finalContext?.currentRevealIndex) { _, _ in showAnswerDetails = false }
        .onChange(of: engine.isPaused) { _, _ in showAnswerDetails = false }
        .onDisappear { showAnswerDetails = false }
        .confirmationDialog("Start without waiting for the countdown?", isPresented: $showEarlyStartConfirm) {
            Button("Start now") {
                if engine.phase == .lobby { startCurrentBoard(openTVWindow: true) }
            }
            Button("Keep waiting", role: .cancel) {}
        }
        .onChange(of: tournamentGames) { _, _ in refreshTVSetup() }
        .onChange(of: engine.selectedBoard.id) { _, _ in refreshTVSetup() }
        .onChange(of: engine.phase) { _, newPhase in
            if newPhase == .lobby { showDirectorTools = false }
            showAnswerDetails = false
            showActivityLog = false
            // Auto-select the next queued (or next unplayed) board when a tournament game finishes!
            if newPhase == .gameOver, let t = engine.tournament, !t.isComplete {
                if let nextId = t.nextQueuedBoardId,
                   let nextBoard = boardStore.boards.first(where: { $0.id == nextId }) {
                    engine.selectBoard(nextBoard)
                } else if let unplayed = boardStore.boards.first(where: { !t.completedBoardIds.contains($0.id) }) {
                    engine.selectBoard(unplayed)
                }
            }
        }
        .sheet(isPresented: $showOpenTrivia) {
            OpenTriviaSheet(boardStore: boardStore, questionBank: boardStore.questionBank) { newBoard in
                engine.selectBoard(newBoard)
            }
        }
        .sheet(isPresented: $showSaveSheet) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.down.fill")
                        .font(.title3)
                        .foregroundStyle(gold)
                    Text("Save Current Game")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                    Spacer()
                }

                Text("Save all scores, used clues, player profiles, and tournament progress to a named slot you can load anytime.")
                    .font(.caption)
                    .foregroundStyle(softText.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Save Name")
                        .font(.caption.bold())
                        .foregroundStyle(gold)
                    TextField("e.g. Christmas Eve Game", text: $saveSlotNameInput)
                        .textFieldStyle(.roundedBorder)
                }

                Divider().overlay(Color.white.opacity(0.14))

                HStack(spacing: 8) {
                    Button("Cancel") {
                        showSaveSheet = false
                    }
                    .buttonStyle(StudioGlassButtonStyle())
                    Spacer()
                    Button {
                        if let slot = engine.saveGameToSlot(name: saveSlotNameInput) {
                            showToast("Saved \"\(slot.name)\"!")
                        }
                        showSaveSheet = false
                    } label: {
                        Label("Save & Keep Playing", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(StudioGlassButtonStyle(accent: emerald))

                    Button {
                        if let slot = engine.saveAndReturnToLobby(name: saveSlotNameInput) {
                            showToast("Saved \"\(slot.name)\" & returned to Lobby")
                        }
                        showSaveSheet = false
                    } label: {
                        Label("Save & Lobby", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(StudioGlassButtonStyle(accent: gold))

                    Button {
                        _ = engine.saveGameToSlot(name: saveSlotNameInput)
                        showSaveSheet = false
                        tvManager.closeTVWindow()
                        NSApp.terminate(nil)
                    } label: {
                        Label("Save & Quit", systemImage: "power")
                    }
                    .buttonStyle(StudioGoldButtonStyle())
                }
            }
            .padding(22)
            .frame(width: 520)
            .background(StudioPalette.panelBgElevated)
            .preferredColorScheme(.dark)
        }
        .overlay(alignment: .bottomTrailing) {
            if let toast = copiedToast {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(emerald)
                    Text(toast)
                        .font(.callout.bold())
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(StudioPalette.panelBgElevated, in: Capsule())
                .overlay(Capsule().stroke(gold.opacity(0.6), lineWidth: 1.2))
                .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
                .padding(20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: - Top Broadcast Control Bar

    private var studioToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Text("PERIL!")
                    .font(.system(size: 21, weight: .black, design: .rounded))
                    .tracking(2.0)
                    .foregroundStyle(StudioPalette.goldGradient)
                    .shadow(color: gold.opacity(0.45), radius: 8)

                StudioBeaconPill(
                    engine.phase == .lobby ? "STANDBY" : "ON AIR",
                    color: engine.phase == .lobby ? emerald : crimson,
                    pulsing: true
                )
            }

            // Quick Host Persona Pill -> opens Host Casting Studio!
            Button {
                showHostStudio = true
            } label: {
                HStack(spacing: 5) {
                    Text(personaEmoji(settings.hostPersonaPreset))
                    Text(settings.hostName.isEmpty ? "Host" : settings.hostName)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Open Host Casting Studio — cast voice & customize \(settings.hostName)'s persona")

            // Quick Live Host Delivery Speed Picker (applies immediately mid-game with 0 extra credits!)
            Menu {
                ForEach([
                    (0.90, "0.90× — Relaxed"),
                    (1.00, "1.00× — Classic Broadcast"),
                    (1.10, "1.10× — Brisk"),
                    (1.20, "1.20× — Snappy"),
                    (1.30, "1.30× — Rapid-Fire")
                ], id: \.0) { preset in
                    Button {
                        engine.updateHostSpeechSpeed(preset.0)
                    } label: {
                        if abs(settings.voiceSpeed - preset.0) < 0.025 {
                            Label(preset.1, systemImage: "checkmark")
                        } else {
                            Text(preset.1)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gauge.with.needle.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(settings.voiceSpeed > 1.02 ? emerald : gold)
                    Text(String(format: "%.2g×", settings.voiceSpeed))
                        .font(.system(size: 11, weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke((settings.voiceSpeed > 1.02 ? emerald : Color.white).opacity(0.28), lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .tint(tvManager.isTVWindowOpen ? emerald : gold)
            .fixedSize()
            .help("Host delivery speed (changes live mid-game with zero extra TTS credits)")

            if showDirectorTools {
                Button(engine.phase == .lobby ? "Play setup" : "Back to Game") { showDirectorTools = false }
                    .buttonStyle(StudioGlassButtonStyle())
            }

            // Native Desktop Play / Watch Mode toggle (play right on this Mac OR watch an All-AI match!)
            Button {
                if !isDesktopPlayMode && !engine.isAllAIGame {
                    ensureDesktopPlayerExists(fillAIsIfSolo: false)
                }
                isDesktopPlayMode.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isDesktopPlayMode ? "slider.horizontal.3" : (engine.isAllAIGame ? "tv.fill" : "laptopcomputer"))
                        .font(.system(size: 11, weight: .bold))
                    Text(isDesktopPlayMode ? "Host Console" : (engine.isAllAIGame ? "Watch on Mac" : "Play on Mac"))
                        .font(.system(size: 11.5, weight: .bold))
                }
                .foregroundStyle(isDesktopPlayMode ? gold : StudioPalette.cyanGlow)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    (isDesktopPlayMode ? gold : StudioPalette.cyanGlow).opacity(0.16),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke((isDesktopPlayMode ? gold : StudioPalette.cyanGlow).opacity(0.45), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help(isDesktopPlayMode
                ? "Switch back to the full Host Console"
                : "Play directly on this Mac with Spacebar buzzer & built-in mic (no TV or phones required)")

            Spacer()

            // AirPlay Display / TV Stage Menu
            Menu {
                Button {
                    tvManager.openTVWindow(engine: engine)
                } label: {
                    Label(tvManager.isTVWindowOpen ? "Focus TV Window" : "Open TV Stage Window", systemImage: "tv")
                }

                Button {
                    tvManager.openWindowedOnMainScreen(engine: engine)
                } label: {
                    Label("Windowed TV on Mac", systemImage: "macwindow")
                }

                Divider()

                Section("Send TV Full-Screen To") {
                    ForEach(tvManager.availableScreens) { screen in
                        let isActiveHere = tvManager.isTVWindowOpen && tvManager.activeDisplayID == screen.displayID && tvManager.isFullScreenActive
                        Button {
                            tvManager.openTVWindow(
                                engine: engine,
                                onScreenIndex: screen.id,
                                onDisplayID: screen.displayID,
                                enterFullScreen: true
                            )
                            if !screen.isMain,
                               let matchingAudio = audioOutput.matchingAudioDevice(forScreenName: screen.shortName),
                               matchingAudio.id != audioOutput.defaultOutputDeviceID {
                                if audioOutput.selectOutputDevice(matchingAudio.id) {
                                    copiedToast = "TV on \(screen.shortName) • Audio routed to \(matchingAudio.name)"
                                    Task {
                                        try? await Task.sleep(nanoseconds: 2_600_000_000)
                                        if copiedToast?.hasPrefix("TV on ") == true { copiedToast = nil }
                                    }
                                }
                            }
                        } label: {
                            Label(
                                isActiveHere ? "✓ Full-Screen on \(screen.name)" : "Full-Screen on \(screen.name)",
                                systemImage: screen.isMain ? "laptopcomputer" : "airplayvideo"
                            )
                        }
                    }
                }

                Divider()

                Button {
                    TVWindowManager.openDisplaysSettings()
                } label: {
                    Label("Connect Apple TV / AirPlay Display…", systemImage: "airplayvideo")
                }

                Button {
                    tvManager.refreshScreens()
                    audioOutput.refreshDevices()
                } label: {
                    Label("Refresh Displays", systemImage: "arrow.clockwise")
                }

                Divider()

                Button {
                    if let url = URL(string: engine.tvWebURL) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Open /tv in Browser (Chromecast)", systemImage: "safari")
                }

                Button {
                    copyToPasteboard(engine.tvWebURL, label: "Copied Chromecast /tv URL!")
                } label: {
                    Label("Copy /tv URL for Chrome Cast", systemImage: "doc.on.doc")
                }

                if tvManager.isTVWindowOpen {
                    Divider()
                    Button("Close TV Window", role: .destructive) {
                        tvManager.closeTVWindow()
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "airplayvideo")
                    Text(tvManager.isTVWindowOpen ? "AirPlay TV" : "Launch TV")
                }
                .font(.system(size: 12, weight: .black, design: .rounded))
                .foregroundStyle(tvManager.isTVWindowOpen ? emerald : gold)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((tvManager.isTVWindowOpen ? emerald : StudioPalette.boardBlueTop).opacity(0.28))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke((tvManager.isTVWindowOpen ? emerald : gold).opacity(0.65), lineWidth: 1.2)
                )
            }
            .menuStyle(.borderlessButton)
            .tint(tvManager.isTVWindowOpen ? emerald : gold)
            .fixedSize()
            .help("Send the TV board to an Apple TV (via AirPlay Extended Display), pop back to a Mac window, or close the TV window")

            // Quick Lobby Music Toggle
            Button {
                engine.toggleLobbyMusic()
            } label: {
                Image(systemName: settings.lobbyMusicEnabled ? "music.note" : "music.note.slash")
                    .foregroundStyle(settings.lobbyMusicEnabled ? gold : Color.secondary)
            }
            .buttonStyle(StudioGlassButtonStyle(accent: settings.lobbyMusicEnabled ? gold : .gray))
            .help(settings.lobbyMusicEnabled ? "Mute Lobby Theme Music" : "Unmute Lobby Theme Music")

            // Live macOS CoreAudio Output Switcher (routes Kokoro streaming, ElevenLabs/OpenAI, SFX & music)
            Menu {
                Section("Audio Output") {
                    ForEach(audioOutput.outputDevices) { device in
                        let isCurrent = device.id == audioOutput.defaultOutputDeviceID
                        Button {
                            if audioOutput.selectOutputDevice(device.id) {
                                copiedToast = "Audio output → \(device.name)"
                                Task {
                                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                                    if copiedToast == "Audio output → \(device.name)" { copiedToast = nil }
                                }
                            }
                        } label: {
                            Label(
                                isCurrent ? "✓ \(device.name)" : device.name,
                                systemImage: device.symbolName
                            )
                        }
                    }
                }

                Divider()

                Button {
                    AudioOutputManager.openSoundSettings()
                } label: {
                    Label("Connect AirPlay Speaker (Sound Settings)…", systemImage: "airplayaudio")
                }

                Button {
                    audioOutput.refreshDevices()
                } label: {
                    Label("Refresh Audio Devices", systemImage: "arrow.clockwise")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: audioOutput.currentOutputDevice?.symbolName ?? "airplayaudio")
                        .font(.system(size: 11, weight: .semibold))
                    Text(audioOutput.isRoutingToAirPlay ? "AirPlay" : "Audio")
                        .font(.caption2.bold())
                }
                .foregroundStyle(audioOutput.isRoutingExternally ? emerald : softText)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    (audioOutput.isRoutingExternally ? emerald.opacity(0.16) : Color.white.opacity(0.08)),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke((audioOutput.isRoutingExternally ? emerald : Color.white).opacity(0.24), lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(audioOutput.currentOutputDevice.map { "Audio output: \($0.name) — click to switch to Apple TV, HDMI, or Mac speakers" } ?? "Switch audio output device")

            Button {
                showHostRemotePopover.toggle()
            } label: {
                Label("Remote", systemImage: "iphone.gen3.radiowaves.left.and.right")
            }
            .buttonStyle(StudioGlassButtonStyle(accent: StudioPalette.cyanGlow))
            .help("Scan QR code to open the Phone Host Remote (/host) on the couch")
            .popover(isPresented: $showHostRemotePopover, arrowEdge: .bottom) {
                VStack(spacing: 12) {
                    Text("COUCH HOST REMOTE")
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .tracking(1.4)
                        .foregroundStyle(gold)
                    Text("Host-only private QR — scan on your phone for Try Again, Overrides, Open Buzzers, Speed & Spoiler-Safe Answer Peek.")
                        .font(.caption)
                        .foregroundStyle(softText.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    QRCodeView(urlString: engine.hostRemoteURL, size: 170)
                    Text(engine.hostRemoteURL)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(gold)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Copy Link") {
                            copyToPasteboard(engine.hostRemoteURL, label: "Copied Host Remote URL!")
                        }
                        .buttonStyle(StudioGlassButtonStyle(accent: gold))
                        Button("Open") {
                            if let url = URL(string: engine.hostRemoteURL) {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(StudioGlassButtonStyle())
                        Button("New QR") {
                            engine.rotateHostToken()
                            showToast("Rotated private Host Remote QR!")
                        }
                        .buttonStyle(StudioGlassButtonStyle(accent: StudioPalette.cyanGlow))
                        .help("Generate a fresh unique host token (invalidates previously scanned host links)")
                    }
                }
                .padding(16)
                .frame(width: 280)
                .background(StudioPalette.panelBgElevated)
                .preferredColorScheme(.dark)
            }

            Button {
                showHostStudio = true
            } label: {
                Label("Host Studio", systemImage: "theatermasks.fill")
            }
            .buttonStyle(StudioGlassButtonStyle(accent: gold))
            .help("Cast your host's voice, preview voices, and customize host name & personality")

            Button {
                showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape.fill")
            }
            .buttonStyle(StudioGlassButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(StudioPalette.stageDeep)
    }

    // MARK: - Left Control Deck: Join QR, Contestant Podiums & Telemetry

    private var leftSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Phone Join Box
                StudioCard("Phone Podium Join", icon: "iphone.radiowaves.left.and.right", accent: gold) {
                    VStack(spacing: 10) {
                        QRCodeView(urlString: engine.joinURL, size: 148)
                            .shadow(color: gold.opacity(0.22), radius: 10)

                        Text(engine.joinURL)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(StudioPalette.workspaceText)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)

                        HStack(spacing: 8) {
                            Button("Copy Link") {
                                copyToPasteboard(engine.joinURL, label: "Copied phone join URL!")
                            }
                            .buttonStyle(StudioGlassButtonStyle(accent: gold))

                            Button("Open") {
                                if let u = URL(string: engine.joinURL) { NSWorkspace.shared.open(u) }
                            }
                            .buttonStyle(StudioGlassButtonStyle())
                        }

                        if server.hostedRelayConnected {
                            HStack(spacing: 5) {
                                Image(systemName: "bolt.shield.fill")
                                Text(
                                    server.directLANPeerCount > 0
                                        ? "Verified HTTPS • ⚡ \(server.directLANPeerCount) Direct LAN"
                                        : (server.cloudFallbackPeerCount > 0
                                            ? "Verified HTTPS • ☁️ \(server.cloudFallbackPeerCount) Cloud Relay"
                                            : "Verified HTTPS • Direct-LAN WebRTC")
                                )
                            }
                            .font(.caption2.bold())
                            .foregroundStyle(StudioPalette.workspaceSuccess)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(emerald.opacity(0.16), in: Capsule())
                        } else if server.tlsEnabled {
                            HStack(spacing: 5) {
                                Image(systemName: "lock.shield.fill")
                                Text("Local HTTPS Auto-Mic Ready")
                            }
                            .font(.caption2.bold())
                            .foregroundStyle(StudioPalette.workspaceSuccess)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(emerald.opacity(0.14), in: Capsule())
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                // Contestant Mini-Podiums
                StudioCard("Contestants (\(engine.players.count)/\(settings.maxPlayers))", icon: "person.3.fill", accent: StudioPalette.cyanGlow) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(engine.players.isEmpty
                                 ? "Scan QR for humans & add AI opponents"
                                 : "Mix humans & AI (up to \(settings.maxPlayers)) • ⋯ for options")
                                .font(.caption2)
                                .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.75))
                            Spacer()
                            Menu {
                                let modelOpts = settings.availableAIModelOptions()
                                if modelOpts.isEmpty {
                                    Button("Add AI Opponent (Offline Fallback)") {
                                        engine.addAIPlayer(difficulty: .club)
                                    }
                                } else {
                                    Section("Add AI Model (Solo or Group)") {
                                        ForEach(modelOpts) { opt in
                                            Button("Add AI — \(opt.label)") {
                                                engine.addAIPlayer(
                                                    difficulty: .club,
                                                    llmProvider: opt.provider,
                                                    llmModel: opt.model
                                                )
                                            }
                                        }
                                    }
                                }
                                Divider()
                                Button("Add +1 AI Opponent (Auto Model)") {
                                    engine.addAIPlayer(difficulty: .club)
                                }
                                .disabled(!engine.canAddAIPlayerNow)
                                Button("Add +2 AI Opponents") {
                                    engine.addAIPlayer(difficulty: .club)
                                    engine.addAIPlayer(difficulty: .club)
                                }
                                .disabled(!engine.canAddAIPlayerNow || engine.players.count + 2 > settings.maxPlayers)
                                if engine.players.count < 3 {
                                    Button("Fill Open Podiums to 3 Players") {
                                        engine.fillWithAIPlayers(targetCount: 3, difficulty: .club)
                                    }
                                }
                                if engine.phase == .lobby {
                                    Divider()
                                    Button("All-AI Exhibition (3 AI Models)") {
                                        desktopPlayerId = nil
                                        engine.setUpAllAIExhibition(count: 3, difficulty: .club)
                                    }
                                }
                                Divider()
                                Button("Add Local Human (Test)") { engine.addLocalTestPlayer() }
                            } label: {
                                Label("Add AI", systemImage: "cpu.fill")
                                    .font(.caption2.bold())
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(StudioPalette.cyanGlow.opacity(0.16), in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioPalette.cyanGlow.opacity(0.45), lineWidth: 1))
                            .foregroundStyle(StudioPalette.gold)
                            .disabled(!engine.canAddAIPlayerNow)
                            .help("Add AI opponents alongside solo or multiple human players (up to \(settings.maxPlayers) total)")
                        }

                        if engine.players.isEmpty {
                            Text("Waiting for players to step up to their podiums...")
                                .font(.caption)
                                .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.72))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 12)
                                .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 10))
                        } else {
                            ForEach(engine.players) { p in
                                contestantPodiumRow(p)
                            }
                        }
                    }
                }

                // Studio Telemetry Summary
                StudioCard("Studio Status", icon: "dial.high.fill", accent: emerald) {
                    VStack(alignment: .leading, spacing: 7) {
                        statusRow(
                            title: "Host",
                            value: "\(settings.hostName) (\(settings.activeTTSBadgeLabel))",
                            ok: settings.hasConfiguredTTS
                        )
                        statusRow(
                            title: "AI Judge",
                            value: settings.hasConfiguredLLM ? settings.activeLLMDisplayLabel : "Local Fallback",
                            ok: settings.hasConfiguredLLM
                        )
                        statusRow(
                            title: "Clue Writer",
                            value: settings.hasConfiguredBoardWriterLLM ? settings.activeBoardWriterDisplayLabel : "Offline Bank",
                            ok: settings.hasConfiguredBoardWriterLLM
                        )
                        statusRow(
                            title: "Voice STT",
                            value: {
                                if settings.fastJudgingEnabled && settings.makeActiveLLMConfig().supportsDirectAudioJudging {
                                    return settings.llmProvider == .gemini ? "Gemini Single-Shot" : "Baseten Audio Single-Shot"
                                }
                                return settings.sttProvider.displayName
                            }(),
                            ok: true
                        )
                        statusRow(
                            title: "Offline Bank",
                            value: "\(boardStore.questionBank.totalCount) clues",
                            ok: boardStore.questionBank.totalCount > 0
                        )
                    }
                    .font(.caption)
                }
            }
            .padding(14)
        }
        .background(StudioPalette.workspacePanel)
    }

    private func contestantPodiumRow(_ p: Player) -> some View {
        let accent = Color(hex: p.colorHex) ?? gold
        let hasControl = engine.selectingPlayerId == p.id
        let isAnswering = engine.activeClue?.activeBuzzerPlayerId == p.id && engine.phase == .playerAnswering

        return HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 4)
                .fill(accent)
                .frame(width: 6, height: 38)
                .shadow(color: accent.opacity(0.95), radius: 6)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(p.name)
                        .font(.callout.bold())
                        .foregroundStyle(StudioPalette.workspaceText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if p.isAI {
                        let resolvedModel = p.aiModelShortLabel ?? engine.resolveAILLMConfig(for: p)?.model ?? "Offline"
                        let speedTag = (p.aiDifficulty ?? .club).shortBadge
                        Text("\(resolvedModel) · \(speedTag)")
                            .font(.system(size: 8.5, weight: .black))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(StudioPalette.cyanGlow.opacity(0.24), in: Capsule())
                            .overlay(Capsule().stroke(StudioPalette.cyanGlow.opacity(0.5), lineWidth: 0.7))
                            .foregroundStyle(StudioPalette.gold)
                    }
                    if isAnswering {
                        Text("LIVE")
                            .font(.system(size: 8.5, weight: .black))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(emerald, in: Capsule())
                            .foregroundStyle(.black)
                    } else if hasControl {
                        Image(systemName: "mic.fill")
                            .font(.caption2)
                            .foregroundStyle(StudioPalette.gold)
                    }
                }

                if let occ = p.occupation, !occ.isEmpty {
                    Text(occ)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                // Miniature Jeopardy LED score box (+ cumulative tournament total when in multi-game mode)
                HStack(spacing: 5) {
                    Text(formatMoney(p.score))
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .foregroundStyle(p.score < 0 ? crimson : gold)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color(red: 0.02, green: 0.04, blue: 0.28), in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.16), lineWidth: 0.8))
                    if engine.tournament != nil {
                        Text("TOT \(formatMoney(engine.tournamentCumulativeScore(for: p.id)))")
                            .font(.system(size: 9.5, weight: .black, design: .monospaced))
                            .foregroundStyle(StudioPalette.gold)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(gold.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }

            Spacer()

            Menu {
                Button("Give Board Control") { engine.hostGiveBoardControl(toPlayerId: p.id) }
                if p.isAI {
                    let modelOpts = settings.availableAIModelOptions()
                    if !modelOpts.isEmpty {
                        Menu("AI Model (\(p.aiModelShortLabel ?? "Auto"))") {
                            Button(p.aiLLMProvider == nil ? "✓ Auto (Active LLM)" : "Auto (Active LLM)") {
                                engine.setAIPlayerModel(playerId: p.id, provider: nil, model: nil)
                            }
                            Divider()
                            ForEach(modelOpts) { opt in
                                let isCurrent = p.aiLLMProvider == opt.provider
                                    && (p.aiLLMModel?.caseInsensitiveCompare(opt.model) == .orderedSame)
                                Button(isCurrent ? "✓ \(opt.label)" : opt.label) {
                                    engine.setAIPlayerModel(playerId: p.id, provider: opt.provider, model: opt.model)
                                }
                            }
                        }
                    }
                    Menu("Buzzer Speed (\((p.aiDifficulty ?? .club).displayName))") {
                        ForEach(AIPlayerDifficulty.allCases) { diff in
                            Button(diff == p.aiDifficulty ? "✓ \(diff.displayName)" : diff.displayName) {
                                engine.setAIPlayerDifficulty(playerId: p.id, difficulty: diff)
                            }
                        }
                    }
                }
                Divider()
                Button("+$200") { engine.hostAdjustScore(playerId: p.id, delta: 200) }
                Button("+$400") { engine.hostAdjustScore(playerId: p.id, delta: 400) }
                Button("-$200") { engine.hostAdjustScore(playerId: p.id, delta: -200) }
                Button("-$400") { engine.hostAdjustScore(playerId: p.id, delta: -400) }
                Divider()
                Button("Remove Player", role: .destructive) { engine.removePlayer(p.id) }
            } label: {
                Image(systemName: "ellipsis.circle.fill")
                    .font(.body)
                    .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.75))
            }
            .menuStyle(.borderlessButton)
            .frame(width: 24)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            accent.opacity(isAnswering ? 0.30 : 0.16),
                            Color.black.opacity(0.32)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isAnswering ? emerald : (hasControl ? gold : accent.opacity(0.75)), lineWidth: isAnswering ? 2 : 1.5)
        )
        .shadow(color: accent.opacity(0.25), radius: 6, y: 2)
    }

    // MARK: - Right Main Console (Lobby Picker OR Live Director Desk)

    private var gameToolbar: some View {
        HStack(spacing: 21) {
            Text("PERIL!")
                .font(.system(size: 25, weight: .black))
                .foregroundStyle(StudioPalette.gold)
            Text("Game")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(StudioPalette.gold)
            Button("Host Studio") { showHostStudio = true }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
            Spacer()
            Button("Director tools") { showDirectorTools = true }
                .buttonStyle(StudioGlassButtonStyle())
            Button("Settings") { showSettings = true }
                .buttonStyle(StudioGlassButtonStyle())
        }
        .padding(.horizontal, 26)
        .frame(height: 56)
        .background(StudioPalette.stageDeep)
    }

    private var gamePlayers: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioCard("Players", icon: "person.3") {
                ForEach(engine.players) { player in
                    HStack(spacing: 8) {
                        Circle().fill(Color(hex: player.colorHex) ?? gold).frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(player.name).font(.system(size: 14, weight: .bold))
                            if engine.phase == .board && engine.selectingPlayerId == player.id {
                                Text("Picks next").font(.caption).foregroundStyle(StudioPalette.workspaceMuted)
                            } else if engine.activeClue?.activeBuzzerPlayerId == player.id {
                                Text("Buzz won").font(.caption).foregroundStyle(StudioPalette.workspaceMuted)
                            }
                        }
                        Spacer(minLength: 4)
                        Text(player.score.formatted(.currency(code: "USD").precision(.fractionLength(0))))
                            .font(.system(size: 15, weight: .bold).monospacedDigit())
                            .foregroundStyle(player.score < 0 ? StudioPalette.workspaceError : StudioPalette.workspaceText)
                    }
                    .padding(.vertical, 6)
                }
                Button("Manage players") { showDirectorTools = true }
                    .buttonStyle(StudioGlassButtonStyle())
            }
            StudioCard("TV and sound", icon: "tv") {
                Text(tvManager.isTVWindowOpen ? "TV stage open" : "TV stage closed")
                    .foregroundStyle(StudioPalette.workspaceMuted)
                Button("Display and sound controls") { showDirectorTools = true }
                    .buttonStyle(StudioGlassButtonStyle())
            }
        }
        .padding(17)
    }

    private var mainStageConsole: some View {
        VStack(spacing: 0) {
            if engine.phase == .lobby {
                lobbyConsole
            } else {
                ScrollView { liveGameConsole }
            }
        }
    }

    private var answerDetailsButton: some View {
        Button {
            showAnswerDetails.toggle()
        } label: {
            Label(showAnswerDetails ? "Hide answer details" : "Show answer details",
                  systemImage: showAnswerDetails ? "eye.slash" : "eye")
        }
        .buttonStyle(StudioGlassButtonStyle())
    }

    private var lobbyConsole: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Workspace", selection: $showBoardLibrary) {
                Text("Play").tag(false)
                Text("Boards").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 300)

            if showBoardLibrary {
                boardLibrary
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        playSetup
                        savedGames
                    }
                }
            }
        }
        .padding(18)
    }

    private var savedGames: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let saved = engine.resumableSession {
                StudioCard("Resume Interrupted Game", icon: "clock.arrow.circlepath", accent: gold) {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(saved.board.title)
                                .font(.headline.bold())
                                .foregroundStyle(StudioPalette.workspaceText)
                            Text(saved.shortSummary)
                                .font(.caption.bold())
                                .foregroundStyle(StudioPalette.workspaceText)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Phones already open will automatically reconnect to their podiums with scores & board progress intact.")
                                .font(.caption2)
                                .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.8))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("Discard") {
                            engine.discardSavedSession()
                        }
                        .buttonStyle(StudioGlassButtonStyle(accent: crimson))
                        Button("Resume on Mac") {
                            resumeLandingSave(slotID: nil, onTV: false)
                        }
                        .buttonStyle(StudioGlassButtonStyle())
                        Button {
                            resumeLandingSave(slotID: nil, onTV: true)
                        } label: {
                            Label("Resume on TV", systemImage: "tv")
                        }
                        .buttonStyle(StudioGoldButtonStyle())
                    }
                }
            }

            if !engine.savedGameSlots.isEmpty {
                StudioCard("Saved Games (\(engine.savedGameSlots.count))", icon: "tray.full.fill", accent: StudioPalette.cyanGlow) {
                    VStack(spacing: 8) {
                        ForEach(engine.savedGameSlots) { slot in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(slot.name)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(StudioPalette.workspaceText)
                                        Text(slot.savedAt, style: .relative)
                                            .font(.caption2)
                                            .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.65))
                                        Text("ago")
                                            .font(.caption2)
                                            .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.65))
                                    }
                                    Text(slot.summary)
                                        .font(.caption2)
                                        .foregroundStyle(StudioPalette.workspaceText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                Button("Resume on Mac") {
                                    resumeLandingSave(slotID: slot.id, onTV: false)
                                }
                                .buttonStyle(StudioGlassButtonStyle())
                                Button {
                                    resumeLandingSave(slotID: slot.id, onTV: true)
                                    showToast("Loaded \"\(slot.name)\"!")
                                } label: {
                                    Label("Resume on TV", systemImage: "tv")
                                }
                                .buttonStyle(StudioGlassButtonStyle(accent: emerald))

                                Button(role: .destructive) {
                                    engine.deleteSavedGameSlot(id: slot.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(crimson.opacity(0.9))
                                }
                                .buttonStyle(.borderless)
                                .help("Delete this saved game")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(StudioPalette.workspaceBorder, lineWidth: 1))
                        }
                    }
                }
            }

        }
    }

    private var boardLibrary: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("TONIGHT'S GAME BOARD")
                        .font(.system(size: 20, weight: .black, design: .rounded))
                        .tracking(1.6)
                        .foregroundStyle(StudioPalette.gold)
                    Text("Bundled classics, \(boardStore.questionBank.totalCount) pre-translated offline clues, imported datasets, or AI-curated boards.")
                        .font(.subheadline)
                        .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button {
                    if let dealt = try? boardStore.dealOfflineBoard() {
                        engine.selectBoard(dealt)
                        showToast("Dealt 61-clue offline board!")
                    }
                } label: {
                    Label("Deal Offline", systemImage: "shuffle")
                }
                .buttonStyle(StudioGlassButtonStyle(accent: emerald))

                Button {
                    showOpenTrivia = true
                } label: {
                    Label("Trivia Library", systemImage: "books.vertical")
                }
                .buttonStyle(StudioGlassButtonStyle())

                Button {
                    importBoardJSON()
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(StudioGlassButtonStyle())

                Button {
                    generatorAutoStartVoice = true
                    showGenerator = true
                } label: {
                    Label("Voice Board", systemImage: "mic.fill")
                }
                .buttonStyle(StudioGlassButtonStyle(accent: gold))
                .help("Speak a custom trivia theme right into your Mac mic to generate a board")

                Button {
                    generatorAutoStartVoice = false
                    showGenerator = true
                } label: {
                    Label("AI Board", systemImage: "sparkles")
                }
                .buttonStyle(StudioGoldButtonStyle())
            }

            if boardStore.isSyncingOpenSets {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(boardStore.openSyncStatus ?? "Loading open trivia sets...")
                        .font(.caption.bold())
                        .foregroundStyle(StudioPalette.gold)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(StudioPalette.panelBgElevated, in: Capsule())
                .overlay(Capsule().stroke(gold.opacity(0.4), lineWidth: 1))
            }

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 14)], spacing: 14) {
                    ForEach(boardStore.boards) { board in
                        boardEpisodeCard(board)
                    }
                }
                .padding(.vertical, 2)
            }

        }
    }

    private var playSetup: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("How would you like to play?")
                .font(.system(size: 33, weight: .heavy))
                .foregroundStyle(StudioPalette.workspaceText)
            HStack(alignment: .top, spacing: 12) {
                StudioCard("Play on this Mac", icon: "laptopcomputer", accent: gold) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Use the keyboard and mic. Play with computer opponents or watch an exhibition.")
                            .font(.callout)
                            .foregroundStyle(StudioPalette.workspaceMuted)
                        Button(engine.isAllAIGame ? "Watch on Mac" : "Set up on Mac") {
                            engine.disableGroupStart()
                            if !engine.isAllAIGame { ensureDesktopPlayerExists(fillAIsIfSolo: false) }
                            else { desktopPlayerId = nil }
                            isDesktopPlayMode = true
                        }
                        .buttonStyle(StudioGoldButtonStyle())
                    }
                }
                StudioCard("Play on TV", icon: "tv", accent: gold) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Put the board on your TV. Friends can join and start together from their phones.")
                            .font(.callout)
                            .foregroundStyle(StudioPalette.workspaceMuted)
                        Button(engine.isAllAIGame ? "Watch on TV" : "Set up on TV") {
                            if engine.isAllAIGame { startCurrentBoard(openTVWindow: true) }
                            else {
                                tvManager.openTVWindow(engine: engine)
                                refreshTVSetup(force: true)
                            }
                        }
                        .buttonStyle(StudioGoldButtonStyle())
                    }
                }
            }
            StudioCard("Board and format", icon: "square.grid.3x3", accent: StudioPalette.cyanGlow) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(engine.selectedBoard.title).font(.headline)
                            if let cost = engine.selectedBoard.generationCost {
                                Text("Generation cost · \(cost.label)")
                                    .font(.caption)
                                    .foregroundStyle(StudioPalette.workspaceMuted)
                                    .monospacedDigit()
                            }
                        }
                        Spacer()
                        Button("Change board") { showBoardLibrary = true }
                            .buttonStyle(StudioGlassButtonStyle())
                    }
                    Picker("Format", selection: $tournamentGames) {
                        Text("One game").tag(1)
                        Text("Two-game series").tag(2)
                        Text("Three-game series").tag(3)
                    }
                    .pickerStyle(.segmented)
                }
                .foregroundStyle(StudioPalette.workspaceText)
            }
            StudioCard("Phone players", icon: "iphone", accent: StudioPalette.cyanGlow) {
                VStack(alignment: .leading, spacing: 10) {
                    if let room = engine.readyRoom {
                        Text("\(room.readyPlayerIds.count) of \(room.humanPlayerCount) ready").font(.headline)
                        Text("Players can scan the QR and tap Ready.").foregroundStyle(StudioPalette.workspaceMuted)
                    }
                    if !engine.players.isEmpty && !engine.isAllAIGame {
                        Button("Start now", action: requestTVStart)
                            .buttonStyle(StudioGlassButtonStyle())
                    }
                }
                .foregroundStyle(StudioPalette.workspaceText)
            }
        }
    }

    private func boardEpisodeCard(_ board: GameBoard) -> some View {
        let isSelected = (engine.selectedBoard.id == board.id)
        let sampleCats = board.singleRound.prefix(3).map(\.title)

        return VStack(alignment: .leading, spacing: 9) {
            if let sIdx = board.seriesIndex, let sTot = board.seriesTotal, sTot > 1 {
                HStack(spacing: 5) {
                    Image(systemName: "trophy.fill")
                        .font(.system(size: 9))
                    Text("SERIES PART \(sIdx) OF \(sTot)")
                        .font(.system(size: 9, weight: .black))
                        .tracking(1.0)
                    if let sTitle = board.seriesTitle, !sTitle.isEmpty {
                        Text("• \(sTitle)")
                            .font(.system(size: 9, weight: .bold))
                            .opacity(0.9)
                    }
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(StudioPalette.goldGradient, in: Capsule())
            }

            HStack(alignment: .top, spacing: 6) {
                Text(board.title)
                    .font(.system(size: 15, weight: .black, design: .rounded))
                    .foregroundStyle(isSelected ? gold : .white)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text(board.difficulty.uppercased())
                    .font(.system(size: 9, weight: .black))
                    .tracking(0.8)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(isSelected ? gold.opacity(0.24) : Color.white.opacity(0.10), in: Capsule())
                    .foregroundStyle(isSelected ? gold : softText)
                    .fixedSize()
            }

            Text(board.description)
                .font(.caption)
                .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)

            if let cost = board.generationCost {
                Text("Generation cost · \(cost.label)")
                    .font(.caption)
                    .foregroundStyle(StudioPalette.workspaceMuted)
                    .monospacedDigit()
            }

            // Wrapping mini category preview chips (no truncation!)
            WrappingChipLayout(spacing: 5, lineSpacing: 5) {
                ForEach(sampleCats, id: \.self) { cat in
                    Text(cat)
                        .font(.system(size: 8.5, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)

            HStack {
                Label("\(board.totalClueCount) clues", systemImage: "square.grid.3x2.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(StudioPalette.workspaceMuted)
                Spacer()
                if isSelected {
                    Label("ACTIVE", systemImage: "checkmark.seal.fill")
                        .font(.caption2.bold())
                        .foregroundStyle(StudioPalette.workspaceSuccess)
                }
                if !board.isBundled {
                    Button(role: .destructive) {
                        boardStore.deleteCustomBoard(board)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(crimson.opacity(0.85))
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(StudioPalette.workspacePanel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(isSelected ? StudioPalette.boardBlueTop : StudioPalette.workspaceBorder, lineWidth: isSelected ? 2 : 1)
        )
        .shadow(color: isSelected ? gold.opacity(0.28) : .black.opacity(0.28), radius: isSelected ? 12 : 6, y: 3)
        .scaleEffect(isSelected ? 1.01 : 1.0)
        .animation(.spring(response: 0.24, dampingFraction: 0.8), value: isSelected)
        .contentShape(Rectangle())
        .onTapGesture {
            engine.selectBoard(board)
            let series = boardStore.seriesBoards(for: board)
            if series.count >= 2 {
                tournamentGames = min(3, series.count)
            }
        }
    }

    // MARK: - Live Gameplay Broadcast Director Console

    private var liveGameConsole: some View {
        VStack(spacing: 14) {
            // Phase & Round Controls Strip
            HStack(spacing: 10) {
                StudioBeaconPill(
                    "\(engine.round.displayTitle) • \(phaseLabel(engine.phase))",
                    color: phaseColor(engine.phase),
                    pulsing: engine.phase == .buzzersOpen || engine.phase == .playerAnswering || engine.phase == .judging
                )

                Spacer()

                if engine.phase == .roundIntro {
                    if engine.isWarmingUpShow {
                        Button("Go Live Now") { engine.skipStudioWarmUp() }
                            .buttonStyle(StudioGoldButtonStyle())
                    } else {
                        Button("Skip Intro → Board") { engine.skipRoundIntro() }
                            .buttonStyle(StudioGoldButtonStyle())
                            .keyboardShortcut(.space, modifiers: [])
                    }
                }
                if engine.phase == .clueReading || engine.phase == .reboundPause {
                    Button("Open Buzzers Now (Space)") { engine.hostForceOpenBuzzers() }
                        .buttonStyle(StudioGoldButtonStyle())
                        .keyboardShortcut(.space, modifiers: [])
                }
                if engine.phase == .finalCategoryWager {
                    if engine.finalWagersWaitingForReviews {
                        Text("Final wagers open once the ruling is settled.")
                            .foregroundStyle(StudioPalette.workspaceMuted)
                    }
                    Button("Start Final Clue (\(settings.finalPerilSeconds)s)") { engine.startFinalPerilClue() }
                        .buttonStyle(StudioGoldButtonStyle())
                        .keyboardShortcut(.space, modifiers: [])
                        .disabled(engine.finalWagersWaitingForReviews)
                }
                if engine.phase == .finalClueAnswering {
                    Button("End Timer & Judge Now") { engine.finishFinalPerilAnswering() }
                        .buttonStyle(StudioGoldButtonStyle())
                        .keyboardShortcut(.space, modifiers: [])
                }
                if engine.phase == .finalReveal {
                    Button(engine.isAwaitingFinalWagerReveal ? "Reveal Wager" : "Reveal Next Player") {
                        engine.revealNextFinalPlayer()
                    }
                        .buttonStyle(StudioGoldButtonStyle())
                        .keyboardShortcut(.space, modifiers: [])
                }

                if engine.canPause {
                    Button {
                        engine.togglePause()
                    } label: {
                        Label(engine.isPaused ? "Resume" : "Pause", systemImage: engine.isPaused ? "play.circle.fill" : "pause.circle.fill")
                    }
                    .buttonStyle(StudioGlassButtonStyle(accent: engine.isPaused ? emerald : gold))
                    .help(engine.isPaused ? "Resume gameplay (⌘P)" : "Pause timers, audio, and buzzers (⌘P)")
                }

                if engine.canSaveGame {
                    Button {
                        saveSlotNameInput = engine.defaultSaveSlotName
                        showSaveSheet = true
                    } label: {
                        Label("Save / Quit", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(StudioGlassButtonStyle(accent: StudioPalette.cyanGlow))
                    .help("Save to a named slot, save & return to Lobby, or save & quit Peril (⌘S)")
                }

                Menu("Jump Round") {
                    Button("Return to Current Board") { engine.hostReturnToBoard() }
                    Divider()
                    Button("Jump to Double Peril") { engine.beginRoundIntro(for: .double) }
                    Button("Jump to Final Peril") { engine.beginFinalPeril() }
                }
                .menuStyle(.borderedButton)

                if engine.phase == .gameOver {
                    Button {
                        engine.resetToLobby(keepPlayers: true)
                    } label: {
                        Label("Back to Lobby", systemImage: "arrow.uturn.backward.circle.fill")
                    }
                    .buttonStyle(StudioGlassButtonStyle(accent: gold))
                } else {
                    Button {
                        showEndGameConfirm = true
                    } label: {
                        Label("End Game", systemImage: "stop.circle.fill")
                    }
                    .buttonStyle(StudioGlassButtonStyle(accent: crimson))
                    .help("End the current game and show final scores or return to the lobby")
                    .confirmationDialog(
                        "End Current Game?",
                        isPresented: $showEndGameConfirm,
                        titleVisibility: .visible
                    ) {
                        Button("Save & Exit to Lobby") {
                            if let slot = engine.saveAndReturnToLobby() {
                                showToast("Saved \"\(slot.name)\" & returned to Lobby")
                            }
                        }
                        Button("Save & Quit Peril") {
                            _ = engine.saveGameToSlot()
                            tvManager.closeTVWindow()
                            NSApp.terminate(nil)
                        }
                        Button("End Game & Show Final Scores") {
                            engine.finishGame()
                        }
                        Button("Return to Lobby (Discard Progress)") {
                            engine.resetToLobby(keepPlayers: true)
                        }
                        Button("End Game & Clear All Players", role: .destructive) {
                            engine.resetToLobby(keepPlayers: false)
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Save your progress to resume later, declare a winner now, or return to the lobby.")
                    }
                }
            }

            if engine.isPaused {
                StudioCard("Game Paused", icon: "pause.circle.fill", accent: gold) {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("All clocks, audio, and phone buzzers are frozen.")
                                .font(.subheadline.bold())
                                .foregroundStyle(StudioPalette.workspaceText)
                            Text("The TV display is shielded so nobody can peek at an active clue while paused.")
                                .font(.caption)
                                .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.82))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button {
                            engine.resumeGame()
                        } label: {
                            Label("Resume Game", systemImage: "play.fill")
                        }
                        .buttonStyle(StudioGoldButtonStyle())
                    }
                }
            }

            if let announcement = engine.rulingAnnouncement {
                Text(announcement)
                    .font(.headline)
                    .foregroundStyle(gold)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            ForEach(engine.rulingReviews(host: true), id: \.id) { review in
                StudioCard("Review \(engine.player(id: review.playerId)?.name ?? "player")’s ruling", icon: "checkmark.bubble", accent: gold) {
                    VStack(alignment: .leading, spacing: 10) {
                        if review.waitingForClue { Text("Response details appear after this clue ends.") }
                        if let heard = review.heard { Text("Judge heard: \(heard)") }
                        if let correction = review.correction { Text("Proposed correction: \(correction)") }
                        Text("\(review.approvalCount) of \(review.voterCount) approvals")
                            .foregroundStyle(StudioPalette.workspaceMuted)
                        HStack {
                            Button("Credit answer") { engine.decideRulingChallenge(id: review.id, accept: true) }
                                .disabled(review.waitingForClue || review.stage != "voting")
                            Button(review.stage == "voting" ? "Keep ruling" : "Close review") {
                                engine.decideRulingChallenge(id: review.id, accept: false)
                            }
                        }
                        .buttonStyle(StudioGlassButtonStyle())
                        .disabled(engine.isPaused)
                    }
                }
            }

            if engine.isWarmingUpShow {
                StudioCard("Standby for Air — Warming Up Local Studio", icon: "sparkles", accent: gold) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(engine.warmUpStatus.isEmpty ? "Pre-loading local AI & host audio…" : engine.warmUpStatus)
                                .font(.subheadline.bold())
                                .foregroundStyle(StudioPalette.workspaceText)
                            Spacer()
                            Text("\(Int(engine.warmUpProgress * 100))%")
                                .font(.caption.monospacedDigit().bold())
                                .foregroundStyle(StudioPalette.gold)
                        }
                        ProgressView(value: max(0.05, min(1.0, engine.warmUpProgress)))
                            .tint(gold)
                        Text("Warming local GPU weights and pre-generating opening audio so categories and rulings roll smoothly with minimal lag.")
                            .font(.caption)
                            .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.82))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            // Secret Host Teleprompter (Shows Canonical Answer ONLY on Mac!)
            if let ctx = engine.activeClue {
                StudioCard("Live clue", icon: "rectangle.on.rectangle", accent: gold) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("\(ctx.categoryTitle) — $\(ctx.effectiveWager)")
                                .font(.system(size: 14, weight: .black))
                                .tracking(1.0)
                                .foregroundStyle(StudioPalette.gold)
                            if ctx.isDailyDouble {
                                Text("DAILY DOUBLE")
                                    .font(.system(size: 10, weight: .black))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(gold, in: Capsule())
                                    .foregroundStyle(.black)
                            }
                            if let mKind = ctx.resolvedMediaKind ?? ctx.clue.media?.kind {
                                Label(mKind == .photo ? "PHOTO" : "AUDIO", systemImage: mKind == .photo ? "photo.fill" : "music.note")
                                    .font(.system(size: 10, weight: .black))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(StudioPalette.cyanGlow.opacity(0.22), in: Capsule())
                                    .foregroundStyle(StudioPalette.gold)
                            }
                            Spacer()
                            if let retryPid = ctx.activeBuzzerPlayerId ?? ctx.lastAnsweredPlayerId,
                               let retryName = engine.player(id: retryPid)?.name {
                                Button {
                                    engine.hostRetryLastAnswer(playerId: retryPid)
                                } label: {
                                    Label("Try Again (\(retryName))", systemImage: "arrow.counterclockwise")
                                }
                                .buttonStyle(StudioGlassButtonStyle(accent: gold))
                                .keyboardShortcut("r", modifiers: [.command, .shift])
                                .help("Undo any deduction and reopen \(retryName)'s mic with a fresh timer (⌘⇧R)")
                            }
                            if ctx.lastJudgeResult == nil && !engine.players.isEmpty {
                                creditCorrectControl(for: ctx, title: "Credit Correct")
                            }
                            if ctx.resolvedMediaKind == .audio {
                                Button {
                                    engine.hostReplayClueAudio()
                                } label: {
                                    Label(ctx.isPlayingClueAudio ? "Playing..." : "Replay Clip", systemImage: "music.note")
                                }
                                .buttonStyle(StudioGlassButtonStyle(accent: StudioPalette.cyanGlow))
                                .disabled(ctx.isPlayingClueAudio)
                            }
                            Button {
                                engine.hostRereadClue()
                            } label: {
                                Label("Re-read", systemImage: "speaker.wave.2.fill")
                            }
                            .buttonStyle(StudioGlassButtonStyle())
                        }

                        Text(ctx.clue.prompt)
                            .font(.custom(StudioTypography.clueFace, size: 22))
                            .foregroundStyle(.white)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(StudioPalette.boardTileGradient, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.2), lineWidth: 1))

                        answerDetailsButton
                        if showAnswerDetails {
                            Text("Expected answer: \(ctx.clue.answer)")
                                .font(.title3.bold())
                                .foregroundStyle(StudioPalette.workspaceSuccess)
                            if engine.phase != .playerAnswering, let transcript = ctx.liveTranscript, !transcript.isEmpty {
                                Label("Heard: \(transcript)", systemImage: "waveform")
                                    .font(.callout)
                                    .foregroundStyle(StudioPalette.workspaceText)
                            }
                        }

                        if let res = ctx.lastJudgeResult {
                            HStack(spacing: 10) {
                                let ok = (res.verdict == .correct || res.verdict == .phrasingWarning)
                                Text("JUDGE: \(res.verdict.rawValue.uppercased())")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background((ok ? emerald : crimson).opacity(0.24), in: Capsule())
                                    .foregroundStyle(ok ? emerald : crimson)
                                if showAnswerDetails {
                                    Text(res.reasoning)
                                        .font(.caption)
                                        .foregroundStyle(StudioPalette.workspaceMuted)
                                }
                                Spacer()
                                Button {
                                    engine.hostRetryLastAnswer()
                                } label: {
                                    Label("Try Again", systemImage: "arrow.counterclockwise")
                                }
                                .buttonStyle(StudioGlassButtonStyle(accent: gold))
                                creditCorrectControl(for: ctx, title: "Credit Correct")
                                Button("Override: Reject") { engine.hostOverrideLastVerdict(accept: false) }
                                    .buttonStyle(StudioGlassButtonStyle(accent: crimson))
                                    .keyboardShortcut("x", modifiers: [.command, .shift])
                            }
                        }

                        // Quick simulator bar for solo testing on Mac
                        if engine.phase == .buzzersOpen || engine.phase == .playerAnswering || engine.phase == .dailyDoubleWager || engine.phase == .dailyDoubleIntro {
                            Divider().overlay(Color.white.opacity(0.12))
                            HStack(spacing: 8) {
                                if engine.phase == .dailyDoubleWager || engine.phase == .dailyDoubleIntro,
                                   let ddPid = ctx.dailyDoublePlayerId {
                                    TextField("Simulate spoken wager (e.g. 'True Daily Double' or '1200')", text: $simVoiceInput)
                                        .textFieldStyle(.roundedBorder)
                                    Button("Send Wager") {
                                        engine.handleVoiceWager(playerId: ddPid, audioData: nil, mimeType: nil, textFallback: simVoiceInput)
                                        simVoiceInput = ""
                                    }
                                    .buttonStyle(StudioGoldButtonStyle())
                                } else if engine.phase == .buzzersOpen, let firstP = engine.players.first {
                                    Button("Sim Buzz (\(firstP.name))") {
                                        engine.handleBuzz(playerId: firstP.id)
                                    }
                                    .buttonStyle(StudioGlassButtonStyle(accent: gold))
                                } else if engine.phase == .playerAnswering, let activePid = ctx.activeBuzzerPlayerId {
                                    TextField("Simulate a player response", text: $simAnswerInput)
                                        .textFieldStyle(.roundedBorder)
                                    Button("Submit") {
                                        engine.evaluatePlayerResponse(playerId: activePid, audioData: nil, mimeType: nil, textAnswer: simAnswerInput)
                                        simAnswerInput = ""
                                    }
                                    .buttonStyle(StudioGoldButtonStyle())
                                }
                            }
                        }
                    }
                }
            } else if engine.phase == .board {
                if let prev = engine.lastCompletedClue {
                    let lastPid = prev.lastAnsweredPlayerId
                    let lastPlayerName = lastPid.flatMap { engine.player(id: $0)?.name }
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .foregroundStyle(StudioPalette.gold)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Last Clue: \(prev.categoryTitle) ($\(prev.effectiveWager))" + (lastPlayerName.map { " — \($0)" } ?? ""))
                                .font(.caption.bold())
                                .foregroundStyle(StudioPalette.workspaceText)
                            if showAnswerDetails {
                                Text("Expected answer: \(prev.clue.answer)")
                                    .font(.caption)
                                if let spoken = prev.liveTranscript, !spoken.isEmpty {
                                    Text("Heard: \(spoken)").font(.caption)
                                }
                            }
                        }
                        Spacer()
                        if let pid = lastPid, let pName = lastPlayerName {
                            Button {
                                engine.hostRetryLastAnswer(playerId: pid)
                            } label: {
                                Label("Try Again (\(pName))", systemImage: "arrow.counterclockwise")
                            }
                            .buttonStyle(StudioGlassButtonStyle(accent: gold))
                            .keyboardShortcut("r", modifiers: [.command, .shift])
                        }

                        answerDetailsButton
                        if !engine.players.isEmpty {
                            creditCorrectControl(for: prev, title: "Credit Correct")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(gold.opacity(0.35), lineWidth: 1))
                }

                // Authentic Mini Jeopardy Host Board (with secret ★ Daily Double markers!)
                StudioCard("Interactive Host Board • \(engine.player(id: engine.selectingPlayerId)?.name ?? "Player") controls the board", icon: "square.grid.3x2.fill", accent: gold) {
                    VStack(spacing: 12) {
                        HStack(spacing: 6) {
                            ForEach(Array(engine.currentCategories.enumerated()), id: \.element.id) { cIdx, cat in
                                VStack(spacing: 6) {
                                    Text(cat.title)
                                        .font(.system(size: 10, weight: .black))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(3)
                                        .minimumScaleFactor(0.65)
                                        .frame(maxWidth: .infinity, minHeight: 42)
                                        .padding(.horizontal, 4)
                                        .background(StudioPalette.boardTileGradient, in: RoundedRectangle(cornerRadius: 6))
                                        .foregroundStyle(.white)
                                        .shadow(color: .black.opacity(0.6), radius: 2, y: 1)

                                    ForEach(Array(cat.clues.enumerated()), id: \.element.id) { qIdx, q in
                                        Button {
                                            engine.selectClue(categoryIndex: cIdx, clueIndex: qIdx)
                                        } label: {
                                            miniBoardTile(q)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(q.isUsed)
                                    }
                                }
                            }
                        }
                        .padding(8)
                        .background(Color.black, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.18), lineWidth: 1.5))

                        if let selId = engine.selectingPlayerId {
                            HStack(spacing: 8) {
                                Image(systemName: "mic.fill").foregroundStyle(StudioPalette.gold)
                                TextField("Test voice pick (e.g. \"World Capitals for 600\")", text: $simVoiceInput)
                                    .textFieldStyle(.roundedBorder)
                                Button("Run Voice Pick") {
                                    engine.handleVoiceClueSelection(playerId: selId, audioData: nil, mimeType: nil, textFallback: simVoiceInput)
                                    simVoiceInput = ""
                                }
                                .buttonStyle(StudioGlassButtonStyle(accent: gold))
                            }
                        }
                    }
                }
            } else if engine.phase == .gameOver {
                if let t = engine.tournament {
                    let ranked = engine.players.sorted { t.priorTotal(for: $0.id) > t.priorTotal(for: $1.id) }
                    StudioCard(
                        t.isComplete
                            ? "🏆 Champion of Champions — Final \(t.totalGames)-Game Standings"
                            : "🏆 Tournament Standings — Game \(t.currentGameNumber) of \(t.totalGames) Complete",
                        icon: "trophy.fill",
                        accent: gold
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(ranked.enumerated()), id: \.element.id) { idx, p in
                                let scores = t.gameScoresByPlayerId[p.id] ?? []
                                let total = t.priorTotal(for: p.id)
                                let breakdown = scores.enumerated().map { "G\($0.offset + 1): \(formatMoney($0.element))" }.joined(separator: "  •  ")
                                HStack {
                                    Text("#\(idx + 1) \(p.name)")
                                        .font(.headline.bold())
                                        .foregroundStyle(idx == 0 ? gold : .white)
                                    if !breakdown.isEmpty {
                                        Text(breakdown)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(StudioPalette.workspaceMuted.opacity(0.85))
                                    }
                                    Spacer()
                                    Text("TOTAL \(formatMoney(total))")
                                        .font(.headline.bold().monospacedDigit())
                                        .foregroundStyle(total < 0 ? crimson : emerald)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(StudioPalette.workspacePanel, in: RoundedRectangle(cornerRadius: 8))
                            }

                            if !t.isComplete {
                                Divider()
                                Text("Choose Next Board for Game \(t.currentGameNumber + 1) of \(t.totalGames)")
                                    .font(.callout.bold())
                                    .foregroundStyle(StudioPalette.gold)

                                HStack(spacing: 8) {
                                    Picker("Next Board", selection: Binding(
                                        get: { engine.selectedBoard.id },
                                        set: { newId in
                                            if let found = boardStore.boards.first(where: { $0.id == newId }) {
                                                engine.selectBoard(found)
                                            }
                                        }
                                    )) {
                                        ForEach(boardStore.boards) { b in
                                            let playedTag = t.completedBoardIds.contains(b.id) ? " (Played)" : ""
                                            Text("\(b.title)\(playedTag)").tag(b.id)
                                        }
                                    }
                                    .labelsHidden()

                                    Button {
                                        if let dealt = try? boardStore.dealOfflineBoard() {
                                            engine.selectBoard(dealt)
                                            showToast("Dealt fresh offline board for Game \(t.currentGameNumber + 1)!")
                                        }
                                    } label: {
                                        Label("Deal Offline", systemImage: "shuffle")
                                    }
                                    .buttonStyle(StudioGlassButtonStyle(accent: emerald))

                                    Button {
                                        showGenerator = true
                                    } label: {
                                        Label("AI Board", systemImage: "sparkles")
                                    }
                                    .buttonStyle(StudioGlassButtonStyle(accent: gold))
                                }

                                HStack {
                                    Spacer()
                                    Button {
                                        engine.startNextTournamentGame(board: engine.selectedBoard)
                                    } label: {
                                        Label("Start Game \(t.currentGameNumber + 1) of \(t.totalGames)", systemImage: "play.fill")
                                            .font(.headline.bold())
                                    }
                                    .buttonStyle(StudioGoldButtonStyle())
                                    .disabled(engine.hasActiveRulingReviews)
                                }
                            } else {
                                HStack {
                                    Spacer()
                                    Button("Return to Lobby") {
                                        engine.resetToLobby(keepPlayers: true)
                                    }
                                    .buttonStyle(StudioGoldButtonStyle())
                                }
                            }
                        }
                    }
                } else {
                    StudioCard("Game Complete!", icon: "trophy.fill", accent: gold) {
                        HStack {
                            Text("All done! Head back to the lobby whenever you're ready for another round.")
                                .font(.callout)
                                .foregroundStyle(StudioPalette.workspaceMuted)
                            Spacer()
                            Button("Return to Lobby") {
                                engine.resetToLobby(keepPlayers: true)
                            }
                            .buttonStyle(StudioGoldButtonStyle())
                        }
                    }
                }
            } else if let fc = engine.finalContext {
                StudioCard("Final Peril Host Card", icon: "crown.fill", accent: gold) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(fc.category)
                            .font(.headline.bold())
                            .foregroundStyle(StudioPalette.gold)
                        Text(fc.prompt)
                            .font(.custom(StudioTypography.clueFace, size: 21))
                            .foregroundStyle(.white)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(StudioPalette.boardTileGradient, in: RoundedRectangle(cornerRadius: 10))
                        answerDetailsButton
                        if showAnswerDetails {
                            Text("Expected answer: \(fc.answer)")
                                .font(.headline.bold())
                                .foregroundStyle(StudioPalette.workspaceSuccess)
                        }
                    }
                }
            }

            StudioCard("Activity", icon: "text.alignleft", accent: StudioPalette.cyanGlow) {
                DisclosureGroup("Backstage log · may contain answers", isExpanded: $showActivityLog) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(engine.eventLog.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(StudioPalette.workspaceMuted)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(minHeight: 100, maxHeight: 150)
                }
            }
        }
        .padding(18)
    }

    // MARK: - Helpers

    private func miniBoardTile(_ q: Clue) -> some View {
        let borderColor = (q.isDailyDouble && !q.isUsed) ? gold.opacity(0.65) : Color.white.opacity(0.08)
        return ZStack {
            if q.isUsed {
                RoundedRectangle(cornerRadius: 6)
                    .fill(StudioPalette.tileUsed)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(StudioPalette.boardTileGradient)
                HStack(spacing: 2) {
                    Text("$\(q.value)")
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .foregroundStyle(gold)
                        .shadow(color: .black.opacity(0.85), radius: 1, x: 1, y: 1)
                    if q.isDailyDouble {
                        Text("★")
                            .font(.system(size: 10, weight: .black))
                            .foregroundStyle(StudioPalette.gold)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 36)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderColor, lineWidth: 1))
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

    private func phaseLabel(_ phase: GamePhase) -> String {
        switch phase {
        case .lobby: return "LOBBY"
        case .roundIntro: return "CATEGORY INTRO"
        case .board: return "SELECT CLUE"
        case .dailyDoubleIntro, .dailyDoubleWager: return "DAILY DOUBLE"
        case .clueReading: return "READING CLUE"
        case .buzzersOpen: return "BUZZERS OPEN"
        case .playerAnswering: return "CONTESTANT LIVE"
        case .judging: return "JUDGING"
        case .reboundPause: return "REBOUND"
        case .clueResult: return "RESULT"
        case .finalCategoryWager: return "FINAL WAGERS"
        case .finalClueAnswering: return "FINAL COUNTDOWN"
        case .finalReveal: return "FINAL REVEAL"
        case .gameOver: return "CHAMPION"
        }
    }

    private func phaseColor(_ phase: GamePhase) -> Color {
        switch phase {
        case .buzzersOpen, .playerAnswering: return emerald
        case .dailyDoubleIntro, .dailyDoubleWager, .finalCategoryWager, .finalClueAnswering, .gameOver: return gold
        case .judging: return StudioPalette.cyanGlow
        case .reboundPause: return .orange
        default: return StudioPalette.boardBlueTop
        }
    }

    private func statusRow(title: String, value: String, ok: Bool) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(StudioPalette.workspaceMuted.opacity(0.78))
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Circle().fill(ok ? emerald : gold).frame(width: 7, height: 7)
                Text(value)
                    .bold()
                    .foregroundStyle(StudioPalette.workspaceText)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func formatMoney(_ value: Int) -> String {
        let absStr = NumberFormatter.localizedString(from: NSNumber(value: abs(value)), number: .decimal)
        return value < 0 ? "-$\(absStr)" : "$\(absStr)"
    }

    private func showToast(_ label: String) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { copiedToast = label }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation { copiedToast = nil }
        }
    }

    private func copyToPasteboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(label)
    }

    @ViewBuilder
    private func creditCorrectControl(for ctx: ActiveClueContext, title: String = "Credit Correct") -> some View {
        if engine.players.count == 1, let sole = engine.players.first {
            let prevDelta = ctx.awardedDelta(for: sole.id) ?? 0
            let alreadyCredited = (prevDelta >= ctx.effectiveWager)
            Button {
                engine.hostOverrideLastVerdict(accept: true, playerId: sole.id)
            } label: {
                Label("\(title) (\(sole.name))", systemImage: "checkmark.circle.fill")
            }
            .buttonStyle(StudioGlassButtonStyle(accent: emerald))
            .disabled(alreadyCredited)
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .help("Credit \(sole.name) as correct for $\(ctx.effectiveWager)")
        } else {
            Menu {
                Section("Choose Player to Credit ($\(ctx.effectiveWager))") {
                    ForEach(engine.players) { p in
                        let prevDelta = ctx.awardedDelta(for: p.id) ?? 0
                        let adjustment = ctx.effectiveWager - prevDelta
                        let alreadyCredited = (prevDelta >= ctx.effectiveWager)
                        let detail: String = {
                            if alreadyCredited {
                                return "Already credited (+$\(prevDelta))"
                            } else if prevDelta < 0 {
                                return "+$\(adjustment) (reverses -$\(abs(prevDelta)))"
                            } else {
                                return "+$\(adjustment)"
                            }
                        }()
                        Button {
                            engine.hostOverrideLastVerdict(accept: true, playerId: p.id)
                        } label: {
                            Text("\(p.name) — \(detail)")
                        }
                        .disabled(alreadyCredited)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(StudioPalette.workspaceSuccess)
                    Text(title)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(StudioPalette.workspaceText)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(StudioPalette.workspaceSuccess.opacity(0.9))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(emerald.opacity(0.45), lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose which contestant to credit as correct for $\(ctx.effectiveWager)")
        }
    }

    private func ensureDesktopPlayerExists(fillAIsIfSolo: Bool) {
        if let pid = desktopPlayerId, engine.player(id: pid) != nil {
            // Already registered
        } else if let existingHuman = engine.players.first(where: { !$0.isAI }) {
            desktopPlayerId = existingHuman.id
        } else {
            let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
            let name = first.isEmpty ? "Player 1" : String(first.prefix(20))
            if case .success(let p) = engine.registerOrReconnectPlayer(
                existingId: nil,
                name: name,
                colorHex: "#F5B700",
                signatureDataURL: nil
            ) {
                desktopPlayerId = p.id
            }
        }
        if fillAIsIfSolo && engine.players.count < 3 {
            engine.fillWithAIPlayers(targetCount: 3, difficulty: .club)
        }
    }

    private func resumeLandingSave(slotID: String?, onTV: Bool) {
        isDesktopPlayMode = !onTV
        if onTV { tvManager.openTVWindow(engine: engine) }
        else { tvManager.closeTVWindow() }
        if let slotID { engine.loadSavedGameSlot(id: slotID, onMac: !onTV) }
        else { engine.resumeSavedSession(onMac: !onTV) }
        if !onTV, let human = engine.players.first(where: { !$0.isAI }) {
            desktopPlayerId = human.id
            _ = engine.registerOrReconnectPlayer(existingId: human.id, name: human.name, colorHex: nil, signatureDataURL: nil)
        }
    }

    private func refreshTVSetup(force: Bool = false) {
        guard engine.phase == .lobby, force || engine.phoneGroupPlay else { return }
        let series = boardStore.seriesBoards(for: engine.selectedBoard)
        engine.enableGroupStart(games: tournamentGames, linkedBoards: series)
    }

    private func requestTVStart() {
        guard engine.phase == .lobby else { return }
        if engine.readyRoom != nil {
            showEarlyStartConfirm = true
        } else {
            startCurrentBoard(openTVWindow: true)
        }
    }

    private func startCurrentBoard(openTVWindow: Bool) {
        if openTVWindow {
            tvManager.openTVWindow(engine: engine)
        }
        let series = boardStore.seriesBoards(for: engine.selectedBoard)
        engine.startGame(tournamentGames: tournamentGames, linkedBoards: series)
    }

    private func importBoardJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .tabSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            if let imported = try? boardStore.importDataset(from: url), let first = imported.first {
                engine.selectBoard(first)
                showToast("Imported \(imported.count) board\(imported.count == 1 ? "" : "s")!")
            }
        }
    }
}

/// Flow-wrapping horizontal layout so category chips wrap naturally onto new lines without ever truncating.
private struct WrappingChipLayout: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(usedWidth, maxWidth), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
