"""T017: Telegram Bot API."""

from __future__ import annotations

import json
from pathlib import Path

import httpx
import pytest

from ezviz_monitor.notify.telegram import TelegramClient, TelegramConfigError, TelegramError
from tests.conftest import FAKE_SECRETS, FakeCloud

TOKEN = FAKE_SECRETS["TELEGRAM_BOT_TOKEN"]


@pytest.fixture
def tg(cloud: FakeCloud) -> TelegramClient:
    return TelegramClient(TOKEN, "987654321", httpx.Client())


def test_methods_and_payloads(tg: TelegramClient, cloud: FakeCloud, tmp_path: Path) -> None:
    photo = tmp_path / "a.jpg"
    photo.write_bytes(b"jpeg")
    tg.send_message("xin chào")
    tg.send_photo(photo, "ảnh")
    tg.send_media_group([photo, photo], "nhiều ảnh")
    assert tg.latest_chat_id() == "987654321"
    assert cloud.telegram_methods() == ["sendMessage", "sendPhoto", "sendMediaGroup", "getUpdates"]
    assert cloud.telegram[0][1] == {"chat_id": "987654321", "text": "xin chào"}
    assert cloud.telegram[1][1]["caption"] == "ảnh"
    media = json.loads(cloud.telegram[2][1]["media"])
    assert [m["media"] for m in media] == ["attach://photo0", "attach://photo1"]
    assert media[0]["caption"] == "nhiều ảnh"


@pytest.mark.parametrize("status, text", [(401, "TELEGRAM_BOT_TOKEN"), (400, "Telegram"), (403, "TELEGRAM_CHAT_ID")])
def test_config_errors(tg: TelegramClient, cloud: FakeCloud, status: int, text: str) -> None:
    cloud.telegram_status = status
    with pytest.raises(TelegramConfigError) as err:
        tg.send_message("x")
    assert text in str(err.value)
    assert TOKEN not in str(err.value)


def test_network_error_is_transient(tg: TelegramClient, cloud: FakeCloud) -> None:
    cloud.telegram_down = True
    with pytest.raises(TelegramError) as err:
        tg.send_message("x")
    assert not isinstance(err.value, TelegramConfigError)
    assert TOKEN not in str(err.value)
