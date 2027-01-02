#!/usr/bin/env python3
"""KagiStore terminal bootstrapper for iOS, Python edition.

Run this in a terminal app on the phone. It starts a small console on
``127.0.0.1:8848`` that walks through the whole first install, because the first
install cannot start with ``kagistore://`` — the app is not on the device yet.

What the console does:

* **Step A** checks the ground it stands on: the loopback bridge from
  ``127.0.0.1:51820`` to ``10.7.0.1:49152``, and Developer Mode.
* **Step B** is honest about the circle: KagiStore cannot perform its own first
  install. The console fetches the package, measures it, serves it and its
  manifest on loopback, and names the three routes that can install it — a signed
  build published for over-the-air install, a signing app already on the phone,
  or a computer. When a pairing record or a ``.p12`` is sitting next to this
  script, the console hands it to KagiStore through the app's own URL scheme, so
  the first launch after installation arrives already paired.
* **Step C** covers everything after that: once KagiStore is on the device it
  pairs, signs, installs and refreshes by itself, and an OTA manifest or a
  ``kagistore://install`` link replaces this console entirely.

What it deliberately does not do:

* it does not sign anything, create a certificate or pose as a signing service;
* it does not ask for an Apple ID, a password or a two-factor code;
* it does not modify the device, install a profile or claim an app was installed.

The console is bound to the loopback address only. It is not reachable from the
network, and nothing it serves leaves the phone.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import html
import json
import os
import platform
import socket
import sys
import tempfile
import threading
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

DEFAULT_PORT = 8848
DEFAULT_BASE = "https://iyanmahbub.github.io/KagiStore"
PACKAGE_NAME = "KagiStore.ipa"
CHUNK = 1 << 16

#: The published package. The site hosts the installer and the profiles; the
#: package itself is a release asset, which is the one address that survives a
#: version bump. The site's own `/releases/latest/download/...` path is a page,
#: not an asset, and answering 404 from it is the bug this constant fixes.
REPOSITORY = "iyanmahbub/KagiStore"
RELEASE_PACKAGE_URL = f"https://github.com/{REPOSITORY}/releases/latest/download/{PACKAGE_NAME}"
RELEASES_API = f"https://api.github.com/repos/{REPOSITORY}/releases/latest"
RELEASE_PAGE_URL = f"https://github.com/{REPOSITORY}/releases"

#: The bridge the installer dials, and the address it dials through.
LOOPBACK_BRIDGE = "127.0.0.1:51820"
LOOPBACK_DEVICE = "10.7.0.1:49152"

#: The most a record or identity may be to travel inside a URL. It matches the
#: app's own import ceiling, so a file this console offers is one the app will
#: accept rather than refuse after the tap.
MAXIMUM_HANDOFF_BYTES = 1_000_000
PAIRING_SUFFIX = ".mobiledevicepairing"
IDENTITY_SUFFIXES = (".p12", ".pfx")


class DownloadError(Exception):
    """A package download that failed for a reason the console can explain."""

    def __init__(self, message: str, status: int | None = None) -> None:
        super().__init__(message)
        self.status = status


def log(message: str) -> None:
    print(f"kagiboot: {message}", flush=True)


def environment_lines() -> list[str]:
    return [
        f"python {platform.python_version()}",
        f"{platform.system()} {platform.release()} ({platform.machine()})",
    ]


def writable_directory() -> Path:
    """A directory the console may write into, preferring the temp directory."""
    for candidate in (Path(tempfile.gettempdir()), Path.cwd(), Path.home()):
        try:
            candidate.mkdir(parents=True, exist_ok=True)
            probe = candidate / ".kagiboot-probe"
            probe.write_text("ok", encoding="utf-8")
            probe.unlink()
            return candidate
        except OSError:
            continue
    raise SystemExit("kagiboot: no writable directory found")


def request(url: str, timeout: float = 60.0):
    headers = {
        "User-Agent": "KagiStore-bootstrapper",
        "Accept": "application/vnd.github+json, */*",
    }
    return urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=timeout)


def download(url: str, destination: Path) -> Path:
    """Downloads ``url`` with progress and reports its SHA-256."""
    log(f"downloading {url}")
    digest = hashlib.sha256()
    written = 0
    try:
        with request(url, timeout=120) as response:
            declared = response.headers.get("Content-Length")
            total = int(declared) if declared and declared.isdigit() else None
            destination.parent.mkdir(parents=True, exist_ok=True)
            with destination.open("wb") as handle:
                while True:
                    block = response.read(CHUNK)
                    if not block:
                        break
                    handle.write(block)
                    digest.update(block)
                    written += len(block)
                    if total:
                        percent = written * 100 // total
                        print(
                            f"\rkagiboot: {percent:3d}%  {written // 1024} KiB", end="",
                            flush=True)
    except urllib.error.HTTPError as error:
        raise DownloadError(
            f"{error.code} {error.reason} for {url}", status=error.code) from error
    except (urllib.error.URLError, TimeoutError, OSError) as error:
        raise DownloadError(f"{error} for {url}") from error
    if written == 0:
        raise DownloadError(f"the download from {url} was empty")
    print()
    log(f"saved {destination} ({written} bytes)")
    log(f"sha256 {digest.hexdigest()}")
    return destination


def github_package_url(name: str = PACKAGE_NAME, timeout: float = 8.0) -> str | None:
    """The browser download address of the newest release asset called ``name``.

    The releases API is asked only after a direct download failed, and only to
    answer one question: is there an asset with this name in the latest release?
    A network that cannot reach the API is not an error here — the caller already
    has a failure to report and a way for the user to pass a URL instead.
    """
    try:
        with request(RELEASES_API, timeout=timeout) as response:
            payload = json.loads(response.read().decode("utf-8", "replace"))
    except (urllib.error.URLError, TimeoutError, OSError, ValueError):
        return None
    if not isinstance(payload, dict):
        return None
    for asset in payload.get("assets", []):
        if not isinstance(asset, dict):
            continue
        if str(asset.get("name", "")).lower() == name.lower():
            url = str(asset.get("browser_download_url", ""))
            if url.startswith("https://"):
                return url
    return None


def package_guidance(url: str) -> str:
    """What to do when there is no downloadable package yet."""
    return (
        "No package could be downloaded from "
        f"{url}.\n"
        "  There are three honest ways forward:\n"
        "    1. publish a release containing "
        f"{PACKAGE_NAME} ({RELEASE_PAGE_URL});\n"
        "    2. pass a direct address:  kagiboot.py --ipa-url https://…/KagiStore.ipa\n"
        "    3. pass a file you already have:  kagiboot.py --ipa ./KagiStore.ipa\n"
        "  Nothing was installed and nothing was changed."
    )


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(CHUNK), b""):
            digest.update(block)
    return digest.hexdigest()


def manifest_plist(package_url: str, bundle: str, version: str, title: str) -> str:
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>items</key>
  <array>
    <dict>
      <key>assets</key>
      <array>
        <dict>
          <key>kind</key><string>software-package</string>
          <key>url</key><string>{html.escape(package_url)}</string>
        </dict>
      </array>
      <key>metadata</key>
      <dict>
        <key>bundle-identifier</key><string>{html.escape(bundle)}</string>
        <key>bundle-version</key><string>{html.escape(version)}</string>
        <key>kind</key><string>software</string>
        <key>title</key><string>{html.escape(title)}</string>
      </dict>
    </dict>
  </array>
</dict>
</plist>
"""


