"""T068, T093: quét secret (SC-007) sau bắt kịp, poll, test-notify, `alarms --raw`, clip và tin tổng kết."""

from __future__ import annotations

import logging
import shutil
from pathlib import Path

from ezviz_monitor import cli
from ezviz_monitor.logging_setup import setup_logging
from tests.conftest import ACCESS_TOKEN, FAKE_SECRETS, PIC_TOKEN, FakeCloud
from tests.integration.clip_helpers import add_person
from tests.integration.helpers import run_for, start


def test_no_secret_in_data_logs_or_messages(make_app, cloud: FakeCloud, clock, project: Path, tmp_path: Path,
                                            capsys, monkeypatch) -> None:
    setup_logging(tmp_path / "logs")
    app = make_app()
    cloud.add_alarm("SERIALH3C", "2026-12-15T21:30:00")
    cloud.broken_pics.add(cloud.add_alarm("SERIALH3C", "2026-12-15T21:40:00"))
    start(app)
    cloud.add_alarm("SERIALH3C", "2026-12-15T22:00:30")
    run_for(app, clock, 180)
    monkeypatch.setattr("ezviz_monitor.notify.macos.subprocess.run", lambda *a, **k: None)
    assert cli.main(["test-notify"]) == 0
    assert cli.main(["alarms", "--camera", "H3C", "--since", "2h", "--raw"]) == 0

    # Job buổi sáng: URL phát lại có token, ffmpeg không mở được → lỗi được ghi log; rồi tin tổng kết.
    if shutil.which("ffmpeg"):
        cfg = project / "config.toml"
        cfg.write_text(cfg.read_text().replace("[clips]\nenabled = false", "[clips]\nenabled = true"))
    clock.set("2026-12-16T05:00:00")
    morning = make_app(register=False)
    morning.daily.threaded = False
    add_person(morning, "2026-12-16T08:00:00+07:00", "ALSCAN1")
    morning.client.live_address = lambda *a, **k: f"http://127.0.0.1:9/playback.m3u8?token={ACCESS_TOKEN}"
    clock.set("2026-12-16T12:20:00")
    morning.daily.tick()
    assert morning.state.get_day_job("2026-12-16", "C6N")["summary_sent_at"]
    assert cli.main(["validate-data"]) == 0
    for handler in logging.getLogger().handlers:
        handler.flush()

    secrets = [*FAKE_SECRETS.values(), ACCESS_TOKEN, PIC_TOKEN]
    haystacks = {
        "data": "\n".join(p.read_text(errors="replace") for p in (project / "data").rglob("*") if p.is_file()),
        "logs": "\n".join(p.read_text(errors="replace") for p in (tmp_path / "logs").rglob("*") if p.is_file()),
        "messages": "\n".join(str(data) for _, data in cloud.telegram)
        + "\n".join(n.text for n in app.dispatcher.sent_log + morning.dispatcher.sent_log),
        "stdout": capsys.readouterr().out,
    }
    for where, text in haystacks.items():
        for secret in secrets:
            if where == "messages" and secret == FAKE_SECRETS["TELEGRAM_CHAT_ID"]:
                continue  # chat_id là tham số bắt buộc khi gửi tới chính Telegram
            assert secret not in text, f"{secret} lộ trong {where}"
