import Foundation
import WebRTC

// MARK: - Chunked Message Framing (Safe for WebRTC SCTP 64 KB Limits)

public enum WebRTCChunkCodec {
    /// Conservative UTF-8 character limit per SCTP DataChannel frame across Safari iOS & Chrome Android.
    public static let maxChunkChars = 36_000

    public struct ChunkEnvelope: Codable, Sendable {
        public let chunkId: String
        public let index: Int
        public let total: Int
        public let data: String

        enum CodingKeys: String, CodingKey {
            case chunkId = "__chunk"
            case index = "i"
            case total = "n"
            case data = "d"
        }
    }

    public static func encode(_ text: String, chunkSize: Int = maxChunkChars) -> [String] {
        guard text.count > chunkSize else { return [text] }
        let chunkId = String(UUID().uuidString.prefix(8))
        var parts: [String] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            let next = text.index(idx, offsetBy: chunkSize, limitedBy: text.endIndex) ?? text.endIndex
            parts.append(String(text[idx..<next]))
            idx = next
        }
        let total = parts.count
        let encoder = JSONEncoder()
        return parts.enumerated().compactMap { (i, slice) in
            let env = ChunkEnvelope(chunkId: chunkId, index: i, total: total, data: slice)
            guard let data = try? encoder.encode(env) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }
}

public final class WebRTCChunkAssembler: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers: [String: (total: Int, parts: [Int: String])] = [:]

    public init() {}

    /// Returns the complete message once all chunks have arrived, or `nil` while waiting for more chunks.
    public func ingest(_ raw: String) -> String? {
        guard raw.hasPrefix("{\"__chunk\"") || raw.contains("\"__chunk\"") else {
            return raw
        }
        guard let data = raw.data(using: .utf8),
              let env = try? JSONDecoder().decode(WebRTCChunkCodec.ChunkEnvelope.self, from: data),
              env.total > 0, env.index >= 0, env.index < env.total else {
            return raw
        }

        lock.lock()
        defer { lock.unlock() }

        var entry = buffers[env.chunkId] ?? (total: env.total, parts: [:])
        entry.parts[env.index] = env.data
        if entry.parts.count >= entry.total {
            buffers.removeValue(forKey: env.chunkId)
            var joined = ""
            for i in 0..<entry.total {
                if let slice = entry.parts[i] {
                    joined.append(slice)
                }
            }
            return joined
        } else {
            buffers[env.chunkId] = entry
            // Guard against unbounded memory if a sender drops mid-transfer
            if buffers.count > 16 {
                buffers.removeAll()
            }
            return nil
        }
    }
}

// MARK: - Shared WebRTC Factory

private final class SharedWebRTCFactory: @unchecked Sendable {
    static let shared = SharedWebRTCFactory()
    let factory: RTCPeerConnectionFactory

    private init() {
        RTCInitializeSSL()
        self.factory = RTCPeerConnectionFactory()
    }
}

// MARK: - Hosted Peer Session (Direct-LAN WebRTC DataChannel + Automatic Cloud Relay Fallback)

public final class HostedPeerSession: NSObject, GameClientSession, @unchecked Sendable {
    public let id: String
    public let clientId: String

    private let metaLock = NSLock()
    private var _boundPlayerId: String?
    private var _isTVClient: Bool = false
    private var _isHostClient: Bool = false
    private var _isSignalingOpen: Bool = true
    private var _isClosed: Bool = false
    private var _didNotifyOpen: Bool = false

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

