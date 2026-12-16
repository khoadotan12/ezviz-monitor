"""T088: thẻ nhớ và ổ đĩa (US5, FR-013, FR-014, FR-039)."""

from __future__ import annotations

import shutil
from collections import namedtuple
from pathlib import Path

from ezviz_monitor.ezviz.client import DeviceStatus
from tests.conftest import read_events


def sd_records(project: Path) -> list[dict]:
    return [r for r in read_events(project)
            if r["type"] == "status" and r["status_kind"] in ("no_sd", "sd_error", "sd_ok")]


def make(make_app, statuses: dict[str, DeviceStatus]):
    app = make_app(register=False)
    app.health.check_online()
    app.client.device_status = lambda serial, channel=1: statuses[serial]
    return app


def test_sd_transitions_record_and_notify_once(make_app, clock, project: Path, mac) -> None:
    clock.set("2026-12-15T22:00:00")  # ngoài giờ
    ok = DeviceStatus(1, "0", -1)
    statuses = {"SERIALC6N": ok, "SERIALH3C": ok}
    app = make(make_app, statuses)
    assert app.health.check_sd() == []  # lần đầu bình thường: không ghi, không báo
    assert app.state.get_camera_state("SERIALC6N")["disk_ok"] == 1

    statuses["SERIALC6N"] = DeviceStatus(0, "", -1)
    statuses["SERIALH3C"] = DeviceStatus(1, "2", -1)
    before = len(mac.calls)
    app.health.check_sd()
    app.health.check_sd()  # không báo lặp
    recs = {r["camera"]: r for r in sd_records(project)}
    assert recs["C6N"]["status_kind"] == "no_sd" and recs["C6N"]["abnormal"] is True
    assert recs["H3C"]["status_kind"] == "sd_error" and recs["H3C"]["abnormal"] is True
    titles = mac.titles[before:]
    assert len(titles) == 2
    assert any("H3C: thẻ nhớ lỗi (chưa format)" in t for t in titles)
    assert any("C6N: không có thẻ nhớ" in t for t in titles)

    statuses["SERIALC6N"] = ok
    app.health.check_sd()
    last = sd_records(project)[-1]
    assert last["camera"] == "C6N" and last["status_kind"] == "sd_ok" and last["abnormal"] is False
    assert "thẻ nhớ bình thường trở lại" in mac.titles[-1]
    assert len(sd_records(project)) == 3


def test_sd_error_in_business_hours_not_abnormal(make_app, clock, project: Path) -> None:
    clock.set("2026-12-15T08:00:00")
    app = make(make_app, {"SERIALC6N": DeviceStatus(1, "1", -1), "SERIALH3C": DeviceStatus(-1, "", -1)})
    app.health.check_sd()
    [rec] = sd_records(project)  # H3C không báo trạng thái thẻ (-1): bỏ qua
    assert rec["camera"] == "C6N" and rec["status_kind"] == "sd_error" and rec["abnormal"] is False


def test_offline_camera_not_checked(make_app, cloud, clock, project: Path) -> None:
    cloud.set_online("SERIALH3C", False)
    calls: list[str] = []
    app = make_app(register=False)
    app.health.check_online()

    def status(serial, channel=1):  # noqa: ANN001
        calls.append(serial)
        return DeviceStatus(0, "", -1)

    app.client.device_status = status
    app.health.check_sd()
    assert calls == ["SERIALC6N"]


def test_disk_space_alert_at_most_once_a_day(make_app, clock, mac, monkeypatch) -> None:
    usage = namedtuple("usage", "total used free")
    monkeypatch.setattr(shutil, "disk_usage", lambda p: usage(100, 99, int(1.5 * 1024**3)))
    app = make_app(register=False)
    assert app.health.check_disk_space() is True
    assert app.health.check_disk_space() is False
    assert "Ổ đĩa Mac chỉ còn 1.5 GB" in mac.titles[-1]
    clock.advance(hours=24)
    assert app.health.check_disk_space() is True
    monkeypatch.setattr(shutil, "disk_usage", lambda p: usage(100, 1, 50 * 1024**3))
    clock.advance(hours=24)
    assert app.health.check_disk_space() is False
