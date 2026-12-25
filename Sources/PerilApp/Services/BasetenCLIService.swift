import AppKit
import Foundation

public struct BasetenCLIAuthStatus: Sendable, Equatable {
    public let isInstalled: Bool
    public let binaryPath: String?
    public let isAuthenticated: Bool
    public let summary: String

    public init(isInstalled: Bool, binaryPath: String?, isAuthenticated: Bool, summary: String) {
        self.isInstalled = isInstalled
        self.binaryPath = binaryPath
        self.isAuthenticated = isAuthenticated
        self.summary = summary
    }
}

public enum BasetenCLIError: LocalizedError, Sendable {
    case cliNotInstalled
    case homebrewNotInstalled
    case commandFailed(String, Int32, String)
    case cancelled
    case timedOut(String)

    public var errorDescription: String? {
        switch self {
        case .cliNotInstalled:
            return "Baseten CLI (`baseten`) is not installed. Click Install via Homebrew or visit docs.baseten.co."
        case .homebrewNotInstalled:
            return "Homebrew (`brew`) was not found on this Mac. Install Homebrew at https://brew.sh first, or paste a Baseten API key below."
        case .commandFailed(let cmd, let code, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "`\(cmd)` failed with exit code \(code)." : trimmed
        case .cancelled:
            return "Baseten CLI action was cancelled."
        case .timedOut(let cmd):
            return "`\(cmd)` timed out."
        }
    }
}

/// Wraps the official Baseten CLI (`basetenlabs/baseten-cli`) to support:
/// - One-click Homebrew installation (`brew tap basetenlabs/baseten`, `brew trust`, `brew install baseten`)
/// - Browser OAuth login (`baseten auth login --web`) & status checking (`baseten auth status`)
/// - Zero-API-key Model API discovery (`baseten model-api list --output json`)
/// - Direct inference via stdin (`baseten model-api predict --file - --output json`) for both text & multimodal `audio_url`
public final class BasetenCLIService: Sendable {
    public init() {}

    // MARK: - Binary Discovery (GUI .app safe)

    public static func defaultSearchDirectories(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environmentPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> [String] {
        var dirs: [String] = []
        if let envPath = environmentPath, !envPath.isEmpty {
            dirs.append(contentsOf: envPath.split(separator: ":").map(String.init))
        }
        let standard = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            homeDirectory.appendingPathComponent(".local/bin").path,
            homeDirectory.appendingPathComponent(".cargo/bin").path,
            "/usr/bin",
            "/bin"
        ]
        for dir in standard where !dirs.contains(dir) {
            dirs.append(dir)
        }
        return dirs
    }