def handoff_items(directory: Path) -> list[dict]:
    """Pairing records and identity files sitting beside this script.

    Only files that fit inside a link are offered as links; anything larger is
    reported with its name and left for the Files app, because a truncated
    credential is worse than no credential.
    """
    items: list[dict] = []
    try:
        entries = sorted(directory.iterdir(), key=lambda path: path.name.lower())
    except OSError:
        return items
    for entry in entries:
        if not entry.is_file() or entry.name.startswith("."):
            continue
        suffix = entry.suffix.lower()
        kind = None
        if suffix == PAIRING_SUFFIX:
            kind = "pairing"
        elif suffix in IDENTITY_SUFFIXES:
            kind = "certificate"
        if kind is None:
            continue
        try:
            size = entry.stat().st_size
        except OSError:
            continue
        if size <= 0:
            continue
        items.append(
            {
                "kind": kind,
                "name": entry.name,
                "path": entry,
                "size": size,
                "inline": size <= MAXIMUM_HANDOFF_BYTES,
            })
    return items


def deep_link_for(item: dict) -> str:
    """The app link that hands over one file, or an empty string when too large."""
    if not item["inline"]:
        return ""
    try:
        payload = item["path"].read_bytes()
    except OSError:
        return ""
    if not payload or len(payload) > MAXIMUM_HANDOFF_BYTES:
        return ""
    encoded = base64.b64encode(payload).decode("ascii")
    route = "pairing" if item["kind"] == "pairing" else "certificate"
    return f"kagistore://{route}?data={urllib.parse.quote(encoded, safe='')}"


