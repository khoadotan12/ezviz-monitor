# Contract: đối chiếu hai bản

`scripts/compare_backends.py [--connection]` chạy lần lượt Python → Swift → Python với cùng thư mục, in bảng `ParityRow` (data-model.md).

- So `status --json`, `settings get`; thêm `--connection` thì so `test-connection`.
- Che serial (chỉ 4 ký tự cuối), không in giá trị secret.
- Mã thoát 0 khi không có `different`; 1 khi có.
- Không ghi file nào. Bản Python dùng để đối chiếu là lệnh đang có, vẫn mở state DB như khi app gọi.

Bộ mẫu chung: `tests/shared/config_cases.json`, xem `ConfigCase`. Thêm quy tắc cấu hình mới ở bản nào cũng phải thêm mẫu.
