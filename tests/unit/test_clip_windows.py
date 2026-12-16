"""T074: cửa sổ clip theo data-model.md §6 (FR-030a, FR-031, SC-010)."""

from __future__ import annotations

import random
from datetime import datetime, timedelta, timezone

from ezviz_monitor.monitor.clips import clip_id, compute_windows

TZ = timezone(timedelta(hours=7))
OPEN = datetime(2026, 12, 15, 6, 0, tzinfo=TZ)
CLOSE = datetime(2026, 12, 15, 12, 0, tzinfo=TZ)
DEFAULTS = dict(pre=5, post=10, merge_gap=10, max_seconds=60)


def at(h: int, m: int, s: int = 0) -> datetime:
    return datetime(2026, 12, 15, h, m, s, tzinfo=TZ)


def windows(times, covered=None, **kw):
    params = {**DEFAULTS, **kw}
    return compute_windows([(t, f"A{i}") for i, t in enumerate(times)], OPEN, CLOSE, covered=covered, **params)


def assert_invariants(times, result, covered=(), max_seconds=60):
    for w in result:
        assert w.seconds <= max_seconds
    spans = [(w.start, w.end) for w in result] + list(covered)
    for t in times:
        if OPEN <= t < CLOSE:
            assert any(a <= t <= b for a, b in spans), f"{t} không nằm trong clip nào"
    ordered = sorted(result, key=lambda w: w.start)
    for a, b in zip(ordered, ordered[1:], strict=False):
        assert a.end <= b.start, "clip chồng nhau"


def test_single_detection_gives_pre_post_window() -> None:
    [w] = windows([at(8, 0)])
    assert (w.start, w.end) == (at(7, 59, 55), at(8, 0, 10))
    assert w.alarm_ids == ["A0"]


def test_24_seconds_apart_merge_26_seconds_split() -> None:
    assert len(windows([at(8, 0), at(8, 0, 24)])) == 1
    assert len(windows([at(8, 0), at(8, 0, 26)])) == 2


def test_long_window_split_into_max_seconds_parts() -> None:
    times = [at(8, 0) + timedelta(seconds=10 * i) for i in range(20)]  # 190 giây liên tục
    result = windows(times)
    assert len(result) == 4
    assert all(w.seconds <= 60 for w in result)
    assert result[0].start == at(7, 59, 55) and result[-1].end == at(8, 3, 20)
    assert sorted(a for w in result for a in w.alarm_ids) == sorted(f"A{i}" for i in range(20))
    assert_invariants(times, result)


def test_edges_clipped_to_business_hours() -> None:
    result = windows([at(5, 59, 50), at(6, 0, 1), at(11, 59, 59), at(12, 0, 5)])
    # 05:59:50 và 12:00:05 nằm ngoài giờ mở cửa: bỏ; hai lần trong giờ vẫn có clip.
    assert [a for w in result for a in w.alarm_ids] == ["A1", "A2"]
    assert result[0].start >= OPEN - timedelta(seconds=5)
    assert result[-1].end <= CLOSE + timedelta(seconds=10)


def test_rerun_only_cuts_uncovered_parts() -> None:
    first = windows([at(8, 0)])
    covered = [(w.start, w.end) for w in first]
    # Sự kiện lên cloud muộn, sát clip cũ: chỉ cắt phần chưa phủ.
    times = [at(8, 0), at(8, 0, 20)]
    result = windows(times, covered=covered)
    assert [(w.start, w.end) for w in result] == [(at(8, 0, 10), at(8, 0, 30))]
    assert_invariants(times, result, covered)
    # Chạy lại lần nữa khi mọi thứ đã có clip: không có gì mới.
    assert windows(times, covered=covered + [(w.start, w.end) for w in result]) == []


def test_random_detections_keep_invariants() -> None:
    rng = random.Random(7)
    for _ in range(50):
        times = sorted(OPEN + timedelta(seconds=rng.randint(-60, 6 * 3600 + 60)) for _ in range(rng.randint(1, 80)))
        result = windows(times)
        assert_invariants(times, result)


def test_clip_id_uses_camera_and_start() -> None:
    assert clip_id("C6N", at(8, 0, 5)) == "clip-C6N-20261215-080005"
