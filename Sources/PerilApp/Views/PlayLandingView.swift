import SwiftUI

/// The default game setup surface. The game and board store remain owned by the host console.
struct PlayLandingView: View {
    enum Page { case play, boards, television, studio }

    private struct SavedGameToDiscard {
        let slotId: String?
        let title: String
    }

    @ObservedObject var engine: GameEngine
    @ObservedObject var boardStore: BoardStore
    @Binding var page: Page
    @Binding var games: Int
    let startOnMac: () -> Void
    let prepareTV: () -> Void
    let startNow: () -> Void
    let resume: (String?, Bool) -> Void
    let openSettings: () -> Void
    let openHostTools: () -> Void
    let openTrivia: () -> Void
    let importBoards: () -> Void
    let createBoard: () -> Void
    let copyInvite: () -> Void
    let openDisplaySettings: () -> Void
    @State private var savedGameToDiscard: SavedGameToDiscard?

    private let ink = StudioPalette.stageDeep
    private let cobalt = StudioPalette.boardBlueTop
    private let muted = StudioPalette.workspaceMuted
    private let border = StudioPalette.workspaceBorder
    private let surface = StudioPalette.workspacePanel

    var body: some View {
        VStack(spacing: 0) {
            navigation
            if page == .studio {
                HostStudioView(settings: engine.settings, hostAudio: engine.hostAudio, engine: engine)
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 21) {
                    switch page {
                    case .play:
                        play
                    case .boards:
                        boards
                    case .television:
                        television
                    case .studio:
                        EmptyView()
                    }
                }
                .frame(maxWidth: 1280, alignment: .leading)
                .padding(.horizontal, 38)
                .padding(.vertical, 27)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            }
        }
        .background(StudioPalette.workspace)
        .foregroundStyle(StudioPalette.workspaceText)
        .environment(\.colorScheme, .dark)
        .alert("Discard saved game?", isPresented: Binding(
            get: { savedGameToDiscard != nil },
            set: { if !$0 { savedGameToDiscard = nil } }
        ), presenting: savedGameToDiscard) { target in
            Button("Discard", role: .destructive) {
                if let id = target.slotId { engine.deleteSavedGameSlot(id: id) }
                else { engine.discardSavedSession() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Discard “\(target.title)” and its saved progress?")
        }
    }

    private var navigation: some View {
        HStack(spacing: 24) {
            Text("PERIL!")
                .font(.system(size: 25, weight: .black))
                .tracking(-0.8)
                .foregroundStyle(StudioPalette.gold)
                .accessibilityLabel("Peril")
            navButton("Play", selected: page == .play || page == .television) { page = engine.readyRoom == nil ? .play : .television }
            navButton("Boards", selected: page == .boards) { page = .boards }
            navButton("Host Studio", selected: page == .studio) { page = .studio }
            Spacer()
            navButton("Host tools", action: openHostTools)
            navButton("Settings", action: openSettings)
        }
        .padding(.horizontal, 38)
        .frame(height: 58)
        .background(ink)
        .overlay(alignment: .bottom) { Rectangle().fill(StudioPalette.gold).frame(height: 2) }
    }

    private func navButton(_ title: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: selected ? .bold : .semibold))
                .foregroundStyle(selected ? StudioPalette.gold : .white)
                .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
    }

    private var play: some View {
        Group {
            heading("How would you like to play?", detail: "Choose where to play. You’ll pick the board and players in setup.")
            HStack(alignment: .top, spacing: 16) {
                card {
                    Text("Play on this Mac").font(.title2.bold())
                    Text("Use the keyboard and mic. Play solo or add computer opponents.").foregroundStyle(muted)
                    action("Set up on Mac", primary: true, startOnMac)
                }
                card {
                    Text("Play on TV").font(.title2.bold())
                    Text("Put the board on your TV. Friends join and get ready on their phones.").foregroundStyle(muted)
                    action("Set up on TV", prepareTV)
                }
            }
            if engine.resumableSession != nil || !engine.savedGameSlots.isEmpty {
                Divider()
                Text("Saved games").font(.title2.bold())
                if let saved = engine.resumableSession {
                    card {
                        Text(saved.board.title).font(.headline)
                        Text(saved.shortSummary).font(.subheadline).foregroundStyle(muted)
                        HStack {
                            action("Resume on Mac", primary: true) { resume(nil, false) }
                            action("Resume on TV") { resume(nil, true) }
                            action("Discard") { savedGameToDiscard = SavedGameToDiscard(slotId: nil, title: saved.board.title) }
                        }
                    }
                }
                ForEach(engine.savedGameSlots) { slot in
                    card {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(slot.name).font(.headline)
                                Text(slot.summary).font(.subheadline).foregroundStyle(muted)
                            }
                            Spacer()
                            action("Resume on Mac") { resume(slot.id, false) }
                            action("Resume on TV") { resume(slot.id, true) }
                            action("Discard") { savedGameToDiscard = SavedGameToDiscard(slotId: slot.id, title: slot.name) }
                                .accessibilityLabel("Discard \(slot.name)")
                        }
                    }
                }
            }
        }
    }

    private var television: some View {
        Group {
            action("Back to Play") { page = .play }
            heading("Set up your game", detail: "Players can join while you choose a board and display.")
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    card {
                        HStack {
                            Text("Players").font(.title2.bold())
                            if let room = engine.readyRoom {
                                Text(room.humanPlayerCount == 0 ? "Waiting for players" :
                                     "\(room.readyPlayerIds.count) of \(room.humanPlayerCount) ready")
                                    .font(.subheadline.bold()).foregroundStyle(StudioPalette.emerald.opacity(0.9))
                            }
                        }
                        if engine.players.isEmpty { Text("Waiting for players to scan the QR code.").foregroundStyle(muted) }
                        ForEach(engine.players) { player in
                            HStack(spacing: 10) {
                                Circle().fill(Color(hex: player.colorHex) ?? cobalt).frame(width: 10, height: 10)
                                Text(player.name).font(.headline)
                                Spacer()
                                if player.isAI {
                                    Text("Computer player")
                                } else if engine.readyRoom?.readyPlayerIds.contains(player.id) == true {
                                    Text("Ready")
                                } else {
                                    Text(player.isConnected ? "Getting ready" : "Disconnected")
                                }
                            }
                            .foregroundStyle(StudioPalette.workspaceText)
                        }
                        action("Add computer player") { _ = engine.addAIPlayer(difficulty: .club) }
                            .disabled(!engine.canAddAIPlayerNow)
                    }
                    card {
                        Text("Board and format").font(.title2.bold())
                        HStack {
                            Text(engine.selectedBoard.title)
                            Spacer()
                            action("Change board") { page = .boards }
                        }
                        Picker("Format", selection: $games) {
                            Text("One game").tag(1)
                            Text("Two games").tag(2)
                            Text("Three games").tag(3)
                        }
                        .pickerStyle(.segmented)
                    }
                    card {
                        Text("Start together").font(.title2.bold())
                        Text("The countdown starts when everyone who’s joined is ready.").foregroundStyle(muted)
                        action(engine.isAllAIGame ? "Watch on TV" : "Start now", primary: engine.isAllAIGame, startNow)
                            .disabled(engine.players.isEmpty)
                    }
                }
                VStack(alignment: .leading, spacing: 14) {
                    card {
                        Text("Invite players").font(.title2.bold())
                        Text("Scan to join on the same Wi-Fi.").foregroundStyle(muted)
                        QRCodeView(urlString: engine.joinURL, size: 156)
                            .frame(maxWidth: .infinity)
                        action("Copy player link", copyInvite)
                    }
                    card {
                        Text("Picture and sound").font(.title2.bold())
                        action("Connect AirPlay", openDisplaySettings)
                        action("Display, sound and host remote", openHostTools)
                    }
                }
                .frame(width: 280)
            }
        }
    }

    private var boards: some View {
        Group {
            heading("Boards", detail: "Choose a saved board, deal one offline, or create a game for your group.")
            HStack {
                action("Create a board", primary: true, createBoard)
                action("Deal offline") {
                    if let board = try? boardStore.dealOfflineBoard() { engine.selectBoard(board) }
                }
                action("Trivia sources", openTrivia)
                action("Import board", importBoards)
            }
            ForEach(boardStore.boards) { board in
                card {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(board.title).font(.headline)
                            Text(board.description).foregroundStyle(muted)
                        }
                        Spacer()
                        action(board.id == engine.selectedBoard.id ? "Selected" : "Choose") {
                            engine.selectBoard(board)
                            page = engine.readyRoom == nil ? .play : .television
                        }
                        .disabled(board.id == engine.selectedBoard.id)
                    }
                }
            }
        }
    }

    private func heading(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 38, weight: .heavy)).tracking(-1.6)
                .foregroundStyle(StudioPalette.gold)
            Text(detail).font(.system(size: 16)).foregroundStyle(muted)
        }
        .padding(.bottom, 5)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(17)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(border))
    }

    private func action(_ title: String, primary: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(primary ? ink : StudioPalette.workspaceText)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(primary ? StudioPalette.gold : StudioPalette.workspace, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(primary ? StudioPalette.gold : border))
        }
        .buttonStyle(.plain)
    }
}
