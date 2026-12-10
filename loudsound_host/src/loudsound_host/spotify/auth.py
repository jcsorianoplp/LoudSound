from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import logging
import secrets
import time
import urllib.parse
import webbrowser
from dataclasses import dataclass
from pathlib import Path

import httpx

logger = logging.getLogger(__name__)

SPOTIFY_AUTH_URL = "https://accounts.spotify.com/authorize"
SPOTIFY_TOKEN_URL = "https://accounts.spotify.com/api/token"
SPOTIFY_SCOPES = (
    "user-read-playback-state "
    "user-modify-playback-state "
    "user-read-currently-playing"
)


@dataclass
class TokenSet:
    access_token: str
    refresh_token: str
    expires_at: float

    def is_expired(self, leeway_seconds: float = 60.0) -> bool:
        return time.time() >= (self.expires_at - leeway_seconds)

    def to_dict(self) -> dict:
        return {
            "access_token": self.access_token,
            "refresh_token": self.refresh_token,
            "expires_at": self.expires_at,
        }

    @classmethod
    def from_dict(cls, data: dict) -> "TokenSet":
        return cls(
            access_token=str(data["access_token"]),
            refresh_token=str(data["refresh_token"]),
            expires_at=float(data.get("expires_at", 0.0)),
        )


def generate_pkce_pair() -> tuple[str, str]:
    verifier = secrets.token_urlsafe(64)[:96]
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    challenge = base64.urlsafe_b64encode(digest).decode("ascii").rstrip("=")
    return verifier, challenge


class SpotifyPkceAuth:
    """Manages Spotify OAuth 2.0 PKCE authentication and token persistence."""

    def __init__(
        self,
        client_id: str,
        redirect_uri: str,
        callback_port: int,
        token_file: Path,
        http_client: httpx.AsyncClient | None = None,
    ) -> None:
        self.client_id = client_id
        self.redirect_uri = redirect_uri
        self.callback_port = callback_port
        self.token_file = token_file
        self._http = http_client or httpx.AsyncClient(timeout=15.0)
        self._tokens: TokenSet | None = self._load_tokens()
        self._lock = asyncio.Lock()

    def _load_tokens(self) -> TokenSet | None:
        if not self.token_file.exists():
            return None
        try:
            data = json.loads(self.token_file.read_text(encoding="utf-8"))
            return TokenSet.from_dict(data)
        except Exception as exc:
            logger.warning("Failed to read token cache %s: %s", self.token_file, exc)
            return None

    def _save_tokens(self, tokens: TokenSet) -> None:
        self._tokens = tokens
        self.token_file.write_text(
            json.dumps(tokens.to_dict(), indent=2),
            encoding="utf-8",
        )

    async def get_access_token(self, force_refresh: bool = False) -> str:
        async with self._lock:
            if self._tokens is None:
                await self._interactive_login()
            assert self._tokens is not None

            if force_refresh or self._tokens.is_expired():
                await self._refresh()

            return self._tokens.access_token

    async def _refresh(self) -> None:
        assert self._tokens is not None
        resp = await self._http.post(
            SPOTIFY_TOKEN_URL,
            data={
                "grant_type": "refresh_token",
                "refresh_token": self._tokens.refresh_token,
                "client_id": self.client_id,
            },
            headers={"Content-Type": "application/x-www-form-urlencoded"},
        )
        if resp.status_code != 200:
            logger.warning("Spotify refresh failed (%s), re-running login.", resp.status_code)
            await self._interactive_login()
            return

        body = resp.json()
        new_tokens = TokenSet(
            access_token=body["access_token"],
            refresh_token=body.get("refresh_token", self._tokens.refresh_token),
            expires_at=time.time() + float(body.get("expires_in", 3600)),
        )
        self._save_tokens(new_tokens)

    async def _interactive_login(self) -> None:
        verifier, challenge = generate_pkce_pair()
        state = secrets.token_urlsafe(16)
        code_future: asyncio.Future[str] = asyncio.get_running_loop().create_future()

        async def handle_callback(
            reader: asyncio.StreamReader,
            writer: asyncio.StreamWriter,
        ) -> None:
            try:
                raw_line = await reader.readline()
                request_line = raw_line.decode("utf-8", errors="ignore").strip()
                parts = request_line.split(" ")
                path = parts[1] if len(parts) >= 2 else "/"
                parsed = urllib.parse.urlparse(path)
                params = urllib.parse.parse_qs(parsed.query)

                if params.get("state", [""])[0] != state:
                    html = "<h1>LoudSound Auth Error</h1><p>State mismatch.</p>"
                elif "code" in params:
                    if not code_future.done():
                        code_future.set_result(params["code"][0])
                    html = (
                        "<h1>LoudSound Connected!</h1>"
                        "<p>Spotify Premium authorized. You can close this tab now.</p>"
                    )
                else:
                    err = params.get("error", ["unknown"])[0]
                    if not code_future.done():
                        code_future.set_exception(RuntimeError(f"Spotify auth error: {err}"))
                    html = f"<h1>LoudSound Auth Failed</h1><p>{err}</p>"

                body = html.encode("utf-8")
                response = (
                    b"HTTP/1.1 200 OK\r\n"
                    b"Content-Type: text/html; charset=utf-8\r\n"
                    + f"Content-Length: {len(body)}\r\n".encode("ascii")
                    + b"Connection: close\r\n\r\n"
                    + body
                )
                writer.write(response)
                await writer.drain()
            finally:
                writer.close()
                await writer.wait_closed()

        server = await asyncio.start_server(handle_callback, "127.0.0.1", self.callback_port)
        query = urllib.parse.urlencode(
            {
                "client_id": self.client_id,
                "response_type": "code",
                "redirect_uri": self.redirect_uri,
                "code_challenge_method": "S256",
                "code_challenge": challenge,
                "scope": SPOTIFY_SCOPES,
                "state": state,
            }
        )
        auth_url = f"{SPOTIFY_AUTH_URL}?{query}"

        logger.info("Opening browser for one-time Spotify Premium authorization...")
        logger.info("If the browser does not open automatically, visit:\n%s", auth_url)
        webbrowser.open(auth_url)

        try:
            auth_code = await asyncio.wait_for(code_future, timeout=300.0)
        finally:
            server.close()
            await server.wait_closed()

        resp = await self._http.post(
            SPOTIFY_TOKEN_URL,
            data={
                "grant_type": "authorization_code",
                "code": auth_code,
                "redirect_uri": self.redirect_uri,
                "client_id": self.client_id,
                "code_verifier": verifier,
            },
            headers={"Content-Type": "application/x-www-form-urlencoded"},
        )
        resp.raise_for_status()
        body = resp.json()
        self._save_tokens(
            TokenSet(
                access_token=body["access_token"],
                refresh_token=body["refresh_token"],
                expires_at=time.time() + float(body.get("expires_in", 3600)),
            )
        )
        logger.info("Spotify PKCE authorization saved to %s", self.token_file)

