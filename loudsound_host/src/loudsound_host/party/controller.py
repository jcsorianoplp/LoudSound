from __future__ import annotations

import asyncio
import json
import logging
import time
import urllib.parse
from typing import Any

import websockets

from loudsound_host.audio.capture import WasapiStereoAudioTrack
from loudsound_host.audio.webrtc import WebRtcBroadcaster
from loudsound_host.config import HostSettings
from loudsound_host.spotify.client import SpotifyClient

logger = logging.getLogger(__name__)


class AutoAdvanceDetector:
    """
    Detects when the current Spotify track is about to finish (or just stopped at end)
    so the Host asks the Relay to pop and dispatch the next Shared Party Queue track.
    """

    def __init__(self, threshold_ms: int = 1800, debounce_seconds: float = 5.0) -> None:
        self.threshold_ms = threshold_ms
        self.debounce_seconds = debounce_seconds
        self._last_trigger_ts: float = 0.0
        self._last_track_uri: str | None = None
        self._was_playing: bool = False

    def should_advance(
        self,
        *,
        now_playing_uri: str | None,
        is_playing: bool,
        progress_ms: int,
        duration_ms: int,
        queue_length: int,
        now_ts: float | None = None,
    ) -> bool:
        ts = now_ts if now_ts is not None else time.monotonic()

        if now_playing_uri != self._last_track_uri:
            self._last_track_uri = now_playing_uri

        if queue_length <= 0:
            self._was_playing = is_playing
            return False

        if (ts - self._last_trigger_ts) < self.debounce_seconds:
            self._was_playing = is_playing
            return False

        near_end = (
            is_playing
            and duration_ms > 5000
            and (duration_ms - progress_ms) <= self.threshold_ms
        )
        stopped_at_end = (
            self._was_playing
            and not is_playing
            and duration_ms > 5000
            and (progress_ms == 0 or (duration_ms - progress_ms) <= self.threshold_ms + 1500)
        )

        self._was_playing = is_playing

        if near_end or stopped_at_end:
            self._last_trigger_ts = ts
            return True

        return False