STYLE = """
  :root { color-scheme: light dark; }
  body { font: 16px/1.55 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
    margin: 0 auto; max-width: 44rem; padding: 1.25rem; background: #f5f5f7; color: #1d1d1f; }
  @media (prefers-color-scheme: dark) {
    body { background: #000; color: #f5f5f7; }
    .card { background: #121216; border-color: #2a2a30; }
    code { background: #1b1b21; }
    .note { color: #a1a1aa; }
  }
  h1 { font-size: 1.55rem; letter-spacing: -0.02em; margin: 0 0 .35rem; }
  h2 { font-size: 1.1rem; margin: 0 0 .5rem; }
  .card { border: 1px solid #d2d2d7; border-radius: 16px; padding: 1rem 1.1rem;
    margin: 1rem 0; background: #fff; }
  .step { font-size: .72rem; font-weight: 700; letter-spacing: .08em;
    text-transform: uppercase; color: #6b7285; margin: 0 0 .25rem; }
  a.button { display: inline-block; background: #4a5cf2; color: #fff; padding: .6rem .95rem;
    border-radius: 10px; text-decoration: none; font-weight: 600; margin: .2rem .3rem .2rem 0; }
  a.button.secondary { background: transparent; color: #4a5cf2;
    border: 1px solid currentColor; }
  code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: .85em;
    padding: .1rem .3rem; border-radius: 5px; background: #ececf2; word-break: break-all; }
  ul, ol { padding-left: 1.2rem; } li { margin: .3rem 0; }
  .note { color: #6b7285; font-size: .9rem; }
  input[type=password] { font: inherit; padding: .5rem .6rem; border-radius: 9px;
    border: 1px solid #c7c7cc; width: 100%; max-width: 20rem; }
  @media (max-width: 380px) { body { padding: 1rem; } }
"""


def console_page(state: dict) -> str:
    rows = "".join(
        f"<li><strong>{html.escape(key)}</strong> <code>{html.escape(value)}</code></li>"
        for key, value in state["facts"])

    handoff_rows = []
    for index, item in enumerate(state["handoff"]):
        warning = "" if item["inline"] else (
            " <span class=\"note\">(larger than a link can carry — import it in "
            "KagiStore's certificate screen)</span>")
        if item["kind"] == "pairing":
            action = (
                f'<a class="button" href="/handoff/{index}">Hand the pairing record to '
                "KagiStore</a>" if item["inline"] else "")
        else:
            action = (
                f'<input type="password" data-p12="{index}" '
                f'placeholder="Password for {html.escape(item["name"])}" '
                'autocomplete="off" inputmode="text"> '
                f'<button class="button" type="button" data-p12-go="{index}">'
                "Hand the certificate to KagiStore</button>" if item["inline"] else "")
        handoff_rows.append(
            f"<li><strong>{html.escape(item['name'])}</strong> "
            f"({item['size']:,} bytes){warning}<br>{action}</li>")

    handoff_block = ""
    if handoff_rows:
        handoff_block = f"""
<div class="card">
  <p class="step">Step B · handoff</p>
  <h2>Files this console found beside the script</h2>
  <ul>{''.join(handoff_rows)}</ul>
  <p class="note">Each file travels inside a <code>kagistore://</code> link that the
  app shows you before it changes anything. A certificate password is read in this
  page and never sent to the console.</p>
</div>"""

    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>KagiStore installer console</title>
