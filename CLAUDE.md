# Quy ước dự án

- **Nhánh cho feature mới**: mỗi feature mới làm trên nhánh `feat/<số>-<tên-ngắn>`, trùng với thư mục spec, ví dụ `feat/002-macos-app` cho `specs/002-macos-app/`. Không commit thẳng vào `main`.
- Secret (appKey/appSecret, mã xác minh camera, token/chat ID Telegram) chỉ nằm trong `.env`: không commit, không ghi log, không đưa vào thông báo hay `data/`.
- Commit của dự án dùng email `khoa400@gmail.com` (đã cấu hình riêng cho repo).
- Test Python: `uv run --system-certs pytest`; test app: `swift test` trong `macos/`.
