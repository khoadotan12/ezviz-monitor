# Feature Specification: Backend Swift cho EZVIZ Monitor

**Feature Branch**: `feat/100-swift-backend`

**Created**: 2026-12-27

**Status**: Implemented

**Input**: "chuyển sang swift luôn thì sao" · "tách code qua nhánh feat/100-xxxxx mới, sau này đánh tag là version 1.1.0, làm thử trước từng bước đề xuất, cần chạy lại speckit để kiểm tra conflict"

> Yêu cầu của feature này đánh số `FR-S..` và `SC-S..`, vì `FR-1xx`/`SC-1xx` đã thuộc feature 002.

## User Scenarios & Testing *(mandatory)*

Backend là phần chạy nền của app: chụp ảnh, tải video, lưu dữ liệu, gửi thông báo. "Bản cũ" là backend Python đang dùng (1.0.x), "bản mới" là backend Swift.

### User Story 1 - Bản mới đọc đúng những gì đang có (Priority: P1)

Chủ quán có sẵn cấu hình, tài khoản EZVIZ và nhiều ngày dữ liệu. Bản mới phải hiểu đúng tất cả, không bắt thiết lập lại, và chưa được ghi hay xoá gì.

**Why this priority**: Đọc sai cấu hình hoặc dữ liệu thì mọi bước sau đều sai. Bước này chỉ đọc nên thử được ngay trên dữ liệu thật mà không rủi ro.

**Independent Test**: Chạy bản mới ở chế độ chỉ đọc trên thư mục thật, so từng trường với bản cũ.

**Acceptance Scenarios**:

1. **Given** cấu hình và dữ liệu hiện có, **When** bản mới đọc trạng thái, **Then** giờ mở cửa, camera, ngày nghỉ, số ảnh, số video, ngày sắp hỏi xoá giống hệt bản cũ.
2. **Given** cấu hình sai (thiếu camera cửa, giờ mở sau giờ đóng, tên trùng…), **When** bản mới đọc, **Then** báo cùng trường lỗi và cùng câu lỗi như bản cũ.
3. **Given** tài khoản EZVIZ đang dùng, **When** bản mới hỏi danh sách camera, **Then** trả đúng các camera và tình trạng online như bản cũ.
4. **Given** bản cũ đang giám sát, **When** bản mới chạy ở chế độ chỉ đọc, **Then** bản cũ không bị gián đoạn và không file nào bị đổi.

---

### User Story 2 - Bản mới giám sát hằng ngày (Priority: P2)

Bản mới tự chụp ảnh theo lịch, lưu sự kiện, gửi thông báo, tôn trọng ngày nghỉ và hỏi trước khi dọn dữ liệu, y như bản cũ.

**Why this priority**: Đây là việc app làm cả ngày; có US1 mới làm được.

**Independent Test**: Chạy bản mới với thư mục dữ liệu thử và camera giả lập qua mọi tình huống đã có test ở bản cũ.

**Acceptance Scenarios**:

1. **Given** giờ mở cửa, **When** tới lượt chụp, **Then** có ảnh và một dòng dữ liệu đúng định dạng hiện có.
2. **Given** ngày nghỉ, **When** mở app, **Then** không tự chụp, không tự tải; tới giờ đóng cửa thì xoá ảnh và video đúng như 010 và 012.
3. **Given** tới lượt dọn dữ liệu, **When** người dùng chưa đồng ý, **Then** không file nào bị xoá.
4. **Given** camera mất kết nối ngoài giờ, **When** đủ thời gian xác nhận, **Then** gửi đúng một tin.

---

### User Story 3 - Bản mới tải video thẻ nhớ (Priority: P3)

Bản mới tự tải video giờ mở cửa và tải tay theo khoảng giờ, giữ phần đã tải khi mất mạng hoặc Mac ngủ.

**Why this priority**: Phần phức tạp và dễ hỏng nhất, nên làm sau khi nền đã vững.

**Independent Test**: Tải cùng một khung giờ đã qua bằng hai bản, lần lượt chứ không cùng lúc, rồi so các đoạn thu được.

**Acceptance Scenarios**:

1. **Given** một khung 30 phút đã qua, **When** bản mới tải, **Then** tên file, độ dài và phần phủ giờ tương đương bản cũ.
2. **Given** đang tải thì mất mạng, **When** có mạng lại, **Then** giữ phần đã có, tải tiếp phần thiếu, không tính là một lần thử.
3. **Given** tải tay và tự tải cùng lúc, **Then** tổng số luồng không vượt quá giới hạn hiện có.

