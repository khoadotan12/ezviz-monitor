# Data Model: Backend Swift

Không thêm trường hay bảng nào vào dữ liệu đang có. Định nghĩa gốc:

| Dữ liệu | Định nghĩa gốc |
|---------|----------------|
| `.env` | 001 data-model §1 |
| `config.toml` | 001 data-model §2, cộng `media_retention_days`, `[playback]`, `auto_playback`, `snapshot_seconds`, `[notify]` (002, 005); giá trị mặc định theo 1.0.x (R7) |
| `state.db` | `SCHEMA` trong `src/ezviz_monitor/store/state.py` |
| `events.jsonl` | 001 `contracts/events-jsonl.schema.json` (schema `source` có thêm `manual`) |
| `state`, lệnh một lần | 002 `contracts/ipc.md` |

## Thực thể mới (không lưu ra đĩa của người dùng)

### `ConfigCase` (trong `tests/shared/config_cases.json`)

| Trường | Ràng buộc |
|--------|-----------|
| `name` | bắt buộc, không trùng |
| `toml` | bắt buộc, nội dung `config.toml` |
| `error_field` | `null` nếu hợp lệ, ngược lại là tên trường lỗi |
| `error` | câu lỗi đầy đủ; `null` khi hợp lệ hoặc khi lỗi cú pháp TOML (R2) |
| `expect` | các giá trị cần kiểm khi hợp lệ |

### `ParityRow` (báo cáo đối chiếu)

| Trường | Ràng buộc |
|--------|-----------|
| `path` | đường dẫn trường, ví dụ `cameras[0].online` |
| `python`, `swift` | giá trị đã che secret và serial |
| `result` | `same`, `different`, `ignored` |

`ignored` chỉ dành cho `ts`, `disk_free_gb` và những trường đổi trong lúc đo: khi đó chạy lại bản cũ lần hai, trường nào chính bản cũ cũng đổi thì ghi `ignored`.
