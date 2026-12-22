#!/usr/bin/env python3
"""Verify the local VType relay against the real Groq API.

Prints timings and status only. Does not print API keys, tickets, or transcripts.
"""
from __future__ import annotations

import json
import os
import subprocess
import time
import urllib.error
import urllib.request
import wave
from pathlib import Path

API = os.environ.get("VTYPE_LAB_API", "http://127.0.0.1:8790")
RELAY = os.environ.get("VTYPE_RELAY", "http://127.0.0.1:8787")
ROOT = Path(__file__).resolve().parents[1]
SHORT_WAV = ROOT / "build/device-audio/short.wav"
LONG_AIFF = ROOT / "build/device-audio/long.aiff"


def groq_key() -> str:
    path = ROOT / "relay/.dev.vars"
    if not path.exists():
        return ""
    for line in path.read_text().splitlines():
        if line.startswith("GROQ_API_KEY="):
            return line.split("=", 1)[1].strip()
    return ""


def key_ready() -> bool:
    value = groq_key()
    return len(value) >= 30 and value != "local-dev-placeholder"


def request(url, method="GET", token=None, body=None, raw=None, headers=None, timeout=180):
    hdrs = dict(headers or {})
    data = None
    if raw is not None:
        data = raw
    elif body is not None:
        data = json.dumps(body).encode()
        hdrs.setdefault("Content-Type", "application/json")
    if token:
        hdrs["Authorization"] = "Bearer " + token
    req = urllib.request.Request(url, data=data, method=method, headers=hdrs)
    started = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            payload = json.loads(resp.read().decode() or "{}")
            return resp.status, payload, time.time() - started
    except urllib.error.HTTPError as err:
        payload = json.loads(err.read().decode() or "{}")
        return err.code, payload, time.time() - started


def ten_minute_wav() -> bytes:
    out = ROOT / "build/device-audio/ten-minute-16k.wav"
    if out.exists() and out.stat().st_size > 19_000_000:
        return out.read_bytes()
    subprocess.check_call([
        "afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
        str(LONG_AIFF), str(out),
    ])
    data = out.read_bytes()
    if len(data) < 19_000_000:
        # Pad with silence to the required 10-minute size if the source is shorter.
        with wave.open(str(out), "rb") as src:
            params = src.getparams()
            frames = src.readframes(src.getnframes())
        need = 16000 * 2 * 600
        if len(frames) < need:
            frames += b"\x00" * (need - len(frames))
        with wave.open(str(out), "wb") as dst:
            dst.setparams(params)
            dst.writeframes(frames[:need])
        data = out.read_bytes()
    return data


def groq_direct_transcribe(wav: bytes) -> tuple[int, float, int]:
    boundary = "----VTypeVerifyBoundary"
    parts = []
    def add_field(name: str, value: str) -> None:
        parts.append(
            f"--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n".encode()
        )
    add_field("model", "whisper-large-v3-turbo")
    add_field("response_format", "verbose_json")
    add_field("temperature", "0")
    add_field("language", "ja")
    parts.append(
        (
            f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\n"
            "Content-Type: audio/wav\r\n\r\n"
        ).encode()
        + wav
        + b"\r\n"
    )
    parts.append(f"--{boundary}--\r\n".encode())
    body = b"".join(parts)
    req = urllib.request.Request(
        "https://api.groq.com/openai/v1/audio/transcriptions",
        data=body,
        method="POST",
        headers={
            "Authorization": "Bearer " + groq_key(),
            "Content-Type": f"multipart/form-data; boundary={boundary}",
            "User-Agent": "VTypeRelayVerify/0.1",
        },
    )
    started = time.time()
    try:
        with urllib.request.urlopen(req, timeout=180) as resp:
            payload = json.loads(resp.read().decode() or "{}")
            return resp.status, time.time() - started, len(payload.get("text") or "")
    except urllib.error.HTTPError as err:
        err.read()
        return err.code, time.time() - started, 0


