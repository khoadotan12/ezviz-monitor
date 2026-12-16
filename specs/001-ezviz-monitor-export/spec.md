# Feature Specification: EZVIZ Monitor — thu thập dữ liệu camera cho phân tích AI

**Feature Branch**: `001-ezviz-monitor-export`

**Created**: 2026-12-15

**Status**: Draft

**Input**: User description: "EZVIZ Monitor: tool chạy nền trên macOS (Python, LaunchAgent tự khởi động khi đăng nhập Mac, chỉ chạy khi Mac mở, không cần máy chạy 24/7) để giám sát dữ liệu từ 2 camera EZVIZ (H3C và C6N) qua EZVIZ Open Platform API (cloud), vì camera và Mac không cùng mạng. Camera tự ghi hình 24/7 vào thẻ nhớ microSD; tool KHÔNG phân tích ảnh, chỉ thu thập và export dữ liệu để ChatGPT phân tích sâu sau. Chức năng: (1) kiểm tra trạng thái online/offline và tình trạng thẻ nhớ của từng camera; (2) khi Mac mở, kéo về các sự kiện cảnh báo (chuyển động/người) xảy ra trong lúc Mac tắt kèm ảnh, rồi tiếp tục theo dõi sự kiện mới khi Mac đang mở; (3) chụp snapshot định kỳ; (4) gửi thông báo cho người dùng khi có sự kiện mới hoặc camera offline; (5) lưu dữ liệu theo đúng cấu trúc export cho ChatGPT: thư mục ezviz-monitor/snapshots/<tên camera>/<YYYY-MM-DD_HH-MM-SS>.jpg và file events.jsonl ở gốc, mỗi dòng là metadata của một ảnh/sự kiện. Secret (appKey/appSecret) lưu trong .env, không commit, không ghi vào log."

## Bối cảnh & phạm vi

- Tài khoản EZVIZ có **nhiều camera**. Người dùng chọn ra những camera cần theo dõi; hiện tại là **H3C** và **C6N**. Camera không được chọn thì tool bỏ qua hoàn toàn. Camera tự ghi hình liên tục 24/7 vào thẻ nhớ của chính nó. Tool không thay thế việc ghi hình này.
- Camera và Mac **không cùng mạng**, nên tool chỉ lấy dữ liệu qua dịch vụ cloud của EZVIZ.
- Tool **chỉ chạy khi Mac đang mở**. Không có máy nào chạy 24/7.
- Việc chia vai trò:
  - **Tool**: kết nối camera, lấy ảnh, quản lý sự kiện, gửi thông báo, lưu dữ liệu theo cấu trúc mà ChatGPT đọc được.
  - **ChatGPT** (bên ngoài tool): phân tích ảnh, đánh giá tình huống, phát hiện bất thường, tổng hợp báo cáo.
- **Hai chế độ theo giờ**:
  - **Giờ mở cửa** (mặc định 06:00–12:00): ghi lại dữ liệu để thống kê lượng khách gồm clip, ảnh và sự kiện phát hiện người. Không báo từng lượt khách.
  - **Ngoài giờ** (các giờ còn lại): không ghi dữ liệu thống kê. Chỉ phát hiện và lưu những điều bất thường, rồi báo ngay qua macOS và Telegram.
- **Ngoài phạm vi**: tool không tự phân tích nội dung ảnh hay nhận diện đối tượng; không tải video ngoài khung giờ đếm khách, và không lưu lâu dài video gốc (chỉ dùng để cắt clip, xem User Story 7); không làm giao diện xem live; không gửi dữ liệu trực tiếp sang ChatGPT.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Thiết lập lần đầu: tài khoản EZVIZ, camera, Telegram (Priority: P1)

Người dùng cài tool lần đầu. Một lệnh thiết lập dẫn họ đi từng bước:
1. Tạo tài khoản developer trên EZVIZ Open Platform bằng chính tài khoản EZVIZ đang quản lý 2 camera.
2. Lấy appKey/appSecret.
3. Điền thông tin vào `.env`.
4. Kiểm tra kết nối.
5. Xem danh sách toàn bộ camera trong tài khoản, chọn những camera cần theo dõi (chọn trong danh sách hoặc nhập tay số serial), đặt tên ngắn cho từng camera (ví dụ `H3C`, `C6N`), và chọn camera hướng cửa.
6. Kiểm tra camera có đang mã hoá video không; nếu có thì tắt mã hoá (tool không đọc được ảnh và video đã mã hoá).
7. Kết nối Telegram.
8. Bật chế độ tự chạy khi đăng nhập Mac.

Cuối cùng tool báo "sẵn sàng" hoặc chỉ rõ bước nào còn thiếu.

**Why this priority**: Không có bước này thì không tính năng nào chạy được. Người dùng không phải dân kỹ thuật, nên cần được dẫn từng bước thay vì tự đọc tài liệu API.

**Independent Test**: Trên một Mac chưa cài gì, làm theo hướng dẫn và chạy lệnh thiết lập. Kiểm tra tool liệt kê toàn bộ camera trong tài khoản và chọn được đúng 2 camera cần theo dõi, gửi được tin nhắn thử qua Telegram, và tự chạy lại sau khi đăng xuất rồi đăng nhập Mac.

**Acceptance Scenarios**:

