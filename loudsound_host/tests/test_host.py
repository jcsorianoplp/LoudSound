from __future__ import annotations

from pathlib import Path

import httpx
import pytest

from loudsound_host.audio.sdp import tune_opus_music_sdp
from loudsound_host.party.controller import AutoAdvanceDetector
from loudsound_host.spotify.auth import SpotifyPkceAuth, TokenSet
from loudsound_host.spotify.client import SpotifyClient


def test_tune_opus_music_sdp_injects_stereo_192kbps() -> None:
    sample_sdp = (
        "v=0\r\n"
        "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
        "a=rtpmap:111 opus/48000/2\r\n"
        "a=fmtp:111 minptime=10;useinbandfec=1\r\n"
    )
    tuned = tune_opus_music_sdp(sample_sdp)
    assert "stereo=1" in tuned
    assert "sprop-stereo=1" in tuned
    assert "maxaveragebitrate=192000" in tuned
    assert "cbr=1" in tuned
    assert "usedtx=0" in tuned


def test_tune_opus_music_sdp_adds_fmtp_when_missing() -> None:
    sample_sdp = (
        "v=0\r\n"
        "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
        "a=rtpmap:111 opus/48000/2\r\n"
    )
    tuned = tune_opus_music_sdp(sample_sdp)
    assert "a=fmtp:111 " in tuned
    assert "maxaveragebitrate=192000" in tuned


def test_auto_advance_detector_debounces_end_of_track() -> None:
    detector = AutoAdvanceDetector(threshold_ms=1800, debounce_seconds=5.0)

    # Mid-track -> do not advance
    assert not detector.should_advance(
        now_playing_uri="spotify:track:1",
        is_playing=True,
        progress_ms=60000,
        duration_ms=180000,
        queue_length=2,
        now_ts=10.0,
    )

    # Near end with queued tracks -> advance once
    assert detector.should_advance(
        now_playing_uri="spotify:track:1",
        is_playing=True,
        progress_ms=178500,
        duration_ms=180000,
        queue_length=2,
        now_ts=12.0,
    )

    # Immediate next poll within debounce window -> do NOT double-skip
    assert not detector.should_advance(
        now_playing_uri="spotify:track:1",
        is_playing=True,
        progress_ms=179600,
        duration_ms=180000,
        queue_length=1,
        now_ts=13.5,
    )


@pytest.mark.asyncio
async def test_spotify_client_enforces_limit_10_and_retries_401(tmp_path: Path) -> None:
    seen_limits: list[str] = []
    calls = 0

    def handler(request: httpx.Request) -> httpx.Response:
        nonlocal calls
        calls += 1
        if request.url.path == "/api/token":
            return httpx.Response(
                200,
                json={"access_token": "fresh_token", "expires_in": 3600},
            )
        if request.headers.get("Authorization") == "Bearer expired_token":
            return httpx.Response(401, json={"error": {"status": 401}})
        seen_limits.append(request.url.params.get("limit", ""))
        return httpx.Response(
            200,
            json={
                "tracks": {
                    "items": [
                        {
                            "uri": "spotify:track:abc",
                            "id": "abc",
                            "name": "lowkey",
                            "artists": [{"name": "NIKI"}],
                            "album": {"name": "wanna take this downtown?", "images": [{"url": "https://img"}]},
                            "duration_ms": 171000,
                        }
                    ]
                }
            },
        )

    transport = httpx.MockTransport(handler)
    async with httpx.AsyncClient(transport=transport) as http_client:
        auth = SpotifyPkceAuth(
            client_id="cid",
            redirect_uri="http://127.0.0.1:8765/auth/callback",
            callback_port=8765,
            token_file=tmp_path / ".tokens.json",
            http_client=http_client,
        )
        auth._save_tokens(TokenSet("expired_token", "ref_tok", 9999999999.0))
        client = SpotifyClient(auth=auth, http_client=http_client)

        results = await client.search_tracks("lowkey", limit=50)
        assert seen_limits == ["10"]
        assert len(results) == 1
        assert results[0]["title"] == "lowkey"
        assert results[0]["artists"] == "NIKI"

