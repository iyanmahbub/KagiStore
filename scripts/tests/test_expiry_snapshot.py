"""Mirror of the expiry snapshot the app writes and the widget renders.

The Swift types are `ExpirySnapshot` (KagiStoreKit `Updates/Expiry`) and
`AppExpiryStatus` (the app's My Apps rows). Both turn a profile expiry date into
a countdown, an urgency and a one-line headline; a widget that rounds the wrong
way, or hides a stale file behind fresh-looking numbers, is a lie about how long
an app will keep working — so the arithmetic and the wording are mirrored here.
"""

from __future__ import annotations

import unittest
from datetime import datetime, timedelta, timezone

DAY = 24 * 60 * 60
RENEWAL_WINDOW = DAY
STALENESS_LIMIT = 6 * 60 * 60


def countdown(expires_at: datetime, now: datetime) -> str:
    remaining = (expires_at - now).total_seconds()
    if remaining <= 0:
        return "Expired"
    total = int(remaining)
    days, hours = total // 86_400, (total % 86_400) // 3_600
    minutes = (total % 3_600) // 60
    if days > 0:
        return f"{days} d {hours} h"
    if hours > 0:
        return f"{hours} h {minutes} m"
    return f"{max(1, minutes)} m"


def age_text(written_at: datetime, now: datetime) -> str:
    age = max(0.0, (now - written_at).total_seconds())
    if age < 60:
        return "just now"
    if age < 3_600:
        return f"{int(age / 60)} min"
    if age < 86_400:
        return f"{int(age / 3_600)} h"
    return f"{int(age / 86_400)} d"


def urgency(expires_at: datetime, now: datetime) -> str:
    remaining = (expires_at - now).total_seconds()
    if remaining <= 0:
        return "expired"
    if remaining <= RENEWAL_WINDOW:
        return "expiringSoon"
    return "healthy"


def refresh_intent(expires_at: datetime, now: datetime) -> str:
    remaining = (expires_at - now).total_seconds()
    if remaining <= 0:
        return "fullResign"
    if remaining <= RENEWAL_WINDOW:
        return "profileOnly"
    return "notNeeded"


class Entry:
    def __init__(self, identifier: str, name: str, expires_at: datetime) -> None:
        self.bundle_identifier = identifier
        self.name = name
        self.expires_at = expires_at


def soonest_first(entries: list[Entry]) -> list[Entry]:
    return sorted(entries, key=lambda e: (e.expires_at, e.bundle_identifier))


def headline(entries: list[Entry], now: datetime) -> str:
    expired = [e for e in soonest_first(entries) if e.expires_at <= now]
    if expired:
        return f"{len(expired)} app expired" if len(expired) == 1 else f"{len(expired)} apps expired"
    soon = [
        e
        for e in soonest_first(entries)
        if 0 < (e.expires_at - now).total_seconds() <= RENEWAL_WINDOW
    ]
    if soon:
        return f"{soon[0].name} — {countdown(soon[0].expires_at, now)}"
    if not entries:
        return "No signed apps yet"
    return "Next expiry in " + countdown(soonest_first(entries)[-1].expires_at, now)


def subtitle(written_at: datetime, now: datetime, refresh: str | None) -> str:
    stale = (now - written_at).total_seconds() > STALENESS_LIMIT
    age = age_text(written_at, now)
    parts = [f"Stale — updated {age} ago" if stale else f"Updated {age} ago"]
    if refresh == "renewed":
        parts.append("last refresh renewed")
    elif refresh == "requiresSignIn":
        parts.append("sign-in needed")
    elif refresh == "failed":
        parts.append("last refresh failed")
    return " · ".join(parts)


NOW = datetime(2026, 12, 26, 12, 0, tzinfo=timezone.utc)


