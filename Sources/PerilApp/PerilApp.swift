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
        let localPlaytest = Bundle.main.object(forInfoDictionaryKey: "PerilLocalPlaytest") as? Bool == true
        let settings = SettingsStore()
        let boardStore = BoardStore(settings: settings)
        let initialBoard = boardStore.boards.first ?? BundledBoards.openingNightBoard()
        let engine = GameEngine(settings: settings, initialBoard: initialBoard, questionBank: boardStore.questionBank,
                                boardLookup: { id in boardStore.boards.first { $0.id == id } })
        let tvManager = TVWindowManager()
        let audioOutput = AudioOutputManager()
        tvManager.audioOutput = audioOutput
        let server = LocalGameServer(
            engine: engine,
            settings: settings,
            boardStore: boardStore,
            tvManager: tvManager,
            audioOutput: audioOutput,
            localOnly: localPlaytest
        )
        let updater = AppUpdaterService()

        audioOutput.onDefaultOutputChanged = { [weak engine, weak server] in
            engine?.sfx.handleAudioOutputDeviceChanged()
            server?.broadcastHostAirPlayState()
        }
        tvManager.onStateChanged = { [weak server] in
            server?.broadcastHostAirPlayState()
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

                Divider()

                Button("Save Game") {
                    _ = coordinator.engine.saveGameToSlot()
                }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(!coordinator.engine.canSaveGame)

                Button("Save & Exit to Lobby") {
                    _ = coordinator.engine.saveAndReturnToLobby()
                }
                .disabled(!coordinator.engine.canSaveGame)

                Button("Save & Quit Peril") {
                    _ = coordinator.engine.saveGameToSlot()
                    coordinator.tvManager.closeTVWindow()
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: [.command, .option])
                .disabled(!coordinator.engine.canSaveGame)

                Divider()

                Button("End Game & Return to Lobby") {
                    coordinator.engine.resetToLobby(keepPlayers: true)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            }

            CommandMenu("AirPlay & TV") {
                Button(coordinator.tvManager.isTVWindowOpen ? "Focus TV Stage Window" : "Open TV Stage Window") {
                    coordinator.tvManager.openTVWindow(engine: coordinator.engine)
                }
                Button("Windowed TV on Mac") {
                    coordinator.tvManager.openWindowedOnMainScreen(engine: coordinator.engine)
                }
                if coordinator.tvManager.isTVWindowOpen {
                    Button("Close TV Window") {
                        coordinator.tvManager.closeTVWindow()
                    }
                }
                Divider()
                Section("Send TV Full-Screen To") {
                    ForEach(coordinator.tvManager.availableScreens) { screen in
                        let isActiveHere = coordinator.tvManager.isTVWindowOpen && coordinator.tvManager.activeDisplayID == screen.displayID
                        Button(isActiveHere ? "✓ \(screen.name)" : screen.name) {
                            coordinator.tvManager.openTVWindow(
                                engine: coordinator.engine,
                                onScreenIndex: screen.id,
                                onDisplayID: screen.displayID,
                                enterFullScreen: true
                            )
                            if !screen.isMain,
                               let matchingAudio = coordinator.audioOutput.matchingAudioDevice(forScreenName: screen.shortName),
                               matchingAudio.id != coordinator.audioOutput.defaultOutputDeviceID {
                                _ = coordinator.audioOutput.selectOutputDevice(matchingAudio.id)
                            }
                        }
                    }
                }
                Divider()
                Section("Audio Output (AirPlay / HDMI / Speakers)") {
                    ForEach(coordinator.audioOutput.outputDevices) { device in
                        let isCurrent = device.id == coordinator.audioOutput.defaultOutputDeviceID
                        Button(isCurrent ? "✓ \(device.name)" : device.name) {
                            _ = coordinator.audioOutput.selectOutputDevice(device.id)
                        }
                    }
                }
                Divider()
                Button("Connect Apple TV / AirPlay Display…") {
                    TVWindowManager.openDisplaysSettings()
                }
                Button("Connect AirPlay Speaker (Sound Settings)…") {
                    AudioOutputManager.openSoundSettings()
                }
                Button("Refresh Displays & Audio Devices") {
                    coordinator.tvManager.refreshScreens()
                    coordinator.audioOutput.refreshDevices()
                }
            }
        }
    }
}
