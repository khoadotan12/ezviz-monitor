"""T105 (002): lệnh `serve` — JSON Lines, lệnh từ app, dừng khi mất app."""

from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

from ezviz_monitor.lock import ProcessLock
from ezviz_monitor.serve import JsonOut, Server
from tests.conftest import FAKE_SECRETS, FakeCloud


class Pipe(io.TextIOBase):
    """stdin giả: app ghi lệnh, đóng thì reader thấy EOF."""

    def __init__(self) -> None:
        self.lines: list[str] = []
        self.cond = threading.Condition()
        self.closed_flag = False

    def put(self, obj: dict) -> None:
        with self.cond:
            self.lines.append(json.dumps(obj) + "\n")
            self.cond.notify_all()

    def close_input(self) -> None:
        with self.cond:
            self.closed_flag = True
            self.cond.notify_all()

    def __iter__(self):
        while True:
            with self.cond:
                while not self.lines and not self.closed_flag:
                    self.cond.wait(0.05)
                if self.lines:
                    line = self.lines.pop(0)
                else:
                    return
            yield line


def run_server(project: Path, cloud: FakeCloud, clock, mac, tmp_path: Path):
    out = io.StringIO()
    stdin = Pipe()
    server = Server(project, JsonOut(out), clock, mac_runner=mac)
    result: dict = {}
    thread = threading.Thread(target=lambda: result.setdefault("rc", server.run(stdin, tick_seconds=0.05,
                                                                                  lock_file=tmp_path / "run.lock")))
    thread.start()
    return server, stdin, out, thread, result


def messages(out: io.StringIO) -> list[dict]:
    return [json.loads(line) for line in out.getvalue().splitlines() if line.strip()]


def wait_for(out: io.StringIO, pred, timeout: float = 10.0) -> dict:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        for m in messages(out):
            if pred(m):
                return m
        time.sleep(0.02)
    raise AssertionError(f"không thấy message mong đợi; đã có: {[m['type'] for m in messages(out)]}")


def test_hello_state_capture_and_eof(project: Path, cloud: FakeCloud, clock, mac, tmp_path: Path) -> None:
    server, stdin, out, thread, result = run_server(project, cloud, clock, mac, tmp_path)
    hello = wait_for(out, lambda m: m["type"] == "hello")
    assert hello["pid"] == os.getpid()
    state = wait_for(out, lambda m: m["type"] == "state")
    assert [c["name"] for c in state["cameras"]] == ["C6N", "H3C"]
    assert state["mode"] == "after_hours" and state["started_at"]
    stdin.put({"id": "1", "cmd": "capture_now", "camera": "H3C"})
    res = wait_for(out, lambda m: m.get("type") == "result" and m.get("id") == "1")
    assert res["ok"] and res["data"]["image"].startswith("snapshots/H3C/")
    stdin.put({"id": "2", "cmd": "capture_now", "camera": "NOPE"})
    res = wait_for(out, lambda m: m.get("type") == "result" and m.get("id") == "2")
    assert not res["ok"] and "NOPE" in res["error"]
    stdin.put({"id": "3", "cmd": "bogus"})
    assert not wait_for(out, lambda m: m.get("id") == "3")["ok"]
    stdin.close_input()  # app mất
    thread.join(10)
    assert not thread.is_alive() and result["rc"] == 0
    assert messages(out)[-1]["type"] == "stopped"
    text = out.getvalue()
    for secret in FAKE_SECRETS.values():
        assert secret not in text


def test_shutdown_command(project: Path, cloud: FakeCloud, clock, mac, tmp_path: Path) -> None:
    server, stdin, out, thread, result = run_server(project, cloud, clock, mac, tmp_path)
    wait_for(out, lambda m: m["type"] == "state")
    stdin.put({"cmd": "shutdown"})
    thread.join(10)
    assert result["rc"] == 0 and messages(out)[-1]["type"] == "stopped"


def test_locked_reports_fatal(project: Path, cloud: FakeCloud, clock, mac, tmp_path: Path) -> None:
    with ProcessLock(tmp_path / "run.lock"):
        server, stdin, out, thread, result = run_server(project, cloud, clock, mac, tmp_path)
        thread.join(10)
    fatal = next(m for m in messages(out) if m["type"] == "fatal")
    assert fatal["code"] == "locked" and result["rc"] == 4


def test_bad_config_reports_fatal(project: Path, cloud: FakeCloud, clock, mac, tmp_path: Path) -> None:
    (project / "config.toml").write_text("retention_days = 0\n", encoding="utf-8")
    server, stdin, out, thread, result = run_server(project, cloud, clock, mac, tmp_path)
    thread.join(10)
    fatal = next(m for m in messages(out) if m["type"] == "fatal")
    assert fatal["code"] == "config" and result["rc"] == 2


def test_real_process_exits_when_stdin_closes(project: Path, tmp_path: Path) -> None:
    """Tiến trình thật: app đóng stdin → backend thoát ≤ 10 giây (không sót tiến trình)."""
    env = {**os.environ, "EZVIZ_MONITOR_PROJECT_DIR": str(project)}
    # Trỏ API về địa chỉ không tồn tại để không gọi mạng thật.
    with open(project / ".env", "a", encoding="utf-8") as fh:
        fh.write("EZVIZ_API_BASE=http://127.0.0.1:9\n")
    proc = subprocess.Popen([sys.executable, "-m", "ezviz_monitor", "serve"], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, text=True)
    assert proc.stdout is not None and proc.stdin is not None
    first = json.loads(proc.stdout.readline())
    assert first["type"] == "hello"
    proc.stdin.close()
    started = time.monotonic()
    rc = proc.wait(timeout=15)
    assert rc == 0 and time.monotonic() - started < 10
    rest = [json.loads(line) for line in proc.stdout.read().splitlines() if line.strip()]
    assert rest[-1]["type"] == "stopped"
