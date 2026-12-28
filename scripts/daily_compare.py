"""Mỗi ngày một lần, bản Python 1.0.x tải lại video 07:00–07:30 rồi so với bản Swift đang dùng thật (100 FR-S18).

Chạy sau 07:30, hoặc khi Mac thức hay đăng nhập muộn hơn. Chờ bản Swift tải xong khung đó và hết hàng đợi rồi mới tải,
nên không tranh thẻ nhớ. Bản Python dùng thư mục riêng, không giám sát, không chụp ảnh, không gửi thông báo, chỉ đọc dữ liệu thật;
xong thì thoát hẳn. Kết quả ghi vào ~/Library/Logs/ezviz-monitor/so-sanh-python.txt.

Chạy bằng Python đi kèm bản 1.0.12 (có sẵn ezviz_monitor). Cài lịch: scripts/install_daily_compare.sh."""
import argparse
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
import tomllib
from datetime import datetime, timedelta, timezone
from pathlib import Path

from compare_playback import seconds, window

ZONE = timezone(timedelta(hours=7))
HOME = Path.home()
ROOT = Path(__file__).resolve().parent
STATE = HOME / "Library/Application Support/ezviz-monitor"
REPORT = HOME / "Library/Logs/ezviz-monitor/so-sanh-python.txt"
ATTEMPTS = 3  # Mac ngủ hay mất mạng giữa chừng: tải tiếp phần còn thiếu


def now() -> datetime:
    return datetime.now(ZONE)


def report(*lines: str) -> None:
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    with REPORT.open("a", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def query(sql: str, *args) -> list[tuple]:
    db = sqlite3.connect(f"{(STATE / 'state.db').as_uri()}?mode=ro", uri=True, timeout=10)
    try:
        return db.execute(sql, args).fetchall()
    finally:
        db.close()


def shadow(repo: Path) -> dict:
    """Thư mục riêng cho bản Python, cấu hình lấy từ bản thật. Video của lần so trước bị thay."""
    project = ROOT / "project"
    shutil.rmtree(project / "data", ignore_errors=True)
    project.mkdir(parents=True, exist_ok=True)
    (ROOT / "state").mkdir(exist_ok=True)
    text, n = re.subn(r"(?m)^data_dir *=.*$", 'data_dir = "data"', (repo / "config.toml").read_text(encoding="utf-8"))
    if n != 1:
        raise RuntimeError("config.toml thiếu data_dir")
    (project / "config.toml").write_text(text, encoding="utf-8")
    for link, target in ((project / ".env", repo / ".env"), (ROOT / "state/playback-slots", STATE / "playback-slots")):  # chung giới hạn luồng
        if not link.is_symlink():
            link.symlink_to(target)
    return {**os.environ, "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "PYTHONDONTWRITEBYTECODE": "1",
            "EZVIZ_MONITOR_PROJECT_DIR": str(project), "EZVIZ_MONITOR_STATE_DIR": str(ROOT / "state"), "EZVIZ_MONITOR_LOG_DIR": str(ROOT / "logs")}


def download(camera: str, day: str, video: tuple[str, str], env: dict, out: dict) -> None:
    proc = subprocess.Popen([sys.executable, "-m", "ezviz_monitor.playback", camera, day, video[0] + ":00", video[1] + ":00", "--ipc"],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, text=True)
    last = ""
    for line in proc.stdout:
        try:
            last = json.loads(line).get("message", last)
        except ValueError:
            continue
    out[camera] = (proc.wait(), last)


def wait_for_swift(day: str, start: str, cameras: int) -> bool:
    """Chờ khung cần so đã xong và không còn khung nào chờ tải. False nếu sang ngày khác hoặc quán báo nghỉ."""
    while now().strftime("%Y-%m-%d") == day and not query("SELECT 1 FROM closed_day WHERE date = ?", day):
        rows = query("SELECT window_start, status FROM playback_job WHERE date = ?", day)
        settled = sum(s == start and status in ("done", "partial", "failed") for s, status in rows)
        # Ngay trước mốc :00 và :30 thì đợi khung mới của bản Swift.
        if settled >= cameras and not any(status in ("pending", "running") for _, status in rows) and now().minute % 30 < 22:
            return True
        time.sleep(15)
    return False


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("repo", type=Path)
    parser.add_argument("--video", nargs=2, default=("07:00", "07:30"), metavar=("TỪ", "ĐẾN"))
    parser.add_argument("--trial", action="store_true", help="chạy thử ngay, không tính là lượt của hôm nay")
    a = parser.parse_args()
    day, marker = now().strftime("%Y-%m-%d"), ROOT / "last_day"
    if not a.trial and (now().strftime("%H:%M") < a.video[1] or (marker.exists() and marker.read_text().strip() == day)):
        return 0
    span = f"{a.video[0]}–{a.video[1]}"
    try:
        config = tomllib.loads((a.repo / "config.toml").read_text(encoding="utf-8"))
        data = (a.repo / config["data_dir"]).resolve()
        next(data.iterdir(), None)
    except PermissionError:
        report(f"=== {now():%d/%m/%Y %H:%M} · video {span}", "CHƯA SO ĐƯỢC: macOS chưa cho Python đọc thư mục Documents "
               "(Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Tệp và thư mục).")
        return 1
    names = [c["name"] for c in config["cameras"] if c.get("enabled", True) and c.get("auto_playback", True)]

    env = None
    result: dict = {}
    old: dict = {}
    for attempt in range(ATTEMPTS):
        if not wait_for_swift(day, a.video[0], len(names)):
            closed = bool(query("SELECT 1 FROM closed_day WHERE date = ?", day))
            report(f"=== {day} · video {span}", "BỎ QUA: " + ("quán nghỉ." if closed else "hết ngày mà bản Swift chưa tải xong khung này."))
            return 0
        env = env or shadow(a.repo)
        awake = subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())])
        threads = [threading.Thread(target=download, args=(n, day, a.video, env, result)) for n in names]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        awake.terminate()
        old = {n: window(ROOT / "project/data/playback" / n / day, seconds(a.video[0]), seconds(a.video[1])) for n in names}
        if all(code == 0 for code, _ in result.values()):
            break
        if attempt + 1 < ATTEMPTS:
            time.sleep(60)

    lines, passed, unfinished = [f"=== {now():%d/%m/%Y %H:%M} · video {span}"], True, False
    for n in names:
        x, y = old[n], window(data / "playback" / n / day, seconds(a.video[0]), seconds(a.video[1]))
        if not x["files"]:
            unfinished = True
            lines.append(f"{n}: chưa so được, bản Python không tải được ({result[n][1]})")
            continue
        good = y["covered"] >= x["covered"] * 0.99 and not y["bad"]
        passed &= good
        lines.append(f"{n}: Python {x['covered']} giây có hình ({x['files']} file, hỏng {x['bad']}) · "
                     f"Swift {y['covered']} giây có hình ({y['files']} file, hỏng {y['bad']}) · {'ĐẠT' if good else 'CHƯA ĐẠT'}")
    lines.append("KẾT QUẢ: " + ("CHƯA ĐẠT" if not passed else "chưa đủ dữ liệu để kết luận" if unfinished else "ĐẠT"))
    report(*lines)
    if not a.trial:
        marker.write_text(day)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