1. **Given** người dùng chưa có tài khoản EZVIZ Open Platform, **When** họ đọc hướng dẫn thiết lập, **Then** có từng bước rõ ràng: trang đăng ký, chọn đúng khu vực tài khoản, tạo application, chỗ lấy appKey/appSecret, và file `.env` mẫu để điền vào.
2. **Given** `.env` đã có appKey/appSecret đúng, **When** chạy lệnh thiết lập, **Then** tool kết nối được và liệt kê **toàn bộ** camera trong tài khoản (số thứ tự, tên trong app, số serial, model, online hay không).
3. **Given** tài khoản có 8 camera, **When** người dùng chọn camera cần theo dõi, **Then** họ chọn được bằng một trong hai cách: tích chọn nhiều camera trong danh sách (ví dụ nhập `2,5`), hoặc nhập tay danh sách số serial. Tool chỉ theo dõi đúng các camera đã chọn và cho đặt tên ngắn cho từng camera; mặc định là tên trong app, đã bỏ dấu tiếng Việt và ký tự đặc biệt.
4. **Given** người dùng nhập tay một số serial không có trong tài khoản, **When** tool kiểm tra, **Then** tool báo serial đó không tồn tại hoặc không thuộc tài khoản và không lưu vào cấu hình.
5. **Given** appKey/appSecret sai, hoặc sai khu vực tài khoản, **When** chạy lệnh thiết lập, **Then** tool báo rõ nguyên nhân (sai key, sai khu vực, tài khoản developer chưa liên kết với camera) và không lộ secret ra màn hình.
6. **Given** một camera đang bật mã hoá video, **When** thiết lập kiểm tra camera đó, **Then** tool cảnh báo rằng ảnh và clip của camera đó sẽ không dùng được, và đề nghị tắt mã hoá theo một trong hai cách: tool tắt giúp bằng mã xác minh in dưới đáy camera (người dùng xác nhận trước), hoặc người dùng tự tắt trong app EZVIZ.
7. **Given** người dùng đã tạo bot Telegram và điền token cùng chat ID, **When** thiết lập chạy bước Telegram, **Then** người dùng nhận được tin nhắn thử trên điện thoại.
8. **Given** các bước đã xong, **When** thiết lập hoàn tất, **Then** tool bật tự chạy khi đăng nhập Mac và in tóm tắt: số camera, camera hướng cửa, khung giờ đếm khách, kênh thông báo, thư mục dữ liệu.
9. **Given** tool đã thiết lập, **When** người dùng chạy lại lệnh thiết lập, **Then** tool hiển thị cấu hình hiện tại, cho sửa từng phần, và không ghi đè dữ liệu đã thu thập.

---

### User Story 2 - Bắt kịp sự kiện xảy ra lúc Mac tắt (Priority: P1)

Người dùng mở Mac vào buổi sáng. Không cần thao tác gì, tool tự khởi động và kéo về toàn bộ sự kiện cảnh báo (chuyển động, phát hiện người) mà 2 camera ghi nhận trong lúc Mac tắt, kèm ảnh sự kiện. Mỗi ảnh được lưu vào đúng thư mục camera và có một dòng metadata trong `events.jsonl`.

**Why this priority**: Mac không chạy 24/7. Đây là cách duy nhất để không bỏ sót những gì xảy ra lúc vắng mặt, và cũng là nguồn dữ liệu chính để ChatGPT phân tích.

**Independent Test**: Tắt tool, chờ camera ghi nhận vài sự kiện (ví dụ đi ngang camera), rồi bật lại tool. Kiểm tra mọi sự kiện đó đều có ảnh trong `snapshots/<camera>/` và đúng một dòng tương ứng trong `events.jsonl`.

**Acceptance Scenarios**:

1. **Given** tool tắt từ 22:00 và camera C6N ghi nhận 3 sự kiện trong đêm, **When** người dùng đăng nhập Mac lúc 08:00, **Then** trong vòng vài phút cả 3 sự kiện có ảnh trong `snapshots/C6N/` và có 3 dòng mới trong `events.jsonl`.
2. **Given** một sự kiện đã được lưu ở lần chạy trước, **When** tool khởi động lại, **Then** sự kiện đó không bị lưu lặp (không thêm ảnh hay dòng metadata trùng).
3. **Given** người dùng chưa đăng nhập vào Mac lần nào sau khi khởi động máy, **When** họ đăng nhập, **Then** tool tự chạy mà không cần mở terminal hay thao tác tay.

---

### User Story 3 - Cảnh báo bất thường và thông báo theo giờ (Priority: P1)

Trong lúc Mac mở, tool liên tục kiểm tra sự kiện mới và trạng thái camera. **Ngoài giờ mở cửa**, mọi lần phát hiện người hoặc chuyển động đều là bất thường: tool lưu lại và báo ngay qua thông báo macOS và Telegram, kèm ảnh. **Trong giờ mở cửa**, phát hiện người là khách vào quán: tool chỉ ghi lại, không báo từng lượt. Hết giờ mở cửa, xử lý xong dữ liệu buổi sáng thì gửi một tin tổng kết. Camera offline, thẻ nhớ lỗi thì giờ nào cũng báo.

**Why this priority**: Đây là phần "giám sát" mà người dùng cần trong giờ làm việc. Thông báo camera offline cũng là cách duy nhất để biết camera có đang ghi hình hay không.

**Independent Test**: Khi tool đang chạy, tạo một sự kiện trước camera và rút điện một camera. Kiểm tra cả 2 trường hợp đều có thông báo, và sự kiện được lưu như User Story 2.

**Acceptance Scenarios**:

1. **Given** tool đang chạy lúc 22:30 (ngoài giờ), **When** camera H3C ghi nhận sự kiện phát hiện người, **Then** người dùng nhận thông báo macOS và tin Telegram kèm ảnh (tên camera, loại sự kiện, thời điểm) trong vòng 2 phút. Ảnh và metadata được lưu với `abnormal` = `true`, `window` = `after_hours`.
2. **Given** tool đang chạy lúc 08:15 (giờ mở cửa), **When** camera cửa ghi nhận phát hiện người, **Then** không có thông báo nào. Sự kiện được ghi lại để thống kê với `window` = `customer_count`.
3. **Given** đã qua 12:15 và Mac đang mở (hoặc lần đầu Mac mở sau đó), **When** dữ liệu buổi sáng đã xử lý xong, kể cả cắt clip, **Then** người dùng nhận 1 tin tổng kết buổi sáng: số lần phát hiện người, số clip đã lưu, camera nào từng offline, dữ liệu có đầy đủ không.
4. **Given** tool đang chạy và cả 2 camera online, **When** camera C6N mất kết nối, **Then** người dùng nhận đúng 1 thông báo "C6N offline", không lặp lại sau mỗi lần kiểm tra.
5. **Given** camera C6N đang offline, **When** nó kết nối lại, **Then** người dùng nhận thông báo "C6N online trở lại".
6. **Given** lúc khởi động bắt kịp được 30 sự kiện cũ, **When** tool xử lý xong, **Then** người dùng nhận 1 thông báo tổng hợp (ví dụ "30 sự kiện mới từ 22:00 đến 08:00"), không phải 30 thông báo riêng.
7. **Given** ngoài giờ mở cửa, **When** camera H3C ghi nhận 4 sự kiện trong vòng 1 phút, **Then** tin đầu tiên đến ngay (trong vòng 2 phút), 3 sự kiện còn lại được gộp thành 1 tin gửi sau, không thành 3 tin riêng.

