"""State DB SQLite (data-model.md §3). Nằm ngoài `data/` vì chứa token."""

from __future__ import annotations

import json
import os
import sqlite3
import threading
from pathlib import Path
from typing import Any, Iterator

SCHEMA = """
CREATE TABLE IF NOT EXISTS token (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    access_token TEXT NOT NULL,
    area_domain TEXT NOT NULL,
    expire_at_ms INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS camera_state (
    serial TEXT PRIMARY KEY,
    name TEXT,
    online INTEGER,
    last_online_at TEXT,
    disk_num INTEGER,
    disk_state TEXT,
    disk_ok INTEGER,
    last_sd_check_at TEXT,
    missing_from_account INTEGER NOT NULL DEFAULT 0,
    encrypted INTEGER,
    model TEXT,
    last_capture_at TEXT,
    last_capture_image TEXT,
    last_capture_error TEXT
);
CREATE TABLE IF NOT EXISTS checkpoint (
    serial TEXT PRIMARY KEY,
    last_alarm_time_ms INTEGER,
    last_poll_at TEXT
);
CREATE TABLE IF NOT EXISTS seen_alarm (
    alarm_id TEXT PRIMARY KEY,
    serial TEXT NOT NULL,
    alarm_time_ms INTEGER NOT NULL,
    record_id TEXT NOT NULL,
    image_status TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS seen_alarm_retry ON seen_alarm (image_status, alarm_time_ms);
CREATE TABLE IF NOT EXISTS outbox (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    kind TEXT NOT NULL,
    payload TEXT NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    next_attempt_at TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending'
);
CREATE TABLE IF NOT EXISTS day_job (
    date TEXT NOT NULL,
    camera TEXT NOT NULL,
    clips_status TEXT NOT NULL DEFAULT 'pending',
    clips_total INTEGER NOT NULL DEFAULT 0,
    clips_done INTEGER NOT NULL DEFAULT 0,
    fallback_reason TEXT,
    summary_sent_at TEXT,
    coverage_written INTEGER NOT NULL DEFAULT 0,
    attempts INTEGER NOT NULL DEFAULT 0,
    next_attempt_at TEXT,
    PRIMARY KEY (date, camera)
);
CREATE TABLE IF NOT EXISTS meta (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    first_run_date TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS migrations (
    name TEXT PRIMARY KEY,
    applied_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS closed_day (
    date TEXT PRIMARY KEY,
    closed_at TEXT,
    videos_cleared INTEGER NOT NULL DEFAULT 0,
    photos_cleared INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS playback_job (
    date TEXT NOT NULL,
    camera TEXT NOT NULL,
    window_start TEXT NOT NULL,
    window_end TEXT NOT NULL,
    batch_id TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending',
    attempts INTEGER NOT NULL DEFAULT 0,
    deferrals INTEGER NOT NULL DEFAULT 0,
    next_attempt_at TEXT,
    segments_total INTEGER NOT NULL DEFAULT 0,
    segments_ok INTEGER NOT NULL DEFAULT 0,
    new_files INTEGER NOT NULL DEFAULT 0,
    missing TEXT NOT NULL DEFAULT '[]',
    message TEXT,
    finished_at TEXT,
    PRIMARY KEY (date, camera, window_start)
);
CREATE INDEX IF NOT EXISTS playback_job_status ON playback_job (status, next_attempt_at);
CREATE TABLE IF NOT EXISTS playback_batch (
    id TEXT PRIMARY KEY,
    date TEXT NOT NULL,
    kind TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'open',
    created_at TEXT NOT NULL,
    closed_at TEXT
);
"""

ADDED_CAMERA_COLUMNS = ("model", "last_capture_at", "last_capture_image", "last_capture_error")

CAMERA_STATE_FIELDS = {
    "model",
    "last_capture_at",
    "last_capture_image",
    "last_capture_error",
    "name",
    "online",
    "last_online_at",
    "disk_num",
    "disk_state",
    "disk_ok",
    "last_sd_check_at",
    "missing_from_account",
    "encrypted",
}
DAY_JOB_FIELDS = {
    "clips_status",
    "clips_total",
    "clips_done",
    "fallback_reason",
    "summary_sent_at",
    "coverage_written",
    "attempts",
    "next_attempt_at",
}