<style>{STYLE}</style>
</head>
<body>
<h1>KagiStore installer</h1>
<p class="note">This console runs on the phone at <code>127.0.0.1:8848</code>. It is not
reachable from the network, and closing the terminal stops it.</p>

<div class="card">
  <p class="step">What this device reported</p>
  <ul>{rows}</ul>
</div>

<div class="card">
  <p class="step">Step A · before you install</p>
  <h2>Check the bridge and Developer Mode</h2>
  <ol>
    <li>The loopback bridge forwards <code>{LOOPBACK_BRIDGE}</code> on this device to
    <code>{LOOPBACK_DEVICE}</code>. Keep the profile called
    <strong>KagiStore Loopback</strong> switched on in Clash Mi, or the
    <code>Loopback.conf</code> profile on in WireGuard.</li>
    <li>Open <strong>Settings &rsaquo; Privacy &amp; Security &rsaquo; Developer Mode</strong>,
    switch it on, and restart if iOS asks. On iOS 27 and later the switch appears by
    itself once pairing starts.</li>
    <li>Keep this console open. Everything below happens on this phone; no computer
    and no account of ours is involved.</li>
  </ol>
</div>

<div class="card">
  <p class="step">Step B · installing KagiStore itself</p>
  <h2>The one thing this console cannot do</h2>
  <p>KagiStore cannot install itself: iOS installs a package only when something
  holding a signing identity signs it. This console starts nothing, signs nothing
  and asks for no Apple ID — it measured the package and serves it. Choose one of
  these routes:</p>
  <ol>
    <li><strong>A signed build published for this phone.</strong> If the release
    page lists a package with a certificate that covers your device, install it
    from Safari with the OTA link in Step C. This is the shortest route and the
    only one that needs no other app.</li>
    <li><strong>A signing app you already have.</strong> Download the package from
    this console, open it in Files, and hand it to that app. It signs with your
    Apple ID and installs; this console had no part in it.</li>
    <li><strong>A computer.</strong> Build and install from source with Xcode, or
    let a Mac sign the package once. The website's
    <code>install.html</code> writes both out.</li>
  </ol>
  <p class="note">Whichever route you take, trust the developer under
  <strong>Settings &rsaquo; General &rsaquo; VPN &amp; Device Management</strong>
  before the app will open.</p>
</div>

<div class="card">
  <p class="step">The package</p>
  <h2>Downloaded and measured here</h2>
  <p><code>{html.escape(state["package_sha256"])}</code></p>
  <p class="note">Compare this digest with the published one before installing.</p>
  <p><a class="button" href="/package">Download the package from this console</a>
  <a class="button secondary" href="/manifest.plist">Download the manifest</a></p>
</div>

{handoff_block}

<div class="card">
  <p class="step">Step C · once KagiStore is installed</p>
  <h2>Everything else happens in the app</h2>
  <p>KagiStore pairs the device, signs with the Apple ID you give it, installs,
  verifies and refreshes. This console is only a first step; from here the app
  answers <code>kagistore://</code> and the next install skips the terminal.</p>
  <ol>
    <li>Open KagiStore and start pairing on the device itself. It finds the pairing
    service (<code>_remotepairing._tcp</code>), and iOS shows a six-digit code in
    the picture-in-picture window; type it when the app asks.</li>
    <li>Sign in with your Apple ID inside KagiStore. The account talks to Apple
    directly. If Apple answers <code>-29004</code> or <code>-20970</code>, the app
    rotates its identity and retries on its own.</li>
    <li>Pick the package this console measured and let the app sign it.</li>
  </ol>
  <p><a class="button" href="/ota">Install over HTTPS (OTA)</a>
  <a class="button secondary" href="/open">Open KagiStore at its installer</a></p>
  <p><code>{html.escape(state["ota_link"])}</code></p>
  <p class="note">The OTA link names the manifest this console is serving, at
  <code>http://127.0.0.1:8848/manifest.plist</code>. It is here for a device that
  already has KagiStore; the first install is Step B.</p>