---

### User Story 4 - Ảnh định kỳ trong giờ mở cửa (Priority: P2)

Trong giờ mở cửa, nếu Mac đang mở, tool chụp ảnh từ mỗi camera theo chu kỳ cố định để bổ sung dữ liệu thống kê, kể cả lúc không có sự kiện nào. Ngoài giờ thì không chụp định kỳ.

**Why this priority**: Giúp ChatGPT phát hiện bất thường không kích hoạt cảnh báo (đồ vật bị dời chỗ, cửa mở). Nhưng giá trị thấp hơn dữ liệu sự kiện.

**Independent Test**: Chạy tool 30 phút trong giờ mở cửa với chu kỳ mặc định. Đếm số ảnh `scheduled` của mỗi camera, kiểm tra khớp với chu kỳ (cho phép lệch ±1).

**Acceptance Scenarios**:

1. **Given** chu kỳ chụp mặc định (15 phút; camera cửa 1 phút), **When** tool chạy liên tục từ 08:00 đến 09:00, **Then** mỗi camera đang online có khoảng 4 ảnh định kỳ, riêng camera cửa khoảng 60 ảnh; mỗi ảnh có metadata với `type` = `scheduled`.
2. **Given** tool chạy từ 13:00 đến 14:00 (ngoài giờ), **When** không có sự kiện nào, **Then** không có ảnh định kỳ nào được lưu.
3. **Given** một camera đang offline, **When** đến lượt chụp định kỳ, **Then** tool bỏ qua camera đó, ghi lại lần chụp thất bại, và không báo lỗi lặp lại.

---

### User Story 5 - Kiểm tra sức khoẻ camera và thẻ nhớ (Priority: P2)

Người dùng muốn biết thẻ nhớ của từng camera có đang hoạt động không, để chắc chắn bản ghi 24/7 thật sự tồn tại. Dịch vụ EZVIZ không cho biết dung lượng thẻ qua API, nên dung lượng vẫn xem trong app EZVIZ.

**Why this priority**: Toàn bộ việc ghi hình 24/7 phụ thuộc vào thẻ nhớ. Thẻ hỏng hoặc bị rút thì không ai biết cho đến khi cần xem lại.

**Independent Test**: Chạy lệnh xem trạng thái. Kiểm tra mỗi camera hiển thị trạng thái online và trạng thái thẻ nhớ. Rút thẻ khỏi một camera, kiểm tra có cảnh báo.

**Acceptance Scenarios**:

1. **Given** tool đang chạy, **When** người dùng xem trạng thái, **Then** thấy với mỗi camera: online/offline, lần cuối thấy online, trạng thái thẻ nhớ (bình thường / lỗi / không có thẻ).
2. **Given** thẻ nhớ của một camera báo lỗi hoặc không có thẻ, **When** tool kiểm tra sức khoẻ, **Then** người dùng nhận thông báo cảnh báo.

---

### User Story 6 - Thư mục dữ liệu sẵn sàng cho ChatGPT (Priority: P1)

Người dùng muốn đưa dữ liệu của một khoảng thời gian sang ChatGPT để phân tích sâu. Dữ liệu phải đúng cấu trúc đã thống nhất, để ChatGPT đọc được ngay, không cần xử lý thêm.

**Why this priority**: Đây là mục đích cuối cùng của tool. Thu thập dữ liệu mà không đưa được sang ChatGPT thì không có giá trị.

**Independent Test**: Sau khi có dữ liệu, kiểm tra thư mục dữ liệu có đúng cấu trúc, mỗi dòng trong `events.jsonl` trỏ tới một ảnh có thật, và mỗi ảnh có đúng một dòng metadata.

**Acceptance Scenarios**:

1. **Given** đã có dữ liệu của 2 camera, **When** người dùng mở thư mục dữ liệu, **Then** cấu trúc đúng như sau:
   ```
   data/
   ├── README_for_ChatGPT.md
   ├── events.jsonl
   ├── snapshots/
   │   ├── H3C/
   │   │   └── 2026-12-15_14-30-00.jpg
   │   └── C6N/
   │       └── 2026-12-15_14-30-05.jpg
   └── clips/
       └── C6N/
           └── 2026-12-15_08-15-02.mp4
   ```
2. **Given** `events.jsonl` có N dòng, **When** kiểm tra, **Then** mỗi dòng là một JSON hợp lệ, đường dẫn ảnh trong đó tồn tại, và không có ảnh nào thiếu metadata.
3. **Given** người dùng muốn phân tích một ngày, **When** họ mở thư mục dữ liệu, **Then** có thể lấy thẳng ảnh và `events.jsonl` để đưa cho ChatGPT, không cần bước export. ChatGPT lọc theo trường `date` và `window` trong metadata.

---

### User Story 7 - Dữ liệu khung giờ 6:00–12:00 để đếm khách vào quán (Priority: P1)

Mỗi ngày, người dùng muốn có bộ dữ liệu đầy đủ của khung giờ 06:00–12:00 để ChatGPT đếm số người vào quán. Bộ dữ liệu này được đánh dấu riêng theo từng ngày, kể cả khi Mac không mở trong khung giờ đó. Nguồn chính là các **clip video ngắn**, mỗi clip quay một lần có người ở cửa, để ChatGPT xem được người đó đi vào hay đi ra. Đây là tính năng **thử nghiệm**.

**Why this priority**: Đây là câu hỏi kinh doanh cụ thể nhất mà người dùng cần ChatGPT trả lời mỗi ngày.

**Independent Test**: Cho tool chạy qua một buổi sáng. Lọc dữ liệu của ngày đó trong thư mục dữ liệu, kiểm tra chỉ có dữ liệu từ 06:00 đến 12:00 của camera hướng ra cửa. Đếm tay số người vào quán trên app EZVIZ rồi so với số người xuất hiện trong dữ liệu.

**Acceptance Scenarios**:

