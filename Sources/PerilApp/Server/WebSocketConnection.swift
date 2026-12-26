import CryptoKit
import Foundation
import Network

/// Shared transport abstraction for both local LAN WebSocket connections and
/// hosted Direct-LAN WebRTC / Cloudflare fallback peer sessions.
public protocol GameClientSession: AnyObject, Sendable {
    var id: String { get }
    var boundPlayerId: String? { get set }
    var isTVClient: Bool { get set }
    var isHostClient: Bool { get set }
    func sendWebSocketText(_ text: String)
    func close()
}

/// Lightweight RFC 6455 WebSocket + HTTP/1.1 connection handler over Apple Network.framework.
/// Supports both plain TCP (HTTP+WS) and TLS (HTTPS+WSS) on the exact same port.
public final class ClientConnection: GameClientSession, @unchecked Sendable {
    public let id: String = UUID().uuidString
    public let connection: NWConnection
    public private(set) var isWebSocket: Bool = false

    private let metaLock = NSLock()
    private var _boundPlayerId: String?
    private var _isTVClient: Bool = false
    private var _isHostClient: Bool = false

    public var boundPlayerId: String? {
        get { metaLock.lock(); defer { metaLock.unlock() }; return _boundPlayerId }
        set { metaLock.lock(); _boundPlayerId = newValue; metaLock.unlock() }
    }

    public var isTVClient: Bool {
        get { metaLock.lock(); defer { metaLock.unlock() }; return _isTVClient }
        set { metaLock.lock(); _isTVClient = newValue; metaLock.unlock() }
    }

    public var isHostClient: Bool {
        get { metaLock.lock(); defer { metaLock.unlock() }; return _isHostClient }
        set { metaLock.lock(); _isHostClient = newValue; metaLock.unlock() }
    }

    private let queue: DispatchQueue
    private var readBuffer = Data()
    private var pendingHTTPRequest: HTTPRequest?
    private var pendingContentLength: Int = 0
    private var fragmentedMessage = Data()
    private var fragmentedOpcode: UInt8 = 0

    private let onHTTPRequest: @Sendable (ClientConnection, HTTPRequest) -> Void
    private let onWebSocketOpen: @Sendable (ClientConnection) -> Void
    private let onWebSocketText: @Sendable (ClientConnection, String) -> Void
    private let onClose: @Sendable (ClientConnection) -> Void

    public struct HTTPRequest: Sendable {
        public let method: String
        public let path: String
        public let queryItems: [String: String]
        public let headers: [String: String]
        public let body: Data
        public let isLoopbackPeer: Bool

        public init(
            method: String,
            path: String,
            queryItems: [String: String] = [:],
            headers: [String: String] = [:],
            body: Data = Data(),
            isLoopbackPeer: Bool = false
        ) {
            self.method = method
            self.path = path
            self.queryItems = queryItems
            self.headers = headers
            self.body = body
            self.isLoopbackPeer = isLoopbackPeer
        }
    }

    public var isLoopbackPeer: Bool {
        switch connection.endpoint {
        case .hostPort(let host, _):
            switch host {
            case .ipv4(let addr):
                let raw = addr.rawValue
                return raw.count >= 1 && raw[raw.startIndex] == 127
            case .ipv6(let addr):
                let raw = addr.rawValue
                // ::1
                if raw.count == 16 && raw.prefix(15).allSatisfy({ $0 == 0 }) && raw[raw.index(raw.startIndex, offsetBy: 15)] == 1 {
                    return true
                }
                // ::ffff:127.x.x.x (IPv4-mapped IPv6 loopback)
                if raw.count == 16
                    && raw.prefix(10).allSatisfy({ $0 == 0 })
                    && raw[raw.index(raw.startIndex, offsetBy: 10)] == 0xff
                    && raw[raw.index(raw.startIndex, offsetBy: 11)] == 0xff
                    && raw[raw.index(raw.startIndex, offsetBy: 12)] == 127 {
                    return true
                }
                return false
            case .name(let name, _):
                let lower = name.lowercased()
                return lower == "localhost" || lower == "127.0.0.1" || lower == "::1"
            @unknown default:
                return false
            }
        default:
            return false
        }
    }

    public init(
        connection: NWConnection,
        queue: DispatchQueue,
        onHTTPRequest: @escaping @Sendable (ClientConnection, HTTPRequest) -> Void,
        onWebSocketOpen: @escaping @Sendable (ClientConnection) -> Void,
        onWebSocketText: @escaping @Sendable (ClientConnection, String) -> Void,
        onClose: @escaping @Sendable (ClientConnection) -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.onHTTPRequest = onHTTPRequest
        self.onWebSocketOpen = onWebSocketOpen
        self.onWebSocketText = onWebSocketText
        self.onClose = onClose
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.onClose(self)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveLoop()
    }

