// KagiStore site behaviour.
//
// Progressive enhancement only. Every page reads correctly without this file:
// navigation is server-rendered, the release card ships a fallback sentence, and
// the release list explains itself when scripting is off. This script hydrates
// branded values, renders release metadata, and handles the small interactions a
// static page needs.
(function () {
  "use strict";

  var RELEASE_DATA = "data/releases.json";
  var VERIFIED = "verified";

  /* ------------------------------------------------------------ branding */

  function applyBranding(branding) {
    if (!branding) { return; }
    document.querySelectorAll("[data-branding-href]").forEach(function (node) {
      var value = branding[node.getAttribute("data-branding-href")];
      if (value) { node.setAttribute("href", value); }
    });
    document.querySelectorAll("[data-branding-text]").forEach(function (node) {
      if (node.id && node.id !== "feed-url") { return; }
      var value = branding[node.getAttribute("data-branding-text")];
      if (value) { node.textContent = value; }
    });
    if (branding.websiteURL) {
      var canonical = document.querySelector('link[rel="canonical"]');
      if (!canonical && document.head) {
        canonical = document.createElement("link");
        canonical.rel = "canonical";
        document.head.appendChild(canonical);
      }
      if (canonical) {
        var page = location.pathname.split("/").pop();
        canonical.href = branding.websiteURL.replace(/\/$/, "") +
          (page && page !== "index.html" ? "/" + page : "/");
      }
    }
    if (branding.accentColorHex) {
      document.documentElement.style.setProperty("--accent", branding.accentColorHex);
    }
    var year = document.getElementById("year");
    if (year) { year.textContent = String(new Date().getFullYear()); }
  }

  function loadBranding() {
    fetch("assets/branding.json", { cache: "no-cache" })
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(applyBranding)
      .catch(function () { /* static defaults stand in */ });
  }

  /* ---------------------------------------------------------- navigation */

  function wireNav() {
    var toggle = document.querySelector(".nav-toggle");
    var nav = document.getElementById("site-nav");
    if (!toggle || !nav) { return; }
    toggle.addEventListener("click", function () {
      var open = nav.classList.toggle("is-open");
      toggle.setAttribute("aria-expanded", open ? "true" : "false");
    });
    nav.addEventListener("click", function (event) {
      if (event.target.closest("a") && nav.classList.contains("is-open")) {
        nav.classList.remove("is-open");
        toggle.setAttribute("aria-expanded", "false");
      }
    });
  }

  /* ------------------------------------------------------------ releases */

  function text(value, fallback) {
    return typeof value === "string" && value.length ? value : fallback;
  }

  function sortedReleases(data) {
    var list = (data && Array.isArray(data.releases)) ? data.releases.slice() : [];
    return list.sort(function (a, b) {
      var da = Date.parse(a.date || "") || 0;
      var db = Date.parse(b.date || "") || 0;
      if (da !== db) { return db - da; }
      return String(b.version || "").localeCompare(String(a.version || ""));
    });
  }

  function isVerified(release) {
    if (!release || release.status !== VERIFIED) { return false; }
    var artifacts = Array.isArray(release.artifacts) ? release.artifacts : [];
    return artifacts.length > 0 && artifacts.every(function (item) {
      return item && item.verified === true && typeof item.url === "string" &&
        typeof item.sha256 === "string" && item.sha256.length === 64;
    });
  }

  function stateLabel(release) {
    if (!release) { return "Not published"; }
    return isVerified(release) ? "Verified" : "Unverified";
  }

  function fillReleaseCard(release) {
    var card = document.querySelector("[data-release-card]");
    if (!card) { return; }
    card.hidden = false;
    var version = card.querySelector('[data-release-field="version"]');
    var state = card.querySelector('[data-release-field="state"]');
    var summary = card.querySelector('[data-release-field="summary"]');
    if (version) {
      version.textContent = release
        ? "Version " + text(release.version, "unknown") + " · build " + text(release.build, "?")
        : "No release published";
    }
    if (state) {
      state.textContent = stateLabel(release);
      state.setAttribute("data-verified", isVerified(release) ? "true" : "false");
    }
    if (summary) {
      summary.textContent = release
        ? text(release.summary, "Release notes are available on the releases page.")
        : "No release metadata is published yet. Build from source, or wait for a release entry.";
    }
  }

  function artifactRow(artifact) {
    var row = document.createElement("div");
    row.className = "artifact";
    var name = document.createElement("strong");
    name.textContent = text(artifact.name, "artifact");
    row.appendChild(name);

    var badge = document.createElement("span");
    var ok = artifact.verified === true;
    badge.className = "badge " + (ok ? "ok" : "warn");
    badge.textContent = ok ? "verified" : "unverified";
    row.appendChild(badge);

    if (typeof artifact.sha256 === "string" && artifact.sha256.length) {
      var digest = document.createElement("code");
      digest.textContent = "sha256 " + artifact.sha256;
      row.appendChild(digest);
    } else {
      var missing = document.createElement("span");
      missing.className = "release-meta";
      missing.textContent = "no checksum published";
      row.appendChild(missing);
    }

    if (typeof artifact.url === "string" && artifact.url) {
      var link = document.createElement("a");
      link.href = artifact.url;
      link.rel = "noopener";
      link.textContent = "Download";
      row.appendChild(link);
    } else {
      var none = document.createElement("span");
      none.className = "release-meta";
      none.textContent = "not published";
      row.appendChild(none);
    }
    return row;
  }

  function releaseEntry(release) {
    var entry = document.createElement("article");
    entry.className = "release-entry";

    var header = document.createElement("header");
    var heading = document.createElement("h2");
    heading.textContent = "Version " + text(release.version, "unknown");
    header.appendChild(heading);
    var meta = document.createElement("span");
    meta.className = "release-meta";
    var parts = ["build " + text(release.build, "?")];
    if (release.date) { parts.push(release.date); }
    if (release.channel) { parts.push(text(release.channel, "source") + " channel"); }
    meta.textContent = parts.join(" · ");
    header.appendChild(meta);
    var state = document.createElement("span");
    state.className = "badge " + (isVerified(release) ? "ok" : "warn");
    state.textContent = stateLabel(release);
    header.appendChild(state);
    entry.appendChild(header);

    if (release.summary) {
      var summary = document.createElement("p");
      summary.textContent = release.summary;
      entry.appendChild(summary);
    }
    if (Array.isArray(release.notes) && release.notes.length) {
      var notes = document.createElement("ul");
      release.notes.forEach(function (note) {
        var item = document.createElement("li");
        item.textContent = String(note);
        notes.appendChild(item);
      });
      entry.appendChild(notes);
    }
    if (Array.isArray(release.artifacts)) {
      release.artifacts.forEach(function (artifact) {
        if (artifact) { entry.appendChild(artifactRow(artifact)); }
      });
    }
    return entry;
  }

  function renderReleaseList(data) {
    var host = document.querySelector("[data-release-list]");
    if (!host) { return; }
    var releases = sortedReleases(data);
    host.textContent = "";
    if (!releases.length) {
      var empty = document.createElement("p");
      empty.className = "notice";
      empty.textContent =
        "No release has been recorded yet. The repository's build instructions " +
        "produce a package you can sign yourself.";
      host.appendChild(empty);
      fillReleaseCard(null);
      return;
    }
    releases.forEach(function (release) { host.appendChild(releaseEntry(release)); });
    fillReleaseCard(releases[0]);
  }

  /* The download button is an offer, so it is only allowed to point at a
     package that a release entry describes as verified. Everything else is a
     promise the site cannot keep. */
  function verifiedIpa(data) {
    var releases = sortedReleases(data);
    for (var index = 0; index < releases.length; index += 1) {
      var release = releases[index];
      if (!isVerified(release)) { continue; }
      var artifacts = Array.isArray(release.artifacts) ? release.artifacts : [];
      for (var position = 0; position < artifacts.length; position += 1) {
        var artifact = artifacts[position];
        if (artifact && artifact.kind === "ipa" && artifact.verified === true &&
            typeof artifact.url === "string" && artifact.url.indexOf("https://") === 0) {
          return { artifact: artifact, release: release };
        }
      }
    }
    return null;
  }

  function renderDownloadGate(data) {
    var link = document.querySelector("[data-release-gated-download]");
    if (!link) { return; }
    var label = link.querySelector("[data-release-gated-label]");
    var note = document.querySelector("[data-release-gated-note]");
    var found = verifiedIpa(data);
    if (found) {
      link.href = found.artifact.url;
      link.removeAttribute("aria-disabled");
      link.classList.remove("is-disabled");
      if (label) {
        label.textContent = "Download " + text(found.artifact.name, "the package");
      }
      if (note) {
        note.textContent = "Version " + text(found.release.version, "unknown") +
          " · sha256 " + found.artifact.sha256 +
          ". Compare the checksum after downloading.";
      }
      return;
    }
    link.setAttribute("href", "releases.html");
    link.setAttribute("aria-disabled", "true");
    link.classList.add("is-disabled");
    if (label) { label.textContent = "No verified package yet"; }
    if (note) {
      note.textContent = "No release has published a verified package. " +
        "Build from source, or watch Releases for the first checked artifact.";
    }
  }

  function loadReleases() {
    if (!document.querySelector("[data-release-list]") &&
        !document.querySelector("[data-release-card]") &&
        !document.querySelector("[data-release-gated-download]")) {
      return;
    }
    fetch(RELEASE_DATA, { cache: "no-cache" })
      .then(function (response) {
        if (!response.ok) { throw new Error("metadata unavailable"); }
        return response.json();
      })
      .then(function (data) {
        renderReleaseList(data);
        renderDownloadGate(data);
      })
      .catch(function () {
        renderDownloadGate(null);
        var card = document.querySelector("[data-release-card]");
        if (card) { fillReleaseCard(null); }
        var host = document.querySelector("[data-release-list]");
        if (host) {
          host.textContent = "";
          var fallback = document.createElement("p");
          fallback.className = "notice";
          fallback.textContent =
            "Release metadata could not be loaded. Use GitHub Releases for the " +
            "authoritative list and asset checksums.";
          host.appendChild(fallback);
        }
      });
  }

  /* ------------------------------------------------- installation methods */

  /* The cards are rendered from data/installation-methods.json at build time.
     The selector only reads the facts the reader supplies; it never guesses a
     method's availability from the iOS version alone. */
  function methodFacts(card) {
    return {
      status: card.getAttribute("data-method-status") || "",
      ios: card.getAttribute("data-method-ios") || "",
      computer: (card.getAttribute("data-method-computer") || "").split(/\s+/).filter(Boolean),
      pairing: card.getAttribute("data-method-pairing") || "none",
      account: card.getAttribute("data-method-account") || "none",
      name: (card.querySelector("h3") || {}).textContent || "This method"
    };
  }

  function whyItDoesNotFit(facts, answers) {
    if (facts.ios) {
      var needed = parseFloat(facts.ios);
      var have = parseFloat(answers.ios);
      if (!isNaN(needed) && !isNaN(have) && needed > have) {
        return "needs iOS " + facts.ios + " or later";
      }
    }
    if (facts.computer.length && answers.computer === "none") {
      return "needs a computer (" + facts.computer.join(", ") + ")";
    }
    if (facts.computer.length && answers.computer !== "none" &&
        facts.computer.indexOf(answers.computer) === -1) {
      return "needs " + facts.computer.join(" or ") + ", not " + answers.computer;
    }
    if (!facts.computer.length && answers.computer !== "none") {
      // Runs on the device itself; a computer neither helps nor blocks it.
      return "";
    }
    if (facts.pairing === "lockdown" && answers.pairing !== "lockdown") {
      return "needs a pairing file imported first";
    }
    if (facts.pairing === "authenticated") {
      return "needs an authenticated device session, which this build does not have";
    }
    if (facts.account === "required" && answers.account !== "required") {
      return "needs a paid Apple Developer membership";
    }
    if (facts.status !== "available" && facts.status !== "unavailable") {
      return "is " + facts.status + ", so it is not counted as a method you can use yet";
    }
    return "";
  }

  function wireMethodSelector() {
    var host = document.querySelector("[data-method-selector]");
    if (!host) { return; }
    var cards = Array.prototype.slice.call(document.querySelectorAll("[data-method-card]"));
    if (!cards.length) { return; }
    var summary = host.querySelector("[data-selector-summary]");
    var fields = {
      ios: host.querySelector("[data-selector-ios]"),
      computer: host.querySelector("[data-selector-computer]"),
      pairing: host.querySelector("[data-selector-pairing]"),
      account: host.querySelector("[data-selector-account]")
    };

    function apply() {
      var answers = {
        ios: fields.ios ? fields.ios.value : "17",
        computer: fields.computer ? fields.computer.value : "none",
        pairing: fields.pairing ? fields.pairing.value : "none",
        account: fields.account ? fields.account.value : "none"
      };
      var usable = 0;
      cards.forEach(function (card) {
        var facts = methodFacts(card);
        var reason = facts.status === "unavailable" ? "" : whyItDoesNotFit(facts, answers);
        card.setAttribute("data-available", reason ? "false" : "true");
        var note = card.querySelector("[data-method-reason]");
        if (!note) {
          note = document.createElement("p");
          note.className = "method-reason";
          note.setAttribute("data-method-reason", "");
          card.appendChild(note);
        }
        if (facts.status === "unavailable") {
          note.textContent = "Not available in this build.";
        } else if (reason) {
          note.textContent = "Not for your setup: " + reason + ".";
        } else {
          note.textContent = "";
        }
        if (facts.status !== "unavailable" && !reason) { usable += 1; }
      });
      if (summary) {
        summary.textContent = usable === 1
          ? "1 method matches what you have."
          : usable + " methods match what you have.";
      }
    }

    Object.keys(fields).forEach(function (key) {
      if (fields[key]) { fields[key].addEventListener("change", apply); }
    });
    apply();
  }

  /* --------------------------------------------------------------- boot */

  function boot() {
    wireNav();
    wireMethodSelector();
    loadBranding();
    loadReleases();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot);
  } else {
    boot();
  }
})();
