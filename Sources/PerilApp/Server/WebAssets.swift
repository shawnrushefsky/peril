import Foundation

public enum WebAssets {
    // MARK: - Shared Hosted HTTPS + Direct-LAN WebRTC Transport Layer

    /// Unified transport injected into Phone Podium, Host Remote, and Browser TV pages.
    /// - When opened directly on local Wi-Fi (`!window.PERIL_HOSTED`): uses a plain local WebSocket (zero overhead).
    /// - When opened via `https://play.whatisperil.tv/r/<roomId>`: performs a ~1s WebRTC handshake via Cloudflare,
    ///   then switches 100% of game traffic (buzzes, mic WAV audio, clue photos) onto a Direct-LAN WebRTC DataChannel
    ///   and closes the Cloudflare signaling socket (falling back cleanly to Cloudflare relay if AP isolation blocks P2P).
    public static func hostedTransportScriptTag() -> String {
        #"""
        <script>
        (() => {
          const CHUNK_LIMIT = 36000;
          const assetBlobCache = new Map();
          const pendingAssetReqs = new Map();
          let activeTransport = null;
          let assetSeq = 1;

          function encodeFrames(text) {
            if (!text || text.length <= CHUNK_LIMIT) return [text];
            const id = Math.random().toString(36).slice(2, 10);
            const total = Math.ceil(text.length / CHUNK_LIMIT);
            const out = [];
            for (let i = 0; i < total; i++) {
              out.push(JSON.stringify({ __chunk: id, i, n: total, d: text.slice(i * CHUNK_LIMIT, (i + 1) * CHUNK_LIMIT) }));
            }
            return out;
          }

          function createAssembler() {
            const buffers = new Map();
            return (raw) => {
              if (typeof raw !== 'string' || raw.indexOf('"__chunk"') === -1) return raw;
              let env;
              try { env = JSON.parse(raw); } catch (_) { return raw; }
              if (!env || !env.__chunk || !env.n) return raw;
              let entry = buffers.get(env.__chunk);
              if (!entry) { entry = { total: env.n, parts: new Array(env.n), count: 0 }; buffers.set(env.__chunk, entry); }
              if (entry.parts[env.i] === undefined) { entry.parts[env.i] = env.d; entry.count++; }
              if (entry.count >= entry.total) {
                buffers.delete(env.__chunk);
                return entry.parts.join('');
              }
              if (buffers.size > 16) buffers.clear();
              return null;
            };
          }

          function handleInternalAssetResponse(raw) {
            if (typeof raw !== 'string' || raw.indexOf('"asset_response"') === -1) return false;
            let msg;
            try { msg = JSON.parse(raw); } catch (_) { return false; }
            if (!msg || msg.type !== 'asset_response' || !msg.reqId) return false;
            const waiter = pendingAssetReqs.get(msg.reqId);
            if (!waiter) return true;
            pendingAssetReqs.delete(msg.reqId);
            if (msg.dataBase64 && msg.mimeType) {
              try {
                const bin = atob(msg.dataBase64);
                const bytes = new Uint8Array(bin.length);
                for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
                const url = URL.createObjectURL(new Blob([bytes], { type: msg.mimeType }));
                assetBlobCache.set(waiter.path, url);
                waiter.resolve(url);
                return true;
              } catch (_) {}
            }
            waiter.resolve('');
            return true;
          }

          window.perilCachedAssetURL = (path) => {
            if (!window.PERIL_HOSTED) return path;
            return assetBlobCache.get(path) || '';
          };

          window.perilImgSrcAttr = (path) => {
            if (!path) return '';
            if (!window.PERIL_HOSTED) return `src="${String(path).replace(/"/g, '&quot;')}"`;
            const cached = assetBlobCache.get(path);
            if (cached) return `src="${cached}"`;
            return `data-peril-src="${String(path).replace(/"/g, '&quot;')}"`;
          };

          window.perilFetchAssetURL = (path) => {
            if (!path) return Promise.resolve('');
            if (!window.PERIL_HOSTED) return Promise.resolve(path);
            if (assetBlobCache.has(path)) return Promise.resolve(assetBlobCache.get(path));
            if (!activeTransport || activeTransport.readyState !== WebSocket.OPEN) return Promise.resolve('');
            const reqId = 'a' + (assetSeq++);
            return new Promise((resolve) => {
              pendingAssetReqs.set(reqId, { path, resolve });
              setTimeout(() => {
                if (pendingAssetReqs.has(reqId)) {
                  pendingAssetReqs.delete(reqId);
                  resolve('');
                }
              }, 8000);
              activeTransport.send(JSON.stringify({ type: 'fetch_asset', reqId, path }));
            });
          };

          let stageFont;
          window.perilLoadStageFont = () => {
            if (!window.PERIL_HOSTED || stageFont || !window.FontFace) return;
            stageFont = window.perilFetchAssetURL('/fraunces.ttf').then(async url => {
              if (!url?.startsWith('blob:')) { stageFont = null; return; }
              const face = new FontFace('Peril Hosted Fraunces', `url("${url}")`, { weight: '400 900' });
              document.fonts.add(await face.load());
              document.documentElement.style.setProperty('--stage-clue-font', '"Peril Hosted Fraunces"');
            }).catch(() => { stageFont = null; });
          };

          window.perilHydrateAssets = (root) => {
            if (!window.PERIL_HOSTED || !root) return;
            root.querySelectorAll('img[data-peril-src]').forEach((img) => {
              const p = img.getAttribute('data-peril-src');
              if (!p || img.dataset.perilFetching === '1') return;
              img.dataset.perilFetching = '1';
              window.perilFetchAssetURL(p).then((blobUrl) => {
                if (blobUrl && img.isConnected) {
                  img.src = blobUrl;
                  img.removeAttribute('data-peril-src');
                }
                img.dataset.perilFetching = '0';
              });
            });
          };

          window.createPerilTransport = (localWSURL) => {
            if (!window.PERIL_HOSTED) {
              const ws = new WebSocket(localWSURL);
              ws.transportMode = 'local_ws';
              activeTransport = ws;
              return ws;
            }

            let clientId = '';
            try {
              clientId = sessionStorage.getItem('peril_client_id') || '';
              if (!clientId) {
                clientId = (crypto.randomUUID ? crypto.randomUUID().replace(/-/g, '') : (Date.now().toString(36) + Math.random().toString(36).slice(2, 10)));
                sessionStorage.setItem('peril_client_id', clientId);
              }
            } catch (_) {
              clientId = Date.now().toString(36) + Math.random().toString(36).slice(2, 10);
            }

            const assemble = createAssembler();
            let sigWs = null;
            let pc = null;
            let dc = null;
            let didFireOpen = false;
            let didFireClose = false;
            let remoteDescSet = false;
            let pendingRemoteIce = [];

            const transport = {
              transportMode: 'connecting',
              onopen: null,
              onmessage: null,
              onclose: null,
              onTransportChange: null,
              get readyState() {
                if (didFireClose) return WebSocket.CLOSED;
                if (dc && dc.readyState === 'open') return WebSocket.OPEN;
                if (sigWs && sigWs.readyState === WebSocket.OPEN && didFireOpen) return WebSocket.OPEN;
                return WebSocket.CONNECTING;
              },
              send(text) {
                if (didFireClose) return;
                const frames = encodeFrames(String(text));
                if (dc && dc.readyState === 'open') {
                  for (const f of frames) { try { dc.send(f); } catch (_) {} }
                  return;
                }
                if (sigWs && sigWs.readyState === WebSocket.OPEN) {
                  for (const f of frames) {
                    try { sigWs.send(JSON.stringify({ type: 'relay_to_host', payload: f })); } catch (_) {}
                  }
                }
              },
              close() {
                fireClose();
              }
            };
            activeTransport = transport;

            function deliverAppMessage(raw) {
              const full = assemble(raw);
              if (full === null) return;
              if (handleInternalAssetResponse(full)) return;
              if (transport.onmessage) transport.onmessage({ data: full });
            }

            function fireClose() {
              if (didFireClose) return;
              didFireClose = true;
              try { if (dc) { dc.onopen = dc.onmessage = dc.onclose = null; dc.close(); } } catch (_) {}
              try { if (pc) { pc.onicecandidate = pc.oniceconnectionstatechange = null; pc.close(); } } catch (_) {}
              try { if (sigWs) { sigWs.onopen = sigWs.onmessage = sigWs.onclose = null; sigWs.close(); } } catch (_) {}
              dc = null; pc = null; sigWs = null;
              if (transport.onclose) transport.onclose();
            }

            async function startWebRTC() {
              if (typeof RTCPeerConnection === 'undefined') return;
              try {
                pc = new RTCPeerConnection({
                  iceServers: [{ urls: ['stun:stun.cloudflare.com:3478', 'stun:stun.l.google.com:19302'] }]
                });
                dc = pc.createDataChannel('peril', { ordered: true });
                dc.onopen = () => {
                  if (didFireClose) return;
                  transport.transportMode = 'webrtc_lan';
                  try { dc.send(JSON.stringify({ type: 'webrtc_ready' })); } catch (_) {}
                  if (!didFireOpen) {
                    didFireOpen = true;
                    if (transport.onopen) transport.onopen();
                  }
                  if (transport.onTransportChange) transport.onTransportChange('webrtc_lan');
                  // Close Cloudflare signaling WS cleanly so 0 gameplay bytes touch the cloud!
                  if (sigWs) {
                    const s = sigWs;
                    sigWs = null;
                    s.onclose = null;
                    try { s.close(1000, 'webrtc_direct'); } catch (_) {}
                  }
                };
                dc.onmessage = (ev) => {
                  if (typeof ev.data === 'string') deliverAppMessage(ev.data);
                };
                dc.onclose = () => {
                  if (!sigWs || sigWs.readyState !== WebSocket.OPEN) fireClose();
                };
                pc.onicecandidate = (ev) => {
                  if (ev.candidate && sigWs && sigWs.readyState === WebSocket.OPEN) {
                    try {
                      sigWs.send(JSON.stringify({
                        type: 'rtc_ice',
                        candidate: ev.candidate.candidate,
                        sdpMid: ev.candidate.sdpMid || '',
                        sdpMLineIndex: ev.candidate.sdpMLineIndex ?? 0
                      }));
                    } catch (_) {}
                  }
                };
                pc.oniceconnectionstatechange = () => {
                  if (!pc) return;
                  const st = pc.iceConnectionState;
                  if ((st === 'failed' || st === 'closed') && (!sigWs || sigWs.readyState !== WebSocket.OPEN)) {
                    fireClose();
                  }
                };

                const offer = await pc.createOffer();
                await pc.setLocalDescription(offer);
                if (sigWs && sigWs.readyState === WebSocket.OPEN) {
                  sigWs.send(JSON.stringify({ type: 'rtc_offer', sdp: offer.sdp }));
                }
              } catch (_) {}
            }

            const sigURL = `${window.PERIL_HOSTED.signalURL}&clientId=${encodeURIComponent(clientId)}`;
            sigWs = new WebSocket(sigURL);
            sigWs.onmessage = async (ev) => {
              let msg;
              try { msg = JSON.parse(ev.data); } catch (_) { return; }
              if (msg.type === 'signal_ready') {
                transport.transportMode = 'cloud_relay';
                if (!didFireOpen) {
                  didFireOpen = true;
                  if (transport.onopen) transport.onopen();
                }
                if (transport.onTransportChange) transport.onTransportChange('cloud_relay');
                startWebRTC();
                return;
              }
              if (msg.type === 'rtc_answer' && pc && msg.sdp) {
                try {
                  await pc.setRemoteDescription({ type: 'answer', sdp: msg.sdp });
                  remoteDescSet = true;
                  const queued = pendingRemoteIce.slice();
                  pendingRemoteIce = [];
                  for (const c of queued) {
                    try { await pc.addIceCandidate(c); } catch (_) {}
                  }
                } catch (_) {}
                return;
              }
              if (msg.type === 'rtc_ice' && pc && msg.candidate) {
                const cand = { candidate: msg.candidate, sdpMid: msg.sdpMid || '', sdpMLineIndex: msg.sdpMLineIndex ?? 0 };
                if (remoteDescSet) {
                  try { await pc.addIceCandidate(cand); } catch (_) {}
                } else {
                  pendingRemoteIce.push(cand);
                }
                return;
              }
              if (msg.type === 'relay_to_client' && typeof msg.payload === 'string') {
                deliverAppMessage(msg.payload);
                return;
              }
              if (msg.type === 'room_offline' || msg.type === 'host_disconnected') {
                fireClose();
              }
            };
            sigWs.onclose = () => {
              if (dc && dc.readyState === 'open') return;
              fireClose();
            };
            sigWs.onerror = () => {};

            return transport;
          };
        })();
        </script>
        """#
    }

    private static func injectHostedTransport(_ html: String) -> String {
        guard let range = html.range(of: "</head>") else { return html }
        var out = html
        out.insert(contentsOf: "\n" + hostedTransportScriptTag() + "\n", at: range.lowerBound)
        return out
    }

    // MARK: - Mobile Phone Controller PWA (`/`) — 3D Handheld Buzzer & Contestant Lectern

    public static func phoneControllerHTML() -> String {
        let html = #"""
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover">
        <meta name="apple-mobile-web-app-capable" content="yes">
        <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
        <meta name="theme-color" content="#101B35">
        <link rel="icon" type="image/png" href="/icon.png">
        <link rel="apple-touch-icon" href="/icon.png">
        <title>PERIL! Podium</title>
        <style>
          :root {
            --bg-deep: #030624;
            --blue-board: #060CE9;
            --blue-panel: #0B146B;
            --gold: #FFD651;
            --gold-bright: #FFE678;
            --green: #16D67D;
            --red: #FF4757;
            --text: #FFFFFF;
            --muted: #A9B5F5;
            --accent: #FFD651;
          }
          * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
          html, body {
            margin: 0; padding: 0; width: 100%; min-height: 100%;
            background: radial-gradient(circle at 50% 0%, #101E8C 0%, #04072E 68%, #020317 100%);
            color: var(--text);
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Segoe UI", Roboto, sans-serif;
            touch-action: manipulation;
            overflow-x: hidden;
          }
          #confettiCanvas {
            position: fixed; inset: 0; width: 100vw; height: 100vh;
            pointer-events: none; z-index: 999;
          }
          .app {
            max-width: 520px;
            margin: 0 auto;
            min-height: 100dvh;
            padding: max(12px, env(safe-area-inset-top)) max(14px, env(safe-area-inset-right)) max(20px, env(safe-area-inset-bottom)) max(14px, env(safe-area-inset-left));
            display: flex;
            flex-direction: column;
            gap: 12px;
            position: relative;
          }
          #main {
            flex: 1;
            display: flex;
            flex-direction: column;
            gap: 12px;
          }
          .tablet-centered {
            width: 100%;
          }
          .stage-clue-col, .stage-action-col {
            width: 100%;
            display: flex;
            flex-direction: column;
            align-items: center;
            gap: 14px;
          }
          .clue-photo {
            width: 100%;
            max-height: 200px;
            border-radius: 12px;
            border: 2px solid rgba(255,204,0,0.85);
            margin: 8px auto;
            display: block;
            object-fit: contain;
            background: rgba(0,0,0,0.35);
          }
          .plunger-title { font-size: 29px; }
          .plunger-sub { font-size: 12px; font-weight: 800; letter-spacing: 0; text-transform: none; opacity: 0.92; padding: 0 18px; text-align: center; }
          .board-grid {
            display: grid;
            grid-template-columns: 1fr;
            gap: 10px;
          }

