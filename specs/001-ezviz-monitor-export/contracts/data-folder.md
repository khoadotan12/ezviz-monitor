# Contract: thư mục dữ liệu cho ChatGPT (`data/`)

Đây là hợp đồng giữa tool và ChatGPT. Muốn đổi cấu trúc ở đây thì phải tăng phiên bản schema (`events-jsonl/v1`) và cập nhật `README_for_ChatGPT.md`.

## Cấu trúc

```
data/
├── README_for_ChatGPT.md
├── events.jsonl
├── .heartbeat                           # file ẩn tool dùng nội bộ, không cần upload
├── snapshots/
│   ├── H3C/2026-12-15_22-31-05.jpg      # ảnh sự kiện / ảnh định kỳ
│   └── C6N/2026-12-15_08-00-00.jpg
└── clips/
    └── C6N/2026-12-15_08-15-02.mp4      # clip khi có người (giờ mở cửa)
```

- Tên file theo giờ địa phương của Mac, dạng `YYYY-MM-DD_HH-MM-SS`. Trùng tên thì thêm `_2`, `_3`…
- `events.jsonl`: mỗi dòng theo [events-jsonl.schema.json](events-jsonl.schema.json). File chỉ được ghi thêm, trừ lúc dọn dữ liệu quá hạn mỗi ngày. Với mỗi `id`, **dòng cuối** là trạng thái hiện tại.
- Thư mục này **không bao giờ** chứa `.env`, token hay mã nguồn.

## Cách người dùng đưa cho ChatGPT

**Đếm khách một ngày**:
1. Upload `README_for_ChatGPT.md` và `events.jsonl`.
2. Upload các clip `clips/<camera cửa>/<ngày>_*.mp4`.
3. Hỏi: "Đếm khách ngày 2026-12-15".

**Xem lại bất thường**: upload `README_for_ChatGPT.md`, `events.jsonl` và các ảnh `snapshots/*/<ngày>_*.jpg` có `abnormal: true`.

## Nội dung `README_for_ChatGPT.md` (tool tự sinh và cập nhật, FR-028)

```markdown
# Dữ liệu camera — hướng dẫn cho ChatGPT

## Bối cảnh
- Cửa hàng mở cửa {open_start}–{open_end} mỗi ngày (giờ Việt Nam, {tz}).
- Camera đếm khách: **{door_camera}** — {door_description}.
- Camera khác: {other_cameras}.

## Tệp
- `events.jsonl`: mỗi dòng một bản ghi JSON. Với cùng `id`, dùng **dòng cuối cùng**.
  - `type`: `event` (sự kiện camera), `scheduled` (ảnh chụp định kỳ), `video_clip` (clip khi có người),
    `status` (camera online/offline, thẻ nhớ), `coverage` (tóm tắt độ đầy đủ dữ liệu một ngày).
  - `window`: `customer_count` = trong giờ mở cửa; `after_hours` = ngoài giờ.
  - `abnormal: true` = bất thường ngoài giờ: có người hoặc chuyển động khi cửa hàng đóng cửa, camera mất kết nối, thẻ nhớ lỗi hoặc không có thẻ.
  - `timestamp` có múi giờ; `date` dùng để lọc theo ngày.
- `snapshots/<camera>/` và `clips/<camera>/`: tên file là giờ chụp hoặc giờ bắt đầu clip.

## Yêu cầu đếm khách
1. Chỉ dùng dữ liệu có `window = "customer_count"` của camera **{door_camera}** trong ngày được hỏi.
2. Đếm số người **đi vào** quán. **Không** đếm người đi ra, người đi ngang qua ngoài cửa, hay nhân viên (nếu nhận ra).
3. Một người xuất hiện ở nhiều clip hoặc ảnh liên tiếp chỉ tính **một lần**.
4. Mỗi clip có `alarm_ids` là các lần camera phát hiện người. Một clip có thể có nhiều người.
5. Đọc bản ghi `coverage` của ngày đó trước:
   - `gaps` cho biết khoảng thời gian nào thiếu dữ liệu, và lý do.
   - Nếu `clip_fallback_reason` có giá trị, ngày đó không có clip; hãy đếm từ ảnh (`event`, `scheduled`) và nói rõ độ tin cậy thấp hơn.
6. Trả lời: tổng số khách, số khách theo từng giờ, các khoảng thiếu dữ liệu, và những trường hợp không chắc chắn kèm giờ.

## Yêu cầu xem bất thường
- Lọc `abnormal = true`. Mô tả ngắn từng trường hợp (giờ, camera, thấy gì) và đánh giá mức độ đáng lo.
```
