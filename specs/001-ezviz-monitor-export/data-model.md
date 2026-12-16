# Data Model: EZVIZ Monitor

**Feature**: `001-ezviz-monitor-export` | **Plan**: [plan.md](plan.md)

Dữ liệu chia ở 3 nơi, ứng với 3 mức độ nhạy cảm:

| Nơi | Chứa gì | Ai đọc |
|-----|---------|--------|
| `.env` (gốc dự án) | Secret: appKey, appSecret, mã xác minh camera, Telegram token và chat ID | Chỉ tool |
| `config.toml` (gốc dự án) và state DB (`~/Library/Application Support/ezviz-monitor/state.db`) | Cấu hình thường; state vận hành (có token) | Tool, người dùng sửa tay `config.toml` |
| `data/` | Ảnh, clip, `events.jsonl`, `README_for_ChatGPT.md` | Người dùng, ChatGPT |

---

## 1. Secrets (`.env`)

| Biến | Bắt buộc | Ghi chú |
|------|----------|---------|
| `EZVIZ_APP_KEY` | ✅ | |
| `EZVIZ_APP_SECRET` | ✅ | |
| `EZVIZ_API_BASE` | — | Mặc định `https://open.ezvizlife.com`, chỉ dùng để lấy token. Các lệnh gọi sau dùng `areaDomain` |
| `EZVIZ_VALIDATE_CODE_<TÊN>` | — | 6 chữ in hoa dưới đáy camera, ví dụ `EZVIZ_VALIDATE_CODE_C6N`. Chỉ dùng để `setup` tắt mã hoá giúp; tắt xong có thể xoá. Tool không giải mã ảnh hay video |
| `TELEGRAM_BOT_TOKEN` | ✅ để báo Telegram | |
| `TELEGRAM_CHAT_ID` | ✅ để báo Telegram | Lệnh thiết lập tự điền qua `getUpdates` |

**Ràng buộc**:
- Giá trị secret được đăng ký vào bộ lọc log ngay khi đọc (R13).
- Không có chỗ nào ghi secret ra `data/`, thông báo hay stdout. Lệnh `status` chỉ in `****abcd`.

## 2. Config (`config.toml`)

| Trường | Kiểu | Mặc định | Ràng buộc |
|--------|------|----------|-----------|
| `data_dir` | path | `"data"` | Tương đối với dự án hoặc tuyệt đối. Không được trùng gốc dự án và không được chứa `.env` |
| `retention_days` | int | 30 | ≥ 1 |
| `schedule.open_start` / `open_end` | `"HH:MM"` | `"06:00"` / `"12:00"` | `open_start < open_end` (chưa hỗ trợ qua nửa đêm) |
| `schedule.daily_job_delay_minutes` | int | 15 | ≥ 0. Chờ sau `open_end` rồi mới cắt clip và tổng kết, để kịp sự kiện lên cloud trễ (FR-029, FR-040) |
| `schedule.alarm_poll_seconds` | int | 60 | ≥ 30 |
| `schedule.status_poll_seconds` | int | 120 | ≥ 60. Để báo offline trong 5 phút (SC-006) |
| `schedule.sd_check_hours` | int | 6 | ≥ 1 |
| `schedule.snapshot_minutes` | int | 15 | ≥ 1; chỉ áp dụng trong giờ mở cửa |
| `schedule.door_snapshot_seconds` | int | 60 | ≥ 30; `0` = tắt. Camera cửa, chỉ trong giờ mở cửa (FR-026) |
| `abnormal.alarm_types` | `"all"` hoặc list[int] | `"all"` | Loại sự kiện tính là bất thường ngoài giờ (FR-039) |
| `abnormal.notify_group_seconds` | int | 60 | Tin bất thường đầu tiên gửi ngay; các sự kiện tiếp theo của cùng camera trong khoảng này gộp thành 1 tin (FR-015) |
| `customer.person_alarm_types` | `"all"` hoặc list[int] | `"all"` | Loại sự kiện dùng để cắt clip; Spike S0-2 điền mã chính xác |
| `clips.enabled` | bool | theo kết quả S0-4 | `false` thì dùng dữ liệu dự phòng (FR-032) |
| `clips.pre_seconds` / `post_seconds` | int | 5 / 10 | ≥ 0 |
| `clips.merge_gap_seconds` | int | 10 | ≥ 0 |
| `clips.max_seconds` | int | 60 | 10–300 |
| `clips.max_concurrent` | int | 2 | 1–2 (gói miễn phí có 3 kênh). S0-4 thử 2 luồng; không được thì đặt 1 (R7) |
| `clips.height` / `fps` | int | 720 / 10 | |
| `clips.keep_source` | bool | false | FR-031 |
| `disk.min_free_gb` | float | 5 | Cảnh báo ổ đĩa sắp đầy |
| `[[cameras]]` | list | — | Ít nhất 1 camera |