    public var isDirectWebRTCActive: Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        return dataChannel?.readyState == .open
    }

    public var isSignalingOpen: Bool {
        get { metaLock.lock(); defer { metaLock.unlock() }; return _isSignalingOpen }
        set { metaLock.lock(); _isSignalingOpen = newValue; metaLock.unlock() }
    }

    private let rtcQueue = DispatchQueue(label: "com.peril.webrtc.peer", qos: .userInitiated)
    private let assembler = WebRTCChunkAssembler()
    private var peerConnection: RTCPeerConnection?
    private var dataChannel: RTCDataChannel?
    private var hasSetRemoteDescription = false
    private var pendingRemoteCandidates: [RTCIceCandidate] = []

    private let sendSignal: @Sendable ([String: Any]) -> Void
    private let onOpen: @Sendable (HostedPeerSession) -> Void
    private let onMessage: @Sendable (HostedPeerSession, String) -> Void
    private let onTransportChanged: @Sendable () -> Void
    private let onClose: @Sendable (HostedPeerSession) -> Void

    public init(
        clientId: String,
        sendSignal: @escaping @Sendable ([String: Any]) -> Void,
        onOpen: @escaping @Sendable (HostedPeerSession) -> Void,
        onMessage: @escaping @Sendable (HostedPeerSession, String) -> Void,
        onTransportChanged: @escaping @Sendable () -> Void,
        onClose: @escaping @Sendable (HostedPeerSession) -> Void
    ) {
        self.clientId = clientId
        self.id = "hosted-\(clientId)"
        self.sendSignal = sendSignal
        self.onOpen = onOpen
        self.onMessage = onMessage
        self.onTransportChanged = onTransportChanged
        self.onClose = onClose
        super.init()
    }

    public func notifyOpenIfNeeded() {
        metaLock.lock()
        let shouldNotify = !_didNotifyOpen && !_isClosed
        if shouldNotify { _didNotifyOpen = true }
        metaLock.unlock()
        if shouldNotify {
            onOpen(self)
        }
    }

    public func sendWebSocketText(_ text: String) {
        metaLock.lock()
        let closed = _isClosed
        let dc = self.dataChannel
        let sigOpen = _isSignalingOpen
        metaLock.unlock()
        guard !closed else { return }

        // Prefer Direct-LAN WebRTC DataChannel whenever open (0 bytes through Cloudflare!)
        if let dc, dc.readyState == .open {
            let frames = WebRTCChunkCodec.encode(text)
            rtcQueue.async {
                for frame in frames {
                    guard dc.readyState == .open else { break }
                    let buf = RTCDataBuffer(data: Data(frame.utf8), isBinary: false)
                    _ = dc.sendData(buf)
                }
            }
            return
        }

        // Seamless Cloudflare Durable Object fallback while WebRTC is negotiating or behind AP isolation
        if sigOpen {
            let frames = WebRTCChunkCodec.encode(text)
            for frame in frames {
                sendSignal([
                    "type": "relay_to_client",
                    "clientId": clientId,
                    "payload": frame
                ])
            }
        }
    }

    public func handleRelayPayload(_ payload: String) {
        if let complete = assembler.ingest(payload) {
            notifyOpenIfNeeded()
            onMessage(self, complete)
        }
    }

    public func handleOffer(sdp: String) {
        rtcQueue.async { [weak self] in
            guard let self else { return }
            self.metaLock.lock()
            let closed = self._isClosed
            self.metaLock.unlock()
            guard !closed else { return }

            // Tear down any previous peer connection if client re-offered
            self.dataChannel?.delegate = nil
            self.dataChannel?.close()
            self.dataChannel = nil
            self.peerConnection?.delegate = nil
            self.peerConnection?.close()
            self.peerConnection = nil
            self.hasSetRemoteDescription = false

            let config = RTCConfiguration()
            config.iceServers = [
                RTCIceServer(urlStrings: [
                    "stun:stun.cloudflare.com:3478",
                    "stun:stun.l.google.com:19302"
                ])
            ]
            config.sdpSemantics = .unifiedPlan
            config.continualGatheringPolicy = .gatherOnce
            config.iceTransportPolicy = .all

            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            guard let pc = SharedWebRTCFactory.shared.factory.peerConnection(
                with: config,
                constraints: constraints,
                delegate: self
            ) else {
                return
            }
            self.peerConnection = pc

            let remoteDesc = RTCSessionDescription(type: .offer, sdp: sdp)
            pc.setRemoteDescription(remoteDesc) { [weak self] err in
                guard let self, err == nil else { return }
                self.rtcQueue.async {
                    self.hasSetRemoteDescription = true
                    let queued = self.pendingRemoteCandidates
                    self.pendingRemoteCandidates.removeAll()
                    for cand in queued {
                        pc.add(cand) { _ in }
                    }

                    let answerConstraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
                    pc.answer(for: answerConstraints) { [weak self] answer, ansErr in
                        guard let self, let answer, ansErr == nil else { return }
                        pc.setLocalDescription(answer) { [weak self] locErr in
                            guard let self, locErr == nil else { return }
                            self.sendSignal([
                                "type": "rtc_answer",
                                "clientId": self.clientId,
                                "sdp": answer.sdp
                            ])
                        }
                    }
                }
            }
        }
    }

    public func handleRemoteIceCandidate(candidate sdp: String, sdpMid: String?, sdpMLineIndex: Int32) {
        let cand = RTCIceCandidate(sdp: sdp, sdpMLineIndex: sdpMLineIndex, sdpMid: sdpMid)
        rtcQueue.async { [weak self] in
            guard let self else { return }
            if let pc = self.peerConnection, self.hasSetRemoteDescription {
                pc.add(cand) { _ in }
            } else {
                self.pendingRemoteCandidates.append(cand)
            }
        }
    }

    public func handleSignalingClosed() {
        isSignalingOpen = false
        // If Direct-LAN WebRTC is open, keep the session alive! Only close if no WebRTC link exists.
        if !isDirectWebRTCActive {
            close()
        } else {
            onTransportChanged()
        }
    }

    public func close() {
        metaLock.lock()
        if _isClosed {
            metaLock.unlock()
            return
        }
        _isClosed = true
        _isSignalingOpen = false
        metaLock.unlock()

        rtcQueue.async { [weak self] in
            guard let self else { return }
            self.dataChannel?.delegate = nil
            self.dataChannel?.close()
            self.dataChannel = nil
            self.peerConnection?.delegate = nil
            self.peerConnection?.close()
            self.peerConnection = nil
            self.pendingRemoteCandidates.removeAll()
        }
        onTransportChanged()
        onClose(self)
    }
}

