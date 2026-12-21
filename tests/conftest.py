"""Fixture dùng chung: đồng hồ giả, project tạm, cloud EZVIZ giả, Telegram giả, thông báo macOS giả."""

from __future__ import annotations

import json
import urllib.parse
from collections import defaultdict
from datetime import datetime
from pathlib import Path
from typing import Any

import httpx
import pytest
import respx

from ezviz_monitor.clock import FakeClock, dt_to_ms
from ezviz_monitor.logging_setup import clear_secrets

FIXTURES = Path(__file__).parent / "fixtures" / "ezviz"
API_BASE = "https://open.ezvizlife.com"
AREA = "https://isgpopen.ezvizlife.com"

# Secret giả: dễ tìm khi quét (SC-007).
FAKE_SECRETS = {
    "EZVIZ_APP_KEY": "FAKEAPPKEY1234abcd",
    "EZVIZ_APP_SECRET": "FAKESECRET5678wxyz",
    "TELEGRAM_BOT_TOKEN": "123456:FAKEBOTTOKENzzzz",
    "TELEGRAM_CHAT_ID": "987654321",
}
ACCESS_TOKEN = "at.FAKEACCESSTOKEN0001"
PIC_TOKEN = "PICTOKEN123"

CONFIG_TOML = """\
data_dir = "data"
retention_days = 30

[schedule]
open_start = "06:00"
open_end = "12:00"
alarm_poll_seconds = 60
status_poll_seconds = 120

[abnormal]
alarm_types = "all"
notify_group_seconds = 60

[clips]
enabled = false

[playback]
auto = false  # test 005 bật riêng

[[cameras]]
name = "C6N"
serial = "SERIALC6N"
door = true
door_description = "Cửa chính"

[[cameras]]
name = "H3C"
serial = "SERIALH3C"
"""


def load_fixture(name: str) -> Any:
    return json.loads((FIXTURES / name).read_text(encoding="utf-8"))


def write_env(project: Path, **overrides: str) -> None:
    values = {**FAKE_SECRETS, **overrides}
    project.joinpath(".env").write_text("".join(f"{k}={v}\n" for k, v in values.items()), encoding="utf-8")


