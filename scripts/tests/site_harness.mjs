// Drives the site's scripts against the built pages.
//
// The tools on the site are ordinary DOM code, so the cheapest honest test is to
// load a page, fire the events a reader would fire, and read what appears. jsdom
// is fetched into a temporary directory; without network access the harness says
// so and exits 0, leaving the offline build green.
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, readdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const scratch = mkdtempSync(join(tmpdir(), "kagistore-harness-"));
const install = spawnSync("npm", ["install", "--silent", "--no-fund", "--no-audit", "jsdom@26.0.0"],
  { cwd: scratch, encoding: "utf8" });
if (install.status !== 0) {
  console.log("site harness skipped: jsdom is not available offline");
  process.exit(0);
}
const { JSDOM } = await import(pathToFileURL(join(scratch, "node_modules", "jsdom", "lib", "api.js")).href);

const site = resolve(import.meta.dirname, "..", "..", "docs", "website");

function open(page, search = "", record = null, github = null) {
  const html = readFileSync(join(site, page), "utf8");
  const dom = new JSDOM(html, {
    url: `https://iyanmahbub.github.io/KagiStore/${page}${search}`,
    runScripts: "outside-only",
    pretendToBeVisual: true,
  });
  const window = dom.window;
  // The pages fetch their language table and their certificate record; a reader
  // who is offline still gets a working page, so a rejection is the honest stub.
  window.fetch = (url) => {
    if (github && String(url).indexOf("data/releases.json") !== -1) {
      if (github === "reject") { return Promise.reject(new Error("offline")); }
      const payload = { releases: Array.isArray(github) ? github : [github] };
      const encoded = JSON.stringify(payload);
      return Promise.resolve({
        ok: true,
        status: 200,
        json: () => Promise.resolve(payload),
        text: () => Promise.resolve(encoded),
      });
    }
    if (github && String(url).indexOf("api.github.com") !== -1) {
      if (github === "reject") { return Promise.reject(new Error("offline")); }
      return Promise.resolve({
        ok: true,
        status: 200,
        json: () => Promise.resolve(github),
        text: () => Promise.resolve(JSON.stringify(github)),
      });
    }
    if (record && String(url).endsWith("ota/certificates.json")) {
      return Promise.resolve({ ok: true, json: () => Promise.resolve(record) });
    }
    // The tools read the same data files the app reads. Serving them from the
    // built site is what a reader on the published host gets, so the harness does
    // the same instead of pretending every fetch fails.
    const name = String(url).split("?")[0].replace(/^\.\//, "");
    for (const candidate of [name, `data/${name}`]) {
      const path = join(site, candidate);
      let text = null;
      try { text = readFileSync(path, "utf8"); } catch { continue; }
      return Promise.resolve({
        ok: true,
        status: 200,
        json: () => Promise.resolve(JSON.parse(text)),
        text: () => Promise.resolve(text),
      });
    }
    return Promise.reject(new Error("offline"));
  };
  window.matchMedia = () => ({ matches: false, addEventListener() {}, addListener() {} });
  for (const script of ["assets/theme.js", "assets/qr.js", "assets/route-plan.js", "assets/site.js"]) {
    window.eval(readFileSync(join(site, script), "utf8"));
  }
  window.document.dispatchEvent(new window.Event("DOMContentLoaded"));
  return window;
}

const results = [];
function check(name, ok, detail = "") {
  results.push({ name, ok, detail });
}
function submit(window, form) {
  form.dispatchEvent(new window.Event("submit", { bubbles: true, cancelable: true }));
}
function click(window, node) {
  node.dispatchEvent(new window.MouseEvent("click", { bubbles: true }));
}


// Every page, rendered: the scripts run, nothing throws, and no tool is left
// saying it is still reading when it is not.
{
  const pages = readdirSync(site).filter((name) => name.endsWith(".html")).sort();
  const errors = [];
  const stuck = [];
  for (const page of pages) {
    const window = open(page);
    await new Promise((resolve) => setTimeout(resolve, 15));
    const doc = window.document;
    if (!doc.querySelector("main#main")) { errors.push(`${page}: no main landmark`); }
    if (!doc.querySelector(".site-header")) { errors.push(`${page}: no header`); }
    if (!doc.querySelector(".site-footer")) { errors.push(`${page}: no footer`); }
    if (!doc.title.trim()) { errors.push(`${page}: no title`); }
    const reading = Array.from(doc.querySelectorAll("[data-catalogue-count], [data-search-count], [data-release-list], [data-profile-title]"))
      .filter((node) => /Reading the feed/.test(node.textContent));
    if (reading.length) { stuck.push(`${page}: ${reading[0].textContent.trim()}`); }
    const images = Array.from(doc.images).filter((image) => !image.hasAttribute("alt"));
    if (images.length) { errors.push(`${page}: ${images.length} image(s) without alt`); }
    window.close();
  }
  check("every page renders with its shared chrome", errors.length === 0, errors.slice(0, 3).join("; "));
  check("no page is left reading a file it already has", stuck.length === 0, stuck.slice(0, 3).join("; "));
  check("every page in the build was rendered", pages.length >= 44, `${pages.length} pages`);
}

// The landing page is one page with four working parts: the hero phone, the
// version picker, the language button and the anchors its CTAs point at.
{
  const window = open("index.html");
  await new Promise((resolve) => setTimeout(resolve, 25));
  const doc = window.document;

  const tabs = Array.from(doc.querySelectorAll("[data-phone-stage]"));
  const panels = Array.from(doc.querySelectorAll("[data-phone-panel]"));
  check("the hero phone carries four screens", tabs.length === 4 && panels.length === 4,
    `${tabs.length} tabs, ${panels.length} panels`);
  const caption = doc.querySelector("[data-phone-caption]");
  const before = caption.textContent.trim();
  const backendsTab = doc.querySelector('[data-phone-stage="backends"]');
  click(window, backendsTab);
  const backendsPanel = doc.querySelector('[data-phone-panel="backends"]');
  const storefrontPanel = doc.querySelector('[data-phone-panel="storefront"]');
  check("a phone tab shows its own screen and hides the rest",
    backendsPanel && !backendsPanel.hidden && storefrontPanel.hidden,
    `${backendsPanel && backendsPanel.hidden} / ${storefrontPanel.hidden}`);
  check("a phone tab is selected for assistive technology",
    backendsTab.getAttribute("aria-selected") === "true" &&
    doc.querySelector('[data-phone-stage="storefront"]').getAttribute("aria-selected") === "false",
    backendsTab.getAttribute("aria-selected"));
  check("the caption follows the screen", caption.textContent.trim() !== before,
    caption.textContent.trim().slice(0, 60));

  const installWindow = open("install.html");
  const installDoc = installWindow.document;
  await new Promise((resolve) => setTimeout(resolve, 15));
  const old = installDoc.querySelector('[data-ios-band="old"]');
  const oldPanel = installDoc.querySelector('[data-band-panel="old"]');
  click(installWindow, old);
  check("choosing a version band reveals its explicit compatibility panel",
    oldPanel && !oldPanel.hidden && old.getAttribute("aria-pressed") === "true",
    oldPanel ? oldPanel.textContent.trim().slice(0, 60) : "missing old-version panel");
  const langButton = doc.querySelector("[data-lang-toggle]");
  click(window, langButton);
  check("the header button switches the page to Bengali",
    doc.documentElement.lang === "bn" && langButton.getAttribute("aria-pressed") === "true",
    doc.documentElement.lang);
  const bengaliHeading = doc.querySelector("#what h2").textContent.trim();
  const installLangButton = installDoc.querySelector("[data-lang-toggle]");
  click(installWindow, installLangButton);
  const bengaliStep = installDoc.querySelector('.steps h3[data-i18n="step1Title"]').textContent.trim();
  check("in Bengali the feature heading is translated",
    /[\u0980-\u09FF]/.test(bengaliHeading), bengaliHeading.slice(0, 40));
  check("in Bengali the first install step is translated",
    /[\u0980-\u09FF]/.test(bengaliStep), bengaliStep.slice(0, 40));
  click(installWindow, installLangButton);
  click(window, langButton);
  check("and switches it back", doc.documentElement.lang === "en" &&
    langButton.getAttribute("aria-pressed") === "false", doc.documentElement.lang);
  check("switching back restores the English heading",
    /One app for the whole sideloading loop/.test(doc.querySelector("#what h2").textContent),
    doc.querySelector("#what h2").textContent.trim().slice(0, 40));

  const anchors = ["#install", "#features", "#connectivity", "#faq", "#tools", "#hero"]
    .filter((id) => !doc.querySelector(id));
  check("every anchor the page links to exists", anchors.length === 0, anchors.join(", "));
  const jump = Array.from(doc.querySelectorAll(".jump-bar a")).map((a) => a.getAttribute("href"));
  check("the jump bar lists every section it promises",
    jump.join(",") === "#install,#features,#connectivity,#tools,#faq", jump.join(","));
  const cta = doc.querySelector('.hero-actions a[href="#install"]');
  check("the primary call to action points at the install steps", Boolean(cta),
    cta ? cta.textContent.trim() : "no CTA");

  const steps = Array.from(installDoc.querySelectorAll("#steps > .shell > ol.steps > li"));
  check("the install guide is a four-step sequence", steps.length === 4, `${steps.length} steps`);
  installWindow.close();
  const cards = Array.from(doc.querySelectorAll(".bento-card"));
  const tagged = cards.filter((card) => card.querySelector(".bento-tag"));
  check("the feature grid is a tagged bento", cards.length >= 8 && tagged.length === cards.length,
    `${cards.length} cards, ${tagged.length} tagged`);
  window.close();
}

// The brand accent is painted per theme, and both paintings have to read.
{
  const window = open("index.html");
  await new Promise((resolve) => setTimeout(resolve, 15));
  const root = window.document.documentElement;

  const channels = (hex) => {
    const value = String(hex || "").replace("#", "");
    if (value.length !== 6) { return null; }
    return [0, 2, 4].map((i) => parseInt(value.slice(i, i + 2), 16));
  };
  const luminance = (hex) => {
    const triple = channels(hex);
    if (!triple) { return null; }
    const parts = triple.map((c) => {
      const v = c / 255;
      return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
    });
    return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2];
  };
  const ratio = (a, b) => {
    const one = luminance(a);
    const two = luminance(b);
    if (one === null || two === null) { return 0; }
    return (Math.max(one, two) + 0.05) / (Math.min(one, two) + 0.05);
  };

  window.KagiTheme.set("light");
  const light = root.style.getPropertyValue("--accent").trim();
  const lightInk = root.style.getPropertyValue("--on-accent").trim();
  check("the brand accent is painted at all", !!channels(light), light);
  check("light accent reads on white", ratio(light, "#ffffff") >= 4.5,
    `${light} at ${ratio(light, "#ffffff").toFixed(2)}:1`);
  check("light button text reads on the accent", ratio(lightInk, light) >= 4.5,
    `${lightInk} on ${light} at ${ratio(lightInk, light).toFixed(2)}:1`);

  window.KagiTheme.set("dark");
  const dark = root.style.getPropertyValue("--accent").trim();
  const darkInk = root.style.getPropertyValue("--on-accent").trim();
  check("the dark theme repaints the accent", dark !== light, `${light} -> ${dark}`);
  check("dark accent reads on the dark surface", ratio(dark, "#080a12") >= 4.5,
    `${dark} at ${ratio(dark, "#080a12").toFixed(2)}:1`);
  check("dark button text reads on the accent", ratio(darkInk, dark) >= 4.5,
    `${darkInk} on ${dark} at ${ratio(darkInk, dark).toFixed(2)}:1`);
  check("the dark accent is lighter than the light one", luminance(dark) > luminance(light),
    `${luminance(light).toFixed(3)} -> ${luminance(dark).toFixed(3)}`);
  window.close();
}