def main() -> int:
    if not key_ready():
        print("groq_key_ready False")
        print("relay/.dev.vars に VType Relay キーを保存してから再実行してください。")
        return 2

    email = os.environ.get("VTYPE_LAB_EMAIL", "").strip()
    if not email:
        print("VTYPE_LAB_EMAIL を設定してください。")
        return 2
    status, session, _ = request(API + "/api/auth/local-session", "POST", body={"email": email})
    print("local_session", status)
    token = session.get("token")
    import hashlib, base64, os as _os
    verifier = base64.urlsafe_b64encode(_os.urandom(48)).decode().rstrip("=")
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    redirect = "http://127.0.0.1:54321/vtype-auth"
    status, issued, _ = request(API + "/api/vtype?action=handoff", "POST", token=token, body={
        "challenge": challenge, "redirect_uri": redirect
    })
    print("handoff", status)
    status, exchanged, _ = request(API + "/api/vtype?action=exchange", "POST", body={
        "code": issued.get("code"), "verifier": verifier, "redirect_uri": redirect
    })
    print("exchange", status, bool(exchanged.get("ticket")))
    ticket = exchanged.get("ticket")

    status, me, elapsed = request(RELAY + "/v1/me", token=ticket)
    print("relay_me", status, "elapsed", round(elapsed, 2))

    short = SHORT_WAV.read_bytes()
    direct_status, direct_elapsed, direct_chars = groq_direct_transcribe(short)
    print("direct_short_asr", direct_status, "elapsed", round(direct_elapsed, 2), "chars", direct_chars)

    status, asr, elapsed = request(
        RELAY + "/v1/transcribe", "POST", token=ticket, raw=short,
        headers={"Content-Type": "audio/wav", "X-VType-Language": "ja"},
    )
    print("short_asr", status, "elapsed", round(elapsed, 2), "chars", len(asr.get("text") or ""), "has_error", bool(asr.get("error")))
    if direct_status == 200 and status == 200:
        print("relay_overhead_short", round(elapsed - direct_elapsed, 2))

    if status == 200 and asr.get("text"):
        status, fmt, elapsed = request(
            RELAY + "/v1/format", "POST", token=ticket,
            body={"transcript": asr.get("text"), "dictionary": []},
        )
        print("short_format", status, "elapsed", round(elapsed, 2), "chars", len(fmt.get("text") or ""))

    status, bad, elapsed = request(
        RELAY + "/v1/transcribe", "POST", token=ticket, raw=b"not-a-wav",
        headers={"Content-Type": "audio/wav"},
    )
    print("error_recovery_bad_audio", status, bad.get("error"), "elapsed", round(elapsed, 2))
    status, summary, _ = request(API + "/api/vtype?action=admin-summary", token=token)
    print("reserved_after_error", summary.get("reservedUsd"))
    status, recovered, elapsed = request(
        RELAY + "/v1/transcribe", "POST", token=ticket, raw=short,
        headers={"Content-Type": "audio/wav", "X-VType-Language": "ja"},
    )
    print("error_recovery_retry", status, "elapsed", round(elapsed, 2), "chars", len(recovered.get("text") or ""))

    long_wav = ten_minute_wav()
    print("ten_min_bytes", len(long_wav))
    status, long_asr, elapsed = request(
        RELAY + "/v1/transcribe", "POST", token=ticket, raw=long_wav,
        headers={"Content-Type": "audio/wav", "X-VType-Language": "ja"},
        timeout=300,
    )
    print("ten_min_asr", status, "elapsed", round(elapsed, 2), "chars", len(long_asr.get("text") or ""), "has_error", bool(long_asr.get("error")))
    if status == 200 and long_asr.get("text"):
        status, long_fmt, elapsed = request(
            RELAY + "/v1/format", "POST", token=ticket,
            body={"transcript": long_asr.get("text"), "dictionary": []},
            timeout=180,
        )
        print("ten_min_format", status, "elapsed", round(elapsed, 2), "chars", len(long_fmt.get("text") or ""))

    status, summary, _ = request(API + "/api/vtype?action=admin-summary", token=token)
    totals = summary.get("totals") or {}
    print("usage_dictations", totals.get("dictations"), "seconds", round(totals.get("audioSeconds") or 0), "yen", totals.get("estimatedYen"))
    print("budget_cap", summary.get("monthlyYenCap"), "reserved", summary.get("reservedUsd"))

    status, capped, _ = request(API + "/api/vtype?action=admin-settings", "POST", token=token, body={"monthlyYenCap": 1})
    print("cap_set_1", capped.get("monthlyYenCap"))
    status, blocked, _ = request(
        RELAY + "/v1/transcribe", "POST", token=ticket, raw=short,
        headers={"Content-Type": "audio/wav"},
    )
    print("budget_block", status, blocked.get("error"))
    request(API + "/api/vtype?action=admin-settings", "POST", token=token, body={"monthlyYenCap": 1000})
    status, after_cap, elapsed = request(
        RELAY + "/v1/transcribe", "POST", token=ticket, raw=short,
        headers={"Content-Type": "audio/wav", "X-VType-Language": "ja"},
    )
    print("budget_restore_retry", status, "elapsed", round(elapsed, 2), "chars", len(after_cap.get("text") or ""))

    status, summary, _ = request(API + "/api/vtype?action=admin-summary", token=token)
    print("errors_recorded", len(summary.get("errors") or []))
    print("ticket_still_valid", request(RELAY + "/v1/me", token=ticket)[0])
    print("ticket_reuse_after_work", request(API + "/api/vtype?action=me", token=ticket)[0])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
