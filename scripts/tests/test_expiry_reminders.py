"""Mirror of the expiry reminder plan and its delivered-reminder ledger.

The Swift types are `ExpiryReminderPlan` and `ExpiryReminderLedger` in
KagiStoreKit `Updates/Expiry`. The scheduler in the app only posts what the plan
produces, so the rules that matter are here: leads chosen by the user, no
reminder in the past, no reminder for an already-expired profile, a stable
identifier per (app, expiry instant, lead) so nothing is posted twice, and a
ledger that keeps a delivered reminder from being repeated after a refresh.
"""

from __future__ import annotations

import unittest
from datetime import datetime, timedelta, timezone

DAY = 24 * 60 * 60

THREE_DAYS = "threeDays"
ONE_DAY = "oneDay"
LEAD_INTERVALS = {THREE_DAYS: 3 * DAY, ONE_DAY: DAY}
IDENTIFIER_PREFIX = "expiry."
MAXIMUM_REMINDERS = 64
MINIMUM_LEAD = 60

NOW = datetime(2026, 12, 26, 12, 0, tzinfo=timezone.utc)


class Entry:
    def __init__(self, identifier: str, name: str, expires_at: datetime) -> None:
        self.bundle_identifier = identifier
        self.name = name
        self.expires_at = expires_at


