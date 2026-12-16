"""T018: outbox Telegram (FR-016)."""

from __future__ import annotations

from ezviz_monitor.clock import FakeClock
from ezviz_monitor.notify.dispatcher import Notification
from tests.conftest import FakeCloud, MacRecorder


def test_sent_immediately_when_telegram_ok(make_app, cloud: FakeCloud, mac: MacRecorder) -> None:
    app = make_app()
    app.dispatcher.send(Notification("🚨 H3C · Phát hiện chuyển động", "22:31:05"))
    assert mac.titles == ["🚨 H3C · Phát hiện chuyển động"]
    assert cloud.telegram_methods() == ["sendMessage"]
    assert app.state.outbox_count("pending") == 0


def test_failure_goes_to_outbox_and_retries(make_app, cloud: FakeCloud, mac: MacRecorder, clock: FakeClock) -> None:
    app = make_app()
    cloud.telegram_down = True
    app.dispatcher.send(Notification("📴 C6N offline"))
    assert mac.titles == ["📴 C6N offline"]  # macOS vẫn hiện
    assert app.state.outbox_count("pending") == 1
    clock.advance(31)
    app.dispatcher.flush_outbox()  # vẫn lỗi
    assert app.state.outbox_count("pending") == 1
    cloud.telegram_down = False
    clock.advance(120)
    app.dispatcher.flush_outbox()
    assert app.state.outbox_count("pending") == 0
    assert cloud.telegram_methods() == ["sendMessage"]


def test_expired_messages_merged_into_one(make_app, cloud: FakeCloud, clock: FakeClock) -> None:
    app = make_app()
    cloud.telegram_down = True
    for i in range(5):
        app.dispatcher.send(Notification(f"tin {i}"))
        clock.advance(60)
    clock.advance(hours=25)
    app.dispatcher.flush_outbox()  # đánh dấu quá hạn
    assert app.state.outbox_count("expired") == 5
    cloud.telegram_down = False
    app.dispatcher.send(Notification("tin mới"))
    texts = cloud.telegram_texts()
    assert texts[0].startswith("tin mới")
    assert len(texts) == 2 and "5 thông báo" in texts[1] and "chưa gửi được" in texts[1]
    assert app.state.outbox_count("expired") == 0
