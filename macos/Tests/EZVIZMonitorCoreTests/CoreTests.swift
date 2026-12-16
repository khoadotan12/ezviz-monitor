import XCTest
@testable import EZVIZMonitorCore

final class MessageTests: XCTestCase {
    func testDecodeState() throws {
        let line = """
        {"type":"state","ts":"2026-12-16T09:00:05+07:00","started_at":"2026-12-16T08:30:00+07:00",
         "mode":"business_hours","open_start":"06:00","open_end":"12:00","timezone":"Asia/Ho_Chi_Minh",
         "last_sync_at":null,"next_capture_at":"2026-12-16T09:01:00+07:00",
         "today":{"date":"2026-12-16","snapshots":120,"events":7},"storage_bytes":123456789,"data_dir":"/d",
         "cameras":[{"name":"C6N","serial_tail":"1275","model":"CS-C6N","door":true,"door_description":"Cửa",
           "enabled":true,"online":true,"missing_from_account":false,"snapshot_seconds":60,
           "last_capture_at":null,"last_capture_image":"snapshots/C6N/2026-12-16_09-00-00.jpg",
           "next_capture_at":null,"last_error":null}]}
        """.replacingOccurrences(of: "\n", with: "")
        guard case let .state(s) = try BackendMessage.decode(Data(line.utf8)) else { return XCTFail() }
        XCTAssertTrue(s.isBusinessHours)
        XCTAssertEqual(s.today.snapshots, 120)
        XCTAssertEqual(s.cameras.first?.snapshotSeconds, 60)
        XCTAssertEqual(s.cameras.first?.online, true)
        XCTAssertNil(s.lastSyncAt)
    }

    func testDecodeOtherMessages() throws {
        XCTAssertEqual(try BackendMessage.decode(Data(#"{"type":"hello","version":"0.1.0","pid":42,"project":"/p"}"#.utf8)),
                       .hello(version: "0.1.0", pid: 42))
        XCTAssertEqual(try BackendMessage.decode(Data(#"{"type":"result","id":"1","ok":true,"data":{"image":"a.jpg"}}"#.utf8)),
                       .result(id: "1", ok: true, error: nil, image: "a.jpg"))
        XCTAssertEqual(try BackendMessage.decode(Data(#"{"type":"fatal","code":"locked","message":"m","pid":7}"#.utf8)),
                       .fatal(code: "locked", message: "m"))
        XCTAssertEqual(try BackendMessage.decode(Data(#"{"type":"stopped"}"#.utf8)), .stopped)
        guard case let .activity(a) = try BackendMessage.decode(Data(
            #"{"type":"activity","ts":"t","level":"warning","category":"camera","message":"H3C offline"}"#.utf8))
        else { return XCTFail() }
        XCTAssertEqual(a.level, .warning)
        XCTAssertEqual(a.category, "camera")
    }

    func testCommandLines() throws {
        let line = BackendCommand.captureNow(camera: "C6N", id: "7").line()
        XCTAssertEqual(line.last, 0x0A)
        let obj = try JSONSerialization.jsonObject(with: line.dropLast()) as? [String: String]
        XCTAssertEqual(obj, ["cmd": "capture_now", "camera": "C6N", "id": "7"])
    }

    func testLineBufferSplitsChunks() {
        var buf = LineBuffer()
        XCTAssertEqual(buf.append(Data("{\"a\":".utf8)), [])
        let lines = buf.append(Data("1}\n\n{\"b\":2}\n{\"c\"".utf8))
        XCTAssertEqual(lines.map { String(decoding: $0, as: UTF8.self) }, ["{\"a\":1}", "{\"b\":2}"])
        XCTAssertEqual(buf.append(Data(":3}\n".utf8)).count, 1)
    }

    func testDecodeSettingsWithoutSecretValues() throws {
        let json = """
        {"project":"/p","data_dir":"/p/data","log_dir":"/l","retention_days":30,"open_start":"06:00",
         "open_end":"12:00","default_snapshot_seconds":900,"default_door_snapshot_seconds":60,
         "min_snapshot_seconds":30,"macos_notifications":true,"telegram_enabled":true,
         "cameras":[{"name":"H3C","serial":"BK1","channel":1,"enabled":true,"door":false,"door_description":"",
           "snapshot_seconds":null,"effective_snapshot_seconds":900,"model":null}],
         "secrets":{"ezviz_app_key":"set","ezviz_app_key_tail":"****abcd","ezviz_app_secret":"set",
           "ezviz_api_base":"https://ivnopen.ezvizlife.com","telegram_bot_token":"not_set","telegram_chat_id":"not_set"}}
        """
        let s = try JSONCoding.decoder().decode(SettingsInfo.self, from: Data(json.utf8))
        XCTAssertEqual(s.cameras.first?.effectiveSnapshotSeconds, 900)
        XCTAssertEqual(s.secrets.ezvizAppKeyTail, "****abcd")
    }
}

final class GalleryTests: XCTestCase {
    func testScanFiltersByDateCameraAndTime() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = [
            "C6N/2026-12-16_06-00-00.jpg", "C6N/2026-12-16_09-30-15.jpg", "C6N/2026-12-16_09-30-15_2.jpg",
            "C6N/2026-12-15_09-00-00.jpg", "C6N/2026-12-16_10-00-00.jpg.part", "C6N/notes.txt",
            "H3C/2026-12-16_11-59-00.jpg",
        ]
        for f in files {
            let url = dir.appendingPathComponent("snapshots/\(f)")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        XCTAssertEqual(GalleryIndex.cameras(dataDir: dir), ["C6N", "H3C"])
        let all = GalleryIndex.scan(dataDir: dir, query: GalleryQuery(date: "2026-12-16"))
        XCTAssertEqual(all.map(\.url.lastPathComponent), [
            "2026-12-16_11-59-00.jpg", "2026-12-16_09-30-15_2.jpg", "2026-12-16_09-30-15.jpg", "2026-12-16_06-00-00.jpg",
        ])
        let morning = GalleryIndex.scan(dataDir: dir, query: GalleryQuery(date: "2026-12-16", camera: "C6N",
                                                                           fromMinute: 9 * 60, toMinute: 10 * 60))
        XCTAssertEqual(morning.count, 2)
        XCTAssertEqual(morning.first?.time, "09:30:15")
    }
}

final class FormatTests: XCTestCase {
    func testParseAndFormat() {
        XCTAssertNotNil(TimeText.parse("2026-12-16T09:00:05+07:00"))
        XCTAssertNotNil(TimeText.parse("2026-12-16T09:00:05"))
        XCTAssertNil(TimeText.parse("nope"))
        XCTAssertEqual(TimeText.duration(3725), "1 giờ 02 phút")
        XCTAssertEqual(TimeText.duration(200), "3 phút 20 giây")
        XCTAssertEqual(TimeText.interval(60), "60 giây")
        XCTAssertEqual(TimeText.interval(900), "15 phút")
        XCTAssertEqual(TimeText.interval(0), "Tắt")
        XCTAssertEqual(TimeText.minutes("06:30"), 390)
        XCTAssertNil(TimeText.minutes("25:00"))
        XCTAssertEqual(TimeText.hhmm(390), "06:30")
    }
}