1. **Given** camera hướng cửa là C6N và Mac mở từ 07:00, **When** đến 12:00, **Then** dữ liệu 06:00–12:00 của C6N được lưu đủ: sự kiện từ 06:00 đến 07:00 lấy bằng cơ chế bắt kịp, phần sau 07:00 lấy trực tiếp. Mọi dòng metadata trong khung giờ có `window` = `customer_count`.
2. **Given** Mac không mở cả buổi sáng, **When** người dùng mở Mac lúc 14:00, **Then** tool vẫn bắt kịp toàn bộ sự kiện 06:00–12:00, và ghi rõ trong dữ liệu loại nào không lấy lại được (ví dụ ảnh định kỳ dày đặc chỉ chụp được khi Mac mở).
3. **Given** camera hướng cửa ghi nhận 40 lần phát hiện người từ 06:00 đến 12:00, **When** tool xử lý khung giờ đó (từ 12:15, khi Mac mở), **Then** có các clip ngắn trong `clips/<camera>/`. Mỗi clip bắt đầu vài giây trước lần phát hiện và kết thúc vài giây sau đó. Các lần phát hiện sát nhau được gộp vào cùng một clip. Mỗi clip có một dòng metadata `type` = `video_clip`. Video gốc (nếu có) bị xoá sau khi cắt xong.
4. **Given** không lấy được video của khung giờ (dịch vụ không hỗ trợ, thẻ nhớ lỗi, hết quota), **When** tool xử lý ngày đó, **Then** tool dùng ảnh sự kiện và ảnh định kỳ thay thế, và ghi rõ lý do trong bản ghi `coverage`.
5. **Given** thư mục dữ liệu, **When** người dùng mở `README_for_ChatGPT.md`, **Then** thấy hướng dẫn đếm khách (camera nào, vị trí cửa, khung giờ, đếm người đi vào và không đếm người đi ra, không đếm trùng).

---

### Edge Cases

- **Mac ngủ hoặc mất mạng giữa chừng**: khi có mạng lại, tool tự tiếp tục và bắt kịp sự kiện trong khoảng bị gián đoạn, không cần khởi động lại.
- **Mac tắt lâu (nhiều ngày)**: tool bắt kịp tối đa trong khoảng thời gian mà dịch vụ EZVIZ còn giữ sự kiện. Khoảng nào không lấy được thì ghi rõ trong metadata hoặc log, không im lặng bỏ qua.
- **Hai ảnh của cùng một camera trùng thời điểm đến từng giây** (ví dụ ảnh sự kiện và ảnh định kỳ): tên file vẫn phải duy nhất, thêm hậu tố (ví dụ `2026-12-15_14-30-00_2.jpg`) mà không ghi đè.
- **Sự kiện có metadata nhưng không tải được ảnh** (ảnh hết hạn hoặc lỗi mạng): vẫn ghi metadata, đánh dấu `image_status` là `missing` (sự kiện chưa có ảnh) hoặc `failed` (tải lỗi), và thử tải lại ở các lượt sau trong tối đa 24 giờ. Ảnh chụp lúc camera còn mã hoá được đánh dấu `encrypted` và không tải lại.
- **Video bị mã hoá trên camera**: tool không giải mã được ảnh và video, nên báo rõ là cần tắt mã hoá (qua lệnh thiết lập bằng mã xác minh, hoặc trong app EZVIZ). Ảnh lấy về lúc camera còn mã hoá được đánh dấu `encrypted`, không báo lỗi chung chung.
- **Thông tin đăng nhập sai hoặc hết hạn**: tool tự làm mới phiên. Nếu không được thì thông báo một lần, rõ ràng, và không ghi secret vào log hay thông báo.
- **Vượt giới hạn số lần gọi của dịch vụ EZVIZ**: tool tự giãn tần suất gọi và thử lại sau, không mất sự kiện.
- **Ổ đĩa sắp đầy**: cảnh báo người dùng trước khi không ghi được nữa.
- **Tool bị chạy 2 lần cùng lúc**: chỉ một tiến trình được chạy, không ghi trùng dữ liệu.
- **Thêm hoặc bớt camera theo dõi**: làm được bằng cách chạy lại lệnh thiết lập hoặc sửa tay cấu hình, không phải sửa tool. Dữ liệu cũ của camera bị bớt vẫn được giữ.
- **Camera theo dõi bị xoá khỏi tài khoản EZVIZ, hoặc bị chuyển sang tài khoản khác**: tool báo một lần (macOS và Telegram) và tạm ngừng theo dõi camera đó, không báo lỗi lặp lại.

## Clarifications

### Session 2026-12-15

- Q: Thông báo gửi qua kênh nào? → A: Telegram (thử nghiệm), có thông báo macOS dự phòng. *(Đã thay bằng câu trả lời về giờ mở cửa bên dưới: mỗi thông báo gửi cả macOS và Telegram.)*
- Q: Export cho ChatGPT theo cách nào? → A: Không có bước export, dùng luôn thư mục dữ liệu.
- Q: Dữ liệu đếm khách 6h–12h lưu ở dạng gì? → A: Video cắt thành các clip ngắn, mỗi clip quay một lần có người ở cửa (thử nghiệm). Ảnh sự kiện và ảnh định kỳ làm dự phòng.
- Q: Các giờ ngoài 06:00–12:00 thì làm gì? → A: 06:00–12:00 là giờ mở cửa: ghi dữ liệu để thống kê khách. Ngoài giờ: chỉ lưu thông tin bất thường và báo qua macOS và Telegram.
- Q: Tài khoản có nhiều camera thì theo dõi những camera nào? → A: Sau khi lấy được danh sách, người dùng chọn trong danh sách hoặc nhập tay số serial các camera cần theo dõi.

### Session 2026-12-16

- Q: Lần chạy đầu (chưa có mốc) lấy dữ liệu lùi bao xa? → A: Chỉ lấy sự kiện trong 24 giờ gần nhất. Dữ liệu buổi sáng (clip, `coverage`) chỉ xử lý từ ngày thiết lập trở đi.
- Q: Có bắt buộc camera hướng cửa không? → A: Luôn bắt buộc đúng 1 camera hướng cửa trong các camera đang theo dõi.
- Q: Ngoài giờ, thay đổi trạng thái nào tính là bất thường? → A: Chỉ camera offline, thẻ nhớ lỗi và không có thẻ. Camera online trở lại, thẻ bình thường trở lại và camera bị gỡ khỏi tài khoản không tính là bất thường.

