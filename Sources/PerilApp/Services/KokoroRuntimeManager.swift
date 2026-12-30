import AppKit
import Darwin
import Foundation

/// Lifecycle state for Peril's automatic, zero-config local Kokoro-82M TTS server.
public enum KokoroSetupState: Equatable, Sendable {
    case idle
    case checking
    case installing(step: String, progress: Double)
    case starting(step: String)
    case ready(managedByPeril: Bool, voiceCount: Int)
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .checking, .installing, .starting:
            return true
        case .idle, .ready, .failed:
            return false
        }
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

public enum KokoroRuntimeError: LocalizedError, Sendable {
    case cancelled
    case downloadFailed(String)
    case setupCommandFailed(String, String)
    case serverFailedToStart(String)
    case remoteServerUnreachable(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Kokoro setup was cancelled."
        case .downloadFailed(let detail):
            return "Download failed: \(detail)"
        case .setupCommandFailed(let cmd, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "`\(cmd)` failed." : "\(cmd): \(trimmed)"
        case .serverFailedToStart(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Local Kokoro server failed to start." : "Local Kokoro server failed to start: \(trimmed)"
        case .remoteServerUnreachable(let url):
            return "Could not reach remote Kokoro server at \(url)."
        }
    }
}

/// Manages one-click / automatic installation and execution of a local Kokoro-82M neural TTS engine
/// inside `~/Library/Application Support/Peril/KokoroRuntime/` with zero Docker, Homebrew, or `espeak-ng` setup required.
///
/// How it works:
/// 1. First probes `settings.kokoroBaseURL` — if the user already runs Kokoro-FastAPI (`:8880`), MLX-Audio (`:8000`),
///    or an existing Peril Kokoro instance, reuses it immediately.
/// 2. Otherwise (for local loopback URLs), automatically provisions an isolated Python 3.12 virtualenv via `uv`
///    (auto-downloading the official standalone `uv` binary if not installed), installs `kokoro-onnx` + `soundfile`,
///    downloads the Kokoro-82M v1.0 ONNX weights & 54-voice style pack (~354 MB total, one-time), and launches a
///    lightweight OpenAI-compatible HTTP server (`kokoro_server.py`) with voice-blend support and a parent-PID watchdog.
@MainActor
public final class KokoroRuntimeManager: ObservableObject {
    public static let shared = KokoroRuntimeManager()

    @Published public private(set) var state: KokoroSetupState = .idle
    @Published public private(set) var liveVoices: [ElevenLabsVoice] = []
    @Published public private(set) var activeEndpointURL: String = "http://127.0.0.1:8880"
    @Published public private(set) var lastLogTail: String = ""

    public let runtimeDirectory: URL
    private let elevenLabs = ElevenLabsService()
    private var serverProcess: Process?
    private var managedPort: Int?
    private var setupTask: Task<Void, Never>?
    private var logBuffer = ""
    private var terminationObserver: NSObjectProtocol?

