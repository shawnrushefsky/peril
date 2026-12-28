import AppKit
import SwiftUI

/// Dedicated full-screen TV Board Window (designed for Apple TV AirPlay Extended Display / Mirroring).
/// Uses explicit viewport-driven GeometryReader sizing so it fills 1080p / 4K / windowed displays cleanly.
public struct TVBoardView: View {
    @ObservedObject public var engine: GameEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let tvManager: TVWindowManager?
    private let audioOutput: AudioOutputManager?
    private let interactivePlayerId: String?
    private let onSelectClue: ((Int, Int) -> Void)?

    @State private var isHoveringStage: Bool = false
    @State private var clueRevealProgress: Double = 1.0
    @State private var activeTransitionStyle: ClueTransitionStyle = .tileZoom
    @State private var activeTransitionAnchor: UnitPoint = .center
    @State private var isAnimatingClueEntrance: Bool = false
    @State private var transitioningFromDailyDouble: Bool = false
    @State private var clueTransitionCleanupTask: Task<Void, Never>?

    private let stageDeep = StudioPalette.stageDeep
    private let boardBlueTop = StudioPalette.boardBlueTop
    private let boardBlueBottom = Color(red: 0.02, green: 0.05, blue: 0.68)
    private let gold = StudioPalette.gold
    private let emerald = Color(red: 0.09, green: 0.84, blue: 0.49)
    private let crimson = Color(red: 1.0, green: 0.28, blue: 0.34)

    public init(
        engine: GameEngine,
        tvManager: TVWindowManager? = nil,
        audioOutput: AudioOutputManager? = nil,
        interactivePlayerId: String? = nil,
        onSelectClue: ((Int, Int) -> Void)? = nil
    ) {
        self.engine = engine
        self.tvManager = tvManager
        self.audioOutput = audioOutput
        self.interactivePlayerId = interactivePlayerId
        self.onSelectClue = onSelectClue
    }

