from __future__ import annotations

import logging
from typing import Any, Awaitable, Callable

from aiortc import (
    RTCConfiguration,
    RTCIceCandidate,
    RTCIceServer,
    RTCPeerConnection,
    RTCSessionDescription,
)
from aiortc.contrib.media import MediaRelay
from aiortc.sdp import candidate_from_sdp

from loudsound_host.audio.capture import WasapiStereoAudioTrack
from loudsound_host.audio.sdp import tune_opus_music_sdp

logger = logging.getLogger(__name__)

SendSignalFn = Callable[[dict[str, Any]], Awaitable[None]]


def _parse_ice_servers(raw_servers: list[dict[str, Any]]) -> list[RTCIceServer]:
    result: list[RTCIceServer] = []
    for entry in raw_servers:
        urls = entry.get("urls")
        if not urls:
            continue
        result.append(
            RTCIceServer(
                urls=urls,
                username=entry.get("username"),
                credential=entry.get("credential"),
            )
        )
    return result


class WebRtcBroadcaster:
    """1-to-N WebRTC stereo Opus broadcaster backed by a single WASAPI capture track."""

    def __init__(self, audio_track: WasapiStereoAudioTrack, send_signal: SendSignalFn) -> None:
        self.audio_track = audio_track
        self.send_signal = send_signal
        self._relay = MediaRelay()
        self._peers: dict[str, RTCPeerConnection] = {}
        self._ice_servers: list[RTCIceServer] = []

    def set_ice_servers(self, raw_servers: list[dict[str, Any]]) -> None:
        self._ice_servers = _parse_ice_servers(raw_servers)

    async def handle_offer_request(self, peer_id: str) -> None:
        await self.close_peer(peer_id)

        config = RTCConfiguration(iceServers=self._ice_servers)
        pc = RTCPeerConnection(configuration=config)
        self._peers[peer_id] = pc

        relayed_track = self._relay.subscribe(self.audio_track, buffered=False)
        pc.addTrack(relayed_track)

        @pc.on("connectionstatechange")
        async def on_state_change() -> None:
            logger.info("WebRTC peer %s connection state: %s", peer_id, pc.connectionState)
            if pc.connectionState in ("failed", "closed"):
                await self.close_peer(peer_id)

        offer = await pc.createOffer()
        tuned_offer = RTCSessionDescription(
            sdp=tune_opus_music_sdp(offer.sdp),
            type=offer.type,
        )
        await pc.setLocalDescription(tuned_offer)

        # Wait briefly for ICE gathering to complete (aiortc bundles candidates in localDescription)
        await self.send_signal(
            {
                "type": "webrtc.offer",
                "toPeerId": peer_id,
                "sdp": tune_opus_music_sdp(pc.localDescription.sdp),
                "sdpType": pc.localDescription.type,
            }
        )
        logger.info("Sent stereo Opus WebRTC offer to peer %s", peer_id)

    async def handle_answer(self, peer_id: str, sdp: str, sdp_type: str = "answer") -> None:
        pc = self._peers.get(peer_id)
        if not pc:
            return
        await pc.setRemoteDescription(
            RTCSessionDescription(sdp=tune_opus_music_sdp(sdp), type=sdp_type)
        )
        logger.info("Applied WebRTC answer from peer %s", peer_id)

    async def handle_ice_candidate(self, peer_id: str, candidate_dict: dict[str, Any]) -> None:
        pc = self._peers.get(peer_id)
        if not pc:
            return
        raw_candidate = candidate_dict.get("candidate")
        if not raw_candidate:
            return
        try:
            cand_str = raw_candidate.replace("candidate:", "", 1)
            candidate: RTCIceCandidate = candidate_from_sdp(cand_str)
            candidate.sdpMid = candidate_dict.get("sdpMid")
            candidate.sdpMLineIndex = candidate_dict.get("sdpMLineIndex")
            await pc.addIceCandidate(candidate)
        except Exception as exc:
            logger.debug("Ignoring ICE candidate for %s: %s", peer_id, exc)

    async def close_peer(self, peer_id: str) -> None:
        pc = self._peers.pop(peer_id, None)
        if pc is not None:
            await pc.close()

    async def close_all(self) -> None:
        for peer_id in list(self._peers.keys()):
            await self.close_peer(peer_id)