## Requirements *(mandatory)*

### Functional Requirements

**Thiết lập & tài khoản**

- **FR-033**: Tool MUST có hướng dẫn thiết lập bằng tiếng Việt, đi từng bước: đăng ký EZVIZ Open Platform, tạo application, lấy appKey/appSecret, tạo bot Telegram và lấy chat ID, tắt mã hoá video (trong app EZVIZ, hoặc để lệnh thiết lập tắt giúp bằng mã xác minh dưới đáy camera).
- **FR-034**: Tool MUST đi kèm file `.env` mẫu, liệt kê đủ các biến cần điền, có chú thích tiếng Việt, không chứa giá trị thật.
- **FR-035**: Tool MUST có một lệnh thiết lập tương tác, làm lần lượt các việc:
  - Kiểm tra thông tin xác thực.
  - Liệt kê toàn bộ camera trong tài khoản.
  - Cho chọn camera cần theo dõi: chọn trong danh sách hoặc nhập tay số serial. Tool kiểm tra từng serial có thuộc tài khoản không.
  - Cho đặt tên ngắn cho từng camera. Bỏ trống thì tool lấy tên trong app, bỏ dấu tiếng Việt và ký tự đặc biệt (ví dụ "Cửa trước" → `Cua_truoc`).
  - Chọn camera hướng cửa (bắt buộc, đúng 1 camera).
  - Kiểm tra mã hoá video; nếu đang bật thì đề nghị tắt bằng mã xác minh (người dùng xác nhận trước).
  - Gửi tin nhắn Telegram thử.
  - Bật tự chạy khi đăng nhập Mac.
  - Báo bước nào thành công, bước nào thiếu.
- **FR-036**: Cấu hình không phải secret (tên camera ↔ số serial, camera hướng cửa, khung giờ đếm khách, chu kỳ chụp, thư mục dữ liệu, số ngày lưu) MUST được lưu tách khỏi `.env`, ở dạng người dùng đọc và sửa tay được.
- **FR-037**: Tool MUST phân biệt rõ các lỗi thiết lập và hướng dẫn cách sửa từng lỗi: sai appKey/appSecret; sai khu vực tài khoản; tài khoản developer không thấy camera nào; camera bị mã hoá; Telegram token hoặc chat ID sai.
- **FR-038**: Người dùng MUST gỡ được chế độ tự chạy bằng một lệnh. Lệnh này không xoá dữ liệu đã thu thập.

**Vận hành**

- **FR-001**: Tool MUST tự khởi động khi người dùng đăng nhập Mac và chạy nền, không cần cửa sổ terminal.
- **FR-002**: Tool MUST tự tiếp tục hoạt động sau khi Mac thức dậy từ chế độ ngủ hoặc có mạng trở lại. Sự kiện xảy ra trong lúc Mac ngủ hoặc mất mạng MUST được xử lý như lúc khởi động: bắt kịp trước, gộp thành 1 tin tổng hợp (FR-015), không báo lại từng sự kiện như sự kiện mới.
- **FR-003**: Tool MUST tự khởi động lại nếu bị dừng do lỗi trong lúc Mac đang mở.
- **FR-004**: Tool MUST đảm bảo tại mỗi thời điểm chỉ có một tiến trình đang chạy.
- **FR-005**: Người dùng MUST bật, tắt và xem trạng thái tool được bằng một lệnh đơn giản.

**Sự kiện**

- **FR-006**: Tool MUST ghi nhớ mốc thời gian của sự kiện cuối cùng đã xử lý cho từng camera. Khi khởi động, tool kéo toàn bộ sự kiện từ mốc đó đến hiện tại, giới hạn bởi khoảng thời gian dịch vụ EZVIZ còn lưu. Camera chưa có mốc (lần chạy đầu, hoặc camera mới thêm vào danh sách theo dõi) chỉ được kéo sự kiện trong 24 giờ gần nhất.
- **FR-007**: Trong lúc chạy, tool MUST kiểm tra sự kiện mới của mỗi camera, với độ trễ từ lúc sự kiện xảy ra đến lúc lưu xong không quá 2 phút trong điều kiện bình thường.
- **FR-008**: Với mỗi sự kiện, tool MUST tải ảnh sự kiện (nếu có) và lưu metadata, trừ sự kiện ngoài giờ không tính là bất thường (FR-039a): chỉ ghi metadata, không tải ảnh. Mỗi sự kiện chỉ được lưu một lần, không tạo bản ghi trùng, kể cả khi tool khởi động lại hoặc xử lý lại (quy tắc dòng cuối ở FR-018).
- **FR-009**: Tool MUST lưu được tất cả các loại sự kiện mà dịch vụ trả về (chuyển động, phát hiện người, …) và giữ tên loại gốc trong metadata.

**Snapshot định kỳ**

- **FR-010**: Chỉ trong giờ mở cửa, tool MUST chụp ảnh định kỳ cho mỗi camera đang online. Chu kỳ mặc định là 15 phút; riêng camera cửa theo FR-026. Người dùng cấu hình được chu kỳ, có giới hạn dưới để không vượt quota của dịch vụ. Ngoài giờ mở cửa, tool MUST NOT chụp định kỳ.
- **FR-011**: Tool MUST bỏ qua camera đang offline khi chụp định kỳ và ghi lại việc bỏ qua: 1 bản ghi cho mỗi đợt camera offline, không ghi riêng từng lượt chụp bị bỏ.

**Trạng thái & sức khoẻ**

- **FR-012**: Tool MUST kiểm tra định kỳ trạng thái online/offline của từng camera và lưu lại mỗi lần trạng thái thay đổi.
- **FR-013**: Tool MUST kiểm tra trạng thái thẻ nhớ của từng camera ít nhất một lần mỗi lần khởi động và mỗi 6 giờ khi đang chạy.

**Thông báo**

- **FR-014**: Tool MUST gửi thông báo khi:
  - Ngoài giờ mở cửa: có sự kiện bất thường (FR-039).
  - Bất kỳ giờ nào: camera chuyển offline hoặc online trở lại; thẻ nhớ lỗi hoặc không có thẻ; thông tin đăng nhập không còn dùng được; ổ đĩa sắp đầy.
  - Hết giờ mở cửa: một tin tổng kết (FR-040), kèm cảnh báo nếu không lấy được video buổi sáng (FR-032).
  Trong giờ mở cửa, tool MUST NOT báo từng lượt phát hiện người.