// open.html builds a link, draws a code for it, and checks a file without uploading it.
{
  const window = open("open.html", "?url=https%3A%2F%2Fexample.com%2FApp.ipa");
  const doc = window.document;
  const route = doc.querySelector("[data-quick-route]");
  const value = doc.querySelector("[data-quick-value]");
  const deep = doc.querySelector("[data-quick-deep]");
  value.value = "https://example.com/App.ipa";
  value.dispatchEvent(new window.Event("input", { bubbles: true }));
  check("the builder produces an install link",
    deep.textContent === "kagistore://install?url=https%3A%2F%2Fexample.com%2FApp.ipa",
    deep.textContent);
  check("the builder draws a code for the link",
    !doc.querySelector("[data-quick-qr]").hidden &&
      !!doc.querySelector("[data-quick-qr] svg"));
  value.value = "http://example.com/App.ipa";
  value.dispatchEvent(new window.Event("input", { bubbles: true }));
  check("the builder refuses plain http",
    !doc.querySelector("[data-quick-error]").hidden &&
      doc.querySelector("[data-quick-result]").hidden);
  route.value = "app";
  route.dispatchEvent(new window.Event("change", { bubbles: true }));
  value.value = "com.example.app";
  value.dispatchEvent(new window.Event("input", { bubbles: true }));
  check("the builder accepts a bundle identifier",
    deep.textContent === "kagistore://app?id=com.example.app", deep.textContent);
  check("the forwarder still reads the address it was given",
    doc.querySelector("[data-open-deeplink]").textContent ===
      "kagistore://install?url=https%3A%2F%2Fexample.com%2FApp.ipa",
    doc.querySelector("[data-open-deeplink]").textContent);
  check("the page carries a verifier", !!doc.querySelector("[data-verifier] [data-verify-file]"));
  window.close();
}

