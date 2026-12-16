"""LaunchAgent (R9, FR-001, FR-003, FR-038): tạo plist, bật/tắt bằng launchctl, kiểm tra quyền ghi (TCC)."""

from __future__ import annotations

import os
import plistlib
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Callable

LABEL = "com.local.ezviz-monitor"
APP_NAME = "EZVIZ Monitor"
ICON_NAME = "EZVIZ-Monitor"
LSREGISTER = Path(
    "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
)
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
        # Login Items trong System Settings hiện tên và icon của app bundle thay cho "python3.11".
        "AssociatedBundleIdentifiers": [LABEL],
        "EnvironmentVariables": {"PATH": PATH_ENV, "EZVIZ_MONITOR_PROJECT_DIR": str(project)},
        "StandardOutPath": str(log_dir / "agent.out.log"),
        "StandardErrorPath": str(log_dir / "agent.err.log"),
    }


def app_bundle_path() -> Path:
    return Path.home() / "Applications" / f"{APP_NAME}.app"


def build_app_bundle(project: Path, data_dir: Path, dest: Path | None = None, register: bool = True) -> Path:
    """Tạo `EZVIZ Monitor.app` mang icon `assets/EZVIZ-Monitor.icns`; mở app thì mở thư mục dữ liệu."""
    from ezviz_monitor import __version__

    dest = dest or app_bundle_path()
    tmp = dest.with_name(dest.name + ".tmp")
    shutil.rmtree(tmp, ignore_errors=True)
    (tmp / "Contents/MacOS").mkdir(parents=True)
    (tmp / "Contents/Resources").mkdir(parents=True)
    info = {
        "CFBundleIdentifier": LABEL,
        "CFBundleName": APP_NAME,
        "CFBundleDisplayName": APP_NAME,
        "CFBundleExecutable": "ezviz-monitor",
        "CFBundlePackageType": "APPL",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleShortVersionString": __version__,
        "CFBundleVersion": __version__,
        "LSUIElement": True,
    }
    icon = project / "assets" / f"{ICON_NAME}.icns"
    if icon.exists():
        shutil.copyfile(icon, tmp / "Contents/Resources" / f"{ICON_NAME}.icns")
        info["CFBundleIconFile"] = ICON_NAME
    with open(tmp / "Contents/Info.plist", "wb") as fh:
        plistlib.dump(info, fh)
    exe = tmp / "Contents/MacOS/ezviz-monitor"
    exe.write_text(f'#!/bin/sh\nexec /usr/bin/open "{data_dir}"\n', encoding="utf-8")
    exe.chmod(0o755)
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.rmtree(dest, ignore_errors=True)
    tmp.rename(dest)
    if register and LSREGISTER.exists():
        subprocess.run([str(LSREGISTER), "-f", str(dest)], capture_output=True, check=False)
    return dest


def remove_app_bundle() -> bool:
    path = app_bundle_path()
    if path.exists():
        if LSREGISTER.exists():
            subprocess.run([str(LSREGISTER), "-u", str(path)], capture_output=True, check=False)
        shutil.rmtree(path)
        return True
    return False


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
    remove_app_bundle()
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


# ---------------------------------------------------------------- chuyển sang app macOS (002 FR-108)

GUI_BUNDLE_ID = "com.local.ezviz-monitor.app"


def is_helper_app(path: Path) -> bool:
    """True chỉ khi `path` đúng là app phụ do lệnh setup/install của bản 001 tạo (mở thư mục dữ liệu)."""
    info_path = path / "Contents/Info.plist"
    exe = path / "Contents/MacOS/ezviz-monitor"
    try:
        info = plistlib.loads(info_path.read_bytes())
        script = exe.read_text(encoding="utf-8")
    except (OSError, plistlib.InvalidFileException, UnicodeDecodeError):
        return False
    return (
        info.get("CFBundleIdentifier") == LABEL
        and info.get("CFBundleExecutable") == "ezviz-monitor"
        and script.startswith("#!/bin/sh")
        and "/usr/bin/open" in script
        and len(script) < 512
    )


def launchagent_status() -> dict:
    return {
        "installed": plist_path().exists(),
        "loaded": is_loaded(),
        "running": is_running(),
        "helper_app": is_helper_app(app_bundle_path()),
    }


def migrate_launchagent(backup_dir: Path, wait_seconds: float = 10.0) -> dict:
    """Gỡ LaunchAgent cũ để nó không tranh chạy với app hay tự khởi động lại giám sát.

    Không đụng `.env`, `config.toml`, `data/`. Plist được chuyển (không xoá) ra ngoài `~/Library/LaunchAgents`.
    """
    import time as _time
    from datetime import datetime as _dt

    result: dict = {"ok": True, "stopped": False, "backup": None, "helper_app_removed": False}
    if is_loaded():
        _launchctl("bootout", f"{_domain()}/{LABEL}")
        deadline = _time.monotonic() + wait_seconds
        while is_loaded() and _time.monotonic() < deadline:
            _time.sleep(0.2)
        result["stopped"] = not is_loaded()
        if is_loaded():
            result["ok"] = False
            result["error"] = "launchctl chưa gỡ được LaunchAgent; thử lại hoặc đăng xuất rồi đăng nhập lại"
            return result
    path = plist_path()
    if path.exists():
        backup_dir.mkdir(parents=True, exist_ok=True)
        dest = backup_dir / f"{LABEL}.{_dt.now():%Y%m%d-%H%M%S}.plist.bak"
        shutil.move(str(path), dest)
        result["backup"] = str(dest)
    if is_helper_app(app_bundle_path()):
        remove_app_bundle()
        result["helper_app_removed"] = True
    return result


def gui_app_installed() -> bool:
    """App macOS (002) đã được cài trong /Applications hoặc ~/Applications chưa."""
    for root in (Path("/Applications"), Path.home() / "Applications"):
        info = root / f"{APP_NAME}.app/Contents/Info.plist"
        try:
            if plistlib.loads(info.read_bytes()).get("CFBundleIdentifier") == GUI_BUNDLE_ID:
                return True
        except (OSError, plistlib.InvalidFileException):
            continue
    return False
