"""CLI `ezviz-monitor` (contracts/cli.md). Thông điệp tiếng Việt, không in secret."""

from __future__ import annotations

import argparse
import json
import logging
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

import httpx

from ezviz_monitor import __version__, launchd
from ezviz_monitor.clock import SystemClock, date_str, hm, iso, ms_to_dt, parse_iso
from ezviz_monitor.config import ConfigError, load_config, load_secrets, log_dir, project_dir, state_dir
from ezviz_monitor.ezviz.client import EzvizClient
from ezviz_monitor.ezviz.errors import AuthError, EzvizError
from ezviz_monitor.lock import LockHeld, ProcessLock, is_locked, read_pid
from ezviz_monitor.logging_setup import redact, redact_url, setup_logging
from ezviz_monitor.net import http_client

log = logging.getLogger("ezviz_monitor")

EXIT_OK, EXIT_ERROR, EXIT_CONFIG, EXIT_AUTH, EXIT_LOCKED, EXIT_PROBE = 0, 1, 2, 3, 4, 5


def lock_path() -> Path:
    return state_dir() / "run.lock"


# ---------------------------------------------------------------- run


def cmd_run(args: argparse.Namespace) -> int:
    from ezviz_monitor.app import build_app, open_state, register_jobs
    from ezviz_monitor.migrations import migrate_workspace
    from ezviz_monitor.monitor.daily import write_readme
    from ezviz_monitor.monitor.scheduler import write_heartbeat
    from ezviz_monitor.notify.dispatcher import purge_legacy_detection

    lock = ProcessLock(lock_path())
    lock.acquire()
    try:
        setup_logging(log_dir(), console=args.verbose)
        state = open_state(SystemClock())
        try:
            migrated = migrate_workspace(project_dir(), state, SystemClock())
        finally:
            state.close()
        if migrated:
            log.info("Cập nhật config.toml cho bản mới: %s", "; ".join(migrated))
        app = build_app(project_dir())
        purge_legacy_detection(app.state)
        log.info("ezviz-monitor %s khởi động, %d camera", __version__, len(app.config.enabled_cameras))
        # Ghi heartbeat ngay, trước bắt kịp, để `install` biết sớm tiến trình nền có quyền ghi (U3).
        write_heartbeat(app.config.data_dir, app.clock.now())
        write_readme(app.config, app.clock.tz, app.closed.for_readme())
        register_jobs(app)

        def stop(*_: object) -> None:
            app.scheduler.stop()

        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)
        try:
            app.alarms.catchup()
        except (AuthError, EzvizError, httpx.HTTPError) as exc:
            log.warning("Bắt kịp lúc khởi động lỗi: %s", exc)
            if isinstance(exc, AuthError):
                app.scheduler.on_api_error and app.scheduler.on_api_error(exc)
        try:
            app.scheduler.run_forever()
        finally:
            app.daily.stop()
            app.auto_playback.stop()
        log.info("ezviz-monitor dừng")
        return EXIT_OK
    finally:
        lock.release()


# ---------------------------------------------------------------- setup & agent


def cmd_setup(args: argparse.Namespace) -> int:
    from ezviz_monitor.setup_wizard import SetupWizard

    return SetupWizard(project_dir()).run(args.section)


def cmd_install(args: argparse.Namespace) -> int:
    project = project_dir()
    config = load_config(project)
    if launchd.gui_app_installed() and not getattr(args, "force", False):
        print("✘ App EZVIZ Monitor đã được cài và tự quản lý việc giám sát. LaunchAgent sẽ tranh chạy với app.")
        print("  Bật 'Mở khi đăng nhập' trong Settings của app thay thế, hoặc chạy lại với --force.")
        return EXIT_ERROR
    since = datetime.now().astimezone()
    if launchd.is_loaded():
        launchd.stop()
    app = launchd.build_app_bundle(project, config.data_dir)
    path = launchd.write_plist(project, log_dir())
    launchd.start()
    print(f"✔ Đã tạo {path}")
    print(f"✔ Đã tạo {app} (icon trong Login Items; mở app để xem thư mục dữ liệu)")
    print("… đang chờ tiến trình nền ghi heartbeat (tối đa 90 giây)")
    check = launchd.wait_for_heartbeat(config.data_dir, since, log_dir())
    print(("✔ " if check.ok else "✘ ") + check.message)
    return EXIT_OK if check.ok else EXIT_ERROR


