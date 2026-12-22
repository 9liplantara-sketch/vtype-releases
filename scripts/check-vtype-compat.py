#!/usr/bin/env python3
"""Check Worker and Vercel API compatibility before and after production deploys.

Prints status codes and non-secret budget fields only. Never prints tickets,
emails, transcripts, or flush secrets.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

API = "https://ta-rabo-works.vercel.app"
RELAY = "https://vtype-relay.9liplant-ara.workers.dev"
REQUIRED_API = (
    ("GET", "me", 401),
    ("GET", "ledgerSnapshot", 401),
    ("POST", "ledgerFlush", 401),
    ("POST", "reserve", 401),
    ("POST", "reserveMany", 401),
    ("GET", "download-status", 401),
)
UA = "VType-Lab/compat-check"


def request(url: str, method: str = "GET", token: str | None = None, data: bytes | None = None, headers: dict | None = None, timeout: int = 60):
    hdrs = {"User-Agent": UA}
    if headers:
        hdrs.update(headers)
    if token:
        hdrs["Authorization"] = "Bearer " + token
    req = urllib.request.Request(url, data=data, headers=hdrs, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()


def lab_ticket() -> str:
    out = subprocess.check_output(
        [
            "security",
            "find-generic-password",
            "-s",
            "com.looped.whisper.lab.apikey",
            "-a",
            "vtype-relay-session",
            "-w",
        ],
        text=True,
    ).strip()
    if len(out) < 20:
        raise SystemExit("lab ticket is missing")
    return out


def check_origin_main_source() -> None:
    repo = Path("/Users/ta_rabo/Projects/ta-rabo-works")
    try:
        handler = subprocess.check_output(
            ["git", "-C", str(repo), "show", "origin/main:lib/vtype-handler.js"],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except subprocess.CalledProcessError:
        print("origin/main source unavailable")
        return
    missing = [name for name in ("ledgerSnapshot", "ledgerFlush") if name not in handler]
    if missing:
        print("origin/main missing " + ",".join(missing))
        print("A later GitHub deploy from main can remove the recovered API.")
    else:
        print("origin/main has ledgerSnapshot and ledgerFlush")


def check_required_endpoints() -> None:
    for method, action, expected in REQUIRED_API:
        data = b"{}" if method == "POST" else None
        status, body = request(
            f"{API}/api/vtype?action={action}",
            method=method,
            data=data,
            headers={"Content-Type": "application/json"} if data else None,
        )
        snippet = body[:80].decode("utf-8", "replace")
        print(f"api {method} {action} {status}")
        if status == 404 or b"not_found" in body:
            raise SystemExit(f"required API action missing: {action}")
        if status != expected:
            raise SystemExit(f"unexpected status for {action}: {status} {snippet}")


def check_health() -> None:
    status, body = request(f"{RELAY}/health")
    print(f"worker health {status} {body.decode('utf-8', 'replace')}")
    if status != 200:
        raise SystemExit("worker health failed")
    payload = json.loads(body)
    if payload.get("ledger") != "durable-objects":
        raise SystemExit("worker ledger is not durable-objects")


def check_authenticated(wait_ttl: bool) -> None:
    token = lab_ticket()
    status, body = request(f"{API}/api/vtype?action=ledgerSnapshot", token=token)
    print(f"auth snapshot {status}")
    if status != 200:
        raise SystemExit(f"authenticated ledgerSnapshot failed: {status}")
    snap = json.loads(body)
    print(
        "budget",
        {
            "groqYenCap": snap.get("groqYenCap"),
            "infraReserveYen": snap.get("infraReserveYen"),
            "totalOpsYenCap": snap.get("totalOpsYenCap"),
            "usdJpy": snap.get("usdJpy"),
            "spentUsd": snap.get("spentUsd"),
            "reservedUsd": snap.get("reservedUsd"),
            "usedSeconds": snap.get("usedSeconds"),
            "monthlyAudioSecondsLimit": snap.get("monthlyAudioSecondsLimit"),
        },
    )
    status, body = request(f"{RELAY}/v1/me", token=token)
    print(f"auth worker me {status}")
    if status != 200:
        raise SystemExit("authenticated worker /v1/me failed")
    me = json.loads(body)
    usage = me.get("usage") if isinstance(me.get("usage"), dict) else {}
    print(
        "user_limit",
        {
            "vtypeEnabled": me.get("vtypeEnabled"),
            "audioSeconds": usage.get("audioSeconds"),
            "monthlyAudioSecondsLimit": usage.get("monthlyAudioSecondsLimit"),
            "dictations": usage.get("dictations"),
        },
    )
    if wait_ttl:
        print("wait_permission_ttl_65s")
        time.sleep(65)
        status, body = request(f"{API}/api/vtype?action=ledgerSnapshot", token=token)
        print(f"post_ttl snapshot {status}")
        if status != 200:
            raise SystemExit("ledgerSnapshot failed after permission cache expiry")
        status, body = request(
            f"{RELAY}/v1/dictate",
            method="POST",
            token=token,
            data=b"RIFF",
            headers={"Content-Type": "audio/wav", "X-VType-Duration-Seconds": "1"},
        )
        print(f"post_ttl dictate {status} {body[:80].decode('utf-8', 'replace')}")
        # A tiny invalid WAV must not 404. 400/502 are acceptable here; 401/404 are not.
        if status in (401, 403, 404):
            raise SystemExit("authenticated dictate failed after permission cache expiry")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--auth", action="store_true", help="also run authenticated checks")
    parser.add_argument("--wait-ttl", action="store_true", help="wait out the 60s permission cache")
    args = parser.parse_args()
    check_health()
    check_required_endpoints()
    check_origin_main_source()
    if args.auth or args.wait_ttl:
        check_authenticated(wait_ttl=args.wait_ttl)
    print("COMPAT_OK")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError:
        print("lab ticket lookup failed", file=sys.stderr)
        raise SystemExit(1)
