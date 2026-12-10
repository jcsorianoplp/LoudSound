from __future__ import annotations

import sys
from pathlib import Path
from pydantic_settings import BaseSettings, SettingsConfigDict


def app_base_dir() -> Path:
    """Resolve directory next to executable when bundled with PyInstaller, else CWD."""
    if getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parent
    return Path.cwd()


class HostSettings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )

    spotify_client_id: str = ""
    relay_url: str = ""
    room_code: str = "KATH77"
    room_passcode: str = ""
    host_name: str = "PC Host"
    audio_device_name: str = "CABLE Output"
    spotify_device_name: str = ""
    oauth_callback_port: int = 8765
    poll_interval_seconds: float = 1.5

    @property
    def redirect_uri(self) -> str:
        return f"http://127.0.0.1:{self.oauth_callback_port}/auth/callback"

    @property
    def token_file(self) -> Path:
        return app_base_dir() / ".tokens.json"

    def normalized_relay_ws_url(self) -> str:
        base = self.relay_url.strip().rstrip("/")
        if base.startswith("https://"):
            base = "wss://" + base[len("https://") :]
        elif base.startswith("http://"):
            base = "ws://" + base[len("http://") :]
        return base


def load_settings() -> HostSettings:
    env_path = app_base_dir() / ".env"
    if env_path.exists():
        return HostSettings(_env_file=env_path)
    return HostSettings()

