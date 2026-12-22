#!/usr/bin/env python3
"""Serve a local Sparkle appcast for lab verification. Does not publish."""
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import os

ROOT = Path(__file__).resolve().parents[1] / "build" / "sparkle" / "feed"
ROOT.mkdir(parents=True, exist_ok=True)
os.chdir(ROOT)
print(f"Sparkle verification feed http://127.0.0.1:8792 from {ROOT}")
ThreadingHTTPServer(("127.0.0.1", 8792), SimpleHTTPRequestHandler).serve_forever()
