import Foundation

struct SmokeFailure: Error {
    let message: String
}

func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw SmokeFailure(message: message) }
}

func verifyApp(at app: URL) async throws {
    guard let bundle = Bundle(url: app) else { throw SmokeFailure(message: "Invalid Peril application bundle.") }
    for key in ["NSSpeechRecognitionUsageDescription", "NSMicrophoneUsageDescription"] {
        let usage = bundle.object(forInfoDictionaryKey: key) as? String
        try check(usage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  "Packaged app is missing its \(key).")
    }
    let resources = app.appendingPathComponent("Contents/Resources/Peril_PerilApp.bundle")
    guard let fontURL = Bundle(url: resources)?.url(forResource: "Fraunces", withExtension: "ttf") else {
        throw SmokeFailure(message: "Packaged app is missing the Fraunces font.")
    }
    let expectedFont = try Data(contentsOf: fontURL)
    try check(expectedFont.prefix(4) == Data([0, 1, 0, 0]), "Packaged font is not TrueType.")

    let fileManager = FileManager.default
    let home = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? fileManager.removeItem(at: home) }
    let support = home.appendingPathComponent("Library/Application Support/Peril", isDirectory: true)
    try fileManager.createDirectory(at: support, withIntermediateDirectories: true)
    let port = Int.random(in: 30_000...55_000)
    let settings = try JSONSerialization.data(withJSONObject: [
        "httpPort": port, "httpsPort": port + 1, "hostedJoinEnabled": false,
        "hostVoiceEnabled": false, "soundEffectsEnabled": false, "lobbyMusicEnabled": false
    ])
    try settings.write(to: support.appendingPathComponent("settings.json"))

    let process = Process()
    process.executableURL = app.appendingPathComponent("Contents/MacOS/Peril")
    // Process is launched by the test runner, outside a user’s LaunchServices session.
    process.arguments = ["--skip-startup-speech-permission"]
    process.currentDirectoryURL = home
    process.environment = ProcessInfo.processInfo.environment.merging(
        ["CFFIXED_USER_HOME": home.path], uniquingKeysWith: { _, value in value }
    )
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let clock = ContinuousClock()
    let launchedAt = clock.now
    try process.run()
    defer {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 4
    config.timeoutIntervalForResource = 8
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let root = URL(string: "http://127.0.0.1:\(port)")!
    let readyURL = root.appendingPathComponent("health")
    let deadline = Date().addingTimeInterval(25)
    var ready = false
    while !ready, Date() < deadline {
        try check(process.isRunning, "Packaged app exited before the server was ready.")
        if let (_, response) = try? await session.data(from: readyURL),
           (response as? HTTPURLResponse)?.statusCode == 200 {
            ready = true
        } else {
            try await Task.sleep(for: .milliseconds(200))
        }
    }
    try check(ready, "Packaged app did not start its local server.")

    let socket = session.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/ws")!)
    let socketTimeout = DispatchWorkItem { socket.cancel(with: .goingAway, reason: nil) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: socketTimeout)
    defer {
        socketTimeout.cancel()
        socket.cancel(with: .normalClosure, reason: nil)
    }
    socket.resume()
    try await socket.send(.string(#"{"type":"fetch_asset","reqId":"smoke-font","path":"/fraunces.ttf"}"#))
    var socketFont: Data?
    for _ in 0..<12 {
        guard case .string(let text) = try await socket.receive(),
              let reply = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              reply["reqId"] as? String == "smoke-font" else { continue }
        try check(reply["mimeType"] as? String == "font/ttf", "Asset reply did not contain a TrueType font.")
        socketFont = (reply["dataBase64"] as? String).flatMap { Data(base64Encoded: $0) }
        break
    }
    try check(socketFont == expectedFont, "Packaged app did not send the bundled font over its asset channel.")

    let (font, response) = try await session.data(from: root.appendingPathComponent("fraunces.ttf"))
    try check((response as? HTTPURLResponse)?.statusCode == 200 && font == expectedFont,
              "HTTP did not serve the bundled font.")
    try await clock.sleep(until: launchedAt + .seconds(4))
    let (_, health) = try await session.data(from: readyURL)
    try check(process.isRunning && (health as? HTTPURLResponse)?.statusCode == 200,
              "Packaged app exited after launch.")
}

guard CommandLine.arguments.count == 2 else {
    print("Usage: swift scripts/smoke-test-app.swift path/to/Peril.app")
    exit(2)
}

do {
    try await verifyApp(at: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
    print("Packaged app served Fraunces over WebSocket and HTTP.")
} catch {
    print("Packaged app smoke test failed: \((error as? SmokeFailure)?.message ?? error.localizedDescription)")
    exit(1)
}