**Camera (`[[cameras]]`)**:

| Trường | Kiểu | Ràng buộc |
|--------|------|-----------|
| `name` | str | Duy nhất. Chỉ gồm `[A-Za-z0-9_-]`, dài 1–32. Dùng làm tên thư mục. Tên mặc định khi thiết lập (FR-035): lấy tên trong app, bỏ dấu tiếng Việt (`đ` → `d`), khoảng trắng → `_`, bỏ ký tự khác, cắt còn 32 ký tự; rỗng thì dùng model, rồi đến 4 ký tự cuối của serial; trùng thì thêm `_2`, `_3` |
| `serial` | str | Duy nhất. Phải có trong `device/list` của tài khoản khi thiết lập |
| `channel` | int | Mặc định 1 |
| `door` | bool | Trong các camera `enabled = true`, có **đúng 1 camera** `door = true` (FR-024) |
| `door_description` | str | Mô tả vị trí cửa, đưa vào `README_for_ChatGPT.md` |
| `enabled` | bool | Mặc định `true`. `false` thì ngừng theo dõi nhưng giữ dữ liệu cũ |

## 3. State DB (SQLite, quyền 0600)

### `token`
| Cột | Kiểu | Ghi chú |
|-----|------|---------|
| `access_token` | TEXT | **Secret**; không đọc ra ngoài client |
| `area_domain` | TEXT | |
| `expire_at_ms` | INTEGER | Lấy token mới khi còn dưới 24 giờ hoặc gặp lỗi `10002` |

### `camera_state` (khoá: `serial`)
| Cột | Kiểu | Ghi chú |
|-----|------|---------|
| `serial`, `name` | TEXT | |
| `online` | INTEGER NULL | NULL = chưa biết |
| `last_online_at` | TEXT ISO | |
| `disk_num`, `disk_state` | INTEGER, TEXT | Từ `device/status/get` |
| `disk_ok` | INTEGER NULL | |
| `last_sd_check_at` | TEXT ISO | |
| `missing_from_account` | INTEGER | 1 nếu camera không còn trong tài khoản (edge case) |
| `encrypted` | INTEGER NULL | |

**Chuyển trạng thái `online`** (FR-012, SC-006):
```
NULL ──(poll)──▶ 1 / 0          (lần đầu: ghi 1 bản ghi status, không báo)
   1 ──(poll: status=0)──▶ 0    → bản ghi status + báo "X offline" (1 lần)
   0 ──(poll: status=1)──▶ 1    → bản ghi status + báo "X online trở lại"
   * ──(không còn trong device/list)──▶ missing_from_account=1 → báo 1 lần, ngừng poll camera đó
```

### `checkpoint` (khoá: `serial`)
| Cột | Kiểu | Ghi chú |
|-----|------|---------|
| `last_alarm_time_ms` | INTEGER | Thời điểm sự kiện mới nhất đã xử lý xong |
| `last_poll_at` | TEXT ISO | Lần lấy sự kiện thành công gần nhất (poll hoặc bắt kịp), ghi cả khi không có sự kiện mới. Cũ hơn 2 lần `schedule.alarm_poll_seconds` (Mac vừa ngủ dậy hoặc mất mạng lâu) thì lượt kế tiếp chạy bắt kịp thay cho poll (FR-002) |

Mỗi lần poll lấy từ `max(last_alarm_time_ms − 10 phút, now − 7 ngày)` đến `now` (R5). Camera chưa có checkpoint (lần chạy đầu, hoặc camera mới thêm) chỉ lấy từ `now − 24 giờ` (FR-006).

### `seen_alarm` (khoá: `alarm_id`)
| Cột | Kiểu | Ghi chú |
|-----|------|---------|
| `alarm_id` | TEXT PK | Từ EZVIZ |
| `serial` | TEXT | |
| `alarm_time_ms` | INTEGER | |
| `record_id` | TEXT | `id` của dòng trong `events.jsonl` |
| `image_status` | TEXT | Dùng để thử tải lại ảnh `missing`/`failed` |