---

### User Story 4 - Thay hẳn mà không mất gì (Priority: P4)

Sau vài ngày mở cửa chạy thử đạt, app chuyển sang bản mới. Nếu có vấn đề, chủ quán quay lại bản 1.0.x mà không mất dữ liệu.

**Why this priority**: Chỉ làm khi US1–US3 đã đạt.

**Independent Test**: Cài 1.1.0 đè lên 1.0.x, dùng một ngày, cài lại 1.0.x, kiểm tra dữ liệu và cài đặt.

**Acceptance Scenarios**:

1. **Given** đang dùng 1.0.x, **When** cài 1.1.0, **Then** mọi cài đặt, ngày nghỉ, dữ liệu còn nguyên và giám sát tự chạy.
2. **Given** đang dùng 1.1.0, **When** cài lại 1.0.x, **Then** bản cũ chạy tiếp trên cùng dữ liệu.

### Edge Cases

- Hai bản cùng muốn giám sát một thư mục trạng thái: bản sau phải dừng và báo rõ, như hai app hiện nay.
- Bản thử và bản đang dùng gọi camera cùng lúc: chụp cách nhau dưới 4 giây thì EZVIZ báo lỗi, và tổng luồng video có thể vượt giới hạn. Bản thử phải nhường bản đang dùng.
- Dòng dữ liệu ghi dở hoặc sai định dạng: bỏ qua như bản cũ, không dừng.
- Cơ sở dữ liệu trạng thái từ version cũ hơn, thiếu cột: vẫn đọc được.
- Mạng công ty kiểm tra HTTPS bằng chứng chỉ riêng, hoặc có proxy.

## Requirements *(mandatory)*

### Functional Requirements

**Giữ nguyên hành vi**

- **FR-S01**: Bản mới PHẢI giữ định dạng của thư mục dữ liệu, file cấu hình, file secret và dữ liệu trạng thái, theo các hợp đồng của 001, 002 và phần bổ sung ở 005–012. Khi tài liệu cũ khác bản 1.0.x đang chạy thì bản đang chạy là chuẩn. Trước khi hết 1.1.x KHÔNG đổi cấu trúc dữ liệu trạng thái, để quay lại được (FR-S15).
- **FR-S02**: Bản mới PHẢI kiểm tra cấu hình theo cùng quy tắc, cùng tên trường lỗi và cùng câu lỗi như bản cũ.
- **FR-S03**: Giao diện app KHÔNG đổi về tính năng, kể cả trong lúc chạy thử (không thêm nút chọn backend); phần trao đổi giữa giao diện và backend giữ đúng hợp đồng của 002.
- **FR-S04**: Mọi câu hiển thị từ bản mới PHẢI có bản tiếng Anh, có kiểm tra tự động như 006.
- **FR-S05**: Bản mới PHẢI áp dụng đủ hành vi hiện hành của 005 và 007–012: lịch, khung tải, hỏi trước khi dọn, ngày nghỉ, câu báo cáo cho ChatGPT.

**An toàn**

- **FR-S06**: Secret KHÔNG được xuất hiện trong log, dữ liệu, giao diện, tham số lệnh hay lịch sử git; log che secret và phần truy vấn của URL như bản cũ.
- **FR-S07**: Không bao giờ có hai backend giám sát trên cùng thư mục trạng thái, dù là hai bản khác nhau.
- **FR-S08**: Bước 1 PHẢI chỉ đọc: không tạo, sửa, xoá file nào trong thư mục dự án và thư mục trạng thái; không gửi lệnh làm thay đổi camera.

**Chạy thử**

