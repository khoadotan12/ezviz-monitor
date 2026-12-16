"""T015: EZVIZ client với phản hồi mẫu (contracts/ezviz-api.md)."""

from __future__ import annotations

from datetime import timedelta

import httpx
import pytest

from ezviz_monitor.clock import FakeClock
from ezviz_monitor.config import Secrets
from ezviz_monitor.ezviz.client import EzvizClient, MemoryTokenStore
from ezviz_monitor.ezviz.errors import (
    AuthError,
    CameraOffline,
    CaptureFailed,
    CaptureTooFast,
    EzvizError,
    PermissionDenied,
    RateLimitError,
)
from tests.conftest import ACCESS_TOKEN, AREA, FAKE_SECRETS, FakeCloud, load_fixture

SECRETS = Secrets(FAKE_SECRETS["EZVIZ_APP_KEY"], FAKE_SECRETS["EZVIZ_APP_SECRET"])


@pytest.fixture
def client(clock: FakeClock, cloud: FakeCloud) -> EzvizClient:
    return EzvizClient(SECRETS, MemoryTokenStore(), clock, httpx.Client())


def test_token_from_base_then_area_domain(client: EzvizClient, cloud: FakeCloud) -> None:
    devices = client.device_list()
    assert client.area_domain == AREA
    assert cloud.token_calls == 1
    assert [d.serial for d in devices] == ["SERIALC6N", "SERIALH3C"]
    assert devices[0].name == "Cửa trước" and devices[0].model == "CS-C6N" and devices[0].online
    assert devices[1].is_encrypt == 1
    client.device_list()
    assert cloud.token_calls == 1  # token được dùng lại


def test_endpoints_parse(client: EzvizClient, cloud: FakeCloud, clock: FakeClock) -> None:
    info = client.device_info("SERIALC6N")
    assert info.model == "CS-C6N" and info.status == 1
    status = client.device_status("SERIALC6N")
    assert (status.disk_num, status.disk_state, status.cloud_status) == (1, "0", -2)
    assert client.capture("SERIALC6N").startswith("https://pics.example/capture.jpg")
    client.encrypt_off("SERIALH3C", "ABCDEF")
    assert "m3u8" in client.live_address("SERIALC6N", 1, 2, 2, "2026-12-15 08:00:00", "2026-12-15 08:01:00")
    cloud.add_alarm("SERIALH3C", "2026-12-15T21:00:00", alarm_type=10002, name="Motion detection")
    cloud.add_alarm("SERIALH3C", "2026-12-15T21:30:00", encrypted=True)
    alarms = client.alarm_list("SERIALH3C", clock.now_ms() - 3 * 3600_000, clock.now_ms())
    assert [a.alarm_time_ms for a in alarms] == sorted(a.alarm_time_ms for a in alarms)
    assert alarms[0].alarm_type == 10002 and alarms[0].alarm_name == "Motion detection"
    assert alarms[1].image_encrypted


def test_fixture_alarm_list_shape() -> None:
    sample = load_fixture("alarm_list.json")["data"][1]
    assert sample["isEncrypt"] == 1 and "isEncrypted=1" in sample["alarmPicUrl"]


def test_alarm_list_reads_all_pages(client: EzvizClient, cloud: FakeCloud, clock: FakeClock) -> None:
    for i in range(120):
        cloud.add_alarm("SERIALC6N", clock.now() - timedelta(seconds=3600 - i * 10))
    alarms = client.alarm_list("SERIALC6N", clock.now_ms() - 2 * 3600_000, clock.now_ms())
    assert len(alarms) == 120
    assert len({a.alarm_id for a in alarms}) == 120


def test_token_expired_refreshes_once(client: EzvizClient, cloud: FakeCloud) -> None:
    client.device_list()
    cloud.next_codes["/api/lapp/device/list"] = ["10002"]
    client.device_list()
    assert cloud.token_calls == 2
    cloud.next_codes["/api/lapp/device/list"] = ["10002", "10002"]
    with pytest.raises(EzvizError):
        client.device_list()  # chỉ thử lại đúng 1 lần
    assert cloud.token_calls == 3


@pytest.mark.parametrize(
    "code, exc",
    [("10001", AuthError), ("10017", AuthError), ("10030", AuthError), ("10005", AuthError),
     ("10006", RateLimitError), ("10007", RateLimitError), ("10029", RateLimitError), ("60048", RateLimitError),
     ("20007", CameraOffline), ("20008", CaptureTooFast), ("60017", CaptureFailed), ("10051", PermissionDenied),
     ("49999", EzvizError)],
)
def test_error_mapping(client: EzvizClient, cloud: FakeCloud, code: str, exc: type) -> None:
    client.device_list()
    cloud.next_codes["/api/lapp/device/capture"] = [code]
    with pytest.raises(exc) as err:
        client.capture("SERIALC6N")
    assert err.value.code == code
    assert err.value.message  # thông điệp tiếng Việt
    assert ACCESS_TOKEN not in str(err.value)


def test_wrong_key_on_token(clock: FakeClock, cloud: FakeCloud) -> None:
    cloud.next_codes["/api/lapp/token/get"] = ["10030"]
    client = EzvizClient(SECRETS, MemoryTokenStore(), clock, httpx.Client())
    with pytest.raises(AuthError) as err:
        client.device_list()
    assert "không khớp" in err.value.message


def test_rate_limit_backoff_blocks_calls(client: EzvizClient, cloud: FakeCloud, clock: FakeClock) -> None:
    client.device_list()
    cloud.next_codes["/api/lapp/device/list"] = ["10029"]
    with pytest.raises(RateLimitError):
        client.device_list()
    with pytest.raises(RateLimitError):
        client.device_list()  # đang backoff, không gọi API
    clock.advance(client.backoff_seconds + 1)
    assert client.device_list()
