import XCTest
@testable import EZVIZMonitorCore

final class LanguageTests: XCTestCase {
    override func tearDown() { LanguageStore.shared.current = .vi }

    func testStoredLanguageDefaultsToVietnamese() {
        XCTAssertEqual(AppLanguage(stored: nil), .vi)
        XCTAssertEqual(AppLanguage(stored: "fr"), .vi)
        XCTAssertEqual(AppLanguage(stored: "en"), .en)
    }

    func testSwitchTakesEffectImmediately() {
        XCTAssertEqual(L("Lưu", "Save"), "Lưu")
        XCTAssertEqual(MessageText.show("Đã dừng giám sát"), "Đã dừng giám sát")
        LanguageStore.shared.current = .en
        XCTAssertEqual(L("Lưu", "Save"), "Save")
        XCTAssertEqual(MessageText.show("Đã dừng giám sát"), "Monitoring stopped")
    }

    func testDurationsAndSizesInEnglish() {
        LanguageStore.shared.current = .en
        XCTAssertEqual(TimeText.duration(3725), "1 h 02 min")
        XCTAssertEqual(TimeText.duration(200), "3 min 20 s")
        XCTAssertEqual(TimeText.duration(90000), "1 day 1 h")
        XCTAssertEqual(TimeText.interval(0), "Off")
        XCTAssertEqual(TimeText.interval(900), "15 min")
        XCTAssertEqual(TimeText.interval(3600), "1 hour")
        XCTAssertEqual(ByteText.string(1_500_000), "1.5 MB")
        XCTAssertEqual(plural(1, "photo"), "1 photo")
        XCTAssertEqual(plural(0, "photo"), "0 photos")
    }

    func testBackendMessages() {
        let cases = [
            "Bắt đầu giám sát 2 camera": "Started monitoring 2 cameras",
            "C6N: đã chụp ảnh snapshots/C6N/a.jpg (chụp ngay)": "C6N: captured snapshots/C6N/a.jpg (capture now)",
            "Đang tải · C6N · 06:00:00–06:05:00 · 3/6 đoạn · 4/8 luồng · yêu cầu 4×":
                "Downloading · C6N · 06:00:00–06:05:00 · 3/6 segments · 4/8 streams · 4× requested",
            "Thử lại 1/3 · C6N · 08:00:00–08:05:00 · 3/6 đoạn · 0/8 luồng":
                "Retry 1/3 · C6N · 08:00:00–08:05:00 · 3/6 segments · 0/8 streams",
            // Lỗi lồng nhau: câu ngoài và lý do bên trong đều được dịch.
            "Chụp không được: EZVIZ không chụp được ảnh: [20007] Camera đang offline — Kiểm tra nguồn điện và Wi-Fi của camera.":
                "Capture failed: EZVIZ could not capture an image: [20007] The camera is offline — Check the camera's power and Wi-Fi.",
            "Đã thử lại 3 lần. Bỏ qua 08:15:00–08:20:00. Luồng dừng sớm ở 12/300 giây.":
                "Retried 3 times. Skipped 08:15:00–08:20:00. The stream stopped early at 12/300 seconds.",
            "schedule.open_start: phải sớm hơn schedule.open_end (chưa hỗ trợ qua nửa đêm)":
                "schedule.open_start: must be earlier than schedule.open_end (past midnight is not supported)",
            "C6N · 08:00–08:30: Mac mất mạng hoặc vừa ngủ, chờ có mạng lại rồi tải tiếp (không tính lần thử)":
                "C6N · 08:00–08:30: The Mac lost its network or was asleep; waiting for the network, then resuming (not counted as an attempt)",
        ]
        for (vi, en) in cases { XCTAssertEqual(MessageText.english(vi), en) }
    }

    func testUnknownMessagesStayAsTheyAre() {
        XCTAssertEqual(MessageText.english("Câu này không có trong bảng"), "Câu này không có trong bảng")
        XCTAssertEqual(MessageText.english("plain ascii"), "plain ascii")
        XCTAssertEqual(MessageText.english(""), "")
    }

    /// Bản tiếng Anh không còn chữ Việt, và chỉ dùng chỗ trống mà câu gốc có.
    func testCatalogLines() {
        for line in MessageCatalog.text.split(separator: "\n") {
            let sides = line.components(separatedBy: " => ")
            XCTAssertEqual(sides.count, 2, String(line))
            let holes = { (s: String) in s.components(separatedBy: "{").count - 1 }
            XCTAssertEqual(holes(sides[0]), holes(sides[1]), String(line))
            let accents = CharacterSet(charactersIn: "ăâđêôơưàáảãạèéẻẽẹìíỉĩịòóỏõọùúủũụỳýỷỹỵấầẩẫậắằẳẵặếềểễệốồổỗộớờởỡợứừửữự")
            XCTAssertNil(sides[1].lowercased().rangeOfCharacter(from: accents), String(line))
            XCTAssertFalse(sides[0].hasSuffix("."), "bỏ dấu chấm cuối: \(line)")
        }
    }
}
