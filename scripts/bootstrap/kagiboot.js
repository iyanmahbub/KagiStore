#!/usr/bin/env node
// KagiStore terminal bootstrapper for iOS, Node edition.
//
// The same console as the Python edition, for a terminal whose only runtime is
// Node: it reports the environment, downloads the published package (or uses
// --ipa / --ipa-url), prints the SHA-256, and serves a console on 127.0.0.1:8848
// that walks through the first install in three steps — the bridge and Developer
// Mode, pairing and signing on the device, then the OTA and kagistore:// links an
// already-installed copy uses to update.
//
// It does not sign anything, ask for an Apple ID, install a profile, or claim an
// app was installed. The console binds to the loopback address only.
"use strict";

const crypto = require("crypto");
const fs = require("fs");
const http = require("http");
const https = require("https");
const os = require("os");
const path = require("path");

const DEFAULTS = {
  port: 8848,
  base: "https://iyanmahbub.github.io/KagiStore",
  package: "KagiStore.ipa"
};

// The published package is a release asset. The site's own
// /releases/latest/download/... path is a page, not an asset, and answering 404
// from it is the bug this constant fixes.
const REPOSITORY = "iyanmahbub/KagiStore";
const RELEASE_PACKAGE_URL =
  `https://github.com/${REPOSITORY}/releases/latest/download/${DEFAULTS.package}`;
const RELEASES_API = `https://api.github.com/repos/${REPOSITORY}/releases/latest`;
const RELEASE_PAGE_URL = `https://github.com/${REPOSITORY}/releases`;

const LOOPBACK_BRIDGE = "127.0.0.1:51820";
const LOOPBACK_DEVICE = "10.7.0.1:49152";
const MAXIMUM_HANDOFF_BYTES = 1000000;
const PAIRING_SUFFIX = ".mobiledevicepairing";
const IDENTITY_SUFFIXES = [".p12", ".pfx"];

function log(message) {
  process.stdout.write(`kagiboot: ${message}\n`);
}

function parseArguments(argv) {
  const options = { ...DEFAULTS, open: true, check: false, ipa: null, ipaUrl: null };
  for (let i = 0; i < argv.length; i += 1) {
    const argument = argv[i];
    switch (argument) {
      case "--port": options.port = Number(argv[++i]); break;
      case "--base-url": options.base = argv[++i]; break;
      case "--ipa": options.ipa = argv[++i]; break;
      case "--ipa-url": options.ipaUrl = argv[++i]; break;
      case "--no-open": options.open = false; break;
      case "--check": options.check = true; break;
      case "--help":
      case "-h":
        process.stdout.write(
          "usage: kagiboot.js [--port 8848] [--base-url URL] [--ipa FILE] "
          + "[--ipa-url URL] [--no-open] [--check]\n");
        process.exit(0);
        break;
      default:
        log(`ignoring unknown argument ${argument}`);
    }
  }
  if (!Number.isInteger(options.port) || options.port <= 0 || options.port > 65535) {
    throw new Error(`invalid port: ${options.port}`);
  }
  return options;
}

function environmentLines() {
  return [
    `node ${process.version}`,
    `${os.platform()} ${os.release()} (${os.arch()})`
  ];
}

function writableDirectory() {
  const candidates = [os.tmpdir(), process.cwd(), os.homedir()];
  for (const candidate of candidates) {
    try {
      fs.mkdirSync(candidate, { recursive: true });
      const probe = path.join(candidate, ".kagiboot-probe");
      fs.writeFileSync(probe, "ok");
      fs.unlinkSync(probe);
      return candidate;
    } catch (error) {
      continue;
    }
  }
  throw new Error("no writable directory found");
}

function requestStream(url, redirects = 0) {
  return new Promise((resolve, reject) => {
    const client = url.startsWith("https:") ? https : http;
    const request = client.get(
      url,
      {
        headers: {
          "user-agent": "KagiStore-bootstrapper",
          accept: "application/vnd.github+json, */*"
        }
      },
      (response) => {
        const status = response.statusCode || 0;
        if (status >= 300 && status < 400 && response.headers.location && redirects < 5) {
          response.resume();
          const next = new URL(response.headers.location, url).toString();
          resolve(requestStream(next, redirects + 1));
          return;
        }
        if (status !== 200) {
          response.resume();
          reject(new Error(`HTTP ${status} for ${url}`));
          return;
        }
        resolve(response);
      });
    request.setTimeout(120000, () => request.destroy(new Error("timed out")));
    request.on("error", reject);
  });
}

