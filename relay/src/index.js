import { DurableObject } from "cloudflare:workers";

const ROOM_ID_RE = /^[a-zA-Z0-9_-]{4,24}$/;
const ASSET_KINDS = new Set(["phone", "host", "tv"]);

function offlinePageHTML(roomId, reason) {
  const safeRoom = String(roomId || "").replace(/[^a-zA-Z0-9_-]/g, "");
  const safeReason = String(reason || "This studio room is offline or has ended.");
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#040836">
<title>PERIL! — Studio Room Offline</title>
<style>
  body { margin:0; min-height:100vh; display:flex; align-items:center; justify-content:center; padding:24px;
    background:radial-gradient(circle at 50% 0%, #101E85 0%, #040836 65%, #020319 100%);
    color:#fff; font-family:-apple-system,BlinkMacSystemFont,"SF Pro Display",sans-serif; }
  .card { max-width:420px; width:100%; background:rgba(12,21,89,0.9); border:1.5px solid rgba(255,204,0,0.4);
    border-radius:20px; padding:28px 24px; text-align:center; box-shadow:0 16px 40px rgba(0,0,0,0.5); }
  h1 { margin:0 0 8px; color:#FFCC00; letter-spacing:3px; font-size:32px; }
  p { color:#B9C6FF; line-height:1.5; font-size:15px; }
  .code { display:inline-block; margin:8px 0 16px; padding:6px 14px; border-radius:999px;
    background:rgba(255,255,255,0.08); border:1px solid rgba(255,255,255,0.18); font-family:ui-monospace,monospace; font-weight:800; color:#fff; }
  .btn { display:inline-block; margin-top:8px; padding:12px 22px; border-radius:12px; border:0; cursor:pointer;
    background:linear-gradient(180deg,#FFE259,#D99A00); color:#040836; font-weight:900; font-size:15px; text-decoration:none; }
</style>
</head>
<body>
  <div class="card">
    <h1>PERIL!</h1>
    ${safeRoom ? `<div class="code">Room: ${safeRoom}</div>` : ""}
    <p>${safeReason}</p>
    <p style="font-size:13px;opacity:0.85;">Make sure Peril is open on the host's Mac, then tap Retry or re-scan the QR code on the TV.</p>
    <button class="btn" onclick="location.reload()">↻ Retry Connection</button>
  </div>
</body>
</html>`;
}

function landingPageHTML() {
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#040836">
<title>PERIL! — Join Living-Room Game</title>
<style>
  body { margin:0; min-height:100vh; display:flex; align-items:center; justify-content:center; padding:24px;
    background:radial-gradient(circle at 50% 0%, #101E85 0%, #040836 65%, #020319 100%);
    color:#fff; font-family:-apple-system,BlinkMacSystemFont,"SF Pro Display",sans-serif; }
  .card { max-width:420px; width:100%; background:rgba(12,21,89,0.9); border:1.5px solid rgba(255,204,0,0.45);
    border-radius:20px; padding:28px 24px; text-align:center; box-shadow:0 16px 40px rgba(0,0,0,0.5); }
  h1 { margin:0 0 8px; color:#FFCC00; letter-spacing:4px; font-size:36px; }
  p { color:#B9C6FF; line-height:1.5; font-size:15px; }
  input { width:100%; box-sizing:border-box; padding:13px 14px; border-radius:12px; border:1.5px solid rgba(255,255,255,0.25);
    background:rgba(4,8,54,0.85); color:#fff; font-size:18px; font-weight:800; text-align:center; letter-spacing:2px; margin:12px 0; }
  .btn { width:100%; padding:13px 20px; border-radius:12px; border:0; cursor:pointer;
    background:linear-gradient(180deg,#FFE259,#D99A00); color:#040836; font-weight:900; font-size:16px; }
  a { color:#FFCC00; font-size:13px; text-decoration:none; }
</style>
</head>
<body>
  <div class="card">
    <h1>PERIL!</h1>
    <p>Scan the QR code on the TV to join automatically, or enter a studio room ID below.</p>
    <form onsubmit="event.preventDefault(); const v = document.getElementById('rid').value.trim(); if (v) location.href = '/r/' + encodeURIComponent(v);">
      <input id="rid" type="text" placeholder="Room ID" maxlength="24" autocomplete="off" autocapitalize="none">
      <button class="btn" type="submit">Join Studio</button>
    </form>
    <p style="margin-top:18px;"><a href="https://whatisperil.tv">Get PERIL! for macOS →</a></p>
  </div>
</body>
</html>`;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;

    if (path === "/health") {
      return Response.json({ ok: true, service: "peril-play-relay", transport: "webrtc-lan+ws-fallback" });
    }

    if (path === "/" || path === "") {
      return new Response(landingPageHTML(), {
        status: 200,
        headers: { "content-type": "text/html; charset=utf-8", "cache-control": "public, max-age=300" }
      });
    }

    // Signaling WebSocket: /signal?room=<roomId>&role=host|client&clientId=<cid>&secret=<secret>
    if (path === "/signal") {
      const roomId = (url.searchParams.get("room") || "").trim();
      if (!ROOM_ID_RE.test(roomId)) {
        return new Response("Invalid room ID", { status: 400 });
      }
      if ((request.headers.get("Upgrade") || "").toLowerCase() !== "websocket") {
        return new Response("Expected WebSocket upgrade", { status: 426 });
      }
      const id = env.PERIL_ROOMS.idFromName(roomId.toLowerCase());
      const stub = env.PERIL_ROOMS.get(id);
      return stub.fetch(request);
    }

    // Hosted studio pages: /r/<roomId>, /r/<roomId>/host, /r/<roomId>/tv
    const m = path.match(/^\/r\/([a-zA-Z0-9_-]{4,24})(?:\/(host|tv))?\/?$/);
    if (m) {
      const roomId = m[1];
      const id = env.PERIL_ROOMS.idFromName(roomId.toLowerCase());
      const stub = env.PERIL_ROOMS.get(id);
      return stub.fetch(request);
    }

    return new Response("Not found", { status: 404 });
  }
};

export class PerilRoom extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.ctx.blockConcurrencyWhile(async () => {
      this.ctx.storage.sql.exec(`
        CREATE TABLE IF NOT EXISTS room_assets (
          kind TEXT PRIMARY KEY,
          body TEXT NOT NULL,
          updated_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS room_meta (
          key TEXT PRIMARY KEY,
          val TEXT NOT NULL
        );
      `);
    });
  }

  getMeta(key) {
    const rows = this.ctx.storage.sql.exec("SELECT val FROM room_meta WHERE key = ?", key).toArray();
    return rows.length ? String(rows[0].val) : null;
  }

  setMeta(key, val) {
    this.ctx.storage.sql.exec(
      "INSERT INTO room_meta (key, val) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET val = excluded.val",
      key,
      String(val)
    );
  }

  getAsset(kind) {
    const rows = this.ctx.storage.sql.exec("SELECT body FROM room_assets WHERE kind = ?", kind).toArray();
    return rows.length ? String(rows[0].body) : null;
  }

  setAsset(kind, body) {
    this.ctx.storage.sql.exec(
      "INSERT INTO room_assets (kind, body, updated_at) VALUES (?, ?, ?) ON CONFLICT(kind) DO UPDATE SET body = excluded.body, updated_at = excluded.updated_at",
      kind,
      String(body),
      Date.now()
    );
  }

  touchAlarm() {
    // Purge dormant room HTML after 12 hours of inactivity
    this.ctx.storage.setAlarm(Date.now() + 12 * 60 * 60 * 1000);
  }

  async alarm() {
    if (this.ctx.getWebSockets().length === 0) {
      this.ctx.storage.sql.exec("DELETE FROM room_assets");
      this.ctx.storage.sql.exec("DELETE FROM room_meta");
    } else {
      this.touchAlarm();
    }
  }

  async fetch(request) {
    const url = new URL(request.url);

    // 1. WebSocket signaling & fallback endpoint
    if (url.pathname === "/signal") {
      const role = url.searchParams.get("role");
      const roomId = (url.searchParams.get("room") || "").trim();

      if (role === "host") {
        const secret = (url.searchParams.get("secret") || "").trim();
        if (secret.length < 8) {
          return new Response("Missing host secret", { status: 403 });
        }
        const activeHosts = this.ctx.getWebSockets("host");
        const existingSecret = this.getMeta("host_secret");
        if (activeHosts.length > 0 && existingSecret && existingSecret !== secret) {
          return new Response("Room already owned by another host", { status: 403 });
        }
        // Close any stale host socket from the same owner
        for (const oldHost of activeHosts) {
          try { oldHost.close(1000, "replaced_by_reconnect"); } catch (_) {}
        }
        this.setMeta("host_secret", secret);
        this.setMeta("room_id", roomId);
        this.touchAlarm();

        const pair = new WebSocketPair();
        const [client, server] = Object.values(pair);
        this.ctx.acceptWebSocket(server, ["host"]);
        server.serializeAttachment({ role: "host", roomId });
        try {
          server.send(JSON.stringify({ type: "host_ready", roomId }));
        } catch (_) {}
        return new Response(null, { status: 101, webSocket: client });
      }

      if (role === "client") {
        const rawCid = (url.searchParams.get("clientId") || "").trim();
        const clientId = /^[a-zA-Z0-9_-]{6,48}$/.test(rawCid) ? rawCid : crypto.randomUUID().replace(/-/g, "");
        const activeHosts = this.ctx.getWebSockets("host");

        const pair = new WebSocketPair();
        const [client, server] = Object.values(pair);
        if (activeHosts.length === 0) {
          this.ctx.acceptWebSocket(server, ["client", `client:${clientId}`]);
          server.serializeAttachment({ role: "client", clientId });
          try {
            server.send(JSON.stringify({ type: "room_offline", error: "Host studio is currently offline." }));
            server.close(4004, "host_offline");
          } catch (_) {}
          return new Response(null, { status: 101, webSocket: client });
        }

        // Replace any stale signaling socket for the same clientId
        for (const oldClient of this.ctx.getWebSockets(`client:${clientId}`)) {
          try { oldClient.close(1000, "replaced"); } catch (_) {}
        }

        this.ctx.acceptWebSocket(server, ["client", `client:${clientId}`]);
        server.serializeAttachment({ role: "client", clientId });
        this.touchAlarm();

        // Tell client its confirmed ID and notify Mac host
        try {
          server.send(JSON.stringify({ type: "signal_ready", clientId, roomId }));
        } catch (_) {}
        for (const hostWs of activeHosts) {
          try {
            hostWs.send(JSON.stringify({ type: "client_joined", clientId }));
          } catch (_) {}
        }
        return new Response(null, { status: 101, webSocket: client });
      }

      return new Response("Invalid role", { status: 400 });
    }

    // 2. Hosted HTML page serving (/r/:roomId, /r/:roomId/host, /r/:roomId/tv)
    const m = url.pathname.match(/^\/r\/([a-zA-Z0-9_-]{4,24})(?:\/(host|tv))?\/?$/);
    if (m) {
      const roomId = m[1];
      const sub = m[2] || "phone";
      const activeHosts = this.ctx.getWebSockets("host");
      if (activeHosts.length === 0) {
        return new Response(offlinePageHTML(roomId, "This PERIL! studio session is offline."), {
          status: 503,
          headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" }
        });
      }
      const html = this.getAsset(sub);
      if (!html) {
        return new Response(offlinePageHTML(roomId, "Studio is still starting up — tap Retry in a second!"), {
          status: 503,
          headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" }
        });
      }

      const signalProto = url.protocol === "http:" ? "ws:" : "wss:";
      const bootstrap = `<script>window.PERIL_HOSTED=${JSON.stringify({
        roomId,
        pageKind: sub,
        signalURL: `${signalProto}//${url.host}/signal?room=${encodeURIComponent(roomId)}&role=client`
      })};</script>`;
      const injected = html.includes("</head>")
        ? html.replace("</head>", `${bootstrap}\n</head>`)
        : `${bootstrap}\n${html}`;

      return new Response(injected, {
        status: 200,
        headers: {
          "content-type": "text/html; charset=utf-8",
          "cache-control": "no-store",
          "permissions-policy": "microphone=(self)"
        }
      });
    }

    return new Response("Not found", { status: 404 });
  }

  async webSocketMessage(ws, message) {
    const att = ws.deserializeAttachment() || {};
    const text = typeof message === "string" ? message : new TextDecoder().decode(message);
    let msg;
    try {
      msg = JSON.parse(text);
    } catch (_) {
      return;
    }

    if (att.role === "host") {
      if (msg.type === "ping") {
        try { ws.send(JSON.stringify({ type: "pong" })); } catch (_) {}
        return;
      }
      if (msg.type === "host_asset" && ASSET_KINDS.has(msg.kind) && typeof msg.html === "string") {
        this.setAsset(msg.kind, msg.html);
        this.touchAlarm();
        try { ws.send(JSON.stringify({ type: "host_asset_ack", kind: msg.kind })); } catch (_) {}
        return;
      }
      if (
        (msg.type === "rtc_answer" || msg.type === "rtc_ice" || msg.type === "relay_to_client" || msg.type === "kick_client")
        && typeof msg.clientId === "string"
      ) {
        const targets = this.ctx.getWebSockets(`client:${msg.clientId}`);
        for (const target of targets) {
          try {
            if (msg.type === "kick_client") {
              target.close(1000, "kicked");
            } else {
              target.send(text);
            }
          } catch (_) {}
        }
      }
      return;
    }

    if (att.role === "client") {
      if (msg.type === "ping") {
        try { ws.send(JSON.stringify({ type: "pong" })); } catch (_) {}
        return;
      }
      if (msg.type === "rtc_offer" || msg.type === "rtc_ice" || msg.type === "relay_to_host") {
        // Server-enforce clientId so no peer can spoof another peer
        msg.clientId = att.clientId;
        const payload = JSON.stringify(msg);
        for (const hostWs of this.ctx.getWebSockets("host")) {
          try { hostWs.send(payload); } catch (_) {}
        }
      }
    }
  }

  async webSocketClose(ws, code, reason, wasClean) {
    const att = ws.deserializeAttachment() || {};
    if (att.role === "client" && att.clientId) {
      // If client closed signaling cleanly because Direct-LAN WebRTC is now active, don't drop the peer!
      if (reason === "webrtc_direct" || reason === "replaced") return;
      for (const hostWs of this.ctx.getWebSockets("host")) {
        try {
          hostWs.send(JSON.stringify({ type: "client_signal_closed", clientId: att.clientId }));
        } catch (_) {}
      }
    } else if (att.role === "host") {
      if (reason === "replaced_by_reconnect") return;
      for (const clientWs of this.ctx.getWebSockets("client")) {
        try {
          clientWs.send(JSON.stringify({ type: "host_disconnected" }));
        } catch (_) {}
      }
    }
  }

  async webSocketError(ws, error) {
    try { ws.close(1011, "ws_error"); } catch (_) {}
  }
}
