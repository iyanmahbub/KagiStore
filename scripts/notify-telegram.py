#!/usr/bin/env python3
"""Send build status and, when small enough, an unsigned IPA to Telegram."""
from __future__ import annotations

import json
import os
import urllib.error
import urllib.request
from pathlib import Path

bot = os.environ.get("TELEGRAM_BOT_TOKEN", "").strip()
chat = os.environ.get("TELEGRAM_CHAT_ID", "").strip()
if not bot or not chat:
    print("Telegram delivery skipped: TELEGRAM_BOT_TOKEN or TELEGRAM_CHAT_ID is not configured.")
    raise SystemExit(0)
status = os.environ.get("BUILD_STATUS", "unknown")
channel = os.environ.get("BUILD_CHANNEL", "unknown")
run_url = os.environ.get("BUILD_URL", "")
ipa_value = os.environ.get("IPA_PATH", "")
ipa = Path(ipa_value) if ipa_value else None
size = ipa.stat().st_size if ipa and ipa.is_file() else 0
caption = (
    f"KagiStore {channel} build: {status}\n"
    f"Build: {os.environ.get('BUILD_NUMBER', 'unavailable')}\n"
    f"Size: {size:,} bytes\n"
    f"SHA-256: {os.environ.get('BUILD_SHA256', 'unavailable')}\n"
    f"Actions: {run_url}"
)
base = f"https://api.telegram.org/bot{bot}"
try:
    if status == "success" and ipa and ipa.is_file() and size < 50 * 1024 * 1024:
        boundary = "----KagiStoreCIFileBoundary7MA4YWxk"
        body = bytearray()
        body.extend(f"--{boundary}\r\nContent-Disposition: form-data; name=\"chat_id\"\r\n\r\n{chat}\r\n".encode())
        body.extend(f"--{boundary}\r\nContent-Disposition: form-data; name=\"caption\"\r\n\r\n{caption[:900]}\r\n".encode())
        body.extend(
            f"--{boundary}\r\nContent-Disposition: form-data; name=\"document\"; filename=\"{ipa.name}\"\r\n"
            "Content-Type: application/octet-stream\r\n\r\n".encode()
        )
        body.extend(ipa.read_bytes())
        body.extend(f"\r\n--{boundary}--\r\n".encode())
        req = urllib.request.Request(
            f"{base}/sendDocument", data=bytes(body),
            headers={"Content-Type": f"multipart/form-data; boundary={boundary}"}, method="POST",
        )
    else:
        if size >= 50 * 1024 * 1024:
            caption += "\nIPA exceeds Telegram's 50 MiB bot upload limit; use the Actions artifact."
        req = urllib.request.Request(
            f"{base}/sendMessage",
            data=json.dumps({"chat_id": chat, "text": caption[:4000]}).encode(),
            headers={"Content-Type": "application/json"}, method="POST",
        )
    with urllib.request.urlopen(req, timeout=20) as response:
        result = json.loads(response.read(256_000).decode("utf-8"))
    if not result.get("ok"):
        raise RuntimeError("Telegram API returned ok=false")
    print("Telegram build status delivered.")
except Exception as error:
    print(f"::warning title=Telegram delivery failed::{type(error).__name__}")
