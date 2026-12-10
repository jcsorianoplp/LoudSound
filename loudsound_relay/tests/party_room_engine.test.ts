import { describe, expect, it } from "vitest";
import { PartyRoomEngine, PeerSocket } from "../src/party_room_engine";
import { buildIceServers, Track } from "../src/types";

class FakeSocket implements PeerSocket {
  public sent: Array<Record<string, unknown>> = [];
  public closedWith: { code?: number; reason?: string } | null = null;

  send(data: string): void {
    this.sent.push(JSON.parse(data) as Record<string, unknown>);
  }

  close(code?: number, reason?: string): void {
    this.closedWith = { code, reason };
  }

  lastMessage(): Record<string, unknown> | undefined {
    return this.sent[this.sent.length - 1];
  }
}

const sampleTrack = (id: string, title: string): Track => ({
  uri: `spotify:track:${id}`,
  id,
  title,
  artists: "NIKI",
  album: "Nicole",
  albumArtUrl: "https://example.com/art.jpg",
  durationMs: 180000,
});

describe("PartyRoomEngine", () => {
  it("enforces room passcode set by first participant", () => {
    const room = new PartyRoomEngine("KATH77");
    const hostSock = new FakeSocket();
    const badSock = new FakeSocket();
    const goodSock = new FakeSocket();

    const host = room.addPeer({
      socket: hostSock,
      name: "JC",
      role: "host",
      hostMode: "pc",
      passcode: "1234",
      iceServers: [],
    });
    expect(host.ok).toBe(true);

    const rejected = room.addPeer({
      socket: badSock,
      name: "Intruder",
      role: "listener",
      hostMode: null,
      passcode: "9999",
      iceServers: [],
    });
    expect(rejected.ok).toBe(false);
    expect(badSock.lastMessage()?.code).toBe("INVALID_PASSCODE");

    const accepted = room.addPeer({
      socket: goodSock,
      name: "Kath",
      role: "listener",
      hostMode: null,
      passcode: "1234",
      iceServers: [],
    });
    expect(accepted.ok).toBe(true);
    expect(room.getSnapshot().listeners).toHaveLength(1);
  });

  it("manages shared queue add, reorder, remove, and prioritizes queue on next", () => {
    const room = new PartyRoomEngine("KATH77");
    const hostSock = new FakeSocket();
    const kathSock = new FakeSocket();

    const host = room.addPeer({
      socket: hostSock,
      name: "JC",
      role: "host",
      hostMode: "pc",
      passcode: null,
      iceServers: [],
    });
    const kath = room.addPeer({
      socket: kathSock,
      name: "Kath",
      role: "listener",
      hostMode: null,
      passcode: null,
      iceServers: [],
    });
    if (!host.ok || !kath.ok) throw new Error("expected joins to succeed");

    // Simulate a song already playing so additions go into the queue
    room.handleMessage(
      host.peerId,
      JSON.stringify({
        type: "host.playback_update",
        playback: {
          nowPlaying: sampleTrack("0", "Now Playing"),
          isPlaying: true,
          progressMs: 10000,
          durationMs: 180000,
          audioStatus: "streaming",
        },
      }),
    );

    room.handleMessage(
      kath.peerId,
      JSON.stringify({ type: "queue.add", track: sampleTrack("1", "Track One") }),
    );
    room.handleMessage(
      kath.peerId,
      JSON.stringify({ type: "queue.add", track: sampleTrack("2", "Track Two") }),
    );

    let snap = room.getSnapshot();
    expect(snap.queue.map((q) => q.track.title)).toEqual(["Track One", "Track Two"]);
    expect(snap.queue[0].addedBy).toBe("Kath");

    // Reorder index 1 -> 0
    room.handleMessage(
      kath.peerId,
      JSON.stringify({ type: "queue.reorder", oldIndex: 1, newIndex: 0 }),
    );
    snap = room.getSnapshot();
    expect(snap.queue.map((q) => q.track.title)).toEqual(["Track Two", "Track One"]);

    // Press Next -> pops "Track Two" and dispatches play_track to host
    hostSock.sent = [];
    room.handleMessage(
      kath.peerId,
      JSON.stringify({ type: "playback.control", action: "next" }),
    );
    const cmd = hostSock.sent.find((m) => m.type === "playback.command");
    expect(cmd?.action).toBe("play_track");
    expect((cmd?.track as Track).title).toBe("Track Two");
    expect(room.getSnapshot().queue.map((q) => q.track.title)).toEqual(["Track One"]);

    // Remove remaining item
    const remainingId = room.getSnapshot().queue[0].itemId;
    room.handleMessage(
      kath.peerId,
      JSON.stringify({ type: "queue.remove", itemId: remainingId }),
    );
    expect(room.getSnapshot().queue).toHaveLength(0);
  });

  it("routes search requests and WebRTC signaling between listener and host", () => {
    const room = new PartyRoomEngine("KATH77");
    const hostSock = new FakeSocket();
    const kathSock = new FakeSocket();

    const host = room.addPeer({
      socket: hostSock,
      name: "JC",
      role: "host",
      hostMode: "mobile",
      passcode: null,
      iceServers: [],
    });
    const kath = room.addPeer({
      socket: kathSock,
      name: "Kath",
      role: "listener",
      hostMode: null,
      passcode: null,
      iceServers: [],
    });
    if (!host.ok || !kath.ok) throw new Error("expected joins to succeed");

    // Search roundtrip
    room.handleMessage(
      kath.peerId,
      JSON.stringify({ type: "search.request", requestId: "r1", query: "lowkey" }),
    );
    const forwardedSearch = hostSock.lastMessage();
    expect(forwardedSearch?.type).toBe("search.request");
    expect(forwardedSearch?.requesterPeerId).toBe(kath.peerId);

    room.handleMessage(
      host.peerId,
      JSON.stringify({
        type: "search.response",
        requestId: "r1",
        requesterPeerId: kath.peerId,
        tracks: [sampleTrack("1", "lowkey")],
        error: null,
      }),
    );
    expect(kathSock.lastMessage()?.type).toBe("search.response");

    // WebRTC offer request -> offer -> answer
    room.handleMessage(kath.peerId, JSON.stringify({ type: "webrtc.request_offer" }));
    expect(hostSock.lastMessage()?.type).toBe("webrtc.request_offer");
    expect(hostSock.lastMessage()?.fromPeerId).toBe(kath.peerId);

    room.handleMessage(
      host.peerId,
      JSON.stringify({
        type: "webrtc.offer",
        toPeerId: kath.peerId,
        sdp: "v=0",
        sdpType: "offer",
      }),
    );
    expect(kathSock.lastMessage()?.type).toBe("webrtc.offer");
    expect(kathSock.lastMessage()?.fromPeerId).toBe(host.peerId);
  });

  it("builds ICE server list with custom TURN override", () => {
    const custom = buildIceServers({
      TURN_URLS: "turn:turn.example.com:3478,turns:turn.example.com:443",
      TURN_USERNAME: "u",
      TURN_CREDENTIAL: "p",
    });
    expect(custom.some((s) => s.username === "u")).toBe(true);
    expect(custom.some((s) => s.username === "openrelayproject")).toBe(false);
  });
});

