# LoudSound Protocol v1 Specification

This document defines the unified JSON-over-WebSocket & WebRTC signaling protocol shared by:
- **`loudsound_relay`** (Cloudflare Workers + Durable Objects cloud relay)
- **`loudsound_host`** (Headless Windows PC Host)
- **`loudsound_app`** (Flutter Android App — both Listener Mode and Mobile Host Mode)

Because all three components speak this exact contract, Listener phones work identically whether the active Host is your Windows PC or your Android Phone.

---

## 1. WebSocket Connection

### Endpoint
```text
wss://<relay-host>/ws/<roomCode>?role=<role>&name=<displayName>&passcode=<optional>&hostMode=<pc|mobile>
```

| Query Param | Required | Values / Notes |
| :--- | :--- | :--- |
| `roomCode` (path) | Yes | Uppercase alphanumeric room code (e.g. `KATH77`, 3–24 chars) |
| `role` | Yes | `host` or `listener` |
| `name` | Yes | Display name shown in listener list and *"Added by ..."* chips |
| `passcode` | Optional | Shared room passcode. First client in an empty room sets the room passcode (if provided); subsequent clients must match it. |
| `hostMode` | If `role=host` | `pc` or `mobile` |

### HTTP Endpoints on Relay
- `GET /health` -> `{ "ok": true, "service": "loudsound-relay", "version": "1.0.0" }`
- `GET /ice` -> `{ "iceServers": [ ... ] }` (STUN + optional TURN server list)

---

## 2. Core Data Models

### `Track`
```json
{
  "uri": "spotify:track:4uLU6hMCjMI75M1A2tKUQC",
  "id": "4uLU6hMCjMI75M1A2tKUQC",
  "title": "lowkey",
  "artists": "NIKI",
  "album": "wanna take this downtown?",
  "albumArtUrl": "https://i.scdn.co/image/...",
  "durationMs": 171234
}
```

### `QueueItem`
```json
{
  "itemId": "q_1733800000_ab12",
  "track": { "...Track" },
  "addedBy": "Kath",
  "addedAtMs": 1733800000000
}
```

### `PlaybackState`
```json
{
  "nowPlaying": { "...Track or null" },
  "isPlaying": true,
  "progressMs": 42150,
  "durationMs": 171234,
  "hostMode": "pc",
  "audioStatus": "streaming",
  "captureLevelDb": -14.2,
  "updatedAtMs": 1733800042150
}
```
- `audioStatus`: `"idle"` | `"streaming"` | `"capture_blocked"` | `"offline"`

### `PeerSummary`
```json
{
  "peerId": "p_9f2a1b",
  "name": "Kath",
  "role": "listener",
  "hostMode": null,
  "joinedAtMs": 1733800000000
}
```

---

## 3. Server (Relay) → Client Messages

### `welcome` (Sent immediately on connect)
```json
{
  "type": "welcome",
  "peerId": "p_9f2a1b",
  "roomCode": "KATH77",
  "iceServers": [
    { "urls": "stun:stun.cloudflare.com:3478" },
    { "urls": "stun:stun.l.google.com:19302" }
  ],
  "state": { "...RoomSnapshot" }
}
```

### `room.state` (Broadcast whenever listeners, host, queue, or playback changes)
```json
{
  "type": "room.state",
  "roomCode": "KATH77",
  "host": { "...PeerSummary or null" },
  "listeners": [ { "...PeerSummary" } ],
  "queue": [ { "...QueueItem" } ],
  "playback": { "...PlaybackState" }
}
```

### `search.response` (Routed back to requesting peer)
```json
{
  "type": "search.response",
  "requestId": "req_123",
  "tracks": [ { "...Track" } ],
  "error": null
}
```

### `playback.command` (Forwarded from Relay to active Host)
```json
{
  "type": "playback.command",
  "fromPeerId": "p_9f2a1b",
  "fromName": "Kath",
  "action": "play" | "pause" | "next" | "previous" | "seek" | "play_track",
  "positionMs": 42000,
  "track": { "...Track (only for play_track)" }
}
```