    // Official Kokoro-82M v1.0 ONNX assets: FP16 (~169 MB, half the size, studio quality) + FP32 fallback mirrors
    public static let modelPrimaryURL = URL(string: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.fp16.onnx")!
    public static let modelFallbackURL = URL(string: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx")!
    public static let modelHuggingFaceFallbackURL = URL(string: "https://huggingface.co/fastrtc/kokoro-onnx/resolve/main/kokoro-v1.0.onnx")!
    public static let voicesPrimaryURL = URL(string: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin")!
    public static let voicesFallbackURL = URL(string: "https://huggingface.co/fastrtc/kokoro-onnx/resolve/main/voices-v1.0.bin")!

    private static let depsMarkerName = ".deps_installed_v1"
    private static let minModelBytes: Int64 = 50_000_000   // ~169 MB FP16 or ~310 MB FP32
    private static let minVoicesBytes: Int64 = 1_000_000   // ~27 MB expected

    public init(runtimeDirectory: URL? = nil) {
        let base = runtimeDirectory ?? SettingsStore.defaultAppSupportDirectory()
            .appendingPathComponent("KokoroRuntime", isDirectory: true)
        self.runtimeDirectory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        self.terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.stopServer()
            }
        }
    }

    deinit {
        if let obs = terminationObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // MARK: - Paths & Readiness Checks

    public var binDirectory: URL { runtimeDirectory.appendingPathComponent("bin", isDirectory: true) }
    public var venvDirectory: URL { runtimeDirectory.appendingPathComponent(".venv", isDirectory: true) }
    public var venvPythonURL: URL { venvDirectory.appendingPathComponent("bin/python") }
    public var depsMarkerURL: URL { runtimeDirectory.appendingPathComponent(Self.depsMarkerName) }
    public var modelsDirectory: URL { runtimeDirectory.appendingPathComponent("models", isDirectory: true) }
    public var fp16ModelFileURL: URL { modelsDirectory.appendingPathComponent("kokoro-v1.0.fp16.onnx") }
    public var legacyFP32ModelFileURL: URL { modelsDirectory.appendingPathComponent("kokoro-v1.0.onnx") }
    /// Prefers FP16 (~169 MB) for fast download & load, while automatically reusing a previously downloaded FP32 file.
    public var modelFileURL: URL {
        if Self.fileSize(at: fp16ModelFileURL) >= Self.minModelBytes {
            return fp16ModelFileURL
        }
        if Self.fileSize(at: legacyFP32ModelFileURL) >= Self.minModelBytes {
            return legacyFP32ModelFileURL
        }
        return fp16ModelFileURL
    }
    public var voicesFileURL: URL { modelsDirectory.appendingPathComponent("voices-v1.0.bin") }
    public var serverScriptURL: URL { runtimeDirectory.appendingPathComponent("kokoro_server.py") }
    public var managedUVURL: URL { binDirectory.appendingPathComponent("uv") }

    public var isManagedServerRunning: Bool {
        serverProcess?.isRunning == true
    }

    public var isVenvReady: Bool {
        FileManager.default.isExecutableFile(atPath: venvPythonURL.path)
            && FileManager.default.fileExists(atPath: depsMarkerURL.path)
    }

    public var areModelsDownloaded: Bool {
        Self.fileSize(at: modelFileURL) >= Self.minModelBytes
            && Self.fileSize(at: voicesFileURL) >= Self.minVoicesBytes
    }

    public var isRuntimeInstalled: Bool {
        isVenvReady && areModelsDownloaded
    }

    public var installedDiskFootprintBytes: Int64 {
        Self.fileSize(at: modelFileURL) + Self.fileSize(at: voicesFileURL)
    }

    // MARK: - Pure Helpers (Unit-Testable)

    public static func isLoopbackBaseURL(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.host != nil else {
            return true
        }
        return isLocalEndpoint(url)
    }

    nonisolated static func isLocalEndpoint(_ url: URL) -> Bool {
        APIPricing.isLoopback(url) || url.host == "0.0.0.0"
    }

    public static func parsedPort(from rawURL: String, defaultPort: Int = 8880) -> Int {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let port = url.port,
              (1024...65535).contains(port) else {
            return defaultPort
        }
        return port
    }

    public static func uvDownloadURL(isARM64: Bool = {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }()) -> URL {
        let target = isARM64 ? "uv-aarch64-apple-darwin.tar.gz" : "uv-x86_64-apple-darwin.tar.gz"
        return URL(string: "https://github.com/astral-sh/uv/releases/latest/download/\(target)")!
    }

    public static func findExistingUV(managedUVPath: String? = nil) -> String? {
        let fm = FileManager.default
        if let managed = managedUVPath, fm.isExecutableFile(atPath: managed) {
            return managed
        }
        return BasetenCLIService.findBinary(named: "uv")
    }

    /// Finds an existing compatible Python 3.10–3.13 binary as a fallback if `uv` cannot be downloaded.
    public static func findCompatiblePython3() -> String? {
        for candidate in ["python3.12", "python3.11", "python3.13", "python3.10"] {
            if let path = BasetenCLIService.findBinary(named: candidate) {
                return path
            }
        }
        return nil
    }

    public static func isLocalPortAvailable(_ port: Int) -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }

        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    public static func pickAvailablePort(preferred: Int = 8880) -> Int {
        if (1024...65535).contains(preferred) && isLocalPortAvailable(preferred) {
            return preferred
        }
        for candidate in 8881...8899 where isLocalPortAvailable(candidate) {
            return candidate
        }
        // Fallback: ask the OS for an ephemeral free port
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        if sock >= 0 {
            defer { close(sock) }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let bound = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bound == 0 {
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let ok = withUnsafeMutablePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        getsockname(sock, sockPtr, &len)
                    }
                }
                if ok == 0 {
                    let ephemeral = Int(UInt16(bigEndian: addr.sin_port))
                    if ephemeral >= 1024 { return ephemeral }
                }
            }
        }
        return preferred
    }

    private static func fileSize(at url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let num = attrs[.size] as? NSNumber else {
            return 0
        }
        return num.int64Value
    }

    // MARK: - Public Control API

