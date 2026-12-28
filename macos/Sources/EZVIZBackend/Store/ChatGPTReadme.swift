import Foundation

/// `README_for_ChatGPT.md`: hướng dẫn ChatGPT đọc dữ liệu (001 FR-028, 010, 012).
/// Nội dung phải giống `monitor/daily.py`; tests/unit/test_shared_schema.py so hai mẫu.
enum ChatGPTReadme {
    static let name = "README_for_ChatGPT.md"
    static let template = #"""
    # Dữ liệu camera — hướng dẫn cho ChatGPT

    ## Bối cảnh
    - Cửa hàng mở cửa {open_start}–{open_end} mỗi ngày, trừ ngày nghỉ (giờ Việt Nam, {tz}).
    - Ngày quán nghỉ: {closed_days}. Ngày nghỉ không có ảnh định kỳ và video tự tải: đó không phải thiếu dữ liệu.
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
    - `playback/<camera>/YYYY-MM-DD/` chứa MP4 tốc độ thường từ thẻ nhớ, mỗi file tối đa 5 phút, tên ghi giờ bắt đầu–kết thúc. {playback_note}
    - Ảnh trong `snapshots/` và video trong `playback/` được dọn theo ngày: mỗi ngày app hỏi chủ quán rồi mới xoá ảnh và video của **{media_days} ngày trước**; `events.jsonl` giữ {retention_days} ngày, nên dòng cũ có thể trỏ tới ảnh đã bị dọn.
    - Trong `playback/`, file đuôi `_partial.mp4` là phần video đã cứu được, tên ghi khoảng giờ ước tính. Không coi khoảng trống giữa các phần là có hình. File đuôi `_sample.mp4` là mẫu ngắn. Tên file có thể lệch vài giây. Dùng đồng hồ trên hình, loại phần trùng. Các file này không có trong events.jsonl hay coverage.

    ## Yêu cầu đếm khách
    1. Đếm theo camera **{door_camera}** trong giờ mở cửa của ngày được hỏi. Dùng bản ghi có `window = "customer_count"` và video playback trong cùng khung giờ, kể cả khi không có cảnh báo.
    2. Đếm số người **đi vào** quán. **Không** đếm người đi ra, người đi ngang qua ngoài cửa, hay nhân viên (nếu nhận ra).
    3. Một người xuất hiện ở nhiều clip hoặc ảnh liên tiếp chỉ tính **một lần**.
    4. Mỗi clip có `alarm_ids` là các lần camera phát hiện người. Một clip có thể có nhiều người.
    5. Đọc bản ghi `coverage` của ngày đó trước:
       - `store_closed: true` nghĩa là quán đóng cửa cả ngày (câu giải thích nằm ở `note`). Không đếm khách, không tính ngày đó vào trung bình, không coi là thiếu dữ liệu hay 0 khách.
       - Báo cáo có ngày đóng cửa thì **bắt buộc** có dòng: "Ngày DD/MM/YYYY: quán đóng cửa, không thống kê khách." Báo cáo nhiều ngày thì ngày đó vẫn có một dòng riêng trong bảng, cột số khách ghi "Đóng cửa".
       - Đối chiếu thêm danh sách **Ngày quán nghỉ** ở đầu file này: ngày có trong danh sách thì là đóng cửa, kể cả khi chưa có bản ghi `coverage`.
       - `gaps` cho biết khoảng thời gian nào thiếu dữ liệu, và lý do.
       - Nếu `clip_fallback_reason` có giá trị, kiểm tra cả video playback thủ công trước khi dùng ảnh dự phòng. Nêu rõ khoảng giờ còn thiếu.
    6. Trả lời: tổng số khách, số khách theo từng giờ, các khoảng thiếu dữ liệu, và những trường hợp không chắc chắn kèm giờ.

    ## Yêu cầu xem bất thường
    - Lọc `abnormal = true`. Mô tả ngắn từng trường hợp (giờ, camera, thấy gì) và đánh giá mức độ đáng lo.

    """#

    static func render(_ config: Config, closedDays: [String]) -> String {
        let door = config.doorCamera, auto = config.autoPlaybackCameras.map(\.name).joined(separator: ", ")
        let others = config.enabledCameras.filter { !$0.door }.map(\.name).joined(separator: ", ")
        let values = [
            "open_start": Schedule.hhmm(config.schedule.openStart),
            "open_end": Schedule.hhmm(config.schedule.openEnd),
            "tz": ShopTime.zoneName,
            "closed_days": closedDays.isEmpty ? "không có" : closedDays.joined(separator: ", "),
            "door_camera": door?.name ?? "(chưa chọn)",
            "door_description": door.flatMap { $0.doorDescription.isEmpty ? nil : $0.doorDescription } ?? "không có mô tả",
            "other_cameras": others.isEmpty ? "không có" : others,
            "playback_note": auto.isEmpty ? "Chỉ có file tải tay (tự tải đang tắt)."
                : "App tự tải video giờ mở cửa theo khung 30 phút cho: \(auto); file tải tay cũng nằm ở đây.",
            "media_days": String(config.mediaRetentionDays),
            "retention_days": String(config.retentionDays),
        ]
        // Thay một lượt, để chữ người dùng nhập có dấu ngoặc nhọn cũng không bị thay tiếp.
        let parts = template.components(separatedBy: "{")
        return parts[0] + parts.dropFirst().map { part in
            guard let end = part.firstIndex(of: "}"), let value = values[String(part[..<end])] else { return "{" + part }
            return value + part[part.index(after: end)...]
        }.joined()
    }

    static func write(_ config: Config, closedDays: [String]) throws {
        try FileManager.default.createDirectory(atPath: config.dataDir, withIntermediateDirectories: true)
        try Files.write(config.dataDir + "/" + name, render(config, closedDays: closedDays))
    }
}
