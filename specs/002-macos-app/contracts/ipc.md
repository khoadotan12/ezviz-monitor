# Contract: giao tiếp app ↔ backend

App khởi chạy backend bằng mảng tham số (không qua shell):

```
<python> -m ezviz_monitor serve
```

với môi trường `EZVIZ_MONITOR_PROJECT_DIR=<workspace>` và `PATH` có thêm `/opt/homebrew/bin:/usr/local/bin`.

- **stdout**: chỉ dùng cho JSON, mỗi dòng một object UTF-8 (JSON Lines).
- **stderr**: log dạng chữ (đã che secret), app chỉ đọc để hiển thị khi lỗi.
- **stdin**: lệnh JSON, mỗi dòng một object. **EOF trên stdin = app đã mất → backend dừng êm và thoát** (FR-104).
- Backend cũng thoát nếu tiến trình cha đổi (`os.getppid()` khác lúc khởi động).

## Backend → app

| `type` | Trường | Khi nào |
|--------|--------|---------|
| `hello` | `version`, `pid`, `project` | Ngay khi khởi động |
| `state` | xem dưới | Sau khởi động, mỗi 5 giây, và ngay sau mỗi thay đổi đáng kể |
| `activity` | `ts`, `level` (`info`/`warning`/`error`), `category` (`lifecycle`/`camera`/`snapshot`/`api`/`alarm`/`notify`/`system`), `message` | Mỗi dòng log INFO trở lên của backend |
| `result` | `id`, `ok`, `data` hoặc `error` | Trả lời một lệnh có `id` |
| `fatal` | `code`, `message` | Lỗi khiến backend không chạy được (cấu hình sai, khoá đang bị giữ…) ngay trước khi thoát |
| `stopped` | — | Ngay trước khi thoát êm |

`state`:

```json
{
  "type": "state",
  "ts": "2026-12-16T09:00:05+07:00",
  "started_at": "2026-12-16T08:30:00+07:00",
  "mode": "business_hours",
  "open_start": "06:00", "open_end": "12:00", "timezone": "Asia/Ho_Chi_Minh",
  "last_sync_at": "2026-12-16T09:00:01+07:00",
  "next_capture_at": "2026-12-16T09:01:00+07:00",
  "today": {"date": "2026-12-16", "snapshots": 120, "events": 7},
  "storage_bytes": 123456789,
  "data_dir": "/…/data",
  "cameras": [
    {"name": "C6N", "serial_tail": "1275", "model": "CS-C6N", "door": true, "enabled": true,
     "online": true, "snapshot_seconds": 60,
     "last_capture_at": "…", "last_capture_image": "snapshots/C6N/2026-12-16_09-00-00.jpg",
     "next_capture_at": "…", "last_error": null}
  ]
}
```

`cleanup_prompt` (007): `null`, hoặc đề nghị dọn đang chờ trả lời: `{"id", "days": ["2026-12-20"], "snapshots", "playback", "bytes", "old_before", "old_lines", "old_files"}`.

`closed_today` (bool), `closed_days` (danh sách `YYYY-MM-DD` từ hôm nay trở đi): ngày quán nghỉ (010). Ngày nghỉ thì `mode` luôn là `after_hours`.

`mode`: `business_hours` hoặc `after_hours`. Thời gian theo ISO 8601 có múi giờ, `null` nếu chưa có. Ảnh là đường dẫn tương đối với `data_dir`.

## App → backend

| `cmd` | Tham số | Kết quả `data` |
|-------|---------|----------------|
| `capture_now` | `camera` | `{"image": "snapshots/…jpg"}` |
| `cleanup` | `prompt` (id trong `state.cleanup_prompt`), `confirm` (bool) | `{"deleted": 118}`; `confirm: false` thì không xoá, hôm sau hỏi lại; id đã cũ thì báo lỗi, không xoá |
| `closed_days` | `days` (`["2026-12-26"]`), `closed` (bool) | `{"changed": ["2026-12-26"]}`; ngày đã qua hoặc quá một năm tới thì báo lỗi, không đổi gì |
| `refresh` | — | gửi ngay một `state` |
| `shutdown` | — | dừng êm, gửi `stopped`, thoát mã 0 |

Mọi lệnh có thể kèm `id` (chuỗi) để nhận `result`.

## Lệnh một lần (không cần giám sát đang chạy)

Đều in **một** object JSON ra stdout, mã thoát theo `contracts/cli.md` của 001.

| Lệnh | Đầu vào | Đầu ra |
|------|---------|--------|
| `status --json` | — | như `state` (không có `started_at`), cộng `monitoring_pid` nếu có tiến trình đang giữ khoá |
| `settings get` | — | cấu hình đang dùng + trạng thái secret (chỉ `set`/`not_set` và 4 ký tự cuối appKey) |
| `settings set` | JSON trên **stdin** | `{"ok": true}` hoặc `{"ok": false, "field": "...", "error": "..."}`; kiểm tra bằng `parse_config` trước khi ghi; giữ chú thích |
| `test-connection` | — | `{"ok": bool, "cameras": [...], "error": "..."}` |
| `migrate-launchagent [--check]` | — | `{"installed": bool, "running": bool, "helper_app": bool}`; không `--check` thì chuyển đổi và trả `{"ok": true, "backup": "..."}` |

`settings set` nhận các khoá: `open_start`, `open_end`, `retention_days`, `data_dir`, `macos_notifications`, `telegram_enabled`, `telegram_bot_token` (chỉ ghi vào `.env`), `cameras` (danh sách `{serial, name, enabled, door, snapshot_seconds}`).
