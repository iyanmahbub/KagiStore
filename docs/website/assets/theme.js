// Theme bootstrap.
//
// Loaded blocking, in the head, before the first paint: the stored or preferred
// appearance has to be on the document element before anything is drawn, or a
// dark reader gets a white flash on every page. The toggle's behaviour lives in
// tools.js; this file only decides the initial value and exposes the control.
(function () {
  "use strict";

  var STORAGE_KEY = "kagistore.theme";
  var root = document.documentElement;

  function stored() {
    try {
      var value = window.localStorage.getItem(STORAGE_KEY);
      return value === "light" || value === "dark" ? value : null;
    } catch (error) {
      return null;
    }
  }

  function preferred() {
    if (window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches) {
      return "dark";
    }
    return "light";
  }

  function apply(theme) {
    root.setAttribute("data-theme", theme);
    root.style.colorScheme = theme;
    var meta = document.querySelector('meta[name="theme-color"]:not([media])');
    if (meta) {
      meta.setAttribute("content", theme === "dark" ? "#000000" : "#f5f5f7");
    }
  }

  var current = stored() || preferred();
  apply(current);

  window.KagiTheme = {
    get: function () { return root.getAttribute("data-theme") || current; },
    set: function (theme) {
      if (theme !== "light" && theme !== "dark") { return; }
      current = theme;
      apply(theme);
      try { window.localStorage.setItem(STORAGE_KEY, theme); } catch (error) { /* private mode */ }
      window.dispatchEvent(new CustomEvent("kagistore:theme", { detail: { theme: theme } }));
    },
    toggle: function () {
      window.KagiTheme.set(window.KagiTheme.get() === "dark" ? "light" : "dark");
    }
  };
})();
