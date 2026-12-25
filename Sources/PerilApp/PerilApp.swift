import AppKit
import SwiftUI

@MainActor
final class AppCoordinator: ObservableObject {
    let settings: SettingsStore
    let boardStore: BoardStore
    let engine: GameEngine
    let server: LocalGameServer
    let tvManager: TVWindowManager
    let audioOutput: AudioOutputManager
    let updater: AppUpdaterService

    init() {
        let settings = SettingsStore()
        let boardStore = BoardStore(settings: settings)
        let initialBoard = boardStore.boards.first ?? BundledBoards.openingNightBoard()
        let engine = GameEngine(settings: settings, initialBoard: initialBoard)
        let server = LocalGameServer(engine: engine, settings: settings, boardStore: boardStore)
        let tvManager = TVWindowManager()
        let audioOutput = AudioOutputManager()
        let updater = AppUpdaterService()

        audioOutput.onDefaultOutputChanged = { [weak engine] in
            engine?.sfx.handleAudioOutputDeviceChanged()
        }

        self.settings = settings
        self.boardStore = boardStore
        self.engine = engine
        self.server = server
        self.tvManager = tvManager
        self.audioOutput = audioOutput
        self.updater = updater

        server.start()
        boardStore.syncInitialOpenSetsIfNeeded()
        engine.syncAudioSettings(autoStartLobby: true)
        if settings.ttsProvider == .kokoro && settings.hostVoiceEnabled {
            KokoroRuntimeManager.shared.ensureReady(for: settings)
        }
        engine.warmUpStudioInBackground()
        // Prompt for macOS Speech Recognition permission once right after the window opens
        // instead of interrupting the first player's buzz-in mid-game.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            STTService.requestSpeechPermissionOnLaunchIfNeeded()
        }
    }
}

@main
struct PerilApp: App {
    @StateObject private var coordinator = AppCoordinator()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
            ?? Bundle.module.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImage = NSImage(contentsOf: iconURL) {
            NSApplication.shared.applicationIconImage = iconImage
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("PERIL! — Host Console") {
            HostDashboardView(
                engine: coordinator.engine,
                server: coordinator.server,
                boardStore: coordinator.boardStore,
                settings: coordinator.settings,
                tvManager: coordinator.tvManager,
                audioOutput: coordinator.audioOutput
            )
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    coordinator.updater.checkForUpdates()
                }
                .disabled(!coordinator.updater.canCheckForUpdates)
            }

            CommandGroup(after: .newItem) {
                Button("Open TV Stage Window") {
                    coordinator.tvManager.openTVWindow(engine: coordinator.engine)
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])

                Button("Pause / Resume Game") {
                    coordinator.engine.togglePause()
                }
                .keyboardShortcut("p", modifiers: [.command])
                .disabled(!coordinator.engine.canPause)

                Button("End Game & Return to Lobby") {
                    coordinator.engine.resetToLobby(keepPlayers: true)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }
    }
}