def cmd_uninstall(args: argparse.Namespace) -> int:
    removed = launchd.uninstall()
    print("✔ Đã gỡ LaunchAgent và app EZVIZ Monitor." if removed else "LaunchAgent chưa được cài.")
    print("  Dữ liệu (data/), config.toml và .env vẫn giữ nguyên.")
    return EXIT_OK


def cmd_start(args: argparse.Namespace) -> int:
    launchd.start()
    print("✔ Đã bật tiến trình nền")
    return EXIT_OK


def cmd_stop(args: argparse.Namespace) -> int:
    launchd.stop()
    print("✔ Đã tắt tiến trình nền (sẽ tự chạy lại ở lần đăng nhập sau)")
    return EXIT_OK


def cmd_restart(args: argparse.Namespace) -> int:
    launchd.restart()
    print("✔ Đã khởi động lại tiến trình nền")
    return EXIT_OK


# ---------------------------------------------------------------- status


def cmd_status(args: argparse.Namespace) -> int:
    from ezviz_monitor.app import open_state
    from ezviz_monitor.status_info import clip_progress, disk_free_gb, sd_text, today_counts
    from ezviz_monitor.monitor.closed_days import ClosedDays
    from ezviz_monitor.monitor.modes import CUSTOMER_COUNT, Modes

    project = project_dir()
    config = load_config(project)
    clock = SystemClock()
    now = clock.now()
    running = is_locked(lock_path())
    pid = read_pid(lock_path()) if running else None
    state = open_state(clock)
    closed = ClosedDays(state, clock)
    open_now = Modes(config, closed.is_closed).window_for(now) == CUSTOMER_COUNT
    mode = "GIỜ MỞ CỬA" if open_now else "HÔM NAY NGHỈ" if closed.is_closed(now.date()) else "NGOÀI GIỜ"
    last_poll = state.latest_poll_at()
    cameras = []
    for cam in config.enabled_cameras:
        st = state.get_camera_state(cam.serial)
        cameras.append(
            {
                "name": cam.name,
                "door": cam.door,
                "online": None if st.get("online") is None else bool(st["online"]),
                "last_online_at": st.get("last_online_at"),
                "missing_from_account": bool(st.get("missing_from_account")),
                "sd": sd_text(st),
            }
        )
    info: dict[str, Any] = {
        "running": running,
        "pid": pid,
        "mode": "customer_count" if open_now else "after_hours",
        "last_poll_at": last_poll,
        "cameras": cameras,
        "telegram_pending": state.outbox_count("pending"),
    }
    if args.json:
        from ezviz_monitor.status_info import build_state

        full = build_state(config, clock, state)
        full.pop("type", None)
        full.update({k: v for k, v in info.items() if k != "cameras"})
        full["monitoring_pid"] = pid
        print(json.dumps(full, ensure_ascii=False, indent=2))
        return EXIT_OK
    poll_text = hm(parse_iso(last_poll)) if last_poll else "chưa có"
    print(
        f"Tiến trình: {'đang chạy (pid ' + str(pid) + ')' if running else 'không chạy'} · chế độ: {mode} · "
        f"poll cuối {poll_text}"
    )
    print("Camera   Online   Thẻ nhớ        Lần cuối online")
    for c in cameras:
        online = "?" if c["online"] is None else ("✔" if c["online"] else "✘")
        if c["missing_from_account"]:
            online = "mất khỏi tài khoản"
        last = hm(parse_iso(c["last_online_at"])) if c["last_online_at"] else "—"
        print(f"{c['name']:<8} {online:<8} {c['sd']:<14} {last}{'  (cửa)' if c['door'] else ''}")
    counts = today_counts(config.data_dir, date_str(now))
    clips = clip_progress(config, state)
    clip_text = ""
    if clips and clips["date"] == date_str(now):
        clip_text = f" · {counts['clips']} clip (xong {clips['done']}/{clips['total']})"
    print(f"Hôm nay: {counts['events']} sự kiện · {counts['business_events']} lượt trong giờ mở cửa · "
          f"{counts['snapshots']} ảnh định kỳ{clip_text} · {counts['abnormal']} bất thường")
    free = disk_free_gb(config.data_dir)
    print(f"Telegram: {info['telegram_pending']} tin chờ gửi · Dung lượng trống: "
          f"{'không đọc được' if free is None else f'{free:g} GB'} · Thẻ nhớ: API không trả dung lượng")
    if clips:
        label = {"pending": "chờ", "running": "đang cắt", "done": "xong", "partial": "dở, sẽ thử lại",
                 "fallback": "dùng ảnh thay thế"}.get(clips["status"], clips["status"])
        print(f"Clip {clips['date']} ({clips['camera']}): {clips['done']}/{clips['total']} · {label}"
              + (f" ({clips['fallback_reason']})" if clips["fallback_reason"] else ""))
    return EXIT_OK