extension HostedPeerSession: RTCPeerConnectionDelegate {
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    public func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        if newState == .failed || newState == .closed {
            if !isSignalingOpen {
                close()
            } else {
                onTransportChanged()
            }
        } else if newState == .connected || newState == .completed {
            onTransportChanged()
        }
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}

    public func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        sendSignal([
            "type": "rtc_ice",
            "clientId": clientId,
            "candidate": candidate.sdp,
            "sdpMid": candidate.sdpMid ?? "",
            "sdpMLineIndex": Int(candidate.sdpMLineIndex)
        ])
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    public func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        metaLock.lock()
        self.dataChannel = dataChannel
        metaLock.unlock()
        dataChannel.delegate = self
        if dataChannel.readyState == .open {
            notifyOpenIfNeeded()
            onTransportChanged()
        }
    }
}

extension HostedPeerSession: RTCDataChannelDelegate {
    public func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        switch dataChannel.readyState {
        case .open:
            notifyOpenIfNeeded()
            onTransportChanged()
        case .closed:
            if !isSignalingOpen {
                close()
            } else {
                onTransportChanged()
            }
        default:
            break
        }
    }

    public func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard let text = String(data: buffer.data, encoding: .utf8) else { return }
        if let complete = assembler.ingest(text) {
            if complete == "{\"type\":\"webrtc_ready\"}" {
                notifyOpenIfNeeded()
                onTransportChanged()
                return
            }
            onMessage(self, complete)
        }
    }
}

// MARK: - Hosted Relay Manager (Cloudflare Signaling + Direct-LAN WebRTC Coordinator)

@MainActor
public final class HostedRelayManager: ObservableObject {
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var hostedJoinURL: String?
    @Published public private(set) var hostedHostRemoteURL: String?
    @Published public private(set) var hostedTVURL: String?
    @Published public private(set) var directLANPeerCount: Int = 0
    @Published public private(set) var cloudFallbackPeerCount: Int = 0
    @Published public private(set) var statusText: String = "Off"

    public var onPeerConnected: ((HostedPeerSession) -> Void)?
    public var onPeerMessage: ((HostedPeerSession, String) -> Void)?
    public var onPeerDisconnected: ((HostedPeerSession) -> Void)?
    public var onRelayStateChanged: (() -> Void)?