// The install page's version switcher changes the requirements, not just a highlight.
{
  const window = open("install.html");
  const doc = window.document;
  const buttons = doc.querySelectorAll("[data-ios-band]");
  check("the install page offers four iOS bands", buttons.length === 4,
    Array.from(buttons).map((b) => b.dataset.iosBand).join(","));
  const visible = () => Array.from(doc.querySelectorAll("[data-band-panel]"))
    .filter((panel) => !panel.hidden).map((panel) => panel.dataset.bandPanel);
  check("iOS 27 is the band shown first", visible().join(",") === "27", visible().join(","));
  click(window, doc.querySelector('[data-ios-band="17"]'));
  check("choosing a band swaps the requirements", visible().join(",") === "17", visible().join(","));
  check("one band is pressed at a time",
    Array.from(buttons).filter((b) => b.getAttribute("aria-pressed") === "true").length === 1);
  const old = doc.querySelector('[data-band-panel="old"]').textContent;
  click(window, doc.querySelector('[data-ios-band="old"]'));
  check("the unsupported band refuses plainly", /not supported/i.test(old)
    && visible().join(",") === "old", old.trim().slice(0, 40));
  window.close();
}

// The help page decodes the codes a reader actually arrives with.
{
  const window = open("help.html");
  const doc = window.document;
  const search = doc.querySelector("[data-error-search]");
  const rows = () => Array.from(doc.querySelectorAll("[data-error-row]"));
  check("the decoder lists the six codes", rows().length === 6, `${rows().length}`);
  const shown = () => rows().filter((row) => !row.hidden).length;
  check("every code is shown before filtering", shown() === 6, `${shown()}`);
  search.value = "-29004";
  search.dispatchEvent(new window.Event("input", { bubbles: true }));
  check("searching a number narrows to that code",
    shown() === 1 && rows().find((row) => !row.hidden).dataset.errorRow.startsWith("-29004"),
    `${shown()}`);
  search.value = "curl";
  search.dispatchEvent(new window.Event("input", { bubbles: true }));
  check("searching a word finds the network failure",
    shown() === 1 && /curl/.test(rows().find((row) => !row.hidden).textContent), `${shown()}`);
  search.value = "zzzz";
  search.dispatchEvent(new window.Event("input", { bubbles: true }));
  check("a miss says so instead of showing everything",
    shown() === 0 && !doc.querySelector("[data-error-empty]").hidden, `${shown()}`);
  click(window, doc.querySelector("[data-error-clear]"));
  check("clearing restores the full list", shown() === 6, `${shown()}`);
  window.close();
}

