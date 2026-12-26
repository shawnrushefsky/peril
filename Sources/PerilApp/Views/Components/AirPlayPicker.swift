import AppKit
import CoreAudio
import Foundation
import SwiftUI

/// Represents a live macOS CoreAudio output device (Mac speakers, AirPlay Apple TV / HomePod, HDMI TV, Bluetooth, etc.).
public struct AudioOutputDevice: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let name: String
    public let uid: String
    public let isAirPlay: Bool
    public let isHDMI: Bool
    public let isBluetooth: Bool

    public var symbolName: String {
        if isAirPlay { return "airplayaudio" }
        if isHDMI { return "tv" }
        if isBluetooth { return "headphones" }
        return "speaker.wave.2"
    }
}

/// Lists and switches the live macOS audio output device via CoreAudio so all Peril audio
/// (Kokoro streaming AVAudioEngine, ElevenLabs/OpenAI AVAudioPlayer, SFX, music, and macOS Speech)
/// routes cleanly to an Apple TV, HomePod, HDMI TV, or local speakers.
@MainActor
public final class AudioOutputManager: ObservableObject {
    @Published public private(set) var outputDevices: [AudioOutputDevice] = []
    @Published public private(set) var defaultOutputDeviceID: AudioDeviceID?

    public var onDefaultOutputChanged: (() -> Void)?

    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var activeObserver: NSObjectProtocol?

    public var currentOutputDevice: AudioOutputDevice? {
        guard let currentID = defaultOutputDeviceID else { return nil }
        return outputDevices.first { $0.id == currentID }
    }

    public var isRoutingToAirPlay: Bool {
        currentOutputDevice?.isAirPlay == true
    }

    public var isRoutingExternally: Bool {
        guard let current = currentOutputDevice else { return false }
        return current.isAirPlay || current.isHDMI
    }

    public init() {
        refreshDevices()
        installCoreAudioListeners()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDevices()
            }
        }
    }

    deinit {
        if let obs = activeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        if let block = devicesListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
        }
        if let block = defaultDeviceListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &addr, DispatchQueue.main, block)
        }
    }

    public func refreshDevices() {
        let previousDefault = defaultOutputDeviceID
        outputDevices = Self.queryOutputDevices()
        defaultOutputDeviceID = Self.queryDefaultOutputDeviceID()
        if let previousDefault, previousDefault != defaultOutputDeviceID {
            onDefaultOutputChanged?()
        }
    }

    @discardableResult
    public func selectOutputDevice(_ deviceID: AudioDeviceID) -> Bool {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var targetID = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)

        var outputAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(systemObject, &outputAddr, 0, nil, size, &targetID)
        guard status == noErr else { return false }

        // Best-effort sync of system alert output as well
        var systemAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectSetPropertyData(systemObject, &systemAddr, 0, nil, size, &targetID)

        defaultOutputDeviceID = deviceID
        outputDevices = Self.queryOutputDevices()
        onDefaultOutputChanged?()
        return true
    }

    /// Finds an AirPlay or HDMI audio output matching a connected external TV/Apple TV screen name.
    public func matchingAudioDevice(forScreenName screenName: String) -> AudioOutputDevice? {
        let cleanTarget = screenName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTarget.isEmpty else { return nil }
        if let exact = outputDevices.first(where: {
            ($0.isAirPlay || $0.isHDMI) && $0.name.lowercased() == cleanTarget
        }) {
            return exact
        }
        return outputDevices.first(where: {
            ($0.isAirPlay || $0.isHDMI) && ($0.name.lowercased().contains(cleanTarget) || cleanTarget.contains($0.name.lowercased()))
        })
    }

    public static func openSoundSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - CoreAudio Queries

    private func installCoreAudioListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshDevices()
            }
        }
        if AudioObjectAddPropertyListenerBlock(systemObject, &devicesAddr, DispatchQueue.main, devBlock) == noErr {
            devicesListenerBlock = devBlock
        }

        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshDevices()
            }
        }
        if AudioObjectAddPropertyListenerBlock(systemObject, &defaultAddr, DispatchQueue.main, defBlock) == noErr {
            defaultDeviceListenerBlock = defBlock
        }
    }

    public nonisolated static func queryOutputDevices() -> [AudioOutputDevice] {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return []
        }

        var result: [AudioOutputDevice] = []
        for id in deviceIDs {
            guard hasOutputStreams(deviceID: id),
                  let name = deviceStringProperty(deviceID: id, selector: kAudioObjectPropertyName),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            let uid = deviceStringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID) ?? String(id)
            let transport = deviceTransportType(deviceID: id)
            result.append(AudioOutputDevice(
                id: id,
                name: name,
                uid: uid,
                isAirPlay: transport == kAudioDeviceTransportTypeAirPlay,
                isHDMI: transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort,
                isBluetooth: transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
            ))
        }

        // Put AirPlay & HDMI TVs near the top for living-room convenience
        return result.sorted { lhs, rhs in
            if lhs.isAirPlay != rhs.isAirPlay { return lhs.isAirPlay }
            if lhs.isHDMI != rhs.isHDMI { return lhs.isHDMI }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public nonisolated static func queryDefaultOutputDeviceID() -> AudioDeviceID? {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &deviceID) == noErr,
              deviceID != 0 else {
            return nil
        }
        return deviceID
    }

    private nonisolated static func hasOutputStreams(deviceID: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr && size > 0
    }

    private nonisolated static func deviceStringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let unwrapped = cfStr?.takeRetainedValue() else { return nil }
        return unwrapped as String
    }

    private nonisolated static func deviceTransportType(deviceID: AudioDeviceID) -> UInt32 {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &transport) == noErr else {
            return 0
        }
        return transport
    }
}

