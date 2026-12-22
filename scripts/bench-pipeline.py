#!/usr/bin/env python3
"""Compare personal Groq and lab relay timings. Prints numbers only."""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build" / "bench"
RELAY = "https://vtype-relay.9liplant-ara.workers.dev"
FORMAT_SYSTEM = (
    "あなたは日本語の音声認識結果を、読みやすい文章に整える係です。"
    "出力は整えた本文だけにしてください。前置き、説明、引用符は付けないでください。"
)

SAMPLES = {
    "short": "今日の研究会は三時からです。資料は共有フォルダに置いてあります。",
    "medium": (
        "今日の研究会では、素材の観察結果を先に共有します。"
        "次に、試作した椅子の座り心地と、表面の仕上げについて話します。"
        "最後に、来週までの作業分担と、必要な道具の確認をします。"
        "質問があれば、途中でも止めて聞いてください。"
    ),
    "long": (
        "今日の研究会では、まず先週からの進捗を順番に確認します。"
        "素材班は、木と金属の接合部について、強度と見た目の両方を記録しました。"
        "空間班は、展示台の高さと照明の位置を変えて、作品の見え方を比べました。"
        "途中で分かった問題は、接着の待ち時間が足りないと、表面にわずかなずれが出ることです。"
        "そのため、次回は乾燥時間を延ばし、固定具の位置も二つ増やします。"
        "費用は八万四千円ではありません。見積もりはまだ確定していないので、発注しません。"
        "原本は郵送しません。必要な人には、研究室の共有フォルダから見られるようにします。"
        "一週目は観察、二週目は試作、三週目は記録の整理、という予定で進めます。"
        "最後に、各自が来週までに持ってくるものと、工房の予約状況を確認します。"
        "質問や修正があれば、この場で出してください。"
    ),
}


def run(cmd: list[str]) -> None:
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def keychain(service: str, account: str) -> str:
    result = subprocess.run(
        ["security", "find-generic-password", "-s", service, "-a", account, "-w"],
        check=False,
        capture_output=True,
        text=True,
    )
    return (result.stdout or "").strip()


def make_wav(name: str, text: str) -> Path:
    OUT.mkdir(parents=True, exist_ok=True)
    aiff = OUT / f"{name}.aiff"
    wav = OUT / f"{name}.wav"
    run(["say", "-v", "Kyoko", "-o", str(aiff), text])
    run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)])
    return wav


def wav_seconds(path: Path) -> float:
    data = path.read_bytes()
    if len(data) < 44:
        return 0.0
    sample_rate = int.from_bytes(data[24:28], "little")
    channels = int.from_bytes(data[22:24], "little")
    bits = int.from_bytes(data[34:36], "little")
    bytes_per_second = sample_rate * channels * (bits / 8)
    if not bytes_per_second:
        return 0.0
    return max(0.0, (len(data) - 44) / bytes_per_second)


def request(url: str, data: bytes, headers: dict[str, str], timeout: float = 90) -> tuple[int, bytes, float]:
    headers = {"User-Agent": "VType/0.1.1 CFNetwork Darwin", **headers}
    req = urllib.request.Request(url, data=data, headers=headers, method="POST")
    started = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            body = response.read()
            return response.status, body, time.perf_counter() - started
    except urllib.error.HTTPError as error:
        return error.code, error.read(), time.perf_counter() - started


def groq_transcribe(wav: Path, api_key: str) -> dict:
    boundary = "----VTypeBench"
    fields = [
        ("model", "whisper-large-v3-turbo"),
        ("response_format", "json"),
        ("temperature", "0"),
        ("language", "ja"),
    ]
    body = bytearray()
    for name, value in fields:
        body.extend(f"--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n".encode())
    audio = wav.read_bytes()
    body.extend(
        f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\n"
        f"Content-Type: audio/wav\r\n\r\n".encode()
    )
    body.extend(audio)
    body.extend(f"\r\n--{boundary}--\r\n".encode())
    status, raw, elapsed = request(
        "https://api.groq.com/openai/v1/audio/transcriptions",
        bytes(body),
        {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": f"multipart/form-data; boundary={boundary}",
        },
    )
    text = ""
    error = ""
    if status == 200:
        text = str(json.loads(raw.decode()).get("text") or "").strip()
    else:
        decoded = raw.decode(errors="replace")
        try:
            parsed = json.loads(decoded)
            error = str(parsed.get("error") or parsed)[:160]
        except json.JSONDecodeError:
            error = decoded[:160].replace("\n", " ")
    return {"status": status, "seconds": elapsed, "chars": len(text), "text": text, "bytes": len(audio), "error": error}