def reminder_id(bundle_identifier: str, expires_at: datetime, lead: str) -> str:
    epoch = int(expires_at.timestamp() // 1)
    return f"{IDENTIFIER_PREFIX}{bundle_identifier}.{epoch}.{LEAD_INTERVALS[lead]}"


def title(name: str, lead: str) -> str:
    return f"{name} expires in 3 days" if lead == THREE_DAYS else f"{name} expires tomorrow"


def reminders(entries: list[Entry], now: datetime, leads: list[str]) -> list[dict]:
    if not leads:
        return []
    ordered_leads = sorted(leads, key=lambda lead: -LEAD_INTERVALS[lead])
    seen_destinations: set[str] = set()
    out: list[dict] = []
    for entry in sorted(entries, key=lambda e: e.expires_at):
        if entry.expires_at <= now:
            continue
        destination = f"{entry.bundle_identifier}@{entry.expires_at.timestamp()}"
        if destination in seen_destinations:
            continue
        seen_destinations.add(destination)
        for lead in ordered_leads:
            fire_at = entry.expires_at - timedelta(seconds=LEAD_INTERVALS[lead])
            if fire_at < now - timedelta(seconds=MINIMUM_LEAD):
                continue
            out.append(
                {
                    "id": reminder_id(entry.bundle_identifier, entry.expires_at, lead),
                    "name": entry.name,
                    "fireAt": max(fire_at, now + timedelta(seconds=MINIMUM_LEAD)),
                    "title": title(entry.name, lead),
                }
            )
    out.sort(key=lambda r: (r["fireAt"], r["id"]))
    return out[:MAXIMUM_REMINDERS]


class ReminderPlanMirrorTests(unittest.TestCase):
    def test_a_seven_day_profile_gets_three_days_and_one_day(self) -> None:
        entry = Entry("com.example.app", "Example", NOW + timedelta(days=7))
        plan = reminders([entry], NOW, [THREE_DAYS, ONE_DAY])
        self.assertEqual(len(plan), 2)
        self.assertEqual([r["title"] for r in plan], [
            "Example expires in 3 days",
            "Example expires tomorrow",
        ])
        self.assertEqual(plan[0]["fireAt"], entry.expires_at - timedelta(days=3))
        self.assertEqual(plan[1]["fireAt"], entry.expires_at - timedelta(days=1))

    def test_the_longest_lead_is_first_even_if_the_caller_passes_it_last(self) -> None:
        entry = Entry("com.example.app", "Example", NOW + timedelta(days=7))
        plan = reminders([entry], NOW, [ONE_DAY, THREE_DAYS])
        self.assertLess(plan[0]["fireAt"], plan[1]["fireAt"])
        self.assertIn("3 days", plan[0]["title"])

    def test_only_the_last_day_when_that_is_all_the_user_wants(self) -> None:
        entry = Entry("com.example.app", "Example", NOW + timedelta(days=7))
        plan = reminders([entry], NOW, [ONE_DAY])
        self.assertEqual(len(plan), 1)
        self.assertEqual(plan[0]["title"], "Example expires tomorrow")

    def test_off_posts_nothing(self) -> None:
        entry = Entry("com.example.app", "Example", NOW + timedelta(days=7))
        self.assertEqual(reminders([entry], NOW, []), [])

    def test_a_lead_that_has_already_passed_is_not_scheduled(self) -> None:
        entry = Entry("com.example.app", "Example", NOW + timedelta(days=2))
        plan = reminders([entry], NOW, [THREE_DAYS, ONE_DAY])
        self.assertEqual(len(plan), 1, "the three-day moment is in the past")
        self.assertEqual(plan[0]["title"], "Example expires tomorrow")

    def test_an_expired_profile_is_not_a_reminder(self) -> None:
        entry = Entry("com.example.app", "Example", NOW - timedelta(hours=1))
        self.assertEqual(reminders([entry], NOW, [THREE_DAYS, ONE_DAY]), [])

    def test_two_rows_for_the_same_profile_are_one_reminder(self) -> None:
        expiry = NOW + timedelta(days=7)
        entries = [
            Entry("com.example.app", "Example", expiry),
            Entry("com.example.app", "Example copy", expiry),
        ]
        plan = reminders(entries, NOW, [ONE_DAY])
        self.assertEqual(len(plan), 1)

    def test_the_identifier_is_stable_and_namespaced(self) -> None:
        expiry = NOW + timedelta(days=7)
        first = reminder_id("com.example.app", expiry, ONE_DAY)
        second = reminder_id("com.example.app", expiry, ONE_DAY)
        self.assertEqual(first, second)
        self.assertTrue(first.startswith(IDENTIFIER_PREFIX))
        self.assertIn("com.example.app", first)
        self.assertNotEqual(first, reminder_id("com.example.app", expiry, THREE_DAYS))

    def test_a_renewed_profile_produces_a_new_identifier(self) -> None:
        old = reminder_id("com.example.app", NOW + timedelta(days=1), ONE_DAY)
        new = reminder_id("com.example.app", NOW + timedelta(days=7), ONE_DAY)
        self.assertNotEqual(old, new, "the old request must not fire for the new date")

    def test_the_queue_is_capped_and_ordered_by_fire_date(self) -> None:
        entries = [
            Entry(f"com.example.app{i}", f"App {i}", NOW + timedelta(days=2 + i))
            for i in range(40)
        ]
        plan = reminders(entries, NOW, [ONE_DAY])
        self.assertLessEqual(len(plan), MAXIMUM_REMINDERS)
        fire_dates = [r["fireAt"] for r in plan]
        self.assertEqual(fire_dates, sorted(fire_dates))

    def test_a_profile_about_to_lapse_has_no_lead_left(self) -> None:
        # A reminder cannot be posted about a moment that has already passed: the
        # My Apps row is the surface for an app that is about to lapse.
        entry = Entry("com.example.app", "Example", NOW + timedelta(seconds=90))
        self.assertEqual(reminders([entry], NOW, [THREE_DAYS, ONE_DAY]), [])
        soon_enough = Entry("com.example.app", "Example", NOW + timedelta(days=1, seconds=5))
        plan = reminders([soon_enough], NOW, [ONE_DAY])
        self.assertEqual(len(plan), 1)
        self.assertGreaterEqual(plan[0]["fireAt"], NOW)


class LedgerMirrorTests(unittest.TestCase):
    def setUp(self) -> None:
        self.ledger: dict[str, datetime] = {}

    def mark(self, identifier: str, at: datetime) -> None:
        if not identifier.startswith(IDENTIFIER_PREFIX):
            return
        if identifier in self.ledger:
            self.ledger[identifier] = min(self.ledger[identifier], at)
        else:
            self.ledger[identifier] = at

    def prune(self, cutoff: datetime) -> int:
        stale = [key for key, when in self.ledger.items() if when < cutoff]
        for key in stale:
            del self.ledger[key]
        return len(stale)

    def undelivered(self, plan: list[dict]) -> list[dict]:
        return [r for r in plan if r["id"] not in self.ledger]

    def test_a_delivered_reminder_is_not_posted_again(self) -> None:
        entry = Entry("com.example.app", "Example", NOW + timedelta(days=7))
        plan = reminders([entry], NOW, [ONE_DAY])
        self.mark(plan[0]["id"], NOW)
        self.assertEqual(self.undelivered(plan), [])

    def test_an_unrelated_identifier_is_not_recorded(self) -> None:
        self.mark("download.finished", NOW)
        self.assertEqual(self.ledger, {})

    def test_the_earliest_delivery_is_kept(self) -> None:
        identifier = reminder_id("com.example.app", NOW + timedelta(days=7), ONE_DAY)
        self.mark(identifier, NOW)
        self.mark(identifier, NOW + timedelta(hours=2))
        self.assertEqual(self.ledger[identifier], NOW)

    def test_pruning_drops_only_old_records(self) -> None:
        fresh = reminder_id("com.example.a", NOW + timedelta(days=1), ONE_DAY)
        old = reminder_id("com.example.b", NOW - timedelta(days=10), ONE_DAY)
        self.mark(old, NOW - timedelta(days=10))
        self.mark(fresh, NOW)
        self.assertEqual(self.prune(NOW - timedelta(days=8)), 1)
        self.assertIn(fresh, self.ledger)
        self.assertNotIn(old, self.ledger)

    def test_a_second_refresh_does_not_duplicate_the_banner(self) -> None:
        entry = Entry("com.example.app", "Example", NOW + timedelta(days=7))
        first = reminders([entry], NOW, [THREE_DAYS, ONE_DAY])
        for reminder in first:
            self.mark(reminder["id"], NOW)
        second = reminders([entry], NOW + timedelta(hours=1), [THREE_DAYS, ONE_DAY])
        self.assertEqual([r["id"] for r in second], [r["id"] for r in first])
        self.assertEqual(self.undelivered(second), [])


if __name__ == "__main__":
    unittest.main()