- **FR-S09**: Chạy thử có hai giai đoạn. **Giai đoạn A** (bước 1–3): bản cũ vẫn giám sát; bản mới PHẢI dùng thư mục dữ liệu và thư mục trạng thái riêng, không gửi thông báo thật và không đụng dữ liệu thật.
- **FR-S10**: Ở giai đoạn A, bản mới KHÔNG chụp định kỳ và KHÔNG tải video. Hai việc đó chỉ được đối chiếu khi bản cũ không dùng camera (ngoài giờ mở cửa và không còn khung đang tải, hoặc app đã thoát). Ngoại lệ do người dùng yêu cầu ngày 2026-12-28: trong giờ mở cửa, bản mới được chụp thử vài ảnh và tải lại **một khung 30 phút** hôm đó để so với bản cũ, và chỉ tải khi bản cũ không còn khung nào chờ.
- **FR-S17**: **Giai đoạn B** (đầu bước 4): bản mới thay bản cũ trên dữ liệu thật trong 3 ngày mở cửa. Chỉ bắt đầu khi giai đoạn A đạt, người dùng đồng ý, và đã sao lưu cấu hình cùng dữ liệu trạng thái (bản sao để ngoài thư mục dữ liệu, quyền chỉ người dùng đọc). Quay lại bản cũ được bất cứ lúc nào.
- **FR-S18**: Trong giai đoạn B, mỗi ngày một lần bản cũ tải lại video 07:00–07:30 bằng thư mục riêng để so với bản mới (SC-S04). Chạy sau 07:30, hoặc khi Mac thức muộn hơn trong ngày; chỉ tải khi bản mới đã xong khung đó và không còn khung nào chờ; không giám sát, không gửi thông báo, chỉ đọc dữ liệu thật; xong thì thoát hẳn để không tốn RAM. Ngày nghỉ thì bỏ qua.
- **FR-S11**: Có báo cáo đối chiếu liệt kê từng trường khác nhau giữa hai bản, không in secret.

**Phát hành**

- **FR-S12**: Mỗi bước là một mốc dùng được: đến khi chuyển hẳn, app vẫn chạy bản cũ mặc định.
- **FR-S13**: Chỉ phát hành khi SC-S01–SC-S07 đạt và người dùng đồng ý. Nhánh này merge vào `main` một lần, lúc phát hành. Lúc đó version là 1.1.0, tag `v1.1.0`.
- **FR-S14**: Trong thời gian làm feature này, thay đổi hành vi ở bản 1.0.x PHẢI được đưa vào danh sách việc của bản mới trước khi chuyển.
- **FR-S15**: Sau khi chuyển PHẢI quay lại được 1.0.x trên cùng dữ liệu và trạng thái.
- **FR-S16**: Các lệnh Terminal để thiết lập lần đầu, điều khiển LaunchAgent (`install`, `start`…) và gỡ lỗi KHÔNG chuyển sang bản mới. Lệnh nào app đang gọi, gồm cả chuyển đổi từ LaunchAgent cũ (002 FR-108), thì PHẢI có ở bản mới. Ngoài ra, code bản cũ được giữ trong dự án ít nhất tới hết 1.1.x để dùng các lệnh này và để đối chiếu.

### Key Entities

- **Cấu hình**: giờ mở cửa, camera, chu kỳ, thời hạn giữ, thông báo.
- **Dữ liệu cho ChatGPT**: dòng sự kiện, ảnh, video, hướng dẫn.
- **Trạng thái**: token, tình trạng camera, ngày nghỉ, hàng đợi tải và thông báo.
- **Báo cáo đối chiếu**: trường, giá trị bản cũ, giá trị bản mới, giống hay khác.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-S01**: Trên cùng cấu hình và dữ liệu thật, 100% trường trạng thái so được giống nhau giữa hai bản (trừ giờ hiện tại và dung lượng trống).
- **SC-S02**: 100% trường hợp cấu hình đúng và sai trong bộ mẫu chung cho cùng kết quả ở hai bản.
- **SC-S03**: Trong 3 ngày mở cửa của giai đoạn B, ≥ 95% lượt chụp định kỳ thành công khi camera online và mọi khung video đã qua đều được tải hoặc ghi rõ phần thiếu.
- **SC-S04**: Với cùng một khung giờ, số giây có hình bản mới tải được không ít hơn bản cũ quá 1%, và không có file hỏng. Không tính phần chồng ở chỗ nối file: bản nào bị ngắt luồng nhiều hơn thì có nhiều phần chồng hơn.
- **SC-S05**: Không file dữ liệu thật nào bị bản mới đổi trong suốt giai đoạn A.
- **SC-S06**: Dung lượng app giảm ít nhất 70% so với 98 MB.
- **SC-S07**: Thoát app thì không còn tiến trình nào sau 10 giây.

## Assumptions

- Người dùng chạy trên một máy Mac, Apple Silicon, macOS 14 trở lên.
- Công cụ xử lý video (ffmpeg) vẫn do người dùng cài riêng.
- Tính năng cắt clip khi có người đang tắt mặc định; vẫn chuyển sang ở US3 để không mất tính năng.
- Phần cần camera của giai đoạn A làm sau 13:30 hoặc vào ngày nghỉ.
- Số 100 là do người dùng chọn. Feature nhỏ cho 1.0.x trong lúc này vẫn đánh số tiếp từ 013; Spec Kit sẽ tự gợi ý 101 nên phải ghi rõ số.