def groq_format(transcript: str, api_key: str) -> dict:
    payload = json.dumps(
        {
            "model": "openai/gpt-oss-120b",
            "temperature": 0,
            "reasoning_effort": "low",
            "include_reasoning": False,
            "messages": [
                {"role": "system", "content": FORMAT_SYSTEM},
                {"role": "user", "content": f"音声認識結果:\n{transcript}"},
            ],
        }
    ).encode()
    status, raw, elapsed = request(
        "https://api.groq.com/openai/v1/chat/completions",
        payload,
        {"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"},
    )
    chars = 0
    if status == 200:
        choices = json.loads(raw.decode()).get("choices") or [{}]
        chars = len(str(((choices[0] or {}).get("message") or {}).get("content") or "").strip())
    return {"status": status, "seconds": elapsed, "chars": chars}


def relay_transcribe(wav: Path, ticket: str) -> dict:
    audio = wav.read_bytes()
    started = time.perf_counter()
    status, raw, elapsed = request(
        f"{RELAY}/v1/transcribe",
        audio,
        {
            "Authorization": f"Bearer {ticket}",
            "Content-Type": "audio/wav",
            "X-VType-Language": "ja",
        },
    )
    text = ""
    if status == 200:
        text = str(json.loads(raw.decode()).get("text") or "").strip()
    return {
        "status": status,
        "seconds": elapsed,
        "chars": len(text),
        "text": text,
        "bytes": len(audio),
        "wall": time.perf_counter() - started,
    }


def relay_format(transcript: str, ticket: str) -> dict:
    payload = json.dumps({"transcript": transcript, "dictionary": []}).encode()
    status, raw, elapsed = request(
        f"{RELAY}/v1/format",
        payload,
        {"Authorization": f"Bearer {ticket}", "Content-Type": "application/json"},
    )
    chars = 0
    if status == 200:
        chars = len(str(json.loads(raw.decode()).get("text") or "").strip())
    return {"status": status, "seconds": elapsed, "chars": chars}


def relay_dictate(wav: Path, ticket: str) -> dict:
    audio = wav.read_bytes()
    status, raw, elapsed = request(
        f"{RELAY}/v1/dictate",
        audio,
        {
            "Authorization": f"Bearer {ticket}",
            "Content-Type": "audio/wav",
            "X-VType-Language": "ja",
            "X-VType-Duration-Seconds": str(round(wav_seconds(wav), 3)),
        },
    )
    text = ""
    formatted_chars = 0
    timing = {}
    format_error = ""
    if status == 200:
        parsed = json.loads(raw.decode())
        text = str(parsed.get("text") or "").strip()
        formatted_chars = len(str(parsed.get("formatted") or "").strip())
        timing = parsed.get("timing") or {}
        format_error = str(parsed.get("formatError") or "")
    return {
        "status": status,
        "seconds": elapsed,
        "chars": len(text),
        "formattedChars": formatted_chars,
        "formatError": format_error,
        "reserveSeconds": timing.get("reserveSeconds"),
        "recognizeSeconds": timing.get("recognizeSeconds"),
        "formatSeconds": timing.get("formatSeconds"),
        "bytes": len(audio),
    }


def relay_me(ticket: str) -> dict:
    req = urllib.request.Request(
        f"{RELAY}/v1/me",
        headers={
            "Authorization": f"Bearer {ticket}",
            "User-Agent": "VType/0.1.1 CFNetwork Darwin",
        },
        method="GET",
    )
    started = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=30) as response:
            response.read()
            return {"status": response.status, "seconds": time.perf_counter() - started}
    except urllib.error.HTTPError as error:
        return {"status": error.code, "seconds": time.perf_counter() - started}