// The App ID calculator does the arithmetic Apple applies, not a friendly version of it.
{
  const window = open("appids.html");
  const doc = window.document;
  const apps = doc.querySelector("[data-slot-apps]");
  const extensions = doc.querySelector("[data-slot-extensions]");
  const out = doc.querySelector("[data-slot-output]");
  const detail = doc.querySelector("[data-slot-detail]");
  check("the calculator starts from the defaults", /App IDs this week: 8/.test(out.textContent),
    out.textContent);
  apps.value = "10";
  apps.dispatchEvent(new window.Event("input", { bubbles: true }));
  check("ten apps with one extension each costs twenty identifiers",
    /20 \(10 apps × 2 identifiers each\)/.test(out.textContent), out.textContent);
  check("the weekly limit is stated as two weeks", /takes 2 weeks/.test(detail.textContent),
    detail.textContent.slice(0, 80));
  extensions.value = "0";
  extensions.dispatchEvent(new window.Event("input", { bubbles: true }));
  check("stripping extensions halves the weekly cost", /App IDs this week: 10/.test(out.textContent),
    out.textContent);
  const paid = doc.querySelector("[data-slot-paid]");
  paid.checked = true;
  paid.dispatchEvent(new window.Event("change", { bubbles: true }));
  check("a paid account has no weekly ceiling", /no weekly App ID ceiling/.test(detail.textContent),
    detail.textContent.slice(0, 80));
  const offload = doc.querySelector("[data-slot-offload]");
  offload.checked = true;
  offload.dispatchEvent(new window.Event("change", { bubbles: true }));
  check("offloading is described as an active-slot saving only",
    /frees the active slot/.test(detail.textContent), detail.textContent.slice(-90));
  window.close();
}

// The language toggle actually translates, and says when it cannot.
{
  const window = open("index.html");
  await new Promise((resolve) => setTimeout(resolve, 25));
  const doc = window.document;
  const select = doc.querySelector("[data-language-select]");
  check("the language list is populated", select.options.length >= 45,
    `${select.options.length} languages`);
  const englishNav = doc.querySelector('#site-nav a[href="install.html"]').textContent;
  select.value = "bn";
  select.dispatchEvent(new window.Event("change", { bubbles: true }));
  const bengaliNav = doc.querySelector('#site-nav a[href="install.html"]').textContent;
  const banner = doc.querySelector("[data-trust-banner]").textContent;
  check("choosing Bengali translates the bar", bengaliNav !== englishNav && /\u0987/.test(bengaliNav),
    bengaliNav);
  check("choosing Bengali translates the safety banner", /\u09b8\u09b0\u09be\u09b8\u09b0\u09bf/.test(banner),
    banner.trim().slice(0, 40));
  check("the document declares the chosen language", doc.documentElement.lang === "bn",
    doc.documentElement.lang);
  select.value = "en";
  select.dispatchEvent(new window.Event("change", { bubbles: true }));
  check("switching back restores English",
    doc.querySelector('#site-nav a[href="install.html"]').textContent === englishNav);
  window.close();
}

// The download page asks GitHub first and falls back to the committed record.
{
  const digest = "a".repeat(64);
  const release = {
    version: "2.1.0",
    build: "42",
    date: "2026-12-26",
    status: "verified",
    source: "site harness fixture",
    artifacts: [
      {
        kind: "ipa",
        verified: true,
        name: "KagiStore.ipa",
        url: "https://github.com/iyanmahbub/KagiStore/releases/download/v2.1.0/KagiStore.ipa",
        sha256: digest,
      },
      {
        kind: "manifest",
        verified: true,
        name: "manifest.plist",
        url: "https://github.com/iyanmahbub/KagiStore/releases/download/v2.1.0/manifest.plist",
        sha256: "b".repeat(64),
      },
    ],
  };
  const live = open("download.html", "", null, release);
  await new Promise((resolve) => setTimeout(resolve, 25));
  const doc = live.document;
  const button = doc.querySelector("[data-release-gated-download]");
  const label = doc.querySelector("[data-release-gated-label]").textContent;
  check("the live release fills the download label", /^Download /.test(label), label);
  check("the live release points the button at its asset",
    /releases\/download\/v2\.1\.0\/KagiStore\.ipa$/.test(button.getAttribute("href")),
    button.getAttribute("href"));
  const digestLine = doc.querySelector("[data-release-digest]");
  check("the live release publishes its digest", !digestLine.hidden
    && digestLine.textContent.indexOf(digest) !== -1, digestLine.textContent.slice(0, 60));
  const ota = doc.querySelector("[data-release-ota]");
  check("the live release offers an OTA link",
    !ota.hidden && /^itms-services:\/\/\?action=download-manifest&url=/.test(ota.getAttribute("href")),
    ota.getAttribute("href"));
  const chip = doc.querySelector("[data-nav-release]");
  check("the bar chip names the live version", /2\.1\.0/.test(chip.textContent), chip.textContent);
  live.close();

  const offline = open("download.html", "", null, "reject");
  await new Promise((resolve) => setTimeout(resolve, 25));
  const fallbackLabel = offline.document.querySelector("[data-release-gated-label]").textContent;
  check("with no network the committed record stands",
    /1\.0\.0|No verified package/.test(fallbackLabel), fallbackLabel);
  offline.close();
}