    public func close() {
        connection.cancel()
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            if let data = content, !data.isEmpty {
                self.readBuffer.append(data)
                self.processBuffer()
            }
            if isComplete || error != nil {
                self.onClose(self)
                self.connection.cancel()
                return
            }
            self.receiveLoop()
        }
    }

    private func processBuffer() {
        if !isWebSocket {
            // If we already parsed HTTP headers for a POST/PUT request, wait until the full Content-Length body arrives.
            if let pending = pendingHTTPRequest {
                if readBuffer.count >= pendingContentLength {
                    let bodyData = readBuffer.subdata(in: 0..<pendingContentLength)
                    readBuffer.removeSubrange(0..<pendingContentLength)
                    pendingHTTPRequest = nil
                    pendingContentLength = 0
                    let completed = HTTPRequest(
                        method: pending.method,
                        path: pending.path,
                        queryItems: pending.queryItems,
                        headers: pending.headers,
                        body: bodyData,
                        isLoopbackPeer: pending.isLoopbackPeer
                    )
                    onHTTPRequest(self, completed)
                }
                return
            }

            // Wait until full HTTP header terminator \r\n\r\n arrives
            let delimiter = Data("\r\n\r\n".utf8)
            guard let range = readBuffer.range(of: delimiter) else { return }
            let headerData = readBuffer.subdata(in: 0..<range.lowerBound)
            readBuffer.removeSubrange(0..<range.upperBound)

            guard let headerStr = String(data: headerData, encoding: .utf8),
                  let request = Self.parseHTTPRequest(headerStr, isLoopbackPeer: isLoopbackPeer) else {
                sendHTTPResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
                return
            }

            if request.headers["upgrade"]?.lowercased() == "websocket",
               let wsKey = request.headers["sec-websocket-key"] {
                performWebSocketHandshake(key: wsKey)
                isWebSocket = true
                onWebSocketOpen(self)
                if !readBuffer.isEmpty {
                    parseWebSocketFrames()
                }
            } else {
                let contentLength = Int(request.headers["content-length"] ?? "") ?? 0
                let maxBodyBytes = 4 * 1024 * 1024 // 4 MB safety cap (plenty for 61-clue board JSON)
                if contentLength > maxBodyBytes {
                    sendHTTPResponse(status: "413 Payload Too Large", contentType: "application/json", body: Data("{\"error\":\"Payload too large\"}".utf8))
                    return
                }
                if contentLength > 0 {
                    if readBuffer.count >= contentLength {
                        let bodyData = readBuffer.subdata(in: 0..<contentLength)
                        readBuffer.removeSubrange(0..<contentLength)
                        let completed = HTTPRequest(
                            method: request.method,
                            path: request.path,
                            queryItems: request.queryItems,
                            headers: request.headers,
                            body: bodyData,
                            isLoopbackPeer: request.isLoopbackPeer
                        )
                        onHTTPRequest(self, completed)
                    } else {
                        pendingHTTPRequest = request
                        pendingContentLength = contentLength
                    }
                } else {
                    onHTTPRequest(self, request)
                }
            }
        } else {
            parseWebSocketFrames()
        }
    }

    // MARK: - HTTP Responses

    public func sendHTTPResponse(
        status: String = "200 OK",
        contentType: String,
        body: Data,
        extraHeaders: [String: String] = [:]
    ) {
        let hasCustomCacheControl = extraHeaders.keys.contains { $0.caseInsensitiveCompare("Cache-Control") == .orderedSame }
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        if !hasCustomCacheControl {
            header += "Cache-Control: no-store\r\n"
        }
        header += "Access-Control-Allow-Origin: *\r\n"
        header += "Connection: close\r\n"
        for (k, v) in extraHeaders {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"
        var response = Data(header.utf8)
        response.append(body)

        // Use .finalMessage so NWConnection flushes the entire TLS/TCP stream and sends a graceful FIN
        // instead of aborting large binary image/audio responses mid-flight with TCP RST!
        connection.send(content: response, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                self.connection.cancel()
            } else {
                self.queue.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                    self?.connection.cancel()
                }
            }
        })
    }

    // MARK: - WebSocket Framing (RFC 6455)

    private func performWebSocketHandshake(key: String) {
        let accept = Self.computeWebSocketAccept(key: key)
        let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in })
    }

    public static func computeWebSocketAccept(key: String) -> String {
        let magic = key.trimmingCharacters(in: .whitespacesAndNewlines) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data(magic.utf8))
        return Data(digest).base64EncodedString()
    }

    public func sendWebSocketText(_ text: String) {
        guard isWebSocket else { return }
        let frame = Self.encodeWebSocketFrame(opcode: 0x01, payload: Data(text.utf8))
        connection.send(content: frame, completion: .contentProcessed { _ in })
    }

    public static func encodeWebSocketFrame(opcode: UInt8, payload: Data) -> Data {
        var frame = Data()
        frame.append(0x80 | (opcode & 0x0F)) // FIN=1
        let len = payload.count
        if len < 126 {
            frame.append(UInt8(len))
        } else if len <= Int(UInt16.max) {
            frame.append(126)
            frame.append(UInt8((len >> 8) & 0xFF))
            frame.append(UInt8(len & 0xFF))
        } else {
            frame.append(127)
            let u64 = UInt64(len)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((u64 >> shift) & 0xFF))
            }
        }
        frame.append(payload)
        return frame
    }

    private func parseWebSocketFrames() {
        while true {
            guard readBuffer.count >= 2 else { return }
            let b0 = readBuffer[readBuffer.startIndex]
            let b1 = readBuffer[readBuffer.startIndex + 1]
            let isFin = (b0 & 0x80) != 0
            let opcode = b0 & 0x0F
            let isMasked = (b1 & 0x80) != 0
            var payloadLen = UInt64(b1 & 0x7F)
            var offset = 2

            if payloadLen == 126 {
                guard readBuffer.count >= offset + 2 else { return }
                let hi = UInt64(readBuffer[readBuffer.startIndex + offset])
                let lo = UInt64(readBuffer[readBuffer.startIndex + offset + 1])
                payloadLen = (hi << 8) | lo
                offset += 2
            } else if payloadLen == 127 {
                guard readBuffer.count >= offset + 8 else { return }
                payloadLen = 0
                for i in 0..<8 {
                    payloadLen = (payloadLen << 8) | UInt64(readBuffer[readBuffer.startIndex + offset + i])
                }
                offset += 8
            }

            // Cap single frame size at 15MB (plenty for WAV clips, safe against abuse)
            if payloadLen > 15 * 1024 * 1024 {
                close()
                return
            }

            let maskLen = isMasked ? 4 : 0
            let totalFrameLen = offset + maskLen + Int(payloadLen)
            guard readBuffer.count >= totalFrameLen else { return }

            var payload = Data(count: Int(payloadLen))
            if isMasked {
                let maskStart = readBuffer.startIndex + offset
                let m0 = readBuffer[maskStart]
                let m1 = readBuffer[maskStart + 1]
                let m2 = readBuffer[maskStart + 2]
                let m3 = readBuffer[maskStart + 3]
                let mask = [m0, m1, m2, m3]
                let dataStart = maskStart + 4
                for i in 0..<Int(payloadLen) {
                    payload[i] = readBuffer[dataStart + i] ^ mask[i & 3]
                }
            } else {
                let dataStart = readBuffer.startIndex + offset
                payload = readBuffer.subdata(in: dataStart..<(dataStart + Int(payloadLen)))
            }

            readBuffer.removeSubrange(readBuffer.startIndex..<(readBuffer.startIndex + totalFrameLen))

            switch opcode {
            case 0x08: // Close
                let closeFrame = Self.encodeWebSocketFrame(opcode: 0x08, payload: Data())
                connection.send(content: closeFrame, completion: .contentProcessed { [weak self] _ in
                    self?.connection.cancel()
                })
                return
            case 0x09: // Ping -> Pong
                let pong = Self.encodeWebSocketFrame(opcode: 0x0A, payload: payload)
                connection.send(content: pong, completion: .contentProcessed { _ in })
            case 0x0A: // Pong
                break
            case 0x01, 0x02: // Text / Binary
                if isFin {
                    if let text = String(data: payload, encoding: .utf8) {
                        onWebSocketText(self, text)
                    }
                } else {
                    fragmentedOpcode = opcode
                    fragmentedMessage = payload
                }
            case 0x00: // Continuation
                fragmentedMessage.append(payload)
                if isFin {
                    if fragmentedOpcode == 0x01, let text = String(data: fragmentedMessage, encoding: .utf8) {
                        onWebSocketText(self, text)
                    }
                    fragmentedMessage.removeAll(keepingCapacity: false)
                    fragmentedOpcode = 0
                }
            default:
                break
            }
        }
    }

    public static func parseHTTPRequest(_ raw: String, isLoopbackPeer: Bool = false) -> HTTPRequest? {
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0])
        let fullTarget = String(parts[1])
        let targetParts = fullTarget.split(separator: "?", maxSplits: 1)
        let path = String(targetParts[0])
        var queryItems: [String: String] = [:]
        if targetParts.count == 2 {
            for pair in targetParts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 {
                    let k = String(kv[0]).removingPercentEncoding ?? String(kv[0])
                    let v = String(kv[1]).removingPercentEncoding ?? String(kv[1])
                    queryItems[k] = v
                }
            }
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = val
            }
        }
        return HTTPRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            headers: headers,
            body: Data(),
            isLoopbackPeer: isLoopbackPeer
        )
    }
}
