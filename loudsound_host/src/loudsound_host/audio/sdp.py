from __future__ import annotations

import re

OPUS_MUSIC_PARAMS = {
    "minptime": "10",
    "useinbandfec": "1",
    "stereo": "1",
    "sprop-stereo": "1",
    "maxaveragebitrate": "192000",
    "cbr": "1",
    "usedtx": "0",
}


def tune_opus_music_sdp(sdp: str) -> str:
    """
    Tune WebRTC SDP Opus fmtp line for high-fidelity 48kHz stereo music
    (192kbps stereo, CBR, FEC on, DTX off) instead of default mono voice mode.
    """
    newline = "\r\n" if "\r\n" in sdp else "\n"
    lines = sdp.splitlines()

    opus_payload_type: str | None = None
    for line in lines:
        match = re.match(r"^a=rtpmap:(\d+)\s+opus/48000(?:/2)?", line, re.IGNORECASE)
        if match:
            opus_payload_type = match.group(1)
            break

    if not opus_payload_type:
        return sdp

    fmtp_prefix = f"a=fmtp:{opus_payload_type} "
    found_fmtp = False
    output: list[str] = []

    for line in lines:
        if line.startswith(fmtp_prefix):
            found_fmtp = True
            existing_raw = line[len(fmtp_prefix) :].strip()
            params: dict[str, str] = {}
            for pair in existing_raw.split(";"):
                pair = pair.strip()
                if not pair:
                    continue
                if "=" in pair:
                    k, v = pair.split("=", 1)
                    params[k.strip()] = v.strip()
            params.update(OPUS_MUSIC_PARAMS)
            encoded = ";".join(f"{k}={v}" for k, v in params.items())
            output.append(f"{fmtp_prefix}{encoded}")
        else:
            output.append(line)

    if not found_fmtp:
        # Insert fmtp right after rtpmap for opus
        final_lines: list[str] = []
        encoded = ";".join(f"{k}={v}" for k, v in OPUS_MUSIC_PARAMS.items())
        rtpmap_prefix = f"a=rtpmap:{opus_payload_type} "
        for line in output:
            final_lines.append(line)
            if line.startswith(rtpmap_prefix):
                final_lines.append(f"{fmtp_prefix}{encoded}")
        output = final_lines

    return newline.join(output) + (newline if sdp.endswith(("\n", "\r\n")) else "")