/// Custom borderless-capable NSWindow subclass that can become key, exits cleanly on Escape,
/// and bypasses AppKit's `constrainFrameRect` clamping so borderless windows move cleanly onto
/// external / AirPlay Extended Displays (even with negative or shifted display origins).
final class TVStageWindow: NSWindow {
    var onEscapePressed: (() -> Void)?
    var allowsUnconstrainedFrame: Bool = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        if allowsUnconstrainedFrame {
            return frameRect
        }
        return super.constrainFrameRect(frameRect, to: screen)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscapePressed?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Manages the dedicated TV Board NSWindow so the host can throw it straight onto an
/// AirPlay Extended Display (Apple TV) or HDMI TV edge-to-edge with zero titlebar or Spaces glitches.
@MainActor
public final class TVWindowManager: ObservableObject {
    @Published public private(set) var isTVWindowOpen: Bool = false
    @Published public private(set) var availableScreens: [ScreenDescriptor] = []
    @Published public private(set) var activeDisplayID: CGDirectDisplayID?
    @Published public private(set) var activeScreenName: String?
    @Published public private(set) var isFullScreenActive: Bool = false

    public weak var audioOutput: AudioOutputManager?
    public var onStateChanged: (() -> Void)?

    private var tvWindow: NSWindow?
    private var currentEngine: GameEngine?
    private var screenObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?

    public struct ScreenDescriptor: Identifiable, Hashable {
        public let id: Int
        public let displayID: CGDirectDisplayID
        public let name: String
        public let shortName: String
        public let isMain: Bool
        public let frame: NSRect
    }

