import {
  HostMode,
  IceServerConfig,
  PeerRole,
  PeerSummary,
  PlaybackState,
  QueueItem,
  RoomSnapshot,
  Track,
} from "./types";

export interface PeerSocket {
  send(data: string): void;
  close(code?: number, reason?: string): void;
}

interface ConnectedPeer {
  summary: PeerSummary;
  socket: PeerSocket;
}

export function createDefaultPlaybackState(nowMs: number = Date.now()): PlaybackState {
  return {
    nowPlaying: null,
    isPlaying: false,
    progressMs: 0,
    durationMs: 0,
    hostMode: null,
    audioStatus: "offline",
    captureLevelDb: null,
    updatedAtMs: nowMs,
  };
}

/**
 * Pure, transport-agnostic party room engine.
 * Used directly by the Cloudflare Durable Object and tested in isolation with Vitest.
 */
export class PartyRoomEngine {
  private roomCode: string;
  private passcode: string | null = null;
  private peers = new Map<string, ConnectedPeer>();
  private hostPeerId: string | null = null;
  private queue: QueueItem[] = [];
  private playback: PlaybackState = createDefaultPlaybackState();
  private idCounter = 0;

  constructor(roomCode: string) {
    this.roomCode = roomCode;
  }

  public getSnapshot(): RoomSnapshot {
    let host: PeerSummary | null = null;
    const listeners: PeerSummary[] = [];

    for (const peer of this.peers.values()) {
      if (peer.summary.peerId === this.hostPeerId) {
        host = peer.summary;
      } else {
        listeners.push(peer.summary);
      }
    }

    return {
      roomCode: this.roomCode,
      host,
      listeners,
      queue: [...this.queue],
      playback: { ...this.playback },
    };
  }

  public addPeer(params: {
    socket: PeerSocket;
    name: string;
    role: PeerRole;
    hostMode: HostMode | null;
    passcode: string | null;
    iceServers: IceServerConfig[];
    nowMs?: number;
  }): { ok: true; peerId: string } | { ok: false; code: string; message: string } {
    const nowMs = params.nowMs ?? Date.now();
    const normalizedPasscode = params.passcode?.trim() || null;

    if (this.peers.size === 0) {
      // First participant into an empty room establishes optional passcode
      this.passcode = normalizedPasscode;
    } else if (this.passcode && this.passcode !== normalizedPasscode) {
      this.sendJson(params.socket, {
        type: "error",
        code: "INVALID_PASSCODE",
        message: "Incorrect room passcode.",
      });
      return {
        ok: false,
        code: "INVALID_PASSCODE",
        message: "Incorrect room passcode.",
      };
    }

    const peerId = this.nextId("p", nowMs);
    const summary: PeerSummary = {
      peerId,
      name: params.name.trim().slice(0, 32) || "Listener",
      role: params.role,
      hostMode: params.role === "host" ? (params.hostMode ?? "pc") : null,
      joinedAtMs: nowMs,
    };

    // Single active host rule: replace any stale host cleanly
    if (params.role === "host") {
      if (this.hostPeerId && this.peers.has(this.hostPeerId)) {
        const previousHost = this.peers.get(this.hostPeerId)!;
        this.sendJson(previousHost.socket, {
          type: "error",
          code: "HOST_REPLACED",
          message: "Another host took over this room.",
        });
        this.peers.delete(this.hostPeerId);
        previousHost.socket.close(4001, "Host replaced");
      }
      this.hostPeerId = peerId;
      this.playback = {
        ...this.playback,
        hostMode: summary.hostMode,
        audioStatus: "idle",
        updatedAtMs: nowMs,
      };
    }

    this.peers.set(peerId, { summary, socket: params.socket });

    this.sendJson(params.socket, {
      type: "welcome",
      peerId,
      roomCode: this.roomCode,
      iceServers: params.iceServers,
      state: this.getSnapshot(),
    });

    this.broadcastRoomState();
    return { ok: true, peerId };
  }

  public removePeer(peerId: string, nowMs: number = Date.now()): void {
    const existed = this.peers.delete(peerId);
    if (!existed) return;

    if (this.hostPeerId === peerId) {
      this.hostPeerId = null;
      this.playback = {
        ...this.playback,
        isPlaying: false,
        hostMode: null,
        audioStatus: "offline",
        captureLevelDb: null,
        updatedAtMs: nowMs,
      };
    }

    if (this.peers.size === 0) {
      this.passcode = null;
    }

    this.broadcastRoomState();
  }