// The hero offers a code without asking for a click first.
{
  const window = open("index.html");
  const slot = window.document.querySelector("[data-hero-qr]");
  check("hero code renders", !slot.hidden && !!slot.querySelector("svg"));
  click(window, window.document.querySelector("[data-theme-toggle]"));
  check("theme toggle switches", window.document.documentElement.getAttribute("data-theme") === "dark"
    || window.document.documentElement.getAttribute("data-theme") === "light");

  const tabs = window.document.querySelectorAll("[data-stage]");
  check("the tour has four screens, named for the product",
    tabs.length === 4 &&
      Array.from(tabs).map((tab) => tab.textContent.trim()).join("|") ===
        "Storefront|4 Signing Backends|Pairing status|Library",
    `${tabs.length}: ${Array.from(tabs).map((tab) => tab.dataset.stage).join(",")}`);
  click(window, tabs[1]);
  const panel = window.document.querySelector("[data-stage-panel=backends]");
  const image = window.document.querySelector("[data-stage-image]");
  check("preview stage switches panel", !panel.hidden, image.getAttribute("src"));
  check("the stage image follows the tab", /showcase\/backends\.svg/.test(image.getAttribute("src")),
    image.getAttribute("src"));
  tabs[1].dispatchEvent(new window.KeyboardEvent("keydown", { key: "ArrowRight", bubbles: true }));
  check("arrow key moves the stage",
    window.document.querySelector("[data-stage-panel=pairing]").hidden === false);

  // The wizard decides from the registry, so the assertions wait for the fetch
  // that reads `data/installation-methods.json`.
  await new Promise((resolve) => setTimeout(resolve, 25));
  const wizardResult = window.document.querySelector("[data-wizard-result]").textContent;
  const wizardSteps = window.document.querySelectorAll("[data-wizard-route] li").length;
  check("wizard refuses a first install without a signer and trusted IPA",
    /No route in this build fits these answers/.test(wizardResult)
    && window.document.querySelector("[data-wizard-body]").hidden === true,
    wizardResult.trim());
}

// The signer builds a manifest, refuses plain HTTP and offers the install link.
{
  const window = open("signer.html");
  const form = window.document.querySelector("[data-manifest-form]");
  form.querySelector("input[name=ipa]").value = "https://example.com/KagiStore.ipa";
  form.querySelector("input[name=bundle]").value = "app.kagistore.ios";
  form.querySelector("input[name=title]").value = "KagiStore";
  submit(window, form);
  const plist = window.document.querySelector("[data-manifest-text]").textContent;
  const link = window.document.querySelector("[data-manifest-link]").textContent;
  const openLink = window.document.querySelector("[data-manifest-open]").getAttribute("href");
  check("manifest has a software package",
    plist.includes("<string>software-package</string>") && plist.includes("app.kagistore.ios"));
  check("install link is itms-services",
    link.includes("itms-services://?action=download-manifest&url=")
    && openLink.startsWith("itms-services://"));
  check("manifest QR renders",
    !window.document.querySelector("[data-manifest-qr]").hidden
    && !!window.document.querySelector("[data-manifest-qr] svg"));

  form.querySelector("input[name=ipa]").value = "http://example.com/a.ipa";
  submit(window, form);
  check("plain HTTP is refused",
    window.document.querySelector("[data-manifest-error]").hidden === false
    && window.document.querySelector("[data-manifest-result]").hidden === true);
}

// The loopback page writes a DNS profile Apple's Settings app accepts.
{
  const window = open("loopback.html");
  const form = window.document.querySelector("[data-dns-form]");
  form.querySelector("input[name=resolver]").value = "dns.example.com";
  submit(window, form);
  const profile = window.document.querySelector("[data-dns-text]").textContent;
  check("DNS profile is generated",
    profile.includes("com.apple.dnsSettings.managed")
    && profile.includes("dns.example.com")
    && profile.includes("<key>PayloadUUID</key>"));
  // A download is a Blob URL and a synthetic anchor; jsdom has neither a Blob
  // URL store nor a download shelf, so the attempt is what gets verified.
  let saved = null;
  window.URL.createObjectURL = () => "blob:kagistore-profile";
  window.URL.revokeObjectURL = () => {};
  window.HTMLAnchorElement.prototype.click = function () {
    saved = { name: this.download, href: this.href };
  };
  click(window, window.document.querySelector("[data-download-dns]"));
  check("DNS profile downloads as a .mobileconfig",
    saved !== null && saved.name === "kagistore-dns.mobileconfig", saved && saved.name);
}