    public static func findBinary(
        named name: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environmentPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> String? {
        let fm = FileManager.default
        for dir in defaultSearchDirectories(homeDirectory: homeDirectory, environmentPath: environmentPath) {
            let candidate = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func findBasetenBinary() -> String? {
        findBinary(named: "baseten")
    }

    public static func findHomebrewBinary() -> String? {
        findBinary(named: "brew")
    }

    private static func enrichedEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let mergedPath = defaultSearchDirectories().joined(separator: ":")
        env["PATH"] = mergedPath
        env["NO_COLOR"] = "1"
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        return env
    }

    // MARK: - Pure Output Parsers (Unit-Testable)

    public static func extractFirstHTTPSURL(from text: String) -> URL? {
        guard let regex = try? NSRegularExpression(pattern: #"https://[^\s"'<>)\]]+"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let swiftRange = Range(match.range, in: text) else {
            return nil
        }
        var raw = String(text[swiftRange])
        while let last = raw.last, [".", ",", ";", ":"].contains(last) {
            raw.removeLast()
        }
        return URL(string: raw)
    }

    public static func parseAuthStatusOutput(
        binaryPath: String,
        exitCode: Int32,
        stdout: String,
        stderr: String
    ) -> BasetenCLIAuthStatus {
        let combined = [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let lower = combined.lowercased()
        let clearlyUnauth = lower.contains("not logged in")
            || lower.contains("not authenticated")
            || lower.contains("no credentials")
            || lower.contains("unauthenticated")
            || lower.contains("run `baseten auth login`")
        let isAuthed = (exitCode == 0) && !clearlyUnauth
        let firstLine = combined
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        let summary = isAuthed
            ? (firstLine ?? "Authenticated via Baseten CLI")
            : (firstLine ?? "Baseten CLI installed — click Sign in to connect your workspace.")
        return BasetenCLIAuthStatus(
            isInstalled: true,
            binaryPath: binaryPath,
            isAuthenticated: isAuthed,
            summary: summary
        )
    }

    /// Parses JSON returned by `baseten model-api list --output json` into sorted model slugs.
    public static func parseModelListJSON(_ data: Data) -> [String] {
        guard let rawObj = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        func extractSlug(from item: Any) -> String? {
            if let s = item as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            if let dict = item as? [String: Any] {
                for key in ["slug", "model", "name", "id", "model_name"] {
                    if let val = dict[key] as? String {
                        let t = val.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { return t }
                    }
                }
            }
            return nil
        }

        var slugs: [String] = []
        if let arr = rawObj as? [Any] {
            slugs = arr.compactMap(extractSlug)
        } else if let root = rawObj as? [String: Any] {
            for arrayKey in ["items", "models", "data", "model_apis"] {
                if let arr = root[arrayKey] as? [Any] {
                    slugs = arr.compactMap(extractSlug)
                    if !slugs.isEmpty { break }
                }
            }
        }
        return Array(Set(slugs)).sorted()
    }

    // MARK: - High-Level CLI Operations

    public func checkAuthStatus() async -> BasetenCLIAuthStatus {
        guard let bin = Self.findBasetenBinary() else {
            return BasetenCLIAuthStatus(
                isInstalled: false,
                binaryPath: nil,
                isAuthenticated: false,
                summary: "Baseten CLI not installed."
            )
        }
        do {
            let res = try await runProcess(executablePath: bin, arguments: ["auth", "status"], timeoutSeconds: 10)
            return Self.parseAuthStatusOutput(
                binaryPath: bin,
                exitCode: res.exitCode,
                stdout: String(data: res.stdout, encoding: .utf8) ?? "",
                stderr: String(data: res.stderr, encoding: .utf8) ?? ""
            )
        } catch {
            return BasetenCLIAuthStatus(
                isInstalled: true,
                binaryPath: bin,
                isAuthenticated: false,
                summary: error.localizedDescription
            )
        }
    }

    /// Installs the official Baseten CLI via Homebrew (`tap` -> best-effort `trust` -> `install`).
    public func installViaHomebrew(onProgress: (@Sendable (String) -> Void)? = nil) async throws -> String {
        guard let brew = Self.findHomebrewBinary() else {
            throw BasetenCLIError.homebrewNotInstalled
        }

        onProgress?("Adding Homebrew tap basetenlabs/baseten...")
        let tap = try await runProcess(executablePath: brew, arguments: ["tap", "basetenlabs/baseten"], timeoutSeconds: 120)
        if tap.exitCode != 0 {
            let err = String(data: tap.stderr, encoding: .utf8) ?? String(data: tap.stdout, encoding: .utf8) ?? ""
            throw BasetenCLIError.commandFailed("brew tap basetenlabs/baseten", tap.exitCode, err)
        }

        onProgress?("Trusting baseten formula...")
        // `brew trust` is required on newer Homebrew versions for signed formulae; ignore gracefully if unsupported.
        _ = try? await runProcess(
            executablePath: brew,
            arguments: ["trust", "--formula", "basetenlabs/baseten/baseten"],
            timeoutSeconds: 30
        )

        onProgress?("Installing baseten CLI via Homebrew...")
        let install = try await runProcess(
            executablePath: brew,
            arguments: ["install", "basetenlabs/baseten/baseten"],
            timeoutSeconds: 240
        )
        if install.exitCode != 0 {
            let err = String(data: install.stderr, encoding: .utf8) ?? String(data: install.stdout, encoding: .utf8) ?? ""
            throw BasetenCLIError.commandFailed("brew install baseten", install.exitCode, err)
        }

        guard let installedBin = Self.findBasetenBinary() else {
            throw BasetenCLIError.commandFailed("brew install baseten", 1, "Installed via Homebrew, but `baseten` binary was not found on PATH.")
        }
        return installedBin
    }

    /// Runs `baseten auth login --web`, opening any printed browser OAuth URL automatically.
    public func loginWithBrowser(onStatus: (@Sendable (String) -> Void)? = nil) async throws -> BasetenCLIAuthStatus {
        guard let bin = Self.findBasetenBinary() else {
            throw BasetenCLIError.cliNotInstalled
        }

        onStatus?("Starting Baseten CLI browser login...")
        let openedURLs = LockedURLSet()

        let handleChunk: @Sendable (String) -> Void = { chunk in
            if let url = Self.extractFirstHTTPSURL(from: chunk), openedURLs.insert(url.absoluteString) {
                Task { @MainActor in
                    NSWorkspace.shared.open(url)
                }
                onStatus?("Opened Baseten sign-in in your browser — approve access to finish.")
            } else {
                let line = chunk
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .last(where: { !$0.isEmpty })
                if let line {
                    onStatus?(line)
                }
            }
        }

        var result = try await runProcess(
            executablePath: bin,
            arguments: ["auth", "login", "--web"],
            timeoutSeconds: 180,
            onOutputChunk: handleChunk
        )

        // Fallback if a CLI build accepts `baseten auth login` without `--web`
        if result.exitCode != 0 {
            let errText = (String(data: result.stderr, encoding: .utf8) ?? "") + (String(data: result.stdout, encoding: .utf8) ?? "")
            if errText.lowercased().contains("unknown flag") || errText.lowercased().contains("no such option") {
                result = try await runProcess(
                    executablePath: bin,
                    arguments: ["auth", "login"],
                    timeoutSeconds: 180,
                    onOutputChunk: handleChunk
                )
            }
        }

        if result.exitCode != 0 {
            let detail = String(data: result.stderr, encoding: .utf8) ?? String(data: result.stdout, encoding: .utf8) ?? ""
            throw BasetenCLIError.commandFailed("baseten auth login", result.exitCode, detail)
        }

        return await checkAuthStatus()
    }

    /// Queries available Model APIs via `baseten model-api list --output json` using the CLI's own OAuth session.
    public func listModels() async throws -> [String] {
        guard let bin = Self.findBasetenBinary() else {
            throw BasetenCLIError.cliNotInstalled
        }
        let res = try await runProcess(
            executablePath: bin,
            arguments: ["model-api", "list", "--output", "json"],
            timeoutSeconds: 20
        )
        guard res.exitCode == 0 else {
            let err = String(data: res.stderr, encoding: .utf8) ?? String(data: res.stdout, encoding: .utf8) ?? ""
            throw BasetenCLIError.commandFailed("baseten model-api list", res.exitCode, err)
        }
        return Self.parseModelListJSON(res.stdout)
    }

    /// Pipes an OpenAI-compatible JSON payload (text OR multimodal `audio_url`) into
    /// `baseten model-api predict --file - --output json`, reusing the CLI's own OAuth session.
    public func predictModelAPI(payloadData: Data, timeoutSeconds: TimeInterval = 75) async throws -> Data {
        guard let bin = Self.findBasetenBinary() else {
            throw BasetenCLIError.cliNotInstalled
        }
        let res = try await runProcess(
            executablePath: bin,
            arguments: ["model-api", "predict", "--file", "-", "--output", "json"],
            stdinData: payloadData,
            timeoutSeconds: timeoutSeconds
        )
        guard res.exitCode == 0 else {
            let err = String(data: res.stderr, encoding: .utf8) ?? String(data: res.stdout, encoding: .utf8) ?? ""
            throw BasetenCLIError.commandFailed("baseten model-api predict", res.exitCode, err)
        }
        return res.stdout
    }

    // MARK: - Subprocess Execution (Deadlock-Free Pipe Draining + Cancellation)

    private struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
    }

    private func runProcess(
        executablePath: String,
        arguments: [String],
        stdinData: Data? = nil,
        timeoutSeconds: TimeInterval,
        onOutputChunk: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        proc.environment = Self.enrichedEnvironment()

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let stdinPipe: Pipe? = stdinData != nil ? Pipe() : nil
        if let stdinPipe {
            proc.standardInput = stdinPipe
        }

        let box = ProcessOutputAccumulator()
        let cmdLabel = ([URL(fileURLWithPath: executablePath).lastPathComponent] + arguments).joined(separator: " ")

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumeGate = ResumeGate()

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else {
                        handle.readabilityHandler = nil
                        return
                    }
                    box.appendStdout(chunk)
                    if let cb = onOutputChunk, let text = String(data: chunk, encoding: .utf8) {
                        cb(text)
                    }
                }

                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else {
                        handle.readabilityHandler = nil
                        return
                    }
                    box.appendStderr(chunk)
                    if let cb = onOutputChunk, let text = String(data: chunk, encoding: .utf8) {
                        cb(text)
                    }
                }

                proc.terminationHandler = { finishedProc in
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    let remOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remOut.isEmpty { box.appendStdout(remOut) }
                    let remErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remErr.isEmpty { box.appendStderr(remErr) }

                    if resumeGate.claim() {
                        let (out, err) = box.snapshot()
                        continuation.resume(returning: ProcessResult(
                            exitCode: finishedProc.terminationStatus,
                            stdout: out,
                            stderr: err
                        ))
                    }
                }

                do {
                    try proc.run()
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    if resumeGate.claim() {
                        continuation.resume(throwing: BasetenCLIError.commandFailed(cmdLabel, -1, error.localizedDescription))
                    }
                    return
                }

                if let stdinPipe, let data = stdinData {
                    DispatchQueue.global(qos: .userInitiated).async {
                        stdinPipe.fileHandleForWriting.write(data)
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                }

                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                    if resumeGate.claim() {
                        if proc.isRunning { proc.terminate() }
                        continuation.resume(throwing: BasetenCLIError.timedOut(cmdLabel))
                    }
                }
            }
        } onCancel: {
            if proc.isRunning {
                proc.terminate()
            }
        }
    }
}

private final class ProcessOutputAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()

    func appendStdout(_ data: Data) {
        lock.lock()
        stdout.append(data)
        lock.unlock()
    }

    func appendStderr(_ data: Data) {
        lock.lock()
        stderr.append(data)
        lock.unlock()
    }

    func snapshot() -> (Data, Data) {
        lock.lock()
        defer { lock.unlock() }
        return (stdout, stderr)
    }
}

private final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}

private final class LockedURLSet: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = Set<String>()

    func insert(_ value: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return seen.insert(value).inserted
    }
}
