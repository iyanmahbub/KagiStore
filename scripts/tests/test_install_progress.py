"""Mirror of the install sheet's transfer maths.

The Swift type is `InstallProgress` in
`KagiStore/Features/Store/Repository/OneViewInstallModel.swift`. A speed and an
ETA are the two numbers a user plans around, and both are easy to make
dishonest — an average that never notices a stall, or an ETA computed from
bytes that have not arrived. The mirror pins the moving average, the stall
answer and the wording.
"""

from __future__ import annotations

import unittest

SAMPLE_WINDOW = 6


def human_bytes(count: float) -> str:
    """The shape of ByteCountFormatter's file-style output for these tests."""
    for unit, size in (("GB", 10**9), ("MB", 10**6), ("KB", 10**3)):
        if count >= size:
            return f"{count / size:.1f} {unit}"
    return f"{int(count)} bytes"


class Progress:
    def __init__(self, total: int, copied: int = 0) -> None:
        self.total = max(0, total)
        self.copied = min(max(0, copied), self.total)
        self.samples: list[tuple[float, int]] = []

    def record(self, copied: int, at: float) -> None:
        self.copied = min(max(0, copied), self.total)
        self.samples.append((at, self.copied))
        if len(self.samples) > SAMPLE_WINDOW:
            del self.samples[: len(self.samples) - SAMPLE_WINDOW]

    @property
    def fraction(self) -> float:
        if self.total <= 0:
            return 0.0
        return min(1.0, max(0.0, self.copied / self.total))

    @property
    def percent_text(self) -> str:
        return f"{round(self.fraction * 100)}%" if self.total > 0 else "—"

    @property
    def bytes_per_second(self) -> float | None:
        if len(self.samples) < 2:
            return None
        last_at, last_bytes = self.samples[-1]
        anchor = len(self.samples) - 1
        while anchor > 0:
            if self.samples[anchor][1] <= self.samples[anchor - 1][1]:
                break
            anchor -= 1
        anchor_at, anchor_bytes = self.samples[anchor]
        elapsed = last_at - anchor_at
        moved = last_bytes - anchor_bytes
        if elapsed <= 0:
            return None if moved > 0 else 0.0
        return None if moved <= 0 else moved / elapsed

    @property
    def remaining_seconds(self) -> float | None:
        rate = self.bytes_per_second
        if not rate:
            return None
        return (self.total - self.copied) / rate

    @property
    def speed_text(self) -> str:
        rate = self.bytes_per_second
        if not rate:
            return "—"
        return human_bytes(rate) + "/s"

    @property
    def eta_text(self) -> str:
        remaining = self.remaining_seconds
        if remaining is None:
            return "Estimating…" if self.bytes_per_second is None else "Waiting"
        if remaining < 1:
            return "Almost done"
        if remaining < 60:
            return f"About {round(remaining)} s left"
        return f"About {int(-(-remaining // 60))} min left"


class FractionMirrorTests(unittest.TestCase):
    def test_progress_never_leaves_the_bar(self) -> None:
        progress = Progress(total=1_000, copied=400)
        self.assertAlmostEqual(progress.fraction, 0.4)
        progress.record(5_000, at=1)
        self.assertEqual(progress.copied, 1_000)
        self.assertEqual(progress.fraction, 1.0)
        progress.record(-10, at=2)
        self.assertEqual(progress.copied, 0)
        self.assertEqual(progress.percent_text, "0%")

    def test_an_unknown_total_is_not_a_progress_bar(self) -> None:
        progress = Progress(total=0, copied=10)
        self.assertEqual(progress.fraction, 0.0)
        self.assertEqual(progress.percent_text, "—")

    def test_percent_rounds_to_the_nearest_whole(self) -> None:
        self.assertEqual(Progress(total=1_000, copied=995).percent_text, "100%")
        self.assertEqual(Progress(total=1_000, copied=4).percent_text, "0%")
        self.assertEqual(Progress(total=3, copied=1).percent_text, "33%")


class SpeedMirrorTests(unittest.TestCase):
    def test_one_sample_is_not_a_speed(self) -> None:
        progress = Progress(total=10**7)
        progress.record(1_000, at=0)
        self.assertIsNone(progress.bytes_per_second)
        self.assertEqual(progress.speed_text, "—")
        self.assertEqual(progress.eta_text, "Estimating…")

    def test_speed_is_measured_over_the_sample_window(self) -> None:
        progress = Progress(total=10**7)
        for second in range(4):
            progress.record(second * 1_000_000, at=second)
        self.assertAlmostEqual(progress.bytes_per_second, 1_000_000)
        self.assertEqual(progress.speed_text, "1.0 MB/s")
        self.assertAlmostEqual(progress.remaining_seconds, 10 - 3)

    def test_a_stall_reports_waiting_not_a_fabricated_eta(self) -> None:
        progress = Progress(total=10**7)
        progress.record(1_000_000, at=0)
        progress.record(1_000_000, at=5)
        self.assertEqual(progress.bytes_per_second, 0.0)
        self.assertIsNone(progress.remaining_seconds)
        self.assertEqual(progress.speed_text, "—")
        self.assertEqual(progress.eta_text, "Waiting")

    def test_only_the_last_samples_count(self) -> None:
        progress = Progress(total=10**8)
        slow = [(index, index * 100_000) for index in range(10)]
        for instant, copied in slow:
            progress.record(copied, at=instant)
        self.assertLessEqual(len(progress.samples), SAMPLE_WINDOW)
        first_at, first_bytes = progress.samples[0]
        self.assertEqual((first_at, first_bytes), (4, 400_000))
        self.assertAlmostEqual(progress.bytes_per_second, 100_000)

    def test_resuming_after_a_stall_reports_a_new_speed(self) -> None:
        progress = Progress(total=10**7)
        progress.record(0, at=0)
        progress.record(0, at=10)
        self.assertEqual(progress.eta_text, "Waiting")
        progress.record(1_000_000, at=11)
        self.assertAlmostEqual(progress.bytes_per_second, 1_000_000)
        self.assertEqual(progress.eta_text, "About 9 s left")


class ETAMirrorTests(unittest.TestCase):
    def test_eta_wording_switches_at_a_minute(self) -> None:
        fast = Progress(total=2_000_000)
        fast.record(0, at=0)
        fast.record(1_000_000, at=1)
        self.assertEqual(fast.eta_text, "About 1 s left")

        minute = Progress(total=61 * 1_000)
        minute.record(0, at=0)
        minute.record(1_000, at=1)
        self.assertEqual(minute.eta_text, "About 1 min left")

    def test_a_finished_transfer_says_almost_done(self) -> None:
        progress = Progress(total=1_000_000)
        progress.record(0, at=0)
        progress.record(999_999, at=10)
        self.assertEqual(progress.eta_text, "Almost done")
        self.assertEqual(progress.percent_text, "100%")


if __name__ == "__main__":
    unittest.main()