          /* Personal Contestant Lectern Header */
          .lectern-header {
            background: linear-gradient(180deg, color-mix(in srgb, var(--accent) 32%, #132294) 0%, #070E4F 100%);
            border: 2.5px solid color-mix(in srgb, var(--accent) 72%, rgba(255,255,255,0.35));
            border-top: 7px solid var(--accent);
            border-radius: 16px;
            padding: 10px 14px;
            box-shadow: 0 10px 28px rgba(0, 0, 0, 0.55), 0 0 22px color-mix(in srgb, var(--accent) 38%, transparent), inset 0 1px 0 rgba(255,255,255,0.28);
            position: relative;
            overflow: hidden;
          }
          .lectern-top-row {
            display: flex; align-items: center; justify-content: space-between; gap: 10px;
          }
          .logo-sm {
            font-weight: 900; letter-spacing: 2px; font-size: 16px; color: var(--gold);
            text-shadow: 0 2px 6px rgba(0,0,0,0.7);
          }
          .rank-pill {
            font-size: 12px; font-weight: 800; color: #DCE6FF;
            background: rgba(255,255,255,0.10);
            border: 1px solid rgba(255,255,255,0.16);
            padding: 3px 10px; border-radius: 999px;
            white-space: nowrap;
          }
          .sfx-toggle {
            background: rgba(255,255,255,0.10); border: 1px solid rgba(255,255,255,0.18);
            color: white; border-radius: 999px; padding: 3px 9px; font-size: 13px; cursor: pointer;
          }
          .lectern-body {
            display: flex; align-items: center; justify-content: space-between; gap: 12px;
            margin-top: 8px;
          }
          .led-screen {
            flex: 1;
            background: linear-gradient(180deg, #02051F 0%, #050B38 100%);
            border: 2px solid rgba(110, 145, 255, 0.35);
            border-radius: 10px;
            padding: 6px 12px;
            text-align: center;
            box-shadow: inset 0 3px 10px rgba(0,0,0,0.85);
            position: relative;
          }
          .led-score {
            font-size: 28px; font-weight: 900; letter-spacing: 1px;
            font-variant-numeric: tabular-nums;
            color: #FFFFFF;
            text-shadow: 0 0 12px rgba(255, 255, 255, 0.45);
          }
          .led-score.neg { color: #FF6B7B; text-shadow: 0 0 12px rgba(255, 71, 87, 0.55); }
          .score-delta-pop {
            position: absolute; top: -10px; right: 8px;
            font-size: 12px; font-weight: 900; padding: 2px 8px; border-radius: 999px;
            animation: popFade 1.8s forwards;
          }
          .score-delta-pop.pos { background: var(--green); color: #032615; }
          .score-delta-pop.neg { background: var(--red); color: white; }
          @keyframes popFade {
            0% { opacity: 0; transform: translateY(8px) scale(0.8); }
            15% { opacity: 1; transform: translateY(0) scale(1.08); }
            80% { opacity: 1; transform: translateY(-4px) scale(1); }
            100% { opacity: 0; transform: translateY(-14px); }
          }
          .lectern-id {
            display: flex; flex-direction: column; align-items: flex-end; justify-content: center;
            max-width: 44%;
          }
          .lectern-sig {
            height: 28px; max-width: 120px; object-fit: contain;
            filter: drop-shadow(0 0 6px rgba(255,255,255,0.5));
          }
          .lectern-name {
            font-size: 14px; font-weight: 900; letter-spacing: 0.5px; color: var(--gold-bright);
            white-space: nowrap; overflow: hidden; text-overflow: ellipsis; max-width: 100%;
          }

          /* Countdown Bar */
          .countdown-wrap {
            width: 100%; height: 9px; border-radius: 999px;
            background: rgba(255,255,255,0.12); overflow: hidden; display: none;
          }
          .countdown-wrap.active { display: block; }
          .countdown-fill {
            height: 100%; width: 100%;
            background: linear-gradient(90deg, #FF4757, #FFD651, #16D67D);
            transition: width 0.08s linear;
          }

          /* Cards & Banners */
          .card {
            background: rgba(11, 20, 107, 0.90);
            border: 1.5px solid rgba(255, 255, 255, 0.16);
            border-radius: 18px;
            padding: 18px;
            box-shadow: 0 12px 32px rgba(0,0,0,0.48);
          }
          .banner {
            background: rgba(255, 204, 0, 0.14);
            border: 1px solid rgba(255, 204, 0, 0.45);
            color: var(--gold-bright);
            border-radius: 12px;
            padding: 9px 14px;
            font-size: 13px; font-weight: 700; text-align: center;
          }
          .warn-banner {
            background: rgba(255, 71, 87, 0.18);
            border: 1px solid rgba(255, 71, 87, 0.6);
            color: #FFD0D6;
            border-radius: 12px;
            padding: 10px 14px;
            font-size: 13px; text-align: center;
          }
          h1, h2, h3 { margin: 0 0 8px; }
          label { display: block; font-size: 11px; text-transform: uppercase; letter-spacing: 1.1px; color: var(--muted); margin: 12px 0 6px; font-weight: 800; }
          input[type="text"], input[type="number"] {
            width: 100%; padding: 14px; border-radius: 12px;
            border: 1.5px solid rgba(255,255,255,0.22);
            background: rgba(4, 7, 46, 0.85); color: white;
            font-size: 17px; font-weight: 600; outline: none;
          }
          input:focus { border-color: var(--gold); }
          .btn {
            width: 100%; padding: 15px 18px; border: none; border-radius: 14px;
            font-size: 17px; font-weight: 900; cursor: pointer;
            transition: transform 0.08s ease;
          }
          .btn:active { transform: scale(0.97); }
          .btn-gold {
            background: linear-gradient(180deg, #FFE055 0%, #E6A400 100%);
            color: #06093A; box-shadow: 0 6px 20px rgba(255, 204, 0, 0.35);
          }
          .btn-blue {
            background: linear-gradient(180deg, #1E32D8 0%, #0C1896 100%);
            color: white; border: 1px solid rgba(255,255,255,0.22);
          }
          .btn-green {
            background: linear-gradient(180deg, #25E58C 0%, #0EAE62 100%);
            color: #032615;
          }
          .swatches { display: flex; flex-wrap: wrap; align-items: center; gap: 10px; margin-top: 6px; }
          .swatch { width: 38px; height: 38px; border-radius: 50%; border: 3px solid rgba(255,255,255,0.22); cursor: pointer; transition: transform 0.12s ease, box-shadow 0.12s ease, border-color 0.12s ease; }
          .swatch.selected { border-color: white; transform: scale(1.14); box-shadow: 0 0 16px rgba(255,255,255,0.7); }
          .swatch-picker-wrap {
            position: relative;
            display: inline-flex; align-items: center; gap: 8px;
            padding: 4px 11px 4px 5px;
            border-radius: 999px;
            background: rgba(255,255,255,0.10);
            border: 2px solid rgba(255,255,255,0.28);
            cursor: pointer;
            margin: 0;
            text-transform: none; letter-spacing: 0;
            color: #FFFFFF; font-size: 12px; font-weight: 800;
          }
          .swatch-picker-wrap.selected { border-color: white; box-shadow: 0 0 16px rgba(255,255,255,0.6); }
          .swatch-rainbow {
            width: 30px; height: 30px; border-radius: 50%;
            background: conic-gradient(#FF3B5C, #FF944D, #FFE047, #25E58C, #00D2FF, #9B6BFF, #FF3B5C);
            display: flex; align-items: center; justify-content: center;
            border: 2px solid rgba(255,255,255,0.7);
          }
          .swatch-rainbow-dot {
            width: 14px; height: 14px; border-radius: 50%;
            border: 2px solid #FFFFFF;
            box-shadow: 0 0 6px rgba(0,0,0,0.6);
          }
          .swatch-picker-wrap input[type="color"] {
            position: absolute; inset: 0; opacity: 0; width: 100%; height: 100%; cursor: pointer; border: none; padding: 0;
          }
          .sig-wrap {
            background: #040840; border: 1.5px dashed rgba(130, 175, 255, 0.45);
            border-radius: 12px; overflow: hidden; position: relative;
          }
          #sigCanvas { width: 100%; height: 96px; display: block; touch-action: none; }
          .sig-clear {
            position: absolute; top: 6px; right: 6px;
            background: rgba(255,255,255,0.16); color: white;
            border: none; border-radius: 8px; padding: 4px 8px; font-size: 11px;
          }

          /* 3D Handheld Studio Buzzer Stage */
          .buzzer-stage {
            flex: 1; display: flex; flex-direction: column;
            justify-content: center; align-items: center; gap: 14px; padding: 4px 0;
          }
          .clue-preview {
            background: radial-gradient(circle at center, #0E1AFF 0%, #060BB8 90%);
            border: 2px solid rgba(255,255,255,0.24);
            border-radius: 16px; padding: 14px 16px; width: 100%; text-align: center;
            box-shadow: 0 10px 24px rgba(0,0,0,0.45);
          }
          .clue-cat { font-size: 12px; font-weight: 900; letter-spacing: 1.4px; color: var(--gold); text-transform: uppercase; }
          .clue-text { font-family: Georgia, "Times New Roman", serif; font-size: 16px; line-height: 1.35; margin-top: 7px; text-transform: uppercase; text-shadow: 1px 1px 0 rgba(0,0,0,0.7); }

          /* Metallic Plunger Housing + LED Halo */
          .plunger-housing {
            width: 266px; height: 266px;
            border-radius: 50%;
            background: radial-gradient(circle at 30% 25%, #5A6482 0%, #1F2538 55%, #0B0E1A 100%);
            padding: 16px;
            display: flex; align-items: center; justify-content: center;
            position: relative;
            box-shadow: 0 18px 42px rgba(0,0,0,0.75), inset 0 2px 3px rgba(255,255,255,0.35);
          }
          .plunger-housing.open-halo {
            box-shadow: 0 0 0 4px #FFF4B8, 0 0 45px rgba(255, 204, 0, 0.9), 0 18px 42px rgba(0,0,0,0.75);
            animation: haloPulse 0.85s infinite alternate;
          }
          .plunger-housing.rebound-halo {
            box-shadow: 0 0 0 3px rgba(255, 204, 0, 0.65), 0 0 26px rgba(255, 204, 0, 0.45), 0 16px 36px rgba(0,0,0,0.75);
          }
          .plunger-housing.locked-halo {
            box-shadow: 0 0 0 4px #FF6B7B, 0 0 34px rgba(255, 71, 87, 0.85);
            animation: lockShake 0.34s ease;
          }
          .plunger-housing.active-halo {
            box-shadow: 0 0 0 4px #A7FFD6, 0 0 42px rgba(22, 214, 125, 0.9);
          }
          @keyframes haloPulse {
            from { transform: scale(1); }
            to { transform: scale(1.03); }
          }
          @keyframes lockShake {
            0%, 100% { transform: translateX(0); }
            20% { transform: translateX(-10px); }
            40% { transform: translateX(10px); }
            60% { transform: translateX(-7px); }
            80% { transform: translateX(7px); }
          }
          .plunger-cap {
            width: 100%; height: 100%;
            border-radius: 50%;
            border: 4px solid rgba(255,255,255,0.28);
            cursor: pointer; user-select: none;
            display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 6px;
            text-transform: uppercase; font-weight: 900; letter-spacing: 1.4px;
            position: relative;
            transition: transform 0.06s ease, box-shadow 0.06s ease;
          }
          .plunger-cap::before {
            content: '';
            position: absolute; top: 10px; left: 22%; width: 56%; height: 30%;
            border-radius: 50%;
            background: linear-gradient(180deg, rgba(255,255,255,0.42), rgba(255,255,255,0));
            pointer-events: none;
          }
          .plunger-cap:not(:disabled):active {
            transform: translateY(7px) scale(0.96);
          }
          .cap-wait {
            background: radial-gradient(circle at 38% 28%, #34449E, #161F5E 68%, #0C123B 100%);
            color: #A7B4F2;
            box-shadow: 0 9px 0 #090D2B, inset 0 -6px 14px rgba(0,0,0,0.5);
          }
          .cap-rebound {
            background: radial-gradient(circle at 38% 28%, #5F54E8, #281F91 70%, #150F59 100%);
            color: #FFF0A8;
            box-shadow: 0 9px 0 #0F0A42, inset 0 -6px 14px rgba(0,0,0,0.45);
          }
          .cap-open {
            background: radial-gradient(circle at 38% 28%, #FFF08A, #FFBD00 62%, #C98200 100%);
            color: #06093A;
            border-color: #FFF7C2;
            box-shadow: 0 10px 0 #8F5B00, inset 0 -6px 14px rgba(140, 80, 0, 0.45);
          }
          .cap-open:active { box-shadow: 0 3px 0 #8F5B00 !important; }
          .cap-locked {
            background: radial-gradient(circle at 38% 28%, #FF6B7B, #C71B2E 68%, #7D0D1A 100%);
            color: white; border-color: #FFB0B9;
            box-shadow: 0 9px 0 #5C0812;
          }
          .cap-active {
            background: radial-gradient(circle at 38% 28%, #5CFFB3, #12B86A 68%, #087A44 100%);
            color: #032615; border-color: #C4FFE3;
            box-shadow: 0 9px 0 #04542E;
          }
          .speed-pill {
            background: rgba(22, 214, 125, 0.18);
            border: 1.5px solid var(--green);
            color: #8CFFC8;
            font-size: 14px; font-weight: 900; letter-spacing: 0.6px;
            padding: 5px 14px; border-radius: 999px;
          }

          /* Daily Double Shimmer Takeover */
          .dd-card {
            background: radial-gradient(circle at top, #2032FF 0%, #070D6B 75%);
            border: 2.5px solid var(--gold);
            border-radius: 20px; padding: 18px;
            box-shadow: 0 0 38px rgba(255, 204, 0, 0.35), 0 14px 36px rgba(0,0,0,0.6);
            position: relative; overflow: hidden;
          }
          .dd-title {
            font-size: 28px; font-weight: 900; letter-spacing: 2px;
            background: linear-gradient(90deg, #FFE066, #FFFFFF, #FFD651, #FFE066);
            background-size: 220% auto;
            -webkit-background-clip: text; -webkit-text-fill-color: transparent;
            animation: shimmer 2.2s linear infinite;
          }
          @keyframes shimmer { to { background-position: 220% center; } }

          /* Classic Blue Light-Pen Final Peril Tablet */
          .lightpen-card {
            background: linear-gradient(180deg, #071485 0%, #030948 100%);
            border: 3px solid #69B4FF;
            border-radius: 18px; padding: 18px;
            box-shadow: 0 0 28px rgba(105, 180, 255, 0.35), inset 0 0 24px rgba(6, 12, 233, 0.65);
          }
          .lightpen-input {
            font-family: "Marker Felt", "Snell Roundhand", "Bradley Hand", Georgia, serif !important;
            font-size: 22px !important;
            background: rgba(2, 6, 48, 0.9) !important;
            border: 2px solid #7BC0FF !important;
            color: #FFFFFF !important;
            text-shadow: 0 0 8px rgba(160, 215, 255, 0.7);
          }

          /* Voice Hero & Live Reactive Meter */
          .voice-hero {
            background: linear-gradient(135deg, #1B30C7 0%, #0D197E 100%);
            border: 2px solid var(--gold);
            border-radius: 18px; padding: 16px;
            text-align: center; display: flex; flex-direction: column; align-items: center; gap: 10px;
            transition: border-color 0.2s ease, box-shadow 0.2s ease;
          }
          .voice-hero.is-live {
            border-color: var(--green);
            box-shadow: 0 0 28px rgba(22, 214, 125, 0.55), inset 0 0 24px rgba(22, 214, 125, 0.14);
          }
          .live-onair-pill {
            display: inline-flex; align-items: center; gap: 8px;
            padding: 6px 14px; border-radius: 999px;
            background: rgba(22, 214, 125, 0.2);
            border: 1.5px solid var(--green);
            color: #9AFFCC; font-size: 13px; font-weight: 900; letter-spacing: 1px;
          }
          .live-dot {
            width: 10px; height: 10px; border-radius: 50%;
            background: #FF4757; box-shadow: 0 0 10px #FF4757;
            animation: dotPulse 0.85s ease-in-out infinite alternate;
          }
          @keyframes dotPulse { from { opacity: 0.45; transform: scale(0.85); } to { opacity: 1; transform: scale(1.2); } }
          .eq-bars {
            display: flex; align-items: center; justify-content: center; gap: 5px;
            height: 28px; width: 100%;
          }
          .eq-bar {
            width: 7px; height: 8px; border-radius: 999px;
            background: linear-gradient(180deg, #9AFFCC 0%, #16D67D 65%, #FFD651 100%);
            transition: height 0.06s linear;
          }
          .thinking-card {
            width: 100%;
            background: linear-gradient(135deg, rgba(14, 28, 122, 0.94), rgba(6, 12, 68, 0.96));
            border: 2.5px solid var(--gold);
            border-radius: 18px; padding: 20px 16px;
            display: flex; flex-direction: column; align-items: center; gap: 12px;
            box-shadow: 0 0 30px rgba(255, 204, 0, 0.35);
          }
          .spin-ring {
            width: 36px; height: 36px; border-radius: 50%;
            border: 4px solid rgba(255, 204, 0, 0.22);
            border-top-color: var(--gold);
            border-right-color: #00D2FF;
            animation: spin360 0.75s linear infinite;
          }
          .spin-ring-sm {
            width: 18px; height: 18px; border-radius: 50%;
            border: 2.5px solid rgba(255, 204, 0, 0.25);
            border-top-color: var(--gold);
            animation: spin360 0.75s linear infinite;
            flex-shrink: 0;
          }
          @keyframes spin360 { to { transform: rotate(360deg); } }
          .mic-btn {
            width: 100%; padding: 17px; border-radius: 14px; border: none;
            font-size: 18px; font-weight: 900; cursor: pointer;
            display: flex; align-items: center; justify-content: center; gap: 10px;
          }
          .mic-idle { background: linear-gradient(180deg, #FFE055 0%, #E6A400 100%); color: #06093A; }
          .mic-recording { background: linear-gradient(180deg, #FF5566 0%, #C81D2E 100%); color: white; animation: haloPulse 0.65s infinite alternate; }
          .meter-bar { width: 100%; height: 12px; border-radius: 999px; background: rgba(255,255,255,0.14); overflow: hidden; }
          .meter-fill { height: 100%; width: 4%; background: linear-gradient(90deg, #16D67D, #FFD651, #FF4757); transition: width 0.06s linear; }
          .live-caption {
            width: 100%;
            min-height: 44px;
            display: flex; align-items: center; justify-content: center;
            padding: 10px 14px;
            border-radius: 12px;
            background: rgba(2, 6, 48, 0.78);
            border: 1.5px solid rgba(22, 214, 125, 0.65);
            color: #FFFFFF;
            font-size: 17px; font-weight: 800; line-height: 1.3;
            text-align: center;
            word-break: break-word;
            box-shadow: inset 0 0 18px rgba(22, 214, 125, 0.16);
          }
          .live-caption.empty {
            border-color: rgba(255, 255, 255, 0.16);
            color: var(--muted);
            font-size: 13px; font-weight: 600;
            box-shadow: none;
          }

          /* Board Selection Grid */
          .cat-block {
            background: rgba(6, 12, 110, 0.88);
            border: 1px solid rgba(255,255,255,0.16);
            border-radius: 14px; padding: 11px; margin-bottom: 0;
            display: flex; flex-direction: column; justify-content: space-between;
          }
          .cat-title { font-size: 12px; font-weight: 900; letter-spacing: 0.8px; color: white; text-transform: uppercase; margin-bottom: 8px; }
          .val-row { display: grid; grid-template-columns: repeat(5, 1fr); gap: 6px; }
          .val-btn {
            padding: 11px 4px; border-radius: 10px;
            border: 1px solid rgba(255,204,0,0.45);
            background: linear-gradient(180deg, #0A14F6, #060CB8);
            color: var(--gold); font-weight: 900; font-size: 14px; cursor: pointer;
          }
          .val-btn:disabled { background: rgba(4, 7, 46, 0.5); border-color: rgba(255,255,255,0.08); color: rgba(255,255,255,0.2); cursor: default; }
          .quick-chips { display: grid; grid-template-columns: repeat(2, 1fr); gap: 8px; margin: 10px 0; }
          .chip {
            padding: 12px 10px; border-radius: 12px;
            border: 1px solid rgba(255,204,0,0.45);
            background: rgba(6, 12, 233, 0.55); color: var(--gold-bright);
            font-weight: 800; font-size: 14px; cursor: pointer;
          }
          .subtle { font-size: 13px; color: var(--muted); text-align: center; }
          .row-inline { display: flex; gap: 8px; margin-top: 8px; }

          /* iPad Portrait & Tablet Studio Lectern Layout (700px+) */
          @media (min-width: 700px) {
            .app {
              max-width: 860px;
              padding: max(18px, env(safe-area-inset-top)) max(24px, env(safe-area-inset-right)) max(26px, env(safe-area-inset-bottom)) max(24px, env(safe-area-inset-left));
              gap: 16px;
            }
            #main { gap: 16px; }
            .tablet-centered {
              max-width: 680px;
              margin: auto;
            }
            .lectern-header {
              padding: 14px 20px;
              border-radius: 20px;
              border-top-width: 8px;
            }
            .logo-sm { font-size: 20px; letter-spacing: 2.5px; }
            .rank-pill { font-size: 14px; padding: 5px 14px; }
            .sfx-toggle { font-size: 15px; padding: 5px 12px; }
            .led-screen { padding: 10px 18px; border-radius: 12px; }
            .led-score { font-size: 36px; }
            .lectern-sig { height: 38px; max-width: 170px; }
            .lectern-name { font-size: 18px; }
            .card, .dd-card, .lightpen-card { padding: 24px; border-radius: 22px; }
            .banner { font-size: 15px; padding: 12px 18px; }
            .clue-preview { padding: 22px 26px; border-radius: 20px; }
            .clue-cat { font-size: 14px; letter-spacing: 1.8px; }
            .clue-text { font-size: 22px; line-height: 1.38; margin-top: 10px; }
            .clue-photo { max-height: 290px; margin: 12px auto; }
            .plunger-housing { width: 320px; height: 320px; padding: 20px; }
            .plunger-title { font-size: 36px; }
            .plunger-sub { font-size: 14px; }
            .speed-pill { font-size: 16px; padding: 7px 18px; }
            .voice-hero { padding: 20px; gap: 12px; border-radius: 20px; }
            .mic-btn { padding: 20px; font-size: 20px; }
            .live-caption { font-size: 20px; min-height: 52px; padding: 12px 18px; }
            .board-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 12px; }
            .cat-block { padding: 14px; border-radius: 16px; }
            .cat-title { font-size: 13px; margin-bottom: 10px; }
            .val-btn { padding: 14px 6px; font-size: 16px; border-radius: 11px; }
            .quick-chips.dd-chips { grid-template-columns: repeat(4, 1fr); }
            #sigCanvas { height: 136px; }
            .swatch { width: 44px; height: 44px; }
          }

          /* iPad Landscape Panoramic Two-Column Studio Lectern (960px+ wide) */
          @media (min-width: 960px) and (min-height: 540px) {
            .app {
              max-width: 1140px;
              padding: max(18px, env(safe-area-inset-top)) max(28px, env(safe-area-inset-right)) max(24px, env(safe-area-inset-bottom)) max(28px, env(safe-area-inset-left));
            }
            .board-grid {
              grid-template-columns: repeat(3, minmax(0, 1fr));
              gap: 14px;
            }
            .buzzer-stage {
              display: grid;
              grid-template-columns: minmax(0, 1.15fr) minmax(350px, 0.85fr);
              gap: 26px;
              align-items: center;
              padding: 8px 0;
            }
            .stage-clue-col {
              justify-content: center;
            }
            .stage-action-col {
              justify-content: center;
            }
            .clue-preview {
              padding: 26px 28px;
              min-height: 220px;
              display: flex;
              flex-direction: column;
              justify-content: center;
            }
            .clue-text { font-size: 24px; }
            .clue-photo { max-height: 330px; }
            .plunger-housing { width: 344px; height: 344px; padding: 22px; }
            .plunger-title { font-size: 38px; }
          }

          /* The player controls belong to the same blue-and-gold stage as the TV. */
          @font-face { font-family: "Peril Fraunces"; src: url("/fraunces.ttf") format("truetype");
            font-weight: 400 900; font-display: swap; }
          :root {
            color-scheme: dark;
            --stage: #101b35;
            --stage-panel: #192a52;
            --stage-blue: #2147dd;
            --stage-edge: #576d9e;
            --muted: #cad7f4;
          }
          html, body { background: var(--stage); color: white; }
          #micNotice:empty, #headerSlot:empty { display: none; }
          .lectern-header {
            background: var(--stage-panel); border: 1px solid var(--stage-edge);
            border-top: 5px solid var(--accent); border-radius: 9px; box-shadow: none;
          }
          .lectern-top-row { flex-wrap: wrap; }
          .logo-sm { font-size: 25px; letter-spacing: -.04em; text-shadow: none; }
          .lectern-body { margin-top: 4px; }
          .lectern-id { align-items: flex-start; max-width: 58%; }
          .lectern-name { font-size: 1rem; color: white; letter-spacing: 0; }
          .led-screen { flex: 0 1 auto; background: transparent; border: 0; padding: 0 4px; box-shadow: none; }
          .led-score { font-size: 1.7rem; color: var(--gold); text-shadow: none; letter-spacing: 0; }
          .led-score.neg { color: #ffb9c1; }
          .rank-pill { font-size: .875rem; white-space: normal; }
          .sfx-toggle { min-width: 44px; min-height: 44px; }
          .phase-panel, .card, .dd-card, .lightpen-card {
            background: var(--stage-panel); color: white; border: 1px solid var(--stage-edge);
            border-radius: 10px; box-shadow: none;
          }
          .phase-panel {
            padding: 18px; display: grid; gap: 13px; width: 100%; max-width: 620px; margin: 0 auto;
          }
          .phase-panel h2, .card h2 { font-size: 1.85rem; line-height: 1.12; letter-spacing: -.035em; }
          .phase-panel p, .phase-panel label { font-size: 1rem; line-height: 1.42; margin: 0; }
          .phase-panel .phase-status {
            color: var(--stage); background: var(--gold); font-weight: 850;
            width: fit-content; padding: 6px 10px; border-radius: 5px;
          }
          .phase-panel .evidence {
            background: var(--stage); border: 1px solid var(--stage-edge); border-radius: 8px;
            padding: 12px; display: grid; gap: 6px; overflow-wrap: anywhere;
          }
          .phase-panel .choices { display: flex; flex-wrap: wrap; gap: 8px; }
          .phase-panel .choices .btn { flex: 1 1 125px; }
          .ready-stage {
            background: var(--stage-blue); color: white; border-radius: 7px;
            text-align: center; padding: 18px 12px; display: grid; gap: 6px;
          }
          .ready-stage strong { font-size: 1.1rem; color: var(--gold); overflow-wrap: anywhere; }
          .ready-stage .countdown-number {
            font-size: 3.75rem; line-height: 1; font-weight: 900; font-variant-numeric: tabular-nums;
          }
          .card label, .dd-card label, .lightpen-card label,
          .phase-panel label { color: var(--muted); font-size: 1rem; text-transform: none; letter-spacing: 0; }
          .card input[type=text], .card input[type=number], .phase-panel textarea {
            color: white; background: var(--stage); border: 1px solid var(--stage-edge);
            border-radius: 7px; min-height: 44px; font-size: 1rem;
          }
          .phase-panel textarea { min-height: 82px; padding: 10px; font-family: inherit; width: 100%; }
          .card input::placeholder, .phase-panel textarea::placeholder { color: var(--muted); }
          .btn, .chip, .val-btn, .mic-btn { min-height: 44px; font-size: 1rem; }
          .btn-gold, .phase-panel .btn-blue { background: var(--gold); color: var(--stage); box-shadow: none; }
          #rulingShortcut:not([hidden]) { display: grid; gap: 8px; margin: 8px 0 12px; }
          #rulingShortcut .review-action {
            display: grid; grid-template-columns: minmax(0, 1fr) auto; gap: 4px 12px;
            align-items: center; text-align: left; padding: 10px 14px; border: 2px solid var(--gold);
          }
          .review-action strong { font-size: 1rem; overflow-wrap: anywhere; }
          .review-action span { font-size: .875rem; grid-column: 1; }
          .review-action b { grid-column: 2; grid-row: 1 / span 2; }
          #rulingAnnouncement:not(:empty) {
            border: 2px solid var(--gold); border-radius: 8px; margin: 8px 0;
            padding: 10px 14px; font-weight: 800; color: var(--gold); background: var(--stage);
          }
          #rulingPanel:not([hidden]) { margin-top: 18px; }
          .btn-glass, #passPick {
            background: var(--stage); color: white; border: 1px solid #8b9ec8; box-shadow: none;
          }
          .btn:focus-visible, .chip:focus-visible, .val-btn:focus-visible,
          .swatch:focus-visible, summary:focus-visible, input:focus-visible, textarea:focus-visible {
            outline: 3px solid white; outline-offset: 3px;
          }
          .swatch { width: 44px; height: 44px; }
          .card details { margin-top: 12px; }
          .card summary { padding: 10px 0; font-weight: 750; cursor: pointer; }
          .clue-preview, .cat-block { background: var(--stage-blue); color: white; box-shadow: none; border-radius: 8px; }
          .voice-hero { background: var(--stage-panel); color: white; box-shadow: none; border-radius: 9px; }
          .clue-text {
            font-family: var(--stage-clue-font, "Peril Fraunces"), Georgia, serif;
            font-size: clamp(1.22rem, 2.9vw, 1.85rem); font-weight: 700;
            text-transform: none; text-shadow: none; line-height: 1.3; overflow-wrap: anywhere;
          }
          .clue-cat, .cat-title { font-size: .95rem; color: var(--gold); }
          .val-btn { background: #122ba3; color: var(--gold); }
          .val-btn:disabled { color: #9aaed8; }
          .subtle, .card p { color: var(--muted); font-size: .965rem; line-height: 1.38; }
          .banner { background: #332952; border-color: var(--gold); color: #fff2c2; font-size: .97rem; }
          .warn-banner { background: #442637; color: #ffd5dd; border-color: #e28e9c; }
          .warn-banner a { color: #fff0f2 !important; }
          .dd-card .dd-title { color: var(--gold); background: none; -webkit-text-fill-color: currentColor; }
          .plunger-housing.open-halo {
            border-color: white; box-shadow: 0 0 0 3px var(--stage), 0 0 0 6px white; animation: none;
          }
          .plunger-cap.cap-open { color: var(--stage); background: #fbfcff; box-shadow: 0 5px 0 #7280a1; }
          .cap-open .plunger-title, .cap-open .plunger-sub { color: var(--stage); text-shadow: none; }
          .plunger-housing { width: min(268px, 82vw); height: min(268px, 82vw); }
          #joinForm { box-shadow: none !important; }
          @media (min-width: 900px) {
            .plunger-housing { width: min(344px, 36vw); height: min(344px, 36vw); }
          }
          @media (prefers-reduced-motion: reduce) {
            .plunger-housing, .plunger-cap, .dd-title, .live-dot, .score-delta-pop { animation-duration: .01ms !important; }
          }
        </style>
        </head>
        <body>
        <canvas id="confettiCanvas"></canvas>
        <div class="app" id="app">
          <div id="headerSlot"></div>
          <div id="countdownWrap" class="countdown-wrap"><div id="countdownFill" class="countdown-fill"></div></div>
          <div id="micNotice"></div>
          <div id="rulingAnnouncement" role="status"></div>
          <section id="rulingShortcut" aria-label="Ruling reviews" hidden></section>
          <div id="main"></div>
          <div id="rulingPanel" hidden></div>
        </div>

        <script>
        (() => {
          const urlParams = new URLSearchParams(window.location.search);
          const prefillCode = (urlParams.get('code') || '').toUpperCase();
          const colors = ['#F5B700', '#00D2FF', '#FF5A7E', '#4EE198', '#B47BFF', '#FF944D'];

          let ws = null;
          let state = null;
          let myPlayerId = localStorage.getItem('peril_player_id') || null;
          let seatToken = localStorage.getItem('peril_seat_token') || null;
          let myName = localStorage.getItem('peril_player_name') || '';
          let mySpokenName = localStorage.getItem('peril_player_spoken_name') || '';
          let myOccupation = localStorage.getItem('peril_player_occupation') || '';
          let pronunciationStatus = '';
          let myColor = localStorage.getItem('peril_player_color') || colors[Math.floor(Math.random() * colors.length)];
          function saveSpokenNameLocally(val) {
            mySpokenName = (val || '').trim().slice(0, 36);
            try {
              if (mySpokenName) localStorage.setItem('peril_player_spoken_name', mySpokenName);
              else localStorage.removeItem('peril_player_spoken_name');
            } catch (_) {}
          }
          function saveOccupationLocally(val) {
            myOccupation = (val || '').trim().slice(0, 60);
            try {
              if (myOccupation) localStorage.setItem('peril_player_occupation', myOccupation);
              else localStorage.removeItem('peril_player_occupation');
            } catch (_) {}
          }
          let joinedRoomCode = prefillCode;
          let mySigDataURL = null;
          try {
            const savedSig = localStorage.getItem('peril_player_signature');
            if (savedSig && savedSig.startsWith('data:image/')) mySigDataURL = savedSig;
          } catch (_) {}
          function saveSignatureLocally(dataURL) {
            mySigDataURL = (dataURL && dataURL.startsWith('data:image/')) ? dataURL : null;
            try {
              if (mySigDataURL) localStorage.setItem('peril_player_signature', mySigDataURL);
              else localStorage.removeItem('peril_player_signature');
            } catch (_) {}
          }
          let lockoutUntil = 0;
          let lastError = null;
          let localStatusText = null;
          let joined = false;
          let triedSavedSeat = false;
          let serverClockOffsetMs = 0;
          let deadlineStartMs = null;
          let deadlineEndMs = null;
          let isInteractingWithSlider = false;
          let lastRenderedScreenKey = null;

          // Personal podium feel state
          let phoneSFXEnabled = localStorage.getItem('peril_phone_sfx') !== '0';
          let lastKnownScore = null;
          let displayedScore = 0;
          let scoreDeltaBadge = null;
          let lastCelebratedKey = null;

          // Audio Recorder State (Pure JS 16kHz Mono PCM WAV, zero-feedback silent output!)
          let micStream = null;
          let micStreamRequest = null;
          let audioCtx = null;
          let recordingRequest = 0;
          let recordingStarting = false;
          let captureWatchdog = null;
          let capturedSignal = false;
          let scriptNode = null;
          let sourceNode = null;
          let silentGain = null;
          let recordedChunks = [];
          let recordingMode = null;
          let recordingStartedAt = 0;
          let recordingMaxMs = 8000;
          let lastSpeechAt = 0;
          let heardSpeech = false;
          let speechFrameCount = 0;
          let ambientNoiseFloor = 0.008;
          let micVolume = 0;
          let micAvailable = !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia);
          let autoMicEnabled = localStorage.getItem('peril_auto_mic') !== '0';
          let autoRecordedForClueKey = null;
          let autoRecordedForBoardKey = null;
          let autoRecordedForWagerKey = null;
          let autoMicTimer = null;
          let myAnswerTurnStartedAt = 0;
          let buzzNotifiedClueKey = null;
          let lastBuzzWinSoundAt = 0;
          let buzzGuardTimer = null;
          let finalWagerDraft = null;
          let ddWagerDraft = null;
          let draftFinalText = '';
          let draftAnswerText = '';

          // Live Streaming Browser Speech Captions (runs alongside 16kHz WAV capture for 0ms visual feedback!)
          // Note: On iOS/iPadOS Safari, starting webkitSpeechRecognition hijacks the single AVAudioSession
          // and mutes getUserMedia/AudioContext WAV capture, so we keep WAV primary & skip dual SpeechRec on iOS.
          const isIOSDevice = /iPad|iPhone|iPod/.test(navigator.userAgent)
            || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
          const SpeechRecCtor = isIOSDevice ? null : (window.SpeechRecognition || window.webkitSpeechRecognition || null);
          let liveSpeechRec = null;
          let liveTranscriptText = '';
          let lastLiveSentText = '';
          let lastLiveSentAt = 0;
          let lastLiveTranscriptChangeAt = 0;
          let lastServerLiveTranscript = '';
          let lastAudioPreviewSentAt = 0;
          let lastVoiceRetryNonce = 0;

          function isLikelyIncompleteSpeech(mode, rawText) {
            const cleaned = String(rawText || '').trim().toLowerCase().replace(/[^a-z0-9'\s]/g, ' ').replace(/\s+/g, ' ').trim();
            if (!cleaned) return true;
            const words = cleaned.split(' ').filter(Boolean);
            if (!words.length) return true;
            const last = words[words.length - 1];
            const fillers = new Set(['um', 'uh', 'umm', 'uhh', 'uhm', 'er', 'hm', 'hmm', 'wait', 'hold', 'sorry', 'well', 'like']);
            if (words.every(w => fillers.has(w))) return true;

            if (mode === 'answer') {
              const qStarters = new Set(['what', 'who', 'where', 'when', 'which', 'how', "what's", 'whats', "who's", 'whos', "where's", 'wheres']);
              const qVerbs = new Set(['is', 'are', 'was', 'were']);
              const dangling = new Set(['the', 'a', 'an', 'of', 'in', 'on', 'at', 'to', 'for', 'and', 'or', 'this', 'that', 'my', 'his', 'her']);
              let i = 0;
              while (i < words.length && fillers.has(words[i])) i++;
              if (i < words.length && qStarters.has(words[i])) {
                i++;
                if (i < words.length && qVerbs.has(words[i])) i++;
                while (i < words.length && fillers.has(words[i])) i++;
                if (i >= words.length) return true; // Bare "What is..." / "Who is..."
                if (words.slice(i).every(w => dangling.has(w) || fillers.has(w))) return true; // "What is the..."
              }
              if (dangling.has(last) || fillers.has(last)) return true;
              return false;
            }
            if (mode === 'board_pick') {
              const hasAmountOrHint = /\b(200|400|600|800|1000|1200|1600|2000|two|four|six|eight|ten|twelve|sixteen|twenty|hundred|thousand|top|bottom|lowest|highest|next|same|finish|last)\b/.test(cleaned);
              if (!hasAmountOrHint) return true;
              if (last === 'for' || last === 'the' || fillers.has(last)) return true;
              return false;
            }
            if (mode === 'wager') {
              const hasWagerWord = /\b(\d+|true|all|half|max|everything|hundred|thousand|five|ten|twenty|fifty)\b/.test(cleaned);
              return !hasWagerWord;
            }
            return false;
          }

          function currentDisplayCaption() {
            if (liveTranscriptText) return liveTranscriptText;
            if (state && state.phase === 'playerAnswering' && state.activeClue && state.activeClue.liveTranscript) {
              return state.activeClue.liveTranscript;
            }
            return state?.privateVoiceTranscript || '';
          }

          function updateLiveCaptionDOM() {
            const box = document.getElementById('liveCaptionBox');
            if (!box) return;
            const shown = currentDisplayCaption();
            if (shown) {
              box.className = 'live-caption';
              box.textContent = `"${shown}"`;
            } else {
              box.className = 'live-caption empty';
              box.textContent = box.dataset.placeholder || 'Live captions appear as you speak...';
            }
          }

          function emitLiveTranscript(mode, force) {
            if (mode === 'teach_name') return;
            if (!liveTranscriptText || liveTranscriptText === lastLiveSentText) return;
            const now = Date.now();
            if (!force && (now - lastLiveSentAt) < 130) return;
            lastLiveSentText = liveTranscriptText;
            lastLiveSentAt = now;
            send({ type: 'live_transcript', playerId: myPlayerId, text: liveTranscriptText, mode: mode });
          }

          function startLiveSpeech(mode) {
            stopLiveSpeech();
            liveTranscriptText = '';
            lastLiveSentText = '';
            lastLiveSentAt = 0;
            updateLiveCaptionDOM();
            if (!SpeechRecCtor || mode === 'final_answer') return;
            try {
              const rec = new SpeechRecCtor();
              rec.continuous = true;
              rec.interimResults = true;
              rec.maxAlternatives = 1;
              rec.lang = 'en-US';
              liveSpeechRec = rec;
              rec.onresult = (ev) => {
                if (liveSpeechRec !== rec || !recordingMode) return;
                let combined = '';
                let hasFinal = false;
                for (let i = 0; i < ev.results.length; i++) {
                  const res = ev.results[i];
                  if (res && res[0] && res[0].transcript) {
                    combined += res[0].transcript;
                    if (res.isFinal) hasFinal = true;
                  }
                }
                const cleaned = combined.replace(/\s+/g, ' ').trim();
                if (cleaned && cleaned !== liveTranscriptText) {
                  liveTranscriptText = cleaned;
                  lastLiveTranscriptChangeAt = Date.now();
                  lastSpeechAt = Math.max(lastSpeechAt, lastLiveTranscriptChangeAt);
                  updateLiveCaptionDOM();
                  emitLiveTranscript(mode, hasFinal);
                }
              };
              rec.onerror = () => { if (liveSpeechRec === rec) liveSpeechRec = null; };
              rec.onend = () => { if (liveSpeechRec === rec) liveSpeechRec = null; };
              rec.start();
            } catch (_) {
              liveSpeechRec = null;
            }
          }

          function stopLiveSpeech() {
            if (liveSpeechRec) {
              const r = liveSpeechRec;
              liveSpeechRec = null;
              try { r.onresult = null; r.onerror = null; r.onend = null; r.stop(); } catch (_) {}
            }
          }

          // Lightweight Local Phone SFX (subtle buzzer click / ding / lockout thud)
          let phoneAudioCtx = null;
          function playPhoneBeep(kind) {
            if (!phoneSFXEnabled) return;
            try {
              const AC = window.AudioContext || window.webkitAudioContext;
              if (!phoneAudioCtx && AC) phoneAudioCtx = new AC();
              if (!phoneAudioCtx) return;
              if (phoneAudioCtx.state === 'suspended') phoneAudioCtx.resume();
              const t = phoneAudioCtx.currentTime;
              const osc = phoneAudioCtx.createOscillator();
              const g = phoneAudioCtx.createGain();
              osc.connect(g); g.connect(phoneAudioCtx.destination);
              if (kind === 'click') {
                osc.type = 'triangle'; osc.frequency.setValueAtTime(520, t); osc.frequency.exponentialRampToValueAtTime(220, t + 0.045);
                g.gain.setValueAtTime(0.14, t); g.gain.exponentialRampToValueAtTime(0.001, t + 0.05);
                osc.start(t); osc.stop(t + 0.06);
              } else if (kind === 'win_buzz') {
                // Ultra-crisp 75ms chime so it finishes well before the mic opens (never leaks into answer WAV!)
                osc.type = 'sine'; osc.frequency.setValueAtTime(660, t); osc.frequency.setValueAtTime(990, t + 0.03);
                g.gain.setValueAtTime(0.11, t); g.gain.exponentialRampToValueAtTime(0.001, t + 0.075);
                osc.start(t); osc.stop(t + 0.08);
              } else if (kind === 'lockout') {
                osc.type = 'sawtooth'; osc.frequency.setValueAtTime(160, t);
                g.gain.setValueAtTime(0.12, t); g.gain.exponentialRampToValueAtTime(0.001, t + 0.16);
                osc.start(t); osc.stop(t + 0.18);
              } else if (kind === 'correct') {
                osc.type = 'triangle'; osc.frequency.setValueAtTime(523.25, t); osc.frequency.setValueAtTime(659.25, t + 0.06); osc.frequency.setValueAtTime(783.99, t + 0.12);
                g.gain.setValueAtTime(0.14, t); g.gain.exponentialRampToValueAtTime(0.001, t + 0.30);
                osc.start(t); osc.stop(t + 0.32);
              }
            } catch (_) {}
          }

          // Confetti Burst Engine
          let confettiParticles = [];
          let confettiRAF = null;
          function fireConfetti(count = 55) {
            const canvas = document.getElementById('confettiCanvas');
            if (!canvas) return;
            canvas.width = window.innerWidth;
            canvas.height = window.innerHeight;
            const palette = ['#FFD651', '#16D67D', '#00D2FF', '#FFFFFF', '#FF5A7E'];
            for (let i = 0; i < count; i++) {
              confettiParticles.push({
                x: canvas.width * (0.2 + Math.random() * 0.6),
                y: canvas.height * 0.35,
                vx: (Math.random() - 0.5) * 11,
                vy: -Math.random() * 11 - 3,
                size: 5 + Math.random() * 6,
                rot: Math.random() * Math.PI * 2,
                vr: (Math.random() - 0.5) * 0.3,
                color: palette[i % palette.length],
                life: 1.0
              });
            }
            if (!confettiRAF) animateConfetti();
          }
          function animateConfetti() {
            const canvas = document.getElementById('confettiCanvas');
            if (!canvas) return;
            const ctx = canvas.getContext('2d');
            ctx.clearRect(0, 0, canvas.width, canvas.height);
            confettiParticles = confettiParticles.filter(p => p.life > 0.02);
            for (const p of confettiParticles) {
              p.x += p.vx; p.y += p.vy; p.vy += 0.34; p.rot += p.vr; p.life -= 0.016;
              ctx.save();
              ctx.globalAlpha = Math.max(0, p.life);
              ctx.translate(p.x, p.y);
              ctx.rotate(p.rot);
              ctx.fillStyle = p.color;
              ctx.fillRect(-p.size / 2, -p.size / 2, p.size, p.size * 0.6);
              ctx.restore();
            }
            if (confettiParticles.length > 0) confettiRAF = requestAnimationFrame(animateConfetti);
            else confettiRAF = null;
          }

          async function requestWakeLock() {
            try { if ('wakeLock' in navigator) await navigator.wakeLock.request('screen'); } catch (_) {}
          }

          function connectWS() {
            const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
            ws = window.createPerilTransport(`${proto}//${location.host}/ws`);
            ws.onTransportChange = () => {
              const p = me();
              if (p) renderHeader(p);
            };
            ws.onopen = () => {
              triedSavedSeat = false;
              window.perilLoadStageFont();
              render(true);
            };
            ws.onmessage = (ev) => {
              try {
                const msg = JSON.parse(ev.data);
                if (msg.type === 'joined' && msg.playerId) {
                  myPlayerId = msg.playerId;
                  localStorage.setItem('peril_player_id', myPlayerId);
                  if (msg.seatToken) {
                    seatToken = msg.seatToken;
                    localStorage.setItem('peril_seat_token', seatToken);
                  }
                  joined = true;
                  lastError = null;
                  requestWakeLock();
                }
                if (msg.type === 'error') lastError = msg.error;
                if (msg.type === 'name_pronunciation_result') {
                  if (msg.spokenName) {
                    saveSpokenNameLocally(msg.spokenName);
                    pronunciationStatus = `Host will say: "${msg.spokenName}"`;
                  } else {
                    pronunciationStatus = 'Could not hear your name — try again or type it.';
                  }
                  const joinInp = document.getElementById('spokenNameInput');
                  if (joinInp) joinInp.value = mySpokenName;
                  const lobbyInp = document.getElementById('lobbySpokenNameInput');
                  if (lobbyInp) lobbyInp.value = mySpokenName;
                  updatePronunciationUI();
                }
                if (msg.type === 'lockout') {
                  lockoutUntil = Date.now() + (msg.lockoutMs || 250);
                  playPhoneBeep('lockout');
                  if (navigator.vibrate) navigator.vibrate([45, 30, 45]);
                  setTimeout(() => render(true), (msg.lockoutMs || 250) + 40);
                }
                if (msg.snapshot) {
                  if (msg.snapshot.serverEpochMs) serverClockOffsetMs = msg.snapshot.serverEpochMs - Date.now();
                  const prevPhase = state ? state.phase : null;
                  const nextServerCaption = msg.snapshot.activeClue?.liveTranscript || msg.snapshot.privateVoiceTranscript || '';
                  if (recordingMode && nextServerCaption && nextServerCaption !== lastServerLiveTranscript) {
                    lastServerLiveTranscript = nextServerCaption;
                    lastLiveTranscriptChangeAt = Date.now();
                    lastSpeechAt = Math.max(lastSpeechAt, lastLiveTranscriptChangeAt);
                  }
                  state = msg.snapshot;
                  if (!joined && !triedSavedSeat && seatToken && myName && state.players.some(p => p.id === myPlayerId)) {
                    triedSavedSeat = sendJoin();
                  }
                  updateScoreAnimation();
                  updateCountdownBounds(state);
                  if (joined) handlePhaseTransitions(prevPhase, state);
                }
                render(false);
              } catch (e) { console.error(e); }
            };
            ws.onclose = () => {
              joined = false;
              clearAutoMicTimer();
              cancelRecording();
              autoRecordedForClueKey = null;
              buzzNotifiedClueKey = null;
              setTimeout(connectWS, 1500);
              render(true);
            };
          }

          function send(obj) {
            if (!ws || ws.readyState !== WebSocket.OPEN) return false;
            ws.send(JSON.stringify(obj));
            return true;
          }

          function sendJoin() {
            return send({ type: 'join', playerId: myPlayerId, seatToken, name: myName,
              spokenName: mySpokenName || undefined, occupation: myOccupation || undefined,
              colorHex: myColor, signatureDataURL: mySigDataURL });
          }

          function me() {
            if (!state || !myPlayerId) return null;
            return state.players.find(p => p.id === myPlayerId) || null;
          }

          function updateScoreAnimation() {
            const p = me();
            if (!p) return;
            document.documentElement.style.setProperty('--accent', p.colorHex || '#FFD651');
            if (lastKnownScore === null) {
              lastKnownScore = p.score;
              displayedScore = p.score;
              return;
            }
            if (p.score !== lastKnownScore) {
              const delta = p.score - lastKnownScore;
              const startVal = displayedScore;
              const endVal = p.score;
              lastKnownScore = p.score;
              scoreDeltaBadge = { delta, id: Date.now() };
              if (delta > 0) {
                playPhoneBeep('correct');
                fireConfetti(42);
              }
              const started = performance.now();
              const dur = 480;
              function step(now) {
                const prog = Math.min(1, (now - started) / dur);
                const eased = 1 - Math.pow(1 - prog, 3);
                displayedScore = Math.round(startVal + (endVal - startVal) * eased);
                const el = document.getElementById('ledScoreVal');
                if (el) {
                  el.textContent = formatMoney(displayedScore);
                  el.className = 'led-score' + (displayedScore < 0 ? ' neg' : '');
                }
                if (prog < 1) requestAnimationFrame(step);
              }
              requestAnimationFrame(step);
            }
          }

          function updateCountdownBounds(st) {
            let newEnd = null;
            if ((st.phase === 'buzzersOpen' || st.phase === 'playerAnswering') && st.activeClue && st.activeClue.answerDeadlineEpochMs) {
              newEnd = st.activeClue.answerDeadlineEpochMs;
            } else if (st.phase === 'finalClueAnswering' && st.finalState && st.finalState.answerDeadlineEpochMs) {
              newEnd = st.finalState.answerDeadlineEpochMs;
            }
            if (newEnd !== deadlineEndMs) {
              deadlineEndMs = newEnd;
              deadlineStartMs = newEnd ? (Date.now() + serverClockOffsetMs) : null;
            }
          }

          setInterval(() => {
            const wrap = document.getElementById('countdownWrap');
            const fill = document.getElementById('countdownFill');
            if (!wrap || !fill) return;
            if (deadlineEndMs && deadlineStartMs) {
              const nowServer = Date.now() + serverClockOffsetMs;
              const total = Math.max(500, deadlineEndMs - deadlineStartMs);
              const rem = Math.max(0, deadlineEndMs - nowServer);
              wrap.className = 'countdown-wrap active';
              fill.style.width = Math.min(100, Math.max(0, (rem / total) * 100)).toFixed(1) + '%';
            } else {
              wrap.className = 'countdown-wrap';
            }
          }, 80);

          function clearAutoMicTimer() {
            if (autoMicTimer) { clearTimeout(autoMicTimer); autoMicTimer = null; }
          }

          function handlePhaseTransitions(prevPhase, nextState) {
            if (nextState.isPaused) {
              clearAutoMicTimer();
              if (recordingStarting || recordingMode) cancelRecording();
              autoRecordedForClueKey = null;
              return;
            }
            if (prevPhase !== nextState.phase) {
              clearAutoMicTimer();
              if (recordingStarting || (recordingMode && recordingMode !== 'teach_name')) cancelRecording();
              localStatusText = null;
              if (nextState.phase !== 'board') autoRecordedForBoardKey = null;
              if (nextState.phase !== 'dailyDoubleWager') autoRecordedForWagerKey = null;
              if (nextState.phase === 'finalClueAnswering') draftFinalText = '';
            }

            const isMyAnswerTurn = nextState.phase === 'playerAnswering'
              && nextState.activeClue
              && nextState.activeClue.activeBuzzerPlayerId === myPlayerId;

            const retryNonce = nextState.voiceRetryNonce || 0;
            const isRetryBump = retryNonce > lastVoiceRetryNonce;
            if (isRetryBump) lastVoiceRetryNonce = retryNonce;

            if (isMyAnswerTurn) {
              const buzzKey = `${nextState.activeClue.categoryTitle}-${nextState.activeClue.value}-${retryNonce}`;
              if (buzzNotifiedClueKey !== buzzKey) {
                buzzNotifiedClueKey = buzzKey;
                draftAnswerText = '';
                if (!isRetryBump) {
                  playPhoneBeep('win_buzz');
                  lastBuzzWinSoundAt = Date.now();
                }
                if (navigator.vibrate) navigator.vibrate(isRetryBump ? [35, 35, 35] : 55);
              }

              // Wait until the TV buzz-in chime has finished playing (micReady === true) before opening the mic!
              const micReady = nextState.activeClue.micReady !== false;
              if (micReady) {
                const key = `${nextState.activeClue.categoryTitle}-${nextState.activeClue.value}-${nextState.activeClue.answerDeadlineEpochMs}-${retryNonce}`;
                if (autoRecordedForClueKey !== key) {
                  clearAutoMicTimer();
                  autoRecordedForClueKey = key;
                  myAnswerTurnStartedAt = Date.now();
                  if (buzzGuardTimer) { clearTimeout(buzzGuardTimer); buzzGuardTimer = null; }
                  buzzGuardTimer = setTimeout(() => {
                    buzzGuardTimer = null;
                    const btn = document.getElementById('answerMicBtn');
                    if (btn && state && state.phase === 'playerAnswering') {
                      btn.disabled = false;
                      btn.style.opacity = '';
                      btn.style.cursor = '';
                      btn.textContent = recordingMode === 'answer'
                        ? '⏹️ Mic Live — Tap Done to Send Now'
                        : '🎙️ Tap to Speak Answer';
                    }
                  }, 750);
                  if (autoMicEnabled && micAvailable && !recordingMode) {
                    // Since the TV chime is already finished when micReady flips true, only wait if the 75ms phone ding just played!
                    const sincePhoneDing = Date.now() - lastBuzzWinSoundAt;
                    const reopenDelayMs = isRetryBump ? 0 : Math.max(0, 140 - sincePhoneDing);
                    const openAnswerMic = () => {
                      autoMicTimer = null;
                      if (state && state.phase === 'playerAnswering' && state.activeClue && state.activeClue.activeBuzzerPlayerId === myPlayerId && state.activeClue.micReady !== false && !recordingMode && autoMicEnabled) {
                        const remMs = state.activeClue.answerDeadlineEpochMs
                          ? Math.max(800, state.activeClue.answerDeadlineEpochMs - (Date.now() + serverClockOffsetMs) - 150)
                          : 8000;
                        // Stays open across the full timeout while thinking, and auto-submits 1.35s after a complete answer (or 3.0s if mid-thought)!
                        startRecording('answer', 1350, remMs);
                        if (isRetryBump) {
                          localStatusText = '🔄 Mic back on — go ahead, finish your answer!';
                          const statusEl = document.getElementById('answerStatusSub');
                          if (statusEl) statusEl.textContent = localStatusText;
                        }
                      }
                    };
                    if (reopenDelayMs === 0) openAnswerMic();
                    else autoMicTimer = setTimeout(openAnswerMic, reopenDelayMs);
                  }
                }
              }
            } else {
              buzzNotifiedClueKey = null;
              if (recordingMode === 'answer' || recordingStarting && prevPhase === 'playerAnswering') {
                myAnswerTurnStartedAt = 0;
                if (buzzGuardTimer) { clearTimeout(buzzGuardTimer); buzzGuardTimer = null; }
                cancelRecording();
              }
            }

            // Auto-enable mic for YOUR BOARD PICK right after the host stops speaking
            // (skipped when only 1 clue remains, since the host auto-introduces & starts it!)
            const remainingClueCount = (nextState.categories || []).reduce((acc, c) => acc + (c.clues || []).filter(q => !q.isUsed).length, 0);
            const isMyBoardTurn = nextState.phase === 'board' && nextState.selectingPlayerId === myPlayerId && remainingClueCount > 1;
            if (isMyBoardTurn && !nextState.hostIsSpeaking) {
              const usedCount = (nextState.categories || []).reduce((acc, c) => acc + (c.clues || []).filter(q => q.isUsed).length, 0);
              const boardKey = `${nextState.round}-${usedCount}-${myPlayerId}-${retryNonce}-${nextState.pickToken || ''}`;
              if (autoMicEnabled && micAvailable && !recordingMode && autoRecordedForBoardKey !== boardKey) {
                autoRecordedForBoardKey = boardKey;
                clearAutoMicTimer();
                autoMicTimer = setTimeout(() => {
                  autoMicTimer = null;
                  if (state && state.phase === 'board' && state.selectingPlayerId === myPlayerId && !state.hostIsSpeaking && !recordingMode && autoMicEnabled) {
                    playPhoneBeep('click');
                    if (navigator.vibrate) navigator.vibrate(30);
                    // Wait 110ms so the phone click chime finishes before mic capture begins!
                    autoMicTimer = setTimeout(() => {
                      autoMicTimer = null;
                      if (state && state.phase === 'board' && state.selectingPlayerId === myPlayerId && !state.hostIsSpeaking && !recordingMode && autoMicEnabled) {
                        // Generous 1.6s post-speech pause (2.6s while waiting for dollar amount) & 20s window!
                        startRecording('board_pick', 1600, 20000);
                        if (isRetryBump) localStatusText = '🔄 Mic back on — say category & amount!';
                      }
                    }, 110);
                  }
                }, 120);
              }
            } else if (!isMyBoardTurn) {
              if (recordingMode === 'board_pick') cancelRecording();
            }

            // Auto-enable mic for YOUR DAILY DOUBLE WAGER right after the host stops speaking!
            const isMyDDWager = nextState.phase === 'dailyDoubleWager'
              && nextState.activeClue
              && nextState.activeClue.dailyDoublePlayerId === myPlayerId;
            if (isMyDDWager && !nextState.hostIsSpeaking) {
              const wagerKey = `${nextState.activeClue.categoryTitle}-${nextState.activeClue.value}-${myPlayerId}-${retryNonce}`;
              if (autoMicEnabled && micAvailable && !recordingMode && autoRecordedForWagerKey !== wagerKey) {
                autoRecordedForWagerKey = wagerKey;
                clearAutoMicTimer();
                autoMicTimer = setTimeout(() => {
                  autoMicTimer = null;
                  if (state && state.phase === 'dailyDoubleWager' && state.activeClue && state.activeClue.dailyDoublePlayerId === myPlayerId && !state.hostIsSpeaking && !recordingMode && autoMicEnabled) {
                    playPhoneBeep('click');
                    if (navigator.vibrate) navigator.vibrate(30);
                    autoMicTimer = setTimeout(() => {
                      autoMicTimer = null;
                      if (state && state.phase === 'dailyDoubleWager' && state.activeClue && state.activeClue.dailyDoublePlayerId === myPlayerId && !state.hostIsSpeaking && !recordingMode && autoMicEnabled) {
                        startRecording('wager', 1250, 18000);
                      }
                    }, 110);
                  }
                }, 120);
              }
            } else if (!isMyDDWager && nextState.phase !== 'dailyDoubleIntro' && nextState.phase !== 'finalCategoryWager') {
              if (recordingMode === 'wager') cancelRecording();
            }

            // Celebrate hitting Daily Double or winning the whole game!
            if ((nextState.phase === 'dailyDoubleIntro' || nextState.phase === 'dailyDoubleWager')
                && nextState.activeClue && nextState.activeClue.dailyDoublePlayerId === myPlayerId) {
              const ddKey = 'dd-' + nextState.activeClue.categoryTitle + '-' + nextState.activeClue.value;
              if (lastCelebratedKey !== ddKey) {
                lastCelebratedKey = ddKey;
                fireConfetti(50);
                if (navigator.vibrate) navigator.vibrate([50, 40, 80]);
              }
            }
            if (nextState.phase === 'gameOver' && myPlayerId) {
              const sorted = [...nextState.players].sort((a, b) => b.score - a.score);
              if (sorted[0] && sorted[0].id === myPlayerId && lastCelebratedKey !== 'gameover-win') {
                lastCelebratedKey = 'gameover-win';
                fireConfetti(110);
              }
            }
          }

          // MARK: - Zero-Feedback 16kHz PCM WAV Mic Capture
          async function ensureMic() {
            if (!micAvailable) return false;
            if (!audioCtx || audioCtx.state === 'closed') {
              const AC = window.AudioContext || window.webkitAudioContext;
              audioCtx = new AC();
              audioCtx.onstatechange = () => {
                if (audioCtx && (audioCtx.state === 'interrupted' || audioCtx.state === 'suspended') && recordingMode) {
                  stopLiveSpeech();
                  audioCtx.resume().catch(() => {});
                }
              };
            }
            // Resume inside the tap, before waiting on the microphone permission prompt.
            const resume = audioCtx.state === 'running' ? Promise.resolve() : audioCtx.resume();
            const hasLiveTrack = micStream?.getAudioTracks().some(t => t.readyState === 'live' && t.enabled && !t.muted);
            if (!hasLiveTrack && !micStreamRequest) {
              micStreamRequest = navigator.mediaDevices.getUserMedia({
                audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true }
              }).then(stream => {
                micStream?.getTracks().forEach(track => track.stop());
                micStream = stream;
              }).finally(() => { micStreamRequest = null; });
            }
            await Promise.all([resume, micStreamRequest]);
            return audioCtx.state === 'running' && micStream?.active;
          }

          async function startRecording(mode, silenceHangoverMs, maxMs) {
            if (recordingStarting) return;
            cancelRecording();
            const request = recordingRequest;
            const clueToken = autoRecordedForClueKey;
            recordingStarting = true;
            let startupTimeout;
            try {
              const ok = await Promise.race([ensureMic(), new Promise(resolve => {
                startupTimeout = setTimeout(() => resolve(false), 2400);
              })]);
              if (request !== recordingRequest) return;
              if (mode === 'answer' && (!joined || state?.isPaused || state?.phase !== 'playerAnswering'
                  || state.activeClue?.activeBuzzerPlayerId !== myPlayerId || clueToken !== autoRecordedForClueKey)) return;
              if (!ok) throw Error('Microphone unavailable');
              recordingMaxMs = maxMs || 10000;
              if (mode === 'answer' && state.activeClue.answerDeadlineEpochMs) {
                recordingMaxMs = Math.max(0, Math.min(recordingMaxMs,
                  state.activeClue.answerDeadlineEpochMs - Date.now() - serverClockOffsetMs - 200));
              }
              const autoSilenceMs = typeof silenceHangoverMs === 'number'
                ? silenceHangoverMs
                : (silenceHangoverMs ? 1200 : 0);
              recordedChunks = [];
              recordingStartedAt = Date.now();
              lastSpeechAt = Date.now();
              lastLiveTranscriptChangeAt = 0;
              lastServerLiveTranscript = '';
              heardSpeech = false;
              capturedSignal = false;
              speechFrameCount = 0;
              ambientNoiseFloor = 0.008;
              lastAudioPreviewSentAt = 0;
              let floorSamples = 0;
              let floorAccum = 0;
              localStatusText = 'Starting microphone…';
              let activitySentAt = 0;

              sourceNode = audioCtx.createMediaStreamSource(micStream);
              scriptNode = audioCtx.createScriptProcessor(2048, 1, 1);
              silentGain = audioCtx.createGain();
              silentGain.gain.value = 0;

              scriptNode.onaudioprocess = (e) => {
                const out = e.outputBuffer.getChannelData(0);
                for (let i = 0; i < out.length; i++) out[i] = 0;
                if (request !== recordingRequest) return;
                if (!recordingMode) {
                  const track = micStream.getAudioTracks()[0];
                  if (!track?.enabled || track.muted || track.readyState !== 'live') return;
                  clearTimeout(captureWatchdog);
                  recordingMode = mode;
                  localStatusText = 'Listening…';
                  startLiveSpeech(mode);
                  render(true);
                }
                const input = e.inputBuffer.getChannelData(0);
                recordedChunks.push(new Float32Array(input));
                let sum = 0;
                for (let i = 0; i < input.length; i++) sum += input[i] * input[i];
                const rms = Math.sqrt(sum / input.length);
                micVolume = Math.min(100, Math.round(rms * 520));
                const fill = document.getElementById('meterFill');
                if (fill) fill.style.width = Math.max(4, micVolume) + '%';
                const eqWrap = document.getElementById('eqBars');
                if (eqWrap) {
                  const bars = eqWrap.children;
                  const weights = [0.45, 0.72, 0.95, 1.0, 0.92, 0.70, 0.45];
                  const t = performance.now() * 0.015;
                  for (let b = 0; b < bars.length; b++) {
                    const jitter = 0.65 + 0.35 * Math.abs(Math.sin(t + b * 1.1));
                    const h = Math.max(6, Math.min(28, 6 + (micVolume / 100) * 24 * weights[b % weights.length] * jitter));
                    bars[b].style.height = h.toFixed(0) + 'px';
                  }
                }

                const now = Date.now();
                const elapsed = now - recordingStartedAt;
                if (elapsed >= 100 && rms > 0.003) capturedSignal = true;
                if (mode === 'answer' && elapsed >= 100 && rms > Math.max(0.012, ambientNoiseFloor * 1.7)
                    && now - activitySentAt >= 350 && send({ type: 'mic_activity' })) {
                  activitySentAt = now;
                }

                // Discard the first 100ms of audio to strip any mic-open click or phone beep tail
                if (elapsed < 100) {
                  recordedChunks.pop();
                  return;
                }

                // Brief mic-open settling window (the TV buzz-in chime has already finished before micReady flips true!)
                const vadArmDelayMs = (mode === 'answer') ? 260 : 300;
                if (elapsed < vadArmDelayMs) {
                  if (elapsed >= 120 && floorSamples < 5) {
                    ambientNoiseFloor = Math.min(0.03, ambientNoiseFloor * 0.9 + Math.min(rms, 0.03) * 0.1);
                  }
                  return;
                }

                // Calibrate ambient room noise floor right AFTER any TV chime has finished
                if (floorSamples < 5) {
                  floorAccum += rms;
                  floorSamples++;
                  ambientNoiseFloor = Math.min(0.035, Math.max(0.005, floorAccum / floorSamples));
                }

                // Hysteresis thresholds: require sustained human speech (~270ms / 6 frames for answers, 4 for picks)
                // to arm auto-stop, so a chime tail, cough, or tap can NEVER cut off a contestant!
                const startThresh = Math.max(0.018, ambientNoiseFloor * 2.6);
                const holdThresh = Math.max(0.012, ambientNoiseFloor * 1.7);
                const requiredFrames = (mode === 'answer') ? 6 : 4;

                if (rms > startThresh) {
                  speechFrameCount++;
                  lastSpeechAt = now;
                  if (speechFrameCount >= requiredFrames) heardSpeech = true;
                } else if (heardSpeech && rms > holdThresh) {
                  lastSpeechAt = now;
                } else if (!heardSpeech) {
                  // Decay stray spikes and gently track quiet room floor
                  speechFrameCount = Math.max(0, speechFrameCount - 1);
                  ambientNoiseFloor = ambientNoiseFloor * 0.96 + Math.min(rms, 0.03) * 0.04;
                }

                // On iOS Safari (where browser SpeechRecognition conflicts with getUserMedia), stream a quick
                // 1s audio preview to the Mac's $0 on-device Apple Speech recognizer so live captions still stream!
                if (!SpeechRecCtor && heardSpeech && recordingMode !== 'final_answer' && recordingMode !== 'teach_name' && (now - lastAudioPreviewSentAt) > 1050 && recordedChunks.length >= 6) {
                  lastAudioPreviewSentAt = now;
                  try {
                    const previewWav = encodeWAVBase64(recordedChunks.slice(), audioCtx.sampleRate, 16000);
                    send({ type: 'live_audio_preview', playerId: myPlayerId, audioBase64: previewWav, audioMimeType: 'audio/wav', mode: recordingMode });
                  } catch (_) {}
                }

                const minElapsedBeforeAutoStop = (mode === 'answer') ? 1600 : 1000;
                const liveTextNow = currentDisplayCaption();
                const incompleteNow = isLikelyIncompleteSpeech(mode, liveTextNow);
                // If the player only got out "What is..." / "Um..." or a category without a dollar amount,
                // hold the mic open much longer so we NEVER cut them off mid-thought!
                let effectiveSilenceMs = autoSilenceMs;
                if (autoSilenceMs > 0 && incompleteNow) {
                  if (mode === 'answer') effectiveSilenceMs = Math.max(autoSilenceMs, 3000);
                  else if (mode === 'board_pick') effectiveSilenceMs = Math.max(autoSilenceMs, 2600);
                  else if (mode === 'wager') effectiveSilenceMs = Math.max(autoSilenceMs, 2200);
                }
                const silenceDuration = now - Math.max(lastSpeechAt, lastLiveTranscriptChangeAt);
                if (autoSilenceMs > 0 && heardSpeech && incompleteNow && silenceDuration > 1150 && silenceDuration < effectiveSilenceMs) {
                  const keepGoingHint = mode === 'board_pick'
                    ? 'Keep going — say the dollar amount too...'
                    : 'Keep going — finish your answer...';
                  if (localStatusText !== keepGoingHint) {
                    localStatusText = keepGoingHint;
                    const statusEl = document.getElementById('answerStatusSub');
                    if (statusEl) statusEl.textContent = localStatusText;
                  }
                }
                if (autoSilenceMs > 0 && heardSpeech && silenceDuration > effectiveSilenceMs && elapsed > minElapsedBeforeAutoStop) {
                  stopAndSendRecording();
                } else if (elapsed > recordingMaxMs) {
                  // On board_pick / wager, don't send empty silence if nobody spoke;
                  // on answer timeout with zero speech detected, send an explicit empty timeout instead of silent WAV!
                  if (!heardSpeech && (recordingMode === 'board_pick' || recordingMode === 'wager')) {
                    cancelRecording();
                    localStatusText = 'Tap mic to speak or tap a tile below.';
                    render(true);
                  } else if (recordingMode === 'answer' && !capturedSignal && !liveTextNow) {
                    cancelRecording();
                    localStatusText = 'Time is up!';
                    render(true);
                    send({ type: 'submit_answer', playerId: myPlayerId, text: '' });
                  } else {
                    stopAndSendRecording();
                  }
                }
              };
              sourceNode.connect(scriptNode);
              scriptNode.connect(silentGain);
              silentGain.connect(audioCtx.destination);
              captureWatchdog = setTimeout(() => {
                if (recordingRequest !== request || recordingMode) return;
                cancelRecording();
                localStatusText = 'No microphone input. Tap the mic to retry, or type your answer.';
                render(true);
              }, 1200);
              render(true);
            } catch (err) {
              if (request !== recordingRequest) return;
              cancelRecording();
              localStatusText = 'Microphone unavailable. Tap the mic to retry, or type below.';
              render(true);
            } finally {
              clearTimeout(startupTimeout);
              if (request === recordingRequest) recordingStarting = false;
            }
          }

          function cancelRecording() {
            recordingRequest += 1;
            recordingStarting = false;
            clearTimeout(captureWatchdog);
            stopLiveSpeech();
            recordingMode = null; micVolume = 0;
            liveTranscriptText = '';
            lastLiveSentText = '';
            if (scriptNode) { try { scriptNode.disconnect(); } catch(_){} scriptNode = null; }
            if (sourceNode) { try { sourceNode.disconnect(); } catch(_){} sourceNode = null; }
            if (silentGain) { try { silentGain.disconnect(); } catch(_){} silentGain = null; }
          }

          function stopAndSendRecording(fromManualTap = false) {
            const mode = recordingMode;
            if (!mode) return;
            const elapsed = Date.now() - recordingStartedAt;
            const capturedLive = liveTranscriptText.trim();
            // Buzz-mash & accidental empty-tap shield: never let rapid extra taps after buzzing in submit silence!
            if (fromManualTap && mode === 'answer') {
              if ((Date.now() - myAnswerTurnStartedAt) < 920 || (!heardSpeech && !capturedLive && elapsed < 2500)) {
                localStatusText = 'Still listening — speak your answer!';
                const statusEl = document.getElementById('answerStatusSub');
                if (statusEl) statusEl.textContent = localStatusText;
                return;
              }
            }
            const chunks = recordedChunks.slice();
            const sampleRate = audioCtx ? audioCtx.sampleRate : 44100;
            if (capturedLive && mode !== 'final_answer') emitLiveTranscript(mode, true);
            cancelRecording();
            if (!chunks.length && !capturedLive) { render(true); return; }
            const wavBase64 = chunks.length ? encodeWAVBase64(chunks, sampleRate, 16000) : undefined;
            localStatusText = capturedLive ? `"${capturedLive}"` : 'Sending voice...';
            render(true);
            const liveField = capturedLive || undefined;
            if (mode === 'answer') send({ type: 'submit_answer', playerId: myPlayerId, audioBase64: wavBase64, audioMimeType: 'audio/wav', text: liveField });
            else if (mode === 'board_pick') send({ type: 'select_clue_voice', playerId: myPlayerId, audioBase64: wavBase64, audioMimeType: 'audio/wav', text: liveField });
            else if (mode === 'wager') send({ type: 'submit_wager_voice', playerId: myPlayerId, audioBase64: wavBase64, audioMimeType: 'audio/wav', text: liveField });
            else if (mode === 'final_answer') send({ type: 'submit_final_answer', playerId: myPlayerId, audioBase64: wavBase64, audioMimeType: 'audio/wav', text: liveField });
            else if (mode === 'teach_name') {
              const nameInp = document.getElementById('nameInput');
              const activeName = (nameInp ? nameInp.value : (me()?.name || myName || '')).trim();
              pronunciationStatus = 'Teaching host your pronunciation…';
              updatePronunciationUI();
              send({
                type: 'teach_name_pronunciation',
                playerId: myPlayerId,
                name: activeName,
                audioBase64: wavBase64,
                audioMimeType: 'audio/wav',
                text: liveField
              });
            }
          }

          function encodeWAVBase64(chunks, inputRate, targetRate) {
            let totalLen = 0;
            for (const c of chunks) totalLen += c.length;
            const merged = new Float32Array(totalLen);
            let offset = 0;
            for (const c of chunks) { merged.set(c, offset); offset += c.length; }

            // Generous 280ms pad & gentle 0.005 threshold so soft start/end syllables (like "To-to") are NEVER clipped!
            const padSamples = Math.floor(inputRate * 0.28);
            const thresh = 0.005;
            let startIdx = 0;
            while (startIdx < merged.length && Math.abs(merged[startIdx]) < thresh) startIdx++;
            let endIdx = merged.length - 1;
            while (endIdx > startIdx && Math.abs(merged[endIdx]) < thresh) endIdx--;
            const sliceStart = startIdx < endIdx ? Math.max(0, startIdx - padSamples) : 0;
            const sliceEnd = startIdx < endIdx ? Math.min(merged.length, endIdx + padSamples) : merged.length;
            const trimmed = merged.subarray(sliceStart, sliceEnd);

            // Gentle auto-gain boost for quiet couch speech (avoids clipping, lifts soft voices for crisp STT)
            let peak = 0;
            for (let i = 0; i < trimmed.length; i++) {
              const a = Math.abs(trimmed[i]);
              if (a > peak) peak = a;
            }
            const gain = (peak > 0.015 && peak < 0.45) ? Math.min(3.5, 0.78 / peak) : 1.0;

            // Anti-aliased averaging downsampler (boxcar filter across each ratio window eliminates consonant aliasing!)
            const ratio = inputRate / targetRate;
            const outLen = Math.max(1, Math.floor(trimmed.length / ratio));
            const pcm = new Int16Array(outLen);
            for (let i = 0; i < outLen; i++) {
              const winStart = Math.floor(i * ratio);
              const winEnd = Math.min(trimmed.length, Math.max(winStart + 1, Math.floor((i + 1) * ratio)));
              let acc = 0;
              for (let j = winStart; j < winEnd; j++) acc += trimmed[j];
              const avg = (acc / (winEnd - winStart)) * gain;
              const s = Math.max(-1, Math.min(1, avg));
              pcm[i] = s < 0 ? s * 0x8000 : s * 0x7FFF;
            }
            const buffer = new ArrayBuffer(44 + pcm.length * 2);
            const view = new DataView(buffer);
            const writeStr = (off, str) => { for (let i = 0; i < str.length; i++) view.setUint8(off + i, str.charCodeAt(i)); };
            writeStr(0, 'RIFF'); view.setUint32(4, 36 + pcm.length * 2, true); writeStr(8, 'WAVE');
            writeStr(12, 'fmt '); view.setUint32(16, 16, true); view.setUint16(20, 1, true); view.setUint16(22, 1, true);
            view.setUint32(24, targetRate, true); view.setUint32(28, targetRate * 2, true);
            view.setUint16(32, 2, true); view.setUint16(34, 16, true);
            writeStr(36, 'data'); view.setUint32(40, pcm.length * 2, true);
            let pos = 44;
            for (let i = 0; i < pcm.length; i++, pos += 2) view.setInt16(pos, pcm[i], true);
            const bytes = new Uint8Array(buffer);
            let bin = '';
            for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
            return btoa(bin);
          }

          function formatMoney(n) { return (n < 0 ? '-$' : '$') + Math.abs(n).toLocaleString(); }

          function tournamentCumulative(player) {
            if (!state || !state.tournament) return player.score;
            const t = state.tournament;
            const prior = ((t.gameScoresByPlayerId && t.gameScoresByPlayerId[player.id]) || []).reduce((a, b) => a + b, 0);
            return t.hasRecordedCurrentGame ? prior : (prior + player.score);
          }

          function rankSummary(player) {
            if (!state || !state.players || state.players.length <= 1) {
              if (state && state.tournament) {
                return `🏆 G${state.tournament.currentGameNumber}/${state.tournament.totalGames} • Tot ${formatMoney(tournamentCumulative(player))}`;
              }
              return '🎙️ Solo Podium';
            }
            const t = state.tournament;
            const scoreFn = (p) => t ? tournamentCumulative(p) : p.score;
            const sorted = [...state.players].sort((a, b) => scoreFn(b) - scoreFn(a));
            const idx = sorted.findIndex(p => p.id === player.id);
            const prefix = t ? `🏆 G${t.currentGameNumber}/${t.totalGames} • ` : '';
            if (idx === 0) {
              const lead = sorted[1] ? scoreFn(player) - scoreFn(sorted[1]) : 0;
              return prefix + (lead > 0 ? `👑 1st • +${formatMoney(lead)}` : '👑 Tied for 1st');
            }
            const gap = scoreFn(sorted[0]) - scoreFn(player);
            return prefix + `#${idx + 1} • ${formatMoney(gap)} behind ${sorted[0].name}`;
          }

          function renderHeader(player) {
            const slot = document.getElementById('headerSlot');
            if (!slot) return;
            if (!joined || !player) {
              slot.innerHTML = `
                <div class="lectern-header">
                  <div class="lectern-top-row">
                    <div class="logo-sm">PERIL!</div>
                    <div class="rank-pill">${!ws || ws.readyState !== WebSocket.OPEN ? 'Connecting...' : 'Studio Ready'}</div>
                  </div>
                </div>
              `;
              return;
            }
            const showDelta = scoreDeltaBadge && (Date.now() - scoreDeltaBadge.id) < 1900;
            const linkPill = window.PERIL_HOSTED
              ? (ws && ws.transportMode === 'webrtc_lan'
                  ? `<div class="rank-pill" style="background:rgba(22,214,125,0.18);border-color:rgba(22,214,125,0.55);color:#78F7BA;">⚡ Direct LAN</div>`
                  : `<div class="rank-pill" style="background:rgba(0,210,255,0.15);border-color:rgba(0,210,255,0.45);color:#A3ECFF;">☁️ Relay</div>`)
              : '';
            slot.innerHTML = `
              <div class="lectern-header">
                <div class="lectern-top-row">
                  <div class="logo-sm">PERIL!</div>
                  <div style="display:flex;gap:6px;align-items:center;">
                    <div class="rank-pill">${escapeHtml(rankSummary(player))}</div>
                    ${linkPill}
                  </div>
                  <div style="display:flex;gap:6px;">
                    <button class="sfx-toggle" id="autoMicBtn" title="Auto-Enable Mic on Your Turn" style="${autoMicEnabled ? 'border-color:rgba(22,214,125,0.65);color:#78F7BA;' : 'opacity:0.65;'}">${autoMicEnabled ? '🎙️' : '🎙️✕'}</button>
                    <button class="sfx-toggle" id="sfxBtn" title="Phone SFX">${phoneSFXEnabled ? '🔊' : '🔇'}</button>
                  </div>
                </div>
                <div class="lectern-body">
                  <div class="lectern-id">
                    <div class="lectern-name">${escapeHtml(player.name)}</div>
                    ${player.signatureDataURL ? `<img class="lectern-sig" src="${escapeHtml(player.signatureDataURL)}" alt="">` : ''}
                  </div>
                  <div class="led-screen">
                    <div id="ledScoreVal" class="led-score ${displayedScore < 0 ? 'neg' : ''}">${formatMoney(displayedScore)}</div>
                    ${showDelta ? `<div class="score-delta-pop ${scoreDeltaBadge.delta >= 0 ? 'pos' : 'neg'}">${scoreDeltaBadge.delta >= 0 ? '+' : ''}${formatMoney(scoreDeltaBadge.delta)}</div>` : ''}
                  </div>
                </div>
              </div>
            `;
            const autoMicBtn = document.getElementById('autoMicBtn');
            if (autoMicBtn) {
              autoMicBtn.onclick = async () => {
                autoMicEnabled = !autoMicEnabled;
                localStorage.setItem('peril_auto_mic', autoMicEnabled ? '1' : '0');
                if (autoMicEnabled && micAvailable) { try { await ensureMic(); } catch (_) {} }
                else { clearAutoMicTimer(); cancelRecording(); }
                render(true);
              };
            }
            const sfxBtn = document.getElementById('sfxBtn');
            if (sfxBtn) {
              sfxBtn.onclick = () => {
                phoneSFXEnabled = !phoneSFXEnabled;
                localStorage.setItem('peril_phone_sfx', phoneSFXEnabled ? '1' : '0');
                renderHeader(player);
              };
            }
          }

          function computeScreenKey(player) {
            if (!joined || !player) return 'join';
            if (!state) return 'sync';
            const ac = state.activeClue || {};
            const fs = state.finalState || {};
            return [
              state.phase, state.round,
              state.isPaused ? 'PAUSED' : 'LIVE', state.selectingPlayerId, state.hostIsSpeaking ? 'S' : 'Q', state.isProcessingVoice ? 'P' : 'I', state.voiceRetryNonce || 0,
              ac.activeBuzzerPlayerId, ac.buzzedAtMs, ac.micReady === false ? 'W' : 'R', ac.categoryTitle, ac.value, ac.effectiveWager, ac.verdict,
              ac.mediaKind, ac.mediaURL, ac.isPlayingClueAudio ? 'A' : 'N',
              (state.phase === 'playerAnswering' ? '' : ac.liveTranscript),
              (fs.wagerLockedPlayerIds || []).includes(player.id),
              state.finalWagersWaitingForReviews,
              (fs.answerLockedPlayerIds || []).includes(player.id),
              recordingMode, localStatusText, Date.now() < lockoutUntil ? 'L' : 'O'
            ].join('|');
          }

          function syncLiveElementsInPlace() {
            if (recordingMode) updateLiveCaptionDOM();
            const bb = document.getElementById('boardLiveBanner');
            if (bb && state) {
              if (state.hostBannerText) {
                bb.style.display = 'block';
                bb.textContent = state.hostBannerText;
              } else {
                bb.style.display = 'none';
              }
            }
          }

          function render(force) {
            const micNotice = document.getElementById('micNotice');
            const main = document.getElementById('main');
            const player = me();
            renderHeader(player);

            if (!micAvailable && state && state.httpsJoinURL && location.protocol !== 'https:') {
              micNotice.innerHTML = `<div class="warn-banner">For live voice mic on mobile, open the secure link:<br><a href="${state.httpsJoinURL}" style="color:#FFE066;font-weight:800;">Switch to HTTPS Mic Mode</a> (accept local cert once)</div>`;
            } else {
              micNotice.innerHTML = '';
            }

            const activeEl = document.activeElement;
            const activeId = activeEl ? activeEl.id : null;
            if (activeId === 'finalTextInput') draftFinalText = activeEl.value;
            if (activeId === 'textAnsInput') draftAnswerText = activeEl.value;
            syncRulingPanel(joined ? player : null);
            const announcement = document.getElementById('rulingAnnouncement');
            const rulingText = joined && player ? (state?.rulingAnnouncement || '') : '';
            if (announcement.textContent !== rulingText) announcement.textContent = rulingText;

            const screenKey = computeScreenKey(player);
            if (!force && screenKey === lastRenderedScreenKey && (activeId === 'finalTextInput' || activeId === 'textAnsInput' || activeId === 'lobbyColorPicker' || activeId === 'joinColorPicker' || isInteractingWithSlider || recordingMode || (state && (state.phase === 'playerAnswering' || state.phase === 'board')))) {
              syncLiveElementsInPlace();
              return;
            }
            if (!force && (activeId === 'finalTextInput' || activeId === 'textAnsInput') && state && (state.phase === 'finalClueAnswering' || state.phase === 'playerAnswering') && lastRenderedScreenKey && lastRenderedScreenKey.startsWith(state.phase + '|')) {
              syncLiveElementsInPlace();
              return;
            }
            lastRenderedScreenKey = screenKey;

            if (!joined || !player) { renderJoinScreen(main); return; }
            if (!state) { main.innerHTML = '<div class="card"><p class="subtle">Syncing with Peril studio...</p></div>'; return; }
            if (state.isPaused) {
              if (recordingMode && recordingMode !== 'teach_name') cancelRecording();
              renderWaitingCard(main, '⏸ GAME PAUSED', 'Stand by — all clocks and buzzers are frozen until the host resumes.');
              return;
            }

            switch (state.phase) {
              case 'lobby': renderLobby(main, player); break;
              case 'roundIntro':
                if (state.introSpotlightPlayerId && state.introSpotlightPlayerId === player.id) {
                  renderWaitingCard(main, '🌟 YOU\'RE ON AIR!', player.occupation ? `Announcer introducing: "${player.occupation}" — wave to the cameras!` : 'The announcer is introducing you on the TV — wave to the cameras!');
                } else if (state.introSpotlightPlayerId) {
                  const sp = (state.players || []).find(p => p.id === state.introSpotlightPlayerId);
                  renderWaitingCard(main, 'THIS IS PERIL!', sp ? `Now introducing ${sp.name} on the TV!` : 'Meet tonight\'s contestants on the TV!');
                } else {
                  renderWaitingCard(main, `${state.round === 'double' ? 'DOUBLE PERIL!' : 'THIS IS PERIL!'}`, 'Watch the TV as tonight\'s show gets underway!');
                }
                break;
              case 'board': renderBoardPicker(main, player); break;
              case 'dailyDoubleIntro':
              case 'dailyDoubleWager': renderDailyDoubleWager(main, player); break;
              case 'clueReading':
              case 'reboundPause':
              case 'buzzersOpen':
              case 'playerAnswering':
              case 'judging':
              case 'clueResult': renderBuzzerStage(main, player); break;
              case 'finalCategoryWager': renderFinalWager(main, player); break;
              case 'finalClueAnswering': renderFinalAnswering(main, player); break;
              case 'finalReveal': renderWaitingCard(main, 'FINAL PERIL REVEAL', 'Eyes on the TV for the final showdown!'); break;
              case 'gameOver': renderGameOver(main, player); break;
              default: renderWaitingCard(main, 'PERIL!', state.hostBannerText || '');
            }
            window.perilHydrateAssets(main);
          }

          function renderColorPickerHTML(activeHex, inputId) {
            const isCustom = !colors.some(c => c.toLowerCase() === String(activeHex || '').toLowerCase());
            return `
              <div class="swatches">
                ${colors.map(c => `<div class="swatch ${c.toLowerCase() === String(activeHex || '').toLowerCase() ? 'selected' : ''}" data-c="${c}" style="background:${c};box-shadow:0 0 10px ${c}66;"></div>`).join('')}
                <label class="swatch-picker-wrap ${isCustom ? 'selected' : ''}" title="Pick any custom color">
                  <span class="swatch-rainbow"><span class="swatch-rainbow-dot" id="${inputId}Dot" style="background:${escapeHtml(activeHex)};"></span></span>
                  <span>Custom</span>
                  <input type="color" id="${inputId}" value="${escapeHtml(activeHex)}">
                </label>
              </div>
            `;
          }

          function bindColorPicker(container, inputId, onPicked) {
            const apply = (hex) => {
              myColor = hex;
              localStorage.setItem('peril_player_color', myColor);
              document.documentElement.style.setProperty('--accent', myColor);
              const isPreset = colors.some(c => c.toLowerCase() === hex.toLowerCase());
              container.querySelectorAll('.swatch').forEach(s => {
                s.classList.toggle('selected', s.dataset.c.toLowerCase() === hex.toLowerCase());
              });
              const wrap = container.querySelector('.swatch-picker-wrap');
              if (wrap) wrap.classList.toggle('selected', !isPreset);
              const dot = document.getElementById(inputId + 'Dot');
              if (dot) dot.style.background = hex;
              const inp = document.getElementById(inputId);
              if (inp && inp.value.toLowerCase() !== hex.toLowerCase()) inp.value = hex;
              if (onPicked) onPicked(hex);
            };
            container.querySelectorAll('.swatch').forEach(el => {
              el.onclick = () => { playPhoneBeep('click'); apply(el.dataset.c); };
            });
            const colorInp = document.getElementById(inputId);
            if (colorInp) {
              colorInp.oninput = (e) => apply(e.target.value);
              colorInp.onchange = (e) => apply(e.target.value);
            }
          }

          function updatePronunciationUI() {
            const isTeaching = recordingMode === 'teach_name';
            ['teachNameBtn', 'lobbyTeachNameBtn'].forEach(id => {
              const b = document.getElementById(id);
              if (b) {
                b.textContent = isTeaching ? '⏹️ Listening… Tap Done' : '🎙️ Teach Host';
                b.className = isTeaching ? 'btn btn-red' : 'btn btn-blue';
              }
            });
            ['pronunciationStatusEl', 'lobbyPronunciationStatusEl'].forEach(id => {
              const el = document.getElementById(id);
              if (el) {
                el.textContent = isTeaching
                  ? 'Say your name aloud (or e.g. "pronounced Shuh-vawn")…'
                  : (pronunciationStatus || '');
                el.style.display = (isTeaching || pronunciationStatus) ? 'block' : 'none';
              }
            });
          }

          function toggleTeachNamePronunciation() {
            if (recordingMode === 'teach_name') {
              stopAndSendRecording(true);
              updatePronunciationUI();
              return;
            }
            if (!micAvailable) {
              pronunciationStatus = 'Mic requires HTTPS mode — type how your name sounds above.';
              updatePronunciationUI();
              return;
            }
            pronunciationStatus = '';
            startRecording('teach_name', { autoSilenceMs: 950, maxMs: 5500 });
            updatePronunciationUI();
          }

          function renderJoinScreen(container) {
            if (document.getElementById('joinForm')) {
              const errEl = document.getElementById('joinErr');
              if (errEl) errEl.textContent = lastError || '';
              updatePronunciationUI();
              return;
            }
            container.innerHTML = `
              <div class="card tablet-centered" id="joinForm" style="border-top:6px solid ${escapeHtml(myColor)};box-shadow:0 12px 30px rgba(0,0,0,0.45), 0 0 22px ${escapeHtml(myColor)}38;">
                <h2>Join the game</h2>
                <p>Your phone is your buzzer and microphone.</p>
                <div id="joinErr" style="color:#FF7B89;font-size:13px;font-weight:700;text-align:center;margin-top:6px;">${lastError || ''}</div>
                <label for="nameInput">Your name</label>
                <input id="nameInput" type="text" maxlength="20" value="${escapeHtml(myName)}" placeholder="Enter your name">
                <details>
                <summary>Optional intro and pronunciation</summary>
                <label for="occupationInput">Job or hometown</label>
                <input id="occupationInput" type="text" maxlength="60" value="${escapeHtml(myOccupation)}" placeholder="e.g. Software engineer from Seattle">
                <label>Pronunciation (Optional — TV still shows your real spelling)</label>
                <input id="spokenNameInput" type="text" maxlength="36" value="${escapeHtml(mySpokenName)}" placeholder="Sounds like… (e.g. Shuh-vawn)">
                <div style="display:grid;grid-template-columns:1.35fr 1fr;gap:8px;margin-top:8px;">
                  <button type="button" class="btn btn-blue" id="teachNameBtn" style="padding:10px 10px;font-size:13px;">🎙️ Teach Host</button>
                  <button type="button" class="btn btn-glass" id="testNameBtn" style="padding:10px 10px;font-size:13px;">🔊 Hear Host</button>
                </div>
                <div id="pronunciationStatusEl" class="subtle" style="margin-top:6px;color:var(--gold);font-weight:700;display:${pronunciationStatus ? 'block' : 'none'};">${escapeHtml(pronunciationStatus)}</div>
                </details>
                <label>Podium color</label>
                ${renderColorPickerHTML(myColor, 'joinColorPicker')}
                <label id="sigLabel">${mySigDataURL ? 'Podium Signature (Saved — tap Clear to redraw)' : 'Draw your name for the TV'}</label>
                <div class="sig-wrap">
                  <canvas id="sigCanvas" width="560" height="150"></canvas>
                  <button type="button" class="sig-clear" id="sigClear">Clear</button>
                </div>
                <div style="height:14px;"></div>
                <button class="btn btn-gold" id="joinBtn">Join game</button>
              </div>
            `;
            bindColorPicker(container, 'joinColorPicker', (hex) => {
              const form = document.getElementById('joinForm');
              if (form) {
                form.style.borderTopColor = hex;
                form.style.boxShadow = `0 12px 30px rgba(0,0,0,0.45), 0 0 22px ${hex}38`;
              }
            });
            initSignaturePad();
            const occInp = document.getElementById('occupationInput');
            if (occInp) {
              occInp.oninput = (e) => saveOccupationLocally(e.target.value);
            }
            const spokenInp = document.getElementById('spokenNameInput');
            if (spokenInp) {
              spokenInp.oninput = (e) => saveSpokenNameLocally(e.target.value);
            }
            const teachBtn = document.getElementById('teachNameBtn');
            if (teachBtn) teachBtn.onclick = toggleTeachNamePronunciation;
            const testBtn = document.getElementById('testNameBtn');
            if (testBtn) {
              testBtn.onclick = () => {
                const nm = (document.getElementById('nameInput')?.value || myName || '').trim();
                const sp = (document.getElementById('spokenNameInput')?.value || mySpokenName || '').trim();
                if (!nm && !sp) { pronunciationStatus = 'Enter your name first!'; updatePronunciationUI(); return; }
                saveSpokenNameLocally(sp);
                send({ type: 'test_name_pronunciation', playerId: myPlayerId, name: nm, spokenName: sp || undefined });
                pronunciationStatus = `Testing host voice: "${sp || nm}"`;
                updatePronunciationUI();
              };
            }
            updatePronunciationUI();
            document.getElementById('joinBtn').onclick = async () => {
              const name = document.getElementById('nameInput').value.trim();
              if (!name) { lastError = 'Enter your name first!'; render(true); return; }
              myName = name;
              const occVal = (document.getElementById('occupationInput')?.value || '').trim();
              saveOccupationLocally(occVal);
              const spVal = (document.getElementById('spokenNameInput')?.value || '').trim();
              saveSpokenNameLocally(spVal);
              localStorage.setItem('peril_player_name', myName);
              localStorage.setItem('peril_player_color', myColor);
              saveSignatureLocally(mySigDataURL);
              playPhoneBeep('click');
              if (micAvailable && autoMicEnabled) ensureMic().catch(() => {});
              triedSavedSeat = sendJoin();
              if (!triedSavedSeat) {
                lastError = 'Connecting to the game. Try joining again in a moment.';
                render(true);
              }
            };
          }

          function initSignaturePad() {
            const canvas = document.getElementById('sigCanvas');
            if (!canvas) return;
            const ctx = canvas.getContext('2d');
            ctx.strokeStyle = '#FFFFFF'; ctx.lineWidth = 3.4; ctx.lineCap = 'round';
            let drawing = false, hasDrawn = !!mySigDataURL;
            const sigLabel = document.getElementById('sigLabel');
            const updateSigLabel = (saved) => {
              if (sigLabel) {
                sigLabel.textContent = saved
                  ? 'Podium Signature (Saved — tap Clear to redraw)'
                  : 'Sign Your Podium (Light-Pen / Apple Pencil)';
              }
            };
            if (mySigDataURL) {
              const img = new Image();
              img.onload = () => {
                ctx.clearRect(0, 0, canvas.width, canvas.height);
                ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
              };
              img.src = mySigDataURL;
            }
            const pt = (e) => {
              const r = canvas.getBoundingClientRect();
              const t = e.touches ? e.touches[0] : e;
              return { x: (t.clientX - r.left) * (canvas.width / r.width), y: (t.clientY - r.top) * (canvas.height / r.height) };
            };
            const finishStroke = () => {
              if (!drawing) return;
              drawing = false;
              if (hasDrawn) {
                saveSignatureLocally(canvas.toDataURL('image/png'));
                updateSigLabel(true);
              }
            };
            canvas.addEventListener('pointerdown', (e) => {
              drawing = true;
              hasDrawn = true;
              try { canvas.setPointerCapture(e.pointerId); } catch (_) {}
              const p = pt(e);
              ctx.beginPath();
              ctx.moveTo(p.x, p.y);
              e.preventDefault();
            });
            canvas.addEventListener('pointermove', (e) => {
              if (!drawing) return;
              const p = pt(e);
              ctx.lineTo(p.x, p.y);
              ctx.stroke();
              e.preventDefault();
            });
            canvas.addEventListener('pointerup', finishStroke);
            canvas.addEventListener('pointercancel', finishStroke);
            document.getElementById('sigClear').onclick = () => {
              ctx.clearRect(0, 0, canvas.width, canvas.height);
              hasDrawn = false;
              saveSignatureLocally(null);
              updateSigLabel(false);
            };
          }

          let openRulingId = null;
          let rulingPanelKey = '';
          const rulingDrafts = new Map();

          function syncRulingPanel(player) {
            const shortcut = document.getElementById('rulingShortcut');
            const panel = document.getElementById('rulingPanel');
            const outstanding = player ? state?.rulingChallenges || [] : [];
            if (player) {
              const activeIds = new Set(outstanding.map(review => review.id));
              if (!activeIds.has(openRulingId)) openRulingId = null;
              for (const id of rulingDrafts.keys()) {
                if (!activeIds.has(id)) rulingDrafts.delete(id);
              }
            }
            const reviews = state?.isPaused ? [] : outstanding;
            const controls = reviews.map(review => {
              const mine = review.playerId === player.id;
              const name = state.players.find(p => p.id === review.playerId)?.name || 'player';
              const title = mine ? (review.stage === 'offered' ? 'Challenge ruling' : 'Your challenge') : `Review for ${name}`;
              const needsAction = mine ? review.stage !== 'voting' : review.canVote && !review.hasVoted;
              const detail = mine
                ? ({ offered: 'Think your answer should count?', editing: 'Finish sending your review', voting: 'Waiting for a decision' })[review.stage]
                : review.hasVoted ? 'Vote received' : review.waitingForClue ? 'Voting opens after this clue' : 'Vote now';
              const description = `${detail || ''}${reviews.length > 1 ? ` · ${review.category}` : ''}`;
              const id = escapeHtml(review.id);
              return `<button type="button" class="btn review-action ${needsAction ? 'btn-gold' : 'btn-glass'}"
                data-ruling-open="${id}" aria-label="${escapeHtml(title)}" aria-describedby="review-detail-${id}"
                aria-controls="rulingPanel" aria-expanded="${openRulingId === review.id}">
                <strong>${escapeHtml(title)}</strong><span id="review-detail-${id}">${escapeHtml(description)}</span>
                <b aria-hidden="true">${openRulingId === review.id ? '−' : '›'}</b>
              </button>`;
            }).join('');
            if (shortcut.dataset.controls !== controls) {
              shortcut.dataset.controls = controls;
              shortcut.hidden = !controls;
              shortcut.innerHTML = controls;
              shortcut.querySelectorAll('[data-ruling-open]').forEach(button => {
                button.onclick = () => {
                  const id = button.dataset.rulingOpen;
                  openRulingId = openRulingId === id ? null : id;
                  syncRulingPanel(player);
                  if (openRulingId) {
                    panel.scrollIntoView({ block: 'nearest' });
                    panel.querySelector('h2')?.focus({ preventScroll: true });
                  }
                };
              });
            }
            const review = reviews.find(item => item.id === openRulingId);
            const key = JSON.stringify(review || null);
            if (rulingPanelKey === key) return;
            rulingPanelKey = key;
            panel.hidden = !review;
            if (review) renderRulingReview(panel, player, review);
            else panel.replaceChildren();
          }

          function syncPhaseCountdowns() {
            document.querySelectorAll('[data-phase-end]').forEach(el => {
              const seconds = Math.max(0, Math.ceil((Number(el.dataset.phaseEnd) - Date.now() - serverClockOffsetMs) / 1000));
              if (el.textContent !== String(seconds)) el.textContent = String(seconds);
            });
          }
          setInterval(syncPhaseCountdowns, 200);
          function phaseClock(deadline, label) {
            return deadline ? `<div class="phase-status">${label} · <span data-phase-end="${Number(deadline)}">${Math.max(0, Math.ceil((deadline - Date.now() - serverClockOffsetMs) / 1000))}</span>s</div>` : '';
          }
          function readyPanel(player, nextGame) {
            const room = state.readyRoom;
            if (!room || room.leavingPlayerIds?.includes(player.id) || !room.humanPlayerCount || player.isAI) return '';
            const ready = room.readyPlayerIds.includes(player.id);
            return `<section class="phase-panel">
              <div class="ready-stage">
                <strong>${escapeHtml(state.boardTitle)}</strong>
                ${room.countdownEndsAt ? `<span>Starting in</span><div class="countdown-number" data-phase-end="${Number(room.countdownEndsAt)}">${Math.max(1, Math.ceil((room.countdownEndsAt - Date.now() - serverClockOffsetMs) / 1000))}</div>`
                  : `<h2>${ready ? 'You’re ready' : (nextGame ? 'Ready for the next game?' : 'Ready to play?')}</h2>`}
                <p>${room.readyPlayerIds.length} of ${room.humanPlayerCount} ready</p>
              </div>
              <button class="btn ${ready ? 'btn-glass' : 'btn-gold'}" type="button" id="groupReady" aria-pressed="${ready}">${ready ? 'I’m not ready' : 'I’m ready'}</button>
              <button class="btn btn-glass" type="button" id="practiceBuzz">Try a practice buzz</button>
              ${nextGame ? '<button class="btn btn-glass" type="button" id="leaveSeries">Leave series</button>' : ''}
            </section>`;
          }
          function bindReadyPanel(container, player) {
            const room = state.readyRoom;
            if (!room) return;
            const ready = container.querySelector('#groupReady');
            if (ready) ready.onclick = () => {
              send({ type: 'set_group_ready', reqId: room.id, mode: room.readyPlayerIds.includes(player.id) ? 'unready' : 'ready' });
            };
            const practice = container.querySelector('#practiceBuzz');
            if (practice) practice.onclick = () => {
              playPhoneBeep('click');
              navigator.vibrate?.(35);
              practice.textContent = 'Practice buzz received';
            };
            const leave = container.querySelector('#leaveSeries');
            if (leave) leave.onclick = () => {
              send({ type: 'leave_group_series', reqId: room.id });
              leave.disabled = true;
            };
          }

          function renderRulingReview(container, player, review) {
            const own = review.playerId === player.id;
            const contestant = state.players.find(p => p.id === review.playerId)?.name || 'the player';
            const clue = review.prompt || '';
            let headline = 'Checking the ruling';
            let content = '<p>Voting opens after this clue ends.</p>';
            let actions = '';
            const heard = review.heard != null
              ? `<div class="evidence"><b>Judge heard</b><p>${escapeHtml(review.heard || 'No words were transcribed.')}</p>
                 ${review.correction ? `<b>Proposed correction</b><p>${escapeHtml(review.correction)}</p>` : ''}</div>` : '';
            if (review.stage === 'offered' && own) {
              headline = 'Ruled incorrect';
              content = heard;
              actions = '<button class="btn btn-gold" data-review="begin_ruling_challenge">Request review</button>'
                + '<button class="btn btn-glass" data-review="withdraw_ruling_challenge">Dismiss this offer</button>';
            } else if (review.stage === 'editing' && own) {
              headline = 'Ask for a review';
              if (!rulingDrafts.has(review.id)) rulingDrafts.set(review.id, review.heard || '');
              content = heard + (review.canEdit
                ? `<label for="rulingResponse">What did you say?</label><textarea id="rulingResponse" maxlength="240" ${review.heard ? '' : 'required'}>${escapeHtml(rulingDrafts.get(review.id) || '')}</textarea>
                   <p>Use the words you originally said.</p>` : '<p>Ask the table to review the response you gave.</p>');
              actions = `<button class="btn btn-blue" data-review="submit_ruling_challenge">${review.requiresHost ? 'Send to the host' : 'Send to the table'}</button>
                <button class="btn btn-glass" data-review="withdraw_ruling_challenge">Cancel challenge</button>`;
            } else if (review.stage === 'voting' && (review.canVote || own || review.hasVoted)) {
              headline = own ? 'Waiting for a decision' : `Review ${contestant}’s ruling`;
              content = heard + (review.requiresHost ? '<p>The host needs to decide this review.</p>'
                : review.waitingForClue ? '<p>Voting opens after this clue ends.</p>'
                : `<p>${review.approvalCount} of ${review.voterCount} approvals. Every other eligible player must agree, or the host can decide.</p>`);
              if (review.canVote && !review.hasVoted) {
                content += '<p>Credit the response if it matches what the player said and should count.</p>';
                actions = '<div class="choices"><button class="btn btn-glass" data-review="vote_ruling_challenge" data-mode="credit">Credit answer</button>'
                  + '<button class="btn btn-glass" data-review="vote_ruling_challenge" data-mode="keep">Keep ruling</button></div>';
              } else if (review.hasVoted) {
                actions = '<p role="status">Vote received.</p>';
              } else if (own) {
                actions = '<button class="btn btn-glass" data-review="withdraw_ruling_challenge">Withdraw challenge</button>';
              }
            }
            container.innerHTML = `<section class="phase-panel" aria-label="Ruling review">
              ${phaseClock(review.deadline, 'Time left')}<h2 tabindex="-1">${escapeHtml(headline)}</h2>
              <p>Play continues during the review.</p>
              ${review.stage === 'offered' && own ? actions + content : content + actions}
              ${clue ? `<p>${escapeHtml(clue)}</p>` : ''}
              <button type="button" class="btn btn-glass" id="closeRulingPanel">Back to game controls</button>
            </section>`;
            container.querySelector('#closeRulingPanel').onclick = () => {
              openRulingId = null;
              syncRulingPanel(player);
              const shortcut = document.getElementById('rulingShortcut');
              Array.from(shortcut.querySelectorAll('[data-ruling-open]'))
                .find(button => button.dataset.rulingOpen === review.id)?.focus();
            };
            const text = container.querySelector('#rulingResponse');
            if (text) text.oninput = () => { rulingDrafts.set(review.id, text.value); };
            container.querySelectorAll('[data-review]').forEach(button => {
              button.onclick = () => {
                const draft = rulingDrafts.get(review.id) || '';
                if (button.dataset.review === 'submit_ruling_challenge' && text?.required && !draft.trim()) {
                  text.value = '';
                  text.reportValidity();
                  return;
                }
                send({ type: button.dataset.review, reqId: review.id, mode: button.dataset.mode,
                       text: button.dataset.review === 'submit_ruling_challenge' ? draft : undefined });
                button.disabled = true;
              };
            });
          }

          function renderLobby(container, player) {
            if (document.activeElement && (document.activeElement.id === 'lobbyColorPicker' || document.activeElement.id === 'lobbySpokenNameInput' || document.activeElement.id === 'lobbyOccupationInput')) {
              updatePronunciationUI();
              return;
            }
            const activeColor = player.colorHex || myColor;
            const profileWasOpen = container.querySelector('#playerProfile')?.open;
            const currentSpoken = (player.spokenName !== undefined && player.spokenName !== null) ? player.spokenName : mySpokenName;
            const currentOcc = (player.occupation !== undefined && player.occupation !== null) ? player.occupation : myOccupation;
            container.innerHTML = `
              ${readyPanel(player, false)}
              <div class="card tablet-centered" style="text-align:center;">
                <h2>You’re in, ${escapeHtml(player.name)}</h2>
                <p class="subtle">${state.readyRoom ? 'Check your mic and player profile before the game.' : 'Your host will start the game.'}</p>
                <div style="margin-top:14px;">
                  <button class="btn btn-glass" id="testMicBtn">${micStream ? 'Microphone ready' : 'Test microphone'}</button>
                </div>
                <details id="playerProfile" style="margin-top:16px;text-align:left;">
                <summary>Edit player profile</summary>
                <div>
                  <label for="lobbyOccupationInput">Job or hometown</label>
                  <input id="lobbyOccupationInput" type="text" maxlength="60" value="${escapeHtml(currentOcc || '')}" placeholder="e.g. Software engineer from Seattle">
                </div>
                <div style="margin-top:16px;padding-top:12px;border-top:1px solid rgba(255,255,255,0.12);text-align:left;">
                  <label style="margin-top:0;">Name Pronunciation (Host Voice)</label>
                  <input id="lobbySpokenNameInput" type="text" maxlength="36" value="${escapeHtml(currentSpoken || '')}" placeholder="Sounds like… (e.g. Shuh-vawn)">
                  <div style="display:grid;grid-template-columns:1.35fr 1fr;gap:8px;margin-top:8px;">
                    <button type="button" class="btn btn-blue" id="lobbyTeachNameBtn" style="padding:10px 10px;font-size:13px;">🎙️ Teach Host</button>
                    <button type="button" class="btn btn-glass" id="lobbyTestNameBtn" style="padding:10px 10px;font-size:13px;">🔊 Hear Host</button>
                  </div>
                  <div id="lobbyPronunciationStatusEl" class="subtle" style="margin-top:6px;color:var(--gold);font-weight:700;display:${pronunciationStatus ? 'block' : 'none'};">${escapeHtml(pronunciationStatus)}</div>
                </div>
                <div style="margin-top:16px;padding-top:12px;border-top:1px solid rgba(255,255,255,0.12);text-align:left;">
                  <label style="margin-top:0;">Podium Highlight Color (Live on TV)</label>
                  ${renderColorPickerHTML(activeColor, 'lobbyColorPicker')}
                </div>
                </details>
                <p class="subtle" style="margin-top:14px;">${state.players.length} contestant${state.players.length === 1 ? '' : 's'} on stage</p>
              </div>
            `;
            bindReadyPanel(container, player);
            if (profileWasOpen) container.querySelector('#playerProfile').open = true;
            document.getElementById('testMicBtn').onclick = async () => {
              try { await ensureMic(); playPhoneBeep('click'); render(true); } catch (e) { alert('Mic permission error: ' + e.message); }
            };
            const lobbyOccInp = document.getElementById('lobbyOccupationInput');
            if (lobbyOccInp) {
              const commitOcc = () => {
                saveOccupationLocally(lobbyOccInp.value);
                send({ type: 'set_occupation', playerId: myPlayerId, occupation: myOccupation });
              };
              lobbyOccInp.oninput = (e) => saveOccupationLocally(e.target.value);
              lobbyOccInp.onblur = commitOcc;
              lobbyOccInp.onkeydown = (e) => { if (e.key === 'Enter') { commitOcc(); lobbyOccInp.blur(); } };
            }
            const lobbySpokenInp = document.getElementById('lobbySpokenNameInput');
            if (lobbySpokenInp) {
              const commitSpoken = () => {
                saveSpokenNameLocally(lobbySpokenInp.value);
                send({ type: 'set_spoken_name', playerId: myPlayerId, spokenName: mySpokenName });
              };
              lobbySpokenInp.oninput = (e) => saveSpokenNameLocally(e.target.value);
              lobbySpokenInp.onblur = commitSpoken;
              lobbySpokenInp.onkeydown = (e) => { if (e.key === 'Enter') { commitSpoken(); lobbySpokenInp.blur(); } };
            }
            const lobbyTeachBtn = document.getElementById('lobbyTeachNameBtn');
            if (lobbyTeachBtn) lobbyTeachBtn.onclick = toggleTeachNamePronunciation;
            const lobbyTestBtn = document.getElementById('lobbyTestNameBtn');
            if (lobbyTestBtn) {
              lobbyTestBtn.onclick = () => {
                const sp = (document.getElementById('lobbySpokenNameInput')?.value || mySpokenName || '').trim();
                saveSpokenNameLocally(sp);
                send({ type: 'set_spoken_name', playerId: myPlayerId, spokenName: sp });
                send({ type: 'test_name_pronunciation', playerId: myPlayerId, name: player.name, spokenName: sp || undefined });
                pronunciationStatus = `Testing host voice: "${sp || player.name}"`;
                updatePronunciationUI();
              };
            }
            updatePronunciationUI();
            bindColorPicker(container, 'lobbyColorPicker', (hex) => {
              send({ type: 'join', playerId: myPlayerId, seatToken, name: player.name, spokenName: mySpokenName || undefined, occupation: myOccupation || undefined, colorHex: hex, signatureDataURL: mySigDataURL });
            });
          }

          function renderBoardPicker(container, player) {
            const remainingClues = (state.categories || []).reduce((acc, c) => acc + (c.clues || []).filter(q => !q.isUsed).length, 0);
            if (remainingClues === 1) {
              container.innerHTML = `
                <div class="card tablet-centered" style="text-align:center;padding:28px 18px;">
                  <div style="font-size:40px;margin-bottom:8px;">🎬</div>
                  <h2 style="color:var(--gold);">FINAL CLUE OF THE ROUND</h2>
                  <p class="subtle">The host is introducing the last clue on the board — get ready to buzz in!</p>
                  <div id="boardLiveBanner" class="banner" style="margin-top:14px;display:${state.hostBannerText ? 'block' : 'none'};">${escapeHtml(state.hostBannerText || '')}</div>
                </div>
              `;
              return;
            }
            const isSelector = state.selectingPlayerId === player.id;
            const selectorObj = state.players.find(p => p.id === state.selectingPlayerId);
            if (!isSelector) {
              container.innerHTML = `
                <div class="card tablet-centered" style="text-align:center;padding:28px 18px;">
                  <div style="font-size:40px;margin-bottom:8px;">📺</div>
                  <h2 style="color:var(--gold);">${escapeHtml(selectorObj ? selectorObj.name : 'Another Player')} Controls the Board</h2>
                  <p class="subtle">Keep your hand ready — buzzers unlock the moment the host finishes reading!</p>
                  <div id="boardLiveBanner" class="banner" style="margin-top:14px;display:${state.hostBannerText ? 'block' : 'none'};">${escapeHtml(state.hostBannerText || '')}</div>
                </div>
              `;
              return;
            }
            const isRec = recordingMode === 'board_pick';
            const isThinking = !!state.isProcessingVoice;
            const liveShown = currentDisplayCaption();
            container.innerHTML = `
              <div class="voice-hero ${isRec ? 'is-live' : ''}">
                ${isRec
                  ? `<div class="live-onair-pill"><span class="live-dot"></span>MIC LIVE — SPEAK CATEGORY &amp; AMOUNT</div>`
                  : `<div style="font-size:13px;font-weight:900;letter-spacing:1.2px;color:var(--gold-bright);">🎙️ YOU HAVE CONTROL OF THE BOARD</div>`}
                <button class="mic-btn ${isRec ? 'mic-recording' : 'mic-idle'}" id="voicePickBtn" ${isThinking ? 'disabled' : ''}>
                  ${isThinking ? '✨ Matching your selection...' : (isRec ? '⏹️ Listening... Tap When Done' : '🎙️ Speak Category & Amount')}
                </button>
                ${isRec ? `<div class="eq-bars" id="eqBars">${'<div class="eq-bar"></div>'.repeat(7)}</div><div class="meter-bar"><div class="meter-fill" id="meterFill"></div></div><div id="liveCaptionBox" class="live-caption ${liveShown ? '' : 'empty'}" data-placeholder="Speak category &amp; amount...">${liveShown ? '&quot;' + escapeHtml(liveShown) + '&quot;' : 'Speak category &amp; amount...'}</div>` : ''}
                ${isThinking ? `<div style="display:flex;align-items:center;gap:10px;color:#FFE066;font-weight:800;font-size:14px;"><div class="spin-ring-sm"></div><span>Matching your voice pick...</span></div>` : ''}
                <div class="subtle">${escapeHtml(localStatusText || 'Say "World Capitals for 600" or "Same category for 1000"')}</div>
                ${!isRec && state.hostBannerText ? `<div class="banner" style="width:100%;">${escapeHtml(state.hostBannerText)}</div>` : ''}
              </div>
              ${state.phoneGroupPlay ? '<button class="btn btn-glass" type="button" id="passPick">Pass pick</button>' : ''}
              <div class="subtle">— or tap any clue below —</div>
              <div class="board-grid">
                ${state.categories.map(cat => `
                  <div class="cat-block">
                    <div class="cat-title">${escapeHtml(cat.title)}</div>
                    <div class="val-row">
                      ${cat.clues.map(q => `<button class="val-btn" ${q.isUsed ? 'disabled' : ''} data-c="${cat.index}" data-q="${q.index}">${q.isUsed ? '—' : '$' + q.value}</button>`).join('')}
                    </div>
                  </div>
                `).join('')}
              </div>
            `;
            const pass = container.querySelector('#passPick');
            if (pass) pass.onclick = () => {
              clearAutoMicTimer();
              cancelRecording();
              send({ type: 'pass_group_pick', reqId: state.pickToken });
            };
            document.getElementById('voicePickBtn').onclick = () => {
              playPhoneBeep('click');
              if (recordingMode === 'board_pick') stopAndSendRecording();
              else startRecording('board_pick', 1600, 20000);
            };
            container.querySelectorAll('.val-btn:not(:disabled)').forEach(btn => {
              btn.onclick = () => {
                clearAutoMicTimer();
                cancelRecording();
                playPhoneBeep('click');
                send({ type: 'select_clue', playerId: myPlayerId, categoryIndex: Number(btn.dataset.c), clueIndex: Number(btn.dataset.q) });
              };
            });
          }

          function renderDailyDoubleWager(container, player) {
            const ac = state.activeClue;
            const isMine = ac && ac.dailyDoublePlayerId === player.id;
            const ddPlayer = state.players.find(p => p.id === (ac && ac.dailyDoublePlayerId));
            if (!isMine) {
              container.innerHTML = `
                <div class="dd-card tablet-centered" style="text-align:center;padding:30px 18px;">
                  <div class="dd-title">✨ DAILY DOUBLE! ✨</div>
                  <p class="subtle" style="margin-top:10px;">${escapeHtml(ddPlayer ? ddPlayer.name : 'Contestant')} is placing their wager in <b>${escapeHtml(ac ? ac.categoryTitle : '')}</b>.</p>
                </div>
              `;
              return;
            }
            const maxW = state.maxDailyDoubleWager || 1000;
            if (ddWagerDraft === null || ddWagerDraft > maxW) ddWagerDraft = Math.min(1000, maxW);
            const isRec = recordingMode === 'wager';
            container.innerHTML = `
              <div class="dd-card tablet-centered">
                <div style="text-align:center;margin-bottom:12px;">
                  <div class="dd-title">✨ DAILY DOUBLE! ✨</div>
                  <div style="font-size:16px;font-weight:800;margin-top:4px;">${escapeHtml(ac.categoryTitle)}</div>
                  <div class="subtle">Risk $5 up to ${formatMoney(maxW)}</div>
                </div>
                <div class="voice-hero ${isRec ? 'is-live' : ''}" style="margin-bottom:14px;">
                  ${isRec ? `<div class="live-onair-pill"><span class="live-dot"></span>MIC LIVE — SPEAK YOUR WAGER</div>` : ''}
                  <button class="mic-btn ${isRec ? 'mic-recording' : 'mic-idle'}" id="voiceWagerBtn">
                    ${isRec ? '⏹️ Listening... Tap to Lock' : '🎙️ Speak Your Wager'}
                  </button>
                  ${isRec ? `<div class="eq-bars" id="eqBars">${'<div class="eq-bar"></div>'.repeat(7)}</div><div class="meter-bar"><div class="meter-fill" id="meterFill"></div></div><div id="liveCaptionBox" class="live-caption ${currentDisplayCaption() ? '' : 'empty'}" data-placeholder="Speak your wager...">${currentDisplayCaption() ? '&quot;' + escapeHtml(currentDisplayCaption()) + '&quot;' : 'Speak your wager...'}</div>` : ''}
                  <div class="subtle">${escapeHtml(localStatusText || 'Say "Make it a true Daily Double!" or "Eight hundred"')}</div>
                </div>
                <label>Or Dial Amount: <span id="ddValLabel" style="color:var(--gold);font-size:18px;">${formatMoney(ddWagerDraft)}</span></label>
                <input type="range" id="ddSlider" min="5" max="${maxW}" step="5" value="${ddWagerDraft}" style="width:100%;">
                <div class="quick-chips dd-chips">
                  <button class="chip" data-w="${Math.min(500, maxW)}">$${Math.min(500, maxW)}</button>
                  <button class="chip" data-w="${Math.min(1000, maxW)}">$${Math.min(1000, maxW)}</button>
                  <button class="chip" data-w="${Math.max(5, Math.floor(maxW / 2))}">Half (${formatMoney(Math.max(5, Math.floor(maxW / 2)))})</button>
                  <button class="chip" data-w="${maxW}" style="background:#FFD633;color:#06093A;">True DD (${formatMoney(maxW)})</button>
                </div>
                <button class="btn btn-green" id="lockDDWager">Lock In ${formatMoney(ddWagerDraft)}</button>
              </div>
            `;
            document.getElementById('voiceWagerBtn').onclick = () => {
              playPhoneBeep('click');
              if (recordingMode === 'wager') stopAndSendRecording();
              else startRecording('wager', 1250, 18000);
            };
            const slider = document.getElementById('ddSlider');
            const lbl = document.getElementById('ddValLabel');
            const lockBtn = document.getElementById('lockDDWager');
            const setW = (v) => {
              ddWagerDraft = Math.max(5, Math.min(maxW, Number(v)));
              slider.value = ddWagerDraft; lbl.textContent = formatMoney(ddWagerDraft);
              lockBtn.textContent = 'Lock In ' + formatMoney(ddWagerDraft);
            };
            slider.onpointerdown = () => { isInteractingWithSlider = true; clearAutoMicTimer(); cancelRecording(); };
            slider.onpointerup = () => { isInteractingWithSlider = false; };
            slider.oninput = (e) => setW(e.target.value);
            container.querySelectorAll('.chip').forEach(ch => ch.onclick = () => { clearAutoMicTimer(); cancelRecording(); playPhoneBeep('click'); setW(ch.dataset.w); });
            lockBtn.onclick = () => { isInteractingWithSlider = false; clearAutoMicTimer(); cancelRecording(); playPhoneBeep('click'); send({ type: 'submit_wager', playerId: myPlayerId, wager: ddWagerDraft }); };
          }

          function buzzFromPodium() {
            if (!send({ type: 'buzz' })) {
              localStatusText = 'Reconnecting to the game…';
              render(true);
              return;
            }
            playPhoneBeep('click');
            if (navigator.vibrate) navigator.vibrate(25);
            if (autoMicEnabled && micAvailable) ensureMic().catch(() => {});
          }

          function renderBuzzerStage(container, player) {
            const ac = state.activeClue || {};
            const now = Date.now();
            const isMeAnswering = state.phase === 'playerAnswering' && ac.activeBuzzerPlayerId === player.id;
            const buzzedPlayer = state.players.find(p => p.id === ac.activeBuzzerPlayerId);

            if (isMeAnswering) {
              const isRec = recordingMode === 'answer';
              const micReady = ac.micReady !== false;
              const buzzGuardActive = !micReady || (Date.now() - myAnswerTurnStartedAt) < 750;
              const speedTag = (typeof ac.buzzedAtMs === 'number')
                ? `<div class="speed-pill">⚡ ${ac.buzzedAtMs} ms — FASTEST ON THE COUCH!</div>`
                : '';
              const micBtnLabel = !micReady
                ? '🔔 Buzzed In — Waiting for Chime...'
                : (buzzGuardActive
                    ? (isRec ? '🎙️ Listening... Speak Now!' : '🎙️ Buzz Won — Opening Mic...')
                    : (isRec ? '⏹️ Mic Live — Tap Done to Send Now' : '🎙️ Tap to Speak Answer'));
              const pillLabel = !micReady
                ? '🔔 YOU BUZZED IN — GET READY TO SPEAK...'
                : (isRec ? 'MIC LIVE — SPEAK YOUR QUESTION!' : 'YOUR TURN TO ANSWER');
              const liveShown = currentDisplayCaption();
              container.innerHTML = `
                <div class="buzzer-stage">
                  <div class="stage-clue-col">
                    ${speedTag}
                    <div class="clue-preview">
                      <div class="clue-cat">${escapeHtml(ac.categoryTitle || '')} • ${formatMoney(ac.effectiveWager || 0)}</div>
                      ${ac.mediaKind === 'photo' && ac.mediaURL ? `<img class="clue-photo" ${window.perilImgSrcAttr(ac.mediaURL)} alt="Clue photo" onerror="if(!window.PERIL_HOSTED && !this.dataset.r){this.dataset.r='1';setTimeout(()=>{this.src=this.src.split('?')[0]+'?r='+Date.now();},350);}">` : ''}
                      ${ac.mediaKind === 'audio' ? `<div style="margin:6px 0;font-size:12px;font-weight:900;color:${ac.isPlayingClueAudio ? '#78F7BA' : '#FFD651'};">🎵 ${ac.isPlayingClueAudio ? 'PLAYING MUSICAL CLUE...' : 'MUSICAL CLUE'}</div>` : ''}
                      <div class="clue-text">${escapeHtml(ac.prompt || '')}</div>
                    </div>
                  </div>
                  <div class="stage-action-col">
                    <div class="voice-hero ${isRec ? 'is-live' : ''}" style="width:100%;">
                      <div class="phase-status" aria-label="Buzz won" style="color:#101B35;background:white;border-radius:5px;padding:6px 10px;font-weight:850;">● ● ● &nbsp; Buzz won</div>
                      <div class="live-onair-pill" style="${!micReady ? 'border-color:rgba(255,204,0,0.75);color:#FFE066;background:rgba(255,204,0,0.14);' : ''}"><span class="live-dot" style="${!micReady ? 'background:#FFD651;box-shadow:0 0 10px #FFD651;' : ''}"></span>${pillLabel}</div>
                      <div class="eq-bars" id="eqBars">${'<div class="eq-bar"></div>'.repeat(7)}</div>
                      <div class="meter-bar"><div class="meter-fill" id="meterFill"></div></div>
                      <div id="liveCaptionBox" class="live-caption ${liveShown ? '' : 'empty'}" data-placeholder="Listening — live transcription appears here as you speak...">${liveShown ? '&quot;' + escapeHtml(liveShown) + '&quot;' : 'Listening — live transcription appears here as you speak...'}</div>
                      <button class="mic-btn ${isRec ? 'mic-recording' : 'mic-idle'}" id="answerMicBtn" ${buzzGuardActive ? 'disabled style="opacity:0.92;cursor:default;"' : ''}>
                        ${micBtnLabel}
                      </button>
                      <div id="answerStatusSub" class="subtle">${escapeHtml(localStatusText || 'Say "What is..." — auto-submits when you finish speaking')}</div>
                    </div>
                    <div class="card" style="width:100%;padding:12px;">
                      <div class="subtle" style="margin-bottom:6px;">Or type / use keyboard dictation:</div>
                      <div class="row-inline">
                        <input type="text" id="textAnsInput" value="${escapeHtml(draftAnswerText)}" placeholder="What is..." autocomplete="off">
                        <button class="btn btn-gold" id="sendTextAns" style="width:auto;padding:0 18px;">Send</button>
                      </div>
                    </div>
                  </div>
                </div>
              `;
              document.getElementById('answerMicBtn').onclick = () => {
                if ((Date.now() - myAnswerTurnStartedAt) < 920) return;
                if (recordingMode === 'answer') stopAndSendRecording(true);
                else {
                  const remMs = (state && state.activeClue && state.activeClue.answerDeadlineEpochMs)
                    ? Math.max(800, state.activeClue.answerDeadlineEpochMs - (Date.now() + serverClockOffsetMs) - 150)
                    : 8000;
                  startRecording('answer', 1350, remMs);
                }
              };
              const inp = document.getElementById('textAnsInput');
              inp.oninput = (e) => { draftAnswerText = e.target.value; };
              const sendTyped = () => {
                if ((Date.now() - myAnswerTurnStartedAt) < 920) return;
                const v = inp.value.trim();
                if (!v) return;
                cancelRecording(); draftAnswerText = '';
                send({ type: 'submit_answer', playerId: myPlayerId, textAnswer: v });
              };
              document.getElementById('sendTextAns').onclick = sendTyped;
              inp.onkeydown = (e) => { if (e.key === 'Enter') sendTyped(); };
              return;
            }

            if (state.phase === 'judging') {
              container.innerHTML = `
                <div class="buzzer-stage">
                  <div class="stage-clue-col">
                    <div class="clue-preview">
                      <div class="clue-cat">${escapeHtml(ac.categoryTitle || '')} • ${formatMoney(ac.effectiveWager || 0)}</div>
                      ${ac.mediaKind === 'photo' && ac.mediaURL ? `<img class="clue-photo" ${window.perilImgSrcAttr(ac.mediaURL)} alt="Clue photo" onerror="if(!window.PERIL_HOSTED && !this.dataset.r){this.dataset.r='1';setTimeout(()=>{this.src=this.src.split('?')[0]+'?r='+Date.now();},350);}">` : ''}
                      <div class="clue-text">${escapeHtml(ac.prompt || '')}</div>
                    </div>
                  </div>
                  <div class="stage-action-col">
                    <div class="thinking-card">
                      <div class="spin-ring"></div>
                      <div style="color:var(--gold);font-weight:900;font-size:18px;letter-spacing:1.2px;">✨ JUDGING ${escapeHtml((buzzedPlayer ? buzzedPlayer.name : 'RESPONSE').toUpperCase())}...</div>
                      ${ac.liveTranscript ? `<div class="live-caption">"${escapeHtml(ac.liveTranscript)}"</div>` : '<div class="subtle">Transcribing &amp; checking response...</div>'}
                    </div>
                  </div>
                </div>
              `;
              return;
            }

            let haloClass = '';
            let capClass = 'cap-wait';
            let btnTitle = 'WAIT';
            let btnSub = 'Host reading clue...';
            let disabled = false;

            if (state.phase === 'clueReading') {
              if (now < lockoutUntil) {
                haloClass = 'locked-halo'; capClass = 'cap-locked';
                btnTitle = 'LOCKED!'; btnSub = 'Early buzz (250ms penalty)';
              }
            } else if (state.phase === 'reboundPause') {
              if ((ac.attemptedPlayerIds || []).includes(player.id)) {
                haloClass = 'locked-halo'; capClass = 'cap-locked';
                btnTitle = 'LOCKED'; btnSub = 'Already attempted this clue'; disabled = true;
              } else {
                haloClass = 'rebound-halo'; capClass = 'cap-rebound';
                btnTitle = 'GET READY!'; btnSub = 'Rebound opening next...'; disabled = true;
              }
            } else if (state.phase === 'buzzersOpen') {
              if ((ac.attemptedPlayerIds || []).includes(player.id)) {
                haloClass = 'locked-halo'; capClass = 'cap-locked';
                btnTitle = 'LOCKED'; btnSub = 'Already attempted this clue'; disabled = true;
              } else if (now < lockoutUntil) {
                haloClass = 'locked-halo'; capClass = 'cap-locked';
                btnTitle = 'LOCKED!'; btnSub = 'Early buzz penalty...';
              } else {
                haloClass = 'open-halo'; capClass = 'cap-open';
                btnTitle = 'BUZZ IN!'; btnSub = 'TAP NOW!';
              }
            } else if (state.phase === 'playerAnswering') {
              btnTitle = buzzedPlayer ? buzzedPlayer.name : 'ANSWERING';
              btnSub = 'is answering...'; disabled = true;
            } else if (state.phase === 'judging') {
              btnTitle = 'JUDGING';
              btnSub = ac.liveTranscript ? `"${ac.liveTranscript}"` : 'Checking response...'; disabled = true;
            } else if (state.phase === 'clueResult') {
              const ok = ac.verdict === 'correct' || ac.verdict === 'phrasing_warning';
              haloClass = ok ? 'active-halo' : '';
              capClass = ok ? 'cap-active' : 'cap-wait';
              btnTitle = ac.revealedAnswer ? 'ANSWER' : (ok ? 'CORRECT!' : 'RESULT');
              btnSub = ac.revealedAnswer || ac.hostResponse || ''; disabled = true;
            }

            container.innerHTML = `
              <div class="buzzer-stage">
                <div class="stage-clue-col">
                  <div class="clue-preview">
                    <div class="clue-cat">${escapeHtml(ac.categoryTitle || '')} • ${formatMoney(ac.effectiveWager || 0)}</div>
                    ${ac.mediaKind === 'photo' && ac.mediaURL ? `<img class="clue-photo" ${window.perilImgSrcAttr(ac.mediaURL)} alt="Clue photo" onerror="if(!window.PERIL_HOSTED && !this.dataset.r){this.dataset.r='1';setTimeout(()=>{this.src=this.src.split('?')[0]+'?r='+Date.now();},350);}">` : ''}
                    ${ac.mediaKind === 'audio' ? `<div style="margin:6px 0;font-size:12px;font-weight:900;color:${ac.isPlayingClueAudio ? '#78F7BA' : '#FFD651'};">🎵 ${ac.isPlayingClueAudio ? 'PLAYING MUSICAL CLUE...' : 'MUSICAL CLUE'}</div>` : ''}
                    <div class="clue-text">${escapeHtml(ac.prompt || '')}</div>
                  </div>
                  ${state.hostBannerText ? `<div class="banner" style="width:100%;">${escapeHtml(state.hostBannerText)}</div>` : ''}
                </div>
                <div class="stage-action-col">
                  <div class="plunger-housing ${haloClass}">
                    <button class="plunger-cap ${capClass}" id="bigBuzzer" ${disabled ? 'disabled' : ''}>
                      <span class="plunger-title">${escapeHtml(btnTitle)}</span>
                      <span class="plunger-sub">${escapeHtml(btnSub)}</span>
                    </button>
                  </div>
                </div>
              </div>
            `;
            const buzzEl = document.getElementById('bigBuzzer');
            if (buzzEl && !disabled) {
              buzzEl.addEventListener('pointerdown', event => {
                if (event.isPrimary && event.button === 0) buzzFromPodium();
              });
              buzzEl.addEventListener('click', event => {
                // Pointer gestures already buzz on contact. Keyboard and assistive clicks have no pointer.
                if (event.detail === 0 && !event.pointerType) buzzFromPodium();
              });
            }
          }

          function renderFinalWager(container, player) {
            const fs = state.finalState;
            if (state.finalWagersWaitingForReviews) {
              renderWaitingCard(container, 'FINAL PERIL', 'Final wagers open once the ruling is settled.');
              return;
            }
            if (!fs || !fs.eligiblePlayerIds.includes(player.id)) {
              renderWaitingCard(container, 'FINAL PERIL', 'Watch the final showdown on the TV!');
              return;
            }
            if (fs.wagerLockedPlayerIds.includes(player.id)) {
              renderWaitingCard(container, 'WAGER SEALED ✓', 'Waiting for all podiums to lock in their Final Peril wagers...');
              return;
            }
            const maxW = player.score > 0 ? player.score : 1000;
            if (finalWagerDraft === null || finalWagerDraft > maxW) finalWagerDraft = Math.floor(maxW / 2);
            const isRec = recordingMode === 'wager';
            container.innerHTML = `
              <div class="lightpen-card tablet-centered">
                <div style="text-align:center;margin-bottom:12px;">
                  <div style="color:var(--gold);font-weight:900;font-size:22px;letter-spacing:1.5px;">FINAL PERIL WAGER</div>
                  <div style="font-size:19px;font-weight:800;margin-top:6px;">${escapeHtml(fs.category)}</div>
                  <div class="subtle">Secretly risk $0 up to ${formatMoney(maxW)}</div>
                  ${state.finalWagerEndsAt ? `<div>${phaseClock(state.finalWagerEndsAt, 'Wager closes in')}<p>A missing wager becomes $0.</p></div>` : ''}
                </div>
                <label>Secret Wager: <span id="fwVal" style="color:var(--gold);font-size:20px;">${formatMoney(finalWagerDraft)}</span></label>
                <input type="range" id="fwSlider" min="0" max="${maxW}" step="10" value="${finalWagerDraft}" style="width:100%;">
                <div class="quick-chips">
                  <button class="chip" data-w="0">$0 (Play Safe)</button>
                  <button class="chip" data-w="${Math.floor(maxW / 2)}">Half (${formatMoney(Math.floor(maxW / 2))})</button>
                  <button class="chip" data-w="${maxW}" style="grid-column:span 2;background:#FFD633;color:#06093A;">All In (${formatMoney(maxW)})</button>
                </div>
                <button class="btn btn-green" id="lockFW">Seal Secret Wager</button>
                <div style="height:10px;"></div>
                <button class="btn btn-blue" id="voiceFW">${isRec ? '⏹️ Listening...' : '🎙️ Or Speak Wager'}</button>
              </div>
            `;
            const slider = document.getElementById('fwSlider');
            const lbl = document.getElementById('fwVal');
            const setW = (v) => { finalWagerDraft = Math.max(0, Math.min(maxW, Number(v))); slider.value = finalWagerDraft; lbl.textContent = formatMoney(finalWagerDraft); };
            slider.onpointerdown = () => { isInteractingWithSlider = true; };
            slider.onpointerup = () => { isInteractingWithSlider = false; };
            slider.oninput = (e) => setW(e.target.value);
            container.querySelectorAll('.chip').forEach(c => c.onclick = () => { playPhoneBeep('click'); setW(c.dataset.w); });
            document.getElementById('lockFW').onclick = () => { isInteractingWithSlider = false; playPhoneBeep('click'); send({ type: 'submit_final_wager', playerId: myPlayerId, wager: finalWagerDraft }); };
            document.getElementById('voiceFW').onclick = () => {
              if (recordingMode === 'wager') stopAndSendRecording();
              else startRecording('wager', true, 6000);
            };
          }

          function renderFinalAnswering(container, player) {
            const fs = state.finalState;
            if (!fs || !fs.eligiblePlayerIds.includes(player.id)) {
              renderWaitingCard(container, 'FINAL PERIL', 'Watch the TV!');
              return;
            }
            if (fs.answerLockedPlayerIds.includes(player.id)) {
              renderWaitingCard(container, 'RESPONSE SEALED ✓', 'Pens down! Waiting for the thinking music to end...');
              return;
            }
            const isRec = recordingMode === 'final_answer';
            container.innerHTML = `
              <div class="lightpen-card tablet-centered">
                <div class="clue-preview" style="margin-bottom:14px;">
                  <div class="clue-cat">${escapeHtml(fs.category)}</div>
                  <div class="clue-text">${escapeHtml(fs.prompt || '')}</div>
                </div>
                <label style="color:#9ED0FF;">Your Light-Pen Final Response (Phrase as a Question!)</label>
                <input type="text" id="finalTextInput" class="lightpen-input" value="${escapeHtml(draftFinalText)}" placeholder="What is..." autocomplete="off">
                <div style="height:12px;"></div>
                <button class="btn btn-gold" id="submitFinalText">Lock In Final Response</button>
                <div style="height:10px;"></div>
                <button class="btn btn-blue" id="finalVoiceBtn">${isRec ? '⏹️ Stop & Submit Voice' : '🎙️ Or Whisper / Speak Answer'}</button>
              </div>
            `;
            const inp = document.getElementById('finalTextInput');
            inp.oninput = (e) => { draftFinalText = e.target.value; };
            document.getElementById('submitFinalText').onclick = () => {
              const v = inp.value.trim();
              if (!v) return;
              playPhoneBeep('click'); draftFinalText = '';
              send({ type: 'submit_final_answer', playerId: myPlayerId, textAnswer: v });
            };
            document.getElementById('finalVoiceBtn').onclick = () => {
              if (recordingMode === 'final_answer') stopAndSendRecording();
              else startRecording('final_answer', false, 15000);
            };
          }

          function renderWaitingCard(container, title, subtitle) {
            container.innerHTML = `
              <div class="card tablet-centered" style="text-align:center;padding:34px 18px;">
                <h2 style="color:var(--gold);">${escapeHtml(title)}</h2>
                <p class="subtle">${escapeHtml(subtitle)}</p>
              </div>
            `;
          }

          function renderGameOver(container, player) {
            const t = state.tournament;
            const scoreFn = (p) => t ? tournamentCumulative(p) : p.score;
            const sorted = [...state.players].sort((a, b) => scoreFn(b) - scoreFn(a));
            const rank = sorted.findIndex(p => p.id === player.id) + 1;
            const myDisplayScore = scoreFn(player);
            const fastest = player.stats.fastestBuzzMs ? ` • Fastest Buzz: ${player.stats.fastestBuzzMs}ms` : '';
            let titleText = rank === 1 ? 'PERIL CHAMPION!' : `FINISHED #${rank}!`;
            let subExtra = '';
            if (t) {
              const myGames = ((t.gameScoresByPlayerId && t.gameScoresByPlayerId[player.id]) || []);
              const breakdown = myGames.map((s, i) => `G${i + 1}: ${formatMoney(s)}`).join(' • ');
              titleText = t.isComplete
                ? (rank === 1 ? 'CHAMPION OF CHAMPIONS!' : `TOURNAMENT #${rank}!`)
                : `GAME ${t.currentGameNumber} OF ${t.totalGames} COMPLETE`;
              subExtra = `<p style="font-size:13px;font-weight:800;color:#FFE066;margin:6px 0;">${escapeHtml(breakdown)}</p>`
                + (!t.isComplete ? `<p class="subtle">Currently #${rank} overall — ${state.readyRoom ? 'getting ready for Game' : 'waiting for the host to start Game'} ${t.currentGameNumber + 1}!</p>` : '');
            }
            container.innerHTML = `
              ${readyPanel(player, true)}
              <div class="dd-card tablet-centered" style="text-align:center;">
                ${state.resultsAreProvisional ? '' : `<div style="font-size:52px;">${rank === 1 ? '🏆' : '🎉'}</div>`}
                <div class="dd-title" style="margin-top:6px;">${escapeHtml(state.resultsAreProvisional ? 'Scores under review' : titleText)}</div>
                <p style="font-size:34px;font-weight:900;margin:10px 0;color:white;">${formatMoney(myDisplayScore)}</p>
                ${subExtra}
                <p class="subtle">${player.stats.correctCount} correct • ${player.stats.incorrectCount} incorrect${fastest}</p>
              </div>
            `;
            bindReadyPanel(container, player);
          }

          function escapeHtml(s) {
            return String(s || '').replace(/[&<>"']/g, m => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[m]));
          }

          // Support Spacebar buzz-in on iPad Magic Keyboard / external keyboards!
          window.addEventListener('keydown', (e) => {
            if (e.code !== 'Space' || e.defaultPrevented) return;
            const buzzEl = document.getElementById('bigBuzzer');
            const focusedControl = document.activeElement?.closest('input, textarea, select, button, a, summary, [contenteditable]');
            if (focusedControl && focusedControl !== buzzEl) return;
            if (buzzEl && !buzzEl.disabled) {
              e.preventDefault();
              if (!e.repeat) buzzFromPodium();
            }
          });

          connectWS();
          render(true);
        })();
        </script>
        </body>
        </html>
        """#
        return injectHostedTransport(html)
    }

    // MARK: - Browser / Chromecast TV Board View (`/tv`)

    public static func tvBoardHTML() -> String {
        let html = #"""
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>PERIL! — TV Stage</title>
        <style>
          :root {
            --stage-bg: #02041A;
            --board-blue: #060CE9;
            --gold: #FFD651;
            --green: #16D67D;
            --red: #FF4757;
          }
          * { box-sizing: border-box; }
          html, body {
            margin: 0; padding: 0; width: 100vw; height: 100vh; overflow: hidden;
            background: radial-gradient(circle at center, #081268 0%, #02041A 85%);
            color: white;
            font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif;
          }
          .tv-shell {
            width: 100vw; height: 100vh;
            display: flex; flex-direction: column;
            padding: 18px 26px 14px;
            gap: 12px;
            position: relative;
          }
          .edge-lights {
            position: fixed; inset: 0; pointer-events: none; z-index: 50;
            border: 12px solid transparent;
            transition: border-color 0.15s ease, box-shadow 0.15s ease;
          }
          .edge-lights.open {
            border-color: rgba(255, 255, 255, 0.95);
            box-shadow: inset 0 0 48px rgba(255, 230, 120, 0.8);
          }
          .header-bar { display: flex; justify-content: space-between; align-items: center; padding: 0 6px; }
          .brand { font-size: 30px; font-weight: 900; letter-spacing: 4px; color: var(--gold); text-shadow: 0 3px 12px rgba(0,0,0,0.7); }
          .host-strip { flex: 1; text-align: center; font-size: 19px; font-weight: 700; color: #FFF3B0; padding: 0 24px; line-height: 1.25; }
          .host-strip.ruling-overturned { font-size: clamp(21px, 1.6vw, 34px); font-weight: 900; color: var(--gold); }
          .room-tag { background: rgba(255,255,255,0.1); border: 1.5px solid rgba(255,204,0,0.5); padding: 6px 16px; border-radius: 999px; font-weight: 800; letter-spacing: 2px; color: var(--gold); font-size: 17px; }
          .tv-timer-track { width: 100%; height: 10px; border-radius: 999px; background: rgba(255,255,255,0.12); overflow: hidden; display: none; }
          .tv-timer-track.active { display: block; }
          .tv-timer-fill { height: 100%; width: 100%; background: linear-gradient(90deg, #FF4757, #FFD651, #16D67D); transition: width 0.08s linear; }
          .stage { flex: 1; min-height: 0; display: flex; align-items: stretch; justify-content: center; }
          .board-grid {
            width: 100%; height: 100%; display: grid;
            grid-template-columns: repeat(6, 1fr); grid-template-rows: 1.15fr repeat(5, 1fr);
            gap: 8px; background: #000; padding: 8px; border-radius: 14px; border: 3px solid rgba(255,255,255,0.18);
          }
          .cat-cell {
            background: linear-gradient(180deg, #0913F2 0%, #050AA6 100%);
            display: flex; align-items: center; justify-content: center; text-align: center; padding: 8px;
            font-weight: 900; font-size: clamp(14px, 1.6vw, 24px); text-transform: uppercase; letter-spacing: 0.6px;
            text-shadow: 2px 2px 0 rgba(0,0,0,0.8); border-radius: 4px;
          }
          .clue-cell {
            background: linear-gradient(180deg, #0A14F6 0%, #060CB8 100%);
            display: flex; align-items: center; justify-content: center;
            font-weight: 900; font-size: clamp(26px, 3.5vw, 52px); color: var(--gold);
            text-shadow: 3px 3px 0 rgba(0,0,0,0.85); border-radius: 4px; transition: transform 0.2s ease, box-shadow 0.2s ease;
          }
          .clue-cell.used { background: #04075C; color: transparent; text-shadow: none; }
          .clue-cell.highlighted { transform: scale(1.06); box-shadow: 0 0 36px var(--gold); border: 3px solid #FFF; z-index: 5; }
          .clue-stage {
            width: 100%; height: 100%; background: radial-gradient(circle at center, #0D19FF 0%, #050AA8 85%);
            border-radius: 18px; border: 3px solid rgba(255,255,255,0.22);
            display: flex; flex-direction: column; align-items: center; justify-content: center;
            padding: 40px 80px; text-align: center; position: relative;
          }
          .clue-meta { position: absolute; top: 24px; font-size: 24px; font-weight: 900; letter-spacing: 2px; color: var(--gold); text-transform: uppercase; text-shadow: 2px 2px 0 rgba(0,0,0,0.7); }
          .clue-prompt { font-family: Georgia, "Times New Roman", serif; font-size: clamp(28px, 3.9vw, 58px); line-height: 1.28; text-transform: uppercase; text-shadow: 3px 3px 0 rgba(0,0,0,0.85); max-width: 1180px; }
          .transcript-pill { margin-top: 22px; background: rgba(0,0,0,0.52); border: 2.5px solid rgba(255,255,255,0.25); border-radius: 14px; padding: 14px 28px; font-size: 28px; font-weight: 700; }
          .verdict-live { border-color: var(--green); color: #FFFFFF; box-shadow: 0 0 24px rgba(22, 214, 125, 0.45); }
          .verdict-correct { border-color: var(--green); color: #8CFFC8; }
          .verdict-wrong { border-color: var(--red); color: #FFB3BA; }
          .tv-spin { width: 22px; height: 22px; border-radius: 50%; border: 3px solid rgba(255,204,0,0.25); border-top-color: var(--gold); border-right-color: #00D2FF; animation: tvSpin 0.75s linear infinite; display: inline-block; }
          .tv-dot { width: 12px; height: 12px; border-radius: 50%; background: #FF4757; box-shadow: 0 0 10px #FF4757; animation: tvPulse 0.8s ease-in-out infinite alternate; display: inline-block; }
          .tv-mic-meter { display: inline-flex; align-items: center; gap: 4px; height: 26px; }
          .tv-mic-meter i { width: 5px; height: 5px; border-radius: 4px; background: rgba(255,255,255,0.45); }
          .tv-mic-meter.is-hearing i { background: var(--green); animation: tvMic 0.44s ease-in-out infinite alternate; }
          .tv-mic-meter i:nth-child(2) { animation-delay: -0.18s; }
          .tv-mic-meter i:nth-child(3) { animation-delay: -0.31s; }
          .tv-mic-meter i:nth-child(4) { animation-delay: -0.07s; }
          .tv-mic-meter i:nth-child(5) { animation-delay: -0.26s; }
          @keyframes tvMic { from { height: 7px; } to { height: 24px; } }
          @media (prefers-reduced-motion: reduce) {
            .tv-mic-meter.is-hearing i { animation: none; height: 15px; }
          }
          .tv-streak { color: var(--gold); font-size: clamp(20px, 2vw, 29px); font-weight: 900; }
          @keyframes tvSpin { to { transform: rotate(360deg); } }
          @keyframes tvPulse { from { opacity: 0.4; transform: scale(0.85); } to { opacity: 1; transform: scale(1.2); } }
          .stage { perspective: 1200px; overflow: hidden; }
          .clue-fx-tile_zoom { transform-origin: var(--tile-x, 50%) var(--tile-y, 50%); animation: clueTileZoom 0.44s cubic-bezier(0.20, 0.88, 0.26, 1.0) both; }
          .clue-fx-flip_3d_horizontal { transform-origin: var(--tile-x, 50%) var(--tile-y, 50%); animation: clueFlip3DH 0.48s cubic-bezier(0.20, 0.88, 0.26, 1.0) both; }
          .clue-fx-flip_3d_vertical { transform-origin: var(--tile-x, 50%) var(--tile-y, 50%); animation: clueFlip3DV 0.48s cubic-bezier(0.20, 0.88, 0.26, 1.0) both; }
          .clue-fx-iris_spotlight { animation: clueIris 0.46s cubic-bezier(0.20, 0.88, 0.26, 1.0) both; }
          .clue-fx-curtain_split { animation: clueCurtain 0.46s cubic-bezier(0.20, 0.88, 0.26, 1.0) both; }
          .clue-fx-diagonal_sweep { animation: clueDiagonal 0.46s cubic-bezier(0.20, 0.88, 0.26, 1.0) both; }
          .clue-fx-venetian_blinds { animation: clueVenetian 0.46s cubic-bezier(0.20, 0.88, 0.26, 1.0) both; }
          .clue-fx-swirl_zoom { transform-origin: var(--tile-x, 50%) var(--tile-y, 50%); animation: clueSwirl 0.52s cubic-bezier(0.20, 0.88, 0.26, 1.0) both; }
          .clue-fx-daily_double_blast { transform-origin: var(--tile-x, 50%) var(--tile-y, 50%); animation: clueDDBlast 0.60s cubic-bezier(0.18, 0.90, 0.24, 1.0) both; }
          @keyframes clueTileZoom {
            0% { transform: scale(0.16); opacity: 0.3; box-shadow: 0 0 40px var(--gold); }
            100% { transform: scale(1); opacity: 1; }
          }
          @keyframes clueFlip3DH {
            0% { transform: scale(0.22) rotateY(-92deg); opacity: 0.2; }
            100% { transform: scale(1) rotateY(0deg); opacity: 1; }
          }
          @keyframes clueFlip3DV {
            0% { transform: scale(0.24) rotateX(88deg); opacity: 0.2; }
            100% { transform: scale(1) rotateX(0deg); opacity: 1; }
          }
          @keyframes clueIris {
            0% { clip-path: circle(5% at var(--tile-x, 50%) var(--tile-y, 50%)); }
            100% { clip-path: circle(150% at var(--tile-x, 50%) var(--tile-y, 50%)); }
          }
          @keyframes clueCurtain {
            0% { clip-path: inset(0 50% 0 50% round 18px); }
            100% { clip-path: inset(0 0 0 0 round 18px); }
          }
          @keyframes clueDiagonal {
            0% { clip-path: polygon(0 0, 0 0, 0 0); }
            50% { clip-path: polygon(0 0, 100% 0, 0 100%); }
            100% { clip-path: polygon(0 0, 200% 0, 200% 200%, 0 200%); }
          }
          @keyframes clueVenetian {
            0% { transform: scaleY(0.08); opacity: 0.25; filter: brightness(1.4); }
            60% { transform: scaleY(1.02); opacity: 1; }
            100% { transform: scaleY(1); opacity: 1; filter: brightness(1); }
          }
          @keyframes clueSwirl {
            0% { transform: scale(0.14) rotate(-270deg); opacity: 0.25; }
            100% { transform: scale(1) rotate(0deg); opacity: 1; }
          }
          @keyframes clueDDBlast {
            0% { transform: scale(0.12) rotate(-360deg) rotateX(32deg); opacity: 0.25; filter: brightness(1.8); }
            70% { filter: brightness(1.25); }
            100% { transform: scale(1) rotate(0deg) rotateX(0deg); opacity: 1; filter: brightness(1); }
          }
          .answer-reveal { margin-top: 18px; color: var(--gold); font-size: 36px; font-weight: 900; text-shadow: 2px 2px 0 rgba(0,0,0,0.8); }
          .final-card { margin-top: 24px; padding: 26px 40px; background: rgba(0,0,0,0.48); border-radius: 18px; border: 3px solid var(--gold); }
          .lobby-wrap {
            width: 100%; height: 100%; display: grid; grid-template-columns: 1.25fr 0.75fr; gap: 36px;
            align-items: center; padding: 28px 48px;
            background: radial-gradient(circle at left, #0B15D4 0%, #050A6E 80%);
            border-radius: 18px; border: 2.5px solid rgba(255,204,0,0.4);
          }
          .qr-box { background: white; padding: 18px; border-radius: 20px; display: inline-block; box-shadow: 0 14px 40px rgba(0,0,0,0.5); }
          .qr-box img { width: 280px; height: 280px; display: block; }
          .podiums { display: flex; gap: 14px; justify-content: center; height: 116px; }
          .podium {
            flex: 1; max-width: 270px; position: relative;
            background: linear-gradient(180deg, #0D1992 0%, #060B4E 100%);
            border: 2px solid rgba(255,255,255,0.22); border-radius: 12px; padding: 8px 12px;
            display: flex; flex-direction: column; align-items: center; justify-content: space-between;
            transition: transform 0.15s ease, box-shadow 0.15s ease, border-color 0.15s ease;
          }
          .podium.selector { border-color: var(--gold); }
          .podium-status { color: #dce6ff; font-size: clamp(18px, 1.65vw, 24px); font-weight: 850; }
          .podium.selector::after {
            content: ''; position: absolute; pointer-events: none; inset: -3px 5px auto; height: 4px; border-radius: 999px;
            background: linear-gradient(105deg, transparent 39%, var(--gold) 47%, #fff5c8 50%, var(--gold) 53%, transparent 61%);
            background-size: 260% 100%; animation: podiumControlShimmer 3.4s ease-in-out infinite;
          }
          @keyframes podiumControlShimmer {
            0% { background-position: 100% 0; }
            65%, 100% { background-position: 0% 0; }
          }
          @media (prefers-reduced-motion: reduce) {
            .podium.selector::after { animation: none; background: var(--gold); }
          }
          .podium.buzzed { border-color: var(--green); box-shadow: 0 0 28px rgba(22, 214, 125, 0.85); transform: translateY(-4px); }
          .delta-badge { position: absolute; top: -22px; right: 10px; font-size: 16px; font-weight: 900; padding: 3px 10px; border-radius: 999px; color: #03150B; box-shadow: 0 4px 12px rgba(0,0,0,0.45); }
          .delta-pos { background: var(--green); }
          .delta-neg { background: var(--red); color: white; }
          .podium-score { font-size: 28px; font-weight: 900; background: #02052E; width: 100%; text-align: center; border-radius: 8px; padding: 4px 0; font-variant-numeric: tabular-nums; }
          .podium-score.neg { color: #FF6B7B; }
          .podium-name { font-size: 18px; font-weight: 800; letter-spacing: 0.6px; }
          .podium-sig, .spotlight-sig { width: 100%; object-fit: contain; }
          .audio-banner {
            position: fixed; bottom: 16px; right: 16px; z-index: 80;
            background: var(--gold); color: #050838; font-weight: 900;
            border: none; border-radius: 999px; padding: 12px 20px; cursor: pointer;
            box-shadow: 0 6px 20px rgba(0,0,0,0.5); font-size: 15px;
          }

          .podiums { display: grid; grid-template-columns: repeat(var(--podium-columns, 4), minmax(0, 1fr)); height: auto; }
          .podium { min-width: 0; width: auto; max-width: none; min-height: 84px; }
          .podium.buzzed { outline: 3px solid white; outline-offset: 3px; box-shadow: inset 0 0 0 2px white; }
          .podium-name { font-size: clamp(18px, 1.9vw, 30px); overflow-wrap: anywhere; }
          .podium-score { font-size: clamp(23px, 2.5vw, 42px); background: none; }
          .podium-sig { height: clamp(38px, 6vh, 84px); }
          .spotlight-sig { max-width: 420px; height: clamp(64px, 12vh, 130px); margin-top: 14px; }
          @font-face { font-family: "Peril Fraunces"; src: url("/fraunces.ttf") format("truetype"); font-weight: 400 900; font-display: swap; }
          .clue-prompt, .answer-reveal { font-family: var(--stage-clue-font, "Peril Fraunces"), Georgia, serif; }
          .ready-tv-count { font-weight: 800; font-variant-numeric: tabular-nums; }
          @media (prefers-reduced-motion: reduce) {
            .clue-stage, .clue-stage *, .edge-lights { animation-duration: .01ms !important; transition-duration: .01ms !important; }
          }
        </style>
        </head>
        <body>
        <div class="edge-lights" id="edgeLights"></div>
        <div class="tv-shell">
          <div class="header-bar">
            <div class="brand" id="brandTitle">PERIL!</div>
            <div class="host-strip" id="hostStrip"></div>
          </div>
          <div class="tv-timer-track" id="tvTimerTrack"><div class="tv-timer-fill" id="tvTimerFill"></div></div>
          <div class="stage" id="stage"></div>
          <div class="podiums" id="podiums"></div>
        </div>
        <button class="audio-banner" id="audioUnlock">🔊 Enable TV Audio & SFX (Chromecast)</button>
        <audio id="hostAudioEl" preload="auto"></audio>
        <audio id="clueMediaAudioEl" preload="auto"></audio>

        <script>
        (() => {
          let state = null;
          let audioUnlocked = false;
          let lastPlayedAudioURL = null;
          let lastPlayedClueMediaKey = null;
          let sfxCtx = null;
          let thinkTimer = null;
          let clockOffsetMs = 0;
          let timerStartMs = null;
          let timerEndMs = null;
          let lastClueRevealKey = '';
          function updateTVReadyClock() {
            const el = document.querySelector('.ready-tv-count');
            if (!el || !state?.readyRoom?.countdownEndsAt) return;
            const seconds = Math.max(1, Math.ceil((state.readyRoom.countdownEndsAt - (Date.now() + clockOffsetMs)) / 1000));
            if (el.textContent !== String(seconds)) el.textContent = String(seconds);
          }
          setInterval(updateTVReadyClock, 200);

          const audioEl = document.getElementById('hostAudioEl');
          const clueAudioEl = document.getElementById('clueMediaAudioEl');
          const unlockBtn = document.getElementById('audioUnlock');
          unlockBtn.onclick = () => {
            audioUnlocked = true;
            unlockBtn.style.display = 'none';
            const AC = window.AudioContext || window.webkitAudioContext;
            if (!sfxCtx && AC) sfxCtx = new AC();
            if (sfxCtx && sfxCtx.state === 'suspended') sfxCtx.resume();
            audioEl.play().catch(() => {});
          };

          function playTone(freq, startOffset, dur, type = 'triangle', gainVal = 0.18) {
            if (!audioUnlocked || !sfxCtx) return;
            const now = sfxCtx.currentTime + startOffset;
            const osc = sfxCtx.createOscillator();
            const gain = sfxCtx.createGain();
            osc.type = type;
            osc.frequency.setValueAtTime(freq, now);
            gain.gain.setValueAtTime(0.001, now);
            gain.gain.exponentialRampToValueAtTime(gainVal, now + 0.012);
            gain.gain.exponentialRampToValueAtTime(0.001, now + dur);
            osc.connect(gain); gain.connect(sfxCtx.destination);
            osc.start(now); osc.stop(now + dur + 0.02);
          }

          function playApplause(startOffset = 0, dur = 1.4, gainVal = 0.14) {
            if (!audioUnlocked || !sfxCtx) return;
            const len = Math.floor(sfxCtx.sampleRate * dur);
            const buf = sfxCtx.createBuffer(1, len, sfxCtx.sampleRate);
            const data = buf.getChannelData(0);
            for (let i = 0; i < len; i++) {
              const p = i / len;
              const env = Math.min(1, p / 0.18) * Math.min(1, (1 - p) / 0.35);
              data[i] = (Math.random() * 2 - 1) * env;
            }
            const src = sfxCtx.createBufferSource();
            src.buffer = buf;
            const filter = sfxCtx.createBiquadFilter();
            filter.type = 'bandpass'; filter.frequency.value = 1800; filter.Q.value = 0.9;
            const g = sfxCtx.createGain(); g.gain.value = gainVal;
            src.connect(filter); filter.connect(g); g.connect(sfxCtx.destination);
            src.start(sfxCtx.currentTime + startOffset);
          }

          function stopThinkingLoop() { if (thinkTimer) { clearInterval(thinkTimer); thinkTimer = null; } }

          function playSFX(cue) {
            if (!audioUnlocked || !sfxCtx) return;
            if (cue !== 'final_think') stopThinkingLoop();
            if (cue === 'board_fill') {
              const notes = [392, 440, 493.88, 587.33, 659.25, 783.99, 880, 987.77, 1174.66];
              for (let i = 0; i < 16; i++) playTone(notes[(i * 3) % notes.length], i * 0.052, 0.09, 'sine', 0.14);
              [523.25, 659.25, 783.99, 1046.5].forEach(f => playTone(f, 0.90, 0.42, 'triangle', 0.12));
            } else if (cue === 'buzz_open') {
              playTone(1174.66, 0, 0.07, 'sine', 0.12);
            } else if (cue === 'buzz_in' || cue === 'voice_select') {
              playTone(659.25, 0, 0.09, 'triangle', 0.22);
              playTone(987.77, 0.05, 0.18, 'triangle', 0.22);
            } else if (cue === 'daily_double') {
              for (let i = 0; i < 14; i++) playTone(260 + i * 70, i * 0.07, 0.11, 'sawtooth', 0.10);
              [261.63, 392, 523.25, 659.25].forEach(f => playTone(f, 1.0, 0.5, 'triangle', 0.14));
              playApplause(0.85, 1.1, 0.12);
            } else if (cue === 'correct') {
              [523.25, 659.25, 783.99, 1174.66].forEach((f, i) => playTone(f, i * 0.06, 0.24, 'sine', 0.18));
            } else if (cue === 'incorrect') {
              playTone(196, 0, 0.16, 'sawtooth', 0.14);
              playTone(155.56, 0.17, 0.25, 'sawtooth', 0.14);
            } else if (cue === 'times_up') {
              [0, 0.16, 0.32].forEach(t => playTone(440, t, 0.12, 'square', 0.12));
            } else if (cue === 'applause') {
              playApplause(0, 1.8, 0.16);
            } else if (cue === 'game_win') {
              [523.25, 659.25, 783.99, 1046.5].forEach((f, i) => playTone(f, i * 0.14, 0.42, 'triangle', 0.20));
              playApplause(0.45, 2.2, 0.18);
            } else if (cue === 'final_think') {
              stopThinkingLoop();
              const notes = [392, 523.25, 392, 329.63, 392, 523.25, 587.33, 0, 440, 587.33, 493.88, 392, 440, 493.88, 523.25, 0];
              let step = 0;
              thinkTimer = setInterval(() => {
                const f = notes[step % notes.length];
                if (f > 0) playTone(f, 0, 0.32, 'triangle', 0.14);
                playTone(1800, 0, 0.025, 'square', 0.025); // clockwork tick
                step++;
              }, 500);
            }
          }

          function connect() {
            const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
            const ws = window.createPerilTransport(`${proto}//${location.host}/ws`);
            ws.onopen = () => {
              window.perilLoadStageFont();
              ws.send(JSON.stringify({ type: 'tv_subscribe' }));
            };
            ws.onmessage = (ev) => {
              const msg = JSON.parse(ev.data);
              if (msg.snapshot) {
                if (msg.snapshot.serverEpochMs) clockOffsetMs = msg.snapshot.serverEpochMs - Date.now();
                state = msg.snapshot;
                if (state.phase !== 'finalClueAnswering' || state.isPaused) stopThinkingLoop();
                if (state.isPaused) {
                  if (!audioEl.paused) audioEl.pause();
                  if (!clueAudioEl.paused) clueAudioEl.pause();
                }
                syncTimer(state);
                render();
              }
              if (msg.sfx) playSFX(msg.sfx);
              if (msg.audioURL && msg.audioURL !== lastPlayedAudioURL && audioUnlocked) {
                lastPlayedAudioURL = msg.audioURL;
                const wantedURL = msg.audioURL;
                window.perilFetchAssetURL(wantedURL).then((resolved) => {
                  if (!resolved || lastPlayedAudioURL !== wantedURL) return;
                  audioEl.src = resolved;
                  audioEl.playbackRate = (state && state.hostSpeechSpeed) ? state.hostSpeechSpeed : 1.0;
                  audioEl.play().catch(() => {});
                });
              } else if (state && state.hostSpeechSpeed && !audioEl.paused) {
                audioEl.playbackRate = state.hostSpeechSpeed;
              }
              if (state && state.activeClue && state.activeClue.mediaKind === 'audio' && state.activeClue.mediaURL) {
                if (state.activeClue.isPlayingClueAudio && audioUnlocked) {
                  const k = state.activeClue.mediaURL + '|' + state.activeClue.prompt;
                  if (lastPlayedClueMediaKey !== k) {
                    lastPlayedClueMediaKey = k;
                    const mediaPath = state.activeClue.mediaURL;
                    window.perilFetchAssetURL(mediaPath).then((resolved) => {
                      if (!resolved || lastPlayedClueMediaKey !== k) return;
                      clueAudioEl.src = resolved;
                      clueAudioEl.currentTime = 0;
                      clueAudioEl.play().catch(() => {});
                    });
                  }
                } else if (!state.activeClue.isPlayingClueAudio) {
                  lastPlayedClueMediaKey = null;
                  if (!clueAudioEl.paused) clueAudioEl.pause();
                }
              } else {
                lastPlayedClueMediaKey = null;
                if (!clueAudioEl.paused) clueAudioEl.pause();
              }
            };
            ws.onclose = () => setTimeout(connect, 1500);
          }

          function syncTimer(st) {
            let nextEnd = null;
            if ((st.phase === 'buzzersOpen' || st.phase === 'playerAnswering') && st.activeClue && st.activeClue.answerDeadlineEpochMs) {
              nextEnd = st.activeClue.answerDeadlineEpochMs;
            } else if (st.phase === 'finalClueAnswering' && st.finalState && st.finalState.answerDeadlineEpochMs) {
              nextEnd = st.finalState.answerDeadlineEpochMs;
            }
            if (nextEnd !== timerEndMs) {
              timerEndMs = nextEnd;
              timerStartMs = nextEnd ? (Date.now() + clockOffsetMs) : null;
            }
          }

          setInterval(() => {
            const track = document.getElementById('tvTimerTrack');
            const fill = document.getElementById('tvTimerFill');
            const meter = document.getElementById('tvMicMeter');
            if (meter) meter.classList.toggle('is-hearing', (state?.activeClue?.micActivityUntilEpochMs || 0) > Date.now() + clockOffsetMs);
            if (!track || !fill) return;
            if (timerEndMs && timerStartMs) {
              const now = Date.now() + clockOffsetMs;
              const total = Math.max(500, timerEndMs - timerStartMs);
              track.className = 'tv-timer-track active';
              fill.style.width = Math.max(0, Math.min(100, ((timerEndMs - now) / total) * 100)).toFixed(1) + '%';
            } else {
              track.className = 'tv-timer-track';
            }
          }, 60);

          function money(n) { return (n < 0 ? '-$' : '$') + Math.abs(n).toLocaleString(); }
          function esc(s) { return String(s || '').replace(/[&<>"']/g, m => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[m])); }

          function render() {
            if (!state) return;
            const t = state.tournament;
            const tCum = (p) => {
              if (!t) return p.score;
              const prior = ((t.gameScoresByPlayerId && t.gameScoresByPlayerId[p.id]) || []).reduce((a, b) => a + b, 0);
              return t.hasRecordedCurrentGame ? prior : (prior + p.score);
            };
            const baseTitle = state.round === 'double' ? 'DOUBLE PERIL!' : state.round === 'final' ? 'FINAL PERIL!' : 'PERIL!';
            document.getElementById('brandTitle').textContent = baseTitle + (t ? ` • 🏆 G${t.currentGameNumber}/${t.totalGames}` : '');
            const hostStrip = document.getElementById('hostStrip');
            hostStrip.textContent = state.rulingAnnouncement || state.hostBannerText || '';
            hostStrip.classList.toggle('ruling-overturned', Boolean(state.rulingAnnouncement));
            document.getElementById('edgeLights').className = 'edge-lights' + (state.phase === 'buzzersOpen' && !state.isPaused ? ' open' : '');

            const stage = document.getElementById('stage');
            const tileAnchorStyle = (ac) => {
              const cols = Math.max(1, (state.categories || []).length || 6);
              const col = Math.min(Math.max(0, ac.categoryIndex ?? 2), cols - 1);
              const row = Math.min(Math.max(0, ac.clueIndex ?? 2), 4);
              const xPct = (((col + 0.5) / cols) * 100).toFixed(1);
              const yPct = ((0.21 + 0.79 * ((row + 0.5) / 5)) * 100).toFixed(1);
              return `--tile-x:${xPct}%;--tile-y:${yPct}%;`;
            };
            if (state.phase === 'board' || state.phase === 'lobby' || state.phase === 'roundIntro' || state.phase === 'gameOver') {
              lastClueRevealKey = '';
            }
            if (state.isPaused) {
              stage.innerHTML = `
                <div class="clue-stage" style="text-align:center;">
                  <div style="font-size:74px;margin-bottom:14px;">⏸</div>
                  <div style="font-size:64px;font-weight:900;color:var(--gold);letter-spacing:5px;">GAME PAUSED</div>
                  <div style="font-size:26px;font-weight:700;color:#DCE4FF;margin-top:14px;">Stand by — we'll be right back!</div>
                </div>
              `;
            } else if (state.readyRoom?.countdownEndsAt) {
              stage.innerHTML = `<div class="clue-stage">
                <div class="clue-meta">EVERYONE IS READY</div>
                <div class="clue-prompt" style="font-family:inherit">Starting in <span class="ready-tv-count"></span></div>
              </div>`;
              updateTVReadyClock();
            } else if (state.phase === 'lobby') {
              stage.innerHTML = `
                <div class="lobby-wrap">
                  <div>
                    <div style="font-size:72px;font-weight:900;color:var(--gold);letter-spacing:6px;text-shadow:0 6px 24px rgba(0,0,0,0.6);">PERIL!</div>
                    <div style="font-size:28px;font-weight:700;margin:10px 0 22px;color:#DCE4FF;">${esc(state.boardTitle)}</div>
                    ${state.readyRoom ? `<div style="font-size:28px;font-weight:850;">${state.readyRoom.humanPlayerCount === 0 ? 'Waiting for players' : `${state.readyRoom.readyPlayerIds.length} of ${state.readyRoom.humanPlayerCount} ready`}</div>` : ''}
                    <div style="font-size:21px;line-height:1.65;color:#C2CEFF;">
                      Scan the QR code on your phone to join from the couch.<br>
                      Use your phone as your <b>buzzer</b>, <b>voice board picker</b>, and <b>microphone</b>!
                    </div>
                    <div style="margin-top:24px;font-size:22px;font-weight:800;color:var(--gold);">${esc(state.joinURL)}</div>
                  </div>
                  <div style="text-align:center;">
                    <div class="qr-box"><img ${window.perilImgSrcAttr('/qr.png')} alt="Join QR"></div>
                    <div style="margin-top:14px;font-size:24px;font-weight:900;letter-spacing:4px;color:var(--gold);">SCAN TO JOIN</div>
                  </div>
                </div>
              `;
            } else if (state.phase === 'roundIntro') {
              const sp = state.introSpotlightPlayerId ? (state.players || []).find(p => p.id === state.introSpotlightPlayerId) : null;
              const cat = state.categories[state.roundIntroCategoryIndex];
              if (sp) {
                const spIdx = (state.players || []).findIndex(p => p.id === sp.id);
                const slot = (state.players.length > 1 && spIdx >= 0) ? `CONTESTANT ${spIdx + 1} OF ${state.players.length}` : 'MEET TONIGHT\'S CONTESTANT';
                const accent = sp.colorHex || '#FFD651';
                stage.innerHTML = `
                  <div class="clue-stage" style="border:3px solid ${esc(accent)};box-shadow:0 0 36px ${esc(accent)}55;">
                    <div class="clue-meta">${slot}</div>
                    <div class="clue-prompt" style="font-family:inherit;font-weight:900;color:#FFFFFF;font-size:68px;">${esc(sp.name.toUpperCase())}</div>
                    ${sp.occupation ? `<div style="margin-top:18px;font-size:34px;font-style:italic;color:var(--gold);font-family:Georgia,serif;">${esc(sp.occupation)}</div>` : ''}
                    ${sp.signatureDataURL ? `<img class="spotlight-sig" src="${esc(sp.signatureDataURL)}" alt="" style="filter:drop-shadow(0 0 10px ${esc(accent)});">` : ''}
                  </div>
                `;
              } else {
                stage.innerHTML = `
                  <div class="clue-stage">
                    <div class="clue-meta">${state.round === 'double' ? 'DOUBLE PERIL CATEGORIES' : 'PERIL CATEGORIES'}</div>
                    <div class="clue-prompt" style="font-family:inherit;font-weight:900;color:${cat ? '#FFFFFF' : 'var(--gold)'};">
                      ${esc(cat ? cat.title : (state.round === 'double' ? 'DOUBLE PERIL!' : 'THIS IS PERIL!'))}
                    </div>
                  </div>
                `;
              }
            } else if (state.phase === 'board') {
              const cats = state.categories || [];
              let html = '<div class="board-grid">';
              for (const c of cats) html += `<div class="cat-cell">${esc(c.title)}</div>`;
              for (let row = 0; row < 5; row++) {
                for (let col = 0; col < cats.length; col++) {
                  const q = cats[col].clues[row];
                  const isHi = state.highlightedCategoryIndex === col && state.highlightedClueIndex === row;
                  html += `<div class="clue-cell ${q.isUsed ? 'used' : ''} ${isHi ? 'highlighted' : ''}">${q.isUsed ? '' : '$' + q.value}</div>`;
                }
              }
              html += '</div>';
              stage.innerHTML = html;
            } else if (state.phase === 'dailyDoubleIntro' || state.phase === 'dailyDoubleWager') {
              const ac = state.activeClue || {};
              const ddPlayer = state.players.find(p => p.id === ac.dailyDoublePlayerId);
              const ddKey = `dd-${ac.categoryIndex ?? 0}-${ac.clueIndex ?? 0}-${ac.value ?? 0}`;
              const fxClass = (ddKey !== lastClueRevealKey) ? ` clue-fx-${ac.transitionStyle || 'daily_double_blast'}` : '';
              lastClueRevealKey = ddKey;
              stage.innerHTML = `
                <div class="clue-stage${fxClass}" style="${tileAnchorStyle(ac)}background:radial-gradient(circle,#1C2BFF 0%,#060A7A 80%);">
                  <div style="font-size:78px;font-weight:900;color:var(--gold);letter-spacing:4px;text-shadow:0 6px 28px rgba(0,0,0,0.8);">DAILY DOUBLE!</div>
                  <div style="font-size:34px;font-weight:800;margin-top:16px;">${esc(ac.categoryTitle)}</div>
                  <div style="font-size:24px;margin-top:20px;color:#DCE4FF;">${esc(ddPlayer ? ddPlayer.name : '')} — Speak or lock in your wager (up to ${money(state.maxDailyDoubleWager || 1000)})</div>
                </div>
              `;
            } else if (state.phase === 'finalCategoryWager' || state.phase === 'finalClueAnswering' || state.phase === 'finalReveal') {
              const fs = state.finalState || {};
              let revealBlock = '';
              if (state.phase === 'finalReveal' && fs.currentRevealPlayerId) {
                const sub = (fs.revealedSubmissions || []).find(s => s.playerId === fs.currentRevealPlayerId);
                const p = state.players.find(x => x.id === fs.currentRevealPlayerId);
                const isRight = sub && sub.judgeResult && (sub.judgeResult.verdict === 'correct' || sub.judgeResult.verdict === 'phrasing_warning');
                if (sub && p) {
                  const wagerRevealed = !!sub.isWagerRevealed && sub.wager != null;
                  const wAmt = sub.wager || 0;
                  const deltaLabel = wAmt === 0 ? '$0' : `${isRight ? '+' : '-'}${money(wAmt)}`;
                  const wagerRow = wagerRevealed
                    ? `<div style="display:flex;gap:24px;justify-content:center;align-items:center;margin-top:8px;"><span style="font-size:28px;font-weight:900;color:${wAmt === 0 ? 'var(--gold)' : (isRight ? '#8CFFC8' : '#FFB3BA')};">${deltaLabel}</span><span style="font-size:28px;font-weight:800;color:var(--gold);">Total: ${money(p.score)}</span></div>`
                    : `<div style="font-size:24px;font-weight:900;letter-spacing:0.14em;color:var(--gold);margin-top:10px;opacity:0.9;">WAGER: • • • •</div>`;
                  revealBlock = `
                    <div class="final-card" style="border-color:${isRight ? 'var(--green)' : 'var(--red)'};">
                      <div style="display:flex;gap:12px;justify-content:center;align-items:center;">
                        <span style="font-size:34px;font-weight:900;">${esc(p.name)}</span>
                        <span style="font-size:15px;font-weight:900;letter-spacing:0.1em;padding:4px 12px;border-radius:999px;background:${isRight ? 'var(--green)' : 'var(--red)'};color:#fff;">${isRight ? 'CORRECT' : 'INCORRECT'}</span>
                      </div>
                      <div style="font-family:Georgia,serif;font-size:32px;margin:10px 0;color:${isRight ? '#8CFFC8' : '#FFB3BA'};">"${esc(sub.responseText || '(No response)')}"</div>
                      ${wagerRow}
                    </div>
                  `;
                }
              }
              const revealHeader = fs.revealedAnswer
                ? `<div class="answer-reveal">Correct Response: What is ${esc(fs.revealedAnswer)}?</div>`
                : `<div class="clue-prompt" style="font-size:clamp(22px,2.4vw,34px);opacity:0.9;">${esc(fs.prompt || 'PENS DOWN — REVEALING RESPONSES...')}</div>`;
              const clueKey = `clue-${ac.categoryIndex ?? 0}-${ac.clueIndex ?? 0}-${ac.value ?? 0}`;
              const fromDD = lastClueRevealKey.startsWith('dd-');
              const styleName = fromDD ? 'flip_3d_horizontal' : (ac.transitionStyle || 'tile_zoom');
              const fxClass = (clueKey !== lastClueRevealKey) ? ` clue-fx-${styleName}` : '';
              lastClueRevealKey = clueKey;
              stage.innerHTML = `
                <div class="clue-stage${fxClass}" style="${fromDD ? '--tile-x:50%;--tile-y:50%;' : tileAnchorStyle(ac)}">
                  <div class="clue-meta">FINAL PERIL — ${esc(fs.category)}</div>
                  ${state.phase === 'finalReveal'
                    ? `${revealHeader}${revealBlock}`
                    : `<div class="clue-prompt">${esc(fs.prompt || (state.finalWagersWaitingForReviews ? 'WAGERS OPEN AFTER REVIEW' : 'LOCK IN YOUR WAGERS ON YOUR PHONES'))}</div>`}
                </div>
              `;
            } else if (state.phase === 'gameOver') {
              const sorted = [...state.players].sort((a, b) => tCum(b) - tCum(a));
              const champ = sorted[0];
              const champScore = champ ? tCum(champ) : 0;
              const metaTitle = state.resultsAreProvisional ? 'SCORES UNDER REVIEW' : t
                ? (t.isComplete ? `CHAMPION OF CHAMPIONS • ${t.totalGames}-GAME TOTAL` : `GAME ${t.currentGameNumber} OF ${t.totalGames} COMPLETE • TOURNAMENT LEADER`)
                : "TONIGHT'S PERIL CHAMPION";
              const standingsHTML = t
                ? `<div style="display:flex;gap:18px;margin-top:24px;flex-wrap:wrap;justify-content:center;">${sorted.map((p, idx) => {
                    const gs = ((t.gameScoresByPlayerId && t.gameScoresByPlayerId[p.id]) || []).map((s, i) => `G${i + 1}: ${money(s)}`).join(' • ');
                    return `<div style="background:rgba(0,0,0,0.45);border:2px solid ${esc(p.colorHex || '#FFD651')};border-radius:14px;padding:12px 20px;min-width:190px;"><div style="font-size:20px;font-weight:900;">#${idx + 1} ${esc(p.name)}</div><div style="font-size:26px;font-weight:900;color:var(--gold);margin:4px 0;">${money(tCum(p))}</div><div style="font-size:13px;opacity:0.85;">${esc(gs)}</div></div>`;
                  }).join('')}</div>`
                : '';
              const clueKey = `clue-${ac.categoryIndex ?? 0}-${ac.clueIndex ?? 0}-${ac.value ?? 0}`;
              const fromDD = lastClueRevealKey.startsWith('dd-');
              const styleName = fromDD ? 'flip_3d_horizontal' : (ac.transitionStyle || 'tile_zoom');
              const fxClass = (clueKey !== lastClueRevealKey) ? ` clue-fx-${styleName}` : '';
              lastClueRevealKey = clueKey;
              stage.innerHTML = `
                <div class="clue-stage${fxClass}" style="${fromDD ? '--tile-x:50%;--tile-y:50%;' : tileAnchorStyle(ac)}">
                  <div class="clue-meta">${esc(metaTitle)}</div>
                  <div style="font-size:74px;font-weight:900;color:var(--gold);">${esc(champ && !state.resultsAreProvisional ? champ.name : 'Game Over')}</div>
                  <div style="font-size:48px;font-weight:900;margin-top:14px;">${champ ? money(champScore) : ''}</div>
                  ${standingsHTML}
                </div>
              `;
            } else {
              const ac = state.activeClue || {};
              const bp = (state.players || []).find(p => p.id === ac.activeBuzzerPlayerId);
              const verdictClass = state.phase === 'playerAnswering'
                ? 'verdict-live'
                : (ac.verdict === 'correct' || ac.verdict === 'phrasing_warning' ? 'verdict-correct' : ac.verdict === 'incorrect' ? 'verdict-wrong' : '');
              const answeringBadge = (state.phase === 'playerAnswering' && bp)
                ? (ac.micReady === false
                  ? `<div style="margin-top:20px;display:inline-flex;align-items:center;gap:12px;background:rgba(0,0,0,0.55);border:2.5px solid var(--gold);border-radius:999px;padding:10px 26px;font-size:22px;font-weight:900;color:var(--gold);box-shadow:0 0 24px rgba(255,204,0,0.4);"><span>🔔 ${esc(bp.name.toUpperCase())} BUZZED IN!</span></div>`
                  : `<div style="margin-top:20px;display:inline-flex;align-items:center;gap:12px;background:rgba(0,0,0,0.55);border:2.5px solid rgba(255,255,255,0.6);border-radius:999px;padding:10px 26px;font-size:24px;font-weight:900;"><span>${esc(bp.name.toUpperCase())} IS ANSWERING</span><span id="tvMicMeter" class="tv-mic-meter" aria-hidden="true"><i></i><i></i><i></i><i></i><i></i></span></div>`)
                : (state.phase === 'judging'
                  ? `<div style="margin-top:20px;display:inline-flex;align-items:center;gap:12px;background:rgba(0,0,0,0.58);border:2.5px solid var(--gold);border-radius:999px;padding:10px 26px;font-size:22px;font-weight:900;color:var(--gold);box-shadow:0 0 24px rgba(255,204,0,0.4);"><span class="tv-spin"></span><span>JUDGING ${esc(bp ? bp.name.toUpperCase() + "'S RESPONSE" : 'RESPONSE')}...</span></div>`
                  : '');
              const isPhoto = ac.mediaKind === 'photo' && ac.mediaURL;
              const audioBadge = ac.mediaKind === 'audio'
                ? `<div style="margin-bottom:18px;padding:10px 26px;border-radius:999px;background:rgba(0,0,0,0.5);border:2px solid ${ac.isPlayingClueAudio ? 'var(--green)' : 'var(--gold)'};color:${ac.isPlayingClueAudio ? '#8CFFC8' : 'var(--gold)'};font-size:20px;font-weight:900;letter-spacing:2px;">🎵 ${ac.isPlayingClueAudio ? 'PLAYING MUSICAL CLUE...' : 'LISTEN TO THIS'}</div>`
                : '';
              const mainClueBody = isPhoto
                ? `<div style="display:flex;align-items:center;justify-content:center;gap:36px;width:100%;max-width:1540px;margin:10px 0;">
                     <img ${window.perilImgSrcAttr(ac.mediaURL)} alt="Clue" style="flex:0 1 auto;max-width:40vw;max-height:40vh;border-radius:14px;border:3.5px solid var(--gold);box-shadow:0 12px 30px rgba(0,0,0,0.75);object-fit:contain;background:rgba(0,0,0,0.3);">
                     <div style="flex:1;display:flex;flex-direction:column;align-items:center;gap:14px;max-width:48vw;">
                       <div style="padding:6px 18px;border-radius:999px;background:rgba(0,0,0,0.48);border:1.5px solid var(--gold);color:var(--gold);font-size:17px;font-weight:900;letter-spacing:2px;">📺 LOOK AT THE MONITOR</div>
                       <div class="clue-prompt" style="font-size:clamp(24px,2.7vw,38px);">${esc(ac.prompt)}</div>
                     </div>
                   </div>`
                : `${audioBadge}<div class="clue-prompt">${esc(ac.prompt)}</div>`;
              const clueKey = `clue-${ac.categoryIndex ?? 0}-${ac.clueIndex ?? 0}-${ac.value ?? 0}`;
              const fromDD = lastClueRevealKey.startsWith('dd-');
              const styleName = fromDD ? 'flip_3d_horizontal' : (ac.transitionStyle || 'tile_zoom');
              const fxClass = (clueKey !== lastClueRevealKey) ? ` clue-fx-${styleName}` : '';
              lastClueRevealKey = clueKey;
              stage.innerHTML = `
                <div class="clue-stage${fxClass}" style="${fromDD ? '--tile-x:50%;--tile-y:50%;' : tileAnchorStyle(ac)}">
                  <div class="clue-meta">${esc(ac.categoryTitle)} — ${money(ac.effectiveWager || 0)}</div>
                  ${mainClueBody}
                  ${answeringBadge}
                  ${state.phase !== 'playerAnswering' && ac.liveTranscript ? `<div class="transcript-pill ${verdictClass}">"${esc(ac.liveTranscript)}"</div>` : ''}
                  ${ac.revealedAnswer ? `<div class="answer-reveal">What is ${esc(ac.revealedAnswer)}?</div>` : ''}
                </div>
              `;
            }

            const podiums = document.getElementById('podiums');
            window.perilHydrateAssets(stage);
            const ac = state.activeClue || {};
            podiums.style.setProperty('--podium-columns', Math.max(1, Math.min(4, state.players.length)));
            const activeBuzz = ac.activeBuzzerPlayerId;
            const showDelta = (state.phase === 'clueResult' || state.phase === 'reboundPause') && ac.lastAnsweredPlayerId && ac.lastAwardedDelta;
            podiums.innerHTML = (state.players || []).map(p => {
              const streak = state.streakByPlayerId?.[p.id] || 0;
              const disconnected = p.isConnected === false && !p.isAI;
              const isSel = state.selectingPlayerId === p.id && state.phase === 'board' && !disconnected;
              const isBuzz = activeBuzz === p.id && (state.phase === 'playerAnswering' || state.phase === 'judging');
              const deltaHTML = (showDelta && ac.lastAnsweredPlayerId === p.id)
                ? `<div class="delta-badge ${ac.lastAwardedDelta >= 0 ? 'delta-pos' : 'delta-neg'}">${ac.lastAwardedDelta >= 0 ? '+' : ''}${money(ac.lastAwardedDelta)}</div>`
                : '';
              const pColor = esc(p.colorHex || '#F5B700');
              const podStyle = isBuzz
                ? `border:2px solid #fff;border-top:5px solid ${pColor};background:#1A2B53;`
                : (isSel
                    ? `border-top:8px solid ${pColor};border-color:var(--gold);background:linear-gradient(180deg, ${pColor}52 0%, #0D1992 42%, #060B4E 100%);box-shadow:0 0 22px ${pColor}77;`
                    : `border-top:8px solid ${pColor};border-color:${pColor};background:linear-gradient(180deg, ${pColor}44 0%, #0D1992 42%, #060B4E 100%);box-shadow:0 0 18px ${pColor}66;`);
              return `
                <div class="podium ${isSel ? 'selector' : ''} ${isBuzz ? 'buzzed' : ''}" style="${podStyle}">
                  ${deltaHTML}
                  <div class="podium-score ${p.score < 0 ? 'neg' : ''}" style="border:1.5px solid ${pColor}88;">${money(p.score)}</div>
                  ${t ? `<div style="font-size:12px;font-weight:900;color:var(--gold);letter-spacing:0.6px;">TOTAL ${money(tCum(p))}</div>` : ''}
                  ${p.signatureDataURL ? `<img class="podium-sig" src="${esc(p.signatureDataURL)}" alt="">` : ''}
                  <div class="podium-name"><span style="display:inline-block;width:10px;height:10px;border-radius:50%;background:${pColor};box-shadow:0 0 8px ${pColor};margin-right:7px;vertical-align:middle;"></span>${esc(p.name)}${isSel ? ' 🎙️' : ''}</div>
                  ${streak >= 3 ? `<div class="tv-streak">${streak} in a row</div>` : ''}
                  ${disconnected ? '<div class="podium-status">Disconnected</div>'
                    : isBuzz ? '<div class="podium-status">● ● ● &nbsp; Buzz won</div>'
                    : isSel ? '<div class="podium-status">Picks next</div>'
                    : state.readyRoom && !p.isAI ? `<div class="podium-status">${state.readyRoom.readyPlayerIds.includes(p.id) ? 'Ready' : 'Getting ready'}</div>` : ''}
                </div>
              `;
            }).join('');
          }

          connect();
        })();
        </script>
        </body>
        </html>
        """#
        return injectHostedTransport(html)
    }

    // MARK: - Couch Phone Host Remote (/host)

    public static func hostRemoteHTML() -> String {
        let html = #"""
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="apple-mobile-web-app-capable" content="yes">
        <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
        <link rel="icon" type="image/png" href="/icon.png">
        <link rel="apple-touch-icon" href="/icon.png">
        <title>PERIL! — Host Remote</title>
        <style>
          :root {
            --bg-top: #101B35;
            --bg-bot: #18274A;
            --card: rgba(8, 16, 84, 0.90);
            --gold: #FFD651;
            --gold-bright: #FFE76B;
            --green: #16D67D;
            --red: #FF4757;
            --cyan: #00D2FF;
            --text: #FFFFFF;
            --muted: #B6C5F8;
          }
          * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
          html, body {
            margin: 0; padding: 0; min-height: 100%;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Segoe UI", Roboto, sans-serif;
            background: radial-gradient(circle at top center, #1322A6 0%, var(--bg-top) 75%);
            color: var(--text);
          }
          .app {
            max-width: 520px; margin: 0 auto; min-height: 100dvh;
            padding: max(12px, env(safe-area-inset-top)) max(14px, env(safe-area-inset-right)) max(24px, env(safe-area-inset-bottom)) max(14px, env(safe-area-inset-left));
            display: flex; flex-direction: column; gap: 12px;
          }
          #content {
            display: flex; flex-direction: column; gap: 12px;
          }
          .host-desk-grid {
            display: flex; flex-direction: column; gap: 12px;
          }
          .host-col {
            display: flex; flex-direction: column; gap: 12px;
          }
          .mini-board-grid {
            display: grid; grid-template-columns: 1fr; gap: 8px;
          }
          .hdr {
            background: linear-gradient(180deg, #132294 0%, #070E4F 100%);
            border: 2px solid rgba(255, 204, 0, 0.55);
            border-radius: 16px; padding: 12px 14px;
            display: flex; align-items: center; justify-content: space-between; gap: 10px;
            box-shadow: 0 10px 26px rgba(0,0,0,0.5);
          }
          .brand { font-weight: 900; letter-spacing: 2px; font-size: 16px; color: var(--gold); }
          .pill {
            font-size: 11px; font-weight: 900; letter-spacing: 0.8px; text-transform: uppercase;
            padding: 4px 10px; border-radius: 999px;
            background: rgba(255,255,255,0.12); color: #FFE885;
            border: 1px solid rgba(255,204,0,0.4);
          }
          .card {
            background: var(--card); border: 1.5px solid rgba(255,255,255,0.16);
            border-radius: 16px; padding: 14px;
            box-shadow: 0 10px 24px rgba(0,0,0,0.42);
          }
          .sec-title {
            font-size: 11px; font-weight: 900; letter-spacing: 1.3px;
            text-transform: uppercase; color: var(--gold); margin-bottom: 10px;
          }
          .btn {
            width: 100%; border: none; border-radius: 13px; padding: 14px 14px;
            font-size: 15px; font-weight: 900; cursor: pointer;
            display: inline-flex; align-items: center; justify-content: center; gap: 8px;
            transition: transform 0.08s ease, opacity 0.15s ease;
          }
          .btn:active { transform: scale(0.97); }
          .btn:disabled { opacity: 0.42; cursor: default; }
          .btn-gold { background: linear-gradient(180deg, #FFE055 0%, #E6A400 100%); color: #06093A; box-shadow: 0 6px 18px rgba(255,204,0,0.32); }
          .btn-green { background: linear-gradient(180deg, #25E58C 0%, #0EAE62 100%); color: #032615; }
          .btn-red { background: linear-gradient(180deg, #FF6673 0%, #C72336 100%); color: #FFFFFF; }
          .btn-glass { background: rgba(255,255,255,0.10); color: #FFFFFF; border: 1.5px solid rgba(255,255,255,0.22); }
          .btn-sm { padding: 10px 10px; font-size: 13px; border-radius: 10px; }
          .grid2 { display: grid; grid-template-columns: 1fr 1fr; gap: 9px; }
          .grid3 { display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; }
          .speed-row { display: grid; grid-template-columns: repeat(5, 1fr); gap: 6px; }
          .speed-btn {
            background: rgba(255,255,255,0.09); border: 1.5px solid rgba(255,255,255,0.18);
            color: #DCE6FF; font-weight: 900; font-size: 13px; padding: 9px 4px;
            border-radius: 10px; cursor: pointer;
          }
          .speed-btn.active { background: var(--gold); color: #06093A; border-color: #FFF; }
          .banner {
            background: rgba(0,0,0,0.34); border: 1px solid rgba(255,204,0,0.32);
            border-radius: 12px; padding: 10px 12px; font-size: 13px; font-weight: 700;
            color: #FFF2B2; text-align: center; line-height: 1.35;
          }
          .secret-box {
            margin-top: 10px; background: rgba(22, 214, 125, 0.14);
            border: 1.5px solid rgba(22, 214, 125, 0.7);
            border-radius: 12px; padding: 11px 12px;
            font-size: 15px; font-weight: 900; color: #8CFFC8; text-align: center;
          }
          .p-row {
            display: flex; align-items: center; gap: 8px; padding: 9px 10px;
            border-radius: 12px; background: rgba(0,0,0,0.28);
            border: 1.5px solid rgba(255,255,255,0.14); margin-bottom: 8px;
          }
          .p-dot { width: 10px; height: 10px; border-radius: 50%; flex-shrink: 0; }
          .p-info { flex: 1; min-width: 0; }
          .p-name { font-size: 14px; font-weight: 900; }
          .p-score { font-size: 13px; font-weight: 800; color: var(--gold); font-variant-numeric: tabular-nums; }
          .p-btns { display: flex; gap: 5px; }
          .mini-btn {
            border: 1px solid rgba(255,255,255,0.22); background: rgba(255,255,255,0.10);
            color: #FFF; font-weight: 800; font-size: 12px; padding: 6px 8px;
            border-radius: 8px; cursor: pointer;
          }
          .mini-btn.active { background: rgba(255,204,0,0.26); border-color: var(--gold); color: var(--gold); }
          .cat-block { margin-bottom: 8px; }
          .cat-name { font-size: 11px; font-weight: 900; color: var(--gold); margin-bottom: 4px; text-transform: uppercase; }
          .val-row { display: grid; grid-template-columns: repeat(5, 1fr); gap: 5px; }
          .val-btn {
            background: linear-gradient(180deg, #1020D4 0%, #070E8C 100%);
            border: 1.5px solid rgba(255,204,0,0.45); color: var(--gold);
            font-weight: 900; font-size: 12px; padding: 9px 2px; border-radius: 8px; cursor: pointer;
          }
          .val-btn:disabled { opacity: 0.22; border-color: transparent; }
          input[type="text"] {
            width: 100%; padding: 14px; border-radius: 12px;
            border: 1.5px solid rgba(255,255,255,0.25); background: rgba(4,7,46,0.9);
            color: #FFF; font-size: 20px; font-weight: 900; letter-spacing: 5px;
            text-transform: uppercase; text-align: center; outline: none;
          }
          .subtle { color: var(--muted); font-size: 12px; line-height: 1.35; }
          .prompt-input {
            width: 100%; padding: 11px 12px !important; border-radius: 10px !important;
            border: 1.5px solid rgba(255,255,255,0.22) !important; background: rgba(4,7,46,0.88) !important;
            color: #FFF !important; font-size: 14px !important; font-weight: 600 !important;
            letter-spacing: 0 !important; text-transform: none !important; text-align: left !important;
          }
          .pill-row { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 8px; }
          .opt-pill {
            background: rgba(255,255,255,0.09); border: 1.5px solid rgba(255,255,255,0.18);
            color: #DCE6FF; font-weight: 800; font-size: 12px; padding: 6px 10px;
            border-radius: 999px; cursor: pointer;
          }
          .opt-pill.active { background: rgba(255,204,0,0.22); border-color: var(--gold); color: var(--gold-bright); }
          .meter-bar { width: 100%; height: 9px; border-radius: 999px; background: rgba(255,255,255,0.14); overflow: hidden; margin-top: 8px; }
          .meter-fill { height: 100%; width: 4%; background: linear-gradient(90deg, #16D67D, #FFD651, #FF4757); transition: width 0.06s linear; }
          .board-item {
            display: flex; align-items: center; justify-content: space-between; gap: 8px;
            padding: 9px 11px; border-radius: 10px; margin-bottom: 6px;
            background: rgba(0,0,0,0.28); border: 1.5px solid rgba(255,255,255,0.14);
            cursor: pointer; text-align: left; width: 100%; color: #FFF;
          }
          .board-item.selected { border-color: var(--gold); background: rgba(255,204,0,0.14); }
          .gen-box {
            margin-top: 10px; padding: 10px 12px; border-radius: 12px;
            background: rgba(22, 214, 125, 0.12); border: 1.5px solid rgba(22, 214, 125, 0.5);
            font-size: 13px; font-weight: 700; color: #D9FFEC; line-height: 1.35;
          }
          .gen-box.err {
            background: rgba(255, 71, 87, 0.15); border-color: rgba(255, 71, 87, 0.65); color: #FFD0D6;
          }

          /* iPad Producer Desk Layout (760px+) */
          @media (min-width: 760px) {
            .app {
              max-width: 1020px;
              padding: max(18px, env(safe-area-inset-top)) max(24px, env(safe-area-inset-right)) max(28px, env(safe-area-inset-bottom)) max(24px, env(safe-area-inset-left));
              gap: 14px;
            }
            .hdr { padding: 14px 20px; border-radius: 18px; }
            .brand { font-size: 20px; }
            .card { padding: 18px; border-radius: 18px; }
            .host-desk-grid {
              display: grid;
              grid-template-columns: minmax(0, 1.15fr) minmax(0, 0.85fr);
              gap: 14px;
              align-items: start;
            }
            .mini-board-grid {
              grid-template-columns: repeat(2, minmax(0, 1fr));
              gap: 12px;
            }
            .val-btn { padding: 12px 4px; font-size: 14px; }
          }
          @media (min-width: 1000px) {
            .mini-board-grid {
              grid-template-columns: repeat(3, minmax(0, 1fr));
            }
          }

          [hidden] { display: none !important; }
          .remote-tabs { display: grid; grid-template-columns: repeat(4, 1fr); gap: 6px; margin-bottom: 10px; }
          .remote-tabs .btn { font-size: .93rem; min-height: 44px; padding: 6px 3px; }
          .remote-tabs [aria-pressed="true"] { background: #FFD651; color: #101B35; font-weight: 850; }
          .host-desk-grid { display: block; }
          .host-col input[type=number] { min-width: 0; width: 100%; padding: 8px; font-size: 1rem; }
          .host-desk-grid .btn { min-height: 44px; }

          :root { color-scheme: dark; --stage: #101b35; --stage-panel: #192a52; --stage-blue: #2147dd; }
          html, body { color: white; background: var(--stage); }
          .hdr { background: var(--stage-panel); border: 1px solid #576d9e; border-bottom: 3px solid #ffd651;
            border-radius: 9px; box-shadow: none; }
          .brand { font-size: 23px; letter-spacing: -.04em; }
          #content .card { background: var(--stage-panel); border: 1px solid #576d9e; box-shadow: none; border-radius: 10px; }
          #content .sec-title { color: #ffd651; font-size: 1.25rem; text-transform: none; letter-spacing: -.02em; }
          #content .subtle, #content label { color: #cad7f4; font-size: .94rem; }
          #content .btn-glass, #content .mini-btn, #content .speed-btn, #content .board-item {
            background: var(--stage); color: white; border: 1px solid #7286b1; box-shadow: none;
          }
          #content .btn-gold, #content .speed-btn.active, #content .remote-tabs [aria-pressed="true"] {
            background: #ffd651; color: var(--stage); border: 0; box-shadow: none;
          }
          #content .btn-green { background: #c7efdd; color: #073d2c; }
          #content .btn-red { background: #f8cad2; color: #6f1731; }
          #content .secret-box { background: var(--stage); color: white; border-color: #7188b9; }
          #content .banner { background: var(--stage-blue); color: white; border-color: #7188b9; }
          #content .p-row { background: var(--stage); border-color: #576d9e; }
          #content .p-score, #content .cat-name { color: #ffd651; }
          #content .board-item.selected { background: var(--stage-blue); color: white; border-color: #7a98ff; }
          #content .card input, #content .card textarea, #content .card select {
            background: var(--stage) !important; color: white !important; border-color: #7286b1 !important; font-size: 1rem;
          }
          #content .speed-btn, #content .mini-btn { min-height: 44px; }
          #content :focus-visible { outline: 3px solid white; outline-offset: 2px; }
        </style>
        </head>
        <body>
        <div class="app">
          <div class="hdr">
            <div>
              <div class="brand">PERIL! HOST REMOTE</div>
              <div class="subtle" id="subHdr">Connecting...</div>
            </div>
            <div class="pill" id="phasePill">SYNC</div>
          </div>
          <div id="content"></div>
        </div>

        <script>
        (() => {
          const qs = new URLSearchParams(location.search);
          let hostToken = (qs.get('token') || localStorage.getItem('peril_host_token') || '').trim();
          let ws = null;
          let state = null;
          let authed = false;
          let lastError = null;
          let peekedAnswer = null;
          let remoteTab = 'Game';
          const remoteTabs = ['Game', 'Players', 'Boards', 'TV & sound'];
          let answerPeekRequest = null;
          let lastClueKey = '';
          let showMiniBoard = false;
          let showCreditPicker = false;
          let showBoardStudioInGame = false;
          let confirmEndGame = false;
          let tvWindowOpen = false;
          let tvDisplays = [];
          let audioOutputs = [];
          let boardsList = [];
          let selectedBoardId = null;
          let hasConfiguredLLM = true;
          let boardGenRunning = false;
          let boardGenStatus = null;
          let boardGenTranscript = null;
          let boardGenModelWarning = null;
          let boardGenError = null;
          let availableAIModels = [];
          let selectedAIModelKey = '';
          let hostPromptDraft = '';
          let hostGenMode = 'hybrid_curated';
          let hostGenSeries = 1;
          let hostGenDiff = 'Classic';

          // Host Remote Microphone Recorder (16kHz Mono PCM WAV)
          let hostMicAvailable = !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia);
          let hostMicStream = null;
          let hostAudioCtx = null;
          let hostScriptNode = null;
          let hostSourceNode = null;
          let hostSilentGain = null;
          let hostChunks = [];
          let hostRecording = false;
          let hostRecStartedAt = 0;
          let hostHeardSpeech = false;
          let hostSpeechFrames = 0;
          let hostLastSpeechAt = 0;
          let hostAmbientFloor = 0.008;

          async function ensureHostMic() {
            if (!hostMicAvailable) throw new Error('Open this Host Remote over HTTPS to use the microphone.');
            if (!hostMicStream) {
              hostMicStream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true } });
            }
            const AC = window.AudioContext || window.webkitAudioContext;
            if (!hostAudioCtx) hostAudioCtx = new AC();
            if (hostAudioCtx.state === 'suspended') await hostAudioCtx.resume();
          }

          function encodeHostWAVBase64(chunks, inputRate, targetRate) {
            let totalLen = 0;
            for (const c of chunks) totalLen += c.length;
            const merged = new Float32Array(totalLen);
            let offset = 0;
            for (const c of chunks) { merged.set(c, offset); offset += c.length; }
            const pad = Math.floor(inputRate * 0.25);
            let sIdx = 0, eIdx = merged.length - 1;
            while (sIdx < merged.length && Math.abs(merged[sIdx]) < 0.005) sIdx++;
            while (eIdx > sIdx && Math.abs(merged[eIdx]) < 0.005) eIdx--;
            const trimmed = merged.subarray(sIdx < eIdx ? Math.max(0, sIdx - pad) : 0, sIdx < eIdx ? Math.min(merged.length, eIdx + pad) : merged.length);
            let peak = 0;
            for (let i = 0; i < trimmed.length; i++) { const a = Math.abs(trimmed[i]); if (a > peak) peak = a; }
            const gain = (peak > 0.015 && peak < 0.45) ? Math.min(3.5, 0.78 / peak) : 1.0;
            const ratio = inputRate / targetRate;
            const outLen = Math.max(1, Math.floor(trimmed.length / ratio));
            const pcm = new Int16Array(outLen);
            for (let i = 0; i < outLen; i++) {
              const ws = Math.floor(i * ratio), we = Math.min(trimmed.length, Math.max(ws + 1, Math.floor((i + 1) * ratio)));
              let acc = 0; for (let j = ws; j < we; j++) acc += trimmed[j];
              const s = Math.max(-1, Math.min(1, (acc / (we - ws)) * gain));
              pcm[i] = s < 0 ? s * 0x8000 : s * 0x7FFF;
            }
            const buf = new ArrayBuffer(44 + pcm.length * 2);
            const v = new DataView(buf);
            const wstr = (o, str) => { for (let i = 0; i < str.length; i++) v.setUint8(o + i, str.charCodeAt(i)); };
            wstr(0, 'RIFF'); v.setUint32(4, 36 + pcm.length * 2, true); wstr(8, 'WAVE');
            wstr(12, 'fmt '); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
            v.setUint32(24, targetRate, true); v.setUint32(28, targetRate * 2, true);
            v.setUint16(32, 2, true); v.setUint16(34, 16, true);
            wstr(36, 'data'); v.setUint32(40, pcm.length * 2, true);
            for (let i = 0, p = 44; i < pcm.length; i++, p += 2) v.setInt16(p, pcm[i], true);
            const bytes = new Uint8Array(buf);
            let bin = '';
            for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
            return btoa(bin);
          }

          function stopHostMicNodes() {
            hostRecording = false;
            if (hostScriptNode) { try { hostScriptNode.disconnect(); } catch(_){} hostScriptNode = null; }
            if (hostSourceNode) { try { hostSourceNode.disconnect(); } catch(_){} hostSourceNode = null; }
            if (hostSilentGain) { try { hostSilentGain.disconnect(); } catch(_){} hostSilentGain = null; }
          }

          async function startHostVoicePrompt() {
            boardGenError = null;
            try {
              await ensureHostMic();
              hostChunks = [];
              hostRecording = true;
              hostRecStartedAt = Date.now();
              hostLastSpeechAt = hostRecStartedAt;
              hostHeardSpeech = false;
              hostSpeechFrames = 0;
              hostAmbientFloor = 0.008;
              let floorSamples = 0, floorAccum = 0;
              hostSourceNode = hostAudioCtx.createMediaStreamSource(hostMicStream);
              hostScriptNode = hostAudioCtx.createScriptProcessor(4096, 1, 1);
              hostSilentGain = hostAudioCtx.createGain();
              hostSilentGain.gain.value = 0;
              hostScriptNode.onaudioprocess = (ev) => {
                if (!hostRecording) return;
                const ch = ev.inputBuffer.getChannelData(0);
                hostChunks.push(new Float32Array(ch));
                let sum = 0; for (let i = 0; i < ch.length; i++) sum += ch[i] * ch[i];
                const rms = Math.sqrt(sum / ch.length);
                const mf = document.getElementById('hostMeterFill');
                if (mf) mf.style.width = Math.min(100, Math.max(4, rms * 550)).toFixed(0) + '%';
                const now = Date.now(), elapsed = now - hostRecStartedAt;
                if (floorSamples < 5) { floorAccum += rms; floorSamples++; hostAmbientFloor = Math.min(0.035, Math.max(0.005, floorAccum / floorSamples)); }
                const startT = Math.max(0.016, hostAmbientFloor * 2.5);
                const holdT = Math.max(0.011, hostAmbientFloor * 1.65);
                if (rms > startT) { hostSpeechFrames++; hostLastSpeechAt = now; if (hostSpeechFrames >= 4) hostHeardSpeech = true; }
                else if (hostHeardSpeech && rms > holdT) { hostLastSpeechAt = now; }
                else if (!hostHeardSpeech) { hostSpeechFrames = Math.max(0, hostSpeechFrames - 1); }
                if ((hostHeardSpeech && elapsed > 1400 && (now - hostLastSpeechAt) > 1800) || elapsed > 14000) {
                  finishAndSendHostVoicePrompt();
                }
              };
              hostSourceNode.connect(hostScriptNode);
              hostScriptNode.connect(hostSilentGain);
              hostSilentGain.connect(hostAudioCtx.destination);
              render();
            } catch (e) {
              stopHostMicNodes();
              boardGenError = e.message;
              render();
            }
          }

          function finishAndSendHostVoicePrompt() {
            if (!hostRecording) return;
            const chunks = hostChunks.slice();
            const rate = hostAudioCtx ? hostAudioCtx.sampleRate : 44100;
            stopHostMicNodes();
            if (!chunks.length) { render(); return; }
            const wavB64 = encodeHostWAVBase64(chunks, rate, 16000);
            boardGenRunning = true;
            boardGenError = null;
            boardGenStatus = '🎙️ Sending voice prompt to studio...';
            act('generate_board_voice', {
              audioBase64: wavB64,
              audioMimeType: 'audio/wav',
              mode: hostGenMode,
              difficulty: hostGenDiff,
              seriesCount: hostGenSeries
            });
            render();
          }

          function esc(s) { return String(s || '').replace(/[&<>"']/g, m => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[m])); }
          function money(n) { return (n < 0 ? '-$' : '$') + Math.abs(n).toLocaleString(); }

          function send(obj) {
            if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(obj));
          }
          function act(action, extra = {}) {
            if (navigator.vibrate) navigator.vibrate(20);
            send({ type: 'host_action', action, ...extra });
          }

          function connect() {
            const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
            ws = window.createPerilTransport(`${proto}//${location.host}/ws`);
            ws.onTransportChange = () => render();
            ws.onopen = () => {
              if (hostToken) send({ type: 'host_subscribe', hostToken });
              render();
            };
            ws.onmessage = (ev) => {
              try {
                const msg = JSON.parse(ev.data);
                if (msg.type === 'host_authed') {
                  authed = true;
                  lastError = null;
                  localStorage.setItem('peril_host_token', hostToken);
                }
                if (msg.type === 'error') {
                  lastError = msg.error;
                }
                if (msg.type === 'host_answer' && answerPeekRequest && msg.reqId === answerPeekRequest) {
                  peekedAnswer = msg.secretAnswer || null;
                  answerPeekRequest = null;
                }
                if (msg.type === 'host_airplay') {
                  if (typeof msg.tvWindowOpen === 'boolean') tvWindowOpen = msg.tvWindowOpen;
                  if (Array.isArray(msg.tvDisplays)) tvDisplays = msg.tvDisplays;
                  if (Array.isArray(msg.audioOutputs)) audioOutputs = msg.audioOutputs;
                }
                if (msg.type === 'host_boards') {
                  if (Array.isArray(msg.boards)) boardsList = msg.boards;
                  if (msg.selectedBoardId) selectedBoardId = msg.selectedBoardId;
                  if (typeof msg.hasConfiguredLLM === 'boolean') {
                    hasConfiguredLLM = msg.hasConfiguredLLM;
                    if (!hasConfiguredLLM && hostGenMode !== 'bank_only') hostGenMode = 'bank_only';
                  }
                  if (typeof msg.boardGenRunning === 'boolean') boardGenRunning = msg.boardGenRunning;
                  if (msg.boardGenStatus !== undefined) boardGenStatus = msg.boardGenStatus;
                  if (msg.boardGenTranscript !== undefined) boardGenTranscript = msg.boardGenTranscript;
                  boardGenModelWarning = msg.boardGenModelWarning || null;
                  boardGenError = msg.error || null;
                  if (Array.isArray(msg.availableAIModels)) availableAIModels = msg.availableAIModels;
                }
                if (msg.snapshot) {
                  const ac = msg.snapshot.activeClue;
                  const newKey = ac ? `${ac.categoryTitle}|${ac.value}|${ac.prompt}` : (msg.snapshot.finalState ? `FINAL|${msg.snapshot.finalState.category}` : '');
                  if (newKey !== lastClueKey || msg.snapshot.phase !== state?.phase ||
                      msg.snapshot.isPaused !== state?.isPaused ||
                      msg.snapshot.finalState?.currentRevealPlayerId !== state?.finalState?.currentRevealPlayerId) {
                    lastClueKey = newKey;
                    answerPeekRequest = null;
                    peekedAnswer = null;
                    showCreditPicker = false;
                  }
                  state = msg.snapshot;
                }
                render();
              } catch (e) { console.error(e); }
            };
            ws.onclose = () => {
              authed = false;
              answerPeekRequest = null;
              peekedAnswer = null;
              setTimeout(connect, 1500);
              render();
            };
          }

          window.addEventListener('blur', () => {
            answerPeekRequest = null;
            if (peekedAnswer) {
              peekedAnswer = null;
              render();
            }
          });

          function tournamentCum(p) {
            if (!state || !state.tournament) return p.score;
            const t = state.tournament;
            const prior = ((t.gameScoresByPlayerId && t.gameScoresByPlayerId[p.id]) || []).reduce((a, b) => a + b, 0);
            return t.hasRecordedCurrentGame ? prior : (prior + p.score);
          }

          function render() {
            const activeEl = document.activeElement;
            if (activeEl && activeEl.id === 'hostPromptInput') {
              hostPromptDraft = activeEl.value;
            }
            const sub = document.getElementById('subHdr');
            const pill = document.getElementById('phasePill');
            const root = document.getElementById('content');

            if (!authed) {
              sub.textContent = (!ws || ws.readyState !== WebSocket.OPEN) ? 'Connecting to studio...' : 'Private Host QR Required';
              pill.textContent = 'LOCKED';
              root.innerHTML = `
                <div class="card" style="text-align:center;">
                  <div class="sec-title">Host-Only Remote</div>
                  <p class="subtle" style="margin:0 0 12px;">Scan the private <b>Remote</b> QR code in Peril's Mac toolbar to unlock couch host controls.</p>
                  ${lastError ? `<div style="color:#FF7B89;font-size:13px;font-weight:800;margin-bottom:10px;">${esc(lastError)}</div>` : ''}
                  <input type="text" id="hostTokenInput" maxlength="24" value="${esc(hostToken)}" placeholder="HOST TOKEN" style="letter-spacing:2px;text-transform:none;font-size:16px;">
                  <div style="height:12px;"></div>
                  <button class="btn btn-gold" id="unlockBtn">Unlock Host Remote</button>
                </div>
              `;
              const inp = document.getElementById('hostTokenInput');
              const submit = () => {
                hostToken = inp.value.trim();
                if (!hostToken) return;
                send({ type: 'host_subscribe', hostToken });
              };
              document.getElementById('unlockBtn').onclick = submit;
              inp.onkeydown = (e) => { if (e.key === 'Enter') submit(); };
              return;
            }

            if (!state) {
              root.innerHTML = `<div class="card"><div class="subtle">Syncing studio state...</div></div>`;
              return;
            }

            const t = state.tournament;
            const ac = state.activeClue;
            const phase = state.phase;
            const roundLabel = state.round === 'double' ? 'DOUBLE' : state.round === 'final' ? 'FINAL' : 'SINGLE';
            const linkTag = window.PERIL_HOSTED ? (ws && ws.transportMode === 'webrtc_lan' ? ' • ⚡ Direct LAN' : ' • ☁️ Relay') : '';
            sub.textContent = state.boardTitle + (t ? ` • 🏆 G${t.currentGameNumber}/${t.totalGames}` : '') + linkTag;
            pill.textContent = `${roundLabel} • ${phase.replace(/([A-Z])/g, ' $1').toUpperCase()}`;

            const creditVal = state.lastClueValue || (ac ? ac.value : 0);
            const creditDeltas = state.lastClueAwardedDeltas || {};
            const creditPickerHTML = (showCreditPicker && state.canCreditLastClue && state.players.length > 0)
              ? `
                <div style="margin-top:8px;padding:10px;border-radius:12px;background:rgba(46,204,113,0.12);border:1px solid rgba(46,204,113,0.45);">
                  <div class="subtle" style="color:#5EEAD4;font-weight:900;margin-bottom:8px;">✓ Choose player to credit (${money(creditVal)}):</div>
                  <div style="display:flex;flex-direction:column;gap:6px;">
                    ${state.players.map(p => {
                      const prevD = Number(creditDeltas[p.id] || 0);
                      const adj = creditVal - prevD;
                      const done = prevD >= creditVal && creditVal > 0;
                      const subLbl = done
                        ? `Already credited (+${money(prevD)})`
                        : (prevD < 0 ? `+${money(adj)} • reverses ${money(prevD)}` : `+${money(adj)}`);
                      return `<button class="btn btn-green btn-sm" data-credit="${esc(p.id)}" ${done ? 'disabled' : ''}>${esc(p.name)} (${subLbl})</button>`;
                    }).join('')}
                    <button class="btn btn-glass btn-sm" id="cancelCreditPickerBtn">Cancel</button>
                  </div>
                </div>
              `
              : '';
            const creditBtnLabel = (state.players.length === 1)
              ? `✓ Credit ${esc(state.players[0].name)}`
              : '✓ Credit Correct ▾';

            // Primary contextual controls
            let heroHTML = '';
            if (phase === 'lobby') {
              const resumeBlock = state.resumableSessionSummary
                ? `
                  <div style="margin-bottom:10px;padding:10px;border-radius:12px;background:rgba(255,204,0,0.12);border:1px solid rgba(255,204,0,0.45);">
                    <div class="subtle" style="color:var(--gold);font-weight:900;margin-bottom:4px;">↩ Interrupted Game Available</div>
                    <div class="subtle" style="color:#fff;margin-bottom:8px;">${esc(state.resumableSessionSummary)}</div>
                    <div class="grid2">
                      <button class="btn btn-gold btn-sm" data-act="resume_saved_game">▶ Resume Game</button>
                      <button class="btn btn-glass btn-sm" data-act="discard_saved_game">Discard</button>
                    </div>
                  </div>
                `
                : '';
              const savedGamesList = Array.isArray(state.savedGames) ? state.savedGames : [];
              const savedGamesBlock = savedGamesList.length > 0
                ? `
                  <div style="margin-bottom:10px;padding:10px;border-radius:12px;background:rgba(0,210,255,0.10);border:1px solid rgba(0,210,255,0.40);">
                    <div class="subtle" style="color:var(--cyan);font-weight:900;margin-bottom:6px;">💾 Saved Games (${savedGamesList.length})</div>
                    <div style="display:flex;flex-direction:column;gap:8px;">
                      ${savedGamesList.map(s => `
                        <div style="padding:8px;border-radius:10px;background:rgba(0,0,0,0.28);border:1px solid rgba(255,255,255,0.10);">
                          <div style="font-size:13px;font-weight:900;color:#fff;">${esc(s.name)}</div>
                          <div class="subtle" style="margin:2px 0 6px;">${esc(s.summary)}</div>
                          <div class="grid2">
                            <button class="btn btn-green btn-sm" data-loadsave="${esc(s.id)}">▶ Load Save</button>
                            <button class="btn btn-glass btn-sm" data-delsave="${esc(s.id)}">🗑 Delete</button>
                          </div>
                        </div>
                      `).join('')}
                    </div>
                  </div>
                `
                : '';
              heroHTML = `
                ${resumeBlock}
                ${savedGamesBlock}
                ${state.readyRoom ? '' : '<button class="btn btn-gold" data-act="open_group_lobby">Start together</button>'}
                <button class="btn btn-glass" id="hostStartNow" ${state.players.length === 0 ? 'disabled' : ''}>Start now</button>
                <div style="height:8px;"></div>
                <button class="btn btn-glass btn-sm" data-act="toggle_lobby_music">🎵 Toggle Lobby Music</button>
              `;
            } else if (phase === 'roundIntro') {
              heroHTML = `<button class="btn btn-gold" data-act="skip_intro">⏭ Skip Category Intro</button>`;
            } else if (phase === 'clueReading' || phase === 'reboundPause') {
              heroHTML = `
                <button class="btn btn-green" data-act="open_buzzers">⚡ Open Buzzers Now</button>
                <div style="height:8px;"></div>
                <div class="grid2">
                  <button class="btn btn-glass btn-sm" data-act="reread_clue">🔊 Re-read Clue</button>
                  <button class="btn btn-glass btn-sm" data-act="return_to_board">📋 Return to Board</button>
                </div>
                ${state.canCreditLastClue ? `<div style="height:8px;"></div><button class="btn btn-green btn-sm" id="creditCorrectBtn">${creditBtnLabel}</button>${creditPickerHTML}` : ''}
              `;
            } else if (phase === 'buzzersOpen') {
              heroHTML = `
                <div class="grid2">
                  <button class="btn btn-glass btn-sm" data-act="reread_clue">🔊 Re-read Clue</button>
                  <button class="btn btn-glass btn-sm" data-act="return_to_board">📋 Skip / Board</button>
                </div>
                ${state.canCreditLastClue ? `<div style="height:8px;"></div><button class="btn btn-green btn-sm" id="creditCorrectBtn">${creditBtnLabel}</button>${creditPickerHTML}` : ''}
              `;
            } else if (phase === 'playerAnswering' || phase === 'judging' || phase === 'clueResult') {
              const who = state.lastCompletedPlayerName || 'Player';
              heroHTML = `
                <button class="btn btn-gold" data-act="retry_last_answer">🔄 Try Again — Reopen ${esc(who)}'s Mic</button>
                <div style="height:8px;"></div>
                <div class="grid2">
                  <button class="btn btn-green btn-sm" id="creditCorrectBtn">${creditBtnLabel}</button>
                  <button class="btn btn-red btn-sm" data-act="override_reject">✕ Rule Incorrect</button>
                </div>
                ${creditPickerHTML}
                <div style="height:8px;"></div>
                <div class="grid2">
                  <button class="btn btn-glass btn-sm" data-act="reread_clue">🔊 Re-read</button>
                  <button class="btn btn-glass btn-sm" data-act="return_to_board">📋 Board</button>
                </div>
              `;
            } else if (phase === 'board') {
              const retryStrip = (state.canRetryLastClue || state.canCreditLastClue)
                ? `
                  <div class="${state.canRetryLastClue ? 'grid2' : ''}" style="margin-bottom:8px;">
                    ${state.canRetryLastClue ? `<button class="btn btn-gold btn-sm" data-act="retry_last_answer">🔄 Try Again (${esc(state.lastCompletedPlayerName || 'Last')})</button>` : ''}
                    ${state.canCreditLastClue ? `<button class="btn btn-green btn-sm" id="creditCorrectBtn">${creditBtnLabel}</button>` : ''}
                  </div>
                  ${creditPickerHTML}
                  ${creditPickerHTML ? '<div style="height:8px;"></div>' : ''}
                `
                : '';
              heroHTML = `
                ${retryStrip}
                <button class="btn btn-glass btn-sm" id="toggleBoardBtn">${showMiniBoard ? '▲ Hide Mini-Board' : '▼ Tap to Pick a Clue on Board'}</button>
              `;
            } else if (phase === 'finalCategoryWager') {
              heroHTML = state.finalWagersWaitingForReviews
                ? '<p>Final wagers open once the ruling is settled.</p>'
                : `<button class="btn btn-gold" data-act="start_final_clue">▶ Start Final Peril Clue Now</button>`;
            } else if (phase === 'finalReveal') {
              const curSub = state.finalState && state.finalState.currentRevealPlayerId
                ? (state.finalState.revealedSubmissions || []).find(s => s.playerId === state.finalState.currentRevealPlayerId)
                : null;
              const waitingWager = !!(curSub && curSub.isRevealed && !curSub.isWagerRevealed);
              heroHTML = `<button class="btn btn-gold" data-act="reveal_next_final">${waitingWager ? '▶ Reveal Wager' : '▶ Reveal Next Contestant'}</button>`;
            } else if (phase === 'gameOver') {
              if (t && !t.isComplete && !state.resultsAreProvisional) {
                heroHTML = `
                  <button class="btn btn-gold" data-act="start_next_tournament_game">🏆 Start Game ${t.currentGameNumber + 1} of ${t.totalGames}</button>
                  <div style="height:8px;"></div>
                  <button class="btn btn-glass btn-sm" data-act="return_to_lobby">↩ Return to Lobby</button>
                `;
              } else {
                heroHTML = `<button class="btn btn-gold" data-act="return_to_lobby">↩ Return to Lobby / New Game</button>`;
              }
            }

            const reviewsHTML = (state.rulingChallenges || []).map(review => {
              const who = state.players.find(p => p.id === review.playerId)?.name || 'player';
              return `<div class="card"><h2>Review ${esc(who)}’s ruling</h2>
                <p>${esc(review.category)} · ${esc(review.prompt)}</p>
                ${review.waitingForClue ? '<p>Response details appear after this clue ends.</p>'
                  : `<p>Judge heard <b>${esc(review.heard || 'No words were transcribed.')}</b></p>`}
                ${review.correction ? `<p>Proposed correction <b>${esc(review.correction)}</b></p>` : ''}
                <p>${review.approvalCount} of ${review.voterCount} player approvals</p>
                <div class="grid2"><button class="btn btn-glass" data-review-host="credit" data-review-id="${esc(review.id)}" ${review.waitingForClue || review.stage !== 'voting' ? 'disabled' : ''}>Credit answer</button>
                <button class="btn btn-glass" data-review-host="keep" data-review-id="${esc(review.id)}">${review.stage === 'voting' ? 'Keep ruling' : 'Close review'}</button></div></div>`;
            }).join('');

            // Active clue spoiler-safe peek + musical replay
            const hasClueOrFinal = !!(ac || state.finalState || state.canRetryLastClue || state.canCreditLastClue);
            const mediaAudioBtn = (ac && ac.mediaKind === 'audio')
              ? `<button class="btn btn-glass btn-sm" data-act="replay_clue_audio" style="margin-top:8px;">🎵 Replay Musical Clue</button>`
              : '';
            const peekHTML = hasClueOrFinal
              ? `
                <button class="btn btn-glass btn-sm" id="peekBtn" style="margin-top:8px;">${peekedAnswer ? 'Hide answer details' : 'Show answer details'}</button>
                ${peekedAnswer ? `<div class="secret-box">${esc(peekedAnswer)}</div>` : ''}
                ${mediaAudioBtn}
              `
              : '';

            // Mini-board HTML (when toggled on board phase)
            const miniBoardHTML = (phase === 'board' && showMiniBoard)
              ? `<div class="card"><div class="sec-title">Tap Any Open Clue</div><div class="mini-board-grid">${(state.categories || []).map(cat => `
                  <div class="cat-block">
                    <div class="cat-name">${esc(cat.title)}</div>
                    <div class="val-row">
                      ${cat.clues.map(q => `<button class="val-btn" ${q.isUsed ? 'disabled' : ''} data-c="${cat.index}" data-q="${q.index}">${q.isUsed ? '—' : '$' + q.value}</button>`).join('')}
                    </div>
                  </div>
                `).join('')}</div></div>`
              : '';

            // Delivery speed pills
            const speeds = [0.9, 1.0, 1.1, 1.2, 1.3];
            const curSpeed = state.hostSpeechSpeed || 1.0;

            // Player podium controls
            const playersHTML = (state.players || []).map(p => {
              const isSel = state.selectingPlayerId === p.id;
              const totStr = t ? ` • Tot ${money(tournamentCum(p))}` : '';
              const speedLabels = { casual: 'RELAXED', club: 'BALANCED', champion: 'QUICK' };
              const aiModelTag = p.aiLLMModel ? p.aiLLMModel.split('/').pop() : 'AI';
              const aiSpeedTag = speedLabels[(p.aiDifficulty || 'club')] || 'BALANCED';
              const aiBadge = p.isAI
                ? `<span style="margin-left:6px;padding:1px 6px;border-radius:999px;font-size:10px;font-weight:900;background:rgba(0,210,255,0.2);color:#7CE8FF;border:1px solid rgba(0,210,255,0.45);">${esc(aiModelTag)} · ${aiSpeedTag}</span>`
                : '';
              return `
                <div class="p-row" style="border-left:5px solid ${esc(p.colorHex || '#FFD651')};">
                  <div class="p-dot" style="background:${esc(p.colorHex || '#FFD651')};"></div>
                  <div class="p-info">
                    <div class="p-name">${esc(p.name)}${aiBadge}</div>
                    <div class="p-score">${money(p.score)}${totStr}</div>
                  </div>
                  <div class="p-btns">
                    <button class="mini-btn ${isSel ? 'active' : ''}" data-ctrl="${esc(p.id)}" title="Give Board Control">🎙️</button>
                    <button class="mini-btn" data-adj="${esc(p.id)}" data-d="-200">-200</button>
                    <button class="mini-btn" data-adj="${esc(p.id)}" data-d="200">+200</button>
                    ${p.isAI ? `<button class="mini-btn" data-rmplayer="${esc(p.id)}" title="Remove AI Player">✕</button>` : ''}
                  </div>
                </div>
              `;
            }).join('') || `<div class="subtle">No players joined yet.</div>`;
            const maxP = state.maxPlayers || 6;
            const currentCount = (state.players || []).length;
            const canAddAI = currentCount < maxP && !['finalCategoryWager', 'finalClueAnswering', 'finalReveal', 'gameOver'].includes(phase);
            const aiModelSelectHTML = availableAIModels.length > 0
              ? `<select id="aiModelSelect" style="width:100%;margin-bottom:7px;padding:7px 9px;border-radius:8px;background:rgba(0,0,0,0.38);border:1.5px solid rgba(0,210,255,0.38);color:#EAF2FF;font-size:12px;font-weight:700;">
                  <option value="">Model: Auto (Rotate Configured Models)</option>
                  ${availableAIModels.map(m => {
                    const key = `${m.provider}|${m.model}`;
                    return `<option value="${esc(key)}" ${selectedAIModelKey === key ? 'selected' : ''}>${esc(m.label)}</option>`;
                  }).join('')}
                </select>`
              : '';
            const addAIHTML = `
              <div style="margin-top:10px;padding-top:10px;border-top:1px solid rgba(255,255,255,0.12);">
                <div class="subtle" style="margin-bottom:6px;">Add AI Opponents — Solo, Group, or All-AI (${currentCount}/${maxP} podiums)</div>
                ${aiModelSelectHTML}
                <div style="display:flex;flex-wrap:wrap;gap:6px;">
                  <button class="mini-btn" data-add-ai="casual" ${canAddAI ? '' : 'disabled style="opacity:0.4;"'}>+ Relaxed</button>
                  <button class="mini-btn" data-add-ai="club" ${canAddAI ? '' : 'disabled style="opacity:0.4;"'}>+ Balanced</button>
                  <button class="mini-btn" data-add-ai="champion" ${canAddAI ? '' : 'disabled style="opacity:0.4;"'}>+ Quick</button>
                  ${currentCount < 3 ? `<button class="mini-btn active" data-fill-ai="club" ${canAddAI ? '' : 'disabled style="opacity:0.4;"'}>Fill to 3</button>` : ''}
                  ${phase === 'lobby' ? `<button class="mini-btn" data-all-ai="club">All-AI (3)</button>` : ''}
                </div>
              </div>
            `;

            // Voice Board Studio & Switcher card (always visible in Lobby/GameOver, toggleable mid-game)
            const studioExpanded = remoteTab === 'Boards' || phase === 'lobby' || phase === 'gameOver' || showBoardStudioInGame || boardGenRunning || hostRecording;
            const httpsHint = (!hostMicAvailable && state.httpsJoinURL && location.protocol !== 'https:')
              ? `<div class="gen-box err" style="margin-bottom:8px;">For voice mic on mobile, open the secure Host Remote:<br><a href="${esc(state.httpsJoinURL.replace(/\/?$/, '/host?token=' + encodeURIComponent(hostToken)))}" style="color:#FFE066;font-weight:900;">Switch to HTTPS Mic Mode</a></div>`
              : '';
            const voiceStudioCardHTML = studioExpanded
              ? `
                <div class="card">
                  <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:10px;">
                    <div class="sec-title" style="margin-bottom:0;">🎙️ Voice Board Studio &amp; Switcher</div>
                    ${(phase !== 'lobby' && phase !== 'gameOver') ? `<button class="mini-btn" id="toggleStudioBtn">Hide</button>` : ''}
                  </div>
                  ${httpsHint}
                  <button class="btn ${hostRecording ? 'btn-red' : 'btn-gold'}" id="hostVoiceBoardBtn" ${boardGenRunning ? 'disabled' : ''}>
                    ${hostRecording ? '⏹️ Listening... Tap to Build Board' : (boardGenRunning ? '✨ Building Board...' : '🎙️ Speak Custom Board Prompt')}
                  </button>
                  ${hostRecording ? `<div class="meter-bar"><div class="meter-fill" id="hostMeterFill"></div></div><div class="subtle" style="text-align:center;margin-top:6px;">Say e.g. "90s sci-fi movies", "3-game winter holidays series", or "Truly random hard board"</div>` : ''}
                  <div style="display:flex;gap:6px;margin-top:10px;">
                    <input type="text" id="hostPromptInput" class="prompt-input" value="${esc(hostPromptDraft)}" placeholder="Or type a board theme (e.g. 90s Cinema)..." ${boardGenRunning ? 'disabled' : ''}>
                    <button class="btn btn-green btn-sm" id="hostTextBuildBtn" style="width:auto;padding:0 14px;" ${boardGenRunning ? 'disabled' : ''}>Build</button>
                  </div>
                  <div class="pill-row">
                    <button class="opt-pill ${hostGenMode === 'hybrid_curated' ? 'active' : ''}" data-gmode="hybrid_curated" ${!hasConfiguredLLM ? 'disabled style="opacity:0.4;"' : ''}>Hybrid</button>
                    <button class="opt-pill ${hostGenMode === 'full_ai' ? 'active' : ''}" data-gmode="full_ai" ${!hasConfiguredLLM ? 'disabled style="opacity:0.4;"' : ''}>Full AI</button>
                    <button class="opt-pill ${hostGenMode === 'bank_only' ? 'active' : ''}" data-gmode="bank_only">Offline Bank</button>
                    <button class="opt-pill ${hostGenSeries === 1 ? 'active' : ''}" data-gser="1">1 Game</button>
                    <button class="opt-pill ${hostGenSeries === 2 ? 'active' : ''}" data-gser="2">2-Game</button>
                    <button class="opt-pill ${hostGenSeries === 3 ? 'active' : ''}" data-gser="3">3-Game</button>
                    <button class="opt-pill ${hostGenDiff === 'Casual' ? 'active' : ''}" data-gdiff="Casual">Casual</button>
                    <button class="opt-pill ${hostGenDiff === 'Classic' ? 'active' : ''}" data-gdiff="Classic">Classic</button>
                    <button class="opt-pill ${hostGenDiff === 'Tournament' ? 'active' : ''}" data-gdiff="Tournament">Hard</button>
                  </div>
                  ${(boardGenModelWarning && hostGenMode !== 'bank_only') ? `
                    <div style="margin-top:8px;padding:9px 11px;border-radius:10px;background:rgba(255,159,28,0.16);border:1px solid rgba(255,159,28,0.55);font-size:12px;color:#FFE2B3;line-height:1.4;">
                      <div style="font-weight:800;margin-bottom:4px;">⚠️ Small Model Board Warning</div>
                      <div>${esc(boardGenModelWarning)}</div>
                      <button class="btn btn-glass btn-sm" style="margin-top:6px;padding:6px 10px;font-size:12px;border-color:rgba(255,159,28,0.55);color:#FFD58A;" data-gmode="bank_only">Switch to Offline Bank</button>
                    </div>
                  ` : ''}
                  <div class="grid2" style="margin-top:10px;">
                    <button class="btn btn-glass btn-sm" data-act="deal_offline_board" ${boardGenRunning ? 'disabled' : ''}>🎲 Deal Offline</button>
                    <button class="btn btn-glass btn-sm" id="hostRandomBuildBtn" ${boardGenRunning ? 'disabled' : ''}>✨ Truly Random</button>
                  </div>
                  ${boardGenTranscript ? `<div class="subtle" style="margin-top:8px;">🎙️ Heard: <b style="color:#FFF;">"${esc(boardGenTranscript)}"</b></div>` : ''}
                  ${boardGenStatus ? `<div class="gen-box">${esc(boardGenStatus)}${boardGenRunning ? ` <button class="mini-btn" data-act="cancel_board_gen" style="margin-left:8px;">Cancel</button>` : ''}</div>` : ''}
                  ${boardGenError ? `<div class="gen-box err">${esc(boardGenError)}</div>` : ''}
                  ${boardsList.length ? `
                    <div style="margin-top:12px;padding-top:10px;border-top:1px solid rgba(255,255,255,0.12);">
                      <div class="sec-title">Saved &amp; Bundled Boards</div>
                      <div style="max-height:190px;overflow-y:auto;">
                        ${boardsList.slice(0, 12).map(b => {
                          const isSel = b.id === selectedBoardId;
                          const serTag = (b.seriesTotal && b.seriesTotal > 1) ? ` • G${b.seriesIndex || 1}/${b.seriesTotal}` : '';
                          return `<button class="board-item ${isSel ? 'selected' : ''}" data-selboard="${esc(b.id)}"><div><div style="font-size:13px;font-weight:900;">${esc(b.title)}</div><div class="subtle">${esc(b.difficulty)}${esc(serTag)}</div></div><span style="color:var(--gold);font-weight:900;font-size:12px;">${isSel ? 'ACTIVE' : 'Load'}</span></button>`;
                        }).join('')}
                      </div>
                    </div>
                  ` : ''}
                </div>
              `
              : `<button class="btn btn-glass btn-sm" id="toggleStudioBtn">🎙️ Voice Board Studio &amp; Switcher</button>`;

            const pauseBtnHTML = (phase !== 'lobby' && phase !== 'gameOver')
              ? `
                <div class="grid2" style="margin-top:8px;">
                  <button class="btn ${state.isPaused ? 'btn-gold' : 'btn-glass'} btn-sm" data-act="toggle_pause">${state.isPaused ? '▶ Resume' : '⏸ Pause'}</button>
                  <button class="btn btn-glass btn-sm" data-act="save_game" style="border-color:rgba(0,210,255,0.45);color:#A3ECFF;">💾 Save Game</button>
                </div>
              `
              : '';

            const endGameHTML = (phase !== 'lobby' && phase !== 'gameOver')
              ? (confirmEndGame
                ? `
                  <div style="margin-top:10px;padding:10px;border-radius:12px;background:rgba(255,69,88,0.12);border:1px solid rgba(255,69,88,0.45);">
                    <div class="subtle" style="color:#FFB4BC;font-weight:800;margin-bottom:8px;">Save or end the current game?</div>
                    <button class="btn btn-green btn-sm" id="saveAndLobbyBtn" style="margin-bottom:6px;">💾 Save &amp; Exit to Lobby</button>
                    <div class="grid2" style="margin-bottom:6px;">
                      <button class="btn btn-gold btn-sm" id="endGameScoresBtn">🏆 Final Scores</button>
                      <button class="btn btn-red btn-sm" id="endGameLobbyBtn">↩ Discard to Lobby</button>
                    </div>
                    <button class="btn btn-glass btn-sm" id="cancelEndGameBtn">Cancel</button>
                  </div>
                `
                : `<button class="btn btn-glass btn-sm" id="showEndGameBtn" style="margin-top:10px;border-color:rgba(255,95,112,0.45);color:#FFB4BC;">⏹ Save &amp; Exit / End Game…</button>`)
              : '';

            root.innerHTML = `
              ${state.rulingAnnouncement || state.hostBannerText ? `<div class="banner">${esc(state.rulingAnnouncement || state.hostBannerText)}</div>` : ''}
              ${miniBoardHTML}
              <nav class="remote-tabs" aria-label="Host remote">
                ${remoteTabs.map(tab => `<button class="btn btn-glass" data-remote-tab="${tab}" aria-pressed="${remoteTab === tab}">${tab}${tab === 'Game' && state.rulingChallenges?.length ? ` · ${state.rulingChallenges.length} to review` : ''}</button>`).join('')}
              </nav>
              <div class="host-desk-grid">
                <div class="host-col">
                  ${remoteTab === 'Game' ? reviewsHTML : ''}
                  <div class="card" ${remoteTab !== 'Game' ? 'hidden' : ''}>
                    <div class="sec-title">Game</div>
                    ${state.readyRoom ? `<p>${state.readyRoom.humanPlayerCount === 0 ? 'Waiting for players' : `${state.readyRoom.readyPlayerIds.length} of ${state.readyRoom.humanPlayerCount} ready`}</p>` : ''}
                    ${heroHTML}
                    ${peekHTML}
                    ${pauseBtnHTML}
                    ${endGameHTML}
                  </div>
                  ${remoteTab === 'Boards' ? voiceStudioCardHTML : ''}
                  <div class="card" ${remoteTab !== 'Game' ? 'hidden' : ''}>
                    <div class="sec-title">Host Delivery Speed (${curSpeed.toFixed(2)}×)</div>
                    <div class="speed-row">
                      ${speeds.map(sp => `<button class="speed-btn ${Math.abs(curSpeed - sp) < 0.03 ? 'active' : ''}" data-spd="${sp}">${sp.toFixed(1)}×</button>`).join('')}
                    </div>
                  </div>
                  ${(tvDisplays.length > 0 || audioOutputs.length > 0) ? `
                  <div class="card" ${remoteTab !== 'TV & sound' ? 'hidden' : ''}>
                    <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:8px;">
                      <div class="sec-title" style="margin:0;">Picture and sound</div>
                      <button class="btn btn-glass btn-sm" style="width:auto;padding:5px 10px;font-size:11px;" data-act="airplay_refresh">↻ Refresh</button>
                    </div>
                    ${tvDisplays.length > 0 ? `
                      <div class="subtle" style="margin-bottom:6px;font-weight:800;">TV Stage Display (${tvWindowOpen ? 'Active' : 'Closed'}):</div>
                      <div style="display:flex;flex-direction:column;gap:6px;margin-bottom:10px;">
                        ${tvDisplays.map(d => `<button class="btn ${d.isActive ? 'btn-green' : 'btn-glass'} btn-sm" data-airplay-disp="${d.displayId}">${d.isActive ? '✓ ' : '📺 '}${esc(d.name)}</button>`).join('')}
                        <div class="grid2">
                          <button class="btn btn-glass btn-sm" id="airplayWindowedBtn">🪟 Mac Window</button>
                          <button class="btn btn-red btn-sm" data-act="airplay_close_tv" ${tvWindowOpen ? '' : 'disabled'}>✕ Close TV</button>
                        </div>
                      </div>
                    ` : ''}
                    ${audioOutputs.length > 0 ? `
                      <div class="subtle" style="margin-bottom:6px;font-weight:800;">Audio Output:</div>
                      <div style="display:flex;flex-direction:column;gap:6px;">
                        ${audioOutputs.map(a => `<button class="btn ${a.isCurrent ? 'btn-green' : 'btn-glass'} btn-sm" data-airplay-audio="${a.deviceId}">${a.isCurrent ? '✓ ' : (a.isAirPlay ? '📡 ' : '🔊 ')}${esc(a.name)}</button>`).join('')}
                      </div>
                    ` : ''}
                  </div>
                  ` : ''}
                </div>
                <div class="host-col" ${remoteTab !== 'Players' ? 'hidden' : ''}>
                  <div class="card">
                    <div class="sec-title">Contestant Podiums</div>
                    ${playersHTML}
                    ${addAIHTML}
                  </div>
                </div>
              </div>
            `;

            root.querySelectorAll('[data-remote-tab]').forEach(button => {
              button.onclick = () => {
                remoteTab = button.dataset.remoteTab;
                render();
                root.querySelector('[data-remote-tab][aria-pressed="true"]')?.focus();
              };
            });
            const startNow = root.querySelector('#hostStartNow');
            if (startNow) startNow.onclick = () => {
              if (!state.readyRoom || window.confirm('Start without waiting for the countdown?')) {
                act('start_game');
              }
            };
            root.querySelectorAll('[data-review-host]').forEach(button => {
              button.onclick = () => act('decide_ruling_challenge', { reqId: button.dataset.reviewId, mode: button.dataset.reviewHost });
            });
            root.querySelectorAll('[data-act]').forEach(el => {
              el.onclick = () => act(el.dataset.act);
            });
            const creditCorrectBtn = document.getElementById('creditCorrectBtn');
            if (creditCorrectBtn) {
              creditCorrectBtn.onclick = () => {
                if (state && state.players && state.players.length === 1) {
                  showCreditPicker = false;
                  act('override_accept', { playerId: state.players[0].id });
                } else {
                  showCreditPicker = !showCreditPicker;
                  render();
                }
              };
            }
            const cancelCreditPickerBtn = document.getElementById('cancelCreditPickerBtn');
            if (cancelCreditPickerBtn) {
              cancelCreditPickerBtn.onclick = () => { showCreditPicker = false; render(); };
            }
            root.querySelectorAll('[data-credit]').forEach(btn => {
              btn.onclick = () => {
                showCreditPicker = false;
                act('override_accept', { playerId: btn.dataset.credit });
                render();
              };
            });
            const showEndGameBtn = document.getElementById('showEndGameBtn');
            if (showEndGameBtn) {
              showEndGameBtn.onclick = () => { confirmEndGame = true; render(); };
            }
            const cancelEndGameBtn = document.getElementById('cancelEndGameBtn');
            if (cancelEndGameBtn) {
              cancelEndGameBtn.onclick = () => { confirmEndGame = false; render(); };
            }
            const saveAndLobbyBtn = document.getElementById('saveAndLobbyBtn');
            if (saveAndLobbyBtn) {
              saveAndLobbyBtn.onclick = () => { confirmEndGame = false; act('save_and_lobby'); };
            }
            const endGameScoresBtn = document.getElementById('endGameScoresBtn');
            if (endGameScoresBtn) {
              endGameScoresBtn.onclick = () => { confirmEndGame = false; act('end_game_results'); };
            }
            const endGameLobbyBtn = document.getElementById('endGameLobbyBtn');
            if (endGameLobbyBtn) {
              endGameLobbyBtn.onclick = () => { confirmEndGame = false; act('return_to_lobby'); };
            }
            root.querySelectorAll('[data-loadsave]').forEach(btn => {
              btn.onclick = () => act('load_saved_game', { saveSlotId: btn.dataset.loadsave });
            });
            root.querySelectorAll('[data-delsave]').forEach(btn => {
              btn.onclick = () => act('delete_saved_game', { saveSlotId: btn.dataset.delsave });
            });
            const toggleStudioBtn = document.getElementById('toggleStudioBtn');
            if (toggleStudioBtn) {
              toggleStudioBtn.onclick = () => { showBoardStudioInGame = !showBoardStudioInGame; render(); };
            }
            const hostVoiceBtn = document.getElementById('hostVoiceBoardBtn');
            if (hostVoiceBtn) {
              hostVoiceBtn.onclick = () => {
                if (hostRecording) finishAndSendHostVoicePrompt();
                else startHostVoicePrompt();
              };
            }
            const promptInp = document.getElementById('hostPromptInput');
            if (promptInp) {
              promptInp.oninput = (e) => { hostPromptDraft = e.target.value; };
              const submitPrompt = () => {
                const v = promptInp.value.trim();
                if (!v || boardGenRunning) return;
                hostPromptDraft = '';
                boardGenRunning = true;
                boardGenError = null;
                boardGenStatus = '✨ Starting custom board...';
                act('generate_board_prompt', { prompt: v, mode: hostGenMode, difficulty: hostGenDiff, seriesCount: hostGenSeries });
                render();
              };
              const textBuildBtn = document.getElementById('hostTextBuildBtn');
              if (textBuildBtn) textBuildBtn.onclick = submitPrompt;
              promptInp.onkeydown = (e) => { if (e.key === 'Enter') submitPrompt(); };
            }
            const randBtn = document.getElementById('hostRandomBuildBtn');
            if (randBtn) {
              randBtn.onclick = () => {
                if (boardGenRunning) return;
                boardGenRunning = true;
                boardGenError = null;
                boardGenStatus = '🎲 Building truly random board...';
                act('generate_board_prompt', { prompt: '', trulyRandom: true, mode: hostGenMode, difficulty: hostGenDiff, seriesCount: hostGenSeries });
                render();
              };
            }
            root.querySelectorAll('[data-gmode]').forEach(b => { b.onclick = () => { hostGenMode = b.dataset.gmode; render(); }; });
            root.querySelectorAll('[data-gser]').forEach(b => { b.onclick = () => { hostGenSeries = Number(b.dataset.gser); render(); }; });
            root.querySelectorAll('[data-gdiff]').forEach(b => { b.onclick = () => { hostGenDiff = b.dataset.gdiff; render(); }; });
            root.querySelectorAll('[data-selboard]').forEach(b => { b.onclick = () => act('select_board', { boardId: b.dataset.selboard }); });
            const peekBtn = document.getElementById('peekBtn');
            if (peekBtn) {
              peekBtn.onclick = () => {
                if (peekedAnswer) { peekedAnswer = null; render(); }
                else {
                  answerPeekRequest = String(Date.now()) + Math.random();
                  act('peek_answer', { reqId: answerPeekRequest });
                }
              };
            }
            const toggleBoardBtn = document.getElementById('toggleBoardBtn');
            if (toggleBoardBtn) {
              toggleBoardBtn.onclick = () => { showMiniBoard = !showMiniBoard; render(); };
            }
            root.querySelectorAll('.val-btn:not(:disabled)').forEach(btn => {
              btn.onclick = () => {
                showMiniBoard = false;
                act('select_clue', { categoryIndex: Number(btn.dataset.c), clueIndex: Number(btn.dataset.q) });
              };
            });
            root.querySelectorAll('[data-spd]').forEach(btn => {
              btn.onclick = () => act('set_speed', { speed: Number(btn.dataset.spd) });
            });
            root.querySelectorAll('[data-airplay-disp]').forEach(btn => {
              btn.onclick = () => act('airplay_set_display', { displayId: Number(btn.dataset.airplayDisp) });
            });
            const airplayWindowedBtn = document.getElementById('airplayWindowedBtn');
            if (airplayWindowedBtn) {
              airplayWindowedBtn.onclick = () => act('airplay_set_display', { windowed: true });
            }
            root.querySelectorAll('[data-airplay-audio]').forEach(btn => {
              btn.onclick = () => act('airplay_set_audio', { audioDeviceId: Number(btn.dataset.airplayAudio) });
            });
            root.querySelectorAll('[data-ctrl]').forEach(btn => {
              btn.onclick = () => act('give_control', { playerId: btn.dataset.ctrl });
            });
            root.querySelectorAll('[data-adj]').forEach(btn => {
              btn.onclick = () => act('adjust_score', { playerId: btn.dataset.adj, delta: Number(btn.dataset.d) });
            });
            const aiModelSel = document.getElementById('aiModelSelect');
            if (aiModelSel) {
              aiModelSel.onchange = () => { selectedAIModelKey = aiModelSel.value; };
            }
            root.querySelectorAll('[data-add-ai]').forEach(btn => {
              btn.onclick = () => {
                const payload = { difficulty: btn.dataset.addAi };
                if (selectedAIModelKey && selectedAIModelKey.includes('|')) {
                  const sep = selectedAIModelKey.indexOf('|');
                  payload.aiProvider = selectedAIModelKey.slice(0, sep);
                  payload.aiModel = selectedAIModelKey.slice(sep + 1);
                }
                act('add_ai_player', payload);
              };
            });
            root.querySelectorAll('[data-fill-ai]').forEach(btn => {
              btn.onclick = () => act('fill_ai_players', { difficulty: btn.dataset.fillAi });
            });
            root.querySelectorAll('[data-all-ai]').forEach(btn => {
              btn.onclick = () => act('all_ai_exhibition', { difficulty: btn.dataset.allAi });
            });
            root.querySelectorAll('[data-rmplayer]').forEach(btn => {
              btn.onclick = () => act('remove_player', { playerId: btn.dataset.rmplayer });
            });
          }

          connect();
          render();
        })();
        </script>
        </body>
        </html>
        """#
        return injectHostedTransport(html)
    }
}