class CountdownMirrorTests(unittest.TestCase):
    def test_countdown_units_shrink_with_the_window(self) -> None:
        self.assertEqual(countdown(NOW + timedelta(days=3, hours=4), NOW), "3 d 4 h")
        self.assertEqual(countdown(NOW + timedelta(hours=5, minutes=12), NOW), "5 h 12 m")
        self.assertEqual(countdown(NOW + timedelta(minutes=42), NOW), "42 m")
        self.assertEqual(countdown(NOW, NOW), "Expired")
        self.assertEqual(countdown(NOW - timedelta(hours=1), NOW), "Expired")

    def test_under_a_minute_still_reads_as_a_minute(self) -> None:
        self.assertEqual(countdown(NOW + timedelta(seconds=20), NOW), "1 m")

    def test_age_text_is_coarse_on_purpose(self) -> None:
        self.assertEqual(age_text(NOW - timedelta(seconds=30), NOW), "just now")
        self.assertEqual(age_text(NOW - timedelta(minutes=12), NOW), "12 min")
        self.assertEqual(age_text(NOW - timedelta(hours=4), NOW), "4 h")
        self.assertEqual(age_text(NOW - timedelta(days=2), NOW), "2 d")
        self.assertEqual(age_text(NOW + timedelta(minutes=5), NOW), "just now")


class UrgencyMirrorTests(unittest.TestCase):
    def test_the_renewal_window_marks_what_to_refresh(self) -> None:
        self.assertEqual(urgency(NOW + timedelta(hours=12), NOW), "expiringSoon")
        self.assertEqual(urgency(NOW + timedelta(minutes=1), NOW), "expiringSoon")
        self.assertEqual(urgency(NOW + timedelta(days=2), NOW), "healthy")
        self.assertEqual(urgency(NOW - timedelta(minutes=1), NOW), "expired")

    def test_the_refresh_intent_follows_the_same_window(self) -> None:
        self.assertEqual(refresh_intent(NOW + timedelta(hours=12), NOW), "profileOnly")
        self.assertEqual(refresh_intent(NOW - timedelta(seconds=1), NOW), "fullResign")
        self.assertEqual(refresh_intent(NOW + timedelta(days=3), NOW), "notNeeded")

    def test_healthy_rows_are_not_refreshed_by_refresh_all(self) -> None:
        rows = [
            Entry("a", "A", NOW + timedelta(days=3)),
            Entry("b", "B", NOW + timedelta(hours=2)),
            Entry("c", "C", NOW - timedelta(hours=1)),
        ]
        refreshable = [r.name for r in rows if refresh_intent(r.expires_at, NOW) != "notNeeded"]
        self.assertEqual(refreshable, ["B", "C"])


class SnapshotMirrorTests(unittest.TestCase):
    def entries(self) -> list[Entry]:
        return [
            Entry("com.example.three", "Three", NOW + timedelta(days=4)),
            Entry("com.example.one", "One", NOW + timedelta(hours=3)),
            Entry("com.example.two", "Two", NOW + timedelta(hours=3)),
        ]

    def test_ordering_is_expiry_then_identifier(self) -> None:
        ordered = [e.name for e in soonest_first(self.entries())]
        self.assertEqual(ordered, ["One", "Two", "Three"])

    def test_the_headline_names_the_soonest_expiry(self) -> None:
        self.assertTrue(headline(self.entries(), NOW).startswith("One — "))

    def test_an_expired_app_outranks_a_soon_one(self) -> None:
        entries = self.entries()
        entries.append(Entry("com.example.zero", "Zero", NOW - timedelta(hours=2)))
        self.assertEqual(headline(entries, NOW), "1 app expired")

    def test_with_nothing_near_the_headline_still_says_something_true(self) -> None:
        self.assertEqual(headline([], NOW), "No signed apps yet")
        far = [Entry("a", "A", NOW + timedelta(days=5))]
        self.assertEqual(headline(far, NOW), "Next expiry in 5 d 0 h")

    def test_a_stale_snapshot_says_it_is_stale(self) -> None:
        fresh = subtitle(NOW - timedelta(minutes=10), NOW, None)
        stale = subtitle(NOW - timedelta(hours=7), NOW, None)
        self.assertEqual(fresh, "Updated 10 min ago")
        self.assertEqual(stale, "Stale — updated 7 h ago")

    def test_the_refresh_outcome_is_reported_not_implied(self) -> None:
        self.assertIn("sign-in needed", subtitle(NOW, NOW, "requiresSignIn"))
        self.assertIn("last refresh failed", subtitle(NOW, NOW, "failed"))
        self.assertIn("renewed", subtitle(NOW, NOW, "renewed"))


if __name__ == "__main__":
    unittest.main()