# ---------------------------------------------------------------- tra cứu (Spike S0)


def _client() -> tuple[EzvizClient, Any]:
    from ezviz_monitor.app import open_state

    clock = SystemClock()
    secrets = load_secrets(project_dir())
    return EzvizClient(secrets, open_state(clock), clock), clock


def cmd_cameras(args: argparse.Namespace) -> int:
    client, _ = _client()
    devices = client.device_list()
    watched: dict[str, str] = {}
    try:
        watched = {c.serial: c.name for c in load_config(project_dir()).enabled_cameras}
    except ConfigError:
        pass
    print(f"Tài khoản có {len(devices)} camera (vùng {client.area_domain.replace('https://', '')}):")
    print("   #  Tên trong app          Serial        Model    Online  Mã hoá  Theo dõi")
    for i, d in enumerate(devices, start=1):
        print(
            f"  {i:>2}  {d.name[:22]:<22} {d.serial:<13} {d.model[:8]:<8} {'✔' if d.online else '✘':<7} "
            f"{'có' if d.is_encrypt else '—':<7} {watched.get(d.serial, '—')}"
        )
    return EXIT_OK


def parse_since(value: str) -> timedelta:
    match = re.fullmatch(r"(\d+)\s*([mhd])", value.strip().lower())
    if not match:
        raise ConfigError("--since", "dạng 30m, 2h hoặc 1d")
    n, unit = int(match.group(1)), match.group(2)
    return timedelta(minutes=n) if unit == "m" else timedelta(hours=n) if unit == "h" else timedelta(days=n)


def cmd_alarms(args: argparse.Namespace) -> int:
    client, clock = _client()
    camera = load_config(project_dir()).camera(args.camera)
    now = clock.now()
    alarms = client.alarm_list(camera.serial, int((now - parse_since(args.since)).timestamp() * 1000),
                               int(now.timestamp() * 1000))
    if args.raw:
        for a in alarms:
            raw = dict(a.raw)
            if "alarmPicUrl" in raw:
                raw["alarmPicUrl"] = redact_url(raw["alarmPicUrl"])
            print(redact(json.dumps(raw, ensure_ascii=False)))
        return EXIT_OK
    print(f"{len(alarms)} sự kiện của {camera.name} trong {args.since}:")
    for a in alarms:
        when = ms_to_dt(a.alarm_time_ms, clock.tz)
        print(f"  {iso(when)}  type={a.alarm_type:<6} {a.alarm_name}  ảnh: {'mã hoá' if a.image_encrypted else ('có' if a.pic_url else 'không')}")
    return EXIT_OK


