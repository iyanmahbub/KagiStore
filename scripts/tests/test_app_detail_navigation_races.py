"""Regression contracts for coalesced Apps/Games deep-link consumers."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
VIEWS = (
    "KagiStore/Features/Store/Apps/AppsCatalogView.swift",
    "KagiStore/Features/Games/GamesCatalogView.swift",
)


class AppDetailNavigationRaceTests(unittest.TestCase):
    def test_both_tabs_keep_one_cancellable_navigation_task(self):
        for relative in VIEWS:
            source = (ROOT / relative).read_text()
            self.assertIn("@State private var pendingNavigationTask: Task<Void, Never>?", source)
            self.assertIn("pendingNavigationTask?.cancel()", source)
            self.assertIn("pendingNavigationTask = Task { @MainActor in", source)

    def test_cancelled_yielded_task_cannot_consume_a_newer_route(self):
        for relative in VIEWS:
            source = (ROOT / relative).read_text()
            task = source.split("pendingNavigationTask = Task { @MainActor in", 1)[1]
            self.assertLess(task.index("await Task.yield()"), task.index("guard !Task.isCancelled else { return }"))
            self.assertLess(task.index("guard !Task.isCancelled else { return }"), task.index("environment.consumeAppDetail"))

    def test_navigation_work_is_cancelled_when_tab_view_disappears(self):
        for relative in VIEWS:
            source = (ROOT / relative).read_text()
            self.assertIn(".onDisappear {", source)
            disappear = source.split(".onDisappear {", 1)[1].split("}", 1)[0]
            self.assertIn("pendingNavigationTask?.cancel()", disappear)
            self.assertIn("pendingNavigationTask = nil", disappear)

    def test_apps_and_games_still_consume_only_their_own_routes(self):
        apps = (ROOT / VIEWS[0]).read_text()
        games = (ROOT / VIEWS[1]).read_text()
        self.assertIn("environment.consumeAppDetail(for: .apps", apps)
        self.assertIn("environment.consumeAppDetail(for: .games", games)
        self.assertIn("environment.pendingAppDetailRequest", apps)
        self.assertIn("environment.pendingAppDetailRequest", games)
        self.assertIn("entry.app.category == .games", games)
        self.assertIn("ProfileSheetRequest(target: .sources)", apps)

    def test_wrong_tab_cannot_consume_the_pending_request(self):
        source = (ROOT / "KagiStore/App/Environment/AppEnvironment.swift").read_text()
        consume = source[source.index("func consumeAppDetail"):source.index("/// Dispatches")]
        self.assertLess(
            consume.index("AppDetailNavigation.accepts(tab, target: request.tab"),
            consume.index("pendingAppDetailRequest = nil"),
        )
        self.assertIn("return request", consume)

    def test_each_tab_observes_one_atomic_navigation_payload(self):
        for relative in VIEWS:
            source = (ROOT / relative).read_text()
            self.assertIn(".onChange(of: environment.pendingAppDetailRequest)", source)
            self.assertNotIn("environment.pendingAppSourceURL", source)
            self.assertNotIn("environment.pendingAppDetailTab", source)
            self.assertNotIn(".onChange(of: environment.pendingAppDetail)", source)


if __name__ == "__main__":
    unittest.main()
