import Foundation
import Network
@preconcurrency import Security

/// Generates and caches a local self-signed TLS certificate (with SAN for the current LAN IP)
/// so iOS Safari and Android Chrome can enable live microphone access over Wi-Fi via HTTPS/WSS.
public enum TLSManager {
    public struct TLSBundle: @unchecked Sendable {
        public let identity: SecIdentity
        public let certificateDER: Data
        public let ipAddress: String
    }

    public static func loadOrCreateTLSIdentity(directory: URL, lanIP: String) -> TLSBundle? {
        let p12URL = directory.appendingPathComponent("peril-\(lanIP).p12")
        let crtURL = directory.appendingPathComponent("peril-\(lanIP).crt")
        let keyURL = directory.appendingPathComponent("peril-\(lanIP).key")
        let cnfURL = directory.appendingPathComponent("peril-\(lanIP).cnf")
        let password = "peril-local-tls"

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if !FileManager.default.fileExists(atPath: p12URL.path) || !FileManager.default.fileExists(atPath: crtURL.path) {
            guard generateSelfSignedCert(ip: lanIP, cnfURL: cnfURL, keyURL: keyURL, crtURL: crtURL, p12URL: p12URL, password: password) else {
                return nil
            }
        }

        guard let p12Data = try? Data(contentsOf: p12URL),
              let crtData = try? Data(contentsOf: crtURL) else {
            return nil
        }

        // Load identity strictly in process memory so macOS NEVER imports "Imported Private Key"
        // into the user's login keychain or prompts for their login keychain password!
        var options: [String: Any] = [kSecImportExportPassphrase as String: password]
        if #available(macOS 15.0, *) {
            options[kSecImportToMemoryOnly as String] = true
        }
        var items: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let array = items as? [[String: Any]],
              let first = array.first,
              let identityObj = first[kSecImportItemIdentity as String] else {
            return nil
        }

        let identity = identityObj as! SecIdentity
        return TLSBundle(identity: identity, certificateDER: crtData, ipAddress: lanIP)
    }

    public static func makeTLSParameters(identity: SecIdentity) -> NWParameters {
        let tlsOptions = NWProtocolTLS.Options()
        if let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
        }
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        return NWParameters(tls: tlsOptions, tcp: tcpOptions)
    }

    private static func findOpenSSL() -> String? {
        let candidates = ["/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "/usr/bin/openssl"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func generateSelfSignedCert(
        ip: String,
        cnfURL: URL,
        keyURL: URL,
        crtURL: URL,
        p12URL: URL,
        password: String
    ) -> Bool {
        guard let openssl = findOpenSSL() else { return false }

        let hostName = ProcessInfo.processInfo.hostName
        let config = """
        [req]
        default_bits = 2048
        prompt = no
        default_md = sha256
        distinguished_name = dn
        x509_extensions = v3_ext

        [dn]
        CN = Peril Local Host (\(ip))
        O = Peril Trivia

        [v3_ext]
        basicConstraints = critical,CA:FALSE
        keyUsage = critical,digitalSignature,keyEncipherment
        extendedKeyUsage = serverAuth
        subjectAltName = @alt_names

        [alt_names]
        IP.1 = \(ip)
        IP.2 = 127.0.0.1
        DNS.1 = localhost
        DNS.2 = \(hostName)
        """

        do {
            try config.write(to: cnfURL, atomically: true, encoding: .utf8)
        } catch {
            return false
        }

        // Step 1: Generate self-signed X.509 cert + private key
        guard runProcess(openssl, args: [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", keyURL.path,
            "-out", crtURL.path,
            "-days", "365",
            "-config", cnfURL.path
        ]) else { return false }

        // Step 2: Export PKCS#12 (try -legacy first for OpenSSL 3 + macOS Security.framework compatibility, fallback without -legacy)
        if runProcess(openssl, args: [
            "pkcs12", "-export", "-legacy",
            "-out", p12URL.path,
            "-inkey", keyURL.path,
            "-in", crtURL.path,
            "-passout", "pass:\(password)"
        ]) {
            return true
        }

        return runProcess(openssl, args: [
            "pkcs12", "-export",
            "-out", p12URL.path,
            "-inkey", keyURL.path,
            "-in", crtURL.path,
            "-passout", "pass:\(password)"
        ])
    }

    private static func runProcess(_ path: String, args: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }
}
