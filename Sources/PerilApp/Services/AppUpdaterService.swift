import AppKit
import Foundation
import Sparkle

/// Safe wrapper around Sparkle 2 (`SPUStandardUpdaterController`) that:
/// - Automatically enables background & menu-bar updates when running inside a signed `.app` bundle
///   with a valid `SUFeedURL` and 32-byte Ed25519 `SUPublicEDKey` in `Info.plist`.
/// - Stays cleanly dormant during `swift test`, CLI `swift run`, or ad-hoc dev builds without a
///   configured `SUPublicEDKey`, so local builds never pop Sparkle setup errors on launch.
@MainActor
public final class AppUpdaterService: ObservableObject {
    public static let defaultFeedURL = "https://whatisperil.tv/appcast.xml"
    public static let releasesFallbackURL = URL(string: "https://github.com/shawnrushefsky/peril/releases")!

    @Published public private(set) var canCheckForUpdates: Bool = false
    @Published public private(set) var isSparkleActive: Bool = false

    private var updaterController: SPUStandardUpdaterController?
    private var canCheckObservation: NSKeyValueObservation?

    public init(bundle: Bundle = .main) {
        let ready = Self.isReadyForSparkle(bundle: bundle)
        self.isSparkleActive = ready
        guard ready else {
            self.canCheckForUpdates = true // Still allow menu item to open GitHub Releases fallback cleanly
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        self.updaterController = controller
        self.canCheckForUpdates = controller.updater.canCheckForUpdates
        self.canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] updater, _ in
            let allowed = updater.canCheckForUpdates
            Task { @MainActor [weak self] in
                self?.canCheckForUpdates = allowed
            }
        }
    }

    public static func isValidEdDSAPublicKey(_ rawKey: String?) -> Bool {
        guard let trimmed = rawKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let decoded = Data(base64Encoded: trimmed) else {
            return false
        }
        return decoded.count == 32
    }

    public static func isReadyForSparkle(bundle: Bundle = .main) -> Bool {
        guard bundle.bundleURL.pathExtension.lowercased() == "app" else {
            return false
        }
        guard let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https" else {
            return false
        }
        let pubKey = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        return isValidEdDSAPublicKey(pubKey)
    }

    public var currentVersionString: String {
        let short = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
        return "\(short) (\(build))"
    }

    public func checkForUpdates() {
        if let controller = updaterController {
            controller.checkForUpdates(nil)
            return
        }
        // Ad-hoc / source-built install before first signed release: show helpful version info & Releases link.
        let alert = NSAlert()
        alert.messageText = "PERIL! \(currentVersionString)"
        alert.informativeText = "Automatic in-app Sparkle updates activate automatically on signed releases from whatisperil.tv.\n\nIf you built Peril from source, pull the latest commit on GitHub or open Releases to check for newer versions."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Open Releases")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(Self.releasesFallbackURL)
        }
    }
}
