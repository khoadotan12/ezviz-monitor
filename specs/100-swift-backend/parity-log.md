# Nhật ký đối chiếu

## 2026-12-27 — Bước 1 (chỉ đọc)

Bản đối chứng: 1.0.12, app đang giám sát trong giờ mở cửa.

| Kiểm tra | Kết quả |
|----------|---------|
| `status --json` trên dữ liệu thật | 104 trường giống, 0 khác; bỏ qua `ts`, `disk_free_gb`, `storage_bytes` (video đang tải về nên luôn tăng) |
| `settings get` | 39 giống, 0 khác |
| `test-connection` với tài khoản thật | 32 giống, 0 khác |
| Bản sao tĩnh của ảnh và `events.jsonl` (gồm `storage_bytes`), trong giờ và ngoài giờ | 81 giống, 0 khác ở mỗi lượt |
| Bộ mẫu cấu hình chung | 83/83 ở cả hai bản |
| Chạy với mọi thao tác ghi file bị macOS chặn (`sandbox-exec`) | `status`, `settings get` chạy bình thường → không ghi gì (SC-S05) |
| Thời gian `status` | 0,04 giây |
| File chạy bản release | 0,5 MB (mới có bước 1) |

Khác biệt cố ý:

- Mất mạng lúc `test-connection`: bản cũ in lỗi ra stderr, không có JSON; bản Swift trả `{"ok": false, "error": …}` đúng hợp đồng 002.
- Phần mô tả sau "sai cú pháp TOML:" (R2).

Chưa kiểm được: chưa chạy sau proxy; chưa thử với state DB của version cũ thật (chỉ có DB giả thiếu cột).