def cmd_probe_capture(args: argparse.Namespace) -> int:
    client, clock = _client()
    camera = load_config(project_dir()).camera(args.camera)
    try:
        url = client.capture(camera.serial, camera.channel)
    except EzvizError as exc:
        print(f"✘ Chụp ảnh không được: {exc}")
        return EXIT_PROBE
    out = Path(tempfile.mkdtemp(prefix="ezviz-probe-")) / f"{camera.name}-{clock.now():%Y-%m-%d_%H-%M-%S}.jpg"
    with http_client(timeout=60, follow_redirects=True) as http:
        response = http.get(url)
    if response.status_code != 200 or not response.content:
        print(f"✘ Tải ảnh lỗi HTTP {response.status_code}")
        return EXIT_PROBE
    out.write_bytes(response.content)
    print(f"✔ Đã chụp ảnh: {out} ({len(response.content) // 1024} KB) — mở thử để xem có bị mã hoá không")
    return EXIT_OK


def _record_stream(url: str, seconds: int, out: Path) -> dict[str, Any]:
    """Ghi stream bằng ffmpeg; đo thời gian chờ có dữ liệu, thời lượng thực và tốc độ tải."""
    started = time.monotonic()
    proc = subprocess.Popen(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-rw_timeout", "15000000", "-i", url, "-t",
         str(seconds), "-c", "copy", str(out)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
    )
    first_data: float | None = None
    while proc.poll() is None:
        if first_data is None and out.exists() and out.stat().st_size > 0:
            first_data = time.monotonic() - started
        if time.monotonic() - started > seconds * 4 + 90:
            proc.kill()
            break
        time.sleep(0.5)
    stderr = proc.stderr.read() if proc.stderr else ""
    elapsed = time.monotonic() - started
    duration = 0.0
    if out.exists() and out.stat().st_size > 0:
        probe = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(out)],
            capture_output=True, text=True, check=False,
        )
        try:
            duration = float(probe.stdout.strip() or 0)
        except ValueError:
            duration = 0.0
    size = out.stat().st_size if out.exists() else 0
    return {
        # Đạt khi ghi được gần đủ thời lượng yêu cầu: luồng ngắt giữa chừng là chưa dùng được cho clip.
        "ok": duration >= seconds * 0.9,
        "duration": duration,
        "elapsed": elapsed,
        "first_data": first_data,
        "kbps": (size * 8 / 1000 / elapsed) if elapsed else 0,
        "error": redact(stderr.strip().splitlines()[-1]) if stderr.strip() else "",
    }