- **FR-015**: Tool MUST gộp các sự kiện bắt kịp (lúc khởi động, lúc Mac thức dậy hoặc có mạng lại) thành 1 thông báo tổng hợp. Khi sự kiện bất thường đến dồn dập, sự kiện đầu tiên MUST được báo ngay; các sự kiện tiếp theo của cùng camera trong vòng 60 giây được gộp thành 1 tin gửi sau.
- **FR-016**: Mỗi thông báo MUST được gửi qua cả hai kênh: thông báo macOS và Telegram (bot riêng của người dùng, chat ID cấu hình trong `.env`). Tin Telegram về sự kiện kèm ảnh nếu có. Nếu Telegram gửi thất bại, tool MUST thử gửi lại trong tối đa 24 giờ. Tin quá 24 giờ chưa gửi được không bị bỏ im lặng: tool gộp chúng thành 1 tin "N thông báo chưa gửi được" và gửi khi Telegram hoạt động lại. Thông báo macOS vẫn hiện bình thường.

**Lưu trữ**

- **FR-017**: Tool MUST lưu ảnh theo đường dẫn `snapshots/<tên camera>/<YYYY-MM-DD_HH-MM-SS>.jpg`, theo giờ địa phương của Mac, tính tại thời điểm sự kiện xảy ra (với ảnh sự kiện) hoặc thời điểm chụp (với ảnh định kỳ). Tên camera là tên ngắn người dùng đặt khi thiết lập (ví dụ `H3C`, `C6N`; gợi ý mặc định là tên trong app đã bỏ dấu tiếng Việt và ký tự đặc biệt). Nếu trùng tên thì thêm hậu tố `_2`, `_3`, … Clip video lưu tương tự ở `clips/<tên camera>/<YYYY-MM-DD_HH-MM-SS>.mp4`, tên theo giờ bắt đầu clip.
- **FR-018**: Tool MUST ghi metadata vào `events.jsonl` ở thư mục gốc dữ liệu, mỗi bản ghi một dòng JSON. Mỗi ảnh hoặc clip có đúng một dòng trỏ tới nó. Một bản ghi chỉ có thêm dòng mới cùng `id` khi tải lại ảnh hoặc clip sau lần thất bại, hoặc khi chạy lại xử lý một ngày; khi đó **dòng cuối cùng của mỗi `id`** là trạng thái hiện tại. Định dạng chuẩn nằm ở `contracts/events-jsonl.schema.json` của plan. Mỗi dòng có tối thiểu:
  - `id`: mã bản ghi, cố định cho sự kiện (`ezviz-<alarmId>`), clip và coverage
  - `camera`: tên camera; `device_serial`: số serial
  - `type`: `event` | `scheduled` | `video_clip` | `status` | `coverage`
  - `event_type`, `event_name`: mã và tên loại sự kiện gốc, nếu là sự kiện
  - `timestamp`: ISO 8601, có múi giờ; `date`: `YYYY-MM-DD`
  - `image`: đường dẫn tương đối tới ảnh, `null` nếu không có ảnh
  - `image_status`: `ok` | `missing` | `failed` | `encrypted`
  - `clip`, `clip_start`, `clip_end`, `duration_s`, `alarm_ids`, `clip_status`: chỉ có với `video_clip`
  - `camera_online`: trạng thái camera tại thời điểm đó, `null` nếu không biết (ví dụ sự kiện bắt kịp)
  - `window`: `customer_count` (giờ mở cửa) | `after_hours` (ngoài giờ)
  - `abnormal`: `true` | `false`
  - `source`: `catchup` | `live` | `daily_job`
- **FR-019**: Thư mục dữ liệu MUST luôn sẵn sàng để đưa thẳng cho ChatGPT, không cần bước export. Ảnh và `events.jsonl` được cập nhật liên tục theo cấu trúc ở FR-017/FR-018. Mỗi dòng metadata có trường `date` (YYYY-MM-DD) để lọc theo ngày.
- **FR-020**: Dữ liệu cũ hơn số ngày cấu hình MUST được tự dọn, mặc định 30 ngày. Khi xoá ảnh hoặc clip thì xoá luôn dòng metadata tương ứng, để `events.jsonl` không trỏ tới file không tồn tại. Dọn dữ liệu là trường hợp duy nhất tool ghi lại `events.jsonl` (bỏ các dòng quá hạn); ngoài lúc đó, file chỉ được ghi thêm.
- **FR-021**: `events.jsonl` MUST luôn đọc được kể cả khi tool bị tắt đột ngột: không có dòng ghi dở làm hỏng file.

**Ngoài giờ mở cửa – bất thường**

- **FR-039**: Ngoài giờ mở cửa, các trường hợp sau MUST được coi là **bất thường**: mọi lần phát hiện người hoặc chuyển động trên camera đang theo dõi; camera offline; thẻ nhớ lỗi hoặc không có thẻ. Camera online trở lại, thẻ nhớ bình thường trở lại và camera bị gỡ khỏi tài khoản vẫn được ghi lại và báo theo FR-014, nhưng không tính là bất thường. Người dùng cấu hình được loại sự kiện nào tính là bất thường. Mỗi bất thường MUST được lưu (ảnh nếu có, kèm metadata với `abnormal` = `true`, `window` = `after_hours`) và báo ngay theo FR-016.
- **FR-039a**: Ngoài giờ mở cửa, các sự kiện không bất thường (nếu người dùng loại bớt) MUST NOT được lưu ảnh. Chỉ ghi một dòng metadata để biết là có xảy ra.
- **FR-040**: Sau khi giờ mở cửa kết thúc 15 phút (cấu hình được, để chờ sự kiện của những phút cuối lên cloud trễ), hoặc lần đầu Mac mở sau đó, tool MUST xử lý dữ liệu buổi sáng: cắt clip (FR-029), ghi `coverage`, rồi gửi một tin tổng kết khi cắt clip xong: số lần phát hiện người, số clip, khoảng thời gian thiếu dữ liệu, camera nào từng offline. Nếu cắt clip kéo dài quá 30 phút, tool gửi tin tổng kết với số liệu hiện có và ghi rõ còn bao nhiêu clip đang xử lý. Việc xử lý buổi sáng chỉ áp dụng từ ngày thiết lập trở đi; lần chạy đầu không xử lý các ngày trước đó.