  public handleMessage(peerId: string, rawData: string, nowMs: number = Date.now()): void {
    const peer = this.peers.get(peerId);
    if (!peer) return;

    let msg: Record<string, unknown>;
    try {
      msg = JSON.parse(rawData) as Record<string, unknown>;
    } catch {
      this.sendError(peer.socket, "BAD_REQUEST", "Invalid JSON payload.");
      return;
    }

    const type = typeof msg.type === "string" ? msg.type : "";

    switch (type) {
      case "ping":
        this.sendJson(peer.socket, { type: "pong", ts: msg.ts ?? nowMs });
        return;

      case "search.request":
        this.handleSearchRequest(peer, msg);
        return;

      case "search.response":
        this.handleSearchResponse(peer, msg);
        return;

      case "queue.add":
        this.handleQueueAdd(peer, msg, nowMs);
        return;

      case "queue.remove":
        this.handleQueueRemove(msg);
        return;

      case "queue.reorder":
        this.handleQueueReorder(msg);
        return;

      case "queue.pop_next":
        this.handleQueuePopNext(peer);
        return;

      case "playback.control":
        this.handlePlaybackControl(peer, msg);
        return;

      case "host.playback_update":
        this.handleHostPlaybackUpdate(peer, msg, nowMs);
        return;

      case "webrtc.request_offer":
        this.handleWebRtcRequestOffer(peer);
        return;

      case "webrtc.offer":
      case "webrtc.answer":
      case "webrtc.ice":
        this.handleWebRtcSignal(peer, msg);
        return;

      default:
        this.sendError(peer.socket, "BAD_REQUEST", `Unsupported message type: ${type}`);
    }
  }

  private handleSearchRequest(peer: ConnectedPeer, msg: Record<string, unknown>): void {
    const host = this.getActiveHost();
    if (!host) {
      this.sendJson(peer.socket, {
        type: "search.response",
        requestId: msg.requestId ?? "",
        tracks: [],
        error: "No active Host connected to search Spotify.",
      });
      return;
    }

    const query = typeof msg.query === "string" ? msg.query.trim() : "";
    if (!query) {
      this.sendJson(peer.socket, {
        type: "search.response",
        requestId: msg.requestId ?? "",
        tracks: [],
        error: null,
      });
      return;
    }

    this.sendJson(host.socket, {
      type: "search.request",
      requestId: msg.requestId ?? "",
      requesterPeerId: peer.summary.peerId,
      query,
    });
  }

  private handleSearchResponse(peer: ConnectedPeer, msg: Record<string, unknown>): void {
    if (peer.summary.peerId !== this.hostPeerId) return;
    const requesterPeerId =
      typeof msg.requesterPeerId === "string" ? msg.requesterPeerId : "";
    const target = this.peers.get(requesterPeerId);
    if (!target) return;

    this.sendJson(target.socket, {
      type: "search.response",
      requestId: msg.requestId ?? "",
      tracks: Array.isArray(msg.tracks) ? msg.tracks : [],
      error: typeof msg.error === "string" ? msg.error : null,
    });
  }

  private handleQueueAdd(
    peer: ConnectedPeer,
    msg: Record<string, unknown>,
    nowMs: number,
  ): void {
    const track = this.parseTrack(msg.track);
    if (!track) {
      this.sendError(peer.socket, "BAD_REQUEST", "Invalid track payload.");
      return;
    }

    const playNow = msg.playNow === true;
    const host = this.getActiveHost();

    if (playNow) {
      if (!host) {
        this.sendError(peer.socket, "NO_ACTIVE_HOST", "No active Host connected.");
        return;
      }
      this.sendJson(host.socket, {
        type: "playback.command",
        fromPeerId: peer.summary.peerId,
        fromName: peer.summary.name,
        action: "play_track",
        track,
      });
      return;
    }

    const shouldStartImmediately =
      host !== null &&
      this.queue.length === 0 &&
      this.playback.nowPlaying === null &&
      !this.playback.isPlaying;

    if (shouldStartImmediately && host) {
      this.sendJson(host.socket, {
        type: "playback.command",
        fromPeerId: peer.summary.peerId,
        fromName: peer.summary.name,
        action: "play_track",
        track,
      });
      return;
    }

    const item: QueueItem = {
      itemId: this.nextId("q", nowMs),
      track,
      addedBy: peer.summary.name,
      addedAtMs: nowMs,
    };
    this.queue.push(item);
    this.broadcastRoomState();
  }

  private handleQueueRemove(msg: Record<string, unknown>): void {
    const itemId = typeof msg.itemId === "string" ? msg.itemId : "";
    const nextQueue = this.queue.filter((item) => item.itemId !== itemId);
    if (nextQueue.length !== this.queue.length) {
      this.queue = nextQueue;
      this.broadcastRoomState();
    }
  }

  private handleQueueReorder(msg: Record<string, unknown>): void {
    const oldIndex = typeof msg.oldIndex === "number" ? Math.trunc(msg.oldIndex) : -1;
    const newIndex = typeof msg.newIndex === "number" ? Math.trunc(msg.newIndex) : -1;

    if (
      oldIndex < 0 ||
      oldIndex >= this.queue.length ||
      newIndex < 0 ||
      newIndex >= this.queue.length ||
      oldIndex === newIndex
    ) {
      return;
    }

    const [moved] = this.queue.splice(oldIndex, 1);
    this.queue.splice(newIndex, 0, moved);
    this.broadcastRoomState();
  }

  private handleQueuePopNext(peer: ConnectedPeer): void {
    if (peer.summary.peerId !== this.hostPeerId) return;
    const nextItem = this.queue.shift();
    if (!nextItem) return;

    this.broadcastRoomState();
    this.sendJson(peer.socket, {
      type: "playback.command",
      fromPeerId: peer.summary.peerId,
      fromName: nextItem.addedBy,
      action: "play_track",
      track: nextItem.track,
    });
  }

