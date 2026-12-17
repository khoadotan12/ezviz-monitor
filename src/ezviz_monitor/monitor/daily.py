"""Việc theo ngày: `README_for_ChatGPT.md` (FR-028); job buổi sáng cắt clip, `coverage`, tin tổng kết (US7)."""

from __future__ import annotations

import logging
import os
import threading
from datetime import date, datetime, timedelta, tzinfo
from pathlib import Path

from ezviz_monitor.clock import date_str, iso, parse_iso
from ezviz_monitor.config import Config

log = logging.getLogger(__name__)

README_NAME = "README_for_ChatGPT.md"

TEMPLATE = """\
# Dữ liệu camera — hướng dẫn cho ChatGPT

## Bối cảnh
- Cửa hàng mở cửa {open_start}–{open_end} mỗi ngày (giờ Việt Nam, {tz}).
- Camera đếm khách: **{door_camera}** — {door_description}.
- Camera khác: {other_cameras}.

## Tệp
- `events.jsonl`: mỗi dòng một bản ghi JSON. Với cùng `id`, dùng **dòng cuối cùng**.
  - `type`: `event` (sự kiện camera), `scheduled` (ảnh chụp định kỳ), `video_clip` (clip khi có người),
    `status` (camera online/offline, thẻ nhớ), `coverage` (tóm tắt độ đầy đủ dữ liệu một ngày).
  - `window`: `customer_count` = trong giờ mở cửa; `after_hours` = ngoài giờ.
  - `abnormal: true` = bất thường ngoài giờ: có người hoặc chuyển động khi cửa hàng đóng cửa, camera mất kết nối, thẻ nhớ lỗi hoặc không có thẻ.
  - `timestamp` có múi giờ; `date` dùng để lọc theo ngày.
- `snapshots/<camera>/` và `clips/<camera>/`: tên file là giờ chụp hoặc giờ bắt đầu clip.

- `playback/<camera>/YYYY-MM-DD/` chứa MP4 tải thủ công từ thẻ. File đuôi `_partial.mp4` là phần video đã cứu được, tên ghi khoảng giờ ước tính. Không coi khoảng trống giữa các phần là có hình. File đuôi `_sample.mp4` là mẫu ngắn. Tên file có thể lệch vài giây. Dùng đồng hồ trên hình, loại phần trùng. Các file này không có trong events.jsonl hay coverage.

## Yêu cầu đếm khách
1. Đếm theo camera **{door_camera}** trong giờ mở cửa của ngày được hỏi. Dùng bản ghi có `window = "customer_count"` và video playback trong cùng khung giờ, kể cả khi không có cảnh báo.
2. Đếm số người **đi vào** quán. **Không** đếm người đi ra, người đi ngang qua ngoài cửa, hay nhân viên (nếu nhận ra).
3. Một người xuất hiện ở nhiều clip hoặc ảnh liên tiếp chỉ tính **một lần**.
4. Mỗi clip có `alarm_ids` là các lần camera phát hiện người. Một clip có thể có nhiều người.
5. Đọc bản ghi `coverage` của ngày đó trước:
   - `gaps` cho biết khoảng thời gian nào thiếu dữ liệu, và lý do.
   - Nếu `clip_fallback_reason` có giá trị, kiểm tra cả video playback thủ công trước khi dùng ảnh dự phòng. Nêu rõ khoảng giờ còn thiếu.
6. Trả lời: tổng số khách, số khách theo từng giờ, các khoảng thiếu dữ liệu, và những trường hợp không chắc chắn kèm giờ.

## Yêu cầu xem bất thường
- Lọc `abnormal = true`. Mô tả ngắn từng trường hợp (giờ, camera, thấy gì) và đánh giá mức độ đáng lo.
"""


def tz_name(tz: tzinfo | None) -> str:
    key = getattr(tz, "key", None)
    if key:
        return str(key)
    real = os.path.realpath("/etc/localtime")
    if "zoneinfo/" in real:
        return real.split("zoneinfo/", 1)[1]
    return datetime.now(tz).strftime("UTC%z")


def render_readme(config: Config, tz: tzinfo | None) -> str:
    door = config.door_camera
    others = [c.name for c in config.enabled_cameras if not c.door]
    return TEMPLATE.format(
        open_start=f"{config.schedule.open_start:%H:%M}",
        open_end=f"{config.schedule.open_end:%H:%M}",
        tz=tz_name(tz),
        door_camera=door.name if door else "(chưa chọn)",
        door_description=(door.door_description if door and door.door_description else "không có mô tả"),
        other_cameras=", ".join(others) if others else "không có",
    )


