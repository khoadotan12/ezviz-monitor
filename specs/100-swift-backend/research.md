# Research: Backend Swift

## R1. Tiến trình con hay chạy trong app

- **Decision**: file chạy riêng `ezviz-backend`, app khởi chạy như hiện nay.
- **Rationale**: giữ nguyên hợp đồng 002 và cách dừng êm; backend lỗi không kéo theo giao diện; đổi qua lại giữa hai bản chỉ là đổi file chạy.
- **Alternatives considered**: chạy thẳng trong app: ít tiến trình hơn, nhưng phải thay vòng đời, và không so sánh song song được. Có thể xét sau 1.1.0.

## R2. Đọc TOML

- **Decision**: tự viết bộ đọc cho phần TOML mà `config.toml` dùng: bảng, mảng bảng, khoá có dấu chấm, chuỗi, số, bool, mảng, bảng trong dòng, chú thích. Ngày giờ và cú pháp lạ thì báo lỗi rõ.
- **Rationale**: dự án chưa có phụ thuộc Swift nào; file nhỏ và do app/`setup` ghi.
- **Alternatives considered**: thư viện TOML ngoài: đủ cú pháp hơn nhưng thêm phụ thuộc phải tải và theo dõi.
- **Khác biệt chấp nhận**: phần mô tả sau "sai cú pháp TOML:" không giống từng chữ với bản cũ (bản cũ in câu tiếng Anh của thư viện). FR-S02 chỉ đòi giống tên trường và phần đầu câu ở trường hợp này.

## R3. SQLite khi bản cũ đang chạy

- **Decision**: dùng SQLite3 của macOS. Bước 1 mở `SQLITE_OPEN_READONLY`; nếu `-wal` không có hoặc rỗng (app đã đóng) thì mở thêm `immutable=1`.
- **Rationale**: DB ở chế độ WAL, đọc song song không chặn bản cũ. Khi app đã đóng, mở chỉ-đọc vẫn làm SQLite tạo hoặc ghi lại `-shm`; `immutable` tránh việc đó (FR-S08). Còn dữ liệu trong `-wal` mà thiếu `-shm` thì báo lỗi, không tự phục hồi.
- **Alternatives considered**: chép DB ra chỗ tạm rồi đọc: tạo bản sao chứa token.

## R4. HTTPS, chứng chỉ và proxy

- **Decision**: `URLSession` cấu hình `ephemeral`.
- **Rationale**: dùng kho chứng chỉ của macOS như `truststore`; không ghi cache chứa token ra đĩa.
- **Khác biệt**: Python nghe biến môi trường `HTTPS_PROXY`; `URLSession` theo proxy trong System Settings. App mở từ Finder không có biến đó nên không đổi gì với người dùng; chạy từ Terminal thì hai bản có thể đi hai đường.

## R5. Token khi đối chiếu

- **Decision**: `test-connection` xin token riêng, giữ trong bộ nhớ; không đọc và không ghi token trong DB.
- **Rationale**: đúng cách bản cũ đang làm cho nút Kiểm tra kết nối, vẫn chạy được lúc giám sát.

## R6. Chống lệch quy tắc

- **Decision**: `tests/shared/config_cases.json` chứa cấu hình mẫu và kết quả mong đợi; pytest và `swift test` cùng đọc file này. Mẫu do tay viết, Python là chuẩn khi hai bản khác nhau.
- **Alternatives considered**: chỉ test riêng từng bên: hai bên có thể cùng đạt mà vẫn khác nhau.

## R7. Khi tài liệu cũ khác mã đang chạy

- **Decision**: hành vi của bản 1.0.x là chuẩn. Ví dụ `contracts/config.md` của 001 còn ghi đóng cửa 12:00, mã và 005 là 13:30.

## R9. Thông báo macOS

- **Decision**: gọi `osascript` bằng mảng tham số như bản cũ.
- **Rationale**: `UNUserNotificationCenter` cần tiến trình có bundle riêng, `ezviz-backend` chỉ là file chạy trong bundle của app.
- **Alternatives considered**: gửi về app để app hiện: phải thêm message mới vào hợp đồng 002.

## R8. Chi tiết phải giữ y nguyên

- `last_capture_at` lấy từ tên file thì không có múi giờ; lấy từ DB thì có.
- `today` đếm theo dòng cuối của mỗi `id`; chỉ xét dòng có chứa `"<ngày>"`.
- Số file lấy theo tên file, không theo `events.jsonl`; bỏ qua thư mục bắt đầu bằng dấu chấm.
- `mode` trong `status --json` là `customer_count`/`after_hours`; trong `serve` là `business_hours`/`after_hours`. Khác nhau từ bản cũ; app chỉ so với `business_hours`.
