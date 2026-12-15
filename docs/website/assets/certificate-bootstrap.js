/* Copyright (c) KagiStore. All rights reserved. */
(() => {
  "use strict";

  const encoder = new TextEncoder();
  const decoder = new TextDecoder();
  const status = document.querySelector("#status");
  const fileToBase64 = async (file) => {
    const bytes = new Uint8Array(await file.arrayBuffer());
    let binary = "";
    for (let offset = 0; offset < bytes.length; offset += 0x8000) {
      binary += String.fromCharCode(...bytes.subarray(offset, offset + 0x8000));
    }
    return btoa(binary);
  };
  const bytesToBase64 = (bytes) => {
    let binary = "";
    for (let offset = 0; offset < bytes.length; offset += 0x8000) {
      binary += String.fromCharCode(...bytes.subarray(offset, offset + 0x8000));
    }
    return btoa(binary);
  };
  const base64ToBytes = (value) => Uint8Array.from(atob(value), (character) => character.charCodeAt(0));
  const randomBytes = (length) => crypto.getRandomValues(new Uint8Array(length));

  // Argon2id may be supplied by an approved same-origin build; otherwise use WebCrypto PBKDF2.
  async function deriveKey(secret, salt, kdf) {
    if (kdf === "argon2id") {
      if (!globalThis.argon2?.hash) throw new Error("This handoff requires the Argon2id implementation used by its sender.");
      const result = await globalThis.argon2.hash({
        pass: secret,
        salt: bytesToBase64(salt),
        time: 3,
        mem: 65536,
        hashLen: 32,
        parallelism: 1,
        type: globalThis.argon2.ArgonType?.Argon2id ?? globalThis.argon2.Argon2id,
        raw: true,
      });
      return crypto.subtle.importKey("raw", result.hash, "AES-GCM", false, ["encrypt", "decrypt"]);
    }
    if (kdf !== "pbkdf2-sha256") throw new Error("Unsupported handoff key derivation method.");
    const material = await crypto.subtle.importKey("raw", encoder.encode(secret), "PBKDF2", false, ["deriveKey"]);
    return crypto.subtle.deriveKey(
      { name: "PBKDF2", salt, iterations: 310000, hash: "SHA-256" },
      material,
      { name: "AES-GCM", length: 256 },
      false,
      ["encrypt", "decrypt"],
    );
  }

  function safeHTTPSURL(raw) {
    try {
      const url = new URL(raw);
      return url.protocol === "https:" && url.hostname && !url.username && !url.password && !url.hash ? url : null;
    } catch {
      return null;
    }
  }

  async function encryptFiles() {
    const p12 = document.querySelector("#p12").files[0];
    const profile = document.querySelector("#profile").files[0];
    if (!p12 || !profile || !p12.name.toLowerCase().endsWith(".p12") || !profile.name.toLowerCase().endsWith(".mobileprovision")) {
      throw new Error("Choose both a .p12 certificate and a .mobileprovision profile.");
    }
    const salt = randomBytes(16);
    const iv = randomBytes(12);
    const secret = bytesToBase64(randomBytes(32));
    const kdf = globalThis.argon2?.hash ? "argon2id" : "pbkdf2-sha256";
    const key = await deriveKey(secret, salt, kdf);
    const payload = {
      version: 1,
      createdAt: new Date().toISOString(),
      files: [
        { name: p12.name, mediaType: "application/x-pkcs12", data: await fileToBase64(p12) },
        { name: profile.name, mediaType: "application/octet-stream", data: await fileToBase64(profile) },
      ],
    };
    const ciphertext = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, encoder.encode(JSON.stringify(payload)));
    const handoff = {
      format: "kagistore-encrypted-certificate-handoff",
      version: 1,
      kdf,
      salt: bytesToBase64(salt),
      iv: bytesToBase64(iv),
      ciphertext: bytesToBase64(new Uint8Array(ciphertext)),
    };
    const blob = new Blob([JSON.stringify(handoff, null, 2)], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const anchor = document.createElement("a");
    anchor.href = url;
    anchor.download = "encrypted-certificate-handoff.json";
    anchor.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 30000);
    document.querySelector("#manifest-url").dataset.key = secret;
    status.textContent = "Encrypted handoff downloaded. Keep the secret in the generated share URL; upload the JSON yourself to HTTPS hosting before creating the QR code.";
  }

  async function createLink() {
    const input = document.querySelector("#manifest-url");
    const manifestURL = safeHTTPSURL(input.value.trim());
    if (!manifestURL) throw new Error("Enter a credential-free HTTPS URL to the encrypted handoff JSON.");
    const secret = input.dataset.key;
    if (!secret) throw new Error("Encrypt and download the files on this device first; the generated key is held only in this page session.");
    const handoffPage = new URL("certificate-bootstrap.html", location.href);
    handoffPage.searchParams.set("manifest", manifestURL.href);
    handoffPage.hash = new URLSearchParams({ key: secret }).toString();
    const link = handoffPage.href;
    const canvas = document.querySelector("#qr");
    if (!globalThis.QRCode?.toCanvas) throw new Error("The local QR encoder did not load. Reload this page and try again.");
    await QRCode.toCanvas(canvas, link, { errorCorrectionLevel: "L", margin: 2, width: 320 });
    canvas.hidden = false;
    const output = document.querySelector("#link-output");
    output.replaceChildren();
    const anchor = document.createElement("a");
    anchor.href = link;
    anchor.textContent = "Open encrypted handoff link";
    anchor.rel = "noreferrer";
    output.append(anchor);
    status.textContent = "QR generated locally. No credentials or handoff metadata were sent to an analytics or QR service.";
  }

  async function receiveHandoff() {
    const query = new URLSearchParams(location.search);
    const manifestText = query.get("manifest");
    if (!manifestText) return;
    document.querySelector("#prepare").hidden = true;
    document.querySelector("#share").hidden = true;
    document.querySelector("#receive").hidden = false;
    const receiveStatus = document.querySelector("#receive-status");
    const manifestURL = safeHTTPSURL(manifestText);
    const secret = new URLSearchParams(location.hash.slice(1)).get("key");
    if (!manifestURL || !secret) throw new Error("The encrypted handoff URL or key is missing or invalid.");
    receiveStatus.textContent = "Fetching encrypted data from its HTTPS host…";
    const response = await fetch(manifestURL.href, { credentials: "omit", referrerPolicy: "no-referrer", cache: "no-store" });
    if (!response.ok) throw new Error(`Encrypted handoff could not be fetched (HTTP ${response.status}).`);
    const handoff = await response.json();
    if (handoff.format !== "kagistore-encrypted-certificate-handoff" || handoff.version !== 1 || !["argon2id", "pbkdf2-sha256"].includes(handoff.kdf)) {
      throw new Error("Unsupported or invalid encrypted handoff manifest.");
    }
    const salt = base64ToBytes(handoff.salt);
    const iv = base64ToBytes(handoff.iv);
    if (salt.length !== 16 || iv.length !== 12) throw new Error("Invalid encryption parameters in the handoff manifest.");
    const key = await deriveKey(secret, salt, handoff.kdf);
    const plaintext = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, key, base64ToBytes(handoff.ciphertext));
    const payload = JSON.parse(decoder.decode(plaintext));
    if (payload.version !== 1 || !Array.isArray(payload.files) || payload.files.length !== 2) {
      throw new Error("The decrypted manifest did not contain the expected certificate and profile.");
    }
    const requiredExtensions = new Set(["p12", "mobileprovision"]);
    const downloads = document.querySelector("#downloads");
    for (const file of payload.files) {
      const name = String(file.name);
      const extension = name.split(".").pop().toLowerCase();
      if (name.includes("/") || name.includes("\\") || !requiredExtensions.delete(extension) || typeof file.data !== "string") {
        throw new Error("The decrypted manifest contains invalid file entries.");
      }
      const blob = new Blob([base64ToBytes(file.data)], { type: file.mediaType || "application/octet-stream" });
      const anchor = document.createElement("a");
      anchor.href = URL.createObjectURL(blob);
      anchor.download = file.name;
      anchor.textContent = `Download ${file.name}`;
      anchor.style.display = "block";
      downloads.append(anchor);
    }
    if (requiredExtensions.size) throw new Error("The handoff is missing a required certificate or profile file.");
    receiveStatus.textContent = "Decryption succeeded in this browser. Download the files only if you trust the person who shared this link.";
  }

  document.querySelector("#encrypt").addEventListener("click", async (event) => {
    event.currentTarget.disabled = true;
    try { await encryptFiles(); } catch (error) { status.textContent = error.message; }
    finally { event.currentTarget.disabled = false; }
  });
  document.querySelector("#make-link").addEventListener("click", async (event) => {
    event.currentTarget.disabled = true;
    try { await createLink(); } catch (error) { status.textContent = error.message; }
    finally { event.currentTarget.disabled = false; }
  });
  receiveHandoff().catch((error) => {
    document.querySelector("#receive-status").textContent = error.message;
    document.querySelector("#receive-status").setAttribute("role", "alert");
  });
})();
