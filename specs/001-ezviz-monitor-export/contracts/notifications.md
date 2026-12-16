# Contract: thông báo (macOS + Telegram)

Mỗi thông báo được gửi **cả hai kênh** (FR-016):
- **macOS**: `osascript` `display notification`, chỉ có tiêu đề và 1 dòng nội dung.
- **Telegram**: gửi ngay; gửi lỗi thì vào outbox và tự thử lại trong tối đa 24 giờ. Tin có ảnh dùng `sendPhoto` hoặc `sendMediaGroup` (≤ 10 ảnh).

Nội dung **không bao giờ** chứa secret hay URL có token. Ảnh được gửi lên từ file cục bộ trong `data/`.

## Khi nào gửi

| Loại | Giờ mở cửa | Ngoài giờ | Gộp |
|------|------------|-----------|-----|
| Phát hiện người / chuyển động | ❌ không gửi | ✅ ngay (bất thường) | Tin đầu gửi ngay; các sự kiện sau của cùng camera trong 60 giây gộp thành 1 tin tiếp theo |
| Bắt kịp lúc khởi động, Mac thức dậy hoặc có mạng lại | Chỉ gồm sự kiện ngoài giờ | ✅ | 1 tin tổng hợp mỗi lượt bắt kịp |
| Camera offline / online trở lại | ✅ | ✅ | Mỗi lần đổi trạng thái 1 tin |
| Thẻ nhớ lỗi / không có thẻ | ✅ | ✅ | 1 tin, chỉ khi đổi trạng thái |
| Lỗi xác thực / quota | ✅ | ✅ | 1 tin cho đến khi hết lỗi |
| Ổ đĩa sắp đầy | ✅ | ✅ | Tối đa 1 tin / ngày |
| Tin Telegram quá 24 giờ chưa gửi được | ✅ | ✅ | Gộp thành 1 tin khi Telegram gửi lại được |
| Tổng kết buổi sáng | Khi cắt clip xong (bắt đầu xử lý lúc `open_end` + 15 phút); muộn nhất 30 phút sau đó | | 1 tin / ngày |
| Không lấy được clip (FR-032) | Kèm trong tin tổng kết | | |

## Mẫu tin

**Bất thường (ngoài giờ)**, kèm ảnh:
```
🚨 H3C · Phát hiện chuyển động
22:31:05 · 15/12/2026 (ngoài giờ)
```
Các sự kiện tiếp theo trong 60 giây, gộp thành 1 tin sau tin đầu:
```
🚨 H3C · thêm 3 sự kiện trong 1 phút (22:31–22:32)
Chuyển động ×2, Phát hiện người ×1
```

**Bắt kịp khi mở Mac**:
```
📥 Trong lúc Mac tắt (22:00 14/12 → 07:45 15/12):
• H3C: 3 bất thường ngoài giờ (02:14, 02:15, 05:40)
• C6N: 12 lượt có người trong giờ mở cửa (đã lưu để thống kê)
```

**Camera**:
```
📴 C6N offline (từ 14:20)
✅ C6N online trở lại (14:41 · mất kết nối 21 phút)
💾 H3C: thẻ nhớ lỗi (chưa format) — camera có thể không ghi hình
```

**Tổng kết buổi sáng**:
```
☀️ Tổng kết 06:00–12:00 · 15/12/2026
• Camera cửa C6N: 38 lượt phát hiện người → 31 clip (9 phút 40 giây)
• Dữ liệu: đầy đủ  |  thiếu ảnh định kỳ 06:00–07:45 (Mac tắt)
• Camera từng offline: không
Dữ liệu: data/ — đưa README_for_ChatGPT.md + events.jsonl + clips cho ChatGPT
```
Khi không có clip:
```
⚠️ Không lấy được video phát lại hôm nay (playback_unavailable) — dùng ảnh sự kiện thay thế
```
Sau 30 phút vẫn chưa cắt clip xong:
```
☀️ Tổng kết 06:00–12:00 · 15/12/2026
• Camera cửa C6N: 96 lượt phát hiện người → 58/85 clip xong, còn 27 đang xử lý
```

**Tin chưa gửi được** (FR-016):
```
⚠️ 5 thông báo từ 22:10 đến 23:40 (14/12) chưa gửi được qua Telegram
Đã hiện trên macOS; chi tiết trong data/events.jsonl
```