    public var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 640)
            let h = max(geo.size.height, 400)
            let scale = min(w / 1280.0, h / 720.0)
            let padH = max(24, w * 0.025)
            let padTop = max(18, h * 0.022)
            let padBottom = max(16, h * 0.020)
            let topBarHeight = max(44, h * 0.062)
            let podiumHeight = engine.players.count > 4 ? max(142, h * 0.235) : max(100, h * 0.15)
            let vGap = max(12, h * 0.016)
            let stageHeight = max(200, h - padTop - padBottom - topBarHeight - podiumHeight - vGap * 2)
            let stageWidth = max(400, w - padH * 2)

            ZStack {
                // Animated Primetime Studio Spotlights
                StudioBackdrop(animated: true)
                    .frame(width: w, height: h)

                VStack(spacing: vGap) {
                    topBar(scale: scale)
                        .frame(width: stageWidth, height: topBarHeight)

                    stageContent(width: stageWidth, height: stageHeight, scale: scale)
                        .frame(width: stageWidth, height: stageHeight)
                        .clipped()

                    podiumStrip(width: stageWidth, height: podiumHeight, scale: scale)
                        .frame(width: stageWidth, height: podiumHeight)
                }
                .padding(.horizontal, padH)
                .padding(.top, padTop)
                .padding(.bottom, padBottom)
                .frame(width: w, height: h)

                // Studio Edge Buzzer-Open Indicator Lights (authentic Jeopardy stage cue!)
                if engine.phase == .buzzersOpen && !engine.isPaused {
                    Rectangle()
                        .stroke(Color.white.opacity(0.95), lineWidth: max(12, 16 * scale))
                        .shadow(color: gold.opacity(0.9), radius: 24 * scale)
                        .frame(width: w, height: h)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                // Full-Stage Pause Shield (hides any active clue so contestants can't peek while paused!)
                if engine.isPaused {
                    ZStack {
                        Color(red: 0.015, green: 0.025, blue: 0.14).opacity(0.94)
                        VStack(spacing: 22 * scale) {
                            Image(systemName: "pause.circle.fill")
                                .font(.system(size: 86 * scale))
                                .foregroundStyle(gold)
                                .shadow(color: gold.opacity(0.45), radius: 18 * scale)
                            Text("GAME PAUSED")
                                .font(.system(size: 72 * scale, weight: .black, design: .rounded))
                                .tracking(6 * scale)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.85), radius: 10, y: 4)
                            Text("Stand by — we'll be right back!")
                                .font(.system(size: 28 * scale, weight: .semibold))
                                .foregroundStyle(gold.opacity(0.92))
                        }
                        .padding(48 * scale)
                    }
                    .frame(width: w, height: h)
                    .transition(.opacity)
                }

                // Auto-hiding hover AirPlay / Display / Audio bar so the host can control AirPlay
                // directly from the TV Stage window at any point mid-game without hunting for windows!
                if let tvManager {
                    VStack {
                        HStack {
                            Spacer()
                            TVStageAirPlayHoverBar(
                                engine: engine,
                                tvManager: tvManager,
                                audioOutput: audioOutput
                            )
                            .opacity(isHoveringStage ? 1.0 : 0.0)
                            .allowsHitTesting(isHoveringStage)
                            .animation(.easeInOut(duration: 0.18), value: isHoveringStage)
                        }
                        Spacer()
                    }
                    .padding(.top, max(12, 14 * scale))
                    .padding(.trailing, max(16, 18 * scale))
                }
            }
            .frame(width: w, height: h)
            .onHover { hovering in
                isHoveringStage = hovering
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(stageDeep)
        .animation(.easeInOut(duration: 0.20), value: engine.isPaused)
        .animation(.spring(response: 0.3, dampingFraction: 0.78), value: engine.highlightedClueIndex)
        .onChange(of: activeClueRevealKey) { oldKey, newKey in
            handleClueRevealKeyChange(oldKey: oldKey, newKey: newKey)
        }
        .onDisappear {
            clueTransitionCleanupTask?.cancel()
        }
    }

    private var activeClueRevealKey: String {
        guard let ctx = engine.activeClue else { return "" }
        switch engine.phase {
        case .dailyDoubleIntro, .dailyDoubleWager:
            return "dd-\(ctx.categoryIndex)-\(ctx.clueIndex)-\(ctx.clue.id)"
        case .clueReading, .reboundPause, .buzzersOpen, .playerAnswering, .judging, .clueResult:
            return "clue-\(ctx.categoryIndex)-\(ctx.clueIndex)-\(ctx.clue.id)"
        default:
            return ""
        }
    }

    private func handleClueRevealKeyChange(oldKey: String, newKey: String) {
        clueTransitionCleanupTask?.cancel()
        guard !newKey.isEmpty, let ctx = engine.activeClue else {
            isAnimatingClueEntrance = false
            transitioningFromDailyDouble = false
            clueRevealProgress = 1.0
            return
        }

        let fromDD = oldKey.hasPrefix("dd-") && newKey.hasPrefix("clue-")
        let style: ClueTransitionStyle = fromDD ? .flip3DHorizontal : ctx.resolvedTransitionStyle
        let anchor: UnitPoint = fromDD
            ? .center
            : ClueTransitionStyle.tileAnchor(
                categoryIndex: ctx.categoryIndex,
                clueIndex: ctx.clueIndex,
                columnCount: max(1, engine.currentCategories.count)
            )

        guard !reduceMotion else {
            clueRevealProgress = 1
            isAnimatingClueEntrance = false
            transitioningFromDailyDouble = false
            return
        }
        transitioningFromDailyDouble = fromDD
        activeTransitionStyle = style
        activeTransitionAnchor = anchor
        isAnimatingClueEntrance = true

        // Reset to 0 without animation, then smoothly drive our Jeopardy! broadcast transition to 1.0
        var resetTx = Transaction()
        resetTx.disablesAnimations = true
        withTransaction(resetTx) {
            clueRevealProgress = 0.0
        }

        let duration = style.animationDuration
        withAnimation(.timingCurve(0.20, 0.88, 0.26, 1.0, duration: duration)) {
            clueRevealProgress = 1.0
        }

        clueTransitionCleanupTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int((duration + 0.05) * 1000)))
            guard !Task.isCancelled else { return }
            isAnimatingClueEntrance = false
            transitioningFromDailyDouble = false
        }
    }

    // MARK: - Top Studio Bar

    private func topBar(scale: CGFloat) -> some View {
        HStack(spacing: 16 * scale) {
            HStack(spacing: 12 * scale) {
                Text(engine.round.displayTitle)
                    .font(.system(size: 30 * scale, weight: .black, design: .rounded))
                    .tracking(3.5 * scale)
                    .foregroundStyle(gold)
                    .shadow(color: .black.opacity(0.75), radius: 6, y: 3)

                if let t = engine.tournament {
                    Text("🏆 GAME \(t.currentGameNumber) OF \(t.totalGames)")
                        .font(.system(size: 16 * scale, weight: .black, design: .rounded))
                        .tracking(1.6 * scale)
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12 * scale)
                        .padding(.vertical, 5 * scale)
                        .background(StudioPalette.goldGradient, in: Capsule())
                }
            }

            Spacer(minLength: 12)

            if let banner = engine.hostBannerText, !banner.isEmpty {
                HStack(spacing: 8 * scale) {
                    if engine.isProcessingVoiceCommand {
                        Image(systemName: "waveform")
                            .foregroundStyle(emerald)
                            .symbolEffect(.pulse)
                    }
                    Text(banner)
                        .font(.system(size: 19 * scale, weight: .bold))
                        .foregroundStyle(Color(red: 1.0, green: 0.95, blue: 0.72))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20 * scale)
                .padding(.vertical, 6 * scale)
                .background(Color.black.opacity(0.38), in: Capsule())
            }

            Spacer(minLength: 12)
        }
    }

    // MARK: - Main Stage Router

    @ViewBuilder
    private func stageContent(width: CGFloat, height: CGFloat, scale: CGFloat) -> some View {
        if let end = engine.readyRoom?.countdownEndsAt {
            clueCardBackground.overlay {
                TimelineView(.periodic(from: .now, by: 0.2)) { context in
                    let remaining = max(1, Int(ceil(Double(end) / 1000 - context.date.timeIntervalSince1970)))
                    VStack(spacing: 18 * scale) {
                        Text("EVERYONE IS READY")
                            .font(.system(size: 35 * scale, weight: .black))
                            .foregroundStyle(gold)
                        Text("Starting in")
                            .font(.system(size: 59 * scale, weight: .heavy))
                            .foregroundStyle(.white)
                        Text("\(remaining)")
                            .font(.system(size: 128 * scale, weight: .black).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                }
            }
        } else {
        switch engine.phase {
        case .lobby:
            lobbyStage(width: width, height: height, scale: scale)
        case .roundIntro:
            roundIntroStage(scale: scale)
        case .board:
            boardGridStage(width: width, height: height)
        case .dailyDoubleIntro, .dailyDoubleWager:
            ZStack {
                if isAnimatingClueEntrance {
                    boardGridStage(width: width, height: height)
                        .allowsHitTesting(false)
                }
                dailyDoubleStage(scale: scale)
                    .modifier(
                        ClueTransitionRevealModifier(
                            style: activeTransitionStyle,
                            tileAnchor: activeTransitionAnchor,
                            progress: clueRevealProgress
                        )
                    )
            }
        case .clueReading, .reboundPause, .buzzersOpen, .playerAnswering, .judging, .clueResult:
            ZStack {
                if isAnimatingClueEntrance {
                    if transitioningFromDailyDouble {
                        dailyDoubleStage(scale: scale)
                            .allowsHitTesting(false)
                    } else {
                        boardGridStage(width: width, height: height)
                            .allowsHitTesting(false)
                    }
                }
                clueCardStage(scale: scale)
                    .modifier(
                        ClueTransitionRevealModifier(
                            style: activeTransitionStyle,
                            tileAnchor: activeTransitionAnchor,
                            progress: clueRevealProgress
                        )
                    )
            }
        case .finalCategoryWager, .finalClueAnswering, .finalReveal:
            finalPerilStage(scale: scale)
        case .gameOver:
            gameOverStage(scale: scale)
        }
        }
    }

    // MARK: - Lobby Stage

    private func lobbyStage(width: CGFloat, height: CGFloat, scale: CGFloat) -> some View {
        let qrSize = min(height * 0.52, width * 0.24)
        return ZStack {
            RoundedRectangle(cornerRadius: 22 * scale, style: .continuous)
                .fill(LinearGradient(colors: [boardBlueTop.opacity(0.82), boardBlueBottom.opacity(0.92)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(
                    RoundedRectangle(cornerRadius: 22 * scale, style: .continuous)
                        .stroke(gold.opacity(0.45), lineWidth: 2.5)
                )

            HStack(spacing: 48 * scale) {
                VStack(alignment: .leading, spacing: 18 * scale) {
                    Text("PERIL!")
                        .font(.system(size: 86 * scale, weight: .black, design: .rounded))
                        .tracking(7 * scale)
                        .foregroundStyle(StudioPalette.goldGradient)
                        .shadow(color: .black.opacity(0.75), radius: 14, y: 6)

                    HStack(spacing: 10 * scale) {
                        Text("HOSTED BY \(engine.settings.hostName.uppercased())")
                            .font(.system(size: 15 * scale, weight: .black, design: .rounded))
                            .tracking(2.2 * scale)
                            .foregroundStyle(gold)
                            .padding(.horizontal, 14 * scale)
                            .padding(.vertical, 5 * scale)
                            .background(Color.black.opacity(0.36), in: Capsule())
                            .overlay(Capsule().stroke(gold.opacity(0.55), lineWidth: 1.5))
                    }

                    Text(engine.selectedBoard.title)
                        .font(.system(size: 32 * scale, weight: .bold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(engine.selectedBoard.description)
                        .font(.system(size: 20 * scale))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)

                    Rectangle()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: 1.5)
                        .padding(.vertical, 4 * scale)

                    VStack(alignment: .leading, spacing: 11 * scale) {
                        Label("Scan the QR code to join from the couch on your phone", systemImage: "iphone.radiowaves.left.and.right")
                        Label("Pick categories & wagers by voice or tap", systemImage: "mic.fill")
                        Label("Buzz in and answer in the form of a question!", systemImage: "bell.badge.fill")
                    }
                    .font(.system(size: 21 * scale, weight: .semibold))
                    .foregroundStyle(Color(red: 0.85, green: 0.90, blue: 1.0))

                    Text(engine.joinURL)
                        .font(.system(size: 22 * scale, weight: .bold, design: .monospaced))
                        .foregroundStyle(gold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.top, 8 * scale)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 16 * scale) {
                    QRCodeView(urlString: engine.joinURL, size: qrSize)
                    Text("SCAN TO JOIN")
                        .font(.system(size: 24 * scale, weight: .black, design: .rounded))
                        .tracking(4 * scale)
                        .foregroundStyle(gold)
                    if let room = engine.readyRoom {
                        Text(room.humanPlayerCount == 0 ? "Waiting for players" :
                             "\(room.readyPlayerIds.count) of \(room.humanPlayerCount) ready")
                            .font(.system(size: 28 * scale, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("Tap Ready on your phone")
                            .font(.system(size: 24 * scale, weight: .semibold))
                            .foregroundStyle(.white)
                    } else {
                        Text("\(engine.players.count) players joined")
                            .font(.system(size: 25 * scale, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .padding(.horizontal, 48 * scale)
            .padding(.vertical, 36 * scale)
        }
        .frame(width: width, height: height)
    }

    // MARK: - Round Intro Stage

    private func roundIntroStage(scale: CGFloat) -> some View {
        let categories = engine.currentCategories
        let activeCat = (engine.roundIntroCategoryIndex >= 0 && engine.roundIntroCategoryIndex < categories.count)
            ? categories[engine.roundIntroCategoryIndex]
            : nil
        let spotlightPlayer = engine.introSpotlightPlayerId.flatMap { id in
            engine.players.first(where: { $0.id == id })
        }
        let spotlightIndex = spotlightPlayer.flatMap { sp in
            engine.players.firstIndex(where: { $0.id == sp.id })
        }
        let hasContestantBios = (engine.round == .single && (engine.phoneGroupPlay || engine.players.contains(where: { $0.hasOccupation })))

        return ZStack {
            clueCardBackground
            if engine.isWarmingUpShow {
                VStack(spacing: 24 * scale) {
                    Text("STANDBY FOR AIR")
                        .font(.system(size: 24 * scale, weight: .black, design: .rounded))
                        .tracking(4.5 * scale)
                        .foregroundStyle(gold)

                    Text("PREPARING STUDIO STAGE")
                        .font(.system(size: 56 * scale, weight: .black, design: .rounded))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.85), radius: 8, y: 4)

                    Text(engine.selectedBoard.title)
                        .font(.system(size: 26 * scale, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .multilineTextAlignment(.center)

                    VStack(spacing: 12 * scale) {
                        ProgressView(value: max(0.05, min(1.0, engine.warmUpProgress)))
                            .progressViewStyle(.linear)
                            .tint(gold)
                            .frame(width: min(560 * scale, 640))
                            .scaleEffect(y: 2.2, anchor: .center)

                        Text(engine.warmUpStatus.isEmpty ? "Warming up local AI & host voice…" : engine.warmUpStatus)
                            .font(.system(size: 22 * scale, weight: .semibold))
                            .foregroundStyle(gold.opacity(0.95))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 12 * scale)
                }
                .padding(.horizontal, 56 * scale)
                .transition(.opacity)
            } else if let sp = spotlightPlayer {
                let accent = Color(hex: sp.colorHex) ?? gold
                let slotLabel = (engine.players.count > 1 && spotlightIndex != nil)
                    ? "CONTESTANT \((spotlightIndex ?? 0) + 1) OF \(engine.players.count)"
                    : "MEET TONIGHT'S CONTESTANT"

                VStack(spacing: 22 * scale) {
                    Text(slotLabel)
                        .font(.system(size: 26 * scale, weight: .black, design: .rounded))
                        .tracking(4 * scale)
                        .foregroundStyle(gold)

                    VStack(spacing: 18 * scale) {
                        Capsule()
                            .fill(accent)
                            .frame(width: 140 * scale, height: 8 * scale)
                            .shadow(color: accent.opacity(0.95), radius: 12 * scale)

                        Text(sp.name.uppercased())
                            .font(.system(size: 76 * scale, weight: .black, design: .rounded))
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.55)
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.85), radius: 10, y: 5)

                        if let bio = sp.formattedOccupationPhrase {
                            Text(bio)
                                .font(.system(size: 36 * scale, weight: .semibold, design: .serif))
                                .italic()
                                .multilineTextAlignment(.center)
                                .foregroundStyle(gold)
                                .shadow(color: .black.opacity(0.85), radius: 6, y: 3)
                                .padding(.horizontal, 28 * scale)
                        }

                        if let sigImage = decodeSignatureImage(sp.signatureDataURL) {
                            Image(nsImage: sigImage)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 340 * scale, maxHeight: 74 * scale)
                                .padding(.top, 4 * scale)
                                .shadow(color: accent.opacity(0.65), radius: 8 * scale)
                        }
                    }
                    .padding(.horizontal, 56 * scale)
                    .padding(.vertical, 38 * scale)
                    .background(
                        LinearGradient(
                            colors: [accent.opacity(0.24), Color.black.opacity(0.45)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        in: RoundedRectangle(cornerRadius: 24 * scale, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 24 * scale, style: .continuous)
                            .stroke(accent.opacity(0.85), lineWidth: 3)
                    )
                    .shadow(color: accent.opacity(0.42), radius: 24 * scale)
                }
                .padding(.horizontal, 60 * scale)
                .id("spotlight-\(sp.id)")
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            } else {
                VStack(spacing: 24 * scale) {
                    Text(
                        activeCat != nil
                            ? (engine.round == .double ? "DOUBLE PERIL CATEGORIES" : "TONIGHT'S CATEGORIES")
                            : (hasContestantBios ? "THIS IS PERIL!" : (engine.round == .double ? "DOUBLE PERIL CATEGORIES" : "TONIGHT'S CATEGORIES"))
                    )
                        .font(.system(size: 28 * scale, weight: .black))
                        .tracking(3.5 * scale)
                        .foregroundStyle(gold)

                    Text(
                        activeCat?.title
                            ?? (hasContestantBios ? (engine.players.count == 1 ? "MEET TONIGHT'S CONTESTANT" : "MEET TONIGHT'S CONTESTANTS") : engine.round.displayTitle)
                    )
                        .font(.system(size: 72 * scale, weight: .black))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.55)
                        .foregroundStyle(activeCat == nil ? gold : .white)
                        .shadow(color: .black.opacity(0.85), radius: 8, y: 4)
                        .padding(.horizontal, 48 * scale)
                        .id(activeCat?.id ?? "intro")
                        .transition(.scale(scale: 0.92).combined(with: .opacity))

                    if let ruleNote = activeCat?.resolvedRuleNote {
                        Text(ruleNote)
                            .font(.system(size: 30 * scale, weight: .semibold, design: .serif))
                            .italic()
                            .multilineTextAlignment(.center)
                            .foregroundStyle(gold.opacity(0.95))
                            .shadow(color: .black.opacity(0.85), radius: 4, y: 2)
                            .padding(.horizontal, 80 * scale)
                            .transition(.opacity)
                    }
                }
            }
        }
    }

    // MARK: - Classic 6x5 Board Grid

    private func boardGridStage(width: CGFloat, height: CGFloat) -> some View {
        let cats = engine.currentCategories
        let cols = max(1, cats.count)
        let pad: CGFloat = 10
        let spacing: CGFloat = 8
        let cellWidth = max(40, (width - CGFloat(cols - 1) * spacing - pad * 2) / CGFloat(cols))
        let headerHeight = max(40, (height - pad * 2 - spacing * 5) * 0.21)
        let rowHeight = max(30, (height - pad * 2 - headerHeight - spacing * 5) / 5.0)

        return VStack(spacing: spacing) {
            // Category Headers
            HStack(spacing: spacing) {
                ForEach(Array(cats.enumerated()), id: \.element.id) { _, cat in
                    Text(cat.title)
                        .font(.system(size: min(28, max(14, cellWidth * 0.115)), weight: .black))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.55)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.9), radius: 2, x: 2, y: 2)
                        .padding(.horizontal, 8)
                        .frame(width: cellWidth, height: headerHeight)
                        .background(
                            LinearGradient(colors: [boardBlueTop, boardBlueBottom], startPoint: .top, endPoint: .bottom)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
            }

            // 5 Dollar Value Rows
            ForEach(0..<5, id: \.self) { row in
                HStack(spacing: spacing) {
                    ForEach(Array(cats.enumerated()), id: \.element.id) { col, cat in
                        if row < cat.clues.count {
                            let clue = cat.clues[row]
                            let isHighlighted = (engine.highlightedCategoryIndex == col && engine.highlightedClueIndex == row)
                            let canClick = !clue.isUsed
                                && !engine.isPaused
                                && onSelectClue != nil
                                && (interactivePlayerId == nil || engine.selectingPlayerId == interactivePlayerId)
                            if canClick, let onSelectClue {
                                Button {
                                    onSelectClue(col, row)
                                } label: {
                                    clueTileView(clue: clue, isHighlighted: isHighlighted, width: cellWidth, height: rowHeight)
                                }
                                .buttonStyle(.plain)
                                .help("Select \(cat.title) for $\(clue.value)")
                            } else {
                                clueTileView(clue: clue, isHighlighted: isHighlighted, width: cellWidth, height: rowHeight)
                            }
                        }
                    }
                }
            }
        }
        .padding(pad)
        .frame(width: width, height: height)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.20), lineWidth: 2))
    }

    @ViewBuilder
    private func clueTileView(clue: Clue, isHighlighted: Bool, width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            if clue.isUsed {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(red: 0.02, green: 0.03, blue: 0.30))
            } else {
                RoundedRectangle(cornerRadius: 5)
                    .fill(LinearGradient(colors: [boardBlueTop, boardBlueBottom], startPoint: .top, endPoint: .bottom))
                // Subtle CRT/LED top glass sheen
                RoundedRectangle(cornerRadius: 5)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.18), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                Text("$\(clue.value)")
                    .font(.system(size: min(64, max(24, height * 0.52)), weight: .black))
                    .foregroundStyle(StudioPalette.goldGradient)
                    .shadow(color: .black.opacity(0.9), radius: 2, x: 3, y: 3)
            }
        }
        .frame(width: width, height: height)
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(isHighlighted ? Color.white : Color.clear, lineWidth: 4)
        )
        .shadow(color: isHighlighted ? gold.opacity(0.95) : .clear, radius: 18)
        .scaleEffect(isHighlighted ? 1.05 : 1.0)
        .zIndex(isHighlighted ? 10 : 0)
    }

    // MARK: - Daily Double Splash

    private func dailyDoubleStage(scale: CGFloat) -> some View {
        let ddPlayer = engine.player(id: engine.activeClue?.dailyDoublePlayerId)
        return ZStack {
            RadialGradient(
                colors: [Color(red: 0.14, green: 0.22, blue: 1.0), Color(red: 0.03, green: 0.05, blue: 0.45)],
                center: .center,
                startRadius: 40 * scale,
                endRadius: 680 * scale
            )
            .clipShape(RoundedRectangle(cornerRadius: 20 * scale))

            DailyDoubleBurstView()
                .clipShape(RoundedRectangle(cornerRadius: 20 * scale))

            RoundedRectangle(cornerRadius: 20 * scale)
                .stroke(StudioPalette.goldGradient, lineWidth: 4.5)
                .shadow(color: gold.opacity(0.65), radius: 16 * scale)

            VStack(spacing: 24 * scale) {
                Text("DAILY DOUBLE!")
                    .font(.system(size: 92 * scale, weight: .black, design: .rounded))
                    .tracking(5 * scale)
                    .foregroundStyle(StudioPalette.goldGradient)
                    .shadow(color: .black.opacity(0.85), radius: 14, y: 6)

                if let cat = engine.activeClue?.categoryTitle {
                    Text(cat)
                        .font(.system(size: 36 * scale, weight: .black))
                        .foregroundStyle(.white)
                }

                if let p = ddPlayer {
                    let ddHint = (interactivePlayerId == p.id)
                        ? "\(p.name) — Speak or lock in your wager below (up to $\(engine.currentMaxDailyDoubleWager ?? 1000))"
                        : "\(p.name) — Speak or lock in your wager (up to $\(engine.currentMaxDailyDoubleWager ?? 1000))"
                    Text(ddHint)
                        .font(.system(size: 26 * scale, weight: .semibold))
                        .foregroundStyle(Color(red: 0.85, green: 0.90, blue: 1.0))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 48 * scale)
                }
            }
        }
    }

    // MARK: - Active Clue Stage

    private func clueCardStage(scale: CGFloat) -> some View {
        let ctx = engine.activeClue
        let buzzedPlayer = engine.player(id: ctx?.activeBuzzerPlayerId)
        let verdict = ctx?.lastJudgeResult?.verdict

        return ZStack {
            clueCardBackground

            VStack(spacing: 22 * scale) {
                HStack(spacing: 14 * scale) {
                    Text(ctx?.categoryTitle ?? "")
                        .font(.system(size: 26 * scale, weight: .black))
                        .tracking(1.8 * scale)
                        .foregroundStyle(gold)
                    Text("•")
                        .foregroundStyle(.white.opacity(0.6))
                    Text("$\(ctx?.effectiveWager ?? 0)")
                        .font(.system(size: 28 * scale, weight: .black))
                        .foregroundStyle(.white)
                    if ctx?.isDailyDouble == true {
                        Text("DAILY DOUBLE")
                            .font(.system(size: 15 * scale, weight: .black))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12 * scale)
                            .padding(.vertical, 4 * scale)
                            .background(gold, in: Capsule())
                    }
                }
                .shadow(color: .black.opacity(0.8), radius: 4, y: 2)

                Spacer(minLength: 8 * scale)

                if let ctx, ctx.resolvedMediaKind == .photo,
                   let filename = ctx.resolvedMediaFilename,
                   let img = NSImage(contentsOf: engine.clueMedia.fileURL(for: filename)) {
                    // Balanced widescreen side-by-side TV monitor layout: crisp & clear without crowding header/timer/captions
                    HStack(alignment: .center, spacing: 36 * scale) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 14 * scale))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14 * scale)
                                    .stroke(gold.opacity(0.9), lineWidth: 3.5 * scale)
                            )
                            .shadow(color: .black.opacity(0.75), radius: 18 * scale, y: 8 * scale)
                            .frame(maxWidth: 580 * scale, maxHeight: 360 * scale)
                            .layoutPriority(2)

                        VStack(spacing: 16 * scale) {
                            HStack(spacing: 8 * scale) {
                                Image(systemName: "photo.tv")
                                    .foregroundStyle(gold)
                                Text((ctx.clue.media?.caption ?? "LOOK AT THE MONITOR").uppercased())
                                    .font(.system(size: 17 * scale, weight: .black))
                                    .tracking(2.0 * scale)
                                    .foregroundStyle(gold)
                            }
                            .padding(.horizontal, 18 * scale)
                            .padding(.vertical, 6 * scale)
                            .background(Color.black.opacity(0.48), in: Capsule())
                            .overlay(Capsule().stroke(gold.opacity(0.75), lineWidth: 1.8))

                            Text(ctx.clue.prompt.uppercased())
                                .font(.custom(StudioTypography.clueFace, size: 34 * scale))
                                .minimumScaleFactor(0.45)
                                .multilineTextAlignment(.center)
                                .lineSpacing(6 * scale)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.9), radius: 3, x: 3, y: 3)
                        }
                        .frame(maxWidth: 760 * scale)
                        .layoutPriority(1)
                    }
                    .padding(.horizontal, 56 * scale)
                } else {
                    if let ctx, ctx.resolvedMediaKind == .audio {
                        HStack(spacing: 12 * scale) {
                            Image(systemName: ctx.isPlayingClueAudio ? "waveform.circle.fill" : "music.note")
                                .font(.system(size: 28 * scale, weight: .bold))
                                .foregroundStyle(ctx.isPlayingClueAudio ? emerald : gold)
                            Text(ctx.isPlayingClueAudio ? "PLAYING MUSICAL CLUE..." : (ctx.clue.media?.caption ?? "LISTEN TO THIS").uppercased())
                                .font(.system(size: 20 * scale, weight: .black))
                                .tracking(2.2 * scale)
                                .foregroundStyle(ctx.isPlayingClueAudio ? emerald : gold)
                        }
                        .padding(.horizontal, 28 * scale)
                        .padding(.vertical, 10 * scale)
                        .background(Color.black.opacity(0.5), in: Capsule())
                        .overlay(Capsule().stroke(ctx.isPlayingClueAudio ? emerald : gold, lineWidth: 2.2))
                        .shadow(color: (ctx.isPlayingClueAudio ? emerald : gold).opacity(0.4), radius: 14 * scale)
                    }

                    Text((ctx?.clue.prompt ?? "").uppercased())
                        .font(.custom(StudioTypography.clueFace, size: 48 * scale))
                        .minimumScaleFactor(0.45)
                        .multilineTextAlignment(.center)
                        .lineSpacing(7 * scale)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.9), radius: 3, x: 3, y: 3)
                        .padding(.horizontal, 68 * scale)
                }

                Spacer(minLength: 8 * scale)

                // Iconic symmetrical 9-segment Jeopardy timing lights during buzzersOpen / playerAnswering!
                if let deadline = ctx?.answerDeadlineEpochMs,
                   (engine.phase == .buzzersOpen || engine.phase == .playerAnswering) {
                    let totalMs = Double((engine.phase == .buzzersOpen ? engine.settings.buzzWindowSeconds : engine.settings.answerTimeSeconds) * 1000)
                    studioCountdownLights(deadlineEpochMs: deadline, totalDurationMs: totalMs, scale: scale)
                }

                VStack(spacing: 12 * scale) {
                    if engine.phase == .reboundPause {
                        HStack(spacing: 10 * scale) {
                            Image(systemName: "bolt.fill")
                                .foregroundStyle(gold)
                            Text("REBOUND COMING UP — GET READY!")
                                .font(.system(size: 24 * scale, weight: .black))
                                .foregroundStyle(gold)
                        }
                        .padding(.horizontal, 24 * scale)
                        .padding(.vertical, 10 * scale)
                        .background(Color.black.opacity(0.5), in: Capsule())
                        .overlay(Capsule().stroke(gold, lineWidth: 2))
                    } else if engine.phase == .playerAnswering, let bp = buzzedPlayer {
                        let micIsReady = ctx?.micReady ?? true
                        VStack(spacing: 10 * scale) {
                            if !micIsReady {
                                HStack(spacing: 12 * scale) {
                                    Image(systemName: "bell.fill")
                                        .font(.system(size: 22 * scale, weight: .bold))
                                        .foregroundStyle(gold)
                                    Text("\(bp.name.uppercased()) BUZZED IN!")
                                        .font(.system(size: 24 * scale, weight: .black))
                                        .tracking(1.6 * scale)
                                        .foregroundStyle(gold)
                                }
                                .padding(.horizontal, 28 * scale)
                                .padding(.vertical, 10 * scale)
                                .background(Color.black.opacity(0.55), in: Capsule())
                                .overlay(Capsule().stroke(gold, lineWidth: 2.5))
                                .shadow(color: gold.opacity(0.45), radius: 14 * scale)
                            } else {
                                TimelineView(.animation(minimumInterval: 0.1)) { timeline in
                                    let now = timeline.date.timeIntervalSince1970
                                    let pickingUpAudio = now * 1000 < Double(engine.micActivityUntilEpochMs ?? 0)
                                    let height = 24 * scale
                                    HStack(spacing: 12 * scale) {
                                        Image(systemName: "mic.fill")
                                            .font(.system(size: 20 * scale, weight: .bold))
                                            .foregroundStyle(pickingUpAudio ? emerald : .white)
                                        Text("\(bp.name.uppercased()) IS ANSWERING")
                                            .font(.system(size: 23 * scale, weight: .black))
                                            .foregroundStyle(.white)
                                        HStack(spacing: 4 * scale) {
                                            ForEach(0..<5, id: \.self) { index in
                                                let pulse = abs(sin(now * 17 + Double(index) * 1.3))
                                                Capsule()
                                                    .fill(pickingUpAudio ? emerald : .white.opacity(0.35))
                                                    .frame(width: 4 * scale, height: (pickingUpAudio ? 6 + 18 * pulse : 5) * scale)
                                            }
                                        }
                                        .frame(height: height)
                                        .accessibilityLabel(pickingUpAudio ? "Microphone picking up sound" : "Waiting for sound")
                                    }
                                    .padding(.horizontal, 26 * scale)
                                    .padding(.vertical, 10 * scale)
                                    .background(Color.black.opacity(0.55), in: Capsule())
                                    .overlay(Capsule().stroke(pickingUpAudio ? emerald : .white.opacity(0.5), lineWidth: 2.5))
                                }
                            }
                        }
                    } else if engine.phase == .judging {
                        VStack(spacing: 12 * scale) {
                            TimelineView(.animation(minimumInterval: 0.14)) { tl in
                                let t = tl.date.timeIntervalSinceReferenceDate
                                HStack(spacing: 12 * scale) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 24 * scale, weight: .bold))
                                        .foregroundStyle(gold)
                                    Text(buzzedPlayer.map { "JUDGING \($0.name.uppercased())'S RESPONSE" } ?? "JUDGES ARE CHECKING")
                                        .font(.system(size: 23 * scale, weight: .black))
                                        .tracking(1.6 * scale)
                                        .foregroundStyle(gold)
                                    HStack(spacing: 5 * scale) {
                                        ForEach(0..<3, id: \.self) { idx in
                                            let pulse = 0.35 + 0.65 * abs(sin(t * 4.5 + Double(idx) * 1.0))
                                            Circle()
                                                .fill(StudioPalette.cyanGlow)
                                                .frame(width: 9 * scale, height: 9 * scale)
                                                .opacity(pulse)
                                                .scaleEffect(0.8 + 0.35 * pulse)
                                        }
                                    }
                                }
                                .padding(.horizontal, 28 * scale)
                                .padding(.vertical, 11 * scale)
                                .background(Color.black.opacity(0.58), in: Capsule())
                                .overlay(Capsule().stroke(gold, lineWidth: 2.5))
                                .shadow(color: gold.opacity(0.42), radius: 16 * scale)
                            }

                            if let transcript = ctx?.liveTranscript, !transcript.isEmpty {
                                Text("\"\(transcript)\"")
                                    .font(.system(size: 28 * scale, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 30 * scale)
                                    .padding(.vertical, 12 * scale)
                                    .background(Color.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 14 * scale))
                                    .overlay(RoundedRectangle(cornerRadius: 14 * scale).stroke(StudioPalette.cyanGlow.opacity(0.85), lineWidth: 2.5))
                            }
                        }
                    } else if let transcript = ctx?.liveTranscript, !transcript.isEmpty {
                        let accent: Color = (verdict == .correct || verdict == .phrasingWarning) ? emerald : (verdict == .incorrect ? crimson : gold)
                        Text("\"\(transcript)\"")
                            .font(.system(size: 28 * scale, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 30 * scale)
                            .padding(.vertical, 12 * scale)
                            .background(Color.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 14 * scale))
                            .overlay(RoundedRectangle(cornerRadius: 14 * scale).stroke(accent, lineWidth: 3))
                    }

                    if engine.phase == .clueResult, let ans = ctx?.clue.answer {
                        Text("What is \(ans)?")
                            .font(.system(size: 38 * scale, weight: .black))
                            .foregroundStyle(gold)
                            .shadow(color: .black.opacity(0.9), radius: 4, y: 2)
                    }
                }
                .padding(.bottom, 12 * scale)
            }
            .padding(.vertical, 28 * scale)
        }
    }

    // MARK: - Final Peril Stage

    private func finalPerilStage(scale: CGFloat) -> some View {
        let fc = engine.finalContext
        return ZStack {
            clueCardBackground
            VStack(spacing: 24 * scale) {
                Text("FINAL PERIL — \(fc?.category ?? "")")
                    .font(.system(size: 30 * scale, weight: .black))
                    .tracking(2.5 * scale)
                    .foregroundStyle(gold)

                Spacer()

                if engine.phase == .finalCategoryWager {
                    Text(engine.finalWagersWaitingForReviews ? "WAGERS OPEN AFTER REVIEW" : "LOCK IN YOUR WAGERS")
                        .font(.system(size: 56 * scale, weight: .black))
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.65)
                        .lineLimit(1)
                    HStack(spacing: 16 * scale) {
                        ForEach(engine.players) { p in
                            let locked = fc?.submissions[p.id]?.wager != nil
                            Label(p.name, systemImage: locked ? "checkmark.circle.fill" : "clock")
                                .font(.system(size: 22 * scale, weight: .bold))
                                .foregroundStyle(locked ? emerald : .white.opacity(0.7))
                                .padding(.horizontal, 18 * scale)
                                .padding(.vertical, 8 * scale)
                                .background(Color.black.opacity(0.35), in: Capsule())
                        }
                    }
                } else if engine.phase == .finalClueAnswering {
                    Text((fc?.prompt ?? "").uppercased())
                        .font(.custom(StudioTypography.clueFace, size: 44 * scale))
                        .minimumScaleFactor(0.5)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.85), radius: 3, x: 3, y: 3)
                        .padding(.horizontal, 68 * scale)

                    if let deadline = fc?.answerDeadlineEpochMs {
                        studioCountdownLights(
                            deadlineEpochMs: deadline,
                            totalDurationMs: Double(engine.settings.finalPerilSeconds * 1000),
                            scale: scale
                        )
                    }

                    HStack(spacing: 16 * scale) {
                        ForEach(engine.players) { p in
                            let done = fc?.submissions[p.id]?.responseText != nil
                            Label(p.name, systemImage: done ? "checkmark.circle.fill" : "pencil")
                                .font(.system(size: 20 * scale, weight: .bold))
                                .foregroundStyle(done ? emerald : .white.opacity(0.7))
                                .padding(.horizontal, 16 * scale)
                                .padding(.vertical, 6 * scale)
                                .background(Color.black.opacity(0.35), in: Capsule())
                        }
                    }
                } else if engine.phase == .finalReveal {
                    if let fc, fc.isAnswerRevealed {
                        Text("Correct Response: What is \(fc.answer)?")
                            .font(.system(size: 32 * scale, weight: .black))
                            .foregroundStyle(gold)
                            .shadow(color: .black.opacity(0.85), radius: 4, y: 2)
                    } else if let prompt = fc?.prompt, !prompt.isEmpty {
                        Text(prompt.uppercased())
                            .font(.custom(StudioTypography.clueFace, size: 28 * scale))
                            .minimumScaleFactor(0.6)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 72 * scale)
                    }

                    if let fc, fc.currentRevealIndex >= 0, fc.currentRevealIndex < fc.eligiblePlayerIds.count {
                        let pid = fc.eligiblePlayerIds[fc.currentRevealIndex]
                        let pName = engine.player(id: pid)?.name ?? "Contestant"
                        let sub = fc.submissions[pid]
                        let isRight = sub?.judgeResult?.verdict == .correct || sub?.judgeResult?.verdict == .phrasingWarning
                        let wagerRevealed = sub?.isWagerRevealed ?? false
                        let wager = sub?.wager ?? 0
                        let currentScore = engine.player(id: pid)?.score ?? 0
                        VStack(spacing: 16 * scale) {
                            HStack(spacing: 12 * scale) {
                                Text(pName)
                                    .font(.system(size: 40 * scale, weight: .black))
                                    .foregroundStyle(.white)
                                Text(isRight ? "CORRECT" : "INCORRECT")
                                    .font(.system(size: 18 * scale, weight: .black))
                                    .tracking(1.5 * scale)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14 * scale)
                                    .padding(.vertical, 6 * scale)
                                    .background((isRight ? emerald : crimson).opacity(0.9), in: Capsule())
                            }
                            Text("\"\(sub?.responseText?.isEmpty == false ? sub!.responseText! : "(No response)")\"")
                                .font(.custom(StudioTypography.clueFace, size: 36 * scale))
                                .foregroundStyle(isRight ? emerald : crimson)
                                .multilineTextAlignment(.center)
                            if wagerRevealed {
                                HStack(spacing: 24 * scale) {
                                    Text(wager == 0 ? "$0" : "\(isRight ? "+" : "-")$\(wager)")
                                        .font(.system(size: 32 * scale, weight: .black))
                                        .foregroundStyle(wager == 0 ? gold : (isRight ? emerald : crimson))
                                    Text("Total: \(currentScore < 0 ? "-$" : "$")\(abs(currentScore))")
                                        .font(.system(size: 32 * scale, weight: .bold))
                                        .foregroundStyle(gold)
                                }
                                .transition(.scale.combined(with: .opacity))
                            } else {
                                HStack(spacing: 14 * scale) {
                                    Text("WAGER:")
                                        .font(.system(size: 24 * scale, weight: .black))
                                        .tracking(2 * scale)
                                        .foregroundStyle(gold.opacity(0.85))
                                    Text("• • • •")
                                        .font(.system(size: 26 * scale, weight: .black))
                                        .foregroundStyle(gold)
                                        .padding(.horizontal, 18 * scale)
                                        .padding(.vertical, 6 * scale)
                                        .background(gold.opacity(0.16), in: RoundedRectangle(cornerRadius: 10 * scale))
                                        .overlay(RoundedRectangle(cornerRadius: 10 * scale).stroke(gold.opacity(0.5), lineWidth: 1.5))
                                }
                                .transition(.opacity)
                            }
                        }
                        .animation(.spring(response: 0.38, dampingFraction: 0.8), value: wagerRevealed)
                        .padding(32 * scale)
                        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 18 * scale))
                        .overlay(RoundedRectangle(cornerRadius: 18 * scale).stroke(isRight ? emerald : crimson, lineWidth: 3))
                    } else {
                        Text("PENS DOWN — REVEALING RESPONSES...")
                            .font(.system(size: 34 * scale, weight: .black))
                            .tracking(2 * scale)
                            .foregroundStyle(gold)
                    }
                }

                Spacer()
            }
            .padding(32 * scale)
        }
    }

    // MARK: - Game Over Winner Stage

    private func gameOverStage(scale: CGFloat) -> some View {
        let tournament = engine.tournament
        let ranked = engine.players.sorted { a, b in
            if let t = tournament {
                return t.priorTotal(for: a.id) > t.priorTotal(for: b.id)
            }
            return a.score > b.score
        }
        let winner = ranked.first
        let headline: String
        if engine.hasSubmittedRulingReviews {
            headline = "SCORES UNDER REVIEW"
        } else if let t = tournament {
            let seriesPrefix = t.seriesTitle.map { "\($0.uppercased()) • " } ?? ""
            headline = t.isComplete
                ? "\(seriesPrefix)CHAMPION OF CHAMPIONS • \(t.totalGames)-GAME TOTAL"
                : "\(seriesPrefix)GAME \(t.currentGameNumber) OF \(t.totalGames) COMPLETE • TOURNAMENT LEADER"
        } else {
            headline = "TONIGHT'S PERIL CHAMPION"
        }

        return ZStack {
            clueCardBackground
            DailyDoubleBurstView()
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            StudioConfettiView(count: 85)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

            VStack(spacing: 18 * scale) {
                Image(systemName: "trophy.fill")
                    .font(.system(size: 58 * scale))
                    .foregroundStyle(StudioPalette.goldGradient)
                    .shadow(color: gold.opacity(0.6), radius: 14)

                Text(headline)
                    .font(.system(size: 26 * scale, weight: .black))
                    .tracking(2.8 * scale)
                    .foregroundStyle(gold)
                    .multilineTextAlignment(.center)

                if let winner, !engine.hasSubmittedRulingReviews {
                    let topScore = tournament.map { $0.priorTotal(for: winner.id) } ?? winner.score
                    Text(winner.name)
                        .font(.system(size: 72 * scale, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.8), radius: 10, y: 5)
                    Text(formatMoney(topScore))
                        .font(.system(size: 52 * scale, weight: .black, design: .monospaced))
                        .foregroundStyle(gold)
                }

                HStack(spacing: 18 * scale) {
                    ForEach(Array(ranked.enumerated()), id: \.element.id) { idx, p in
                        let pAccent = Color(hex: p.colorHex) ?? gold
                        let displayScore = tournament.map { $0.priorTotal(for: p.id) } ?? p.score
                        let gameBreakdown = tournament.map { t -> String in
                            let scores = t.gameScoresByPlayerId[p.id] ?? []
                            return scores.enumerated().map { "G\($0.offset + 1): \(formatMoney($0.element))" }.joined(separator: " • ")
                        }
                        VStack(spacing: 6 * scale) {
                            Text("#\(idx + 1) \(p.name)")
                                .font(.system(size: 22 * scale, weight: .bold))
                            Text(formatMoney(displayScore))
                                .font(.system(size: 26 * scale, weight: .black, design: .monospaced))
                                .foregroundStyle(displayScore < 0 ? crimson : gold)
                            if let bd = gameBreakdown, !bd.isEmpty {
                                Text(bd)
                                    .font(.system(size: 13 * scale, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Color.white.opacity(0.9))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Text("\(p.stats.correctCount) right • \(p.stats.incorrectCount) wrong")
                                .font(.system(size: 13 * scale))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .padding(16 * scale)
                        .background(
                            LinearGradient(
                                colors: [pAccent.opacity(0.32), Color.black.opacity(0.45)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            in: RoundedRectangle(cornerRadius: 14 * scale)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14 * scale)
                                .stroke(pAccent, lineWidth: 2.5)
                        )
                        .shadow(color: pAccent.opacity(0.38), radius: 12 * scale)
                    }
                }
            }
            .padding(32 * scale)
        }
    }

    // MARK: - Player Lecterns / Podium Strip

    private func podiumStrip(width: CGFloat, height: CGFloat, scale: CGFloat) -> some View {
        let players = engine.players
        let columns = min(4, max(1, players.count))
        let rowCount = max(1, (players.count + columns - 1) / columns)
        let spacing = 10 * scale
        let rowHeight = (height - CGFloat(rowCount - 1) * spacing) / CGFloat(rowCount)
        return VStack(spacing: spacing) {
            if players.isEmpty {
                Text("Scan the QR code to join")
                    .font(.system(size: 24 * scale, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
            } else {
                ForEach(0..<rowCount, id: \.self) { row in
                    HStack(spacing: spacing) {
                        ForEach(Array(players.dropFirst(row * columns).prefix(columns))) { player in
                            podiumCard(player, height: rowHeight, scale: scale)
                        }
                    }
                }
            }
        }
        .frame(width: width, height: height)
    }

    private func podiumCard(_ player: Player, height: CGFloat, scale: CGFloat) -> some View {
        let disconnected = !player.isAI && !player.isConnected
        let picking = engine.phase == .board && engine.selectingPlayerId == player.id && !disconnected
        let buzzWon = engine.activeClue?.activeBuzzerPlayerId == player.id
            && (engine.phase == .playerAnswering || engine.phase == .judging)
        let accent = Color(hex: player.colorHex) ?? gold
        let delta = engine.activeClue?.lastAnsweredPlayerId == player.id
            && (engine.phase == .clueResult || engine.phase == .reboundPause)
            ? engine.activeClue?.lastAwardedDelta : nil

        return VStack(spacing: 0) {
            Rectangle().fill(accent).frame(height: 5 * scale)
            HStack(spacing: 11 * scale) {
                VStack(alignment: .leading, spacing: 2 * scale) {
                    Text(player.name)
                        .font(.system(size: 23 * scale, weight: .heavy))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    if let streak = engine.streakByPlayerId[player.id], streak >= 3 {
                        Text("\(streak) in a row")
                            .font(.system(size: 19 * scale, weight: .heavy).monospacedDigit())
                            .foregroundStyle(gold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    if disconnected {
                        Label("Disconnected", systemImage: "wifi.slash")
                            .font(.system(size: 18 * scale, weight: .heavy))
                            .foregroundStyle(StudioPalette.softText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else if buzzWon {
                        Label("Buzz won", systemImage: "ellipsis")
                            .font(.system(size: 18 * scale, weight: .heavy))
                    } else if let room = engine.readyRoom, !player.isAI {
                        Text(room.readyPlayerIds.contains(player.id) ? "Ready" : "Getting ready")
                            .font(.system(size: 18 * scale, weight: .semibold))
                            .foregroundStyle(StudioPalette.softText)
                    } else if picking {
                        Text("Picks next")
                            .font(.system(size: 18 * scale, weight: .semibold))
                            .foregroundStyle(gold)
                    }
                }
                if let sigImage = decodeSignatureImage(player.signatureDataURL) {
                    Image(nsImage: sigImage)
                        .resizable()
                        .scaledToFit()
                        .frame(minWidth: 30 * scale, maxWidth: 116 * scale, maxHeight: 58 * scale)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2 * scale) {
                    Text(formatMoney(player.score))
                        .font(.system(size: 30 * scale, weight: .black).monospacedDigit())
                        .foregroundStyle(player.score < 0 ? crimson : gold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if let delta, delta != 0 {
                        Text((delta > 0 ? "+" : "") + formatMoney(delta))
                            .font(.system(size: 19 * scale, weight: .heavy).monospacedDigit())
                            .foregroundStyle(delta > 0 ? emerald : crimson)
                    } else if engine.tournament != nil {
                        Text("Total \(formatMoney(engine.tournamentCumulativeScore(for: player.id)))")
                            .font(.system(size: 17 * scale, weight: .semibold).monospacedDigit())
                            .foregroundStyle(StudioPalette.softText)
                    }
                }
            }
            .padding(.horizontal, 13 * scale)
            .frame(maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(StudioPalette.panelBgElevated, in: RoundedRectangle(cornerRadius: 10 * scale))
        .clipShape(RoundedRectangle(cornerRadius: 10 * scale))
        .overlay {
            if buzzWon {
                RoundedRectangle(cornerRadius: 10 * scale)
                    .strokeBorder(.white, lineWidth: 3 * scale)
                RoundedRectangle(cornerRadius: 7 * scale)
                    .strokeBorder(.white, lineWidth: 1.5 * scale)
                    .padding(5 * scale)
            } else if picking {
                let frame = RoundedRectangle(cornerRadius: 10 * scale)
                frame.strokeBorder(gold.opacity(0.7), lineWidth: 2 * scale)
                if !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                        let turn = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.4) / 3.4
                        frame.strokeBorder(
                            AngularGradient(colors: [.clear, .clear, gold, .white, gold, .clear],
                                            center: .center, angle: .degrees(turn * 360)),
                            lineWidth: 3 * scale
                        )
                    }
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
            }
        }
    }

    /// Iconic symmetrical 9-segment Jeopardy podium countdown lights (extinguish inward from both ends!).
    private func studioCountdownLights(deadlineEpochMs: Int64, totalDurationMs: Double, scale: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let nowMs = timeline.date.timeIntervalSince1970 * 1000.0
            let remaining = max(0, Double(deadlineEpochMs) - nowMs)
            let fraction = min(1.0, max(0.0, remaining / max(500.0, totalDurationMs)))
            let litHalfSteps = Int(ceil(fraction * 5.0)) // 0...5

            HStack(spacing: 8 * scale) {
                ForEach(0..<9, id: \.self) { idx in
                    let distFromCenter = abs(idx - 4)
                    let isLit = (5 - distFromCenter) <= litHalfSteps && litHalfSteps > 0
                    let segColor: Color = fraction < 0.28 ? crimson : (fraction < 0.55 ? Color.orange : gold)

                    RoundedRectangle(cornerRadius: 4 * scale)
                        .fill(isLit ? segColor : Color.white.opacity(0.12))
                        .frame(width: 44 * scale, height: 14 * scale)
                        .shadow(color: isLit ? segColor.opacity(0.85) : .clear, radius: 8 * scale)
                }
            }
            .padding(.horizontal, 16 * scale)
            .padding(.vertical, 8 * scale)
            .background(Color.black.opacity(0.35), in: Capsule())
        }
    }

    private var clueCardBackground: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(RadialGradient(colors: [boardBlueTop, boardBlueBottom], center: .center, startRadius: 60, endRadius: 900))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.22), lineWidth: 2.5))
    }

    private func formatMoney(_ value: Int) -> String {
        let absStr = NumberFormatter.localizedString(from: NSNumber(value: abs(value)), number: .decimal)
        return value < 0 ? "-$\(absStr)" : "$\(absStr)"
    }

    private func decodeSignatureImage(_ dataURL: String?) -> NSImage? {
        guard let dataURL,
              let comma = dataURL.firstIndex(of: ",") else { return nil }
        let b64 = String(dataURL[dataURL.index(after: comma)...])
        guard let data = Data(base64Encoded: b64) else { return nil }
        return NSImage(data: data)
    }
}

/// Floating, auto-hiding AirPlay Display & Audio control bar on the TV Stage window.
/// Hidden during normal gameplay so the TV stays 100% pure broadcast, and fades in on hover.
private struct TVStageAirPlayHoverBar: View {
    @ObservedObject var engine: GameEngine
    @ObservedObject var tvManager: TVWindowManager
    var audioOutput: AudioOutputManager?

    private let gold = Color(red: 1.0, green: 0.80, blue: 0.0)
    private let emerald = Color(red: 0.09, green: 0.84, blue: 0.49)

    var body: some View {
        HStack(spacing: 8) {
            // AirPlay / Display Picker
            Menu {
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
                               let audioOutput,
                               let matchingAudio = audioOutput.matchingAudioDevice(forScreenName: screen.shortName),
                               matchingAudio.id != audioOutput.defaultOutputDeviceID {
                                _ = audioOutput.selectOutputDevice(matchingAudio.id)
                            }
                        } label: {
                            Label(
                                isActiveHere ? "✓ \(screen.name)" : screen.name,
                                systemImage: screen.isMain ? "laptopcomputer" : "airplayvideo"
                            )
                        }
                    }
                }

                Divider()

                Button {
                    tvManager.openWindowedOnMainScreen(engine: engine)
                } label: {
                    Label("Windowed on Mac", systemImage: "macwindow")
                }

                Button {
                    TVWindowManager.openDisplaysSettings()
                } label: {
                    Label("Connect Apple TV / AirPlay Display…", systemImage: "airplayvideo")
                }

                Button {
                    tvManager.refreshScreens()
                    audioOutput?.refreshDevices()
                } label: {
                    Label("Refresh Displays", systemImage: "arrow.clockwise")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "airplayvideo")
                    Text(tvManager.activeScreenName ?? "AirPlay TV")
                        .lineLimit(1)
                }
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(gold)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.10), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // AirPlay / Audio Output Picker
            if let audioOutput {
                TVStageAudioMenu(audioOutput: audioOutput)
            }

            if engine.canPause {
                Button {
                    engine.togglePause()
                } label: {
                    Image(systemName: engine.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(engine.isPaused ? emerald : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(engine.isPaused ? "Resume Game" : "Pause Game")
            }

            Button {
                tvManager.focusHostConsole()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                    Text("Host")
                }
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Bring the Host Console window to front")

            Button {
                tvManager.closeTVWindow()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .black))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(7)
                    .background(Color.red.opacity(0.35), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Close TV Window (Esc)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.55), in: Capsule())
        .overlay(Capsule().stroke(gold.opacity(0.5), lineWidth: 1.2))
        .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
    }
}

private struct TVStageAudioMenu: View {
    @ObservedObject var audioOutput: AudioOutputManager
    private let emerald = Color(red: 0.09, green: 0.84, blue: 0.49)

    var body: some View {
        Menu {
            Section("Audio Output") {
                ForEach(audioOutput.outputDevices) { device in
                    let isCurrent = device.id == audioOutput.defaultOutputDeviceID
                    Button {
                        _ = audioOutput.selectOutputDevice(device.id)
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
                Text(audioOutput.isRoutingToAirPlay ? "AirPlay Audio" : "Audio")
            }
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .foregroundStyle(audioOutput.isRoutingExternally ? emerald : .white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.10), in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

public extension Color {
    init?(hex: String) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else { return nil }
        self.init(
            red: Double((val >> 16) & 0xFF) / 255.0,
            green: Double((val >> 8) & 0xFF) / 255.0,
            blue: Double(val & 0xFF) / 255.0
        )
    }
}
