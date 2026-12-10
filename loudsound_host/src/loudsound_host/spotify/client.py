from __future__ import annotations

import logging
from typing import Any

import httpx

from loudsound_host.spotify.auth import SpotifyPkceAuth

logger = logging.getLogger(__name__)

SPOTIFY_API_BASE = "https://api.spotify.com/v1"
DEV_MODE_SEARCH_LIMIT = 10


def normalize_track(raw: dict[str, Any]) -> dict[str, Any]:
    artists_list = raw.get("artists") or []
    artists = ", ".join(a.get("name", "") for a in artists_list if a.get("name")) or "Unknown"
    album = raw.get("album") or {}
    images = album.get("images") or []
    album_art = images[0].get("url") if images else None
    uri = str(raw.get("uri", ""))
    track_id = str(raw.get("id") or uri.split(":")[-1])
    return {
        "uri": uri,
        "id": track_id,
        "title": str(raw.get("name", "Unknown Track")),
        "artists": artists,
        "album": str(album.get("name", "")),
        "albumArtUrl": album_art,
        "durationMs": int(raw.get("duration_ms", 0)),
    }


class SpotifyClient:
    """Async Spotify Web API wrapper enforcing Dev Mode limits and Host device targeting."""

    def __init__(
        self,
        auth: SpotifyPkceAuth,
        preferred_device_name: str = "",
        http_client: httpx.AsyncClient | None = None,
    ) -> None:
        self.auth = auth
        self.preferred_device_name = preferred_device_name.strip().lower()
        self._http = http_client or httpx.AsyncClient(timeout=12.0)
        self._cached_device_id: str | None = None

    async def _request(
        self,
        method: str,
        path: str,
        *,
        params: dict[str, Any] | None = None,
        json_body: dict[str, Any] | None = None,
    ) -> httpx.Response:
        token = await self.auth.get_access_token()
        url = f"{SPOTIFY_API_BASE}{path}"
        headers = {"Authorization": f"Bearer {token}"}
        resp = await self._http.request(
            method, url, params=params, json=json_body, headers=headers
        )
        if resp.status_code == 401:
            token = await self.auth.get_access_token(force_refresh=True)
            headers = {"Authorization": f"Bearer {token}"}
            resp = await self._http.request(
                method, url, params=params, json=json_body, headers=headers
            )
        return resp

    async def search_tracks(self, query: str, limit: int = DEV_MODE_SEARCH_LIMIT) -> list[dict[str, Any]]:
        clamped_limit = max(1, min(limit, DEV_MODE_SEARCH_LIMIT))
        resp = await self._request(
            "GET",
            "/search",
            params={"q": query, "type": "track", "limit": clamped_limit},
        )
        resp.raise_for_status()
        items = (resp.json().get("tracks") or {}).get("items") or []
        return [normalize_track(item) for item in items if item]

    async def resolve_host_device_id(self, force_refresh: bool = False) -> str | None:
        if self._cached_device_id and not force_refresh:
            return self._cached_device_id

        resp = await self._request("GET", "/me/player/devices")
        if resp.status_code != 200:
            return None
        devices = resp.json().get("devices") or []
        if not devices:
            return None

        if self.preferred_device_name:
            for dev in devices:
                if self.preferred_device_name in str(dev.get("name", "")).lower():
                    self._cached_device_id = dev.get("id")
                    return self._cached_device_id

        # Prefer active Computer device, then any Computer device, then any active device
        for predicate in (
            lambda d: d.get("is_active") and d.get("type") == "Computer",
            lambda d: d.get("type") == "Computer",
            lambda d: d.get("is_active"),
        ):
            for dev in devices:
                if predicate(dev) and dev.get("id"):
                    self._cached_device_id = dev["id"]
                    return self._cached_device_id

        self._cached_device_id = devices[0].get("id")
        return self._cached_device_id

    async def get_playback_state(self) -> dict[str, Any] | None:
        resp = await self._request("GET", "/me/player")
        if resp.status_code == 204:
            return None
        if resp.status_code != 200:
            logger.debug("GET /me/player returned %s", resp.status_code)
            return None
        data = resp.json()
        item = data.get("item")
        now_playing = normalize_track(item) if isinstance(item, dict) and item.get("uri") else None
        return {
            "nowPlaying": now_playing,
            "isPlaying": bool(data.get("is_playing", False)),
            "progressMs": int(data.get("progress_ms") or 0),
            "durationMs": int((now_playing or {}).get("durationMs", 0)),
        }

    async def play_track(self, uri: str) -> None:
        device_id = await self.resolve_host_device_id()
        params = {"device_id": device_id} if device_id else None
        resp = await self._request("PUT", "/me/player/play", params=params, json_body={"uris": [uri]})
        if resp.status_code == 404:
            device_id = await self.resolve_host_device_id(force_refresh=True)
            params = {"device_id": device_id} if device_id else None
            resp = await self._request(
                "PUT", "/me/player/play", params=params, json_body={"uris": [uri]}
            )
        if resp.status_code not in (200, 202, 204):
            raise RuntimeError(f"Spotify play_track failed ({resp.status_code}): {resp.text}")

    async def resume(self) -> None:
        device_id = await self.resolve_host_device_id()
        params = {"device_id": device_id} if device_id else None
        resp = await self._request("PUT", "/me/player/play", params=params)
        if resp.status_code not in (200, 202, 204):
            logger.warning("Spotify resume returned %s: %s", resp.status_code, resp.text)

    async def pause(self) -> None:
        device_id = await self.resolve_host_device_id()
        params = {"device_id": device_id} if device_id else None
        resp = await self._request("PUT", "/me/player/pause", params=params)
        if resp.status_code not in (200, 202, 204):
            logger.warning("Spotify pause returned %s: %s", resp.status_code, resp.text)

    async def next_track(self) -> None:
        device_id = await self.resolve_host_device_id()
        params = {"device_id": device_id} if device_id else None
        resp = await self._request("POST", "/me/player/next", params=params)
        if resp.status_code not in (200, 202, 204):
            logger.warning("Spotify next returned %s: %s", resp.status_code, resp.text)

    async def previous_track(self) -> None:
        device_id = await self.resolve_host_device_id()
        params = {"device_id": device_id} if device_id else None
        resp = await self._request("POST", "/me/player/previous", params=params)
        if resp.status_code not in (200, 202, 204):
            logger.warning("Spotify previous returned %s: %s", resp.status_code, resp.text)

    async def seek(self, position_ms: int) -> None:
        device_id = await self.resolve_host_device_id()
        params: dict[str, Any] = {"position_ms": max(0, int(position_ms))}
        if device_id:
            params["device_id"] = device_id
        resp = await self._request("PUT", "/me/player/seek", params=params)
        if resp.status_code not in (200, 202, 204):
            logger.warning("Spotify seek returned %s: %s", resp.status_code, resp.text)

