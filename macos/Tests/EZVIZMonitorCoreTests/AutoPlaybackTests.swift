import XCTest
@testable import EZVIZMonitorCore

/// 005: trạng thái tự tải video thẻ nhớ và tin "playback_saved".
final class AutoPlaybackTests: XCTestCase {
    func testDecodeCameraAutoPlaybackStatus() throws {
        let line = """
        {"type":"state","mode":"business_hours","open_start":"06:00","open_end":"13:30",
         "today":{"date":"2026-12-16","snapshots":1,"events":0},"storage_bytes":1,"data_dir":"/d",
         "media_retention_days":4,
         "media":{"snapshots_today":3,"snapshots_total":9,"snapshots_delete_tomorrow":2,"playback_today":1,
           "playback_total":5,"playback_delete_tomorrow":4,"delete_date":"2026-12-13"},
         "cameras":[{"name":"H3C","door":false,"enabled":true,"snapshot_seconds":300,
           "auto_playback":{"enabled":true,"next_run_at":"2026-12-16T09:30:08+07:00",
             "current":{"date":"2026-12-16","window":"08:30–09:00","progress":0.5,"message":"đoạn 3/6","started_at":null},
             "queued":1,"waiting_reason":null,"today_done":5,"today_windows":15,"gaps_today":["08:15–08:20"],
             "last":{"date":"2026-12-16","window":"08:00–08:30","status":"partial","finished_at":"x",
               "segments_ok":5,"segments_total":6,"new_files":5,"missing":["08:15–08:20"],"message":""},
             "saved_at":"2026-12-16T09:00:40+07:00"}}]}
        """.replacingOccurrences(of: "\n", with: "")
        guard case let .state(s) = try BackendMessage.decode(Data(line.utf8)) else { return XCTFail() }
        XCTAssertEqual(s.openEnd, "13:30")
        XCTAssertEqual(s.mediaRetentionDays, 4)
        XCTAssertEqual(s.media?.playbackDeleteTomorrow, 4)
        XCTAssertEqual(s.media?.deleteDay, "13/12")
        let auto = try XCTUnwrap(s.cameras.first?.autoPlayback)
        XCTAssertEqual(auto.todayDone, 5)
        XCTAssertEqual(auto.current?.progress, 0.5)
        XCTAssertEqual(auto.last?.summary, "08:00–08:30: thiếu 08:15–08:20")
        XCTAssertEqual(auto.gapsToday, ["08:15–08:20"])
    }

    func testOldStateWithoutAutoPlaybackStillDecodes() throws {
        let line = #"{"type":"state","mode":"after_hours","open_start":"06:00","open_end":"12:00","today":{"date":"d","snapshots":0,"events":0},"storage_bytes":0,"data_dir":"/d","cameras":[{"name":"C6N","door":true,"enabled":true,"snapshot_seconds":60}]}"#
        guard case let .state(s) = try BackendMessage.decode(Data(line.utf8)) else { return XCTFail() }
        XCTAssertNil(s.cameras.first?.autoPlayback)
        XCTAssertNil(s.media)
    }

    func testPlaybackSavedMessage() throws {
        let msg = try BackendMessage.decode(Data(#"{"type":"playback_saved","camera":"C6N","date":"2026-12-16"}"#.utf8))
        XCTAssertEqual(msg, .playbackSaved(camera: "C6N", date: "2026-12-16"))
    }

    func testLastResultSummaries() {
        var last = AutoPlaybackStatus.Last(date: "d", window: "06:00–06:30", status: "done", finishedAt: nil,
                                           segmentsOk: 6, segmentsTotal: 6, newFiles: 6, missing: [], message: nil)
        XCTAssertEqual(last.summary, "06:00–06:30: đủ 6/6 đoạn")
        last.status = "failed"
        last.message = "camera đang offline"
        XCTAssertEqual(last.summary, "06:00–06:30: không tải được — camera đang offline")
    }

    func testSettingsCameraKeepsAutoPlaybackFlag() throws {
        let json = #"{"name":"H3C","serial":"S","channel":1,"enabled":true,"door":false,"door_description":"","auto_playback":false}"#
        let cam = try JSONCoding.decoder().decode(SettingsCamera.self, from: Data(json.utf8))
        XCTAssertEqual(cam.autoPlayback, false)
    }
}