### `error`
```json
{
  "type": "error",
  "code": "INVALID_PASSCODE" | "NO_ACTIVE_HOST" | "SPOTIFY_ERROR" | "BAD_REQUEST",
  "message": "Human-readable explanation"
}
```

---

## 4. Client → Relay Messages

### `ping` / `pong`
```json
{ "type": "ping", "ts": 1733800000000 }
```
Relay responds with `{ "type": "pong", "ts": 1733800000000 }`.

### `search.request` (Listener or Host → Relay → Active Host)
```json
{
  "type": "search.request",
  "requestId": "req_123",
  "query": "NIKI lowkey"
}
```
Relay attaches `requesterPeerId` and forwards to active Host. Host queries Spotify Web API (`limit=10`) and replies with `search.response` containing `requesterPeerId`.

### `queue.add`
```json
{
  "type": "queue.add",
  "track": { "...Track" },
  "playNow": false
}
```
- If `playNow: true`, Relay sends `playback.command` (`action: "play_track"`) directly to the Host.
- If `playNow: false`, Relay appends a `QueueItem` (tagged with sender's `name`). If nothing is currently playing (`playback.nowPlaying == null`), the Relay pops and dispatches it immediately to the Host so tapping a song in an empty room starts music right away.

### `queue.remove`
```json
{ "type": "queue.remove", "itemId": "q_1733800000_ab12" }
```

### `queue.reorder`
```json
{ "type": "queue.reorder", "oldIndex": 2, "newIndex": 0 }
```

### `queue.pop_next` (Host → Relay)
Sent by the active Host when the current track finishes (or when a user presses `next`):
```json
{ "type": "queue.pop_next" }
```
Relay pops `queue[0]` (if present), broadcasts updated `room.state`, and sends `playback.command` (`action: "play_track"`, `track: popped.track`) back to the Host.

### `playback.control` (Any peer → Relay → Host)
```json
{
  "type": "playback.control",
  "action": "play" | "pause" | "next" | "previous" | "seek",
  "positionMs": 42000
}
```
Note: When `action == "next"` and the Relay's shared queue is non-empty, the Relay immediately pops the next queued track and dispatches `play_track` to the Host so the shared Party Queue always takes priority over Spotify's unrelated autoplay recommendations!

### `host.playback_update` (Host → Relay)
Sent periodically (~1.5–2s) and immediately on track/state change:
```json
{
  "type": "host.playback_update",
  "playback": { "...PlaybackState" }
}
```

---

## 5. WebRTC Audio Signaling (Stereo 192kbps Opus)

1. Listener connects to room and sees an active `host`.
2. Listener sends:
   ```json
   { "type": "webrtc.request_offer" }
   ```
3. Relay forwards `{ "type": "webrtc.request_offer", "fromPeerId": "<listenerPeerId>" }` to the active Host.
4. Host creates an `RTCPeerConnection` for `<listenerPeerId>`, attaches the 48kHz stereo audio track, creates an SDP Offer (munged with `stereo=1;sprop-stereo=1;maxaveragebitrate=192000;cbr=1;useinbandfec=1;usedtx=0`), and sends:
   ```json
   {
     "type": "webrtc.offer",
     "toPeerId": "<listenerPeerId>",
     "sdp": "v=0...",
     "sdpType": "offer"
   }
   ```
5. Listener applies the offer, creates an SDP Answer (preserving stereo Opus fmtp), and replies with:
   ```json
   {
     "type": "webrtc.answer",
     "toPeerId": "<hostPeerId>",
     "sdp": "v=0...",
     "sdpType": "answer"
   }
   ```
6. Both sides trickle ICE candidates via:
   ```json
   {
     "type": "webrtc.ice",
     "toPeerId": "<targetPeerId>",
     "candidate": {
       "candidate": "candidate:...",
       "sdpMid": "0",
       "sdpMLineIndex": 0
     }
   }
   ```
7. If a listener disconnects or switches Wi-Fi ↔ Mobile Data, they simply reconnect WebSocket and send `webrtc.request_offer` again; Host tears down the stale peer connection for that peer and spins up a fresh one.