  private handlePlaybackControl(
    peer: ConnectedPeer,
    msg: Record<string, unknown>,
  ): void {
    const host = this.getActiveHost();
    if (!host) {
      this.sendError(peer.socket, "NO_ACTIVE_HOST", "No active Host connected.");
      return;
    }

    const action = typeof msg.action === "string" ? msg.action : "";
    const validActions = new Set(["play", "pause", "next", "previous", "seek"]);
    if (!validActions.has(action)) {
      this.sendError(peer.socket, "BAD_REQUEST", `Invalid playback action: ${action}`);
      return;
    }

    // Prioritize the shared Party Queue whenever someone taps Next
    if (action === "next" && this.queue.length > 0) {
      const nextItem = this.queue.shift()!;
      this.broadcastRoomState();
      this.sendJson(host.socket, {
        type: "playback.command",
        fromPeerId: peer.summary.peerId,
        fromName: peer.summary.name,
        action: "play_track",
        track: nextItem.track,
      });
      return;
    }

    this.sendJson(host.socket, {
      type: "playback.command",
      fromPeerId: peer.summary.peerId,
      fromName: peer.summary.name,
      action,
      positionMs: typeof msg.positionMs === "number" ? msg.positionMs : undefined,
    });
  }

  private handleHostPlaybackUpdate(
    peer: ConnectedPeer,
    msg: Record<string, unknown>,
    nowMs: number,
  ): void {
    if (peer.summary.peerId !== this.hostPeerId) return;
    const incoming = msg.playback as Record<string, unknown> | undefined;
    if (!incoming || typeof incoming !== "object") return;

    this.playback = {
      nowPlaying: incoming.nowPlaying ? this.parseTrack(incoming.nowPlaying) : null,
      isPlaying: Boolean(incoming.isPlaying),
      progressMs: typeof incoming.progressMs === "number" ? incoming.progressMs : 0,
      durationMs: typeof incoming.durationMs === "number" ? incoming.durationMs : 0,
      hostMode: peer.summary.hostMode,
      audioStatus:
        incoming.audioStatus === "streaming" ||
        incoming.audioStatus === "idle" ||
        incoming.audioStatus === "capture_blocked"
          ? incoming.audioStatus
          : "idle",
      captureLevelDb:
        typeof incoming.captureLevelDb === "number" ? incoming.captureLevelDb : null,
      updatedAtMs: nowMs,
    };

    this.broadcastRoomState();
  }

  private handleWebRtcRequestOffer(peer: ConnectedPeer): void {
    const host = this.getActiveHost();
    if (!host) {
      this.sendError(peer.socket, "NO_ACTIVE_HOST", "Host is currently offline.");
      return;
    }
    if (peer.summary.peerId === host.summary.peerId) return;

    this.sendJson(host.socket, {
      type: "webrtc.request_offer",
      fromPeerId: peer.summary.peerId,
      fromName: peer.summary.name,
    });
  }

  private handleWebRtcSignal(peer: ConnectedPeer, msg: Record<string, unknown>): void {
    const toPeerId = typeof msg.toPeerId === "string" ? msg.toPeerId : "";
    const target = this.peers.get(toPeerId);
    if (!target) return;

    this.sendJson(target.socket, {
      ...msg,
      fromPeerId: peer.summary.peerId,
    });
  }

  private getActiveHost(): ConnectedPeer | null {
    if (!this.hostPeerId) return null;
    return this.peers.get(this.hostPeerId) ?? null;
  }

  private broadcastRoomState(): void {
    const payload = JSON.stringify({
      type: "room.state",
      ...this.getSnapshot(),
    });
    for (const peer of this.peers.values()) {
      try {
        peer.socket.send(payload);
      } catch {
        // Ignore broken sockets; close event will clean them up.
      }
    }
  }

  private sendError(socket: PeerSocket, code: string, message: string): void {
    this.sendJson(socket, { type: "error", code, message });
  }

  private sendJson(socket: PeerSocket, obj: unknown): void {
    try {
      socket.send(JSON.stringify(obj));
    } catch {
      // Ignore transient send failure
    }
  }

  private parseTrack(raw: unknown): Track | null {
    if (!raw || typeof raw !== "object") return null;
    const t = raw as Record<string, unknown>;
    if (typeof t.uri !== "string" || typeof t.title !== "string") return null;
    return {
      uri: t.uri,
      id: typeof t.id === "string" ? t.id : t.uri.split(":").pop() ?? "",
      title: t.title,
      artists: typeof t.artists === "string" ? t.artists : "Unknown Artist",
      album: typeof t.album === "string" ? t.album : "",
      albumArtUrl: typeof t.albumArtUrl === "string" ? t.albumArtUrl : null,
      durationMs: typeof t.durationMs === "number" ? t.durationMs : 0,
    };
  }

  private nextId(prefix: string, nowMs: number): string {
    this.idCounter += 1;
    return `${prefix}_${nowMs}_${this.idCounter.toString(36)}`;
  }
}

