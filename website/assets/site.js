// Site behavior: release badge, manifest-derived links, and copy buttons.
(function () {
  "use strict";

  function setText(id, text) {
    var node = document.getElementById(id);
    if (node) { node.textContent = text; }
  }

  function applyBranding(branding) {
    document.querySelectorAll("[data-branding-href]").forEach(function (node) {
      var key = node.getAttribute("data-branding-href");
      if (branding[key]) { node.setAttribute("href", branding[key]); }
    });
    document.querySelectorAll("[data-branding-text]").forEach(function (node) {
      var key = node.getAttribute("data-branding-text");
      if (branding[key]) { node.textContent = branding[key]; }
    });
    var title = document.querySelector("title[data-branding-title]");
    if (title) {
      title.textContent = title.getAttribute("data-page-title") === "install"
        ? branding.installLabel : branding.displayName + " — sideload apps from your own sources";
    }
    var description = document.querySelector('meta[name="description"][data-branding-description]');
    if (description) { description.setAttribute("content", branding.displayName + " is an on-device app store for iOS."); }
    var socialTitle = document.querySelector('meta[property="og:title"]');
    if (socialTitle) { socialTitle.setAttribute("content", branding.displayName); }
    setText("feed-url", branding.feedURL);
    loadVersion(branding.releaseAPIURL);
  }

  function loadVersion(releaseFeed) {
    var target = document.getElementById("version-badge");
    if (!target) { return; }
    if (!releaseFeed) { target.textContent = "1.0.0"; return; }
    fetch(releaseFeed, { headers: { Accept: "application/vnd.github+json" } })
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(function (release) {
        target.textContent = release && release.tag_name
          ? release.tag_name.replace(/^v/, "") : "1.0.0";
      })
      .catch(function () { target.textContent = "1.0.0"; });
  }

  function wireCopyButtons() {
    document.querySelectorAll("[data-copy-target]").forEach(function (button) {
      button.addEventListener("click", function () {
        var selector = button.getAttribute("data-copy-target");
        var source = document.querySelector(selector);
        if (!source || !navigator.clipboard) { return; }
        navigator.clipboard.writeText(source.textContent.trim()).then(function () {
          var original = button.textContent;
          button.textContent = "Copied";
          setTimeout(function () { button.textContent = original; }, 1500);
        });
      });
    });
  }

  document.addEventListener("DOMContentLoaded", function () {
    fetch("assets/branding.json")
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(function (branding) {
        if (branding) { applyBranding(branding); }
        else { loadVersion(null); }
      })
      .catch(function () { loadVersion(null); });
    wireCopyButtons();
  });
})();
