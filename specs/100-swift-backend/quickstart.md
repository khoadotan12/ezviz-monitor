# Quickstart: kiểm tra bản Swift

## Bước 1 — chỉ đọc, an toàn khi app đang chạy

```bash
swift build --package-path macos --product ezviz-backend
```

```bash
uv run --system-certs python scripts/compare_backends.py --connection
```

Mong đợi: không có dòng `different`, mã thoát 0; app vẫn giám sát; không file nào trong thư mục dự án đổi vì bản Swift.

## Bộ mẫu chung

```bash
uv run --system-certs pytest -q tests/unit/test_shared_cases.py
```

```bash
swift test --package-path macos --filter EZVIZBackendTests
```

## Bước 2–3 — thư mục riêng

Đặt `EZVIZ_MONITOR_PROJECT_DIR`, `EZVIZ_MONITOR_STATE_DIR`, `EZVIZ_MONITOR_LOG_DIR` tới thư mục thử; `config.toml` thử tắt `[notify]`. Chụp và tải video chỉ thử theo FR-S10.

## Bước 4

Xem US4 trong [spec.md](spec.md).