    /// Ensures Kokoro TTS is reachable and ready to synthesize speech.
    /// Automatically reuses an already-running local server OR installs and launches Peril's built-in Kokoro-ONNX server.
    public func ensureReady(for settings: SettingsStore, forceReinstall: Bool = false) {
        if setupTask != nil && !forceReinstall {
            return
        }
        if forceReinstall {
            cancelSetup()
            stopServer()
        }

        let targetURL = settings.kokoroBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "http://127.0.0.1:8880"
            : settings.kokoroBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)

        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.setupTask = nil }
            await self.runEnsureReady(settings: settings, targetURL: targetURL, forceReinstall: forceReinstall)
        }
        setupTask = task
    }

    public func cancelSetup() {
        setupTask?.cancel()
        setupTask = nil
        if state.isBusy {
            state = .idle
        }
    }

    public func stopServer() {
        if let proc = serverProcess {
            if proc.isRunning {
                proc.terminate()
            }
            serverProcess = nil
            managedPort = nil
        }
        if case .ready(let managed, _) = state, managed {
            state = .idle
        }
    }

    /// Removes Peril's downloaded Kokoro runtime and models to free ~450 MB of disk space.
    public func uninstallRuntime() {
        cancelSetup()
        stopServer()
        try? FileManager.default.removeItem(at: runtimeDirectory)
        try? FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
        liveVoices = []
        state = .idle
    }

    // MARK: - Orchestration Pipeline

    private func runEnsureReady(settings: SettingsStore, targetURL: String, forceReinstall: Bool) async {
        state = .checking
        activeEndpointURL = targetURL

        // 1. Check if a Kokoro server is ALREADY running at the configured URL (user's Kokoro-FastAPI, MLX-Audio, or our managed server)
        if !forceReinstall {
            let probe = await elevenLabs.probeKokoroServer(baseURL: targetURL)
            if Task.isCancelled { state = .idle; return }
            if probe.reachable {
                if !probe.voices.isEmpty {
                    liveVoices = probe.voices
                }
                state = .ready(managedByPeril: isManagedServerRunning, voiceCount: liveVoices.count)
                return
            }
        }

        // If the user explicitly pointed at a remote machine (non-loopback), don't start a local server for it.
        guard Self.isLoopbackBaseURL(targetURL) else {
            state = .failed(KokoroRuntimeError.remoteServerUnreachable(targetURL).localizedDescription)
            return
        }

        // If our managed server is already running on a known port, reuse it!
        if !forceReinstall, isManagedServerRunning, let port = managedPort {
            let managedURL = "http://127.0.0.1:\(port)"
            let probe = await elevenLabs.probeKokoroServer(baseURL: managedURL)
            if probe.reachable {
                settings.kokoroBaseURL = managedURL
                settings.kokoroModel = "kokoro"
                activeEndpointURL = managedURL
                if !probe.voices.isEmpty { liveVoices = probe.voices }
                state = .ready(managedByPeril: true, voiceCount: liveVoices.count)
                return
            }
            stopServer()
        }

        do {
            // 2. Provision isolated Python + kokoro-onnx environment (one-time)
            if forceReinstall || !isVenvReady {
                try await provisionPythonEnvironment()
            }
            try Task.checkCancellation()

            // 3. Download Kokoro-82M ONNX model & 54-voice style bundle (one-time, ~354 MB total)
            if forceReinstall || !areModelsDownloaded {
                try await downloadModelsIfNeeded(force: forceReinstall)
            }
            try Task.checkCancellation()

            // 4. Write/refresh embedded OpenAI-compatible HTTP server script
            try writeServerScript()
            try Task.checkCancellation()

            // 5. Launch local server on preferred port (or next free loopback port if busy)
            let preferredPort = Self.parsedPort(from: targetURL, defaultPort: 8880)
            let port = Self.pickAvailablePort(preferred: preferredPort)
            let endpoint = "http://127.0.0.1:\(port)"

            state = .starting(step: "Starting local Kokoro voice server on port \(port)...")
            try launchManagedServer(port: port)

            // Wait up to 35 seconds for ONNX Runtime to initialize and answer /health
            var readyProbe: (reachable: Bool, voices: [ElevenLabsVoice]) = (false, [])
            for attempt in 0..<70 {
                try Task.checkCancellation()
                if serverProcess?.isRunning == false {
                    let detail = lastLogTail.isEmpty ? "Process exited with code \(serverProcess?.terminationStatus ?? -1)." : lastLogTail
                    throw KokoroRuntimeError.serverFailedToStart(detail)
                }
                let probe = await elevenLabs.probeKokoroServer(baseURL: endpoint)
                if probe.reachable {
                    readyProbe = probe
                    break
                }
                if attempt == 10 {
                    state = .starting(step: "Loading Kokoro-82M neural voice weights...")
                }
                try await Task.sleep(nanoseconds: 500_000_000)
            }

            guard readyProbe.reachable else {
                stopServer()
                throw KokoroRuntimeError.serverFailedToStart(
                    lastLogTail.isEmpty ? "Timed out waiting for local Kokoro server to warm up." : lastLogTail
                )
            }

            if settings.kokoroBaseURL != endpoint {
                settings.kokoroBaseURL = endpoint
            }
            if settings.kokoroModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || settings.kokoroModel.lowercased().contains("mlx-community") {
                settings.kokoroModel = "kokoro"
            }
            activeEndpointURL = endpoint
            if !readyProbe.voices.isEmpty {
                liveVoices = readyProbe.voices
            }
            state = .ready(managedByPeril: true, voiceCount: liveVoices.count)
        } catch is CancellationError {
            state = .idle
        } catch {
            if let kErr = error as? KokoroRuntimeError, case .cancelled = kErr {
                state = .idle
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Step 1: Python Environment (`uv` + `kokoro-onnx` + `soundfile`)

    private func provisionPythonEnvironment() async throws {
        try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: binDirectory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: depsMarkerURL)

        state = .installing(step: "Preparing local Python runner...", progress: 0.05)

        var uvPath = Self.findExistingUV(managedUVPath: managedUVURL.path)
        if uvPath == nil {
            state = .installing(step: "Downloading standalone uv runtime (~12 MB)...", progress: 0.08)
            do {
                uvPath = try await downloadStandaloneUV()
            } catch {
                // If uv download fails, try a compatible local python3.10–3.13 fallback
                if let py = Self.findCompatiblePython3() {
                    try await provisionWithSystemPython(py)
                    return
                }
                throw error
            }
        }

        guard let uv = uvPath else {
            throw KokoroRuntimeError.setupCommandFailed("uv", "Could not locate or download `uv` Python manager.")
        }

        // Create an isolated Python 3.12 virtualenv (uv fetches standalone Python 3.12 automatically if needed!)
        state = .installing(step: "Creating isolated Python 3.12 voice environment...", progress: 0.16)
        let venvRes = try await Self.runCommand(
            executablePath: uv,
            arguments: ["venv", "--python", "3.12", "--clear", venvDirectory.path],
            timeoutSeconds: 240
        )
        guard venvRes.exitCode == 0 else {
            throw KokoroRuntimeError.setupCommandFailed("uv venv", venvRes.combinedOutput)
        }

        // Install kokoro-onnx + soundfile (bundles espeakng-loader — zero Homebrew / espeak-ng needed!)
        state = .installing(step: "Installing Kokoro-ONNX speech engine (one-time)...", progress: 0.28)
        let pipRes = try await Self.runCommand(
            executablePath: uv,
            arguments: ["pip", "install", "--python", venvPythonURL.path, "kokoro-onnx", "soundfile"],
            timeoutSeconds: 300
        )
        guard pipRes.exitCode == 0 else {
            throw KokoroRuntimeError.setupCommandFailed("uv pip install kokoro-onnx", pipRes.combinedOutput)
        }

        // Smoke-check imports
        state = .installing(step: "Verifying Kokoro-ONNX runtime...", progress: 0.38)
        let verifyRes = try await Self.runCommand(
            executablePath: venvPythonURL.path,
            arguments: ["-c", "import kokoro_onnx, soundfile, numpy; print('ok')"],
            timeoutSeconds: 45
        )
        guard verifyRes.exitCode == 0 else {
            throw KokoroRuntimeError.setupCommandFailed("kokoro-onnx verify", verifyRes.combinedOutput)
        }

        try Data("v1\n".utf8).write(to: depsMarkerURL, options: .atomic)
    }

    private func provisionWithSystemPython(_ pythonPath: String) async throws {
        state = .installing(step: "Creating Python virtual environment...", progress: 0.16)
        let venvRes = try await Self.runCommand(
            executablePath: pythonPath,
            arguments: ["-m", "venv", "--clear", venvDirectory.path],
            timeoutSeconds: 120
        )
        guard venvRes.exitCode == 0 else {
            throw KokoroRuntimeError.setupCommandFailed("python -m venv", venvRes.combinedOutput)
        }

        state = .installing(step: "Installing Kokoro-ONNX via pip (one-time)...", progress: 0.28)
        let pipRes = try await Self.runCommand(
            executablePath: venvPythonURL.path,
            arguments: ["-m", "pip", "install", "--upgrade", "kokoro-onnx", "soundfile"],
            timeoutSeconds: 300
        )
        guard pipRes.exitCode == 0 else {
            throw KokoroRuntimeError.setupCommandFailed("pip install kokoro-onnx", pipRes.combinedOutput)
        }

        try Data("v1\n".utf8).write(to: depsMarkerURL, options: .atomic)
    }

    private func downloadStandaloneUV() async throws -> String {
        let archiveURL = runtimeDirectory.appendingPathComponent("uv-download.tar.gz")
        let extractDir = runtimeDirectory.appendingPathComponent("uv-extract", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: archiveURL)
            try? FileManager.default.removeItem(at: extractDir)
        }

        try await downloadFile(
            urls: [Self.uvDownloadURL()],
            destination: archiveURL,
            minBytes: 1_000_000,
            progressBase: 0.08,
            progressSpan: 0.07,
            label: "uv runner"
        )

        try? FileManager.default.removeItem(at: extractDir)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let tarRes = try await Self.runCommand(
            executablePath: "/usr/bin/tar",
            arguments: ["-xzf", archiveURL.path, "-C", extractDir.path],
            timeoutSeconds: 60
        )
        guard tarRes.exitCode == 0 else {
            throw KokoroRuntimeError.setupCommandFailed("tar", tarRes.combinedOutput)
        }

        // Locate extracted `uv` binary (usually `uv-<triple>/uv`)
        let fm = FileManager.default
        var foundUV: URL?
        if let enumerator = fm.enumerator(at: extractDir, includingPropertiesForKeys: nil) {
            while let item = enumerator.nextObject() as? URL {
                if item.lastPathComponent == "uv" {
                    foundUV = item
                    break
                }
            }
        }
        guard let extractedUV = foundUV else {
            throw KokoroRuntimeError.downloadFailed("Extracted uv archive did not contain the `uv` binary.")
        }

        try fm.createDirectory(at: binDirectory, withIntermediateDirectories: true)
        try? fm.removeItem(at: managedUVURL)
        try fm.copyItem(at: extractedUV, to: managedUVURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: managedUVURL.path)
        return managedUVURL.path
    }

    // MARK: - Step 2: Model & Voice Pack Downloads

    private func downloadModelsIfNeeded(force: Bool) async throws {
        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        if force || Self.fileSize(at: voicesFileURL) < Self.minVoicesBytes {
            try await downloadFile(
                urls: [Self.voicesPrimaryURL, Self.voicesFallbackURL],
                destination: voicesFileURL,
                minBytes: Self.minVoicesBytes,
                progressBase: 0.40,
                progressSpan: 0.08,
                label: "Kokoro 54-voice pack"
            )
        }

        if force || Self.fileSize(at: modelFileURL) < Self.minModelBytes {
            try await downloadFile(
                urls: [Self.modelPrimaryURL, Self.modelFallbackURL, Self.modelHuggingFaceFallbackURL],
                destination: fp16ModelFileURL,
                minBytes: Self.minModelBytes,
                progressBase: 0.48,
                progressSpan: 0.42,
                label: "Kokoro-82M FP16 model"
            )
        }
    }

    private func downloadFile(
        urls: [URL],
        destination: URL,
        minBytes: Int64,
        progressBase: Double,
        progressSpan: Double,
        label: String
    ) async throws {
        var lastError: Error = KokoroRuntimeError.downloadFailed("No URLs provided for \(label).")
        for url in urls {
            try Task.checkCancellation()
            do {
                try await streamDownload(
                    from: url,
                    to: destination,
                    minBytes: minBytes,
                    progressBase: progressBase,
                    progressSpan: progressSpan,
                    label: label
                )
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Streams files natively at full wire speed via `URLSessionDownloadTask` (CFNetwork direct-to-disk I/O,
    /// avoiding Swift AsyncBytes per-byte overhead which is 30-50x slower on multi-hundred-MB models).
    private final class NativeFileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let destination: URL
        private let minBytes: Int64
        private let label: String
        private let onProgress: @Sendable (Int64, Int64) -> Void
        private var continuation: CheckedContinuation<Void, Error>?
        private var session: URLSession?
        private var task: URLSessionDownloadTask?
        private var lastProgressDate = Date.distantPast
        private var finished = false

        init(
            destination: URL,
            minBytes: Int64,
            label: String,
            onProgress: @escaping @Sendable (Int64, Int64) -> Void
        ) {
            self.destination = destination
            self.minBytes = minBytes
            self.label = label
            self.onProgress = onProgress
        }

        func download(from url: URL) async throws {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 900
            config.httpMaximumConnectionsPerHost = 4

            let sess = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            var request = URLRequest(url: url)
            request.setValue("PerilApp/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
            let dlTask = sess.downloadTask(with: request)

            lock.withLock {
                self.session = sess
                self.task = dlTask
            }

            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    let shouldStart = self.lock.withLock { () -> Bool in
                        if self.finished { return false }
                        self.continuation = cont
                        return true
                    }
                    if shouldStart {
                        dlTask.resume()
                    } else {
                        cont.resume(throwing: CancellationError())
                    }
                }
            } onCancel: {
                self.cancel()
            }
        }

        private func cancel() {
            lock.lock()
            let t = task
            let s = session
            let cont = finishLocked()
            lock.unlock()
            t?.cancel()
            s?.invalidateAndCancel()
            cont?.resume(throwing: CancellationError())
        }

        private func finishLocked() -> CheckedContinuation<Void, Error>? {
            guard !finished else { return nil }
            finished = true
            let cont = continuation
            continuation = nil
            return cont
        }

        private func complete(with result: Result<Void, Error>) {
            lock.lock()
            let s = session
            let cont = finishLocked()
            lock.unlock()
            s?.finishTasksAndInvalidate()
            guard let cont else { return }
            switch result {
            case .success: cont.resume()
            case .failure(let err): cont.resume(throwing: err)
            }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let now = Date()
            lock.lock()
            let shouldEmit = now.timeIntervalSince(lastProgressDate) >= 0.15
            if shouldEmit { lastProgressDate = now }
            lock.unlock()
            if shouldEmit {
                onProgress(totalBytesWritten, totalBytesExpectedToWrite)
            }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            if let http = downloadTask.response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                complete(with: .failure(KokoroRuntimeError.downloadFailed(
                    "HTTP \(http.statusCode) while downloading \(label)."
                )))
                return
            }

            let fileSize = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard fileSize >= minBytes else {
                complete(with: .failure(KokoroRuntimeError.downloadFailed(
                    "\(label) file was unexpectedly small (\(fileSize) bytes)."
                )))
                return
            }

            do {
                let fm = FileManager.default
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: destination)
                try fm.moveItem(at: location, to: destination)
                complete(with: .success(()))
            } catch {
                complete(with: .failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error else { return }
            if (error as NSError).code == NSURLErrorCancelled {
                complete(with: .failure(CancellationError()))
            } else {
                complete(with: .failure(KokoroRuntimeError.downloadFailed(error.localizedDescription)))
            }
        }
    }

    private func streamDownload(
        from url: URL,
        to destination: URL,
        minBytes: Int64,
        progressBase: Double,
        progressSpan: Double,
        label: String
    ) async throws {
        state = .installing(step: "Downloading \(label)...", progress: progressBase)
        let downloader = NativeFileDownloader(
            destination: destination,
            minBytes: minBytes,
            label: label
        ) { [weak self] written, expected in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let frac = expected > 0 ? min(1.0, Double(written) / Double(expected)) : 0.35
                let mbDone = Double(written) / 1_048_576.0
                let stepText: String
                if expected > 0 {
                    let mbTotal = Double(expected) / 1_048_576.0
                    stepText = String(format: "Downloading %@ — %.0f / %.0f MB", label, mbDone, mbTotal)
                } else {
                    stepText = String(format: "Downloading %@ — %.0f MB", label, mbDone)
                }
                self.state = .installing(step: stepText, progress: progressBase + progressSpan * frac)
            }
        }
        try await downloader.download(from: url)
        state = .installing(step: "Downloaded \(label).", progress: progressBase + progressSpan)
    }

    // MARK: - Step 3: Embedded Local HTTP Server

    private func writeServerScript() throws {
        try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
        try Self.embeddedServerScript.write(to: serverScriptURL, atomically: true, encoding: .utf8)
    }

    private func launchManagedServer(port: Int) throws {
        stopServer()
        logBuffer = ""
        lastLogTail = ""

        let proc = Process()
        proc.executableURL = venvPythonURL
        proc.arguments = [
            "-u",
            serverScriptURL.path,
            "--host", "127.0.0.1",
            "--port", String(port),
            "--model", modelFileURL.path,
            "--voices", voicesFileURL.path,
            "--parent-pid", String(ProcessInfo.processInfo.processIdentifier)
        ]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["OMP_NUM_THREADS"] = "4"
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.logBuffer.append(chunk)
                if self.logBuffer.count > 4000 {
                    self.logBuffer = String(self.logBuffer.suffix(4000))
                }
                let lines = self.logBuffer
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                self.lastLogTail = lines.suffix(3).joined(separator: " | ")
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            pipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.serverProcess === terminated {
                    self.serverProcess = nil
                    self.managedPort = nil
                    if case .ready(let managed, _) = self.state, managed {
                        self.state = .idle
                    }
                }
            }
        }

        try proc.run()
        self.serverProcess = proc
        self.managedPort = port
    }

    // MARK: - Subprocess Helper

    private struct CommandOutput: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String

        var combinedOutput: String {
            [stderr, stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }
    }

    private static func runCommand(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) async throws -> CommandOutput {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = BasetenCLIService.defaultSearchDirectories().joined(separator: ":")
        env["NO_COLOR"] = "1"
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let gate = CompletionGate()

                let outReader = PipeCollector()
                let errReader = PipeCollector()
                stdoutPipe.fileHandleForReading.readabilityHandler = { h in
                    let d = h.availableData
                    if !d.isEmpty { outReader.append(d) }
                }
                stderrPipe.fileHandleForReading.readabilityHandler = { h in
                    let d = h.availableData
                    if !d.isEmpty { errReader.append(d) }
                }

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    if proc.isRunning { proc.terminate() }
                    if gate.claim() {
                        stdoutPipe.fileHandleForReading.readabilityHandler = nil
                        stderrPipe.fileHandleForReading.readabilityHandler = nil
                        cont.resume(throwing: KokoroRuntimeError.setupCommandFailed(
                            URL(fileURLWithPath: executablePath).lastPathComponent,
                            "Timed out after \(Int(timeoutSeconds))s."
                        ))
                    }
                }
                timer.resume()

                proc.terminationHandler = { p in
                    timer.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    let remOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let remErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remOut.isEmpty { outReader.append(remOut) }
                    if !remErr.isEmpty { errReader.append(remErr) }
                    if gate.claim() {
                        cont.resume(returning: CommandOutput(
                            exitCode: p.terminationStatus,
                            stdout: String(data: outReader.snapshot(), encoding: .utf8) ?? "",
                            stderr: String(data: errReader.snapshot(), encoding: .utf8) ?? ""
                        ))
                    }
                }

                do {
                    try proc.run()
                } catch {
                    timer.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    if gate.claim() {
                        cont.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            if proc.isRunning { proc.terminate() }
        }
    }

    private final class CompletionGate: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    private final class PipeCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        func append(_ data: Data) {
            lock.lock()
            buffer.append(data)
            lock.unlock()
        }
        func snapshot() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return buffer
        }
    }

    // MARK: - Embedded OpenAI-Compatible Local Server Script

    /// Self-contained Python stdlib HTTP server wrapping `kokoro_onnx` with:
    /// - OpenAI-compatible `/v1/audio/speech`, `/v1/audio/voices`, `/v1/models`, and `/health`
    /// - Low-latency chunked PCM16 streaming endpoint `/v1/audio/speech/stream` (`create_stream` + sentence/clause splitting)
    /// - Weighted voice blending (`am_michael(2)+bm_george(1)` or `am_michael+bm_george`)
    /// - Automatic British (`en-gb`) vs American (`en-us`) phonemizer language selection from voice prefix
    /// - Thread-safe synthesis lock (espeak-ng is not re-entrant)
    /// - Parent-PID watchdog so the server exits cleanly if Peril quits
    public static let embeddedServerScript: String = #"""