def cmd_probe_playback(args: argparse.Namespace) -> int:
    if not shutil.which("ffmpeg"):
        print("✘ Chưa có ffmpeg. Cài bằng: brew install ffmpeg")
        return EXIT_PROBE
    client, clock = _client()
    camera = load_config(project_dir()).camera(args.camera)
    start = datetime.strptime(args.at, "%Y-%m-%d %H:%M").replace(tzinfo=clock.tz) if args.at else (
        clock.now() - timedelta(minutes=30)
    )
    seconds = max(10, int(args.minutes * 60))
    status = client.device_status(camera.serial, camera.channel)
    sources = [(2, "thẻ nhớ")] + ([(3, "cloud")] if status.cloud_status == 1 else [])
    out_dir = Path(tempfile.mkdtemp(prefix="ezviz-playback-"))
    for source_type, source_name in sources:
        for protocol, proto_name in ((2, "HLS"), (4, "FLV")):
            def window(i: int) -> tuple[str, str]:
                s = start + timedelta(seconds=i * seconds)
                return s.strftime("%Y-%m-%d %H:%M:%S"), (s + timedelta(seconds=seconds)).strftime("%Y-%m-%d %H:%M:%S")

            try:
                urls = [client.live_address(camera.serial, camera.channel, protocol, source_type, *window(i))
                        for i in range(args.concurrent)]
            except EzvizError as exc:
                print(f"  ✘ {source_name}/{proto_name}: EZVIZ từ chối ({exc.code} {exc.message})")
                continue
            results: list[dict[str, Any]] = [{}] * len(urls)

            def worker(i: int, url: str, dest: Path, out: list[dict[str, Any]]) -> None:
                out[i] = _record_stream(url, seconds, dest)

            threads = [
                threading.Thread(target=worker, args=(i, u, out_dir / f"{source_type}-{protocol}-{i}.mp4", results))
                for i, u in enumerate(urls)
            ]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
            ok = [r for r in results if r.get("ok")]
            for i, r in enumerate(results, start=1):
                mark = "✔" if r.get("ok") else "✘"
                wait = f"{r['first_data']:.0f}s" if r.get("first_data") is not None else "—"
                print(
                    f"  {mark} {source_name}/{proto_name} luồng {i}: thời lượng {r.get('duration', 0):.0f}s/{seconds}s · "
                    f"mất {r.get('elapsed', 0):.0f}s · chờ có hình {wait} · {r.get('kbps', 0):.0f} kbps"
                    + (f" · lỗi: {r['error']}" if r.get("error") and not r.get("ok") else "")
                    + (" · luồng dừng sớm" if not r.get("ok") and 0 < r.get("duration", 0) < seconds * 0.9 else "")
                )
            if len(ok) == len(results):
                print(f"✔ Phát lại {source_name} qua {proto_name} ghi được bằng ffmpeg ({len(ok)} luồng cùng lúc).")
                print(f"  Gợi ý trong config.toml: [clips] enabled = true, max_concurrent = {min(2, len(ok))}")
                print(f"  File thử: {out_dir}")
                return EXIT_OK
    print("✘ Không ghi được video phát lại. Giữ clips.enabled = false (tool dùng ảnh làm dự phòng).")
    return EXIT_PROBE


def cmd_test_notify(args: argparse.Namespace) -> int:
    from ezviz_monitor.notify.macos import MacNotifier
    from ezviz_monitor.notify.telegram import TelegramClient, TelegramError

    secrets = load_secrets(project_dir(), require_ezviz=False)
    MacNotifier().notify("EZVIZ Monitor", "Thông báo thử")
    print("✔ Đã gửi thông báo macOS")
    if not secrets.telegram_configured:
        print("⚠ Chưa cấu hình Telegram (TELEGRAM_BOT_TOKEN / TELEGRAM_CHAT_ID trong .env)")
        return EXIT_CONFIG
    try:
        TelegramClient(secrets.telegram_bot_token, secrets.telegram_chat_id).send_message("🔔 EZVIZ Monitor: tin thử")
    except TelegramError as exc:
        print(f"✘ Telegram: {exc}")
        return EXIT_ERROR
    print("✔ Telegram gửi được")
    return EXIT_OK


def cmd_validate_data(args: argparse.Namespace) -> int:
    from ezviz_monitor.store.validate import validate

    from ezviz_monitor.monitor.media_retention import target_day

    config = load_config(project_dir())
    cleaned = target_day(SystemClock().now().date(), config.media_retention_days)
    report = validate(config.data_dir, cleaned_through=cleaned)
    for err in report.errors[:200]:
        print(f"✘ {err}")
    if len(report.errors) > 200:
        print(f"… và {len(report.errors) - 200} lỗi khác")
    print(
        f"{'✔ Dữ liệu hợp lệ' if report.ok else '✘ Có ' + str(len(report.errors)) + ' lỗi'}: "
        f"{report.lines} dòng, {report.records} id, {report.files} file ảnh/clip"
        + (f"; {report.expired} ảnh đã dọn (từ ngày {cleaned:%d/%m} trở về trước)" if report.expired else "")
    )
    return EXIT_OK if report.ok else EXIT_PROBE


