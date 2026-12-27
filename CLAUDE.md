# Quy ước dự án

- **Nhánh cho feature mới**: mỗi feature mới làm trên nhánh `feat/<số>-<tên-ngắn>`, trùng với thư mục spec, ví dụ `feat/002-macos-app` cho `specs/002-macos-app/`. Không commit thẳng vào `main`.
- **Version và tag**: mỗi nhánh merge vào `main` là một version mới, tăng số cuối (1.0.12 → 1.0.13). Trước khi merge, sửa version ở `pyproject.toml`, `src/ezviz_monitor/__init__.py` và `uv.lock` cho khớp. Merge và push `main` xong thì đánh tag `v<version>` trên commit đó và push tag. Không di chuyển hay ghi đè tag đã push.
- Secret (appKey/appSecret, mã xác minh camera, token/chat ID Telegram) chỉ nằm trong `.env`: không commit, không ghi log, không đưa vào thông báo hay `data/`.
- Commit của dự án dùng email `khoa400@gmail.com` (đã cấu hình riêng cho repo).
- Test Python: `uv run --system-certs pytest`; test app: `swift test` trong `macos/`.