def write_readme(config: Config, tz: tzinfo | None) -> Path:
    """Ghi file tạm rồi `os.replace`, để ChatGPT không bao giờ đọc phải file ghi dở."""
    config.data_dir.mkdir(parents=True, exist_ok=True)
    path = config.data_dir / README_NAME
    tmp = path.with_name(README_NAME + ".tmp")
    tmp.write_text(render_readme(config, tz), encoding="utf-8")
    os.replace(tmp, path)
    return path


# ====================================================================== job buổi sáng (US7)

MAX_ATTEMPTS = 3
RETRY_MINUTES = 30
SUMMARY_DEADLINE_MINUTES = 30
LOOKBACK_DAYS = 7
FINAL_FALLBACKS = {"clips_disabled", "ffmpeg_missing"}  # thử lại cũng không khác

FALLBACK_TEXT = {
    "clips_disabled": "Clip đang tắt (clips.enabled = false) — dùng ảnh sự kiện thay thế",
    "playback_unavailable": "Không lấy được video phát lại hôm nay (playback_unavailable) — dùng ảnh sự kiện thay thế",
    "ffmpeg_missing": "Máy chưa có ffmpeg nên không cắt được clip — dùng ảnh sự kiện thay thế",
}


def _fmt_duration(seconds: float) -> str:
    seconds = int(round(seconds))
    minutes, sec = divmod(seconds, 60)
    return f"{minutes} phút {sec} giây" if minutes else f"{sec} giây"


