(() => {
  "use strict";

  const manifestURL = new URL("../checksums.json", document.currentScript.src);
  const form = document.getElementById("verify-form");
  const fileInput = document.getElementById("ipa-file");
  const expectedInput = document.getElementById("expected-sha");
  const status = document.getElementById("verify-status");
  const list = document.getElementById("checksum-list");
  const encoder = new TextEncoder();
  let releases = [];

  function setStatus(message, state = "") {
    status.textContent = message;
    if (state) status.dataset.state = state;
    else delete status.dataset.state;
  }

  function isSHA256(value) {
    return /^[a-f0-9]{64}$/i.test(value.trim());
  }

  function formatBytes(size) {
    if (!Number.isFinite(size) || size <= 0) return "size unavailable";
    const units = ["B", "KB", "MB", "GB"];
    let unit = 0;
    let value = size;
    while (value >= 1024 && unit < units.length - 1) { value /= 1024; unit += 1; }
    return `${value.toFixed(unit ? 1 : 0)} ${units[unit]}`;
  }

  function renderReleases() {
    list.replaceChildren();
    if (!releases.length) {
      const empty = document.createElement("p");
      empty.textContent = "No published checksum records are available yet.";
      list.append(empty);
      return;
    }
    for (const release of releases) {
      if (!release || typeof release.sha256 !== "string" || !isSHA256(release.sha256)) continue;
      const item = document.createElement("article");
      item.className = "checksum-item";
      const title = document.createElement("strong");
      title.textContent = `${release.version || release.tag || "Release"} · ${release.name || "IPA"} · ${formatBytes(release.size)}`;
      const digest = document.createElement("code");
      digest.textContent = release.sha256.toLowerCase();
      const choose = document.createElement("button");
      choose.type = "button";
      choose.className = "button";
      choose.textContent = "Use this checksum";
      choose.addEventListener("click", () => {
        expectedInput.value = release.sha256.toLowerCase();
        expectedInput.focus();
        setStatus("Published checksum selected. Choose the matching IPA and calculate.");
      });
      item.append(title, digest, choose);
      list.append(item);
    }
    if (!list.childElementCount) {
      const empty = document.createElement("p");
      empty.textContent = "The checksum manifest contains no valid SHA-256 entries.";
      list.append(empty);
    }
  }

  async function loadManifest() {
    try {
      const response = await fetch(manifestURL, { cache: "no-cache", credentials: "same-origin" });
      if (!response.ok) throw new Error(`Checksum manifest returned HTTP ${response.status}.`);
      const manifest = await response.json();
      releases = Array.isArray(manifest.releases) ? manifest.releases : [];
      renderReleases();
    } catch (error) {
      list.replaceChildren();
      const message = document.createElement("p");
      message.textContent = `Could not load published checksums: ${error.message}`;
      list.append(message);
    }
  }

  async function digestFile(file) {
    if (!globalThis.crypto?.subtle) throw new Error("Web Crypto is unavailable. Use a secure HTTPS connection and a modern browser.");
    setStatus(`Hashing ${formatBytes(file.size)} locally with SHA-256…`, "working");
    // Web Crypto accepts one buffer; avoid retaining a second full-file copy in JavaScript.
    const bytes = await file.arrayBuffer();
    const result = await globalThis.crypto.subtle.digest("SHA-256", bytes);
    return Array.from(new Uint8Array(result), (byte) => byte.toString(16).padStart(2, "0")).join("");
  }

  function expectedFor(file) {
    const entered = expectedInput.value.trim();
    if (entered) {
      if (!isSHA256(entered)) throw new Error("Expected SHA-256 must contain exactly 64 hexadecimal characters.");
      return { digest: entered.toLowerCase(), source: "entered checksum" };
    }
    const matches = releases.filter((release) => {
      if (!release || !isSHA256(release.sha256)) return false;
      const sameName = String(release.name || "").toLowerCase() === file.name.toLowerCase();
      const sameSize = Number(release.size) === file.size;
      return sameName && sameSize;
    });
    if (matches.length === 1) return { digest: matches[0].sha256.toLowerCase(), source: "published release manifest" };
    if (matches.length > 1 && new Set(matches.map((item) => item.sha256.toLowerCase())).size === 1) {
      return { digest: matches[0].sha256.toLowerCase(), source: "published release manifest" };
    }
    throw new Error("No unique published checksum matches this file name and size. Select a checksum above or enter one explicitly.");
  }

  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    const file = fileInput.files?.[0];
    if (!file) { setStatus("Choose an IPA file first.", "error"); return; }
    try {
      if (!file.name.toLowerCase().endsWith(".ipa")) throw new Error("Choose a file with the .ipa extension.");
      if (file.size <= 0) throw new Error("The selected file is empty.");
      setStatus("Preparing local SHA-256 calculation…", "working");
      const expected = expectedFor(file);
      const actual = await digestFile(file);
      if (actual === expected.digest) {
        setStatus(`MATCH — SHA-256 ${actual} agrees with the ${expected.source}.`, "success");
      } else {
        setStatus(`MISMATCH — calculated ${actual}, expected ${expected.digest} (${expected.source}).`, "error");
      }
    } catch (error) {
      setStatus(error.message || "Could not verify this file.", "error");
    }
  });

  form.addEventListener("reset", () => setTimeout(() => setStatus(""), 0));
  loadManifest();
})();
