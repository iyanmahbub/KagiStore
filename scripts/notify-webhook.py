#!/usr/bin/env python3
"""Optional release/build webhook notifier. Never log the configured URL or response body."""
from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request
from urllib.parse import urlsplit

url = os.environ.get("WEBHOOK", "").strip()
if not url:
    print("Webhook notification skipped: NOTIFY_WEBHOOK_URL is not configured.")
    raise SystemExit(0)
parts = urlsplit(url)
if parts.scheme != "https" or not parts.hostname or parts.username or parts.password or parts.fragment:
    print("::warning title=Webhook skipped::NOTIFY_WEBHOOK_URL must be an HTTPS endpoint without userinfo or fragment.")
    raise SystemExit(0)
payload = {
    "repository": os.environ.get("GITHUB_REPOSITORY", ""),
    "channel": os.environ.get("BUILD_CHANNEL", ""),
    "sha256": os.environ.get("BUILD_SHA256", ""),
    "sizeBytes": int(os.environ.get("BUILD_SIZE", "0") or "0"),
    "runUrl": os.environ.get("BUILD_URL", ""),
}
request = urllib.request.Request(
    url,
    data=json.dumps(payload).encode("utf-8"),
    headers={"Content-Type": "application/json", "User-Agent": "KagiStore-CI/1.0"},
    method="POST",
)
try:
    with urllib.request.urlopen(request, timeout=10) as response:
        if not 200 <= response.status < 300:
            raise RuntimeError(f"HTTP {response.status}")
    print("Webhook notification sent.")
except Exception as error:
    print(f"::warning title=Webhook notification failed::{type(error).__name__}")