**Khung giờ mở cửa – đếm khách**

- **FR-024**: Người dùng MUST cấu hình được giờ mở cửa, cũng là khung giờ đếm khách (mặc định 06:00–12:00 mỗi ngày), và camera dùng để đếm (camera hướng ra cửa). Trong các camera đang theo dõi MUST có đúng 1 camera hướng ra cửa.
- **FR-025**: Mọi bản ghi metadata của camera đếm khách nằm trong khung giờ MUST có trường `window` = `customer_count` và trường `date`, để lọc theo ngày.
- **FR-026**: Trong khung giờ đếm khách, tool MUST lưu toàn bộ sự kiện phát hiện người của camera đếm khách. Nếu Mac đang mở, tool cũng chụp ảnh định kỳ mỗi 1 phút thay vì 15 phút, trong giới hạn quota của dịch vụ EZVIZ. Đây là dữ liệu dự phòng khi không lấy được video (FR-029).
- **FR-027**: Nếu Mac không mở trong toàn bộ hoặc một phần khung giờ, tool MUST bắt kịp sự kiện của khoảng đó khi mở máy. Tool cũng MUST ghi một bản ghi `coverage` cho ngày đó, nêu rõ khoảng thời gian nào chỉ có ảnh sự kiện, không có ảnh định kỳ, để ChatGPT biết độ đầy đủ của dữ liệu.
- **FR-028**: Tool MUST duy trì tệp `README_for_ChatGPT.md` ở gốc thư mục dữ liệu, gồm cấu trúc thư mục, ý nghĩa các trường metadata, tên camera, khung giờ, mô tả vị trí cửa (người dùng cấu hình), yêu cầu "đếm số người đi vào quán, không đếm người đi ra, không đếm trùng một người xuất hiện ở nhiều clip hoặc ảnh liên tiếp", và cách đọc bản ghi `coverage` để biết độ đầy đủ dữ liệu từng ngày.
- **FR-029** *(thử nghiệm)*: Trong lượt xử lý dữ liệu buổi sáng (FR-040), tool MUST lấy video của camera đếm khách quanh mỗi lần có người ở cửa trong khung 06:00–12:00 (từ thẻ nhớ qua cloud, hoặc từ lưu trữ cloud nếu có), rồi cắt thành clip ngắn.
- **FR-030** *(thử nghiệm)*: Thời điểm "có người" MUST lấy từ sự kiện phát hiện người của chính camera. Tool không tự nhận diện người hay phân tích hình ảnh.
- **FR-030a** *(thử nghiệm)*: Mỗi clip bắt đầu trước lần phát hiện 5 giây và kết thúc sau 10 giây; cả hai mốc cấu hình được. Hai cửa sổ clip liền nhau cách nhau dưới 10 giây (cấu hình được) được gộp thành một clip; với các mốc mặc định, những lần phát hiện cách nhau dưới 25 giây nằm chung một clip. Một clip dài tối đa 60 giây; dài hơn thì tách thành nhiều clip. Clip được nén gọn (độ phân giải và số khung hình mỗi giây đủ để nhận ra người) để upload nhanh lên ChatGPT.
- **FR-031** *(thử nghiệm)*: Clip MUST được lưu đúng cấu trúc FR-017, tên file theo giờ thực bắt đầu clip. Metadata có `type` = `video_clip`, `window` = `customer_count`, giờ bắt đầu, giờ kết thúc, thời lượng, và danh sách sự kiện phát hiện người nằm trong clip. Video gốc MUST bị xoá sau khi cắt xong, trừ khi người dùng cấu hình giữ lại. Mỗi ngày tool ghi tổng số clip và tổng thời lượng vào bản ghi `coverage`. Clip và `coverage` có mã cố định (theo camera và giờ bắt đầu clip, hoặc theo ngày), để chạy lại không tạo bản ghi trùng. Khi chạy lại, đoạn thời gian đã có clip không bị cắt lại; tool chỉ cắt phần chưa có clip, nên các clip không chồng lên nhau.
- **FR-032** *(thử nghiệm)*: Nếu không lấy được video, tool MUST dùng dữ liệu của FR-026 thay thế, ghi lý do vào bản ghi `coverage` của ngày đó, và báo người dùng trong tin tổng kết buổi sáng (FR-040), qua cả hai kênh (FR-016).

**Bảo mật**

- **FR-022**: Thông tin xác thực (appKey, appSecret, mã xác minh camera nếu có, bot token và chat ID của Telegram) MUST được đọc từ file `.env` cục bộ. File này không được đưa vào version control, và các giá trị không được xuất hiện trong log, thông báo hay `events.jsonl`.
- **FR-023**: Thư mục dữ liệu (ảnh và metadata) MUST không được đưa vào version control.

### Key Entities