    public var hasExternalScreen: Bool {
        availableScreens.contains { !$0.isMain }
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
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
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
        if let obs = activeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    public static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    public static func openDisplaysSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    public func refreshScreens() {
        let screens = NSScreen.screens
        availableScreens = screens.enumerated().map { idx, screen in
            let isMain = (screen == screens.first)
            let label = screen.localizedName
            return ScreenDescriptor(
                id: idx,
                displayID: Self.displayID(for: screen),
                name: isMain ? "\(label) (Main)" : "\(label) (External / AirPlay)",
                shortName: label,
                isMain: isMain,
                frame: screen.frame
            )
        }
        onStateChanged?()
    }

    /// Brings the Mac Host Console window to front (handy from the TV Stage hover bar).
    public func focusHostConsole() {
        for w in NSApp.windows where w !== tvWindow && w.canBecomeMain && w.isVisible {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    public func openWindowedOnMainScreen(engine: GameEngine) {
        openTVWindow(engine: engine, onScreenIndex: 0, onDisplayID: nil, enterFullScreen: false, forceWindowed: true)
    }

    public func openTVWindow(
        engine: GameEngine,
        onScreenIndex screenIndex: Int? = nil,
        onDisplayID displayID: CGDirectDisplayID? = nil,
        enterFullScreen: Bool = false,
        forceWindowed: Bool = false
    ) {
        refreshScreens()
        currentEngine = engine

        // If TV is already open and caller didn't ask to change display/mode (e.g. clicking "Start Game & Open TV"),
        // keep the user's current AirPlay display placement intact instead of tearing down and recreating the window!
        if let existing = tvWindow,
           screenIndex == nil,
           displayID == nil,
           !enterFullScreen,
           !forceWindowed {
            if isFullScreenActive {
                existing.orderFrontRegardless()
            } else {
                existing.makeKeyAndOrderFront(nil)
            }
            return
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let targetScreen: NSScreen
        if let displayID, displayID != 0,
           let matched = screens.first(where: { Self.displayID(for: $0) == displayID }) {
            targetScreen = matched
        } else if let idx = screenIndex, screens.indices.contains(idx) {
            targetScreen = screens[idx]
        } else if screens.count > 1 && !forceWindowed {
            // Automatically prefer external / AirPlay display when connected!
            targetScreen = screens[1]
        } else {
            targetScreen = NSScreen.main ?? screens[0]
        }

        let isExternalScreen = (screens.count > 1 && targetScreen != screens.first)
        let useBorderlessFullScreen = !forceWindowed && (isExternalScreen || enterFullScreen)

        // Recreate cleanly if moving between MacBook preview and AirPlay TV
        if let existing = tvWindow {
            existing.orderOut(nil)
            existing.close()
            tvWindow = nil
        }

        let targetFrame: NSRect
        let relativeRect: NSRect
        let styleMask: NSWindow.StyleMask
        if useBorderlessFullScreen {
            targetFrame = targetScreen.frame
            relativeRect = NSRect(origin: .zero, size: targetScreen.frame.size)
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
            relativeRect = NSRect(
                x: targetFrame.origin.x - targetScreen.frame.origin.x,
                y: targetFrame.origin.y - targetScreen.frame.origin.y,
                width: targetFrame.width,
                height: targetFrame.height
            )
            styleMask = [.titled, .closable, .miniaturizable, .resizable]
        }

        let hostingController = NSHostingController(
            rootView: TVBoardView(engine: engine, tvManager: self, audioOutput: audioOutput)
        )
        // CRITICAL: Prevent NSHostingController from collapsing or overriding the window frame!
        hostingController.sizingOptions = []

        // Pass `screen: targetScreen` with screen-relative `contentRect` so AppKit instantiates
        // the window directly in the target AirPlay/external display's Space!
        let window = TVStageWindow(
            contentRect: relativeRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false,
            screen: targetScreen
        )
        window.allowsUnconstrainedFrame = useBorderlessFullScreen
        window.title = "PERIL! — TV Stage"
        window.backgroundColor = NSColor(red: 0.015, green: 0.025, blue: 0.14, alpha: 1.0)
        window.isOpaque = true
        window.hasShadow = !useBorderlessFullScreen
        window.isReleasedWhenClosed = false
        if useBorderlessFullScreen {
            // Cover the AirPlay TV's menu bar/dock edge-to-edge on its own Space without disturbing the MacBook!
            window.level = isExternalScreen ? .screenSaver : .statusBar
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            window.collectionBehavior = [.fullScreenPrimary]
        }

        window.contentViewController = hostingController
        window.onEscapePressed = { [weak self] in
            Task { @MainActor in
                self?.closeTVWindow()
            }
        }
        // Explicitly enforce targetFrame in global coordinates AFTER attaching contentViewController.
        window.setFrame(targetFrame, display: true, animate: false)
        hostingController.view.frame = NSRect(origin: .zero, size: window.contentLayoutRect.size)

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.tvWindow === window {
                    self?.isTVWindowOpen = false
                    self?.isFullScreenActive = false
                    self?.tvWindow = nil
                    self?.activeDisplayID = nil
                    self?.activeScreenName = nil
                    self?.onStateChanged?()
                }
            }
        }

        tvWindow = window
        activeDisplayID = Self.displayID(for: targetScreen)
        activeScreenName = targetScreen.localizedName
        isFullScreenActive = useBorderlessFullScreen

        if isExternalScreen {
            window.orderFrontRegardless()
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        window.display()
        isTVWindowOpen = true
        onStateChanged?()

        // Re-assert frame after the first SwiftUI layout pass / AirPlay display Space settle
        if useBorderlessFullScreen {
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.tvWindow === window else { return }
                if window.frame != targetFrame {
                    window.setFrame(targetFrame, display: true, animate: false)
                }
                if isExternalScreen {
                    window.orderFrontRegardless()
                }
            }
        }
    }

    public func moveTVWindow(toScreenIndex idx: Int, enterFullScreen: Bool = true) {
        guard let engine = currentEngine else { return }
        openTVWindow(engine: engine, onScreenIndex: idx, enterFullScreen: enterFullScreen)
    }

    public func closeTVWindow() {
        tvWindow?.orderOut(nil)
        tvWindow?.close()
        tvWindow = nil
        isTVWindowOpen = false
        isFullScreenActive = false
        activeDisplayID = nil
        activeScreenName = nil
        onStateChanged?()
    }
}
