// Tandem relay: one Durable Object per pairing room, forwarding encrypted frames between "mac" and "phone".
// It never sees plaintext: frames are ChaCha20-Poly1305 sealed end to end (protocol/PROTOCOL.md).

const ROLES = ["mac", "phone"];
const other = (r) => (r === "mac" ? "phone" : "mac");

export class Room {
  constructor(state) {
    this.state = state;
  }

  async fetch(req) {
    const url = new URL(req.url);
    const role = url.searchParams.get("role");
    if (!ROLES.includes(role)) return new Response("bad role", { status: 400 });
    if (req.headers.get("Upgrade") !== "websocket") return new Response("expected websocket", { status: 426 });

    const { 0: client, 1: server } = new WebSocketPair();
    const old = this.state.getWebSockets(role);
    this.state.acceptWebSocket(server, [role]);
    for (const ws of old) {
      try { ws.close(4000, "replaced"); } catch {}
    }
    const peers = this.state.getWebSockets(other(role));
    if (peers.length) {
      const joined = JSON.stringify({ t: "peer", state: "joined" });
      server.send(joined);
      for (const p of peers) {
        try { p.send(joined); } catch {}
      }
    }
    return new Response(null, { status: 101, webSocket: client });
  }

  webSocketMessage(ws, msg) {
    const role = this.state.getTags(ws)[0];
    for (const p of this.state.getWebSockets(other(role))) {
      try { p.send(msg); } catch {}
    }
  }

  webSocketClose(ws) { this.left(ws); }
  webSocketError(ws) { this.left(ws); }

  left(ws) {
    const role = this.state.getTags(ws)[0];
    // A replaced socket is not a departure: only say "left" when no socket of that role remains.
    const remaining = this.state.getWebSockets(role).filter((s) => s !== ws && s.readyState === 1);
    if (remaining.length) return;
    const msg = JSON.stringify({ t: "peer", state: "left" });
    for (const p of this.state.getWebSockets(other(role))) {
      try { p.send(msg); } catch {}
    }
  }
}

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    const m = url.pathname.match(/^\/r\/([0-9a-f]{32})$/);
    if (!m) return new Response("tandem relay\n", { headers: { "content-type": "text/plain" } });
    const id = env.ROOMS.idFromName(m[1]);
    return env.ROOMS.get(id).fetch(req);
  },
};