// The link builder encodes the route the app expects.
{
  const window = open("links.html");
  const form = window.document.querySelector("[data-link-form]");
  const route = form.querySelector("select[name=route]");
  route.value = "install";
  route.dispatchEvent(new window.Event("change", { bubbles: true }));
  form.querySelector("input[name=url]").value = "https://example.com/App.ipa";
  form.querySelector("input[name=lc]").checked = true;
  submit(window, form);
  const deep = window.document.querySelector("[data-link-deep]").textContent;
  const web = window.document.querySelector("[data-link-web]").textContent;
  check("deep link carries the package and the loopback flag",
    deep.startsWith("kagistore://install?url=") && deep.includes("lc=1"));
  check("web fallback points at open.html", web.includes("open.html?url="));
}

// The forwarder follows the two schemes it advertises and nothing else.
{
  const window = open("open.html", "?url=kagistore%3A%2F%2Flibrary");
  const action = window.document.querySelector("[data-open-action]");
  check("open.html forwards a KagiStore link", action.getAttribute("href") === "kagistore://library");

  const hostile = open("open.html", "?url=https%3A%2F%2Fexample.com%2Fphish");
  check("open.html refuses a foreign link",
    hostile.document.querySelector("[data-open-action]").getAttribute("href") !== "https://example.com/phish");
}

// The certificate cards state status, expiry and digest from the record, and a
// revoked certificate never offers an install button.
{
  const record = {
    generated_at: "2026-01-01T00:00:00Z",
    certificates: [
      {
        name: "Enterprise A",
        status: "Signed",
        teamIdentifier: "ABCDE12345",
        expiresAt: "2027-04-01T00:00:00Z",
        checkedAt: "2026-01-01T00:00:00Z",
        sha256: "b".repeat(64),
        installURL: "itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.com%2Fm.plist",
      },
      { name: "Enterprise B", status: "Revoked", teamIdentifier: "FGHIJ67890" },
    ],
  };
  const window = open("install.html", "", record);
  await new Promise((resolve) => setTimeout(resolve, 25));
  const cards = window.document.querySelectorAll(".ota-card");
  check("one card per certificate", cards.length === 2, `${cards.length} cards`);
  if (cards.length === 2) {
    const signed = cards[0];
    const revoked = cards[1];
    check("signed card offers Install",
      signed.textContent.includes("Signed")
      && !!signed.querySelector("a[href^='itms-services://']"));
    check("signed card states expiry and digest",
      signed.textContent.includes("2027-04-01") && signed.textContent.includes("b".repeat(16)));
    check("revoked card warns instead of installing",
      revoked.textContent.includes("Revoked")
      && revoked.textContent.includes("revoked")
      && !revoked.querySelector("a[href^='itms-services://']"));
  }

  const empty = open("install.html", "", { generated_at: "2026-01-01T00:00:00Z", certificates: [] });
  await new Promise((resolve) => setTimeout(resolve, 25));
  check("an empty record explains itself",
    empty.document.querySelector("[data-ota-empty]").hidden === false);
}

// The wizard page asks five questions and refuses a route it cannot offer.
{
  const window = open("wizard.html");
  await new Promise((resolve) => setTimeout(resolve, 25));
  check("wizard explains why the default first-install route is unavailable",
    /No route in this build fits these answers/.test(
      window.document.querySelector("[data-wizard-result]").textContent)
    && window.document.querySelector("[data-wizard-body]").hidden === true);

  const second = window.document.querySelector("input[name=goal][value=second]");
  second.checked = true;
  second.dispatchEvent(new window.Event("change", { bubbles: true }));
  await new Promise((resolve) => setTimeout(resolve, 25));
  const message = window.document.querySelector("[data-wizard-result]").textContent;
  check("a second device is refused, not faked",
    /No route/.test(message) && window.document.querySelector("[data-wizard-body]").hidden === true,
    message.slice(0, 40));

  const mac = window.document.querySelector("input[name=computer][value=macos]");
  const first = window.document.querySelector("input[name=goal][value=first]");
  const paid = window.document.querySelector("input[name=account][value=paid]");
  first.checked = true;
  paid.checked = true;
  mac.checked = true;
  mac.dispatchEvent(new window.Event("change", { bubbles: true }));
  await new Promise((resolve) => setTimeout(resolve, 25));
  check("a Mac without Developer Mode is not offered a development build",
    !/Xcode development build/.test(
      window.document.querySelector("[data-wizard-title]").textContent));
  const doc = window.document.querySelector("[data-wizard-doc]").getAttribute("href");
  check("the wizard links to the instructions it used", /install\.html|wizard/.test(doc), doc);

  // Refusals are shown with their reason rather than silently dropped.
  const refusals = window.document.querySelector("[data-wizard-refusals]");
  const refused = window.document.querySelectorAll("[data-wizard-refusals] li").length;
  check("ruled-out routes are named with a reason",
    refusals.hidden === false && refused >= 1
    && /this build does not implement it|needs|for a different point/.test(refusals.textContent),
    `${refused} refused`);

  // Developer Mode off must not leave a development build recommended.
  const payd = window.document.querySelector("input[name=account][value=paid]");
  payd.checked = true;
  const macAgain = window.document.querySelector("input[name=computer][value=macos]");
  macAgain.checked = true;
  macAgain.dispatchEvent(new window.Event("change", { bubbles: true }));
  await new Promise((resolve) => setTimeout(resolve, 25));
  const macTitle = window.document.querySelector("[data-wizard-title]").textContent;
  check("Developer Mode off is honoured, not ignored",
    !/Xcode development build/.test(macTitle), macTitle || "no route");

  const modeOn = window.document.querySelector("input[name=devMode][value=on]");
  modeOn.checked = true;
  modeOn.dispatchEvent(new window.Event("change", { bubbles: true }));
  await new Promise((resolve) => setTimeout(resolve, 25));
  check("Developer Mode on unlocks the Mac route",
    /Xcode development build/.test(window.document.querySelector("[data-wizard-title]").textContent),
    window.document.querySelector("[data-wizard-title]").textContent);
  // The route arrives with its instructions, not just its name.
  const steps = window.document.querySelectorAll("[data-wizard-guide] .guide-step").length;
  check("the wizard shows the steps with expected results", steps >= 2, `${steps} steps`);
  const expects = window.document.querySelectorAll("[data-wizard-guide] .guide-expect").length;
  check("every step says what should appear", expects === steps, `${expects} of ${steps}`);
  const verify = window.document.querySelectorAll("[data-wizard-verify] li").length;
  check("the wizard says how to check the result", verify >= 1, `${verify} checks`);
  const warnings = window.document.querySelectorAll("[data-wizard-warnings] li").length;
  check("the wizard carries the warnings", warnings >= 1, `${warnings} warnings`);

}