#!/usr/bin/env python3
import argparse
import asyncio
from contextlib import contextmanager
import io
import json
import os
import re
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np
import soundfile as sf
from kokoro_onnx import Kokoro


LANG_BY_PREFIX = {
    "af": "en-us",
    "am": "en-us",
    "bf": "en-gb",
    "bm": "en-gb",
    "ef": "es",
    "em": "es",
    "ff": "fr-fr",
    "hf": "hi",
    "hm": "hi",
    "if": "it",
    "im": "it",
    "jf": "ja",
    "jm": "ja",
    "pf": "pt-br",
    "pm": "pt-br",
    "zf": "cmn",
    "zm": "cmn",
}

ABBREV_RE = re.compile(
    r"\b(?:Mr|Mrs|Ms|Dr|Prof|Sr|Jr|St|Mt|Ft|Gen|Gov|Pres|Sen|Rep|Rev|Hon|Capt|Col|Lt|Sgt|No|Vol|vs|etc|Inc|Ltd|Co|U\.S|U\.K|A\.D|B\.C|e\.g|i\.e)\.$",
    re.IGNORECASE,
)


def split_stream_segments(text: str) -> list[str]:
    """Splits longer host lines into natural sentence/clause segments so chunk 1 plays immediately."""
    cleaned = re.sub(r"\s+", " ", text).strip()
    if not cleaned:
        return []
    if len(cleaned) < 55:
        return [cleaned]

    raw_parts: list[str] = []
    start = 0
    for m in re.finditer(r"([.!?;\n]+)\s+", cleaned):
        end_idx = m.end(1)
        candidate = cleaned[start:end_idx].strip()
        if not candidate:
            continue
        if m.group(1) == "." and (ABBREV_RE.search(candidate) or re.search(r"\b[A-Z]\.$", candidate)):
            continue
        raw_parts.append(candidate)
        start = m.end()
    tail = cleaned[start:].strip()
    if tail:
        raw_parts.append(tail)

    if len(raw_parts) <= 1:
        # Long single-sentence clue: split once at a natural comma/colon/dash boundary near the first half
        if len(cleaned) >= 95:
            window = cleaned[35:min(len(cleaned) - 25, 115)]
            m_clause = re.search(r"([,:—–]| - )\s+", window)
            if m_clause:
                split_at = 35 + m_clause.end(1)
                first = cleaned[:split_at].strip()
                rest = cleaned[split_at:].strip()
                if len(first) >= 24 and len(rest) >= 24:
                    return [first, rest]
        return [cleaned]

    # Merge very short fragments (< 24 chars) to preserve natural prosody
    merged: list[str] = []
    for part in raw_parts:
        if merged and len(merged[-1]) < 24:
            merged[-1] = merged[-1] + " " + part
        else:
            merged.append(part)
    if len(merged) > 1 and len(merged[-1]) < 20:
        merged[-2] = merged[-2] + " " + merged[-1]
        merged.pop()
    return merged