class DailyJob:
    """Cắt clip buổi sáng, ghi `coverage`, gửi tin tổng kết (T080–T082, R12, FR-027, FR-029–FR-032, FR-040).

    Phần cắt clip chạy ở luồng riêng để không chặn việc poll; `tick()` được gọi mỗi phút từ scheduler.
    """

    def __init__(self, config, state, events, modes, clock, dispatcher, clips) -> None:  # noqa: ANN001
        from ezviz_monitor.monitor.clips import ClipService  # tránh vòng import

        self.config = config
        self.state = state
        self.events = events
        self.modes = modes
        self.clock = clock
        self.dispatcher = dispatcher
        self.clips: ClipService = clips
        self.threaded = True
        self._thread: threading.Thread | None = None
        self._current: tuple[str, str, datetime] | None = None  # (ngày, camera, giờ bắt đầu)
        self._lock = threading.Lock()

    # ---------------------------------------------------------------- vòng đời

    def recover(self) -> None:
        """Lúc khởi động: ngày còn `running` (tiến trình trước dừng giữa chừng) tính là một lượt thất bại."""
        now = self.clock.now()
        for job in self.state.day_jobs():
            if job["clips_status"] == "running":
                attempts = int(job["attempts"]) + 1
                self.state.upsert_day_job(
                    job["date"], job["camera"], attempts=attempts,
                    clips_status="partial" if attempts < MAX_ATTEMPTS else "done",
                    next_attempt_at=iso(now) if attempts < MAX_ATTEMPTS else None,
                )

    def stop(self, timeout: float = 10) -> None:
        """Dừng ffmpeg đang chạy và chờ luồng job kết thúc trước khi đóng state DB."""
        self.clips.recorder.stop()
        thread = self._thread
        if thread is not None and thread.is_alive():
            thread.join(timeout)

    def busy(self) -> bool:
        return self._thread is not None and self._thread.is_alive()

    # ---------------------------------------------------------------- chọn ngày

    def due_days(self) -> list[date]:
        door = self.config.door_camera
        if door is None:
            return []
        now = self.clock.now()
        first = date.fromisoformat(self.state.first_run_date)
        out = []
        for back in range(LOOKBACK_DAYS - 1, -1, -1):
            day = now.date() - timedelta(days=back)
            if day < first or not self.modes.daily_job_due(day, now):
                continue
            job = self.state.get_day_job(date_str(day), door.name)
            if job is None or job["clips_status"] == "pending":
                out.append(day)
            elif (job["clips_status"] == "partial" and int(job["attempts"]) < MAX_ATTEMPTS
                  and (not job["next_attempt_at"] or parse_iso(job["next_attempt_at"]) <= now)):
                out.append(day)
        return out

    def reset_day(self, day: date, camera: str | None = None) -> None:
        """`clips --date` khi tiến trình nền đang chạy: để tick sau làm lại ngày đó."""
        name = camera or (self.config.door_camera.name if self.config.door_camera else "")
        self.state.upsert_day_job(date_str(day), name, clips_status="pending", attempts=0, next_attempt_at=None)

    # ---------------------------------------------------------------- tick

    def tick(self) -> None:
        self._check_summary_deadline()
        if self.busy():
            return
        days = self.due_days()
        if not days:
            return
        door = self.config.door_camera
        if self.threaded:
            self._thread = threading.Thread(target=self._safe_run, args=(days[0], door), name="daily-job", daemon=True)
            self._thread.start()
        else:
            self.run_day(days[0], door)

    def _safe_run(self, day: date, camera) -> None:  # noqa: ANN001
        try:
            self.run_day(day, camera)
        except Exception:  # noqa: BLE001 - luồng nền không được chết im lặng
            if self.clips.recorder.stopping.is_set():
                return  # đang dừng: lượt `running` sẽ được tính là thất bại ở lần khởi động sau
            log.exception("Job buổi sáng ngày %s lỗi", day)
            try:
                self.state.upsert_day_job(date_str(day), camera.name, clips_status="partial",
                                          next_attempt_at=iso(self.clock.now() + timedelta(minutes=RETRY_MINUTES)))
            except Exception:  # noqa: BLE001
                log.exception("Không ghi được trạng thái job buổi sáng")

    def _check_summary_deadline(self) -> None:
        with self._lock:
            current = self._current
        if current is None:
            return
        day_s, camera, started = current
        if self.clock.now() - started < timedelta(minutes=SUMMARY_DEADLINE_MINUTES):
            return
        job = self.state.get_day_job(day_s, camera)
        if job and not job["summary_sent_at"]:
            self._send_summary(date.fromisoformat(day_s), self.config.camera(camera), job, in_progress=True)

    # ---------------------------------------------------------------- một ngày

    def run_day(self, day: date, camera, manual: bool = False) -> dict:  # noqa: ANN001
        day_s = date_str(day)
        now = self.clock.now()
        job = self.state.get_day_job(day_s, camera.name) or {}
        attempts = int(job.get("attempts") or 0)
        self.state.upsert_day_job(day_s, camera.name, clips_status="running", clips_done=0)
        with self._lock:
            self._current = (day_s, camera.name, now)

        def progress(done: int, total: int) -> None:
            self.state.upsert_day_job(day_s, camera.name, clips_done=done, clips_total=total)

        try:
            result = self.clips.process_day(day, camera, progress)
        finally:
            with self._lock:
                self._current = None
        attempts += 1
        if result.fallback_reason in FINAL_FALLBACKS:
            status, next_at = "fallback", None
        elif result.failed == 0:
            status, next_at = "done", None
        elif attempts < MAX_ATTEMPTS:
            # Lỗi lấy video có thể chỉ tạm thời (mạng, camera bận): thử lại sau 30 phút, tối đa 3 lượt.
            status, next_at = "partial", iso(self.clock.now() + timedelta(minutes=RETRY_MINUTES))
        else:
            status, next_at = ("fallback" if result.fallback_reason else "done"), None
        self.state.upsert_day_job(
            day_s, camera.name, clips_status=status, clips_total=result.total, clips_done=result.done,
            fallback_reason=result.fallback_reason, attempts=attempts, next_attempt_at=next_at,
        )
        coverage = self.write_coverage(day, camera, result.fallback_reason)
        job = self.state.get_day_job(day_s, camera.name) or {}
        if not job.get("summary_sent_at"):
            self._send_summary(day, camera, job, in_progress=False, coverage=coverage)
        log.info("Job buổi sáng %s %s: %s, %d/%d clip, lỗi %d", day_s, camera.name, status, result.done,
                 result.total, result.failed)
        return {"date": day_s, "camera": camera.name, "status": status, "total": result.total,
                "done": result.done, "failed": result.failed, "fallback_reason": result.fallback_reason}

    # ---------------------------------------------------------------- coverage

    def write_coverage(self, day: date, camera, fallback_reason: str | None) -> dict:  # noqa: ANN001
        from ezviz_monitor.monitor.clips import _subtract
        from ezviz_monitor.store.events_log import build_record

        day_s = date_str(day)
        start, end = self.modes.open_bounds(day, self.clock.tz)
        latest = self.events.read_latest()
        mine = [r for r in latest.values() if r.get("camera") == camera.name and r.get("date") == day_s]
        in_window = [r for r in mine if r.get("window") == "customer_count"]
        events_ = [r for r in in_window if r.get("type") == "event"]
        persons = [r for r in events_ if self.modes.is_person(int(r.get("event_type") or 0))]
        clips_ok = [r for r in in_window if r.get("type") == "video_clip" and r.get("clip_status") == "ok"]
        clips_failed = [r for r in in_window if r.get("type") == "video_clip" and r.get("clip_status") != "ok"]
        scheduled = sorted(parse_iso(r["timestamp"]) for r in in_window
                           if r.get("type") == "scheduled" and r.get("image_status") == "ok")

        offline = self.offline_intervals(latest, camera.name, start, end)
        gaps = [{"from": iso(a), "to": iso(b), "reason": "camera_offline"} for a, b in offline]
        period = timedelta(seconds=self.config.schedule.door_snapshot_seconds if camera.door
                           else self.config.schedule.snapshot_minutes * 60)
        marks = [start, *[t for t in scheduled if start <= t < end], end]
        for a, b in zip(marks, marks[1:], strict=False):
            if b - a > 2 * period:
                for pa, pb in _subtract(a, b, offline):
                    if pb - pa > 2 * period:
                        gaps.append({"from": iso(pa), "to": iso(pb), "reason": "mac_off_no_snapshots"})
        for r in clips_failed:
            gaps.append({"from": r["clip_start"], "to": r["clip_end"], "reason": "playback_unavailable"})
        gaps.sort(key=lambda g: g["from"])

        record = build_record(
            id=f"coverage-{day_s}-{camera.name}", type="coverage", camera=camera.name, device_serial=camera.serial,
            when=start, window="customer_count", abnormal=False, source="daily_job", camera_online=None,
            open_start=f"{self.config.schedule.open_start:%H:%M}", open_end=f"{self.config.schedule.open_end:%H:%M}",
            events_count=len(events_), person_events_count=len(persons), clips_count=len(clips_ok),
            clips_total_s=round(sum(float(r.get("duration_s") or 0) for r in clips_ok), 1),
            scheduled_count=len(scheduled), gaps=gaps, clip_fallback_reason=fallback_reason,
        )
        self.events.append(record)
        self.state.upsert_day_job(day_s, camera.name, coverage_written=1)
        return record

    @staticmethod
    def offline_intervals(latest: dict, camera: str, start: datetime, end: datetime) -> list[tuple[datetime, datetime]]:
        changes = sorted((parse_iso(r["timestamp"]), r["status_kind"]) for r in latest.values()
                         if r.get("type") == "status" and r.get("camera") == camera
                         and r.get("status_kind") in ("offline", "online"))
        out, down_since = [], None
        for when, kind in changes:
            if kind == "offline" and down_since is None:
                down_since = when
            elif kind == "online" and down_since is not None:
                out.append((down_since, when))
                down_since = None
        if down_since is not None:
            out.append((down_since, end))
        return [(max(a, start), min(b, end)) for a, b in out if b > start and a < end]

    # ---------------------------------------------------------------- tin tổng kết

    def _send_summary(self, day: date, camera, job: dict, *, in_progress: bool,  # noqa: ANN001
                      coverage: dict | None = None) -> None:
        from ezviz_monitor.notify.dispatcher import Notification

        day_s = date_str(day)
        now = self.clock.now()
        if day != now.date():
            # Ngày cũ (Mac tắt nhiều ngày): chỉ ghi dữ liệu, không gửi dồn nhiều tin tổng kết.
            self.state.upsert_day_job(day_s, camera.name, summary_sent_at=iso(now))
            return
        sched = self.config.schedule
        start, end = self.modes.open_bounds(day, self.clock.tz)
        latest = self.events.read_latest()
        persons = len([r for r in latest.values() if r.get("type") == "event" and r.get("camera") == camera.name
                       and r.get("date") == day_s and r.get("window") == "customer_count"
                       and self.modes.is_person(int(r.get("event_type") or 0))])
        title = f"☀️ Tổng kết {sched.open_start:%H:%M}–{sched.open_end:%H:%M} · {day:%d/%m/%Y}"
        lines = []
        if in_progress:
            total, done = int(job.get("clips_total") or 0), int(job.get("clips_done") or 0)
            lines.append(f"• Camera cửa {camera.name}: {persons} lượt phát hiện người → {done}/{total} clip xong, "
                         f"còn {total - done} đang xử lý")
        else:
            cov = coverage or {}
            lines.append(f"• Camera cửa {camera.name}: {persons} lượt phát hiện người → {cov.get('clips_count', 0)} clip "
                         f"({_fmt_duration(cov.get('clips_total_s', 0))})")
            missing = [g for g in cov.get("gaps", []) if g["reason"] == "mac_off_no_snapshots"]
            if missing:
                parts = [f"{parse_iso(g['from']):%H:%M}–{parse_iso(g['to']):%H:%M}" for g in missing[:3]]
                lines.append(f"• Dữ liệu: thiếu ảnh định kỳ {', '.join(parts)} (Mac tắt)")
            else:
                lines.append("• Dữ liệu: đầy đủ")
            offline_cams = [c.name for c in self.config.enabled_cameras
                            if self.offline_intervals(latest, c.name, start, end)]
            lines.append(f"• Camera từng offline: {', '.join(offline_cams) if offline_cams else 'không'}")
            reason = cov.get("clip_fallback_reason")
            if reason:
                lines.append(f"⚠️ {FALLBACK_TEXT.get(reason, reason)}")
        lines.append("Dữ liệu: data/ — đưa README_for_ChatGPT.md + events.jsonl + clips cho ChatGPT")
        self.dispatcher.send(Notification(title=title, body="\n".join(lines)))
        self.state.upsert_day_job(day_s, camera.name, summary_sent_at=iso(now))
