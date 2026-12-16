# Contract (phụ thuộc ngoài): EZVIZ Open Platform API

Tool là **client** của API này. Bảng dưới liệt kê đúng những gì tool dùng. Trạng thái kiểm chứng lấy từ [research.md](../research.md). Mọi dòng "chưa kiểm chứng" phải được xác nhận trong Spike S0.

**Quy ước chung**:
- Mọi lệnh gọi dùng `POST`, `Content-Type: application/x-www-form-urlencoded`.
- Thành công khi `code == "200"`, kiểu chuỗi.
- Host là `{areaDomain}`, trừ `token/get`.
- `accessToken` gửi trong form, **không bao giờ** ghi vào log.

| # | Endpoint | Tham số tool gửi | Trường tool đọc | Dùng cho | Kiểm chứng |
|---|----------|------------------|-----------------|----------|------------|
| 1 | `https://open.ezvizlife.com/api/lapp/token/get` | `appKey`, `appSecret` | `data.accessToken`, `data.expireTime`, `data.areaDomain` | Xác thực (R2) | ✅ tài liệu · S0-1 |
| 2 | `/api/lapp/device/list` | `pageStart`, `pageSize=50` | `page.total`, `data[].deviceSerial`, `deviceName`, `status`, `isEncrypt` (+ model nếu có) | Thiết lập, online/offline | ✅ |
| 3 | `/api/lapp/device/info` | `deviceSerial` | `status`, `isEncrypt`, `model` | Thiết lập | ✅ |
| 4 | `/api/lapp/device/status/get` | `deviceSerial`, `channel` | `diskNum`, `diskState`, `cloudStatus` | Thẻ nhớ (R4); có gói cloud không (R7) | ✅ (không có dung lượng) |
| 5 | `/api/lapp/alarm/device/list` | `deviceSerial`, `startTime`, `endTime` (ms), `alarmType=-1`, `status=2`, `pageStart`, `pageSize=50` | `alarmId`, `alarmType`, `alarmName`, `alarmTime`, `channelNo`, `isEncrypt`, `alarmPicUrl` | Sự kiện (R5) | ✅ · mã loại "người": S0-2 |
| 6 | `/api/lapp/device/capture` | `deviceSerial`, `channelNo=1` | `data.picUrl` (sống 2 giờ) | Ảnh định kỳ (R6) | ✅ tài liệu · hỗ trợ model: S0-5 |
| 7 | `/api/lapp/device/encrypt/off` | `deviceSerial`, `validateCode` | `code` | Thiết lập, chỉ khi người dùng đồng ý | ✅ |
| 8 | `/api/lapp/v2/live/address/get` | `deviceSerial`, `channelNo`, `protocol` (2 HLS → 4 FLV), `type=2` (thẻ nhớ) hoặc `type=3` (cloud, nếu `cloudStatus = 1`), `startTime`, `stopTime`, `quality=2`, `expireTime=300`, `code` chỉ khi camera còn mã hoá | `data.url` | Clip (R7) | ⚠️ **chưa kiểm chứng** trên host quốc tế · S0-4 |

## Ánh xạ lỗi → hành vi

| Mã | Ý nghĩa | Hành vi tool |
|----|---------|--------------|
| `10002` | Token hết hạn | Lấy token mới 1 lần rồi gọi lại |
| `10001`, `10017`, `10030`, `10005` | Sai tham số, appKey không tồn tại, key/secret không khớp, appKey bị khoá | Dừng, báo 1 lần (FR-014), mã thoát 3 |
| `10006`, `10007`, `10029`, `60048` | IP bị chặn, hết lượt gọi, gọi quá nhanh, vượt băng thông | Backoff tới 15 phút, báo 1 lần |
| `20007` | Camera offline | Bỏ qua lần chụp, ghi `status: capture_skipped` (FR-011) |
| `20008` | Chụp quá nhanh | Đợi ≥ 4 giây rồi thử lại 1 lần |
| `60017` | Chụp thất bại | Ghi `image_status: failed` |
| `10051` | Không có quyền | Báo 1 lần; gợi ý kiểm tra tài khoản đã liên kết |
| lỗi khác | | Ghi log (đã che secret), thử lại theo lịch |
