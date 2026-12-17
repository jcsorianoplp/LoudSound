from __future__ import annotations

import asyncio
import logging
import sys

from loudsound_host.audio.capture import WasapiStereoAudioTrack
from loudsound_host.config import load_settings
from loudsound_host.party.controller import HostController
from loudsound_host.spotify.auth import SpotifyPkceAuth
from loudsound_host.spotify.client import SpotifyClient


def _configure_logging() -> None:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
        datefmt="%H:%M:%S",
    )
    logging.getLogger("aioice").setLevel(logging.WARNING)
    logging.getLogger("aiortc").setLevel(logging.WARNING)


def _pause_if_needed() -> None:
    if getattr(sys, "frozen", False):
        try:
            input("\nPress Enter to exit...")
        except Exception:
            pass


async def _async_main() -> None:
    settings = load_settings()
    if not settings.spotify_client_id or not settings.relay_url:
        print(
            "\n[LoudSound Host] Missing configuration!\n\n"
            "Create a `.env` file in the same folder as LoudSoundHost-Windows.exe (or edit .env.example and rename it to .env) with:\n"
            "  SPOTIFY_CLIENT_ID=<your_spotify_client_id>\n"
            "  RELAY_URL=wss://loudsound-relay.<your-subdomain>.workers.dev\n"
            "  ROOM_CODE=KATH77\n"
        )
        _pause_if_needed()
        sys.exit(1)

    auth = SpotifyPkceAuth(
        client_id=settings.spotify_client_id,
        redirect_uri=settings.redirect_uri,
        callback_port=settings.oauth_callback_port,
        token_file=settings.token_file,
    )
    # Trigger one-time PKCE authorization immediately on startup
    await auth.get_access_token()

    spotify = SpotifyClient(
        auth=auth,
        preferred_device_name=settings.spotify_device_name,
    )
    audio_track = WasapiStereoAudioTrack(
        preferred_device_name=settings.audio_device_name,
    )
    controller = HostController(settings=settings, spotify=spotify, audio_track=audio_track)

    try:
        await controller.run_forever()
    finally:
        audio_track.stop()


def run() -> None:
    _configure_logging()
    try:
        asyncio.run(_async_main())
    except KeyboardInterrupt:
        print("\n[LoudSound Host] Shutting down. Goodbye!")
    except Exception as exc:
        logging.exception("Fatal error during host execution: %s", exc)
        _pause_if_needed()
        sys.exit(1)


if __name__ == "__main__":
    run()