- **Tài khoản EZVIZ / Application**: tài khoản developer gắn với tài khoản EZVIZ đang quản lý camera. Thuộc tính: khu vực, appKey, appSecret (secret). Phiên truy cập được làm mới tự động.
- **Cấu hình**: ánh xạ tên camera ↔ số serial, camera hướng cửa, khung giờ đếm khách, chu kỳ chụp, thư mục dữ liệu, số ngày lưu. Thông báo luôn gửi qua cả macOS và Telegram (FR-016); thông tin bot Telegram là secret, nằm trong `.env` (FR-022).
- **Camera**: thiết bị được giám sát. Thuộc tính: tên hiển thị (H3C, C6N), số serial, trạng thái online, lần cuối online, trạng thái thẻ nhớ.
- **Sự kiện (Event)**: một cảnh báo do camera ghi nhận. Thuộc tính: mã sự kiện từ dịch vụ, camera, loại, thời điểm, ảnh kèm theo, nguồn (bắt kịp hay trực tiếp).
- **Snapshot**: ảnh lưu trên Mac, gắn với một sự kiện hoặc một lần chụp định kỳ.
- **Clip**: đoạn video ngắn của camera đếm khách quanh một hoặc vài lần phát hiện người liền nhau. Thuộc tính: camera, giờ bắt đầu, giờ kết thúc, thời lượng, các sự kiện nằm trong clip.
- **Bản ghi metadata**: một dòng trong `events.jsonl`, mô tả một snapshot, sự kiện hoặc thay đổi trạng thái. Đây là đầu vào chính cho ChatGPT.
- **Mốc đồng bộ (Checkpoint)**: thời điểm sự kiện cuối đã xử lý của mỗi camera, dùng để bắt kịp khi khởi động lại.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Sau khi đăng nhập Mac, 100% sự kiện mà dịch vụ EZVIZ còn lưu từ lần chạy trước được lưu xong trong vòng 5 phút (với tối đa 200 sự kiện).
- **SC-002**: Ngoài giờ mở cửa và khi Mac đang mở, người dùng nhận thông báo bất thường (cả macOS và Telegram) trong vòng 2 phút kể từ lúc camera ghi nhận, ở ít nhất 95% trường hợp. Trong giờ mở cửa, không có thông báo nào cho từng lượt khách.
- **SC-003**: Không có sự kiện nào bị lưu trùng sau 10 lần khởi động lại liên tiếp.
- **SC-004**: 100% dòng trong `events.jsonl` là JSON hợp lệ. Với mỗi `id`, dòng cuối trỏ tới ảnh hoặc clip có thật, hoặc ghi rõ trạng thái khác `ok`. 100% ảnh và clip có đúng một dòng trỏ tới.
- **SC-005**: Người dùng đưa được dữ liệu của một ngày sang ChatGPT trong không quá 1 phút thao tác, lấy thẳng từ thư mục dữ liệu, không cần sửa hay đổi tên file.
- **SC-006**: Camera chuyển offline thì được báo trong vòng 5 phút. Mỗi lần chuyển trạng thái chỉ có một thông báo.
- **SC-007**: Không giá trị secret nào xuất hiện trong log, thông báo hay thư mục dữ liệu. Kiểm tra bằng cách tìm chuỗi secret trong toàn bộ output.
- **SC-008**: Người dùng không phải thao tác tay để tool chạy lại sau khi khởi động lại Mac, trong suốt 7 ngày sử dụng.
- **SC-009**: Với những ngày có clip (không phải ngày dùng ảnh dự phòng), số người vào quán mà ChatGPT đếm được từ clip lệch không quá 10% so với đếm tay trên app EZVIZ (kiểm chứng trên ít nhất 3 buổi sáng).
- **SC-010**: Với ngày có không quá 80 clip, clip của khung 06:00–12:00 có sẵn trong thư mục dữ liệu trong vòng 30 phút kể từ lúc bắt đầu xử lý (12:15, hoặc lúc Mac mở nếu muộn hơn). 100% lần phát hiện người trong khung giờ nằm trong ít nhất một clip. Mỗi clip không quá 60 giây.
- **SC-011**: Người dùng không rành kỹ thuật làm xong toàn bộ thiết lập lần đầu (từ lúc chưa có tài khoản developer đến khi tool tự chạy) trong không quá 30 phút, chỉ theo hướng dẫn của tool.

## Assumptions

- Người dùng có (hoặc sẽ tạo) tài khoản EZVIZ Open Platform liên kết với tài khoản đang quản lý 2 camera, và tự điền appKey/appSecret vào `.env`.
- Camera được theo dõi phải tắt mã hoá video để ảnh và clip dùng được. Mã xác minh chỉ dùng để lệnh thiết lập tắt mã hoá giúp; tool không giải mã ảnh hay video.
- Dịch vụ cloud EZVIZ cung cấp được danh sách sự kiện kèm ảnh, trạng thái thiết bị, thẻ nhớ và chụp ảnh theo yêu cầu. Thời gian lưu sự kiện trên cloud và quota gọi API do EZVIZ quyết định. Tool làm tốt nhất có thể trong các giới hạn đó.
- Xem lại video 24/7 trên thẻ nhớ vẫn dùng app EZVIZ. Tool chỉ tải video quanh các lần có người trong khung đếm khách để cắt clip.
- **Chưa chắc chắn**: dịch vụ cloud EZVIZ có cho tải video từ thẻ nhớ về không. Phải kiểm chứng trong giai đoạn plan hoặc thử nghiệm. Nếu không được, có thể cần gói lưu trữ cloud của EZVIZ, hoặc dùng dữ liệu dự phòng FR-026.
- Người dùng tự tạo bot Telegram và điền token cùng chat ID vào `.env`.
- Thư mục dữ liệu mặc định là `data/` bên trong dự án (`~/Documents/Other/ezviz-monitor/data`), đổi được qua cấu hình. Cấu trúc bên trong giữ nguyên (`snapshots/`, `clips/`, `events.jsonl`). Thư mục dữ liệu tách khỏi gốc dự án để khi đưa cho ChatGPT không kèm theo `.env` hay mã nguồn.
- Thời gian trong tên file dùng giờ địa phương của Mac. `timestamp` trong metadata có kèm múi giờ để ChatGPT diễn giải đúng.
- Ảnh định kỳ chỉ chụp trong giờ mở cửa, mặc định 15 phút một lần (camera cửa 1 phút). Dữ liệu giữ mặc định 30 ngày. Cả hai đều cấu hình được.
- Giờ mở cửa giống nhau mọi ngày trong tuần. Chưa hỗ trợ ngày nghỉ hay lịch riêng theo thứ.
- Chỉ có một người dùng, trên một máy Mac. Không cần phân quyền.
- Có một camera hướng ra cửa quán. Người dùng đã bật **phát hiện người** trên camera đó và khoanh vùng phát hiện ở khu vực cửa trong app EZVIZ, để mỗi lượt khách vào đều tạo sự kiện kèm ảnh.
- Số khách do ChatGPT đếm là ước lượng. Clip lấy từ thẻ nhớ sau giờ mở cửa nên không cần Mac mở trong khung giờ. Ngày không lấy được clip thì đếm từ ảnh, độ chính xác thấp hơn: nhiều người vào liên tục trong vài giây có thể chỉ tạo một sự kiện.
- Thao tác đếm do ChatGPT thực hiện bên ngoài tool. Tool chỉ cung cấp dữ liệu và hướng dẫn.