async function download(url, destination) {
  log(`downloading ${url}`);
  const response = await requestStream(url);
  const total = Number(response.headers["content-length"] || 0);
  const hash = crypto.createHash("sha256");
  let written = 0;
  await new Promise((resolve, reject) => {
    const handle = fs.createWriteStream(destination);
    response.on("data", (chunk) => {
      handle.write(chunk);
      hash.update(chunk);
      written += chunk.length;
      if (total) {
        const percent = Math.floor((written * 100) / total);
        process.stdout.write(`\rkagiboot: ${percent}%  ${Math.floor(written / 1024)} KiB`);
      }
    });
    handle.on("finish", resolve);
    handle.on("error", reject);
    response.on("error", reject);
    response.on("end", () => handle.end());
  });
  process.stdout.write("\n");
  if (written === 0) { throw new Error(`the download from ${url} was empty`); }
  log(`saved ${destination} (${written} bytes)`);
  log(`sha256 ${hash.copy().digest("hex")}`);
  return destination;
}

async function githubPackageURL(name = DEFAULTS.package) {
  try {
    const response = await requestStream(RELEASES_API);
    let body = "";
    for await (const chunk of response) { body += chunk; }
    const payload = JSON.parse(body);
    for (const asset of payload.assets || []) {
      if (String(asset.name || "").toLowerCase() === name.toLowerCase()) {
        const url = String(asset.browser_download_url || "");
        if (url.startsWith("https://")) { return url; }
      }
    }
    return null;
  } catch (error) {
    return null;
  }
}

function packageGuidance(url) {
  return [
    `No package could be downloaded from ${url}.`,
    "  There are three honest ways forward:",
    `    1. publish a release containing ${DEFAULTS.package} (${RELEASE_PAGE_URL});`,
    "    2. pass a direct address:  kagiboot.js --ipa-url https://…/KagiStore.ipa",
    "    3. pass a file you already have:  kagiboot.js --ipa ./KagiStore.ipa",
    "  Nothing was installed and nothing was changed."
  ].join("\n");
}

async function resolvePackage(url, destination) {
  try {
    return { packagePath: await download(url, destination), source: url };
  } catch (error) {
    log(`download failed: ${error.message}`);
    const fallback = await githubPackageURL();
    if (fallback && fallback !== url) {
      log(`trying the asset the latest release lists: ${fallback}`);
      try {
        return { packagePath: await download(fallback, destination), source: fallback };
      } catch (second) {
        log(`that failed too: ${second.message}`);
      }
    }
    process.stderr.write(`${packageGuidance(url)}\n`);
    return null;
  }
}

function sha256Of(file) {
  return crypto.createHash("sha256").update(fs.readFileSync(file)).digest("hex");
}