def summarize(label: str, rows: list[dict]) -> None:
    print(label)
    for row in rows:
        print(json.dumps(row, ensure_ascii=False))


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--path", choices=["personal", "lab", "both"], default="both")
    parser.add_argument("--label", default="baseline")
    parser.add_argument("--only", choices=["short", "medium", "long"])
    parser.add_argument("--dictate", action="store_true")
    args = parser.parse_args()

    names = [args.only] if args.only else list(SAMPLES)
    wavs = {name: make_wav(name, SAMPLES[name]) for name in names}
    report: dict = {"label": args.label, "samples": {}}
    for name, wav in wavs.items():
        report["samples"][name] = {
            "seconds": round(wav_seconds(wav), 3),
            "bytes": wav.stat().st_size,
        }

    if args.path in ("personal", "both"):
        api_key = keychain("com.looped.whisper.apikey", "groq-api-key")
        if not api_key:
            raise SystemExit("personal Groq key is missing")
        personal_rows = []
        for name, wav in wavs.items():
            encode_started = time.perf_counter()
            wav.read_bytes()
            encode_seconds = time.perf_counter() - encode_started
            asr = groq_transcribe(wav, api_key)
            formatted = groq_format(asr["text"], api_key) if asr["text"] else {"status": 0, "seconds": 0, "chars": 0}
            personal_rows.append(
                {
                    "path": "personal",
                    "sample": name,
                    "audioSeconds": report["samples"][name]["seconds"],
                    "wavBytes": report["samples"][name]["bytes"],
                    "encodeSeconds": round(encode_seconds, 3),
                    "asrStatus": asr["status"],
                    "asrError": asr.get("error", ""),
                    "asrSeconds": round(asr["seconds"], 3),
                    "asrChars": asr["chars"],
                    "formatStatus": formatted["status"],
                    "formatSeconds": round(formatted["seconds"], 3),
                    "formatChars": formatted["chars"],
                    "totalSeconds": round(encode_seconds + asr["seconds"] + formatted["seconds"], 3),
                }
            )
        report["personal"] = personal_rows
        summarize("personal", personal_rows)

    if args.path in ("lab", "both"):
        ticket = keychain("com.looped.whisper.lab.apikey", "vtype-relay-session")
        if not ticket:
            report["lab"] = {"error": "lab ticket missing"}
            print(json.dumps(report["lab"], ensure_ascii=False))
        else:
            me = relay_me(ticket)
            lab_rows = []
            for name, wav in wavs.items():
                encode_started = time.perf_counter()
                wav.read_bytes()
                encode_seconds = time.perf_counter() - encode_started
                if args.dictate:
                    dictated = relay_dictate(wav, ticket)
                    lab_rows.append(
                        {
                            "path": "lab-dictate",
                            "sample": name,
                            "audioSeconds": report["samples"][name]["seconds"],
                            "wavBytes": report["samples"][name]["bytes"],
                            "encodeSeconds": round(encode_seconds, 3),
                            "authSeconds": round(me["seconds"], 3),
                            "authStatus": me["status"],
                            "dictateStatus": dictated["status"],
                            "dictateSeconds": round(dictated["seconds"], 3),
                            "asrChars": dictated["chars"],
                            "formatChars": dictated["formattedChars"],
                            "formatError": dictated["formatError"],
                            "reserveSeconds": dictated["reserveSeconds"],
                            "recognizeSeconds": dictated["recognizeSeconds"],
                            "formatSeconds": dictated["formatSeconds"],
                            "totalSeconds": round(encode_seconds + dictated["seconds"], 3),
                        }
                    )
                    continue
                asr = relay_transcribe(wav, ticket)
                formatted = relay_format(asr["text"], ticket) if asr["text"] else {"status": 0, "seconds": 0, "chars": 0}
                lab_rows.append(
                    {
                        "path": "lab",
                        "sample": name,
                        "audioSeconds": report["samples"][name]["seconds"],
                        "wavBytes": report["samples"][name]["bytes"],
                        "encodeSeconds": round(encode_seconds, 3),
                        "authSeconds": round(me["seconds"], 3),
                        "authStatus": me["status"],
                        "asrStatus": asr["status"],
                        "asrSeconds": round(asr["seconds"], 3),
                        "asrChars": asr["chars"],
                        "formatStatus": formatted["status"],
                        "formatSeconds": round(formatted["seconds"], 3),
                        "formatChars": formatted["chars"],
                        "totalSeconds": round(encode_seconds + asr["seconds"] + formatted["seconds"], 3),
                    }
                )
            report["lab"] = lab_rows
            summarize("lab", lab_rows)

    OUT.mkdir(parents=True, exist_ok=True)
    out = OUT / f"{args.label}.json"
    # Drop transcript text before writing.
    safe = json.loads(json.dumps(report))
    out.write_text(json.dumps(safe, ensure_ascii=False, indent=2) + "\n")
    print(f"wrote {out}")


if __name__ == "__main__":
    main()