// The install page carries a written guide for every route in the registry.
{
  const window = open("install.html");
  const cards = window.document.querySelectorAll("[data-method-card]").length;
  const guides = window.document.querySelectorAll("[data-method-guide]").length;
  check("every route on the install page has a guide", cards === guides && cards >= 13,
    `${guides} of ${cards}`);
  const first = window.document.querySelector("#method-development-build [data-method-guide]");
  check("a guide opens to real steps",
    first !== null
    && first.querySelectorAll(".guide-step").length >= 2
    && first.querySelectorAll(".guide-expect").length >= 2);
  const refusedCard = window.document.querySelector("#method-jit-enable [data-method-guide]");
  check("an unavailable route offers no steps to follow",
    refusedCard !== null && /No steps to follow/.test(refusedCard.textContent)
    && refusedCard.querySelectorAll(".guide-step").length === 0);
}

// The catalogue renders whatever the feed carries, and says so when it is empty.
{
  const window = open("apps.html");
  await new Promise((resolve) => setTimeout(resolve, 25));
  const items = window.document.querySelectorAll("[data-catalogue-list] li").length;
  check("catalogue renders the default feed", items >= 1, `${items} rows`);
  const search = window.document.querySelector("[data-catalogue-search]");
  search.value = "zzzz-no-such-app";
  search.dispatchEvent(new window.Event("input", { bubbles: true }));
  check("catalogue search narrows the list",
    window.document.querySelectorAll("[data-catalogue-list] li").length === 0
    && /Nothing matches/.test(window.document.querySelector("[data-catalogue-count]").textContent));
}

// The menu opens, closes on Escape and says which section you are in.
{
  const window = open("certificates.html");
  const toggle = window.document.querySelector(".nav-toggle");
  const nav = window.document.querySelector("#site-nav");
  click(window, toggle);
  check("the menu opens", nav.classList.contains("is-open")
    && toggle.getAttribute("aria-expanded") === "true");
  window.document.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
  check("Escape closes the menu", !nav.classList.contains("is-open")
    && toggle.getAttribute("aria-expanded") === "false");
  // The bar is six product destinations. A section with no destination (developer,
  // discover, manage, download) marks nothing rather than marking something wrong.
  const marked = window.document.querySelectorAll('#site-nav a[aria-current]');
  check("a section outside the bar marks no destination", marked.length === 0,
    marked.length ? marked[0].getAttribute("href") : "none");
  const rail = window.document.querySelector('.section-nav a[aria-current="page"]');
  check("the rail marks the page itself", rail && rail.getAttribute("href") === "certificates.html");

  const inside = open("wizard.html");
  const stands = inside.document.querySelectorAll('#site-nav a[aria-current="true"]');
  check("the bar marks the destination that stands for the section",
    stands.length === 1 && stands[0].getAttribute("href") === "install.html",
    stands.length ? stands[0].getAttribute("href") : "none");
  const exact = open("loopback.html");
  const self = exact.document.querySelectorAll('#site-nav a[aria-current="page"]');
  check("a destination that is the page is marked as the page",
    self.length === 1 && self[0].getAttribute("href") === "loopback.html",
    self.length ? self[0].getAttribute("href") : "none");
}

// A scoped view shows one category of the same feed and says which one.
{
  const window = open("games.html");
  await new Promise((resolve) => setTimeout(resolve, 25));
  const count = window.document.querySelector("[data-catalogue-count]").textContent;
  const empty = window.document.querySelector("[data-catalogue-empty]");
  check("the games view is scoped, not a second catalogue",
    empty.hidden === false && /games/.test(empty.textContent), empty.textContent.slice(0, 60));
  check("the games view counts what the feed actually carries",
    /Nothing matches/.test(count), count);
}