def samples_to_pcm16_bytes(samples) -> bytes:
    arr = np.asarray(samples, dtype=np.float32)
    if arr.ndim > 1:
        arr = arr.reshape(-1)
    if arr.size == 0:
        return b""
    clipped = np.clip(arr, -1.0, 1.0)
    return np.round(clipped * 32767.0).astype("<i2").tobytes()


def detect_lang(voice_spec: str) -> str:
    first = voice_spec.split("+")[0].strip()
    first = re.sub(r"\([^)]*\)", "", first).strip().lower()
    if len(first) >= 2 and first[:2] in LANG_BY_PREFIX:
        return LANG_BY_PREFIX[first[:2]]
    return "en-us"


def resolve_voice(kokoro: Kokoro, voice_spec: str, available_voices: list[str]):
    spec = (voice_spec or "am_michael").strip()
    if not spec:
        spec = "am_michael"
    if "+" not in spec and "(" not in spec:
        if spec in available_voices:
            return spec
        for v in available_voices:
            if v.lower() == spec.lower():
                return v
        return "am_michael" if "am_michael" in available_voices else available_voices[0]

    # Parse weighted blends like `am_michael(2)+bm_george(1)` or `am_michael+bm_george`
    parts = [p.strip() for p in spec.split("+") if p.strip()]
    weighted = []
    total_w = 0.0
    for part in parts:
        m = re.match(r"^([A-Za-z0-9_]+)(?:\(([0-9]*\.?[0-9]+)\))?$", part)
        if not m:
            continue
        v_name = m.group(1)
        weight = float(m.group(2)) if m.group(2) else 1.0
        if weight <= 0:
            continue
        matched = None
        for v in available_voices:
            if v.lower() == v_name.lower():
                matched = v
                break
        if matched:
            weighted.append((matched, weight))
            total_w += weight

    if not weighted or total_w <= 0:
        return "am_michael" if "am_michael" in available_voices else available_voices[0]

    if len(weighted) == 1:
        return weighted[0][0]

    blended = None
    for v_name, weight in weighted:
        vec = np.asarray(kokoro.get_voice_style(v_name), dtype=np.float32) * (weight / total_w)
        blended = vec if blended is None else (blended + vec)
    return blended


