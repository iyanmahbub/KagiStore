// KagiStore site behavior: version badge + copy-to-clipboard buttons.
(function () {
  "use strict";

  var RELEASE_FEED = "https://api.github.com/repos/iyanmahbub/KagiStore/releases/latest";

  function setText(id, text) {
    var node = document.getElementById(id);
    if (node) { node.textContent = text; }
  }

  function loadVersion() {
    var target = document.getElementById("version-badge");
    if (!target) { return; }
    fetch(RELEASE_FEED, { headers: { Accept: "application/vnd.github+json" } })
      .then(function (response) { return response.ok ? response.json() : null; })
      .then(function (release) {
        if (release && release.tag_name) {
          target.textContent = release.tag_name.replace(/^v/, "");
        } else {
          target.textContent = "1.0.0";
        }
      })
      .catch(function () { target.textContent = "1.0.0"; });
  }

  function wireCopyButtons() {
    var buttons = document.querySelectorAll("[data-copy-target]");
    buttons.forEach(function (button) {
      button.addEventListener("click", function () {
        var selector = button.getAttribute("data-copy-target");
        var source = document.querySelector(selector);
        if (!source) { return; }
        var text = source.textContent.trim();
        if (navigator.clipboard) {
          navigator.clipboard.writeText(text).then(function () {
            var original = button.textContent;
            button.textContent = "Copied";
            setTimeout(function () { button.textContent = original; }, 1500);
          });
        }
      });
    });
  }

  document.addEventListener("DOMContentLoaded", function () {
    loadVersion();
    wireCopyButtons();
  });
})();
