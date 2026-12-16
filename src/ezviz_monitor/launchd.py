"""LaunchAgent (R9, FR-001, FR-003, FR-038): tạo plist, bật/tắt bằng launchctl, kiểm tra quyền ghi (TCC)."""

from __future__ import annotations

import os
import plistlib
import subprocess
import sys
import time
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Callable

LABEL = "com.local.ezviz-monitor"
PATH_ENV = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
HEARTBEAT_TIMEOUT = 90


def plist_path() -> Path:
    return Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"


def venv_python(project: Path) -> Path:
    # Dùng đường dẫn trong .venv (không resolve symlink) để Python nạp đúng môi trường ảo.
    return project / ".venv/bin/python"


def build_plist(project: Path, log_dir: Path, python: Path | None = None) -> dict:
    python = python or venv_python(project)
    return {
        "Label": LABEL,
        "ProgramArguments": [str(python), "-m", "ezviz_monitor", "run"],
        "WorkingDirectory": str(project),
        "RunAtLoad": True,
        "KeepAlive": True,
        "ThrottleInterval": 30,
        "ProcessType": "Background",
        "EnvironmentVariables": {"PATH": PATH_ENV, "EZVIZ_MONITOR_PROJECT_DIR": str(project)},
        "StandardOutPath": str(log_dir / "agent.out.log"),
        "StandardErrorPath": str(log_dir / "agent.err.log"),
    }


def _domain() -> str:
    return f"gui/{os.getuid()}"


def _launchctl(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["launchctl", *args], capture_output=True, text=True, check=False)


def write_plist(project: Path, log_dir: Path) -> Path:
    path = plist_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    log_dir.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as fh:
        plistlib.dump(build_plist(project, log_dir), fh)
    return path


def is_loaded() -> bool:
    return _launchctl("print", f"{_domain()}/{LABEL}").returncode == 0


def is_running() -> bool:
    result = _launchctl("print", f"{_domain()}/{LABEL}")
    return result.returncode == 0 and "state = running" in result.stdout


def start() -> None:
    if not plist_path().exists():
        raise FileNotFoundError("Chưa cài LaunchAgent. Chạy: uv run ezviz-monitor install")
    if is_loaded():
        _launchctl("kickstart", f"{_domain()}/{LABEL}")
        return
    result = _launchctl("bootstrap", _domain(), str(plist_path()))
    if result.returncode != 0 and not is_loaded():
        raise RuntimeError(f"launchctl bootstrap lỗi: {result.stderr.strip()}")


def stop() -> None:
    if is_loaded():
        _launchctl("bootout", f"{_domain()}/{LABEL}")


def restart() -> None:
    if is_loaded():
        _launchctl("kickstart", "-k", f"{_domain()}/{LABEL}")
    else:
        start()


def uninstall() -> bool:
    stop()
    path = plist_path()
    if path.exists():
        path.unlink()
        return True
    return False


@dataclass
class PermissionCheck:
    ok: bool
    message: str


def wait_for_heartbeat(
    data_dir: Path, since: datetime, log_dir: Path, timeout: float = HEARTBEAT_TIMEOUT,
    sleep: Callable[[float], None] = time.sleep,
) -> PermissionCheck:
    """Chờ tiến trình nền ghi `data/.heartbeat`; không thấy thì đọc log để biết lý do (U3)."""
    heartbeat = data_dir / ".heartbeat"
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if heartbeat.exists() and heartbeat.stat().st_mtime >= since.timestamp() - 1:
            return PermissionCheck(True, "Tiến trình nền ghi được vào thư mục dữ liệu")
        sleep(2)
    return diagnose(log_dir)


def diagnose(log_dir: Path) -> PermissionCheck:
    err_log = log_dir / "agent.err.log"
    tail = ""
    if err_log.exists():
        tail = "\n".join(err_log.read_text(encoding="utf-8", errors="replace").splitlines()[-40:])
    if "Operation not permitted" in tail:
        real = os.path.realpath(sys.executable)
        return PermissionCheck(
            False,
            "macOS chặn tiến trình nền ghi vào thư mục Documents.\n"
            "Cấp quyền: System Settings → Privacy & Security → Full Disk Access → bấm +, nhấn Cmd+Shift+G và dán:\n"
            f"  {real}\n"
            "Sau đó chạy: uv run ezviz-monitor restart",
        )
    last = tail.strip().splitlines()[-1] if tail.strip() else "không có lỗi nào trong log"
    return PermissionCheck(
        False,
        f"Chưa thấy tiến trình nền ghi heartbeat sau {HEARTBEAT_TIMEOUT} giây. Lỗi gần nhất: {last}\n"
        f"Xem log: {err_log} và {log_dir / 'ezviz-monitor.log'}",
    )