def cmd_cleanup(args: argparse.Namespace) -> int:
    from ezviz_monitor.monitor.retention import cleanup
    from ezviz_monitor.store.events_log import EventsLog

    from ezviz_monitor.monitor.daily_cleanup import due_days
    from ezviz_monitor.monitor.media_retention import cleanup_media, target_day

    config = load_config(project_dir())
    now = SystemClock().now()
    days = due_days(config.data_dir, now.date(), config.media_retention_days)
    upto = f"từ ngày {target_day(now.date(), config.media_retention_days):%d/%m/%Y} trở về trước"
    if args.dry_run:
        result = cleanup(EventsLog(config.data_dir / "events.jsonl"), config.data_dir, now, config.retention_days,
                         dry_run=True)
        media = cleanup_media(config.data_dir, days, dry_run=True)
        print(f"(thử) Sẽ bỏ {result.lines_removed} dòng và xoá {len(result.files)} file trước ngày {result.cutoff}")
        print(f"(thử) Ảnh và video {upto}: sẽ xoá {len(media.files)} file, "
              f"{media.bytes / 1024**2:.1f} MB; bỏ qua {len(media.skipped)} file")
        for path in media.files[:20]:
            print(f"  - {path.relative_to(config.data_dir)}")
        return EXIT_OK
    if is_locked(lock_path()):
        print("Đang giám sát; app hỏi bạn trước khi dọn mỗi ngày. Muốn dọn ngay bằng lệnh: thoát app rồi chạy cleanup.")
        return EXIT_LOCKED
    with ProcessLock(lock_path()):
        result = cleanup(EventsLog(config.data_dir / "events.jsonl"), config.data_dir, now, config.retention_days)
        media = cleanup_media(config.data_dir, days)
    print(f"✔ Đã bỏ {result.lines_removed} dòng và xoá {len(result.files)} file trước ngày {result.cutoff}")
    print(f"✔ Ảnh và video {upto}: đã xoá {len(media.files)} file")
    return EXIT_OK


def cmd_migrate_config(args: argparse.Namespace) -> int:
    """Chạy migration 005 ngay (bình thường tự chạy khi bắt đầu giám sát). Chạy lại không đổi gì thêm."""
    from ezviz_monitor.app import open_state
    from ezviz_monitor.migrations import MIGRATION_005, migrate_workspace

    clock = SystemClock()
    state = open_state(clock)
    try:
        if state.migration_applied(MIGRATION_005):
            print("✔ config.toml đã được cập nhật trước đó; không đổi gì (giữ các sửa đổi sau đó của bạn).")
            return EXIT_OK
        changes = migrate_workspace(project_dir(), state, clock, dry_run=args.dry_run)
    finally:
        state.close()
    prefix = "(thử) Sẽ đổi" if args.dry_run else "✔ Đã đổi"
    print(f"{prefix}: {'; '.join(changes)}" if changes else "✔ Không cần đổi gì trong config.toml")
    return EXIT_OK


def cmd_clips(args: argparse.Namespace) -> int:
    """Chạy lại việc cắt clip của một ngày (T083, FR-031)."""
    from datetime import date

    from ezviz_monitor.app import build_app, open_state

    clock = SystemClock()
    config = load_config(project_dir())
    try:
        day = date.fromisoformat(args.date) if args.date else clock.now().date()
    except ValueError:
        print(f"✘ Ngày không hợp lệ: {args.date} (dạng YYYY-MM-DD)")
        return EXIT_CONFIG
    camera = config.camera(args.camera) if args.camera else config.door_camera
    if camera is None or not camera.enabled:
        print(f"✘ Không có camera {'cửa' if not args.camera else args.camera} đang được theo dõi")
        return EXIT_CONFIG
    if is_locked(lock_path()):
        state = open_state(clock)
        try:
            state.upsert_day_job(day.isoformat(), camera.name, clips_status="pending", attempts=0,
                                 next_attempt_at=None)
        finally:
            state.close()
        print(f"Tiến trình nền đang chạy: đã xếp lịch cắt lại clip ngày {day} ({camera.name}), "
              "sẽ làm ở lượt kiểm tra kế tiếp (trong khoảng 1 phút).")
        return EXIT_OK
    with ProcessLock(lock_path()):
        setup_logging(log_dir(), console=False)
        app = build_app(project_dir(), clock)
        try:
            app.daily.reset_day(day, camera.name)
            print(f"Đang cắt clip ngày {day} cho {camera.name}…")
            r = app.daily.run_day(day, camera, manual=True)
        finally:
            app.daily.stop()
            app.state.close()
    print(f"{'✔' if r['failed'] == 0 else '⚠️'} {r['done']}/{r['total']} clip"
          + (f", {r['failed']} lỗi (sẽ thử lại)" if r["failed"] else "")
          + (f" · dự phòng: {r['fallback_reason']}" if r["fallback_reason"] else ""))
    return EXIT_OK if r["failed"] == 0 else EXIT_ERROR