Một sự kiện chỉ được ghi vào `events.jsonl` sau khi đã có dòng `seen_alarm`, và cả hai được commit theo thứ tự an toàn (FR-008, SC-003):
1. Tải ảnh ra file tạm.
2. Rename file ảnh.
3. Append JSONL và fsync.
4. INSERT `seen_alarm` và cập nhật checkpoint trong 1 transaction.

Nếu tiến trình chết giữa bước 3 và 4, lần sau tool thấy `record_id` = `ezviz-<alarmId>` đã có trong JSONL (nhờ chỉ mục khởi động), nên không ghi lại lần nữa.

### `outbox` (tin Telegram chờ gửi lại)

Tin Telegram được gửi ngay khi có thông báo; chỉ tin gửi lỗi mới vào bảng này (FR-016).

| Cột | Kiểu | Ghi chú |
|-----|------|---------|
| `id` | INTEGER PK | |
| `kind` | TEXT | `message` \| `photo` \| `media_group` |
| `payload` | TEXT JSON | Văn bản và đường dẫn ảnh cục bộ. Không chứa token |
| `attempts` | INTEGER | |
| `next_attempt_at` | TEXT ISO | Backoff: 30 giây → 1 → 2 → 5 → 15 phút, lặp tối đa 24 giờ |
| `status` | TEXT | `pending` → `sent` \| `expired` (quá 24 giờ). Các tin `expired` được gộp thành 1 tin "N thông báo chưa gửi được" khi Telegram gửi lại được (FR-016) |

### `day_job` (khoá: `date`, `camera`)
| Cột | Kiểu | Ghi chú |
|-----|------|---------|
| `date` | TEXT `YYYY-MM-DD` | |
| `camera` | TEXT | Camera cửa |
| `clips_status` | TEXT | `pending` → `running` → `done` \| `fallback` \| `partial`. `partial` được thử lại khi `attempts` < 3; `running` còn sót lúc tiến trình khởi động (tiến trình trước bị dừng giữa chừng) tính là một lượt thất bại |
| `clips_total` / `clips_done` | INTEGER | Tiến độ cho `status` |
| `fallback_reason` | TEXT NULL | Ví dụ `playback_unsupported`, `sd_error`, `quota` |
| `summary_sent_at` | TEXT NULL | Tin tổng kết (FR-040): gửi khi cắt clip xong, hoặc sau 30 phút với số liệu hiện có |
| `coverage_written` | INTEGER | |
| `attempts` | INTEGER | Số lượt cắt clip đã chạy cho ngày này, tối đa 3 |
| `next_attempt_at` | TEXT NULL | Lượt thử lại kế tiếp, cách lượt trước 30 phút |

Chỉ xử lý những ngày còn trong 7 ngày gần nhất, không sớm hơn `meta.first_run_date`, và đã qua `open_end` + `daily_job_delay_minutes`. Chạy lại một ngày (`clips --date`) thì đặt lại `attempts = 0` và ghi thêm bản `coverage` mới cùng `id`.

### `meta` (1 dòng)
| Cột | Kiểu | Ghi chú |
|-----|------|---------|
| `first_run_date` | TEXT `YYYY-MM-DD` | Ngày tạo state DB, thường là ngày chạy `setup` lần đầu. Job buổi sáng không xử lý ngày trước ngày này (FR-040) |

## 4. Bản ghi metadata (`data/events.jsonl`)

Mỗi dòng là một JSON object, UTF-8. Schema chính thức ở [contracts/events-jsonl.schema.json](contracts/events-jsonl.schema.json).

**Trường chung (mọi `type`)**:

| Trường | Kiểu | Ghi chú |
|--------|------|---------|
| `id` | str | `ezviz-<alarmId>` (sự kiện); `clip-<camera>-<YYYYMMDD-HHMMSS>` theo giờ bắt đầu (clip); `coverage-<YYYY-MM-DD>-<camera>` (coverage); UUID (`scheduled`, `status`). Mã cố định giúp chạy lại không tạo bản ghi trùng |
| `type` | enum | `event` \| `scheduled` \| `video_clip` \| `status` \| `coverage` |
| `camera` | str | Tên camera trong config |
| `device_serial` | str | |
| `timestamp` | str ISO 8601 có múi giờ | Giờ sự kiện, giờ chụp, giờ bắt đầu clip, hoặc giờ tạo bản ghi |
| `date` | str `YYYY-MM-DD` | Theo giờ địa phương |
| `window` | enum | `customer_count` \| `after_hours` |
| `abnormal` | bool | Chỉ `true` khi ngoài giờ và là: sự kiện thuộc `abnormal.alarm_types`, hoặc bản ghi `status` có `status_kind` là `offline`, `sd_error`, `no_sd` (FR-039). Mọi bản ghi khác là `false` |
| `source` | enum | `catchup` \| `live` \| `daily_job` |
| `camera_online` | bool \| null | |