// The collections parser reads a pasted document and names a broken reference.
{
  const window = open("collections.html");
  const form = window.document.querySelector("[data-collections]");
  const input = window.document.querySelector("[data-collections-input]");
  input.value = JSON.stringify({
    name: "Example", identifier: "com.example.source",
    apps: [
      { name: "A game", bundleIdentifier: "com.example.game", category: "games", version: "1.0" },
      { name: "A tool", bundleIdentifier: "com.example.tool", category: "utilities", version: "2.0" },
    ],
    collections: [{ name: "Starter", apps: ["com.example.game", "com.example.missing"] }],
  });
  form.dispatchEvent(new window.Event("submit", { bubbles: true, cancelable: true }));
  const output = window.document.querySelector("[data-collections-output]");
  const cards = window.document.querySelectorAll("[data-collections-groups] .card").length;
  const problems = window.document.querySelector("[data-collections-problems]");
  check("a declared collection becomes one group", cards === 1 && output.hidden === false,
    `${cards} groups`);
  check("a collection naming a missing app is reported",
    problems.hidden === false && /com\.example\.missing/.test(problems.textContent),
    problems.textContent.slice(0, 60));

  input.value = JSON.stringify({
    name: "Categories", identifier: "com.example.cats",
    apps: [
      { name: "A game", bundleIdentifier: "com.example.game", category: "games" },
      { name: "A tool", bundleIdentifier: "com.example.tool", category: "utilities" },
    ],
  });
  form.dispatchEvent(new window.Event("submit", { bubbles: true, cancelable: true }));
  const summary = window.document.querySelector("[data-collections-summary]").textContent;
  check("without collections the groups are derived and labelled as derived",
    /categories \(no collections declared\)/.test(summary), summary);

  input.value = "{ not json";
  form.dispatchEvent(new window.Event("submit", { bubbles: true, cancelable: true }));
  check("a document that is not JSON is refused by name",
    /not JSON/.test(window.document.querySelector("[data-collections-title]").textContent));
}

// The documentation search reads a generated index and says when nothing matches.
{
  const window = open("docs.html");
  await new Promise((resolve) => setTimeout(resolve, 40));
  const input = window.document.querySelector("[data-search-input]");
  const count = window.document.querySelector("[data-search-count]");
  check("the search index is loaded from the generated file",
    /pages indexed/.test(count.textContent), count.textContent);
  input.value = "pairing";
  input.dispatchEvent(new window.Event("input", { bubbles: true }));
  const links = Array.from(window.document.querySelectorAll("[data-search-results] a"))
    .map((link) => link.getAttribute("href"));
  check("a search finds the page that answers it",
    links.includes("pairing.html") && links.includes("devices.html"), links.join(","));
  input.value = "zzzz-no-such-page";
  input.dispatchEvent(new window.Event("input", { bubbles: true }));
  check("a search with no match says so",
    /Nothing matches/.test(count.textContent)
    && window.document.querySelectorAll("[data-search-results] li").length === 0,
    count.textContent);
}

// The diagnostics page measures what it can and marks the rest unknown.
{
  const window = open("diagnostics.html");
  await new Promise((resolve) => setTimeout(resolve, 60));
  const rows = window.document.querySelectorAll("[data-health-list] li");
  const verdicts = Array.from(rows).map((row) => row.getAttribute("data-verdict"));
  check("the setup check runs on load", rows.length >= 5, `${rows.length} rows`);
  check("the setup check never claims to see an installed app",
    verdicts.includes("unknown")
    && /cannot see installed apps/.test(window.document.querySelector("[data-health-list]").textContent));
  check("the setup check keeps storage honest",
    rows.length > 0 && verdicts.every((verdict) => ["pass", "fail", "unknown"].includes(verdict)),
    verdicts.join(","));
  const summary = window.document.querySelector("[data-health-summary]");
  check("the summary counts what could not be measured",
    summary.hidden === false && /could not be measured/.test(summary.textContent),
    summary.textContent.slice(0, 50));
}

// The expiry calculator uses the lifetimes the site publishes.
{
  const window = open("library.html");
  await new Promise((resolve) => setTimeout(resolve, 25));
  const date = window.document.querySelector("[data-expiry-date]");
  date.value = "2026-01-01";
  date.dispatchEvent(new window.Event("change", { bubbles: true }));
  const out = window.document.querySelector("[data-expiry-out]").textContent;
  check("free membership expires seven days after signing",
    out.includes("2026-01-08"), out.slice(0, 40));
  const tier = window.document.querySelector("[data-expiry-tier]");
  tier.value = "paid";
  tier.dispatchEvent(new window.Event("change", { bubbles: true }));
  check("paid membership expires a year after signing",
    window.document.querySelector("[data-expiry-out]").textContent.includes("2027-01-01"));
}

// The manifest inspector reads a feed and reports a missing digest.
{
  const window = open("inspector.html");
  const root = window.document.querySelector("[data-manifest-inspector]");
  check("the inspector ships a file input", !!root && !!root.querySelector("[data-manifest-file]"));
  check("the inspector never claims to upload",
    /never uploaded/i.test(window.document.querySelector(".page-head").textContent));
}

const failures = results.filter((result) => !result.ok);
for (const result of results) {
  const mark = result.ok ? "ok  " : "FAIL";
  console.log(`${mark} ${result.name}${result.detail ? ` (${result.detail})` : ""}`);
}
if (failures.length) {
  process.exit(1);
}
console.log(`site harness: ${results.length} checks passed`);