def cmd_serve(args: argparse.Namespace) -> int:
    from ezviz_monitor import serve

    return serve.main(project_dir())


def _print_json(data: Any) -> None:
    print(json.dumps(data, ensure_ascii=False, indent=2))


def cmd_settings(args: argparse.Namespace) -> int:
    from ezviz_monitor.app import open_state
    from ezviz_monitor.settings_io import SettingsError, settings_get, settings_set

    project = project_dir()
    if args.action == "get":
        _print_json(settings_get(project, open_state(SystemClock())))
        return EXIT_OK
    raw = sys.stdin.read()
    try:
        changes = json.loads(raw or "{}")
        _print_json(settings_set(project, changes))
        return EXIT_OK
    except json.JSONDecodeError:
        _print_json({"ok": False, "field": "settings", "error": "đầu vào không phải JSON"})
    except SettingsError as exc:
        _print_json({"ok": False, "field": exc.field, "error": exc.message})
    return EXIT_CONFIG


def cmd_test_connection(args: argparse.Namespace) -> int:
    from ezviz_monitor.settings_io import test_connection

    result = test_connection(project_dir())
    _print_json(result)
    return EXIT_OK if result["ok"] else EXIT_ERROR


def cmd_telegram_link(args: argparse.Namespace) -> int:
    from ezviz_monitor.settings_io import telegram_link

    result = telegram_link(project_dir())
    _print_json(result)
    return EXIT_OK if result["ok"] else EXIT_ERROR


def cmd_migrate_launchagent(args: argparse.Namespace) -> int:
    status = launchd.launchagent_status()
    if args.check:
        _print_json(status)
        return EXIT_OK
    result = launchd.migrate_launchagent(state_dir() / "migrated")
    _print_json(result)
    return EXIT_OK if result["ok"] else EXIT_ERROR