**Trường riêng theo `type`**:

| `type` | Trường thêm |
|--------|-------------|
| `event` | `event_type` (int, `alarmType` gốc), `event_name` (str), `image`, `image_status` |
| `scheduled` | `image`, `image_status` |
| `video_clip` | `clip`, `clip_start`, `clip_end`, `duration_s`, `alarm_ids` (list), `clip_status` |
| `status` | `status_kind` (`online` \| `offline` \| `sd_ok` \| `sd_error` \| `no_sd` \| `removed_from_account` \| `capture_skipped`), `detail` |
| `coverage` | `open_start`, `open_end`, `events_count`, `person_events_count`, `clips_count`, `clips_total_s`, `scheduled_count`, `gaps` (list `{from,to,reason}`), `clip_fallback_reason` |

**Giá trị `image_status`**: `ok` \| `missing` (sự kiện chưa có ảnh; ảnh có thể lên cloud muộn, thử lại tối đa 24 giờ) \| `failed` (tải lỗi, sẽ thử lại tối đa 24 giờ) \| `encrypted` (camera còn bật mã hoá; tool không giải mã). **Giá trị `clip_status`**: `ok` \| `failed` \| `encrypted`.

**Quy tắc kiểm tra** (SC-004):
- `image` và `clip` là đường dẫn tương đối với `data/`, dùng dấu `/`. Nếu `*_status == "ok"` thì file phải tồn tại.
- Mỗi file JPG/MP4 trong `data/` có **đúng một** dòng trỏ tới nó.
- File chỉ được ghi thêm (append), không sửa dòng cũ, trừ lúc dọn dữ liệu hằng ngày (FR-020): khi đó file được ghi lại, bỏ các dòng quá hạn. Mỗi `id` thường chỉ có 1 dòng. Có 2 ngoại lệ, đều ghi thêm dòng mới cùng `id`: chạy lại xử lý một ngày (bản `coverage` mới), và tải lại ảnh hoặc clip: dòng đầu có `*_status: "failed"` và `image`/`clip` = `null`; khi tải lại thành công thì append thêm một dòng cùng `id`, có `"ok"` và đường dẫn file. Người đọc lấy **dòng cuối cùng** của mỗi `id`. Quy tắc này được ghi trong `README_for_ChatGPT.md`.

## 5. Đặt tên file media

```
data/snapshots/<camera>/<YYYY-MM-DD_HH-MM-SS>[_N].jpg
data/clips/<camera>/<YYYY-MM-DD_HH-MM-SS>[_N].mp4
```
- Giờ địa phương của Mac, lấy theo giờ sự kiện, giờ chụp, hoặc giờ bắt đầu clip.
- `_N` bắt đầu từ `_2` khi trùng tên.
- Ghi ra `*.part`, xong mới `os.replace()` sang tên thật, nên không bao giờ có file dở.

## 6. Cửa sổ clip (thuật toán, FR-030a)

Đầu vào: danh sách thời điểm `t_i` của các sự kiện "người" ở camera cửa trong `[open_start, open_end)`, đã sắp xếp.

```
windows = []
for t in times:
    w = [t - pre, t + post]
    if windows and w.start - windows[-1].end < merge_gap:
        windows[-1].end = max(windows[-1].end, w.end)
        windows[-1].alarms.append(alarm)
    else:
        windows.append(w)
# Tách cửa sổ dài hơn max_seconds thành các đoạn liên tiếp ≤ max_seconds
# Cắt mép theo [open_start − pre, open_end + post]
```

**Bất biến**: mọi `t_i` đều nằm trong ít nhất một clip (SC-010); không clip nào dài quá `max_seconds`.

Với mặc định `pre = 5`, `post = 10`, `merge_gap = 10`: hai lần phát hiện cách nhau dưới 25 giây nằm chung một clip (FR-030a).

**Chạy lại** (`clips --date`, hoặc lượt thử lại của ngày `partial`): các khoảng đã có clip `ok` của ngày đó (theo bản ghi `video_clip`) được coi là đã phủ. Mỗi cửa sổ mới chỉ cắt phần chưa được phủ; mỗi phần là một clip riêng, `id` theo camera và giờ bắt đầu của phần đó. Nhờ vậy các clip không chồng lên nhau, và sự kiện lên cloud muộn vẫn nằm trong một clip (FR-031).
