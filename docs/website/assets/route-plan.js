// KagiStore route planning.
//
// The decision that the wizard makes is ordinary logic over the installation
// registry, so it lives in its own file with no DOM: the page calls it, and
// `scripts/tests/test_route_plan.py` calls it from Node to prove what it decides.
// A recommendation the site cannot test is a recommendation nobody should trust.
//
// The registry is `data/installation-methods.json`. Nothing here invents a route:
// a method is offered only when its own declared facts allow it, and every refusal
// carries the fact that caused it so the page can say why.
(function (root, factory) {
  var api = factory();
  if (typeof module === "object" && module.exports) {
    module.exports = api;
  }
  root.KagiRoutePlan = api;
}(typeof self !== "undefined" ? self : this, function () {
  "use strict";

  // The order the site prefers when several routes fit. It is a preference, not
  // a filter: a route missing from this list is still considered afterwards.
  var PREFERENCE = {
    first: ["on-device-signer-handoff", "adhoc-ota", "development-build", "testflight"],
    refresh: ["refresh-installed", "local-ota-server", "export-ipa"],
    second: []
  };

  // Question answers are coarse; the registry states exact versions.
  var IOS_FLOOR = { "27": "27.0", "26": "26.4", "17": "17.4" };

  // What each refusal means, in the words the page shows.
  var REASONS = {
    unavailable: "this build does not implement it",
    stage: "it is for a different point in the app's life",
    ios: "it needs a newer iOS version",
    computer: "it needs a computer you said you do not have",
    account: "it needs a paid developer account",
    "apple-id": "it needs an Apple ID added to Xcode",
    "signer-app": "it needs a signing app already installed and configured on the device",
    package: "it needs a KagiStore IPA file ready to open in that signing app",
    "pairing-file": "it needs a pairing file you do not have",
    "developer-mode": "it needs Developer Mode, which you said is off",
    network: "it needs Wi-Fi for the download",
    "testflight-build": "it needs a processed App Store Connect build ready for TestFlight",
    "adhoc-profile": "it needs a valid Ad Hoc profile that includes this iPhone's UDID and KagiStore's bundle ID",
    "adhoc-identity": "it needs an unexpired Apple Distribution identity and matching private key authorized by that profile",
    "adhoc-delivery": "it needs the trusted IPA and OTA manifest published over HTTPS"
  };

  /// The preference order for these answers.
  function preference(answers) {
    if (answers.goal === "refresh") {
      return ["refresh-installed", "local-ota-server", "export-ipa"];
    }
    if (answers.computer === "none") {
      return ["on-device-signer-handoff", "adhoc-ota", "development-build", "testflight"];
    }
    if (answers.computer === "macos") {
      return ["development-build", "adhoc-ota", "testflight", "on-device-signer-handoff"];
    }
    return ["adhoc-ota", "on-device-signer-handoff", "development-build", "testflight"];
  }

  function version(answers) {
    return IOS_FLOOR[answers.ios] || "17.4";
  }

  function allowsComputer(method, answer) {
    var computers = method.computer || [];
    if (!computers.length) { return true; }
    if (answer === "none") { return false; }
    if (answer === "macos") { return computers.indexOf("macos") >= 0; }
    if (answer === "other") {
      return computers.indexOf("windows") >= 0 || computers.indexOf("linux") >= 0;
    }
    return false;
  }

  function stage(answer) {
    return answer === "refresh" ? "subsequent" : "first";
  }

  /// Why a method does not fit, or an empty string when it does.
  ///
  /// The order matters: the most fundamental refusal is the one reported, so the
  /// page does not tell a reader their Wi-Fi is the problem when the route is
  /// simply not implemented.
  function rejection(method, answers) {
    if (method.status === "unavailable") { return "unavailable"; }
    if ((method.stage || "first") !== stage(answers.goal)) { return "stage"; }
    var minimum = (method.ios && method.ios.minimum) || "0.0";
    if (parseFloat(minimum) > parseFloat(version(answers))) { return "ios"; }
    if (!allowsComputer(method, answers.computer)) { return "computer"; }
    var eligibility = method.accountEligibility ||
      (method.account === "required" ? "paid-membership" : "none");
    if (eligibility === "paid-membership" && answers.account !== "paid") { return "account"; }
    if (eligibility === "apple-id" && answers.account !== "free" && answers.account !== "paid") {
      return "apple-id";
    }
    var needs = method.needs || {};
    if (needs.existingSignerApp && answers.signerApp !== "yes") { return "signer-app"; }
    if (needs.packageAvailable && answers.packageAvailable !== "yes") { return "package"; }
    if (needs.testFlightBuildReady && answers.testFlightBuildReady !== "yes") { return "testflight-build"; }
    if (needs.adHocProfileReady && answers.adHocProfileReady !== "yes") { return "adhoc-profile"; }
    if (needs.adHocIdentityReady && answers.adHocIdentityReady !== "yes") { return "adhoc-identity"; }
    if (needs.adHocDeliveryReady && answers.adHocDeliveryReady !== "yes") { return "adhoc-delivery"; }
    if (needs.pairingFile && answers.pairing !== "file" && answers.pairing !== "lockdown") {
      return "pairing-file";
    }
    if (needs.developerMode && answers.devMode !== "on") { return "developer-mode"; }
    if (needs.wifi && answers.network !== "wifi") { return "network"; }
    return "";
  }

  /// One sentence for a refusal code, or an empty string for a route that fits.
  function explain(reason) {
    return REASONS[reason] || "";
  }

  /// Every route, with the fact that refused it. Refused routes are not hidden:
  /// a reader who was told about a method elsewhere can find out why it is absent.
  function rejections(methods, answers) {
    var list = Array.isArray(methods) ? methods : [];
    return list.map(function (method) {
      return { method: method, reason: rejection(method, answers) };
    });
  }

  function find(methods, identifier) {
    for (var index = 0; index < methods.length; index += 1) {
      if (methods[index].id === identifier) { return methods[index]; }
    }
    return null;
  }

  /// The route for a set of answers.
  ///
  /// Returns `{ method, alternatives }` when a route fits, or
  /// `{ unavailable: true, reason, method }` when none does. `reason` is one of
  /// `second-device` (the route exists but this build does not implement it),
  /// `no-route` (nothing fits the answers) or `empty` (no registry).
  function chooseRoute(methods, answers) {
    answers = answers || {};
    var list = Array.isArray(methods) ? methods : [];
    if (!list.length) { return { unavailable: true, reason: "empty", method: null }; }

    if (answers.goal === "second") {
      var direct = find(list, "direct-device-install");
      return {
        unavailable: true,
        reason: "second-device",
        method: direct && direct.status === "unavailable" ? direct : null
      };
    }

    // A computer that is already there is a prerequisite that is already paid
    // for, so the routes it unlocks are tried first. With no computer, only the
    // routes that need none are worth ranking.
    var order = preference(answers);
    var fitting = [];
    order.forEach(function (identifier) {
      var method = find(list, identifier);
      if (method && !rejection(method, answers)) { fitting.push(method); }
    });

    list.forEach(function (method) {
      if (fitting.indexOf(method) >= 0) { return; }
      if (order.indexOf(method.id) >= 0) { return; }
      if (!rejection(method, answers)) { fitting.push(method); }
    });

    if (!fitting.length) { return { unavailable: true, reason: "no-route", method: null }; }
    return { method: fitting[0], alternatives: fitting.slice(1), unavailable: false };
  }

  return {
    PREFERENCE: PREFERENCE,
    IOS_FLOOR: IOS_FLOOR,
    REASONS: REASONS,
    rejection: rejection,
    rejections: rejections,
    explain: explain,
    chooseRoute: chooseRoute,
    preference: preference
  };
}));
