from __future__ import annotations

import asyncio
import fractions
import logging
import math
import queue
import threading
import time
from typing import Any

import numpy as np
from aiortc import MediaStreamTrack
from av import AudioFrame

logger = logging.getLogger(__name__)

TARGET_SAMPLE_RATE = 48000
TARGET_CHANNELS = 2
FRAME_SAMPLES = 960  # 20ms at 48kHz


def _resample_stereo_s16(pcm_int16: np.ndarray, src_rate: int, src_channels: int) -> np.ndarray:
    """Convert arbitrary channel count & sample rate int16 PCM to 48kHz stereo int16."""
    if src_channels == 1:
        stereo = np.repeat(pcm_int16[:, None], 2, axis=1)
    elif src_channels >= 2:
        stereo = pcm_int16.reshape(-1, src_channels)[:, :2]
    else:
        return np.zeros((FRAME_SAMPLES, 2), dtype=np.int16)

    if src_rate == TARGET_SAMPLE_RATE:
        return np.ascontiguousarray(stereo, dtype=np.int16)

    src_len = stereo.shape[0]
    dst_len = max(1, int(round(src_len * TARGET_SAMPLE_RATE / src_rate)))
    x_old = np.linspace(0.0, 1.0, num=src_len, endpoint=False)
    x_new = np.linspace(0.0, 1.0, num=dst_len, endpoint=False)
    left = np.interp(x_new, x_old, stereo[:, 0].astype(np.float32))
    right = np.interp(x_new, x_old, stereo[:, 1].astype(np.float32))
    resampled = np.stack([left, right], axis=1)
    return np.clip(resampled, -32768, 32767).astype(np.int16)


class WasapiStereoAudioTrack(MediaStreamTrack):
    """
    Captures Windows audio (preferring VB-Audio Virtual Cable Output, falling back to
    WASAPI default speaker loopback) and emits steady 20ms 48kHz stereo AudioFrames.
    """

    kind = "audio"

    def __init__(self, preferred_device_name: str = "CABLE Output") -> None:
        super().__init__()
        self.preferred_device_name = preferred_device_name.strip().lower()
        self._pcm_queue: queue.Queue[np.ndarray] = queue.Queue(maxsize=25)
        self._stop_event = threading.Event()
        self._pts = 0
        self._start_time: float | None = None
        self.active_device_name: str = "Uninitialized"
        self.current_level_db: float = -60.0
        self.is_capturing: bool = False
        self._residual = np.zeros((0, TARGET_CHANNELS), dtype=np.int16)

        self._thread = threading.Thread(
            target=self._capture_loop,
            name="loudsound-wasapi-capture",
            daemon=True,
        )
        self._thread.start()

    def _select_device(self, pa: Any) -> dict[str, Any]:
        # 1. Look for preferred recording/loopback device (e.g. "CABLE Output (VB-Audio Virtual Cable)")
        if self.preferred_device_name:
            for idx in range(pa.get_device_count()):
                info = pa.get_device_info_by_index(idx)
                name = str(info.get("name", ""))
                if (
                    info.get("maxInputChannels", 0) >= 2
                    and self.preferred_device_name in name.lower()
                ):
                    logger.info("Selected preferred capture device: %s", name)
                    return info

        # 2. Fall back to Windows default speaker WASAPI loopback
        loopback = pa.get_default_wasapi_loopback()
        logger.info("Using Windows WASAPI loopback device: %s", loopback.get("name"))
        return loopback

    def _capture_loop(self) -> None:
        try:
            import pyaudiowpatch as pyaudio  # type: ignore
        except Exception as exc:
            logger.error("PyAudioWPatch unavailable (%s). Streaming silence fallback.", exc)
            self.active_device_name = "Silence Fallback (Non-Windows)"
            return

        pa = pyaudio.PyAudio()
        stream = None
        try:
            device = self._select_device(pa)
            self.active_device_name = str(device.get("name", "WASAPI Loopback"))
            src_rate = int(device.get("defaultSampleRate", TARGET_SAMPLE_RATE))
            src_channels = max(1, int(device.get("maxInputChannels", 2)))
            chunk_frames = max(256, int(round(src_rate * 0.02)))

            def callback(in_data: bytes, frame_count: int, time_info: Any, status: int):
                if self._stop_event.is_set():
                    return (None, pyaudio.paComplete)
                raw = np.frombuffer(in_data, dtype=np.int16)
                stereo_48k = _resample_stereo_s16(raw, src_rate, src_channels)
                self._push_resampled(stereo_48k)
                return (None, pyaudio.paContinue)

            stream = pa.open(
                format=pyaudio.paInt16,
                channels=src_channels,
                rate=src_rate,
                frames_per_buffer=chunk_frames,
                input=True,
                input_device_index=int(device["index"]),
                stream_callback=callback,
            )
            stream.start_stream()
            self.is_capturing = True
            logger.info(
                "Capturing audio from '%s' (%dHz, %dch -> 48000Hz stereo)",
                self.active_device_name,
                src_rate,
                src_channels,
            )
            while not self._stop_event.is_set() and stream.is_active():
                time.sleep(0.1)
        except Exception as exc:
            logger.exception("WASAPI capture loop failed: %s", exc)
        finally:
            self.is_capturing = False
            if stream is not None:
                try:
                    stream.stop_stream()
                    stream.close()
                except Exception:
                    pass
            pa.terminate()

    def _push_resampled(self, stereo_48k: np.ndarray) -> None:
        buf = np.concatenate([self._residual, stereo_48k], axis=0)
        while buf.shape[0] >= FRAME_SAMPLES:
            chunk = buf[:FRAME_SAMPLES]
            buf = buf[FRAME_SAMPLES:]

            rms = float(np.sqrt(np.mean(chunk.astype(np.float32) ** 2)))
            self.current_level_db = 20.0 * math.log10(max(rms, 1.0) / 32768.0)

            try:
                self._pcm_queue.put_nowait(chunk)
            except queue.Full:
                # Drop oldest frame to keep latency low (~20ms)
                try:
                    self._pcm_queue.get_nowait()
                    self._pcm_queue.put_nowait(chunk)
                except queue.Empty:
                    pass
        self._residual = buf

    async def recv(self) -> AudioFrame:
        if self._start_time is None:
            self._start_time = time.monotonic()

        target_time = self._start_time + (self._pts / TARGET_SAMPLE_RATE)
        wait_sec = target_time - time.monotonic()
        if wait_sec > 0:
            await asyncio.sleep(wait_sec)

        try:
            chunk = self._pcm_queue.get_nowait()
        except queue.Empty:
            chunk = np.zeros((FRAME_SAMPLES, TARGET_CHANNELS), dtype=np.int16)

        # PyAV packed s16 stereo expects shape (1, FRAME_SAMPLES * 2)
        packed = chunk.reshape(1, -1)
        frame = AudioFrame.from_ndarray(packed, format="s16", layout="stereo")
        frame.sample_rate = TARGET_SAMPLE_RATE
        frame.pts = self._pts
        frame.time_base = fractions.Fraction(1, TARGET_SAMPLE_RATE)
        self._pts += FRAME_SAMPLES
        return frame

    def stop(self) -> None:
        self._stop_event.set()
        super().stop()

