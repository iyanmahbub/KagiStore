// KagiStore site behaviour — one script.
//
// Every interaction on this site lives in this file: branding, the release
// hydrator, the navigation drawer, the language and appearance controls, the
// phone stage, the version picker, and the four tools. It is one IIFE with one
// boot, so a page never loads a second copy of a helper and no wire can run
// twice.
//
// Progressive enhancement only. Every page reads correctly without this file:
// navigation is server-rendered, the release card ships a fallback sentence, and
// every tool ships a written fallback. Each section checks for its own markup
// first, so a page without a tool costs nothing.
//
// Three small files load next to this one, and none of them touches the DOM:
// `theme.js` runs before the stylesheet so the first paint is already in the
// reader's theme, and `qr.js` and `route-plan.js` are pure functions — a QR
// encoder and the route planner — that the tools call. Behaviour is here; only
// arithmetic is elsewhere.
(function () {
  "use strict";

  /* --------------------------------------------------------------- helpers */

  function ready(callback) {
    if (document.readyState === "loading") {
      document.addEventListener("DOMContentLoaded", callback, { once: true });
    } else {
      callback();
    }
  }

  function $(selector, scope) { return (scope || document).querySelector(selector); }
  function $$(selector, scope) {
    return Array.prototype.slice.call((scope || document).querySelectorAll(selector));
  }

  function announce(node, message, kind) {
    if (!node) { return; }
    node.textContent = message;
    node.hidden = false;
    if (kind) { node.setAttribute("data-kind", kind); }
  }

  function bytes(value) {
    if (!Number.isFinite(value)) { return "unknown"; }
    var units = ["bytes", "KB", "MB", "GB"];
    var index = 0;
    var size = value;
    while (size >= 1024 && index < units.length - 1) {
      size /= 1024;
      index += 1;
    }
    var rounded = index === 0 ? String(size) : size.toFixed(size >= 10 ? 0 : 1);
    return rounded + " " + units[index];
  }

  function absolute(path) {
    return new URL(path, window.location.href).toString();
  }

  function download(name, text, type) {
    var blob = new Blob([text], { type: type || "text/plain;charset=utf-8" });
    var url = URL.createObjectURL(blob);
    var anchor = document.createElement("a");
    anchor.href = url;
    anchor.download = name;
    document.body.appendChild(anchor);
    anchor.click();
    document.body.removeChild(anchor);
    setTimeout(function () { URL.revokeObjectURL(url); }, 2000);
  }

  function copyText(text) {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      return navigator.clipboard.writeText(text);
    }
    return new Promise(function (resolve, reject) {
      var area = document.createElement("textarea");
      area.value = text;
      area.setAttribute("readonly", "");
      area.style.position = "fixed";
      area.style.opacity = "0";
      document.body.appendChild(area);
      area.select();
      try {
        document.execCommand("copy") ? resolve() : reject(new Error("copy refused"));
      } catch (error) {
        reject(error);
      } finally {
        document.body.removeChild(area);
      }
    });
  }

  function wireCopy() {
    document.addEventListener("click", function (event) {
      var button = event.target.closest("[data-copy], [data-copy-target]");
      if (!button) { return; }
      event.preventDefault();
      var text = button.getAttribute("data-copy");
      if (!text) {
        var target = $(button.getAttribute("data-copy-target"));
        text = target ? (target.textContent || "") : "";
      }
      var label = button.textContent;
      copyText(text.trim()).then(function () {
        button.textContent = "Copied";
        setTimeout(function () { button.textContent = label; }, 1600);
      }).catch(function () {
        button.textContent = "Select and copy";
        setTimeout(function () { button.textContent = label; }, 2400);
      });
    });
  }

  /* ----------------------------------------------------------------- theme */

  function wireTheme() {
    var toggle = $("[data-theme-toggle]");
    if (!toggle || !window.KagiTheme) { return; }
    var label = $("[data-theme-label]", toggle);
    function sync() {
      var dark = window.KagiTheme.get() === "dark";
      toggle.setAttribute("aria-pressed", dark ? "true" : "false");
      if (label) {
        label.textContent = dark ? "Switch to light appearance" : "Switch to dark appearance";
      }
    }
    toggle.addEventListener("click", function () {
      window.KagiTheme.toggle();
      sync();
    });
    window.addEventListener("kagistore:theme", sync);
    sync();
  }

  /* -------------------------------------------------------------- language */

  var LANGUAGE_KEY = "kagistore.language";

  function remember(key, value) {
    try { window.localStorage.setItem(key, value); } catch (error) { /* private mode */ }
  }

  function recall(key) {
    try { return window.localStorage.getItem(key); } catch (error) { return null; }
  }

  function wireLanguage() {
    var select = $("[data-language-select]");
    if (!select) { return; }
    fetch("assets/i18n.json", { cache: "no-cache" })
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(function (data) {
        if (!data || !Array.isArray(data.languages)) { return; }
        select.textContent = "";
        data.languages.forEach(function (language) {
          var option = document.createElement("option");
          option.value = language.code;
          option.textContent = language.name + (language.code === "en" ? "" : " · " + language.english);
          option.lang = language.code;
          select.appendChild(option);
        });
        var saved = recall(LANGUAGE_KEY);
        var initial = saved && data.languages.some(function (l) { return l.code === saved; })
          ? saved : "en";
        // The header button swaps between the two languages this site ships in
        // full, and leaves the menu for the other forty-eight. It drives the same
        // select, so there is one place that decides what a language change means.
        var toggle = $("[data-lang-toggle]");
        function syncToggle(code) {
          if (!toggle) { return; }
          toggle.setAttribute("aria-pressed", String(code === "bn"));
        }
        select.value = initial;
        applyLanguage(data, initial);
        syncToggle(initial);
        select.addEventListener("change", function () {
          applyLanguage(data, select.value);
          remember(LANGUAGE_KEY, select.value);
          syncToggle(select.value);
        });
        if (!toggle) { return; }
        toggle.addEventListener("click", function () {
          var next = select.value === "bn" ? "en" : "bn";
          if (!data.languages.some(function (l) { return l.code === next; })) { return; }
          select.value = next;
          applyLanguage(data, next);
          remember(LANGUAGE_KEY, next);
          syncToggle(next);
        });
      })
      .catch(function () { /* the English interface stands on its own */ });
  }

  function applyLanguage(data, code) {
    var language = data.languages.filter(function (item) { return item.code === code; })[0];
    if (!language) { return; }
    var html = document.documentElement;
    html.setAttribute("lang", language.code);
    html.setAttribute("dir", language.dir === "rtl" ? "rtl" : "ltr");
    var strings = language.strings || {};
    $$("[data-i18n]").forEach(function (node) {
      var key = node.getAttribute("data-i18n");
      var fallback = node.getAttribute("data-i18n-fallback") || node.textContent;
      node.textContent = strings[key] || fallback;
    });
    var note = $("[data-language-note]");
    if (note) {
      var complete = Object.keys(strings).length === (data.keys || []).length;
      note.textContent = complete
        ? "Interface labels follow your language. Page text stays in English."
        : "Interface labels for " + language.english
          + " are not complete yet; the untranslated ones stay in English.";
      note.hidden = false;
    }
  }

  /* -------------------------------------------------------- reveal on scroll */

  function wireReveal() {
    var targets = $$("main .section > .shell, main .card, main .tool");
    if (!targets.length) { return; }
    var reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    if (reduce || !("IntersectionObserver" in window)) { return; }
    targets.forEach(function (node) { node.classList.add("reveal"); });
    var observer = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (!entry.isIntersecting) { return; }
        entry.target.classList.add("is-visible");
        observer.unobserve(entry.target);
      });
    }, { rootMargin: "0px 0px -12% 0px", threshold: 0.08 });
    targets.forEach(function (node) { observer.observe(node); });
  }

  /* ------------------------------------------------------------------- QR */

  function renderQR(container, text, size, label) {
    if (!container || !window.KagiQR) { return; }
    var markup = window.KagiQR.svg(text, { size: size || 180, label: label || text });
    if (!markup) { return; }
    container.innerHTML = markup;
    container.hidden = false;
  }

  function wireHeroQR() {
    var slot = $("[data-hero-qr]");
    if (slot) {
      renderQR($("[data-hero-qr-code]", slot), window.location.href, 168, "This page");
      slot.hidden = false;
    }
    // The companion section names itself: the code there opens the guide on a
    // phone, so it carries the guide address rather than this page's.
    var companion = $("[data-companion-qr]");
    if (!companion) { return; }
    renderQR($("[data-companion-qr-code]", companion),
      absolute("index.html"), 176, "The KagiStore installation guide");
    companion.hidden = false;
  }

  /* ---------------------------------------------------------- absolute paths */

  // A command that a reader copies has to carry a full address; the page cannot
  // know its own host, so the address is resolved here from the relative path.
  function wireAbsolutePaths() {
    $$("[data-absolute-path]").forEach(function (node) {
      node.textContent = absolute(node.getAttribute("data-absolute-path"));
    });
  }

  /* ------------------------------------------------------------ source add */

  function wireAddSource() {
    var button = $("[data-add-source]");
    if (!button) { return; }
    var status = $("[data-add-source-status]");
    button.addEventListener("click", function () {
      var feed = absolute(button.getAttribute("data-feed") || "app-repo.json");
      var link = "kagistore://source?url=" + encodeURIComponent(feed);
      copyText(link).then(function () {
        if (status) {
          status.textContent = "Source link copied: " + feed
            + ". Open KagiStore and it will offer to add it, or paste the link there.";
          status.hidden = false;
        }
        // The link opens the app on a phone. On a desktop it would navigate to a
        // scheme the browser does not know, so it is only followed there.
        if (/iPhone|iPad|iPod/.test(navigator.userAgent)) {
          window.location.href = link;
        }
      }).catch(function () {
        if (status) {
          status.textContent = "The feed is " + feed
            + ". Add it in KagiStore under Sources, or open kagistore://source?url="
            + encodeURIComponent(feed);
          status.hidden = false;
        }
      });
    });
  }

  /* ----------------------------------------------------- OTA certificate list */

  function otaCard(certificate) {
    var card = document.createElement("article");
    card.className = "ota-card";
    var status = String(certificate.status || "").toLowerCase();
    var badge = document.createElement("span");
    badge.className = "badge " + (status === "signed" ? "ok" : status === "revoked" ? "warn" : "off");
    badge.textContent = status === "signed" ? "Signed" : status === "revoked" ? "Revoked" : "Unknown";
    card.appendChild(badge);

    var title = document.createElement("h3");
    title.textContent = certificate.name || certificate.teamName || "Certificate";
    card.appendChild(title);

    var facts = document.createElement("dl");
    facts.className = "facts";
    [
      ["Team", certificate.teamIdentifier || "unknown"],
      ["Expires", certificate.expiresAt || certificate.expiry || "unknown"],
      ["Checked", certificate.checkedAt || "not recorded"]
    ].forEach(function (pair) {
      var row = document.createElement("div");
      var term = document.createElement("dt");
      term.textContent = pair[0];
      var value = document.createElement("dd");
      value.textContent = pair[1];
      row.appendChild(term);
      row.appendChild(value);
      facts.appendChild(row);
    });
    card.appendChild(facts);

    if (certificate.sha256) {
      var digest = document.createElement("p");
      digest.className = "ota-digest";
      var code = document.createElement("code");
      code.textContent = certificate.sha256;
      digest.appendChild(code);
      card.appendChild(digest);
      var copy = document.createElement("button");
      copy.className = "button small ghost";
      copy.type = "button";
      copy.textContent = "Copy SHA-256";
      copy.addEventListener("click", function () {
        copyText(certificate.sha256).then(function () {
          copy.textContent = "Copied";
          setTimeout(function () { copy.textContent = "Copy SHA-256"; }, 1600);
        });
      });
      card.appendChild(copy);
    }

    if (status === "signed" && certificate.installURL) {
      var install = document.createElement("a");
      install.className = "button primary";
      install.href = certificate.installURL;
      install.textContent = "Install";
      install.rel = "noopener";
      card.appendChild(install);
    } else if (status === "revoked") {
      var note = document.createElement("p");
      note.className = "notice";
      note.textContent =
        "This certificate was revoked; iOS will refuse an install signed with it. "
        + "Use another certificate or the bootstrapper route.";
      card.appendChild(note);
    }
    return card;
  }

  function wireOTACards() {
    $$("[data-ota-cards]").forEach(function (container) {
      var source = container.getAttribute("data-ota-source") || "ota/certificates.json";
      fetch(source, { cache: "no-cache" })
        .then(function (response) { return response.ok ? response.json() : null; })
        .then(function (data) {
          var certificates = (data && Array.isArray(data.certificates)) ? data.certificates : [];
          var empty = $("[data-ota-empty]", container);
          if (!certificates.length) {
            if (empty) { empty.hidden = false; }
            return;
          }
          if (empty) { empty.hidden = true; }
          certificates.forEach(function (certificate) {
            container.appendChild(otaCard(certificate));
          });
        })
        .catch(function () { /* the written fallback stays */ });
    });
  }

  /* ----------------------------------------------------------- phone stage */

  /* ------------------------------------------------------- iOS version bands */

  // Four bands, one panel each. The buttons are a segmented control rather than a
  // tablist: they filter a recommendation, they do not switch views of one subject.
  function wireIOSBands() {
    var buttons = $$("[data-ios-band]");
    if (!buttons.length) { return; }
    var panels = $$("[data-band-panel]");
    function show(band) {
      buttons.forEach(function (button) {
        button.setAttribute("aria-pressed", String(button.getAttribute("data-ios-band") === band));
      });
      panels.forEach(function (panel) {
        panel.hidden = panel.getAttribute("data-band-panel") !== band;
      });
    }
    buttons.forEach(function (button) {
      button.addEventListener("click", function () {
        show(button.getAttribute("data-ios-band"));
      });
    });
    // A link from elsewhere can name a band: install.html#band-26.
    var match = /^#band-([a-z0-9]+)$/.exec(location.hash || "");
    if (match && buttons.some(function (button) { return button.getAttribute("data-ios-band") === match[1]; })) {
      show(match[1]);
    }
  }

  /* ----------------------------------------------------------- phone stage */

  // The hero's phone. Four tabs, four screens, one visible at a time; the arrow
  // keys move between tabs because a tablist that only answers to a pointer is
  // a tablist half the readers cannot use.
  function wirePhoneStage() {
    var tabs = $$("[data-phone-stage]");
    if (!tabs.length) { return; }
    var panels = $$("[data-phone-panel]");
    var captions = {
      storefront: "One row per app, merged from the sources you follow, with the checksum shown before the download starts.",
      backends: "The four signing backends. Auto names the engine it picked before anything is written.",
      pairing: "No computer: a six-digit code, and the loopback responder on 127.0.0.1:51820.",
      library: "Installed apps, the backend that signed each, and the profile expiry date."
    };
    var caption = $("[data-phone-caption]");

    function show(stage) {
      tabs.forEach(function (tab) {
        var active = tab.getAttribute("data-phone-stage") === stage;
        tab.setAttribute("aria-selected", String(active));
        tab.tabIndex = active ? 0 : -1;
      });
      panels.forEach(function (panel) {
        panel.hidden = panel.getAttribute("data-phone-panel") !== stage;
      });
      if (caption && captions[stage]) { caption.textContent = captions[stage]; }
    }

    tabs.forEach(function (tab, index) {
      tab.addEventListener("click", function () {
        show(tab.getAttribute("data-phone-stage"));
      });
      tab.addEventListener("keydown", function (event) {
        var step = event.key === "ArrowRight" ? 1 : event.key === "ArrowLeft" ? -1 : 0;
        if (!step) { return; }
        event.preventDefault();
        var next = tabs[(index + step + tabs.length) % tabs.length];
        show(next.getAttribute("data-phone-stage"));
        next.focus();
      });
    });
  }

  /* ------------------------------------------------------ iOS advice banner */

  // The band buttons on the landing page carry their own sentence. The banner is
  // the one place that sentence appears, so a reader who taps a band reads the
  // consequence without scrolling to a panel.
  function wireIOSAdvice() {
    var banner = $("#ios-advice-banner");
    var buttons = $$("[data-advice]");
    if (!banner || !buttons.length) { return; }
    buttons.forEach(function (button) {
      button.addEventListener("click", function () {
        var advice = button.getAttribute("data-advice");
        if (advice) { banner.textContent = advice; }
      });
    });
  }

  /* ---------------------------------------------------------- error decoder */

  // A reader arrives with a code and nothing else. The filter matches the code, the
  // cause and the remedy, so searching "sign in" finds -29004 and searching "-29004"
  // finds the same row.
  function wireErrorDecoder() {
    var search = $("[data-error-search]");
    if (!search) { return; }
    var rows = $$("[data-error-row]");
    var empty = $("[data-error-empty]");
    var count = $("[data-error-count]");
    function apply() {
      var query = search.value.trim().toLowerCase();
      var shown = 0;
      rows.forEach(function (row) {
        var haystack = (row.getAttribute("data-error-row") + " " + row.textContent).toLowerCase();
        var hit = !query || haystack.indexOf(query) !== -1;
        row.hidden = !hit;
        if (hit) { shown += 1; }
      });
      if (empty) { empty.hidden = shown !== 0; }
      if (count) {
        count.textContent = shown + " of " + rows.length + " codes shown";
      }
    }
    search.addEventListener("input", apply);
    var clear = $("[data-error-clear]");
    if (clear) {
      clear.addEventListener("click", function () {
        search.value = "";
        apply();
        search.focus();
      });
    }
    apply();
  }

  /* ------------------------------------------------------- slot calculator */

  // The arithmetic Apple actually applies: one App ID per app and per extension,
  // ten new App IDs in a rolling week for a free account, and three concurrently
  // *active* installs — which is a different limit from the weekly one, and the
  // reason offloading helps at all.
  var FREE_WEEKLY_APPIDS = 10;
  var FREE_ACTIVE_SLOTS = 3;

  function wireSlotCalculator() {
    var form = $("[data-slot-calculator]");
    if (!form) { return; }
    var apps = $("[data-slot-apps]", form);
    var extensions = $("[data-slot-extensions]", form);
    var paid = $("[data-slot-paid]", form);
    var offload = $("[data-slot-offload]", form);
    var out = $("[data-slot-output]", form);
    var detail = $("[data-slot-detail]", form);
    if (!apps || !extensions || !out) { return; }

    function number(node, fallback) {
      var value = parseInt(node && node.value, 10);
      return isNaN(value) ? fallback : Math.max(0, Math.min(200, value));
    }

    function update() {
      var appCount = number(apps, 1);
      var extensionCount = number(extensions, 1);
      var isPaid = !!(paid && paid.checked);
      var offloading = !!(offload && offload.checked);
      var perApp = 1 + extensionCount;
      var identifiers = appCount * perApp;
      var activeSlots = isPaid ? appCount : Math.min(appCount, FREE_ACTIVE_SLOTS);
      var lines = [];
      lines.push("App IDs this week: " + identifiers + " (" + appCount + " apps × " +
        perApp + " identifiers each)");
      if (isPaid) {
        lines.push("A paid account has no weekly App ID ceiling; the limit here is 100 registered devices.");
      } else {
        var weeks = identifiers === 0 ? 0 : Math.ceil(identifiers / FREE_WEEKLY_APPIDS);
        lines.push("Free accounts create " + FREE_WEEKLY_APPIDS + " App IDs per rolling week, so this takes " +
          (weeks === 0 ? "no time at all" : weeks + (weeks === 1 ? " week" : " weeks")) + ".");
        lines.push("Strip an extension you do not use and the count drops by one per app; that is the only saving that changes the weekly number.");
      }
      if (offloading) {
        lines.push("Offloading keeps the app's data in a .zip and frees the active slot. Concurrency becomes " +
          FREE_ACTIVE_SLOTS + "; the library itself is not limited.");
      } else {
        lines.push("Active installs at once: " + activeSlots +
          (isPaid ? "" : " — a fourth app has to be offloaded or removed first") + ".");
      }
      out.textContent = lines[0];
      if (detail) {
        detail.textContent = lines.slice(1).join(" ");
      }
    }

    [apps, extensions].forEach(function (node) {
      if (!node) { return; }
      node.addEventListener("input", update);
      node.addEventListener("change", update);
    });
    [paid, offload].forEach(function (node) {
      if (!node) { return; }
      node.addEventListener("change", update);
    });
    update();
  }

  function wireStage() {
    var stage = $("[data-preview-stage]");
    if (!stage) { return; }
    var tabs = $$("[data-stage]", stage);
    var panels = $$("[data-stage-panel]", stage);
    var image = $("[data-stage-image]", stage);
    if (!tabs.length) { return; }

    function select(slug, focus) {
      tabs.forEach(function (tab) {
        var active = tab.getAttribute("data-stage") === slug;
        tab.setAttribute("aria-selected", active ? "true" : "false");
        tab.tabIndex = active ? 0 : -1;
        if (active && focus) { tab.focus(); }
      });
      panels.forEach(function (panel) {
        panel.hidden = panel.getAttribute("data-stage-panel") !== slug;
      });
      if (image) {
        image.src = "assets/showcase/" + slug + ".svg";
        image.alt = "";
      }
    }

    tabs.forEach(function (tab, index) {
      tab.addEventListener("click", function () {
        select(tab.getAttribute("data-stage"), false);
      });
      tab.addEventListener("keydown", function (event) {
        var next = null;
        if (event.key === "ArrowRight") { next = (index + 1) % tabs.length; }
        if (event.key === "ArrowLeft") { next = (index - 1 + tabs.length) % tabs.length; }
        if (event.key === "Home") { next = 0; }
        if (event.key === "End") { next = tabs.length - 1; }
        if (next === null) { return; }
        event.preventDefault();
        select(tabs[next].getAttribute("data-stage"), true);
      });
    });
    select(tabs[0].getAttribute("data-stage"), false);
  }

  /* --------------------------------------------------------- setup advisor */

  /* --------------------------------------------------- profile inspector */

  function parsePlist(xmlText) {
    var document_ = new DOMParser().parseFromString(xmlText, "application/xml");
    if (document_.querySelector("parsererror")) { return null; }
    var root = document_.querySelector("plist > *");
    if (!root) { return null; }
    return readValue(root);

    function readValue(node) {
      if (!node) { return null; }
      switch (node.tagName) {
        case "dict": {
          var output = {};
          var children = Array.prototype.slice.call(node.children);
          for (var index = 0; index < children.length; index += 1) {
            if (children[index].tagName !== "key") { continue; }
            var key = children[index].textContent;
            output[key] = readValue(children[index + 1]);
          }
          return output;
        }
        case "array":
          return Array.prototype.slice.call(node.children).map(readValue);
        case "true": return true;
        case "false": return false;
        case "integer": return Number(node.textContent);
        case "real": return Number(node.textContent);
        case "date": return node.textContent;
        case "data": return node.textContent;
        default: return node.textContent;
      }
    }
  }

  function wireProfileInspector() {
    var root = $("[data-profile-inspector]");
    if (!root) { return; }
    var input = $("[data-profile-file]", root);
    var table = $("[data-profile-table]", root);
    var rows = $("[data-profile-rows]", root);
    var empty = $("[data-profile-empty]", root);
    var entitlements = $("[data-profile-entitlements]", root);
    var entitlementText = $("[data-profile-entitlement-text]", root);
    if (!input) { return; }

    input.addEventListener("change", function () {
      var file = input.files && input.files[0];
      if (!file) { return; }
      var reader = new FileReader();
      reader.onload = function () {
        var buffer = reader.result;
        var bytes_ = new Uint8Array(buffer);
        var text = "";
        for (var index = 0; index < bytes_.length; index += 1) {
          text += String.fromCharCode(bytes_[index]);
        }
        var start = text.indexOf("<?xml");
        var plistStart = text.indexOf("<plist");
        var end = text.indexOf("</plist>");
        if (start < 0 && plistStart < 0) {
          if (empty) {
            empty.hidden = false;
            empty.textContent =
              "This profile is not an XML property list, so this page cannot read it. "
              + "KagiStore's certificate screen uses the same parser the system does.";
          }
          table.hidden = true;
          return;
        }
        var from = start >= 0 ? start : plistStart;
        var parsed = parsePlist(text.slice(from, end + "</plist>".length));
        if (!parsed) {
          if (empty) {
            empty.hidden = false;
            empty.textContent = "The profile's property list could not be parsed.";
          }
          table.hidden = true;
          return;
        }
        if (empty) { empty.hidden = true; }
        rows.textContent = "";
        var facts = [
          ["Name", parsed.Name || "unnamed"],
          ["App ID", parsed["AppIDName"] || parsed["AppIDName"] || "—"],
          ["Team", Array.isArray(parsed.TeamIdentifier) ? parsed.TeamIdentifier.join(", ") : "—"],
          ["UUID", parsed.UUID || "—"],
          ["Expires", parsed.ExpirationDate || "—"],
          ["Platforms", Array.isArray(parsed.Platforms) ? parsed.Platforms.join(", ") : "—"],
          ["Devices", Array.isArray(parsed.ProvisionedDevices)
            ? parsed.ProvisionedDevices.length + " UDIDs" : "not device-bound"]
        ];
        facts.forEach(function (pair) {
          var row = document.createElement("tr");
          var term = document.createElement("th");
          term.scope = "row";
          term.textContent = pair[0];
          var value = document.createElement("td");
          value.textContent = pair[1];
          row.appendChild(term);
          row.appendChild(value);
          rows.appendChild(row);
        });
        var granted = parsed.Entitlements || {};
        var keys = Object.keys(granted);
        if (keys.length && entitlementText && entitlements) {
          entitlementText.textContent = keys.sort().map(function (key) {
            var value = granted[key];
            var rendered = typeof value === "object" ? JSON.stringify(value) : String(value);
            return key + " = " + rendered;
          }).join("\n");
          entitlements.hidden = false;
        } else if (entitlements) {
          entitlements.hidden = true;
        }
        table.hidden = false;
      };
      reader.readAsArrayBuffer(file);
    });
  }

  /* -------------------------------------------------------- manifest form */

  function escapeXML(value) {
    return String(value)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function manifestPlist(values) {
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
      + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
      + '<plist version="1.0">\n<dict>\n  <key>items</key>\n  <array>\n    <dict>\n'
      + '      <key>assets</key>\n      <array>\n        <dict>\n'
      + '          <key>kind</key><string>software-package</string>\n'
      + '          <key>url</key><string>' + escapeXML(values.ipa) + '</string>\n'
      + '        </dict>\n      </array>\n      <key>metadata</key>\n      <dict>\n'
      + '        <key>bundle-identifier</key><string>' + escapeXML(values.bundle) + '</string>\n'
      + '        <key>bundle-version</key><string>' + escapeXML(values.version) + '</string>\n'
      + '        <key>kind</key><string>software</string>\n'
      + '        <key>title</key><string>' + escapeXML(values.title) + '</string>\n'
      + '      </dict>\n    </dict>\n  </array>\n</dict>\n</plist>\n';
  }

  function wireManifestForm() {
    var form = $("[data-manifest-form]");
    if (!form) { return; }
    var result = $("[data-manifest-result]");
    var error = $("[data-manifest-error]");
    var text = $("[data-manifest-text]");
    var linkNode = $("[data-manifest-link]");
    var open = $("[data-manifest-open]");
    var qr = $("[data-manifest-qr]");

    form.addEventListener("submit", function (event) {
      event.preventDefault();
      var data = new FormData(form);
      var values = {
        ipa: String(data.get("ipa") || "").trim(),
        bundle: String(data.get("bundle") || "").trim(),
        version: String(data.get("version") || "").trim(),
        title: String(data.get("title") || "").trim()
      };
      var problem = null;
      if (!/^https:\/\//i.test(values.ipa)) {
        problem = "The package address has to be HTTPS: iOS refuses a plain HTTP manifest.";
      } else if (!values.bundle || values.bundle.indexOf(".") < 0) {
        problem = "The bundle identifier needs at least one dot, for example app.kagistore.ios.";
      } else if (!values.version) {
        problem = "The bundle version cannot be empty.";
      } else if (!values.title) {
        problem = "The title is what the installer shows; it cannot be empty.";
      }
      if (problem) {
        form.setAttribute("data-invalid", "true");
        announce(error, problem, "error");
        if (result) { result.hidden = true; }
        return;
      }
      form.removeAttribute("data-invalid");
      if (error) { error.hidden = true; }

      var plist = manifestPlist(values);
      var manifestURL = new URL("manifest.plist", values.ipa.replace(/[^/]*$/, "")).toString();
      var installLink = "itms-services://?action=download-manifest&url="
        + encodeURIComponent(manifestURL);

      if (text) { text.textContent = plist; }
      if (linkNode) {
        linkNode.textContent = "1. Save the manifest as manifest.plist beside the package at "
          + manifestURL + "\n2. Open: " + installLink;
      }
      if (open) {
        open.href = installLink;
        open.setAttribute("aria-disabled", "false");
      }
      if (result) { result.hidden = false; }
      renderQR(qr, installLink, 180, "Install link");
      var button = $("[data-download-manifest]");
      if (button) {
        button.onclick = function () {
          download("manifest.plist", plist, "text/xml;charset=utf-8");
        };
      }
    });
    form.addEventListener("reset", function () {
      if (result) { result.hidden = true; }
      if (error) { error.hidden = true; }
    });
  }

  /* ------------------------------------------------------------ DNS profile */

  function dnsProfile(label, resolver) {
    var identifier = "app.kagistore.dns." + resolver.replace(/[^a-z0-9]+/gi, "-").toLowerCase();
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
      + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
      + '<plist version="1.0">\n<dict>\n'
      + '  <key>PayloadContent</key>\n  <array>\n    <dict>\n'
      + '      <key>PayloadType</key><string>com.apple.dnsSettings.managed</string>\n'
      + '      <key>PayloadIdentifier</key><string>' + escapeXML(identifier) + '.dns</string>\n'
      + '      <key>PayloadUUID</key><string>' + uuidLike(identifier + ".dns") + '</string>\n'
      + '      <key>PayloadDisplayName</key><string>' + escapeXML(label) + '</string>\n'
      + '      <key>PayloadVersion</key><integer>1</integer>\n'
      + '      <key>DNSSettings</key>\n      <dict>\n'
      + '        <key>DNSProtocol</key><string>Cleartext</string>\n'
      + '        <key>ServerAddresses</key>\n        <array>\n'
      + '          <string>' + escapeXML(resolver) + '</string>\n'
      + '        </array>\n      </dict>\n    </dict>\n  </array>\n'
      + '  <key>PayloadType</key><string>Configuration</string>\n'
      + '  <key>PayloadIdentifier</key><string>' + escapeXML(identifier) + '</string>\n'
      + '  <key>PayloadUUID</key><string>' + uuidLike(identifier) + '</string>\n'
      + '  <key>PayloadDisplayName</key><string>' + escapeXML(label) + '</string>\n'
      + '  <key>PayloadDescription</key><string>Points DNS at a resolver you run. '
      + 'This profile can be removed in Settings at any time.</string>\n'
      + '  <key>PayloadVersion</key><integer>1</integer>\n'
      + '  <key>PayloadOrganization</key><string>KagiStore</string>\n'
      + '  <key>PayloadRemovalDisallowed</key><false/>\n'
      + '</dict>\n</plist>\n';
  }

  // A stable UUID-shaped value derived from a string: the profile is generated
  // twice for the same input and must produce the same identifier, or iOS treats
  // it as a second profile instead of an update.
  function uuidLike(seed) {
    var hash = 0;
    for (var index = 0; index < seed.length; index += 1) {
      hash = ((hash << 5) - hash + seed.charCodeAt(index)) | 0;
    }
    var hex = ("00000000" + (hash >>> 0).toString(16)).slice(-8);
    var hex2 = ("00000000" + ((hash * 2654435761) >>> 0).toString(16)).slice(-8);
    return (hex + "-" + hex.slice(0, 4) + "-4" + hex.slice(4, 7) + "-8"
      + hex2.slice(0, 3) + "-" + hex2 + hex.slice(0, 4));
  }

  function wireDNSForm() {
    var form = $("[data-dns-form]");
    if (!form) { return; }
    var result = $("[data-dns-result]");
    var text = $("[data-dns-text]");
    var error = $("[data-dns-error]");
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      var data = new FormData(form);
      var resolver = String(data.get("resolver") || "").trim();
      var label = String(data.get("label") || "KagiStore DNS").trim();
      if (!/^[a-z0-9.:-]+$/i.test(resolver) || resolver.length < 3) {
        announce(error, "Enter a resolver host name or IP address, with no scheme or path.", "error");
        if (result) { result.hidden = true; }
        return;
      }
      if (error) { error.hidden = true; }
      var profile = dnsProfile(label, resolver);
      if (text) { text.textContent = profile; }
      if (result) { result.hidden = false; }
      var button = $("[data-download-dns]");
      if (button) {
        button.onclick = function () {
          download("kagistore-dns.mobileconfig", profile, "application/x-apple-aspen-config");
        };
      }
    });
    form.addEventListener("reset", function () {
      if (result) { result.hidden = true; }
      if (error) { error.hidden = true; }
    });
  }

  /* --------------------------------------------------------------- verifier */

  function wireVerifier() {
    var root = $("[data-verifier]");
    if (!root) { return; }
    var input = $("[data-verify-file]", root);
    var facts = $("[data-verify-facts]", root);
    var actions = $("[data-verify-actions]", root);
    var name = $("[data-verify-name]", root);
    var size = $("[data-verify-size]", root);
    var digestNode = $("[data-verify-digest]", root);
    var expected = $("[data-verify-expected]", root);
    var verdict = $("[data-verify-verdict]", root);
    var empty = $("[data-verify-empty]", root);
    var current = "";

    function toHex(buffer) {
      return Array.prototype.map.call(new Uint8Array(buffer), function (byte) {
        return ("0" + byte.toString(16)).slice(-2);
      }).join("");
    }

    function compare() {
      var wanted = (expected.value || "").trim().toLowerCase().replace(/[^0-9a-f]/g, "");
      if (!current) { return; }
      if (!wanted) {
        verdict.textContent = "The digest above is what this file is. Paste a published digest to compare.";
        verdict.removeAttribute("data-kind");
        return;
      }
      if (wanted.length !== 64) {
        announce(verdict, "A SHA-256 digest is 64 hexadecimal characters; this one is "
          + wanted.length + ".", "error");
        return;
      }
      if (wanted === current) {
        announce(verdict, "Match. This file is byte for byte the file that digest describes.", "ok");
      } else {
        announce(verdict,
          "No match. This is a different file: do not install it until you know why.", "error");
      }
    }

    input.addEventListener("change", function () {
      var file = input.files && input.files[0];
      if (!file) { return; }
      if (!(window.crypto && window.crypto.subtle)) {
        announce(verdict,
          "This browser does not expose SHA-256 without a secure connection. Open this page over HTTPS.",
          "error");
        return;
      }
      verdict.textContent = "Reading " + file.name + "…";
      file.arrayBuffer().then(function (buffer) {
        return window.crypto.subtle.digest("SHA-256", buffer).then(function (hashed) {
          current = toHex(hashed);
          if (empty) { empty.hidden = true; }
          if (facts) { facts.hidden = false; }
          if (actions) { actions.hidden = false; }
          if (name) { name.textContent = file.name; }
          if (size) { size.textContent = bytes(file.size); }
          if (digestNode) { digestNode.textContent = current; }
          compare();
        });
      }).catch(function (error) {
        announce(verdict, "The file could not be read: " + error.message, "error");
      });
    });
    if (expected) { expected.addEventListener("input", compare); }
  }

  /* ------------------------------------------------------------ link builder */

  var LINK_PARAM_ROUTES = { install: "url", source: "url", certificate: "data", app: "id" };

  function wireLinkBuilder() {
    var form = $("[data-link-form]");
    if (!form) { return; }
    var route = $("[data-link-route]", form);
    var error = $("[data-link-error]");
    var result = $("[data-link-result]");
    var deep = $("[data-link-deep]");
    var web = $("[data-link-web]");
    var open = $("[data-link-open]");
    var qr = $("[data-link-qr]");
    var urlField = form.querySelector('input[name="url"]');

    function syncField() {
      if (!route || !urlField) { return; }
      var needed = LINK_PARAM_ROUTES[route.value];
      urlField.disabled = !needed;
      urlField.placeholder = needed === "id"
        ? "app.kagistore.ios"
        : needed === "data" ? "base64 certificate data" : "https://example.com/App.ipa";
    }

    form.addEventListener("submit", function (event) {
      event.preventDefault();
      var data = new FormData(form);
      var selected = String(data.get("route") || "install");
      var value = String(data.get("url") || "").trim();
      var keep = data.get("lc") === "1";
      var parameter = LINK_PARAM_ROUTES[selected];
      if (parameter && !value) {
        announce(error, "This destination needs a value in the URL field.", "error");
        return;
      }
      if (parameter === "url" && value && !/^https:\/\//i.test(value)) {
        announce(error,
          "KagiStore accepts HTTPS addresses only, so a link with another scheme would be refused.",
          "error");
        return;
      }
      if (error) { error.hidden = true; }

      var deepLink = "kagistore://" + selected;
      var query = [];
      if (parameter) {
        query.push(parameter + "=" + encodeURIComponent(value));
      }
      if (keep) { query.push("lc=1"); }
      if (query.length) { deepLink += "?" + query.join("&"); }
      var webLink = new URL("open.html", window.location.href);
      webLink.searchParams.set("url", deepLink);

      if (deep) { deep.textContent = deepLink; }
      if (web) { web.textContent = webLink.toString(); }
      if (open) { open.href = deepLink; }
      if (result) { result.hidden = false; }
      renderQR(qr, deepLink, 180, "Deep link");
    });
    form.addEventListener("reset", function () {
      if (result) { result.hidden = true; }
      if (error) { error.hidden = true; }
      syncField();
    });
    if (route) {
      route.addEventListener("change", syncField);
      syncField();
    }
  }

  /* -------------------------------------------------------- open forwarder */

  function wireOpenForwarder() {
    var root = $("[data-open-forward]");
    if (!root) { return; }
    // Two parameters, two destinations: `url` is a package, `source` is a feed.
    // A link shared in a chat client arrives here as https and leaves as the
    // app's own scheme, which is the only scheme iOS lets us open directly.
    var params = new URL(window.location.href).searchParams;
    var target = params.get("url") || params.get("source") || "";
    var kind = params.get("source") && !params.get("url") ? "source" : "install";
    var empty = $("[data-open-empty]", root);
    var body = $("[data-open-body]", root);
    var targetNode = $("[data-open-target]", root);
    var action = $("[data-open-action]", root);
    var warning = $("[data-open-warning]", root);
    if (!target) { return; }
    if (empty) { empty.hidden = true; }
    if (body) { body.hidden = false; }
    if (targetNode) { targetNode.textContent = target; }
    // An https destination is wrapped in the app's scheme; a link that is
    // already kagistore:// or itms-services:// is passed through untouched.
    var direct = /^(kagistore:\/\/|itms-services:\/\/)/i.test(target);
    var allowed = direct || /^https:\/\//i.test(target) || /^http:\/\//i.test(target);
    var deepLink = direct
      ? target
      : allowed
        ? "kagistore://" + kind + "?url=" + encodeURIComponent(target)
        : "";
    var deepNode = $("[data-open-deeplink]", root);
    if (deepNode) { deepNode.textContent = deepLink; }
    if (action) {
      if (deepLink) {
        action.href = deepLink;
      } else {
        action.href = "#";
        action.setAttribute("aria-disabled", "true");
        action.addEventListener("click", function (event) { event.preventDefault(); });
      }
    }
    if (warning && !allowed) {
      warning.hidden = false;
      warning.textContent =
        "This link is not a KagiStore or itms-services address, so it is shown for "
        + "copying rather than opened: a forwarded link should not be able to take "
        + "you somewhere the page did not name.";
    }
  }

  /* ------------------------------------------------------- quick link builder */

  // The same three destinations the app routes, built in one field. It shares the
  // forwarding page with the lander above, so a link made here can be tested here.
  function wireQuickLink() {
    var form = $("[data-quick-link]");
    if (!form) { return; }
    var route = $("[data-quick-route]", form);
    var value = $("[data-quick-value]", form);
    var error = $("[data-quick-error]", form);
    var result = $("[data-quick-result]", form);
    var deepNode = $("[data-quick-deep]", form);
    var webNode = $("[data-quick-web]", form);
    var open = $("[data-quick-open]", form);
    var qr = $("[data-quick-qr]", form);
    if (!route || !value || !deepNode) { return; }

    function fail(message) {
      if (error) { error.hidden = false; error.textContent = message; }
      if (result) { result.hidden = true; }
      if (deepNode) { deepNode.textContent = ""; }
      if (qr) { qr.hidden = true; }
    }

    function build() {
      var raw = value.value.trim();
      if (!raw) { fail("Enter an address, or a bundle identifier for an app."); return; }
      if (route.value === "app") {
        if (!/^[A-Za-z0-9][A-Za-z0-9.-]{2,}$/.test(raw)) {
          fail("A bundle identifier looks like com.example.app — letters, digits, dots and dashes.");
          return;
        }
        var appLink = "kagistore://app?id=" + encodeURIComponent(raw);
        var appWeb = "open.html?url=" + encodeURIComponent(raw);
        present(appLink, appWeb);
        return;
      }
      if (!/^https:\/\//i.test(raw)) {
        fail("A package or feed has to be an https address; plain http is refused by the app too.");
        return;
      }
      var deep = "kagistore://" + (route.value === "source" ? "source" : "install") +
        "?url=" + encodeURIComponent(raw);
      present(deep, "open.html?url=" + encodeURIComponent(raw));
    }

    function present(deep, webFallback) {
      if (error) { error.hidden = true; }
      if (result) { result.hidden = false; }
      deepNode.textContent = deep;
      if (webNode) { webNode.textContent = webFallback; }
      if (open) { open.href = deep; }
      if (qr) {
        if (window.KagiQR) {
          qr.innerHTML = window.KagiQR.svg(deep, { size: 150, label: "Link code" });
          qr.hidden = false;
        } else {
          qr.hidden = true;
        }
      }
    }

    route.addEventListener("change", function () {
      value.placeholder = route.value === "app"
        ? "com.example.app"
        : "https://example.com/App.ipa";
      if (value.value.trim()) { build(); }
    });
    value.addEventListener("input", build);
    build();
  }

  /* ----------------------------------------------------------- status probes */

  function wireStatus() {
    var list = $("[data-status-list]");
    if (!list) { return; }
    function mark(key, ok, detail) {
      var item = list.querySelector('[data-status="' + key + '"]');
      if (!item) { return; }
      var badge = item.querySelector(".badge");
      if (badge) {
        badge.className = "badge " + (ok ? "ok" : "warn");
        badge.textContent = ok ? "OK" : "Missing";
      }
      if (detail) { item.setAttribute("data-detail", detail); }
    }
    fetch("manifest.webmanifest", { cache: "no-cache" })
      .then(function (response) { mark("manifest", response.ok); })
      .catch(function () { mark("manifest", false); });
    if ("serviceWorker" in navigator) {
      navigator.serviceWorker.getRegistration().then(function (registration) {
        mark("service-worker", Boolean(registration));
      }).catch(function () { mark("service-worker", false); });
    } else {
      mark("service-worker", false);
    }
    fetch("ota/certificates.json", { cache: "no-cache" })
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(function (data) {
        var count = (data && Array.isArray(data.certificates)) ? data.certificates.length : 0;
        mark("certificates", true, count + " certificate(s) published");
      })
      .catch(function () { mark("certificates", false); });
    fetch("data/releases.json", { cache: "no-cache" })
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(function (data) {
        mark("release", Boolean(data && Array.isArray(data.releases) && data.releases.length));
      })
      .catch(function () { mark("release", false); });
  }

  /* ------------------------------------------------------- inline includes */

  function wireIncludes() {
    $$("[data-include]").forEach(function (node) {
      var path = node.getAttribute("data-include");
      fetch(path, { cache: "no-cache" })
        .then(function (response) { return response.ok ? response.text() : null; })
        .then(function (text) {
          if (text) { node.textContent = text; }
        })
        .catch(function () { /* the download link is the fallback */ });
    });
  }


  /* ------------------------------------------------------- install wizard */

  // One decision engine for both the compact form on the overview page and the
  // full wizard. It reads `data/installation-methods.json` — the registry the app
  // also reads — so the site cannot recommend a route the app does not have.
  //
  // The order below is a preference, not a rule: a route is only offered when its
  // own facts allow it (iOS minimum, computer, account, stage).
  function wizardRegistry() {
    if (!wizardRegistry.promise) {
      wizardRegistry.promise = fetch("data/installation-methods.json", { cache: "no-cache" })
        .then(function (response) {
          if (!response.ok) { throw new Error("HTTP " + response.status); }
          return response.json();
        });
    }
    return wizardRegistry.promise;
  }

  function answerOf(form, name) {
    var checked = form.querySelector('input[name="' + name + '"]:checked');
    return checked ? checked.value : "";
  }

  function clearList(node) {
    if (!node) { return; }
    node.textContent = "";
  }

  function addStep(list, text) {
    if (!list) { return; }
    var item = document.createElement("li");
    item.textContent = text;
    list.appendChild(item);
  }

  function addLink(list, href, text) {
    if (!list) { return; }
    var item = document.createElement("li");
    var link = document.createElement("a");
    link.href = href;
    link.textContent = text;
    item.appendChild(link);
    list.appendChild(item);
  }

  function wireWizard() {
    var form = $("[data-wizard]");
    if (!form) { return; }

    var result = $("[data-wizard-result]", form);
    var body = $("[data-wizard-body]", form);
    var title = $("[data-wizard-title]", form);
    var summary = $("[data-wizard-summary]", form);
    var requires = $("[data-wizard-requires]", form);
    var route = $("[data-wizard-route]", form);
    var proves = $("[data-wizard-proves]", form);
    var recovery = $("[data-wizard-recovery]", form);
    var doc = $("[data-wizard-doc]", form);
    var alternatives = $("[data-wizard-alternatives]", form);
    var altList = $("[data-wizard-alt]", form);
    var guide = $("[data-wizard-guide]", form);
    var verify = $("[data-wizard-verify]", form);
    var warnings = $("[data-wizard-warnings]", form);
    var refused = $("[data-wizard-refused]", form);
    var refusedList = $("[data-wizard-refusals]", form);

    function renderUnavailable(method) {
      if (body) { body.hidden = true; }
      if (alternatives) { alternatives.hidden = true; }
      announce(result,
        method
          ? "No route in this build can carry a second device from this iPhone alone. " +
            method.summary
          : "No route in this build fits these answers.",
        "warn");
    }

    /* One step of the route, with the two things that make it usable: what the
       reader should see when it worked, and what to do when it did not. */
    function addGuideStep(host, action, index) {
      if (!host) { return; }
      var item = document.createElement("li");
      item.className = "guide-step";
      var heading = document.createElement("h4");
      heading.textContent = index + ". " + action.do;
      var expect = document.createElement("p");
      expect.className = "guide-expect";
      expect.textContent = "You should see: " + action.expect;
      var fails = document.createElement("p");
      fails.className = "guide-fail";
      fails.textContent = "If not: " + action.ifFails;
      item.appendChild(heading);
      item.appendChild(expect);
      item.appendChild(fails);
      host.appendChild(item);
    }

    function render(method, rest, answers) {
      if (result) { result.removeAttribute("data-kind"); }
      if (body) { body.hidden = false; }
      if (title) { title.textContent = method.name; }
      if (summary) { summary.textContent = method.summary; }
      clearList(requires);
      (method.requires || []).forEach(function (item) { addStep(requires, item); });
      clearList(route);
      (method.steps || []).forEach(function (item) { addStep(route, item); });
      var routeSteps = (method.guide && method.guide.actions) || [];
      clearList(guide);
      routeSteps.forEach(function (action, index) { addGuideStep(guide, action, index + 1); });
      clearList(verify);
      ((method.guide && method.guide.verify) || []).forEach(function (item) {
        addStep(verify, item);
      });
      clearList(warnings);
      ((method.guide && method.guide.warnings) || []).forEach(function (item) {
        addStep(warnings, item);
      });
      if (proves) { proves.textContent = method.proves || ""; }
      if (recovery) { recovery.textContent = method.recovery || ""; }
      if (doc && method.doc) { doc.href = method.doc; }
      if (result) {
        result.textContent = "Recommended: " + method.name + ".";
        result.removeAttribute("data-kind");
      }
      if (answers.network === "mobile") {
        addStep(requires, "Mobile data only: a large download may wait for a rule you set in Settings.");
      }
      if (answers.ios === "17") {
        addStep(requires, "iOS 17 needs Developer Mode on for builds with development entitlements.");
      }
      clearList(altList);
      var others = rest.slice(0, 4);
      others.forEach(function (other) {
        addLink(altList, other.doc || "install.html", other.name + " — " + other.summary);
      });
      if (alternatives) { alternatives.hidden = others.length === 0; }
    }

    /* Why the routes that were not chosen were not chosen. A reader who saw a
       method named somewhere else can find it here with the fact that refused it. */
    function renderRefusals(list, answers) {
      if (!refused || !refusedList) { return; }
      clearList(refusedList);
      var planner = window.KagiRoutePlan;
      if (!planner || !planner.rejections) { refused.hidden = true; return; }
      var rows = planner.rejections(list, answers);
      var shown = 0;
      rows.forEach(function (row) {
        if (!row.reason || shown >= 6) { return; }
        var sentence = planner.explain(row.reason);
        if (!sentence) { return; }
        addStep(refusedList, row.method.name + " — " + sentence + ".");
        shown += 1;
      });
      refused.hidden = shown === 0;
    }

    function decide() {
      var answers = {
        goal: answerOf(form, "goal") || "first",
        ios: answerOf(form, "ios") || "27",
        computer: answerOf(form, "computer") || "none",
        account: answerOf(form, "account") || "free",
        signerApp: answerOf(form, "signerApp") || "no",
        packageAvailable: answerOf(form, "packageAvailable") || "no",
        network: answerOf(form, "network") || "wifi",
        pairing: answerOf(form, "pairing") || "none",
        devMode: answerOf(form, "devMode") || "off"
      };
      wizardRegistry().then(function (document_) {
        var methods = document_.methods || [];
        renderRefusals(methods, answers);
        // The decision itself is `assets/route-plan.js`, which the tests run
        // directly; this function only decides what to draw.
        var plan = window.KagiRoutePlan
          ? window.KagiRoutePlan.chooseRoute(methods, answers)
          : { unavailable: true, method: null };
        if (plan.unavailable) {
          renderUnavailable(plan.reason === "second-device" ? plan.method : null);
          return;
        }
        render(plan.method, plan.alternatives || [], answers);
      }).catch(function () {
        if (body) { body.hidden = true; }
        if (alternatives) { alternatives.hidden = true; }
        announce(result,
          "This tab could not read the installation registry, so it will not guess. " +
          "The routes are written out on the install page.",
          "warn");
      });
    }

    form.addEventListener("change", decide);
    form.addEventListener("submit", function (event) {
      event.preventDefault();
      decide();
    });
    decide();
  }

  /* ------------------------------------------------------------ catalogue */

  function wireCatalogue() {
    var root = $("[data-catalogue]");
    if (!root) { return; }
    var list = $("[data-catalogue-list]");
    var search = $("[data-catalogue-search]");
    var category = $("[data-catalogue-category]");
    var count = $("[data-catalogue-count]");
    var empty = $("[data-catalogue-empty]");
    var feed = root.getAttribute("data-feed") || "app-repo.json";
    // A scoped view (the games page) shows one category of the same feed and says
    // which one. The filter is the feed's own `category` value, not a guess from
    // the app's name.
    var scope = root.getAttribute("data-scope") || "";
    var apps = [];

    function setMessage(message, kind) {
      if (!empty) { return; }
      empty.textContent = message;
      empty.hidden = !message;
      if (kind) { empty.setAttribute("data-kind", kind); }
    }

    function digestNote(app) {
      var versions = app.versions || [];
      var first = versions[0] || {};
      if (!first.sha256) {
        return "No digest published: the app will not offer this version for install.";
      }
      return "";
    }

    function render() {
      var query = (search && search.value || "").trim().toLowerCase();
      var wanted = (category && category.value) || scope;
      var shown = apps.filter(function (app) {
        if (wanted && (app.category || "") !== wanted) { return false; }
        if (!query) { return true; }
        return [app.name, app.bundleIdentifier, app.developerName]
          .filter(Boolean)
          .some(function (value) { return String(value).toLowerCase().indexOf(query) >= 0; });
      });
      if (list) {
        list.textContent = "";
        shown.forEach(function (app) {
          var item = document.createElement("li");
          var heading = document.createElement("h3");
          heading.textContent = app.name || app.bundleIdentifier || "Unnamed app";
          var developer = document.createElement("p");
          developer.textContent = app.developerName || "Unknown developer";
          var versions = app.versions || [];
          var latest = versions[0] || {};
          var meta = document.createElement("p");
          meta.className = "catalogue-meta";
          meta.textContent = [
            latest.version ? "Version " + latest.version : "No version published",
            latest.size ? bytes(latest.size) : "",
            app.bundleIdentifier || ""
          ].filter(Boolean).join(" \u00b7 ");
          var note = digestNote(app);
          item.appendChild(heading);
          item.appendChild(developer);
          item.appendChild(meta);
          if (note) {
            var warning = document.createElement("p");
            warning.textContent = note;
            item.appendChild(warning);
          }
          if (app.subtitle) {
            var subtitle = document.createElement("p");
            subtitle.textContent = app.subtitle;
            item.appendChild(subtitle);
          }
          list.appendChild(item);
        });
      }
      if (count) {
        count.textContent = shown.length === 0
          ? "Nothing matches in this feed"
          : shown.length + (shown.length === 1 ? " app" : " apps");
      }
      if (!apps.length) {
        setMessage(scope
          ? "This feed carries no apps yet, so it carries no " + scope + " either. " +
            "Add a source that publishes them."
          : "This feed carries no apps yet.");
      } else if (scope && !apps.some(function (app) { return app.category === scope; })) {
        setMessage("Nothing in this feed is filed under " + scope +
          ". The category list is in each app's own record.");
      } else {
        setMessage("");
      }
    }

    fetch(feed, { cache: "no-cache" })
      .then(function (response) {
        if (!response.ok) { throw new Error("HTTP " + response.status); }
        return response.json();
      })
      .then(function (document_) {
        apps = Array.isArray(document_.apps) ? document_.apps : [];
        if (category && apps.length) {
          var seen = {};
          apps.forEach(function (app) {
            if (app.category && !seen[app.category]) { seen[app.category] = true; }
          });
          Object.keys(seen).sort().forEach(function (name) {
            var option = document.createElement("option");
            option.value = name;
            option.textContent = name.charAt(0).toUpperCase() + name.slice(1);
            category.appendChild(option);
          });
        }
        render();
      })
      .catch(function () {
        if (count) { count.textContent = "Feed unavailable"; }
        setMessage(
          "The feed could not be read in this tab. The address is published in " +
          "sources.html, and the app reads the same file when it refreshes.",
          "warn");
      });

    if (search) { search.addEventListener("input", render); }
    if (category) { category.addEventListener("change", render); }
  }

  /* ------------------------------------------------------- documentation search */

  /* The index is generated from the pages, so it cannot disagree with what exists.
     The search itself is a substring match over title, description and section: no
     ranking that pretends to understand the question. */

  function wireSearch() {
    var form = $("[data-search]");
    if (!form) { return; }
    var input = $("[data-search-input]", form);
    var list = $("[data-search-results]", form);
    var count = $("[data-search-count]", form);
    if (!input || !list) { return; }
    var pages = [];

    function show(entries, query) {
      list.textContent = "";
      entries.forEach(function (entry) {
        var item = document.createElement("li");
        var link = document.createElement("a");
        link.href = entry.href;
        link.textContent = entry.title;
        item.appendChild(link);
        var detail = document.createElement("span");
        detail.textContent = " — " + entry.description;
        item.appendChild(detail);
        var where = document.createElement("span");
        where.className = "doc-search-section";
        where.textContent = entry.section ? " " + entry.section : "";
        item.appendChild(where);
        list.appendChild(item);
      });
      if (count) {
        count.textContent = !query
          ? pages.length + " pages indexed"
          : entries.length === 0
            ? "Nothing matches \u201c" + query + "\u201d"
            : entries.length + (entries.length === 1 ? " page matches" : " pages match");
      }
    }

    function run() {
      var query = (input.value || "").trim().toLowerCase();
      if (!query) {
        show([], "");
        return;
      }
      var matches = pages.filter(function (entry) {
        return [entry.title, entry.description, entry.section]
          .filter(Boolean)
          .some(function (value) { return String(value).toLowerCase().indexOf(query) >= 0; });
      }).slice(0, 20);
      show(matches, (input.value || "").trim());
    }

    fetch("data/search-index.json", { cache: "no-cache" })
      .then(function (response) {
        if (!response.ok) { throw new Error("HTTP " + response.status); }
        return response.json();
      })
      .then(function (document_) {
        pages = Array.isArray(document_.pages) ? document_.pages : [];
        show([], "");
      })
      .catch(function () {
        if (count) {
          count.textContent =
            "The search index could not be read in this tab. The pages are listed below.";
        }
      });

    form.addEventListener("submit", function (event) {
      event.preventDefault();
      run();
    });
    input.addEventListener("input", run);
  }

  /* --------------------------------------------------------- health check */

  /* The setup check. Every line below measures something this tab can observe, and
     the lines that cannot be measured here say so instead of turning green. A
     diagnostics page that reports pass for everything is an advertisement. */

  function wireHealth() {
    var root = $("[data-health]");
    if (!root) { return; }
    var button = $("[data-health-run]", root);
    var list = $("[data-health-list]", root);
    var summary = $("[data-health-summary]", root);
    if (!button || !list) { return; }

    function row(verdict, title, meaning) {
      var item = document.createElement("li");
      item.setAttribute("data-verdict", verdict);
      var heading = document.createElement("strong");
      heading.textContent = title;
      item.appendChild(heading);
      var detail = document.createElement("span");
      detail.textContent = " — " + meaning;
      item.appendChild(detail);
      list.appendChild(item);
    }

    function stored(key) {
      try {
        window.localStorage.setItem(key, "1");
        var read = window.localStorage.getItem(key);
        window.localStorage.removeItem(key);
        return read === "1";
      } catch (error) {
        return false;
      }
    }

    function checkData() {
      return fetch("data/compatibility.json", { cache: "no-cache" })
        .then(function (response) {
          if (!response.ok) { throw new Error("HTTP " + response.status); }
          return response.json();
        })
        .then(function (document_) {
          var profiles = document_.profiles || {};
          row("pass", "The site's own data loads",
            "compatibility.json parsed; the wizard reads the same registry.");
          if (!profiles.free || !profiles.paid) {
            row("fail", "Both signature lifetimes are published",
              "profiles.free and profiles.paid are required for the expiry calculator.");
          }
        })
        .catch(function () {
          row("fail", "The site's own data loads",
            "data/compatibility.json could not be read in this tab, so the tools " +
            "that depend on it would guess. Nothing was guessed.");
        });
    }

    function checkLoopback() {
      // Built at runtime rather than written into the page: the address is a
      // diagnostic probe, not a link a reader is invited to click.
      var address = ["http://", "127.0.0.1", ":8848/"].join("");
      if (typeof fetch !== "function" || typeof AbortController !== "function") {
        row("unknown", "The local install server", "this browser cannot probe it.");
        return Promise.resolve();
      }
      var controller = new AbortController();
      var timer = setTimeout(function () { controller.abort(); }, 1200);
      return fetch(address, { mode: "no-cors", signal: controller.signal })
        .then(function () {
          row("pass", "The local install server answers",
            "something is listening on the app's loopback port. That is a server " +
            "answering, not an install.");
        })
        .catch(function () {
          row("unknown", "The local install server",
            "nothing answered on the loopback port. That is expected unless the " +
            "app is running; this tab cannot tell the two apart.");
        })
        .then(function () { clearTimeout(timer); });
    }

    function run() {
      list.textContent = "";
      if (summary) { summary.hidden = true; }
      row(window.isSecureContext === true ? "pass" : "unknown",
        "A secure context",
        window.isSecureContext === true
          ? "the page is served over HTTPS, so the service worker and file tools work."
          : "this page is not in a secure context, so offline features stay off.");
      row(stored("kagistore.probe") ? "pass" : "fail",
        "Local storage",
        stored("kagistore.probe2")
          ? "the language and appearance choices can be remembered in this browser."
          : "choices cannot be remembered; nothing is uploaded instead.");
      row(navigator.serviceWorker ? "pass" : "unknown",
        "Offline worker",
        navigator.serviceWorker
          ? "the browser supports one; whether it is registered is reported by the app."
          : "this browser has no service worker, so the site works online only.");
      row("unknown", "The KagiStore app is installed",
        "a browser cannot see installed apps. Profile Hub in the app answers this, " +
        "and the shortcut page explains what a link can and cannot do.");
      return checkData().then(checkLoopback).then(function () {
        if (!summary) { return; }
        var failures = list.querySelectorAll('[data-verdict="fail"]').length;
        var unknowns = list.querySelectorAll('[data-verdict="unknown"]').length;
        summary.hidden = false;
        summary.textContent = failures === 0
          ? "No check failed in this tab. " + unknowns +
            " could not be measured here and are listed as unknown rather than passed."
          : failures + " check(s) failed. Each line says what it measured.";
      });
    }

    button.addEventListener("click", run);
    run();
  }

  /* ------------------------------------------------------------ collections */

  /* A source is a document the app parses, so the site can parse the same document
     the same way. What it reports is what it read: the collections declared, the
     categories derived when none are declared, and every reference that points at
     nothing. */

  function collectionGroups(document_, problems) {
    var apps = Array.isArray(document_.apps) ? document_.apps : [];
    var byIdentifier = {};
    apps.forEach(function (app) {
      if (app && typeof app.bundleIdentifier === "string" && app.bundleIdentifier) {
        byIdentifier[app.bundleIdentifier] = app;
      } else {
        problems.push("An app record has no bundleIdentifier, so it cannot be referenced.");
      }
    });
    var groups = [];
    var declared = document_.collections;
    if (declared !== undefined && !Array.isArray(declared)) {
      problems.push("collections must be an array when present.");
      declared = undefined;
    }
    if (Array.isArray(declared) && declared.length) {
      declared.forEach(function (collection, index) {
        if (!collection || typeof collection !== "object") {
          problems.push("collections[" + index + "] is not an object.");
          return;
        }
        if (typeof collection.name !== "string" || !collection.name.trim()) {
          problems.push("collections[" + index + "] has no name.");
          return;
        }
        var members = Array.isArray(collection.apps) ? collection.apps : [];
        if (!members.length) {
          problems.push("Collection '" + collection.name + "' lists no apps.");
        }
        var rows = [];
        members.forEach(function (identifier) {
          if (byIdentifier[identifier]) {
            rows.push(byIdentifier[identifier]);
          } else {
            problems.push("Collection '" + collection.name + "' names " + identifier +
              ", which this source does not carry.");
          }
        });
        groups.push({ name: collection.name.trim(), apps: rows, declared: true });
      });
      return groups;
    }
    // No collections declared: group by category, and say that is the derivation.
    var byCategory = {};
    apps.forEach(function (app) {
      var category = (app && typeof app.category === "string" && app.category) || "uncategorised";
      (byCategory[category] = byCategory[category] || []).push(app);
    });
    Object.keys(byCategory).sort().forEach(function (category) {
      groups.push({ name: category, apps: byCategory[category], declared: false });
    });
    return groups;
  }

  function wireCollections() {
    var form = $("[data-collections]");
    if (!form) { return; }
    var input = $("[data-collections-input]", form);
    var output = $("[data-collections-output]");
    var title = $("[data-collections-title]", output);
    var summary = $("[data-collections-summary]", output);
    var host = $("[data-collections-groups]", output);
    var problems = $("[data-collections-problems]", output);
    var clear = $("[data-collections-clear]", form);
    if (!input || !output) { return; }

    function show(message) {
      output.hidden = false;
      if (title) { title.textContent = message; }
      if (summary) { summary.textContent = ""; }
      if (host) { host.textContent = ""; }
      if (problems) { problems.textContent = ""; problems.hidden = true; }
    }

    function parse() {
      var text = (input.value || "").trim();
      if (!text) { show("Paste a source document first"); return; }
      var document_;
      try {
        document_ = JSON.parse(text);
      } catch (error) {
        show("That is not JSON");
        if (summary) {
          summary.textContent = "The parser stopped at: " + error.message +
            ". Nothing was evaluated.";
        }
        return;
      }
      if (!document_ || typeof document_ !== "object" || Array.isArray(document_)) {
        show("A source has to be a JSON object");
        return;
      }
      var issues = [];
      ["name", "identifier"].forEach(function (field) {
        if (typeof document_[field] !== "string" || !document_[field].trim()) {
          issues.push("The source has no " + field + "; the app would refuse it.");
        }
      });
      if (!Array.isArray(document_.apps)) {
        issues.push("apps must be an array; without it the source carries nothing.");
      }
      var groups = collectionGroups(document_, issues);
      var total = (document_.apps || []).length;
      output.hidden = false;
      if (title) {
        title.textContent = (document_.name || "Unnamed source") + " — " + groups.length +
          (groups.length === 1 ? " group" : " groups");
      }
      if (summary) {
        summary.textContent = total + (total === 1 ? " app" : " apps") + ", grouped by " +
          (groups.length && groups[0].declared ? "its declared collections" :
            "its categories (no collections declared)") + ".";
      }
      if (host) {
        host.textContent = "";
        groups.forEach(function (group) {
          var card = document.createElement("article");
          card.className = "card";
          var heading = document.createElement("h3");
          heading.textContent = group.name;
          card.appendChild(heading);
          var list = document.createElement("ul");
          list.className = "checks";
          group.apps.forEach(function (app) {
            var item = document.createElement("li");
            item.textContent = (app.name || app.bundleIdentifier) +
              (app.version ? " · " + app.version : "");
            list.appendChild(item);
          });
          card.appendChild(list);
          host.appendChild(card);
        });
      }
      if (problems) {
        problems.textContent = "";
        issues.forEach(function (issue) {
          var item = document.createElement("li");
          item.textContent = issue;
          problems.appendChild(item);
        });
        problems.hidden = issues.length === 0;
      }
    }

    form.addEventListener("submit", function (event) {
      event.preventDefault();
      parse();
    });
    if (clear) {
      clear.addEventListener("click", function () {
        input.value = "";
        output.hidden = true;
      });
    }
  }

  /* ----------------------------------------------------- expiry calculator */

  function wireExpiry() {
    var form = $("[data-expiry]");
    if (!form) { return; }
    var input = $("[data-expiry-date]", form);
    var tier = $("[data-expiry-tier]", form);
    var out = $("[data-expiry-out]", form);
    var lifetimes = { free: 7, paid: 365 };

    fetch("data/compatibility.json", { cache: "no-cache" })
      .then(function (response) { return response.json(); })
      .then(function (document_) {
        var profiles = document_.profiles || {};
        if (profiles.free && profiles.free.lifetime_days) {
          lifetimes.free = profiles.free.lifetime_days;
        }
        if (profiles.paid && profiles.paid.lifetime_days) {
          lifetimes.paid = profiles.paid.lifetime_days;
        }
        compute();
      })
      .catch(function () { compute(); });

    function compute() {
      if (!out) { return; }
      if (!input || !input.value) {
        out.textContent = "Choose the day the app was signed.";
        out.removeAttribute("data-kind");
        return;
      }
      var signed = new Date(input.value + "T00:00:00");
      if (isNaN(signed.getTime())) {
        out.textContent = "That date could not be read.";
        out.setAttribute("data-kind", "warn");
        return;
      }
      var days = lifetimes[(tier && tier.value) || "free"] || 7;
      var expiry = new Date(signed.getTime() + days * 86400000);
      var today = new Date();
      today.setHours(0, 0, 0, 0);
      var remaining = Math.round((expiry - today) / 86400000);
      var text = "Expires on " + expiry.toISOString().slice(0, 10) + " \u2014 ";
      if (remaining > 1) {
        text += remaining + " days left.";
        out.removeAttribute("data-kind");
      } else if (remaining === 1) {
        text += "one day left.";
        out.setAttribute("data-kind", "warn");
      } else if (remaining === 0) {
        text += "today is the last day.";
        out.setAttribute("data-kind", "warn");
      } else {
        text += "expired " + Math.abs(remaining) + " days ago.";
        out.setAttribute("data-kind", "bad");
      }
      out.textContent = text;
    }

    if (input) { input.addEventListener("change", compute); }
    if (tier) { tier.addEventListener("change", compute); }
    compute();
  }

  /* ------------------------------------------------- manifest inspector */

  function wireManifestInspector() {
    var root = $("[data-manifest-inspector]");
    if (!root) { return; }
    var input = $("[data-manifest-file]", root);
    var table = $("[data-manifest-table]", root);
    var rows = $("[data-manifest-rows]", root);
    var checks = $("[data-manifest-checks]", root);
    var empty = $("[data-manifest-empty]", root);
    if (!input) { return; }

    function addRow(name, value) {
      var row = document.createElement("tr");
      var key = document.createElement("th");
      key.scope = "row";
      key.textContent = name;
      var cell = document.createElement("td");
      cell.textContent = value === undefined || value === null || value === "" ? "\u2014" : String(value);
      row.appendChild(key);
      row.appendChild(cell);
      rows.appendChild(row);
    }

    function addCheck(ok, text) {
      var item = document.createElement("li");
      item.textContent = (ok ? "\u2713 " : "\u2717 ") + text;
      item.setAttribute("data-ok", ok ? "true" : "false");
      checks.appendChild(item);
    }

    function reset() {
      rows.textContent = "";
      checks.textContent = "";
      if (table) { table.hidden = false; }
      if (checks) { checks.hidden = false; }
      if (empty) { empty.hidden = true; }
    }

    function readJson(text) {
      var document_ = JSON.parse(text);
      reset();
      if (Array.isArray(document_.apps)) {
        addRow("Feed name", document_.name);
        addRow("Identifier", document_.identifier);
        addRow("Apps", document_.apps.length);
        var problems = 0;
        document_.apps.forEach(function (app) {
          var versions = app.versions || [];
          var latest = versions[0] || {};
          if (!app.bundleIdentifier) { problems += 1; }
          if (!latest.downloadURL || latest.downloadURL.indexOf("https://") !== 0) { problems += 1; }
          if (!latest.sha256 || !/^[0-9a-f]{64}$/i.test(latest.sha256)) { problems += 1; }
        });
        addCheck(true, "The file parses as JSON.");
        addCheck(problems === 0,
          problems === 0
            ? "Every app carries a bundle identifier, an https address and a SHA-256."
            : problems + " field(s) across the feed are missing or malformed.");
      } else {
        addRow("Bundle identifier", document_.bundleIdentifier || document_["bundle-identifier"]);
        addRow("Version", document_.version || document_["bundle-version"]);
        addRow("Title", document_.title);
        addCheck(true, "The file parses as JSON.");
      }
    }

    input.addEventListener("change", function () {
      var file = input.files && input.files[0];
      if (!file) { return; }
      var reader = new FileReader();
      reader.onload = function () {
        var text = String(reader.result || "");
        try {
          readJson(text);
          return;
        } catch (error) {
          // Not JSON: fall through to the property-list path below.
        }
        var plistStart = text.indexOf("<plist");
        var end = text.indexOf("</plist>");
        if (plistStart < 0 || end < 0) {
          if (table) { table.hidden = true; }
          if (checks) { checks.hidden = true; }
          if (empty) {
            empty.hidden = false;
            empty.textContent =
              "This file is neither JSON nor an XML property list, so this page " +
              "cannot read it. Nothing was uploaded.";
          }
          return;
        }
        var parsed = parsePlist(text.slice(plistStart, end + "</plist>".length));
        if (!parsed || typeof parsed !== "object") {
          if (empty) {
            empty.hidden = false;
            empty.textContent = "The property list could not be parsed.";
          }
          return;
        }
        reset();
        var items = parsed.items;
        var metadata = parsed.items && parsed.items[0] && parsed.items[0].metadata;
        addRow("Bundle identifier", metadata && metadata["bundle-identifier"]);
        addRow("Version", metadata && metadata["bundle-version"]);
        addRow("Title", metadata && metadata.title);
        addRow("Assets", Array.isArray(items) && items[0] && items[0].assets
          ? items[0].assets.length : 0);
        var assetURL = items && items[0] && items[0].assets && items[0].assets[0]
          ? items[0].assets[0].url : "";
        addRow("Package address", assetURL);
        addCheck(Boolean(metadata && metadata["bundle-identifier"]),
          "The manifest names a bundle identifier.");
        addCheck(Boolean(assetURL && String(assetURL).indexOf("https://") === 0),
          "The package address is https.");
      };
      reader.readAsText(file);
    });
  }

  /* -------------------------------------------------------- service worker */

  function registerWorker() {
    if (!("serviceWorker" in navigator)) { return; }
    if (window.location.protocol !== "https:" && window.location.hostname !== "localhost") { return; }
    navigator.serviceWorker.register("sw.js").catch(function () { /* offline stays optional */ });
  }



  /* --------------------------------------------- page behaviour */

  "use strict";

  var RELEASE_DATA = "data/releases.json";
  //: The live record. A release is published on GitHub before this site is rebuilt,
  //: so the page asks GitHub first and falls back to the committed record: a reader
  //: sees the new version the moment it exists, and an offline build still works.
  var RELEASE_API = "https://api.github.com/repos/iyanmahbub/KagiStore/releases/latest";
  var VERIFIED = "verified";

  /* ------------------------------------------------------------ branding */

  /* ------------------------------------------------------- accent contrast */

  // The brand colour is one hex value, but the page has two backgrounds. Painted
  // unchanged it reads on white and sinks into black: #4a5cf2 on the dark surface
  // is 2.7:1, and white text on the dark theme's light accent is worse. So the
  // same brand colour is tuned per theme — darkened until it reads on white,
  // lightened until it reads on black — and the text that sits on it follows.
  var ACCENT_TARGET = 4.5;
  var BRAND_ACCENT = "#4a5cf2";
  var SURFACE = { light: "#ffffff", dark: "#080a12" };
  var INK = { light: "#ffffff", dark: "#0a0c16" };

  function channels(hex) {
    var value = String(hex || "").trim().replace(/^#/, "");
    if (value.length === 3) {
      value = value.charAt(0) + value.charAt(0) + value.charAt(1) +
        value.charAt(1) + value.charAt(2) + value.charAt(2);
    }
    if (!/^[0-9a-fA-F]{6}$/.test(value)) { return null; }
    return [0, 2, 4].map(function (i) { return parseInt(value.slice(i, i + 2), 16); });
  }

  function hexOf(triple) {
    return "#" + triple.map(function (channel) {
      var value = Math.max(0, Math.min(255, Math.round(channel)));
      return (value < 16 ? "0" : "") + value.toString(16);
    }).join("");
  }

  function luminance(hex) {
    var triple = channels(hex);
    if (!triple) { return null; }
    var parts = triple.map(function (channel) {
      var value = channel / 255;
      return value <= 0.03928 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4);
    });
    return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2];
  }

  function contrast(one, other) {
    var a = luminance(one);
    var b = luminance(other);
    if (a === null || b === null) { return 0; }
    return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
  }

  function shift(hex, towards, amount) {
    var base = channels(hex);
    var step = channels(towards);
    if (!base || !step) { return hex; }
    return hexOf(base.map(function (channel, index) {
      return channel + (step[index] - channel) * amount;
    }));
  }

  function readable(hex, background, towards) {
    var step = channels(towards);
    var base = channels(hex) || channels(BRAND_ACCENT);
    for (var amount = 0; amount <= 1; amount += 0.05) {
      var mixed = hexOf(base.map(function (channel, index) {
        return channel + (step[index] - channel) * amount;
      }));
      if (contrast(mixed, background) >= ACCENT_TARGET) { return mixed; }
    }
    return hexOf(step);
  }

  function paintAccent(hex) {
    var root = document.documentElement;
    var brand = channels(hex) ? hexOf(channels(hex)) : BRAND_ACCENT;
    var theme = root.getAttribute("data-theme") === "dark" ? "dark" : "light";
    var surface = SURFACE[theme];
    // Light theme: keep the brand colour, darkening only if it is too pale.
    // Dark theme: lighten it, because the surface it has to sit on is black.
    var towards = theme === "dark" ? "#ffffff" : "#000000";
    var accent = readable(brand, surface, towards);
    // The "strong" tone is the same hue pushed further along the same direction,
    // so a link and a button edge read as one family and both stay legible.
    var strong = readable(shift(accent, towards, 0.18), surface, towards);
    root.style.setProperty("--accent", accent);
    root.style.setProperty("--accent-strong", strong);
    root.style.setProperty("--on-accent", readable(INK[theme], accent,
      INK[theme] === "#ffffff" ? "#ffffff" : "#000000"));
    root.dataset.accent = accent;
  }

  function watchAccent() {
    window.addEventListener("kagistore:theme", function () {
      paintAccent(window.__kagiBrandAccent || BRAND_ACCENT);
    });
  }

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
    window.__kagiBrandAccent = branding.accentColorHex || BRAND_ACCENT;
    paintAccent(window.__kagiBrandAccent);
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
    // Escape closes the menu and puts focus back on the control that opened it,
    // which is where a keyboard user expects to be.
    document.addEventListener("keydown", function (event) {
      if (event.key !== "Escape" || !nav.classList.contains("is-open")) { return; }
      nav.classList.remove("is-open");
      toggle.setAttribute("aria-expanded", "false");
      toggle.focus();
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

  // The hero carries the same release state as the card: one badge, filled from
  // the record, so a visitor sees which build this site is describing before
  // they scroll.
  function fillHeroBadge(release) {
    // The bar and the hero both name the build this site describes; one record
    // feeds both, so they cannot disagree.
    var navChip = document.querySelector("[data-nav-release]");
    var navSlot = document.querySelector("[data-nav-version]");
    if (navChip) {
      navChip.textContent = release
        ? "v" + text(release.version, "?") + " (" + text(release.build, "?") + ")"
        : "Sources only";
    }
    if (navSlot) { navSlot.hidden = false; }
    var chip = document.querySelector("[data-hero-release]");
    var state = document.querySelector("[data-hero-release-state]");
    if (!chip && !state) { return; }
    if (chip) {
      chip.textContent = release
        ? "Version " + text(release.version, "unknown") + " · build " + text(release.build, "?")
        : "Version pending";
    }
    if (state) {
      state.textContent = stateLabel(release);
      state.setAttribute("data-verified", isVerified(release) ? "true" : "false");
    }
  }

  function fillReleaseCard(release) {
    fillHeroBadge(release);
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

  /* ------------------------------------------------------- live release feed */

  // GitHub answers with a release object; the page renders one record shape, so the
  // translation happens once, here. An asset is "verified" only when GitHub itself
  // reports a sha256 digest for it — the same rule the committed record applies.
  function releaseFromGitHub(payload) {
    if (!payload || typeof payload.tag_name !== "string") { return null; }
    var assets = Array.isArray(payload.assets) ? payload.assets : [];
    var artifacts = assets.map(function (asset) {
      var digest = typeof asset.digest === "string" ? asset.digest : "";
      var sha256 = /^sha256:([0-9a-f]{64})$/i.test(digest) ? digest.split(":")[1].toLowerCase() : "";
      var name = text(asset.name, "artifact");
      var kind = /\.ipa$/i.test(name) ? "ipa"
        : /\.plist$/i.test(name) ? "manifest"
        : /\.(tipa|zip)$/i.test(name) ? "archive" : "other";
      return {
        name: name,
        kind: kind,
        url: typeof asset.browser_download_url === "string" ? asset.browser_download_url : "",
        sha256: sha256,
        verified: sha256.length === 64,
        size: typeof asset.size === "number" ? asset.size : 0
      };
    });
    var summary = typeof payload.body === "string" ? payload.body.split("\n")[0].trim() : "";
    return {
      version: payload.tag_name.replace(/^v/i, ""),
      build: String(payload.id || payload.target_commitish || ""),
      status: artifacts.length && artifacts.every(function (item) { return item.verified; })
        ? VERIFIED : "published",
      publishedAt: typeof payload.published_at === "string" ? payload.published_at : "",
      summary: summary || "Published on GitHub.",
      source: "api.github.com",
      artifacts: artifacts
    };
  }

  function hydrateReleaseChips(release) {
    fillHeroBadge(release);
    fillReleaseCard(release);
    var chip = document.querySelector("[data-nav-release]");
    if (chip && release) {
      chip.setAttribute("title", "Latest published release, read from GitHub");
    }
  }

  function hydrateDownloadLinks(data) {
    var found = verifiedIpa(data);
    // The hero's primary download button and its status line. Before a release
    // exists they stay useful: the button goes to the download page, and the line
    // says what is published rather than promising a file.
    var heroButton = document.querySelector("[data-download-ipa]");
    if (heroButton && found) {
      heroButton.href = found.artifact.url;
      heroButton.setAttribute("title", found.artifact.name + " · sha256 " + found.artifact.sha256);
    }
    var status = document.querySelector("[data-release-status]");
    if (status) {
      status.textContent = found
        ? "Version " + text(found.release.version, "unknown") + " is published, with a SHA-256 digest for every asset."
        : "No verified package is published yet. The download page states what exists; it does not offer a file that is not there.";
    }
    document.querySelectorAll("[data-release-download]").forEach(function (link) {
      if (found) {
        link.href = found.artifact.url;
        link.classList.remove("is-disabled");
        link.removeAttribute("aria-disabled");
        link.setAttribute("data-live", "true");
        var label = link.querySelector("[data-release-download-label]");
        if (label) { label.textContent = "Download " + text(found.artifact.name, "the package"); }
      }
    });
    var digest = document.querySelector("[data-release-digest]");
    if (digest) {
      if (found) {
        digest.hidden = false;
        digest.textContent = "sha256 " + found.artifact.sha256 + " · version " +
          text(found.release.version, "unknown") + " · source " +
          text(found.release.source, "the committed record");
      } else {
        digest.hidden = true;
      }
    }
    var ota = document.querySelector("[data-release-ota]");
    if (ota) {
      var manifest = null;
      var releases = (data && Array.isArray(data.releases)) ? data.releases : [];
      releases.forEach(function (release) {
        (Array.isArray(release.artifacts) ? release.artifacts : []).forEach(function (artifact) {
          if (!manifest && artifact && artifact.kind === "manifest" &&
              typeof artifact.url === "string" && /^https:\/\//.test(artifact.url)) {
            manifest = artifact.url;
          }
        });
      });
      if (manifest) {
        ota.hidden = false;
        ota.href = "itms-services://?action=download-manifest&url=" + encodeURIComponent(manifest);
        var note = document.querySelector("[data-release-ota-note]");
        if (note) { note.textContent = "Installs over HTTPS from the release manifest. Trust the certificate afterwards."; }
      } else {
        ota.hidden = true;
      }
    }
  }

  function loadReleases() {
    if (!document.querySelector("[data-release-list]") &&
        !document.querySelector("[data-release-card]") &&
        !document.querySelector("[data-release-gated-download]")) {
      return;
    }
    var local = function () {
      return fetch(RELEASE_DATA, { cache: "no-cache" })
        .then(function (response) {
          if (!response.ok) { throw new Error("metadata unavailable"); }
          return response.json();
        });
    };
    var live = function () {
      return fetch(RELEASE_API, { cache: "no-cache", headers: { Accept: "application/vnd.github+json" } })
        .then(function (response) {
          if (!response.ok) { throw new Error("no published release"); }
          return response.json();
        })
        .then(function (payload) {
          var release = releaseFromGitHub(payload);
          if (!release) { throw new Error("unexpected release shape"); }
          return { releases: [release] };
        });
    };
    live()
      .catch(local)
      .then(function (data) {
        var releases = (data && Array.isArray(data.releases)) ? data.releases : [];
        hydrateReleaseChips(releases.length ? releases[0] : null);
        hydrateDownloadLinks(data);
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
      stage: card.getAttribute("data-method-stage") || "first",
      ios: card.getAttribute("data-method-ios") || "",
      computer: (card.getAttribute("data-method-computer") || "").split(/\s+/).filter(Boolean),
      pairing: card.getAttribute("data-method-pairing") || "none",
      account: card.getAttribute("data-method-account") || "none",
      accountEligibility: card.getAttribute("data-method-account-eligibility") || "none",
      existingSignerApp: card.getAttribute("data-method-existing-signer") === "true",
      developerMode: card.getAttribute("data-method-developer-mode") === "true",
      packageAvailable: card.getAttribute("data-method-package-available") === "true",
      name: (card.querySelector("h3") || {}).textContent || "This method"
    };
  }

  function whyItDoesNotFit(facts, answers) {
    if (facts.stage !== answers.stage) {
      return facts.stage === "subsequent"
        ? "only applies after KagiStore is installed"
        : "only applies to the first installation";
    }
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
    if (facts.pairing === "lockdown" && answers.pairing !== "lockdown") {
      return "needs a pairing file imported first";
    }
    if (facts.pairing === "authenticated") {
      return "needs an authenticated device session, which this build does not have";
    }
    if (facts.accountEligibility === "paid-membership" &&
        answers.account !== "required") {
      return "needs a paid Apple Developer membership";
    }
    if (facts.accountEligibility === "apple-id" && answers.appleId !== "yes") {
      return "needs an Apple ID added to Xcode";
    }
    if (facts.existingSignerApp && answers.signerApp !== "yes") {
      return "needs a signing app already installed and configured on this device";
    }
    if (facts.developerMode && answers.devMode !== "on") {
      return "needs Developer Mode turned on";
    }
    if (facts.packageAvailable && answers.packageAvailable !== "yes") {
      return "needs a trusted KagiStore IPA file ready to open";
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
      stage: host.querySelector("[data-selector-stage]"),
      ios: host.querySelector("[data-selector-ios]"),
      computer: host.querySelector("[data-selector-computer]"),
      pairing: host.querySelector("[data-selector-pairing]"),
      account: host.querySelector("[data-selector-account]"),
      appleId: host.querySelector("[data-selector-apple-id]"),
      signerApp: host.querySelector("[data-selector-signer-app]"),
      devMode: host.querySelector("[data-selector-dev-mode]"),
      packageAvailable: host.querySelector("[data-selector-package-available]")
    };

    function apply() {
      var answers = {
        stage: fields.stage ? fields.stage.value : "first",
        ios: fields.ios ? fields.ios.value : "17",
        computer: fields.computer ? fields.computer.value : "none",
        pairing: fields.pairing ? fields.pairing.value : "none",
        account: fields.account ? fields.account.value : "none",
        appleId: fields.appleId ? fields.appleId.value : "unknown",
        signerApp: fields.signerApp ? fields.signerApp.value : "no",
        devMode: fields.devMode ? fields.devMode.value : "unknown",
        packageAvailable: fields.packageAvailable ? fields.packageAvailable.value : "no"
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



  /* --------------------------------------------------------------- boot */

  // One list, in the order a page needs it: the chrome first, then the release
  // record, then the tools that read the page they are on.
  function boot() {
    wireCopy();
    wireTheme();
    wireLanguage();
    wireReveal();
    wireAbsolutePaths();
    wireHeroQR();
    wireAddSource();
    wireOTACards();
    wireStage();
    wireIOSBands();
    wireIOSAdvice();
    wirePhoneStage();
    wireErrorDecoder();
    wireSlotCalculator();
    wireWizard();
    wireCatalogue();
    wireCollections();
    wireHealth();
    wireSearch();
    wireExpiry();
    wireManifestInspector();
    wireProfileInspector();
    wireManifestForm();
    wireDNSForm();
    wireVerifier();
    wireLinkBuilder();
    wireOpenForwarder();
    wireQuickLink();
    wireStatus();
    wireIncludes();
    registerWorker();
    wireNav();
    wireMethodSelector();
    watchAccent();
    loadBranding();
    loadReleases();
  }

  ready(boot);
})();