PLAYBACK_JOB_FIELDS = {
    "status",
    "attempts",
    "deferrals",
    "next_attempt_at",
    "segments_total",
    "segments_ok",
    "new_files",
    "missing",
    "message",
    "finished_at",
}
# seen_alarm.image_status cho sự kiện ngoài giờ không bất thường (FR-039a): không cần ảnh, không thử tải lại.
NOT_NEEDED = "not_needed"


class StateDB:
    def __init__(self, path: Path, today: str) -> None:
        self.path = path
        path.parent.mkdir(parents=True, exist_ok=True)
        new = not path.exists()
        if new:
            # Tạo file với quyền 0600 trước khi SQLite mở.
            os.close(os.open(path, os.O_WRONLY | os.O_CREAT, 0o600))
        os.chmod(path, 0o600)
        self._lock = threading.RLock()
        self.conn = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self.conn.row_factory = sqlite3.Row
        self.conn.execute("PRAGMA journal_mode=WAL")
        self.conn.execute("PRAGMA busy_timeout=5000")
        self.conn.executescript(SCHEMA)
        # State DB của bản 001 chưa có các cột này.
        have = {row[1] for row in self.conn.execute("PRAGMA table_info(camera_state)")}
        for column in ADDED_CAMERA_COLUMNS:
            if column not in have:
                self.conn.execute(f"ALTER TABLE camera_state ADD COLUMN {column} TEXT")
        if "last_media_cleanup" not in {row[1] for row in self.conn.execute("PRAGMA table_info(meta)")}:
            self.conn.execute("ALTER TABLE meta ADD COLUMN last_media_cleanup TEXT")
        have = {row[1] for row in self.conn.execute("PRAGMA table_info(closed_day)")}
        for column, kind in (("closed_at", "TEXT"), ("videos_cleared", "INTEGER NOT NULL DEFAULT 0"),
                             ("photos_cleared", "INTEGER NOT NULL DEFAULT 0")):
            if column not in have:
                self.conn.execute(f"ALTER TABLE closed_day ADD COLUMN {column} {kind}")
        self.conn.execute("INSERT OR IGNORE INTO meta (id, first_run_date) VALUES (1, ?)", (today,))

    def close(self) -> None:
        with self._lock:
            self.conn.close()

    def _exec(self, sql: str, params: tuple[Any, ...] = ()) -> sqlite3.Cursor:
        with self._lock:
            return self.conn.execute(sql, params)

    def _one(self, sql: str, params: tuple[Any, ...] = ()) -> dict[str, Any] | None:
        row = self._exec(sql, params).fetchone()
        return dict(row) if row else None

    def _all(self, sql: str, params: tuple[Any, ...] = ()) -> list[dict[str, Any]]:
        return [dict(r) for r in self._exec(sql, params).fetchall()]

    # ------------------------------------------------------------ meta

    @property
    def first_run_date(self) -> str:
        row = self._one("SELECT first_run_date FROM meta WHERE id = 1")
        assert row
        return row["first_run_date"]

    @property
    def last_media_cleanup(self) -> str | None:
        """Ngày gần nhất đã hỏi và nhận trả lời về dọn dữ liệu cũ (mỗi ngày một lần)."""
        row = self._one("SELECT last_media_cleanup FROM meta WHERE id = 1")
        return row["last_media_cleanup"] if row else None

    def set_last_media_cleanup(self, day: str) -> None:
        self._exec("UPDATE meta SET last_media_cleanup = ? WHERE id = 1", (day,))

    # ------------------------------------------------------------ migrations

    def migration_applied(self, name: str) -> bool:
        return self._one("SELECT 1 AS x FROM migrations WHERE name = ?", (name,)) is not None

    def mark_migration(self, name: str, applied_at: str) -> None:
        self._exec("INSERT OR IGNORE INTO migrations (name, applied_at) VALUES (?, ?)", (name, applied_at))

    # ------------------------------------------------------------ closed_day (010)

    def is_closed_day(self, date: str) -> bool:
        return self._one("SELECT 1 AS x FROM closed_day WHERE date = ?", (date,)) is not None

    def closed_days(self, since_date: str) -> list[str]:
        return [r["date"] for r in self._all("SELECT date FROM closed_day WHERE date >= ? ORDER BY date", (since_date,))]

    def closed_days_to_clear(self, until_date: str) -> list[dict[str, Any]]:
        """Ngày nghỉ chưa dọn ảnh hoặc video, tới hết `until_date`. Không rõ đặt nghỉ lúc nào thì không dọn."""
        return self._all("SELECT date, closed_at FROM closed_day WHERE (videos_cleared = 0 OR photos_cleared = 0) "
                         "AND closed_at IS NOT NULL AND date <= ? ORDER BY date", (until_date,))

    def mark_closed_day_cleared(self, date: str) -> None:
        """Đã dọn ảnh và video của ngày nghỉ; quên các khung đã tải để mở cửa lại thì tải lại được từ thẻ nhớ."""
        with self._lock:
            self.conn.execute("UPDATE closed_day SET videos_cleared = 1, photos_cleared = 1 WHERE date = ?", (date,))
            self.conn.execute("DELETE FROM playback_job WHERE date = ?", (date,))

    def set_closed_days(self, dates: list[str], closed: bool, at_iso: str) -> None:
        sql = "INSERT OR IGNORE INTO closed_day (date, closed_at) VALUES (?, ?)" if closed \
            else "DELETE FROM closed_day WHERE date = ?"
        with self._lock:
            self.conn.execute("BEGIN IMMEDIATE")
            try:
                self.conn.executemany(sql, [(d, at_iso) if closed else (d,) for d in dates])
                self.conn.execute("COMMIT")
            except Exception:
                self.conn.execute("ROLLBACK")
                raise

    # ------------------------------------------------------------ token

    def get_token(self) -> dict[str, Any] | None:
        return self._one("SELECT access_token, area_domain, expire_at_ms FROM token WHERE id = 1")

    def save_token(self, access_token: str, area_domain: str, expire_at_ms: int) -> None:
        self._exec(
            "INSERT INTO token (id, access_token, area_domain, expire_at_ms) VALUES (1, ?, ?, ?) "
            "ON CONFLICT(id) DO UPDATE SET access_token = excluded.access_token, "
            "area_domain = excluded.area_domain, expire_at_ms = excluded.expire_at_ms",
            (access_token, area_domain, expire_at_ms),
        )

    # ------------------------------------------------------------ camera_state

    def get_camera_state(self, serial: str) -> dict[str, Any]:
        row = self._one("SELECT * FROM camera_state WHERE serial = ?", (serial,))
        if row:
            return row
        return {f: None for f in CAMERA_STATE_FIELDS} | {"serial": serial, "missing_from_account": 0}

    def update_camera_state(self, serial: str, **fields: Any) -> None:
        unknown = set(fields) - CAMERA_STATE_FIELDS
        if unknown:
            raise ValueError(f"cột không có trong camera_state: {unknown}")
        with self._lock:
            self.conn.execute("INSERT OR IGNORE INTO camera_state (serial) VALUES (?)", (serial,))
            if fields:
                cols = ", ".join(f"{k} = ?" for k in fields)
                self.conn.execute(f"UPDATE camera_state SET {cols} WHERE serial = ?", (*fields.values(), serial))

    def all_camera_states(self) -> list[dict[str, Any]]:
        return self._all("SELECT * FROM camera_state ORDER BY serial")

    # ------------------------------------------------------------ checkpoint

    def get_checkpoint(self, serial: str) -> dict[str, Any] | None:
        return self._one("SELECT last_alarm_time_ms, last_poll_at FROM checkpoint WHERE serial = ?", (serial,))

    def set_last_poll(self, serial: str, at_iso: str) -> None:
        self._exec(
            "INSERT INTO checkpoint (serial, last_poll_at) VALUES (?, ?) "
            "ON CONFLICT(serial) DO UPDATE SET last_poll_at = excluded.last_poll_at",
            (serial, at_iso),
        )

    def latest_poll_at(self) -> str | None:
        row = self._one("SELECT MAX(last_poll_at) AS v FROM checkpoint")
        return row["v"] if row else None

    # ------------------------------------------------------------ seen_alarm

    def is_seen(self, alarm_id: str) -> bool:
        return self._one("SELECT 1 AS x FROM seen_alarm WHERE alarm_id = ?", (alarm_id,)) is not None

    def record_seen(
        self, alarm_id: str, serial: str, alarm_time_ms: int, record_id: str, image_status: str
    ) -> None:
        """Bước 4 của thứ tự an toàn: INSERT seen_alarm + cập nhật checkpoint trong 1 transaction."""
        with self._lock:
            self.conn.execute("BEGIN IMMEDIATE")
            try:
                self.conn.execute(
                    "INSERT OR IGNORE INTO seen_alarm (alarm_id, serial, alarm_time_ms, record_id, image_status) "
                    "VALUES (?, ?, ?, ?, ?)",
                    (alarm_id, serial, alarm_time_ms, record_id, image_status),
                )
                self.conn.execute(
                    "INSERT INTO checkpoint (serial, last_alarm_time_ms) VALUES (?, ?) "
                    "ON CONFLICT(serial) DO UPDATE SET last_alarm_time_ms = "
                    "MAX(COALESCE(checkpoint.last_alarm_time_ms, 0), excluded.last_alarm_time_ms)",
                    (serial, alarm_time_ms),
                )
                self.conn.execute("COMMIT")
            except Exception:
                self.conn.execute("ROLLBACK")
                raise

    def set_image_status(self, alarm_id: str, image_status: str) -> None:
        self._exec("UPDATE seen_alarm SET image_status = ? WHERE alarm_id = ?", (image_status, alarm_id))

    def retry_candidates(self, since_ms: int) -> list[dict[str, Any]]:
        """Ảnh `missing`/`failed` trong 24 giờ. Không gồm `encrypted` (I1)."""
        return self._all(
            "SELECT * FROM seen_alarm WHERE image_status IN ('missing', 'failed') AND alarm_time_ms >= ? "
            "ORDER BY alarm_time_ms",
            (since_ms,),
        )

    # ------------------------------------------------------------ outbox

    def outbox_add(self, kind: str, payload: dict[str, Any], next_attempt_at: str) -> int:
        cur = self._exec(
            "INSERT INTO outbox (kind, payload, attempts, next_attempt_at, status) VALUES (?, ?, 0, ?, 'pending')",
            (kind, json.dumps(payload, ensure_ascii=False), next_attempt_at),
        )
        return int(cur.lastrowid or 0)

    def outbox_due(self, now_iso: str) -> list[dict[str, Any]]:
        rows = self._all(
            "SELECT * FROM outbox WHERE status = 'pending' AND next_attempt_at <= ? ORDER BY id", (now_iso,)
        )
        for row in rows:
            row["payload"] = json.loads(row["payload"])
        return rows

    def outbox_update(self, row_id: int, *, attempts: int, next_attempt_at: str, status: str) -> None:
        self._exec(
            "UPDATE outbox SET attempts = ?, next_attempt_at = ?, status = ? WHERE id = ?",
            (attempts, next_attempt_at, status, row_id),
        )

    def outbox_count(self, status: str = "pending") -> int:
        row = self._one("SELECT COUNT(*) AS n FROM outbox WHERE status = ?", (status,))
        return int(row["n"]) if row else 0

    def outbox_expired(self) -> list[dict[str, Any]]:
        rows = self._all("SELECT * FROM outbox WHERE status = 'expired' ORDER BY id")
        for row in rows:
            row["payload"] = json.loads(row["payload"])
        return rows

    def outbox_delete(self, ids: list[int]) -> None:
        with self._lock:
            self.conn.executemany("DELETE FROM outbox WHERE id = ?", [(i,) for i in ids])

    def outbox_purge_sent(self) -> None:
        self._exec("DELETE FROM outbox WHERE status = 'sent'")

    # ------------------------------------------------------------ day_job

    def get_day_job(self, date: str, camera: str) -> dict[str, Any] | None:
        return self._one("SELECT * FROM day_job WHERE date = ? AND camera = ?", (date, camera))

    def upsert_day_job(self, date: str, camera: str, **fields: Any) -> None:
        unknown = set(fields) - DAY_JOB_FIELDS
        if unknown:
            raise ValueError(f"cột không có trong day_job: {unknown}")
        with self._lock:
            self.conn.execute("INSERT OR IGNORE INTO day_job (date, camera) VALUES (?, ?)", (date, camera))
            if fields:
                cols = ", ".join(f"{k} = ?" for k in fields)
                self.conn.execute(
                    f"UPDATE day_job SET {cols} WHERE date = ? AND camera = ?", (*fields.values(), date, camera)
                )

    def day_jobs(self) -> Iterator[dict[str, Any]]:
        yield from self._all("SELECT * FROM day_job ORDER BY date")

    # ------------------------------------------------------------ playback_job (005)

    @staticmethod
    def _job(row: dict[str, Any]) -> dict[str, Any]:
        row["missing"] = json.loads(row.get("missing") or "[]")
        return row

    def playback_add_batch(self, batch_id: str, date: str, kind: str, created_at: str,
                           jobs: list[tuple[str, str, str]]) -> int:
        """Tạo một lượt gồm các khung (camera, giờ bắt đầu, giờ kết thúc); khung đã có thì bỏ qua."""
        added = 0
        with self._lock:
            self.conn.execute("BEGIN IMMEDIATE")
            try:
                for camera, start, end in jobs:
                    cur = self.conn.execute(
                        "INSERT OR IGNORE INTO playback_job (date, camera, window_start, window_end, batch_id) "
                        "VALUES (?, ?, ?, ?, ?)", (date, camera, start, end, batch_id))
                    added += cur.rowcount
                if added:
                    self.conn.execute(
                        "INSERT OR IGNORE INTO playback_batch (id, date, kind, created_at) VALUES (?, ?, ?, ?)",
                        (batch_id, date, kind, created_at))
                self.conn.execute("COMMIT")
            except Exception:
                self.conn.execute("ROLLBACK")
                raise
        return added

    def playback_job(self, date: str, camera: str, window_start: str) -> dict[str, Any] | None:
        row = self._one("SELECT * FROM playback_job WHERE date = ? AND camera = ? AND window_start = ?",
                        (date, camera, window_start))
        return self._job(row) if row else None

    def playback_jobs(self, *, date: str | None = None, camera: str | None = None, status: str | None = None,
                      batch_id: str | None = None, since_date: str | None = None) -> list[dict[str, Any]]:
        where, params = [], []
        for column, value in (("date", date), ("camera", camera), ("status", status), ("batch_id", batch_id)):
            if value is not None:
                where.append(f"{column} = ?")
                params.append(value)
        if since_date is not None:
            where.append("date >= ?")
            params.append(since_date)
        sql = "SELECT * FROM playback_job" + (" WHERE " + " AND ".join(where) if where else "")
        return [self._job(r) for r in self._all(sql + " ORDER BY date, window_start, camera", tuple(params))]

    def playback_update(self, date: str, camera: str, window_start: str, **fields: Any) -> None:
        unknown = set(fields) - PLAYBACK_JOB_FIELDS
        if unknown:
            raise ValueError(f"cột không có trong playback_job: {unknown}")
        if "missing" in fields:
            fields["missing"] = json.dumps(fields["missing"], ensure_ascii=False)
        cols = ", ".join(f"{k} = ?" for k in fields)
        self._exec(f"UPDATE playback_job SET {cols} WHERE date = ? AND camera = ? AND window_start = ?",
                   (*fields.values(), date, camera, window_start))

    def playback_reset_running(self) -> int:
        """Tiến trình trước dừng giữa chừng: đưa khung đang tải về hàng đợi, tải lại phần còn thiếu."""
        return self._exec("UPDATE playback_job SET status = 'pending', next_attempt_at = NULL "
                          "WHERE status = 'running'").rowcount

    def playback_drop_pending(self, date: str) -> int:
        """Ngày nghỉ: bỏ các khung còn chờ. Xoá hẳn để mở cửa lại thì khung được xếp hàng lại từ đầu."""
        return self._exec("DELETE FROM playback_job WHERE date = ? AND status = 'pending'", (date,)).rowcount

    def playback_open_batches(self) -> list[dict[str, Any]]:
        return self._all("SELECT * FROM playback_batch WHERE status = 'open' ORDER BY created_at")

    def playback_close_batch(self, batch_id: str, status: str, closed_at: str) -> bool:
        """Đóng lượt đúng một lần; trả False nếu lượt đã đóng (không gửi tin trùng)."""
        cur = self._exec("UPDATE playback_batch SET status = ?, closed_at = ? WHERE id = ? AND status = 'open'",
                         (status, closed_at, batch_id))
        return cur.rowcount == 1

    def playback_purge(self, before_date: str) -> None:
        with self._lock:
            self.conn.execute("DELETE FROM playback_job WHERE date < ?", (before_date,))
            self.conn.execute("DELETE FROM playback_batch WHERE date < ? AND status != 'open'", (before_date,))

    def outbox_pending(self) -> list[dict[str, Any]]:
        rows = self._all("SELECT * FROM outbox WHERE status = 'pending' ORDER BY id")
        for row in rows:
            row["payload"] = json.loads(row["payload"])
        return rows
