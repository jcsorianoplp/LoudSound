import { PartyRoomEngine } from "./party_room_engine";
import { buildIceServers, Env, HostMode, PeerRole } from "./types";

/**
 * Cloudflare Durable Object hosting a single LoudSound listening party room.
 * Keeps active WebSockets open in-memory while a listening session is live.
 */
export class PartyRoom implements DurableObject {
  private engine: PartyRoomEngine | null = null;
  private socketToPeerId = new Map<WebSocket, string>();
  private readonly env: Env;

  constructor(_state: DurableObjectState, env: Env) {
    this.env = env;
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const upgradeHeader = request.headers.get("Upgrade");
    if (!upgradeHeader || upgradeHeader.toLowerCase() !== "websocket") {
      return new Response(
        JSON.stringify({
          ok: true,
          room: this.engine?.getSnapshot() ?? null,
        }),
        { headers: { "content-type": "application/json" } },
      );
    }

    const roomCode = (url.searchParams.get("roomCode") ?? "MAIN")
      .toUpperCase()
      .replace(/[^A-Z0-9_-]/g, "")
      .slice(0, 24);

    if (!this.engine) {
      this.engine = new PartyRoomEngine(roomCode || "MAIN");
    }

    const roleParam = url.searchParams.get("role");
    const role: PeerRole = roleParam === "host" ? "host" : "listener";
    const hostModeParam = url.searchParams.get("hostMode");
    const hostMode: HostMode | null =
      role === "host" ? (hostModeParam === "mobile" ? "mobile" : "pc") : null;
    const name = url.searchParams.get("name") ?? (role === "host" ? "Host" : "Listener");
    const passcode = url.searchParams.get("passcode");

    const pair = new WebSocketPair();
    const clientSocket = pair[0];
    const serverSocket = pair[1];
    serverSocket.accept();

    const joined = this.engine.addPeer({
      socket: serverSocket,
      name,
      role,
      hostMode,
      passcode,
      iceServers: buildIceServers(this.env),
    });

    if (!joined.ok) {
      serverSocket.close(4003, joined.message);
      return new Response(null, { status: 101, webSocket: clientSocket });
    }

    const peerId = joined.peerId;
    this.socketToPeerId.set(serverSocket, peerId);

    serverSocket.addEventListener("message", (event) => {
      if (typeof event.data === "string") {
        this.engine?.handleMessage(peerId, event.data);
      }
    });

    const cleanup = () => {
      const id = this.socketToPeerId.get(serverSocket);
      if (id) {
        this.socketToPeerId.delete(serverSocket);
        this.engine?.removePeer(id);
      }
    };

    serverSocket.addEventListener("close", cleanup);
    serverSocket.addEventListener("error", cleanup);

    return new Response(null, { status: 101, webSocket: clientSocket });
  }
}