class HostController:
    """Connects outbound to loudsound_relay, bridges Spotify API, and serves WebRTC audio."""

    def __init__(
        self,
        settings: HostSettings,
        spotify: SpotifyClient,
        audio_track: WasapiStereoAudioTrack,
    ) -> None:
        self.settings = settings
        self.spotify = spotify
        self.audio_track = audio_track
        self._ws: Any = None
        self._queue_length: int = 0
        self._detector = AutoAdvanceDetector()
        self._broadcaster = WebRtcBroadcaster(audio_track, self._send_json)

    def _build_ws_url(self) -> str:
        base = self.settings.normalized_relay_ws_url()
        room = urllib.parse.quote(self.settings.room_code.strip().upper())
        params: dict[str, str] = {
            "role": "host",
            "hostMode": "pc",
            "name": self.settings.host_name,
        }
        if self.settings.room_passcode:
            params["passcode"] = self.settings.room_passcode
        return f"{base}/ws/{room}?{urllib.parse.urlencode(params)}"

    async def _send_json(self, payload: dict[str, Any]) -> None:
        if self._ws is None:
            return
        try:
            await self._ws.send(json.dumps(payload))
        except Exception as exc:
            logger.debug("WebSocket send failed: %s", exc)

    async def run_forever(self) -> None:
        backoff = 1.0
        while True:
            url = self._build_ws_url()
            try:
                logger.info("Connecting to LoudSound Relay: %s", url.split("?")[0])
                async with websockets.connect(url, ping_interval=20, ping_timeout=20) as ws:
                    self._ws = ws
                    backoff = 1.0
                    logger.info(
                        "Connected as PC Host in room '%s' (Audio: %s)",
                        self.settings.room_code.upper(),
                        self.audio_track.active_device_name,
                    )
                    poll_task = asyncio.create_task(self._poll_spotify_loop())
                    try:
                        async for raw in ws:
                            if isinstance(raw, str):
                                await self._handle_message(raw)
                    finally:
                        poll_task.cancel()
                        await self._broadcaster.close_all()
                        self._ws = None
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                logger.warning("Relay connection closed (%s). Reconnecting in %.1fs...", exc, backoff)
                await asyncio.sleep(backoff)
                backoff = min(backoff * 2.0, 15.0)

    async def _handle_message(self, raw: str) -> None:
        try:
            msg = json.loads(raw)
        except json.JSONDecodeError:
            return

        msg_type = msg.get("type")

        if msg_type == "welcome":
            self._broadcaster.set_ice_servers(msg.get("iceServers") or [])
            state = msg.get("state") or {}
            self._queue_length = len(state.get("queue") or [])
            return

        if msg_type == "room.state":
            self._queue_length = len(msg.get("queue") or [])
            return

        if msg_type == "search.request":
            asyncio.create_task(self._handle_search(msg))
            return

        if msg_type == "playback.command":
            asyncio.create_task(self._handle_playback_command(msg))
            return

        if msg_type == "webrtc.request_offer":
            peer_id = msg.get("fromPeerId")
            if peer_id:
                asyncio.create_task(self._broadcaster.handle_offer_request(peer_id))
            return

        if msg_type == "webrtc.answer":
            peer_id = msg.get("fromPeerId")
            if peer_id and msg.get("sdp"):
                await self._broadcaster.handle_answer(
                    peer_id, msg["sdp"], msg.get("sdpType", "answer")
                )
            return

        if msg_type == "webrtc.ice":
            peer_id = msg.get("fromPeerId")
            if peer_id and isinstance(msg.get("candidate"), dict):
                await self._broadcaster.handle_ice_candidate(peer_id, msg["candidate"])
            return

    async def _handle_search(self, msg: dict[str, Any]) -> None:
        request_id = msg.get("requestId", "")
        requester = msg.get("requesterPeerId", "")
        query = str(msg.get("query", "")).strip()
        try:
            tracks = await self.spotify.search_tracks(query)
            await self._send_json(
                {
                    "type": "search.response",
                    "requestId": request_id,
                    "requesterPeerId": requester,
                    "tracks": tracks,
                    "error": None,
                }
            )
        except Exception as exc:
            logger.error("Spotify search failed: %s", exc)
            await self._send_json(
                {
                    "type": "search.response",
                    "requestId": request_id,
                    "requesterPeerId": requester,
                    "tracks": [],
                    "error": str(exc),
                }
            )

    async def _handle_playback_command(self, msg: dict[str, Any]) -> None:
        action = msg.get("action")
        try:
            if action == "play_track":
                track = msg.get("track") or {}
                uri = track.get("uri")
                if uri:
                    logger.info("Playing track '%s' (requested by %s)", track.get("title"), msg.get("fromName"))
                    await self.spotify.play_track(uri)
            elif action == "play":
                await self.spotify.resume()
            elif action == "pause":
                await self.spotify.pause()
            elif action == "next":
                await self.spotify.next_track()
            elif action == "previous":
                await self.spotify.previous_track()
            elif action == "seek":
                await self.spotify.seek(int(msg.get("positionMs", 0)))
        except Exception as exc:
            logger.error("Playback command '%s' failed: %s", action, exc)

    async def _poll_spotify_loop(self) -> None:
        while True:
            try:
                state = await self.spotify.get_playback_state()
                now_playing = state["nowPlaying"] if state else None
                is_playing = bool(state["isPlaying"]) if state else False
                progress_ms = int(state["progressMs"]) if state else 0
                duration_ms = int(state["durationMs"]) if state else 0

                audio_status = (
                    "streaming"
                    if self.audio_track.is_capturing
                    else "idle"
                )
                await self._send_json(
                    {
                        "type": "host.playback_update",
                        "playback": {
                            "nowPlaying": now_playing,
                            "isPlaying": is_playing,
                            "progressMs": progress_ms,
                            "durationMs": duration_ms,
                            "audioStatus": audio_status,
                            "captureLevelDb": round(self.audio_track.current_level_db, 1),
                        },
                    }
                )

                if self._detector.should_advance(
                    now_playing_uri=(now_playing or {}).get("uri"),
                    is_playing=is_playing,
                    progress_ms=progress_ms,
                    duration_ms=duration_ms,
                    queue_length=self._queue_length,
                ):
                    logger.info("Track ending -> requesting next track from Shared Party Queue")
                    await self._send_json({"type": "queue.pop_next"})
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                logger.debug("Spotify poll error: %s", exc)

            await asyncio.sleep(self.settings.poll_interval_seconds)