function escapeHTML(value) {
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function manifestPlist(packageURL, bundle, version, title) {
  return `<?xml version="1.0" encoding="UTF-8"?>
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
          <key>url</key><string>${escapeHTML(packageURL)}</string>
        </dict>
      </array>
      <key>metadata</key>
      <dict>
        <key>bundle-identifier</key><string>${escapeHTML(bundle)}</string>
        <key>bundle-version</key><string>${escapeHTML(version)}</string>
        <key>kind</key><string>software</string>
        <key>title</key><string>${escapeHTML(title)}</string>
      </dict>
    </dict>
  </array>
</dict>
</plist>
`;
}

// Pairing records and identity files sitting beside the script. Only files that
// fit inside a link are offered as links; anything larger is reported by name and
// left for the Files app, because a truncated credential is worse than none.
function handoffItems(directory) {
  const items = [];
  let entries = [];
  try {
    entries = fs.readdirSync(directory).sort((a, b) => a.localeCompare(b));
  } catch (error) {
    return items;
  }
  for (const name of entries) {
    if (name.startsWith(".")) { continue; }
    const full = path.join(directory, name);
    let stat;
    try { stat = fs.statSync(full); } catch (error) { continue; }
    if (!stat.isFile() || stat.size <= 0) { continue; }
    const lower = name.toLowerCase();
    let kind = null;
    if (lower.endsWith(PAIRING_SUFFIX)) { kind = "pairing"; }
    else if (IDENTITY_SUFFIXES.some((suffix) => lower.endsWith(suffix))) { kind = "certificate"; }
    if (!kind) { continue; }
    items.push({
      kind,
      name,
      path: full,
      size: stat.size,
      inline: stat.size <= MAXIMUM_HANDOFF_BYTES
    });
  }
  return items;
}

function deepLinkFor(item) {
  if (!item.inline) { return ""; }
  let payload;
  try { payload = fs.readFileSync(item.path); } catch (error) { return ""; }
  if (!payload.length || payload.length > MAXIMUM_HANDOFF_BYTES) { return ""; }
  const route = item.kind === "pairing" ? "pairing" : "certificate";
  return `kagistore://${route}?data=${encodeURIComponent(payload.toString("base64"))}`;
}

function consolePage(state) {
  const rows = state.facts
    .map(([key, value]) => `<li><strong>${escapeHTML(key)}</strong> <code>${escapeHTML(value)}</code></li>`)
    .join("");

  const handoffRows = state.handoff.map((item, index) => {
    const warning = item.inline ? "" : " <span class=\"note\">(larger than a link can carry — import it in KagiStore's certificate screen)</span>";
    let action = "";
    if (item.inline && item.kind === "pairing") {
      action = `<a class="button" href="/handoff/${index}">Hand the pairing record to KagiStore</a>`;
    } else if (item.inline) {
      action = `<input type="password" data-p12="${index}" placeholder="Password for ${escapeHTML(item.name)}" autocomplete="off"> `
        + `<button class="button" type="button" data-p12-go="${index}">Hand the certificate to KagiStore</button>`;
    }
    return `<li><strong>${escapeHTML(item.name)}</strong> (${item.size.toLocaleString()} bytes)${warning}<br>${action}</li>`;
  }).join("");

  const handoffBlock = handoffRows
    ? `<div class="card">
  <p class="step">Step B · handoff</p>
  <h2>Files this console found beside the script</h2>
  <ul>${handoffRows}</ul>
  <p class="note">Each file travels inside a <code>kagistore://</code> link that the
  app shows you before it changes anything. A certificate password is read in this
  page and never sent to the console.</p>
</div>`
    : "";

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>KagiStore installer console</title>
<style>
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
  a.button.secondary { background: transparent; color: #4a5cf2; border: 1px solid currentColor; }
  code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: .85em;
    padding: .1rem .3rem; border-radius: 5px; background: #ececf2; word-break: break-all; }
  ul, ol { padding-left: 1.2rem; } li { margin: .3rem 0; }
  .note { color: #6b7285; font-size: .9rem; }
  input[type=password] { font: inherit; padding: .5rem .6rem; border-radius: 9px;
    border: 1px solid #c7c7cc; width: 100%; max-width: 20rem; }
  @media (max-width: 380px) { body { padding: 1rem; } }
</style>
</head>
<body>
<h1>KagiStore installer</h1>
<p class="note">This console runs on the phone at <code>127.0.0.1:8848</code>. It is not
reachable from the network, and closing the terminal stops it.</p>

<div class="card">
  <p class="step">What this device reported</p>
  <ul>${rows}</ul>
</div>

<div class="card">
  <p class="step">Step A · before you install</p>
  <h2>Check the bridge and Developer Mode</h2>
  <ol>
    <li>The loopback bridge forwards <code>${LOOPBACK_BRIDGE}</code> on this device to
    <code>${LOOPBACK_DEVICE}</code>. Keep the profile called
    <strong>KagiStore Loopback</strong> switched on in Clash Mi, or the
    <code>Loopback.conf</code> profile on in WireGuard.</li>
    <li>Open <strong>Settings › Privacy &amp; Security › Developer Mode</strong>, switch it
    on, and restart if iOS asks. On iOS 27 and later the switch appears by itself once
    pairing starts.</li>
    <li>Keep this console open. Everything below happens on this phone; no computer and
    no account of ours is involved.</li>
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
    <li><strong>A signed build published for this phone.</strong> If the release page
    lists a package with a certificate that covers your device, install it from Safari
    with the OTA link in Step C. This is the shortest route and the only one that needs
    no other app.</li>
    <li><strong>A signing app you already have.</strong> Download the package from this
    console, open it in Files, and hand it to that app. It signs with your Apple ID and
    installs; this console had no part in it.</li>
    <li><strong>A computer.</strong> Build and install from source with Xcode, or let a
    Mac sign the package once. The website's <code>install.html</code> writes both out.</li>
  </ol>
  <p class="note">Whichever route you take, trust the developer under
  <strong>Settings › General › VPN &amp; Device Management</strong> before the app will
  open.</p>
</div>

<div class="card">
  <p class="step">The package</p>
  <h2>Downloaded and measured here</h2>
  <p><code>${escapeHTML(state.packageSha256)}</code></p>
  <p class="note">Compare this digest with the published one before installing.</p>
  <p><a class="button" href="/package">Download the package from this console</a>
  <a class="button secondary" href="/manifest.plist">Download the manifest</a></p>
</div>

${handoffBlock}

<div class="card">
  <p class="step">Step C · once KagiStore is installed</p>
  <h2>Everything else happens in the app</h2>
  <p>KagiStore pairs the device, signs with the Apple ID you give it, installs,
  verifies and refreshes. This console is only a first step; from here the app
  answers <code>kagistore://</code> and the next install skips the terminal.</p>
  <ol>
    <li>Open KagiStore and start pairing on the device itself. It finds the pairing
    service (<code>_remotepairing._tcp</code>), and iOS shows a six-digit code in the
    picture-in-picture window; type it when the app asks.</li>
    <li>Sign in with your Apple ID inside KagiStore. The account talks to Apple
    directly. If Apple answers <code>-29004</code> or <code>-20970</code>, the app
    rotates its identity and retries on its own.</li>
    <li>Pick the package this console measured and let the app sign it.</li>
  </ol>
  <p><a class="button" href="/ota">Install over HTTPS (OTA)</a>
  <a class="button secondary" href="/open">Open KagiStore at its installer</a></p>
  <p class="note">The OTA link names the manifest this console is serving, at
  <code>http://127.0.0.1:8848/manifest.plist</code>. It is here for a device that
  already has KagiStore; the first install is Step B.</p>
</div>

<p class="note">Nothing here installs anything by itself, and no Apple ID is asked for
on this page. The app decides what it can do on this iOS version, and says so when it
cannot.</p>

<script>
(function () {
  document.querySelectorAll("[data-p12-go]").forEach(function (button) {
    button.addEventListener("click", function () {
      var index = button.getAttribute("data-p12-go");
      var field = document.querySelector('[data-p12="' + index + '"]');
      var password = field ? field.value : "";
      fetch("/handoff/" + index + ".b64", { cache: "no-store" })
        .then(function (response) { return response.ok ? response.json() : null; })
        .then(function (payload) {
          if (!payload || !payload.data) { button.textContent = "Cannot read that file"; return; }
          // Built with URLSearchParams so the query is escaped once, and so no
          // credential-shaped literal sits in this file.
          var query = new URLSearchParams();
          query.set("data", payload.data);
          query.set("password", password);
          window.location.href = "kagistore://certificate?" + query.toString();
        })
        .catch(function () { button.textContent = "Cannot read that file"; });
    });
  });
})();
</script>
</body>
</html>
`;
}

function findFreePort(preferred) {
  return new Promise((resolve) => {
    const probe = http.createServer();
    probe.once("error", () => {
      const fallback = http.createServer();
      fallback.listen(0, "127.0.0.1", () => {
        const { port } = fallback.address();
        fallback.close(() => resolve(port));
      });
    });
    probe.listen(preferred, "127.0.0.1", () => {
      probe.close(() => resolve(preferred));
    });
  });
}

function serve(state, port) {
  const server = http.createServer((request, response) => {
    const pathname = new URL(request.url, "http://127.0.0.1").pathname;
    const send = (status, type, body) => {
      response.writeHead(status, {
        "content-type": type,
        "cache-control": "no-store",
        "content-length": Buffer.byteLength(body)
      });
      response.end(body);
    };
    const redirect = (location) => {
      response.writeHead(302, { location, "cache-control": "no-store", "content-length": 0 });
      response.end();
    };
    if (pathname === "/" || pathname === "/index.html") {
      return send(200, "text/html; charset=utf-8", consolePage(state));
    }
    if (pathname === "/package") {
      try {
        return send(200, "application/octet-stream", fs.readFileSync(state.packagePath));
      } catch (error) {
        return send(404, "text/plain; charset=utf-8", "package is gone");
      }
    }
    if (pathname === "/manifest.plist") {
      return send(200, "text/xml; charset=utf-8", state.manifest);
    }
    if (pathname === "/health") {
      return send(200, "application/json", '{"ok":true}');
    }
    if (pathname === "/ota") {
      return redirect(state.otaLink);
    }
    if (pathname === "/open") {
      return redirect(state.deepLink);
    }
    if (pathname.startsWith("/handoff/")) {
      const rest = pathname.slice("/handoff/".length);
      const wantsJSON = rest.endsWith(".b64");
      const indexText = wantsJSON ? rest.slice(0, -".b64".length) : rest;
      const index = Number(indexText);
      const item = Number.isInteger(index) ? state.handoff[index] : undefined;
      if (!item || !item.inline) {
        return send(404, "text/plain; charset=utf-8", "no such handoff");
      }
      let payload;
      try { payload = fs.readFileSync(item.path); } catch (error) {
        return send(404, "text/plain; charset=utf-8", "that file is gone");
      }
      if (wantsJSON) {
        if (item.kind !== "certificate") {
          return send(404, "text/plain; charset=utf-8", "not a certificate");
        }
        return send(200, "application/json; charset=utf-8",
          JSON.stringify({ name: item.name, data: payload.toString("base64") }));
      }
      const link = deepLinkFor(item);
      if (item.kind !== "pairing" || !link) {
        return send(404, "text/plain; charset=utf-8", "not a pairing record");
      }
      return redirect(link);
    }
    return send(404, "text/plain; charset=utf-8", "not found");
  });
  server.listen(port, "127.0.0.1", () => {
    log(`console ready at http://127.0.0.1:${port}/`);
    log("press Ctrl-C to stop");
  });
  server.on("error", (error) => {
    log(`could not start the console: ${error.message}`);
    process.exitCode = 4;
  });
  const stop = () => {
    log("stopping");
    server.close(() => process.exit(0));
  };
  process.on("SIGINT", stop);
  process.on("SIGTERM", stop);
}

async function main() {
  const options = parseArguments(process.argv.slice(2));
  environmentLines().forEach(log);
  if (options.check) {
    log("check: environment is usable");
    return 0;
  }
  const directory = writableDirectory();
  log(`workspace ${directory}`);
  let packagePath;
  let digest;
  let source;
  if (options.ipa) {
    packagePath = path.resolve(options.ipa);
    if (!fs.existsSync(packagePath)) {
      log(`no such package: ${packagePath}`);
      return 5;
    }
    digest = sha256Of(packagePath);
    source = packagePath;
    log(`using local package ${packagePath}`);
    log(`sha256 ${digest}`);
  } else {
    const url = options.ipaUrl || RELEASE_PACKAGE_URL;
    const resolved = await resolvePackage(url, path.join(directory, DEFAULTS.package));
    if (!resolved) { return 6; }
    packagePath = resolved.packagePath;
    source = resolved.source;
    digest = sha256Of(packagePath);
  }
  const handoff = handoffItems(process.cwd());
  if (handoff.length) {
    log(`found ${handoff.length} file(s) this console can hand to KagiStore`);
  }
  const port = await findFreePort(options.port);
  const consoleURL = `http://127.0.0.1:${port}`;
  const packageURL = `${consoleURL}/package`;
  const state = {
    packagePath,
    packageSha256: digest,
    manifest: manifestPlist(packageURL, "app.kagistore.ios", "local",
      "KagiStore (served from this device)"),
    deepLink: `kagistore://install?url=${packageURL}`,
    otaLink: "itms-services://?action=download-manifest&url="
      + `${consoleURL}/manifest.plist`,
    handoff,
    facts: [
      ["site", options.base],
      ["package", source],
      ["bridge", `${LOOPBACK_BRIDGE} to ${LOOPBACK_DEVICE}`],
      ["console", `${consoleURL}/`]
    ]
  };
  serve(state, port);
  return 0;
}

main().then((code) => {
  if (typeof code === "number" && code !== 0) { process.exit(code); }
}).catch((error) => {
  log(`failed: ${error.message}`);
  process.exit(1);
});
