(() => {
  const byId = (id) => document.getElementById(id);
  const pageURL = new URL(window.location.href);
  const baseURL = new URL("./", pageURL);
  const pageKind = document.body.dataset.page || "home";
  let repository = null;
  let release = null;
  let ipaAsset = null;
  let brand = { name: document.title, bundleIdentifier: "", urlScheme: "" };
  let feedTemplate = { apps: [] };
  let checksumManifest = null;

  function repositoryFromLocation() {
    const segments = window.location.pathname.split("/").filter(Boolean);
    const hostname = window.location.hostname.toLowerCase();
    if (hostname.endsWith(".github.io")) {
      const owner = hostname.slice(0, -".github.io".length);
      const repo = segments[0];
      if (owner && repo) return { owner, name: repo, url: `https://github.com/${owner}/${repo}` };
    }
    if (hostname === "github.com" && segments.length >= 2) {
      const [owner, name] = segments;
      return { owner, name, url: `https://github.com/${owner}/${name}` };
    }
    return null;
  }

  async function resolveRepository() {
    const locationRepository = repositoryFromLocation();
    if (locationRepository) return locationRepository;
    try {
      const response = await fetch(new URL("site-config.json", baseURL));
      if (!response.ok) return null;
      const configuration = await response.json();
      const url = new URL(configuration.repositoryURL);
      const parts = url.pathname.split("/").filter(Boolean);
      if (url.protocol !== "https:" || url.hostname.toLowerCase() !== "github.com" || parts.length !== 2) return null;
      const [owner, repositoryName] = parts;
      if (![owner, repositoryName].every((part) => /^[A-Za-z0-9_.-]+$/.test(part) && part !== "." && part !== "..")) return null;
      const name = repositoryName.replace(/\.git$/i, "");
      if (!name || name === "." || name === "..") return null;
      return { owner, name, url: `https://github.com/${owner}/${name}` };
    } catch {
      return null;
    }
  }

  function shellQuote(value) {
    return `'${String(value).replaceAll("'", "'\\''")}'`;
  }

  function configValue(source, key) {
    const line = source.split(/\r?\n/).find((entry) => entry.trim().startsWith(`${key} =`));
    return line ? line.slice(line.indexOf("=") + 1).trim().replace(/^"|"$/g, "") : "";
  }

  function decodeGitHubContent(encoded) {
    const binary = window.atob(encoded.replace(/\s/g, ""));
    const bytes = Uint8Array.from(binary, (character) => character.charCodeAt(0));
    return new TextDecoder().decode(bytes);
  }

  async function fetchRepositoryFile(path) {
    if (!repository) return "";
    const endpoint = `https://api.github.com/repos/${encodeURIComponent(repository.owner)}/${encodeURIComponent(repository.name)}/contents/${path}`;
    const response = await fetch(endpoint, { headers: { Accept: "application/vnd.github+json" } });
    if (!response.ok) throw new Error("Repository configuration is unavailable.");
    const result = await response.json();
    return typeof result.content === "string" ? decodeGitHubContent(result.content) : "";
  }

  async function loadRepository() {
    repository = await resolveRepository();
    if (!repository) return;
    const repositoryEndpoint = `https://api.github.com/repos/${encodeURIComponent(repository.owner)}/${encodeURIComponent(repository.name)}`;
    const [releaseResult, brandResult, releaseConfigResult, templateResult, checksumResult] = await Promise.allSettled([
      fetch(`${repositoryEndpoint}/releases/latest`, {
        headers: { Accept: "application/vnd.github+json" }
      }),
      fetchRepositoryFile("config/Brand.xcconfig"),
      fetchRepositoryFile("config/Release.xcconfig"),
      fetch(new URL("app-repo.json", baseURL)),
      fetch(new URL("checksums.json", baseURL), { cache: "no-cache" })
    ]);

    if (releaseResult.status === "fulfilled" && releaseResult.value.ok) {
      release = await releaseResult.value.json();
      ipaAsset = release.assets?.find((asset) => asset.name?.toLowerCase().endsWith(".ipa")) || null;
    }
    const brandSource = brandResult.status === "fulfilled" ? brandResult.value : "";
    const releaseConfig = releaseConfigResult.status === "fulfilled" ? releaseConfigResult.value : "";
    const baseBundleIdentifier = configValue(brandSource, "BASE_BUNDLE_ID");
    const bundleSetting = configValue(releaseConfig, "APP_BUNDLE_ID");
    brand = {
      name: configValue(brandSource, "APP_DISPLAY_NAME") || document.title,
      bundleIdentifier: bundleSetting.replace("$(BASE_BUNDLE_ID)", baseBundleIdentifier) || baseBundleIdentifier,
      urlScheme: configValue(brandSource, "URL_SCHEME")
    };
    if (templateResult.status === "fulfilled" && templateResult.value.ok) {
      try { feedTemplate = await templateResult.value.json(); } catch { feedTemplate = { apps: [] }; }
    }
    if (checksumResult.status === "fulfilled" && checksumResult.value.ok) {
      try { checksumManifest = await checksumResult.value.json(); } catch { checksumManifest = null; }
    }
    renderRepository();
  }

  function renderRepository() {
    const repoLink = byId("repository-link");
    const sourceLink = byId("source-link");
    const releasesLink = byId("releases-link");
    const brandName = byId("brand-name");
    const title = byId("download-title");
    if (repoLink) repoLink.href = repository.url;
    if (sourceLink) sourceLink.href = repository.url;
    if (releasesLink) releasesLink.href = `${repository.url}/releases`;
    if (brandName) brandName.textContent = brand.name;
    if (title) title.textContent = `Set up ${brand.name} on your iPhone.`;
    const heroDownload = byId("hero-download");
    const directDownload = byId("direct-download");
    const releaseNote = byId("release-note");
    if (release && ipaAsset) {
      if (heroDownload) heroDownload.href = ipaAsset.browser_download_url;
      if (directDownload) {
        directDownload.href = ipaAsset.browser_download_url;
        directDownload.textContent = `Download ${ipaAsset.name}`;
        directDownload.removeAttribute("aria-disabled");
      }
      if (releaseNote) releaseNote.textContent = `${release.tag_name || "Latest release"} · ${formatDate(release.published_at)} · ${formatBytes(ipaAsset.size)}`;
    } else {
      if (heroDownload) {
        heroDownload.href = `${repository.url}/releases/latest`;
        heroDownload.textContent = "View latest release";
      }
      if (directDownload) {
        directDownload.href = `${repository.url}/releases/latest`;
        directDownload.textContent = "View latest release";
        directDownload.removeAttribute("aria-disabled");
      }
      if (releaseNote) releaseNote.textContent = "A downloadable IPA will appear here when the repository publishes one.";
    }
    const copyButton = byId("copy-command");
    const command = byId("shell-command");
    if (copyButton && command) {
      const siteURL = baseURL.href;
      const commandText = `KAGISTORE_SITE_URL=${shellQuote(siteURL)} KAGISTORE_REPOSITORY_URL=${shellQuote(repository.url)} sh -c 'curl -fsSL "$KAGISTORE_SITE_URL/install.sh" | sh'`;
      command.textContent = commandText;
      copyButton.disabled = false;
      copyButton.addEventListener("click", async () => {
        try {
          await navigator.clipboard.writeText(commandText);
          copyButton.textContent = "Copied";
          window.setTimeout(() => { copyButton.textContent = "Copy"; }, 1800);
        } catch {
          const range = document.createRange();
          range.selectNodeContents(command);
          const selection = window.getSelection();
          selection?.removeAllRanges();
          selection?.addRange(range);
          setStatus("Select and copy the highlighted command.");
        }
        });
    }
    const feedButton = byId("feed-download");
    if (feedButton) {
      feedButton.disabled = !ipaAsset || !brand.bundleIdentifier;
      feedButton.addEventListener("click", () => downloadFeed());
    }
  }

  function findPublishedRelease(asset) {
    if (!asset || !Array.isArray(checksumManifest?.releases)) return null;
    return checksumManifest.releases.find((item) =>
      item?.name === asset.name && Number(item.size) === Number(asset.size)
    ) || null;
  }

  function findPublishedChecksum(asset) {
    const match = findPublishedRelease(asset);
    return typeof match?.sha256 === "string" && /^[a-f0-9]{64}$/i.test(match.sha256)
      ? match.sha256.toLowerCase()
      : "";
  }

  function releaseChannel(tag, prerelease) {
    const value = String(tag || "").toLowerCase();
    if (value === "nightly" || value.startsWith("nightly-")) return "nightly";
    if (value === "dev" || value.startsWith("dev-")) return "dev";
    if (value === "beta" || value.startsWith("beta-") || /-beta(?:[.-]|$)/.test(value)) return "beta";
    if (value === "rc" || value.startsWith("rc-") || /-rc(?:[.-]|$)/.test(value)) return "rc";
    return prerelease ? "beta" : "stable";
  }

  function makeFeed() {
    if (!repository || !release || !ipaAsset || !brand.bundleIdentifier) return null;
    const tag = String(release.tag_name || "");
    const version = tag.replace(/^v/i, "") || "0";
    const iconURL = new URL("assets/favicon.png", baseURL).href;
    const templateApp = feedTemplate.apps?.find((entry) =>
      entry?.bundleIdentifier === brand.bundleIdentifier
    ) || feedTemplate.apps?.[0] || {};
    const publishedVersions = Array.isArray(templateApp.versions) ? templateApp.versions : [];
    const checksumRecord = findPublishedRelease(ipaAsset) || {};
    const currentRelease = {
      ...checksumRecord,
      version,
      date: release.published_at,
      tag,
      name: ipaAsset.name,
      channel: checksumRecord.channel || releaseChannel(tag, release.prerelease),
      downloadURL: ipaAsset.browser_download_url,
      manifestURL: checksumRecord.manifestURL || undefined,
      size: ipaAsset.size,
      sha256: findPublishedChecksum(ipaAsset),
      bundleIdentifier: checksumRecord.bundleIdentifier || brand.bundleIdentifier,
      releaseNotes: release.body || checksumRecord.releaseNotes || "",
      releaseNotesURL: checksumRecord.releaseNotesURL || release.html_url || ""
    };
    const versions = [
      currentRelease,
      ...publishedVersions.filter((entry) => entry?.tag !== tag || entry?.name !== ipaAsset.name)
    ];
    const app = {
      ...templateApp,
      name: brand.name,
      bundleIdentifier: brand.bundleIdentifier,
      developerName: repository.owner,
      subtitle: "A private iOS app storefront and signing toolkit.",
      localizedDescription: "Discover app sources, sign local IPA packages and manage certificates on device.",
      iconURL,
      tintColor: "#007AFF",
      version,
      buildNumber: currentRelease.buildNumber || templateApp.buildNumber,
      downloadURL: currentRelease.downloadURL,
      manifestURL: currentRelease.manifestURL,
      sha256: currentRelease.sha256,
      size: currentRelease.size,
      channel: currentRelease.channel,
      releaseNotes: currentRelease.releaseNotes,
      releaseNotesURL: currentRelease.releaseNotesURL,
      versions
    };
    return {
      ...feedTemplate,
      name: `${brand.name} Source`,
      identifier: `${repository.owner}.${repository.name}`,
      apps: [app]
    };
  }

  function downloadFeed() {
    const feed = makeFeed();
    if (!feed) {
      setStatus("The feed is not ready until a release and app identifier are available.");
      return;
    }
    const blob = new Blob([JSON.stringify(feed, null, 2)], { type: "application/json" });
    const objectURL = URL.createObjectURL(blob);
    const anchor = document.createElement("a");
    anchor.href = objectURL;
    anchor.download = `${repository.name}-app-repo.json`;
    anchor.click();
    URL.revokeObjectURL(objectURL);
    setStatus("Generated a feed with links resolved from this page.");
  }

  function setupRouteSwitcher() {
    const directButton = byId("route-direct");
    const shellButton = byId("route-shell");
    const directPanel = byId("direct-route");
    const shellPanel = byId("shell-route");
    if (!directButton || !shellButton || !directPanel || !shellPanel) return;
    const select = (showShell) => {
      directButton.classList.toggle("is-selected", !showShell);
      shellButton.classList.toggle("is-selected", showShell);
      directButton.setAttribute("aria-selected", String(!showShell));
      shellButton.setAttribute("aria-selected", String(showShell));
      directPanel.hidden = showShell;
      directPanel.classList.toggle("is-hidden", showShell);
      shellPanel.hidden = !showShell;
      shellPanel.classList.toggle("is-hidden", !showShell);
    };
    directButton.addEventListener("click", () => select(false));
    shellButton.addEventListener("click", () => select(true));
  }

  async function setupOpenHandoff() {
    const status = byId("handoff-status");
    const transferMode = new URLSearchParams(window.location.search).get("transfer") === "1";
    if (transferMode) {
      const transferForm = byId("credential-handoff");
      if (transferForm) transferForm.hidden = false;
      setupCredentialTransfer(status);
      return;
    }
    const supplied = new URLSearchParams(window.location.search).get("url");
    let ipaURL = supplied;
    if (!ipaURL && repository) {
      ipaURL = ipaAsset?.browser_download_url || null;
    }
    if (!ipaURL || !brand.urlScheme) {
      if (status) status.textContent = "The release link or app URL scheme could not be resolved. Return to the project page and choose a release.";
      return;
    }
    let parsedURL;
    try { parsedURL = new URL(ipaURL); } catch { parsedURL = null; }
    if (!parsedURL || parsedURL.protocol !== "https:") {
      if (status) status.textContent = "Only an HTTPS package link can be handed to the app.";
      return;
    }
    const handoff = `${brand.urlScheme}://install?url=${encodeURIComponent(parsedURL.href)}`;
    if (status) status.textContent = "Opening the app handoff…";
    window.location.replace(handoff);
  }

  function setupCredentialTransfer(status) {
    const pairingButton = byId("send-pairing");
    const certificateButton = byId("send-certificate");
    const pairingInput = byId("pairing-file");
    const certificateInput = byId("certificate-file");
    const passwordInput = byId("certificate-password");
    const maximumBytes = 48 * 1024;
    const encodeFile = async (file) => {
      if (!file || file.size === 0 || file.size > maximumBytes) {
        throw new Error("Choose a non-empty file smaller than 48 KB for reliable URL-scheme transfer.");
      }
      const bytes = new Uint8Array(await file.arrayBuffer());
      let binary = "";
      for (let offset = 0; offset < bytes.length; offset += 0x8000) {
        binary += String.fromCharCode(...bytes.subarray(offset, offset + 0x8000));
      }
      return window.btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/g, "");
    };
    pairingButton?.addEventListener("click", async () => {
      try {
        if (!brand.urlScheme) throw new Error("The configured app URL scheme could not be resolved.");
        const file = pairingInput?.files?.[0];
        const data = await encodeFile(file);
        const query = new URLSearchParams({ data });
        window.location.href = `${brand.urlScheme}://pairingFile?${query.toString()}`;
        if (status) status.textContent = "Pairing record sent to the app. Return here to transfer the certificate.";
      } catch (error) {
        if (status) status.textContent = error instanceof Error ? error.message : "Could not prepare the pairing record.";
      }
    });
    certificateButton?.addEventListener("click", async () => {
      try {
        if (!brand.urlScheme) throw new Error("The configured app URL scheme could not be resolved.");
        const file = certificateInput?.files?.[0];
        const password = passwordInput?.value || "";
        if (!password) throw new Error("Enter the certificate password before importing.");
        const data = await encodeFile(file);
        const query = new URLSearchParams({ data, password });
        window.location.href = `${brand.urlScheme}://certificate?${query.toString()}`;
        if (status) status.textContent = "Certificate sent to the app.";
      } catch (error) {
        if (status) status.textContent = error instanceof Error ? error.message : "Could not prepare the certificate.";
      }
    });
  }

  function formatDate(value) {
    if (!value) return "Release date unavailable";
    const date = new Date(value);
    return Number.isNaN(date.valueOf()) ? "Release date unavailable" : new Intl.DateTimeFormat(undefined, { dateStyle: "medium" }).format(date);
  }

  function formatBytes(value) {
    if (!Number.isFinite(value)) return "";
    return new Intl.NumberFormat(undefined, { style: "unit", unit: "byte", unitDisplay: "short", notation: "compact" }).format(value);
  }

  function setStatus(message) {
    const status = byId("download-status");
    if (status) status.textContent = message;
  }

  async function initialize() {
    setupRouteSwitcher();
    await loadRepository();
    if (pageKind === "open") await setupOpenHandoff();
    if (!repository && pageKind === "home") {
      const note = byId("release-note");
      if (note) note.textContent = "Open this page from the project’s hosted site to resolve its current release links.";
    }
  }

  void initialize().catch(() => {
    const releaseNote = byId("release-note");
    if (releaseNote) releaseNote.textContent = "Release details could not be loaded. You can still browse the source repository.";
  });
})();