    private var baseURL: String = "https://play.whatisperil.tv"
    private var roomId: String = ""
    private var roomSecret: String = ""
    private var hostToken: String = ""
    private var isActive: Bool = false
    private var reconnectAttempt: Int = 0

    private var wsTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?

    private var peers: [String: HostedPeerSession] = [:]

    public init() {}

    public var activePeerSessions: [HostedPeerSession] {
        Array(peers.values)
    }

    public func start(baseURL: String, roomId: String, roomSecret: String, hostToken: String) {
        stop()
        let cleanedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanedBase.isEmpty, !roomId.isEmpty, roomSecret.count >= 8 else {
            statusText = "Disabled"
            return
        }
        self.baseURL = cleanedBase
        self.roomId = roomId
        self.roomSecret = roomSecret
        self.hostToken = hostToken
        self.isActive = true
        self.reconnectAttempt = 0
        connectSignaling()
    }

    public func updateHostToken(_ token: String) {
        self.hostToken = token
        if isConnected {
            hostedHostRemoteURL = "\(baseURL)/r/\(roomId)/host?token=\(token)"
            onRelayStateChanged?()
        }
    }

    public func stop() {
        isActive = false
        reconnectTask?.cancel()
        reconnectTask = nil
        pingTask?.cancel()
        pingTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil

        let currentPeers = Array(peers.values)
        peers.removeAll()
        for p in currentPeers {
            p.close()
        }

        let wasConnected = isConnected
        isConnected = false
        hostedJoinURL = nil
        hostedHostRemoteURL = nil
        hostedTVURL = nil
        directLANPeerCount = 0
        cloudFallbackPeerCount = 0
        statusText = "Off"
        if wasConnected {
            onRelayStateChanged?()
        }
    }

    private func connectSignaling() {
        guard isActive else { return }
        receiveTask?.cancel()
        pingTask?.cancel()
        wsTask?.cancel(with: .goingAway, reason: nil)

        let wsBase: String
        if baseURL.hasPrefix("https://") {
            wsBase = "wss://" + baseURL.dropFirst("https://".count)
        } else if baseURL.hasPrefix("http://") {
            wsBase = "ws://" + baseURL.dropFirst("http://".count)
        } else {
            wsBase = "wss://\(baseURL)"
        }

        guard let encodedRoom = roomId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let encodedSecret = roomSecret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "\(wsBase)/signal?room=\(encodedRoom)&role=host&secret=\(encodedSecret)") else {
            statusText = "Invalid relay URL"
            return
        }

        statusText = "Connecting to \(URL(string: baseURL)?.host ?? "relay")…"
        let task = URLSession.shared.webSocketTask(with: url)
        task.maximumMessageSize = 8 * 1024 * 1024
        self.wsTask = task
        task.resume()

        receiveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.isActive {
                do {
                    let msg = try await task.receive()
                    switch msg {
                    case .string(let text):
                        self.handleSignalText(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.handleSignalText(text)
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    if !Task.isCancelled && self.isActive {
                        self.handleSignalingDisconnected()
                    }
                    break
                }
            }
        }

        pingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(45))
                guard let self, !Task.isCancelled, self.isActive, self.isConnected else { continue }
                self.sendSignalDict(["type": "ping"])
            }
        }
    }

    private func handleSignalingDisconnected() {
        guard isActive else { return }
        pingTask?.cancel()
        wsTask = nil
        let wasConnected = isConnected
        isConnected = false
        statusText = "Reconnecting…"
        if wasConnected {
            // Keep existing Direct-LAN WebRTC peers running even if Cloudflare signaling blinks!
            onRelayStateChanged?()
        }

        reconnectAttempt += 1
        let delaySecs = min(15, 1 << min(reconnectAttempt, 4))
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delaySecs))
            guard let self, !Task.isCancelled, self.isActive else { return }
            self.connectSignaling()
        }
    }

    private nonisolated func sendSignalDict(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else { return }
        Task { @MainActor [weak self] in
            guard let self, let task = self.wsTask else { return }
            try? await task.send(.string(text))
        }
    }

    private func uploadStudioAssets() {
        sendSignalDict(["type": "host_asset", "kind": "phone", "html": WebAssets.phoneControllerHTML()])
        sendSignalDict(["type": "host_asset", "kind": "host", "html": WebAssets.hostRemoteHTML()])
        sendSignalDict(["type": "host_asset", "kind": "tv", "html": WebAssets.tvBoardHTML()])
    }

    private func handleSignalText(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        switch type {
        case "host_ready":
            reconnectAttempt = 0
            uploadStudioAssets()
            isConnected = true
            hostedJoinURL = "\(baseURL)/r/\(roomId)"
            hostedHostRemoteURL = "\(baseURL)/r/\(roomId)/host?token=\(hostToken)"
            hostedTVURL = "\(baseURL)/r/\(roomId)/tv"
            refreshPeerMetrics()
            onRelayStateChanged?()

        case "client_joined":
            guard let clientId = obj["clientId"] as? String else { return }
            if let existing = peers[clientId] {
                existing.isSignalingOpen = true
                refreshPeerMetrics()
                return
            }
            let session = HostedPeerSession(
                clientId: clientId,
                sendSignal: { [weak self] payload in
                    self?.sendSignalDict(payload)
                },
                onOpen: { [weak self] peer in
                    Task { @MainActor [weak self] in
                        self?.onPeerConnected?(peer)
                        self?.refreshPeerMetrics()
                    }
                },
                onMessage: { [weak self] peer, msg in
                    Task { @MainActor [weak self] in
                        self?.onPeerMessage?(peer, msg)
                    }
                },
                onTransportChanged: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.refreshPeerMetrics()
                    }
                },
                onClose: { [weak self] peer in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if self.peers[peer.clientId] === peer {
                            self.peers.removeValue(forKey: peer.clientId)
                        }
                        self.refreshPeerMetrics()
                        self.onPeerDisconnected?(peer)
                    }
                }
            )
            peers[clientId] = session
            session.notifyOpenIfNeeded()
            refreshPeerMetrics()

        case "rtc_offer":
            guard let clientId = obj["clientId"] as? String,
                  let sdp = obj["sdp"] as? String,
                  let peer = peers[clientId] else { return }
            peer.handleOffer(sdp: sdp)

        case "rtc_ice":
            guard let clientId = obj["clientId"] as? String,
                  let candidate = obj["candidate"] as? String,
                  let peer = peers[clientId] else { return }
            let sdpMid = obj["sdpMid"] as? String
            let sdpMLineIndex = Int32((obj["sdpMLineIndex"] as? Int) ?? 0)
            peer.handleRemoteIceCandidate(candidate: candidate, sdpMid: sdpMid, sdpMLineIndex: sdpMLineIndex)

        case "relay_to_host":
            guard let clientId = obj["clientId"] as? String,
                  let payload = obj["payload"] as? String,
                  let peer = peers[clientId] else { return }
            peer.handleRelayPayload(payload)

        case "client_signal_closed":
            guard let clientId = obj["clientId"] as? String,
                  let peer = peers[clientId] else { return }
            peer.handleSignalingClosed()

        default:
            break
        }
    }

    private func refreshPeerMetrics() {
        var direct = 0
        var fallback = 0
        for peer in peers.values {
            if peer.isDirectWebRTCActive {
                direct += 1
            } else if peer.isSignalingOpen {
                fallback += 1
            }
        }
        directLANPeerCount = direct
        cloudFallbackPeerCount = fallback
        if isConnected {
            let host = URL(string: baseURL)?.host ?? "play.whatisperil.tv"
            if direct > 0 && fallback == 0 {
                statusText = "\(host) • ⚡ \(direct) Direct LAN"
            } else if direct > 0 && fallback > 0 {
                statusText = "\(host) • ⚡ \(direct) LAN / ☁️ \(fallback) Relay"
            } else if fallback > 0 {
                statusText = "\(host) • ☁️ \(fallback) Cloud Relay"
            } else {
                statusText = "\(host) • Ready (Direct-LAN WebRTC)"
            }
        }
    }
}