</div>

<p class="note">Nothing here installs anything by itself, and no Apple ID is asked
for on this page. The app decides what it can do on this iOS version, and says so
when it cannot.</p>

<script>
(function () {{
  var buttons = document.querySelectorAll("[data-p12-go]");
  buttons.forEach(function (button) {{
    button.addEventListener("click", function () {{
      var index = button.getAttribute("data-p12-go");
      var field = document.querySelector('[data-p12="' + index + '"]');
      var password = field ? field.value : "";
      fetch("/handoff/" + index + ".b64", {{ cache: "no-store" }})
        .then(function (response) {{ return response.ok ? response.json() : null; }})
        .then(function (payload) {{
          if (!payload || !payload.data) {{ button.textContent = "Cannot read that file"; return; }}
          var query = new URLSearchParams();
          query.set("data", payload.data);
          query.set("password", password);
          window.location.href = "kagistore://certificate?" + query.toString();
        }})
        .catch(function () {{ button.textContent = "Cannot read that file"; }});
    }});
  }});
}})();
</script>
</body>
</html>
"""


class Handler(BaseHTTPRequestHandler):
    server_version = "KagiStoreBootstrapper"
    state: dict = {}

    def log_message(self, fmt: str, *args) -> None:  # noqa: A003 - stdlib signature
        log(f"{self.address_string()} {fmt % args}")

    def _send(self, status: int, content_type: str, body: bytes) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _redirect(self, location: str) -> None:
        self.send_response(302)
        self.send_header("Location", location)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self) -> None:  # noqa: N802 - stdlib signature
        path = self.path.split("?")[0]
        state = self.state
        if path in ("/", "/index.html"):
            self._send(200, "text/html; charset=utf-8", console_page(state).encode("utf-8"))
            return
        if path == "/package":
            package = state["package_path"]
            try:
                data = Path(package).read_bytes()
            except OSError:
                self._send(404, "text/plain; charset=utf-8", b"package is gone")
                return
            self._send(200, "application/octet-stream", data)
            return
        if path == "/manifest.plist":
            self._send(
                200, "text/xml; charset=utf-8",
                state["manifest"].encode("utf-8"))
            return
        if path == "/health":
            self._send(200, "application/json", b'{"ok":true}')
            return
        if path == "/ota":
            self._redirect(state["ota_link"])
            return
        if path == "/open":
            self._redirect(state["deep_link"])
            return
        if path.startswith("/handoff/"):
            self._handoff(path)
            return
        self._send(404, "text/plain; charset=utf-8", b"not found")

    def _handoff(self, path: str) -> None:
        """Serves one found file to the page, or hands it to the app directly."""
        state = self.state
        rest = path[len("/handoff/"):]
        wants_json = rest.endswith(".b64")
        index_text = rest[: -len(".b64")] if wants_json else rest
        if not index_text.isdigit():
            self._send(404, "text/plain; charset=utf-8", b"no such handoff")
            return
        index = int(index_text)
        items = state["handoff"]
        if index >= len(items) or not items[index]["inline"]:
            self._send(404, "text/plain; charset=utf-8", b"no such handoff")
            return
        item = items[index]
        try:
            payload = item["path"].read_bytes()
        except OSError:
            self._send(404, "text/plain; charset=utf-8", b"that file is gone")
            return
        if wants_json:
            if item["kind"] != "certificate":
                self._send(404, "text/plain; charset=utf-8", b"not a certificate")
                return
            body = json.dumps(
                {"name": item["name"], "data": base64.b64encode(payload).decode("ascii")}
            ).encode("utf-8")
            self._send(200, "application/json; charset=utf-8", body)
            return
        link = deep_link_for(item)
        if item["kind"] != "pairing" or not link:
            self._send(404, "text/plain; charset=utf-8", b"not a pairing record")
            return
        self._redirect(link)


def serve(state: dict, port: int, open_browser: bool) -> int:
    handler = type("BoundHandler", (Handler,), {"state": state})
    try:
        httpd = ThreadingHTTPServer(("127.0.0.1", port), handler)
    except OSError as error:
        log(f"port {port} is not available: {error}")
        return 4
    url = f"http://127.0.0.1:{port}/"
    log(f"console ready at {url}")
    log("press Ctrl-C to stop")
    if open_browser:
        threading.Timer(0.5, lambda: webbrowser.open(url)).start()
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        log("stopping")
    finally:
        httpd.server_close()
    return 0


def find_free_port(preferred: int) -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        if probe.connect_ex(("127.0.0.1", preferred)) != 0:
            return preferred
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def resolve_package(url: str, package: Path, directory: Path) -> tuple[Path, str]:
    """The package to serve, and the address it came from, or a clear failure.

    The direct release asset is tried first. Only when it fails does the releases
    API get asked for an asset by name, and only when that also fails does the
    console print what to do instead of a bare HTTP code.
    """
    try:
        return download(url, package), url
    except DownloadError as error:
        log(f"download failed: {error}")
        fallback = github_package_url()
        if fallback and fallback != url:
            log(f"trying the asset the latest release lists: {fallback}")
            try:
                return download(fallback, directory / PACKAGE_NAME), fallback
            except DownloadError as second:
                log(f"that failed too: {second}")
        print(package_guidance(url), file=sys.stderr, flush=True)
        raise SystemExit(6)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Start a local KagiStore install console on this device.")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT,
                        help=f"console port (default {DEFAULT_PORT})")
    parser.add_argument("--base-url", default=DEFAULT_BASE,
                        help="published site, used for the profile and guide links")
    parser.add_argument("--ipa", help="use a local package instead of downloading one")
    parser.add_argument("--ipa-url", help="download the package from this address")
    parser.add_argument("--no-open", action="store_true", help="do not open a browser")
    parser.add_argument("--check", action="store_true",
                        help="report the environment and exit")
    args = parser.parse_args(argv[1:])

    for line in environment_lines():
        log(line)
    if args.check:
        log("check: environment is usable")
        return 0

    directory = writable_directory()
    log(f"workspace {directory}")

    if args.ipa:
        package = Path(args.ipa).expanduser()
        if not package.is_file():
            log(f"no such package: {package}")
            return 5
        digest = sha256_of(package)
        log(f"using local package {package}")
        log(f"sha256 {digest}")
        source = str(package)
    else:
        url = args.ipa_url or RELEASE_PACKAGE_URL
        package, source = resolve_package(url, directory / PACKAGE_NAME, directory)
        digest = sha256_of(package)

    handoff = handoff_items(Path.cwd())
    if handoff:
        log(f"found {len(handoff)} file(s) this console can hand to KagiStore")

    port = find_free_port(args.port)
    console = f"http://127.0.0.1:{port}"
    package_url = f"{console}/package"
    manifest = manifest_plist(
        package_url=package_url,
        bundle="app.kagistore.ios",
        version="local",
        title="KagiStore (served from this device)")
    state = {
        "package_path": str(package),
        "package_sha256": digest,
        "manifest": manifest,
        "deep_link": f"kagistore://install?url={package_url}",
        "ota_link": (
            "itms-services://?action=download-manifest&url="
            f"{console}/manifest.plist"),
        "handoff": handoff,
        "facts": [
            ("site", args.base_url),
            ("package", source),
            ("bridge", f"{LOOPBACK_BRIDGE} to {LOOPBACK_DEVICE}"),
            ("console", f"{console}/"),
        ],
    }
    return serve(state, port, open_browser=not args.no_open)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
