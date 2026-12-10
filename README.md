# LoudSound

**LoudSound** is a private, low-latency online radio station and shared Spotify listening party built for two phones with USB earphones—working over **Wi-Fi or mobile data** with **zero extra VPN apps** and **zero local SDK installs** required to build.

## Architecture Overview

| Folder | Component | Purpose |
| :--- | :--- | :--- |
| [`loudsound_relay/`](loudsound_relay/) | **Cloud Relay** (Cloudflare Workers + Durable Objects) | Room presence, shared Party Queue, WebRTC SDP/ICE signaling, and STUN/TURN config |
| [`loudsound_host/`](loudsound_host/) | **PC Host** (Python → `LoudSoundHost-Windows.exe`) | Captures Spotify Desktop audio via VB-Cable / Windows WASAPI loopback and streams 192kbps Stereo Opus over WebRTC |
| [`loudsound_app/`](loudsound_app/) | **Mobile App** (Flutter Android → `LoudSound-Android.apk`) | Listener UI (Search, Shared Queue, Now Playing, USB-earphone Hi-Fi Stereo WebRTC) **plus** Mobile Host Mode (No-PC Mode via Android `AudioPlaybackCapture`) |
| [`.github/workflows/ci_build.yml`](.github/workflows/ci_build.yml) | **Cloud CI & Builds** | Runs tests and automatically compiles `LoudSound-Android.apk` & `LoudSoundHost-Windows.exe` in GitHub Actions |

## Quick Start

Read the step-by-step guide in [`docs/SETUP_GUIDE.md`](docs/SETUP_GUIDE.md) and the wire contract in [`docs/protocol.md`](docs/protocol.md).