# ---------------------------------------------------------------- argparse


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="ezviz-monitor", description="Giám sát camera EZVIZ và thu thập dữ liệu.")
    parser.add_argument("--version", action="version", version=__version__)
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("setup", help="Thiết lập tương tác từng bước")
    p.add_argument("--section", choices=["ezviz", "cameras", "telegram", "autostart"])
    p.set_defaults(func=cmd_setup)
    p = sub.add_parser("run", help="Chạy tiến trình giám sát (LaunchAgent gọi lệnh này)")
    p.add_argument("--verbose", action="store_true", help="In log ra màn hình")
    p.set_defaults(func=cmd_run)
    p = sub.add_parser("status", help="Trạng thái tiến trình và camera")
    p.add_argument("--json", action="store_true")
    p.set_defaults(func=cmd_status)
    for name, func, text in (
        ("start", cmd_start, "Bật tiến trình nền"),
        ("stop", cmd_stop, "Tắt tiến trình nền"),
        ("restart", cmd_restart, "Khởi động lại tiến trình nền"),
        ("uninstall", cmd_uninstall, "Gỡ LaunchAgent (giữ dữ liệu)"),
        ("cameras", cmd_cameras, "Liệt kê toàn bộ camera trong tài khoản"),
        ("test-notify", cmd_test_notify, "Gửi thông báo thử"),
    ):
        sub.add_parser(name, help=text).set_defaults(func=func)
    p = sub.add_parser("install", help="Cài LaunchAgent và kiểm tra quyền ghi (không dùng khi đã có app macOS)")
    p.add_argument("--force", action="store_true", help="Vẫn cài dù app macOS đã được cài")
    p.set_defaults(func=cmd_install)
    p = sub.add_parser("alarms", help="In sự kiện từ cloud")
    p.add_argument("--camera", required=True)
    p.add_argument("--since", default="2h")
    p.add_argument("--raw", action="store_true")
    p.set_defaults(func=cmd_alarms)
    p = sub.add_parser("probe-capture", help="Chụp thử 1 ảnh")
    p.add_argument("--camera", required=True)
    p.set_defaults(func=cmd_probe_capture)
    p = sub.add_parser("probe-playback", help="Thử ghi video phát lại bằng ffmpeg")
    p.add_argument("--camera", required=True)
    p.add_argument("--minutes", type=float, default=1)
    p.add_argument("--at", help='"YYYY-MM-DD HH:MM", mặc định 30 phút trước')
    p.add_argument("--concurrent", type=int, choices=[1, 2], default=1)
    p.set_defaults(func=cmd_probe_playback)
    p = sub.add_parser("clips", help="Chạy lại việc cắt clip của một ngày")
    p.add_argument("--date")
    p.add_argument("--camera")
    p.set_defaults(func=cmd_clips)
    p = sub.add_parser("cleanup", help="Dọn dữ liệu quá hạn")
    p.add_argument("--dry-run", action="store_true")
    p.set_defaults(func=cmd_cleanup)
    p = sub.add_parser("migrate-config", help="Cập nhật config.toml cho bản 005 (giờ mở cửa 06–13, H3C 5 phút)")
    p.add_argument("--dry-run", action="store_true", help="Chỉ in thay đổi, không ghi")
    p.set_defaults(func=cmd_migrate_config)
    sub.add_parser("validate-data", help="Kiểm tra thư mục dữ liệu").set_defaults(func=cmd_validate_data)
    # Dùng cho app macOS (specs/002-macos-app/contracts/ipc.md).
    sub.add_parser("serve", help="Chạy giám sát cho app macOS (JSON Lines qua stdin/stdout)").set_defaults(
        func=cmd_serve)
    p = sub.add_parser("settings", help="Đọc/ghi cấu hình dạng JSON (ghi: JSON qua stdin)")
    p.add_argument("action", choices=["get", "set"])
    p.set_defaults(func=cmd_settings)
    sub.add_parser("test-connection", help="Kiểm tra kết nối EZVIZ, in JSON").set_defaults(func=cmd_test_connection)
    sub.add_parser("telegram-link", help="Lấy chat ID Telegram và gửi tin thử, in JSON").set_defaults(
        func=cmd_telegram_link)
    p = sub.add_parser("migrate-launchagent", help="Gỡ LaunchAgent cũ để chuyển sang app macOS")
    p.add_argument("--check", action="store_true", help="Chỉ in trạng thái, không thay đổi gì")
    p.set_defaults(func=cmd_migrate_launchagent)
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return int(args.func(args) or 0)
    except ConfigError as exc:
        print(f"✘ Cấu hình: {exc}", file=sys.stderr)
        return EXIT_CONFIG
    except AuthError as exc:
        print(f"✘ Xác thực EZVIZ: {exc.message}. {exc.hint}", file=sys.stderr)
        return EXIT_AUTH
    except LockHeld as exc:
        print(f"✘ {exc}", file=sys.stderr)
        return EXIT_LOCKED
    except EzvizError as exc:
        print(f"✘ EZVIZ: {exc}", file=sys.stderr)
        return EXIT_ERROR
    except httpx.HTTPError as exc:
        print(f"✘ Lỗi mạng: {type(exc).__name__}", file=sys.stderr)
        return EXIT_ERROR
    except (FileNotFoundError, RuntimeError) as exc:
        print(f"✘ {exc}", file=sys.stderr)
        return EXIT_ERROR
    except KeyboardInterrupt:
        return EXIT_ERROR