@pytest.fixture(autouse=True)
def _isolate(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("EZVIZ_MONITOR_STATE_DIR", str(tmp_path / "state"))
    monkeypatch.setenv("EZVIZ_MONITOR_LOG_DIR", str(tmp_path / "logs"))
    clear_secrets()


@pytest.fixture
def clock() -> FakeClock:
    return FakeClock("2026-12-15T22:00:00")


@pytest.fixture
def project(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    root = tmp_path / "project"
    root.mkdir()
    write_env(root)
    (root / "config.toml").write_text(CONFIG_TOML, encoding="utf-8")
    monkeypatch.setenv("EZVIZ_MONITOR_PROJECT_DIR", str(root))
    return root


class MacRecorder:
    def __init__(self) -> None:
        self.calls: list[list[str]] = []

    def __call__(self, argv: list[str], **kwargs: Any) -> None:
        self.calls.append(argv)

    @property
    def titles(self) -> list[str]:
        return [argv[3] for argv in self.calls]


class FakeCloud:
    """EZVIZ cloud + host ảnh + Telegram giả, chạy bằng respx."""

    def __init__(self, clock: FakeClock) -> None:
        self.clock = clock
        self.devices: list[dict[str, Any]] = [dict(d) for d in load_fixture("device_list.json")["data"]]
        self.alarms: dict[str, list[dict[str, Any]]] = defaultdict(list)
        self.alarm_requests: list[dict[str, str]] = []
        self.token_calls = 0
        self.network_down = False
        self.broken_pics: set[str] = set()
        self.telegram: list[tuple[str, dict[str, Any]]] = []
        self.telegram_status = 200
        self.telegram_down = False
        self.next_codes: dict[str, list[str]] = defaultdict(list)  # path → mã lỗi trả lần tới
        self._n = 0

    # ------------------------------------------------------------ dữ liệu

    def add_alarm(
        self, serial: str, when: datetime | str, alarm_type: int = 10010, name: str = "Che ống kính",
        pic: bool = True, encrypted: bool = False, alarm_id: str | None = None,
    ) -> str:
        if isinstance(when, str):
            when = datetime.fromisoformat(when).replace(tzinfo=self.clock.tz)
        self._n += 1
        alarm_id = alarm_id or f"AL{self._n:05d}"
        url = ""
        if pic:
            url = f"https://pics.example/{alarm_id}.jpg?Expires=1&token={PIC_TOKEN}"
            if encrypted:
                url += "&isEncrypted=1"
        self.alarms[serial].append(
            {
                "alarmId": alarm_id,
                "alarmName": name,
                "alarmType": alarm_type,
                "alarmTime": dt_to_ms(when),
                "channelNo": 1,
                "isEncrypt": 1 if encrypted else 0,
                "deviceSerial": serial,
                "alarmPicUrl": url,
            }
        )
        return alarm_id

    def set_online(self, serial: str, online: bool) -> None:
        for d in self.devices:
            if d["deviceSerial"] == serial:
                d["status"] = 1 if online else 0

    def telegram_methods(self) -> list[str]:
        return [m for m, _ in self.telegram]

    def telegram_texts(self) -> list[str]:
        out = []
        for _, data in self.telegram:
            if data.get("media"):
                media = json.loads(data["media"])
                out.append(str(media[0].get("caption", "")))
            else:
                out.append(str(data.get("text") or data.get("caption") or ""))
        return out

    # ------------------------------------------------------------ handler

    @staticmethod
    def _form(request: httpx.Request) -> dict[str, str]:
        ctype = request.headers.get("content-type", "")
        if "multipart" in ctype:
            text = request.content.decode("utf-8", errors="replace")
            fields = {}
            for part in text.split("--")[1:]:
                if 'name="' in part and "filename=" not in part:
                    name = part.split('name="', 1)[1].split('"', 1)[0]
                    value = part.split("\r\n\r\n", 1)[1].rsplit("\r\n", 1)[0] if "\r\n\r\n" in part else ""
                    fields[name] = value
            return fields
        return dict(urllib.parse.parse_qsl(request.content.decode()))

    def _check(self, request: httpx.Request) -> httpx.Response | None:
        if self.network_down:
            raise httpx.ConnectError("network down", request=request)
        path = request.url.path
        if self.next_codes.get(path):
            code = self.next_codes[path].pop(0)
            return httpx.Response(200, json={"code": code, "msg": "fake error"})
        if path != "/api/lapp/token/get" and self._form(request).get("accessToken") != ACCESS_TOKEN:
            return httpx.Response(200, json={"code": "10002", "msg": "accessToken expired"})
        return None

    def token(self, request: httpx.Request) -> httpx.Response:
        if self.network_down:
            raise httpx.ConnectError("network down", request=request)
        if self.next_codes.get(request.url.path):
            return httpx.Response(200, json={"code": self.next_codes[request.url.path].pop(0), "msg": "x"})
        self.token_calls += 1
        body = load_fixture("token_get.json")
        body["data"]["expireTime"] = self.clock.now_ms() + 7 * 24 * 3600 * 1000
        return httpx.Response(200, json=body)

    def device_list(self, request: httpx.Request) -> httpx.Response:
        return self._check(request) or httpx.Response(
            200, json={"code": "200", "page": {"total": len(self.devices)}, "data": self.devices}
        )

    def alarm_list(self, request: httpx.Request) -> httpx.Response:
        err = self._check(request)
        if err:
            return err
        form = self._form(request)
        self.alarm_requests.append(form)
        start, end = int(form["startTime"]), int(form["endTime"])
        rows = sorted(
            (a for a in self.alarms[form["deviceSerial"]] if start <= a["alarmTime"] <= end),
            key=lambda a: -a["alarmTime"],
        )
        page, size = int(form["pageStart"]), int(form["pageSize"])
        chunk = rows[page * size : (page + 1) * size]
        return httpx.Response(200, json={"code": "200", "page": {"total": len(rows), "page": page}, "data": chunk})

    def simple(self, fixture: str):
        def handler(request: httpx.Request) -> httpx.Response:
            return self._check(request) or httpx.Response(200, json=load_fixture(fixture))

        return handler

    def picture(self, request: httpx.Request) -> httpx.Response:
        if self.network_down:
            raise httpx.ConnectError("network down", request=request)
        alarm_id = request.url.path.rsplit("/", 1)[-1].removesuffix(".jpg")
        if alarm_id in self.broken_pics:
            return httpx.Response(500)
        return httpx.Response(200, content=b"\xff\xd8\xff\xe0FAKEJPEG-" + alarm_id.encode())

    def telegram_handler(self, request: httpx.Request) -> httpx.Response:
        if self.telegram_down:
            raise httpx.ConnectError("telegram down", request=request)
        method = request.url.path.rsplit("/", 1)[-1]
        self.telegram.append((method, self._form(request)))
        if self.telegram_status != 200:
            return httpx.Response(self.telegram_status, json={"ok": False, "description": "Unauthorized"})
        if method == "getUpdates":
            return httpx.Response(200, json={"ok": True, "result": [
                {"update_id": 1, "message": {"chat": {"id": 987654321}, "text": "/start"}}]})
        return httpx.Response(200, json={"ok": True, "result": {}})

    def install(self, router: respx.MockRouter) -> None:
        router.post(f"{API_BASE}/api/lapp/token/get").mock(side_effect=self.token)
        router.post(f"{AREA}/api/lapp/device/list").mock(side_effect=self.device_list)
        router.post(f"{AREA}/api/lapp/alarm/device/list").mock(side_effect=self.alarm_list)
        router.post(f"{AREA}/api/lapp/device/info").mock(side_effect=self.simple("device_info.json"))
        router.post(f"{AREA}/api/lapp/device/status/get").mock(side_effect=self.simple("device_status.json"))
        router.post(f"{AREA}/api/lapp/device/capture").mock(side_effect=self.simple("capture.json"))
        router.post(f"{AREA}/api/lapp/device/encrypt/off").mock(side_effect=self.simple("encrypt_off.json"))
        router.post(f"{AREA}/api/lapp/v2/live/address/get").mock(side_effect=self.simple("live_address.json"))
        router.get(url__startswith="https://pics.example/").mock(side_effect=self.picture)
        router.post(url__regex=r"https://api\.telegram\.org/bot.+/\w+").mock(side_effect=self.telegram_handler)


@pytest.fixture
def cloud(clock: FakeClock):
    fake = FakeCloud(clock)
    with respx.mock(assert_all_called=False) as router:
        fake.install(router)
        yield fake


@pytest.fixture
def mac() -> MacRecorder:
    return MacRecorder()


@pytest.fixture
def make_app(project: Path, clock: FakeClock, cloud: FakeCloud, mac: MacRecorder):
    """Tạo App mới trên cùng project và state (giống khởi động lại tiến trình)."""
    from ezviz_monitor.app import build_app, register_jobs

    apps = []

    def factory(register: bool = True, playback_runner=None):
        from ezviz_monitor.monitor.auto_playback import InlineExecutor

        app = build_app(project, clock=clock, http=httpx.Client(), mac_runner=mac,
                        playback_runner=playback_runner or _no_video, playback_executor=InlineExecutor())
        if register:
            register_jobs(app)
        apps.append(app)
        return app

    yield factory
    for app in apps:
        app.daily.stop()
        app.auto_playback.stop(timeout=1)
        app.state.close()


def _no_video(camera, start, end, folder, ctx):  # noqa: ANN001
    raise AssertionError("test này không được tải video thẻ nhớ")


def read_events(project: Path) -> list[dict[str, Any]]:
    path = project / "data" / "events.jsonl"
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]