def start_parent_watchdog(parent_pid: int, server: ThreadingHTTPServer):
    if parent_pid <= 1:
        return

    def _watch():
        while True:
            time.sleep(2.0)
            try:
                os.kill(parent_pid, 0)
            except OSError:
                try:
                    server.shutdown()
                except Exception:
                    pass
                os._exit(0)

    t = threading.Thread(target=_watch, daemon=True)
    t.start()


class PrioritySynthLock:
    """Thread-safe lock that lets live streaming speech cut ahead of background prefetch requests."""

    def __init__(self):
        self._cond = threading.Condition()
        self._busy = False
        self._live_waiters = 0

    @contextmanager
    def acquire_live(self):
        with self._cond:
            self._live_waiters += 1
            try:
                while self._busy:
                    self._cond.wait()
                self._busy = True
            finally:
                self._live_waiters -= 1
        try:
            yield
        finally:
            with self._cond:
                self._busy = False
                self._cond.notify_all()

    @contextmanager
    def acquire_background(self):
        with self._cond:
            while self._busy or self._live_waiters > 0:
                self._cond.wait()
            self._busy = True
        try:
            yield
        finally:
            with self._cond:
                self._busy = False
                self._cond.notify_all()


def make_handler(kokoro: Kokoro, voices: list[str], synth_lock: PrioritySynthLock):
    class KokoroHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):
            # Keep stdout/stderr quiet unless an error happens
            pass

        def _send_json(self, code: int, obj: dict):
            raw = json.dumps(obj).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self):
            path = self.path.split("?")[0].rstrip("/") or "/"
            if path in ("/", "/health"):
                self._send_json(200, {"status": "ok", "engine": "peril-kokoro-onnx", "streaming": True, "voices": len(voices)})
            elif path == "/v1/models":
                self._send_json(200, {"object": "list", "data": [{"id": "kokoro", "object": "model"}]})
            elif path == "/v1/audio/voices":
                self._send_json(200, {"voices": voices})
            else:
                self._send_json(404, {"error": f"Not found: {path}"})

        def _parse_speech_request(self):
            try:
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length) if length > 0 else b"{}"
                payload = json.loads(raw.decode("utf-8"))
            except Exception as exc:
                self._send_json(400, {"error": f"Invalid JSON: {exc}"})
                return None

            text = str(payload.get("input", "")).strip()
            if not text:
                self._send_json(400, {"error": "Missing input text"})
                return None

            voice_spec = str(payload.get("voice", "am_michael")).strip()
            try:
                speed = float(payload.get("speed", 1.0))
            except Exception:
                speed = 1.0
            speed = max(0.5, min(2.0, speed))
            lang = str(payload.get("lang", "")).strip() or detect_lang(voice_spec)
            return text, voice_spec, speed, lang

        def _handle_speech_stream(self, text: str, voice_spec: str, speed: float, lang: str):
            headers_sent = False

            def write_chunk(pcm_bytes: bytes, sample_rate: int):
                nonlocal headers_sent
                if not pcm_bytes:
                    return
                if not headers_sent:
                    self.send_response(200)
                    self.send_header("Content-Type", "application/octet-stream")
                    self.send_header("Transfer-Encoding", "chunked")
                    self.send_header("X-Sample-Rate", str(sample_rate))
                    self.send_header("X-Channels", "1")
                    self.send_header("X-Sample-Format", "pcm_s16le")
                    self.send_header("X-Engine", "peril-kokoro-onnx")
                    self.send_header("Connection", "close")
                    self.end_headers()
                    headers_sent = True
                chunk_header = f"{len(pcm_bytes):x}\r\n".encode("ascii")
                self.wfile.write(chunk_header + pcm_bytes + b"\r\n")
                self.wfile.flush()

            try:
                voice_val = resolve_voice(kokoro, voice_spec, voices)
                segments = split_stream_segments(text)

                async def _stream_all():
                    for seg in segments:
                        if hasattr(kokoro, "create_stream"):
                            stream = kokoro.create_stream(seg, voice=voice_val, speed=speed, lang=lang)
                            async for samples, sr in stream:
                                write_chunk(samples_to_pcm16_bytes(samples), int(sr))
                        else:
                            samples, sr = kokoro.create(seg, voice=voice_val, speed=speed, lang=lang)
                            write_chunk(samples_to_pcm16_bytes(samples), int(sr))

                with synth_lock.acquire_live():
                    loop = asyncio.new_event_loop()
                    try:
                        loop.run_until_complete(_stream_all())
                    finally:
                        loop.close()

                if headers_sent:
                    self.wfile.write(b"0\r\n\r\n")
                    self.wfile.flush()
                else:
                    self._send_json(500, {"error": "No audio generated"})
            except (BrokenPipeError, ConnectionResetError, OSError):
                # Client cancelled playback mid-stream (e.g. player buzzed in)
                return
            except Exception as exc:
                if not headers_sent:
                    self._send_json(500, {"error": str(exc)})

        def do_POST(self):
            path = self.path.split("?")[0].rstrip("/")
            if path not in ("/v1/audio/speech", "/v1/audio/speech/stream"):
                self._send_json(404, {"error": f"Not found: {path}"})
                return

            parsed = self._parse_speech_request()
            if parsed is None:
                return
            text, voice_spec, speed, lang = parsed

            if path == "/v1/audio/speech/stream":
                self._handle_speech_stream(text, voice_spec, speed, lang)
                return

            try:
                voice_val = resolve_voice(kokoro, voice_spec, voices)
                with synth_lock.acquire_background():
                    samples, sample_rate = kokoro.create(text, voice=voice_val, speed=speed, lang=lang)
                buf = io.BytesIO()
                sf.write(buf, samples, sample_rate, format="WAV", subtype="PCM_16")
                audio_bytes = buf.getvalue()
            except Exception as exc:
                self._send_json(500, {"error": str(exc)})
                return

            self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.send_header("Content-Length", str(len(audio_bytes)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(audio_bytes)

    return KokoroHandler


def main():
    parser = argparse.ArgumentParser(description="Peril local Kokoro-ONNX OpenAI-compatible TTS server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8880)
    parser.add_argument("--model", required=True)
    parser.add_argument("--voices", required=True)
    parser.add_argument("--parent-pid", type=int, default=0)
    args = parser.parse_args()

    print(f"Loading Kokoro-ONNX model from {args.model}...", flush=True)
    kokoro = Kokoro(args.model, args.voices)
    voices = sorted(list(kokoro.get_voices()))
    synth_lock = PrioritySynthLock()

    server = ThreadingHTTPServer((args.host, args.port), make_handler(kokoro, voices, synth_lock))
    start_parent_watchdog(args.parent_pid, server)
    print(f"Peril Kokoro-ONNX server listening on http://{args.host}:{args.port} ({len(voices)} voices)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
"""#
}
