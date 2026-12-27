# Contract: `ezviz-backend`

Biến môi trường, JSON Lines, mã thoát: giữ theo 002 `contracts/ipc.md` và 001 `contracts/cli.md`.

| Lệnh | Bước | Ghi chú |
|------|------|---------|
| `status --json` | 1 | Chỉ đọc; không tạo thư mục, không tạo DB |
| `settings get` | 1 | Không in secret, chỉ `set`/`not_set` và 4 ký tự cuối appKey |
| `test-connection` | 1 | Token giữ trong bộ nhớ |
| `serve` | 2 | Giữ khoá `run.lock` chung với bản cũ |
| `settings set`, `telegram-link`, `migrate-launchagent [--check]` | 2 | App đang dùng nên phải có |
| `playback <camera> <ngày> <từ> <đến> --ipc` | 3 | Thay cho `python -m ezviz_monitor.playback` |

- Lệnh chưa có ở bước hiện tại: in lỗi ra stderr, mã thoát 1.
- Lỗi cấu hình ở lệnh `status`, `settings get`: stderr `✘ Cấu hình: <trường>: <câu lỗi>` như bản cũ, mã thoát 2.
- Không chuyển: `setup`, `run`, `start`, `stop`, `restart`, `install`, `uninstall`, `cameras`, `alarms`, `probe-*`, `test-notify`, `clips`, `cleanup`, `validate-data`, `migrate-config`. Dùng bản Python trong mã nguồn.
