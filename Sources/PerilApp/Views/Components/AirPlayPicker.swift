import AppKit
import AVKit
import SwiftUI

/// Native macOS AirPlay Audio Route Picker (lets the host route ElevenLabs voice + SFX to Apple TV / HomePod).
public struct AirPlayAudioPickerView: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        return picker
    }

    public func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}

/// Custom borderless-capable NSWindow subclass that can become key and exits cleanly on Escape.
private final class TVStageWindow: NSWindow {
    var onEscapePressed: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscapePressed?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Manages the dedicated TV Board NSWindow so the host can throw it straight onto an
/// AirPlay Extended Display (Apple TV) edge-to-edge with zero titlebar or Spaces glitches.
@MainActor
public final class TVWindowManager: ObservableObject {
    @Published public private(set) var isTVWindowOpen: Bool = false
    @Published public private(set) var availableScreens: [ScreenDescriptor] = []

    private var tvWindow: NSWindow?
    private var currentEngine: GameEngine?
    private var screenObserver: NSObjectProtocol?

    public struct ScreenDescriptor: Identifiable, Hashable {
        public let id: Int
        public let name: String
        public let isMain: Bool
        public let frame: NSRect
    }

    public init() {
        refreshScreens()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshScreens()
            }
        }
    }

    deinit {
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    public func refreshScreens() {
        availableScreens = NSScreen.screens.enumerated().map { idx, screen in
            let isMain = (screen == NSScreen.screens.first)
            let label = screen.localizedName
            return ScreenDescriptor(
                id: idx,
                name: isMain ? "\(label) (Main)" : "\(label) (External / AirPlay)",
                isMain: isMain,
                frame: screen.frame
            )
        }
    }

    public func openTVWindow(engine: GameEngine, onScreenIndex screenIndex: Int? = nil, enterFullScreen: Bool = false) {
        refreshScreens()
        currentEngine = engine

        let targetScreen: NSScreen
        if let idx = screenIndex, NSScreen.screens.indices.contains(idx) {
            targetScreen = NSScreen.screens[idx]
        } else if NSScreen.screens.count > 1 {
            // Automatically prefer external / AirPlay display when connected!
            targetScreen = NSScreen.screens[1]
        } else {
            targetScreen = NSScreen.main ?? NSScreen.screens[0]
        }

        let isExternalScreen = (NSScreen.screens.count > 1 && targetScreen != NSScreen.screens.first)
        let useBorderlessFullScreen = isExternalScreen || enterFullScreen

        // Recreate cleanly if style changes (e.g. moving between MacBook preview and AirPlay TV)
        if let existing = tvWindow {
            existing.close()
            tvWindow = nil
        }

        let targetFrame: NSRect
        let styleMask: NSWindow.StyleMask
        if useBorderlessFullScreen {
            targetFrame = targetScreen.frame
            styleMask = [.borderless]
        } else {
            let w = min(1280, targetScreen.visibleFrame.width * 0.85)
            let h = min(740, targetScreen.visibleFrame.height * 0.85)
            targetFrame = NSRect(
                x: targetScreen.visibleFrame.midX - w / 2,
                y: targetScreen.visibleFrame.midY - h / 2,
                width: w,
                height: h
            )
            styleMask = [.titled, .closable, .miniaturizable, .resizable]
        }

        let hostingController = NSHostingController(rootView: TVBoardView(engine: engine))
        // CRITICAL: Prevent NSHostingController from collapsing or overriding the window frame!
        hostingController.sizingOptions = []

        // Note: Do NOT pass `screen:` when targetFrame is already in global display coordinates.
        let window = TVStageWindow(
            contentRect: targetFrame,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = "PERIL! — TV Stage"
        window.backgroundColor = NSColor(red: 0.015, green: 0.025, blue: 0.14, alpha: 1.0)
        window.isOpaque = true
        window.hasShadow = !useBorderlessFullScreen
        window.isReleasedWhenClosed = false
        if useBorderlessFullScreen {
            // Stay cleanly on top of the AirPlay TV's menu bar/dock without blacking out the MacBook screen!
            window.level = .statusBar
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        } else {
            window.collectionBehavior = [.fullScreenPrimary]
        }

        window.contentViewController = hostingController
        window.onEscapePressed = { [weak self] in
            Task { @MainActor in
                self?.closeTVWindow()
            }
        }
        // Explicitly apply targetFrame AFTER attaching contentViewController so bounds match 1:1.
        window.setFrame(targetFrame, display: true)
        hostingController.view.frame = NSRect(origin: .zero, size: window.contentLayoutRect.size)

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.tvWindow === window {
                    self?.isTVWindowOpen = false
                    self?.tvWindow = nil
                }
            }
        }

        tvWindow = window
        if isExternalScreen {
            window.orderFrontRegardless()
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        isTVWindowOpen = true
    }

    public func moveTVWindow(toScreenIndex idx: Int, enterFullScreen: Bool = true) {
        guard let engine = currentEngine else { return }
        openTVWindow(engine: engine, onScreenIndex: idx, enterFullScreen: enterFullScreen)
    }

    public func closeTVWindow() {
        tvWindow?.close()
        tvWindow = nil
        isTVWindowOpen = false
    }
}
