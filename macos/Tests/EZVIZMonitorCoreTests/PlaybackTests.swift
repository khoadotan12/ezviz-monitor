import Foundation
import XCTest
@testable import EZVIZMonitorCore

final class PlaybackTests: XCTestCase {
    func testLocalTimeAndRange() throws {
        // 23:03 UTC the night before is 06:03 in Vietnam.
        let t = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-15T23:03:30Z"))
        let end = t.addingTimeInterval(15)
        let r = try XCTUnwrap(PlaybackRequest(camera: "C6N", date: t, from: t, to: end,
                                              now: end.addingTimeInterval(10)))
        XCTAssertEqual(r.arguments(.python(URL(fileURLWithPath: "/py"))), ["-m", "ezviz_monitor.playback", "C6N", "2026-12-16",
                                     "06:03:30", "06:03:45", "--ipc"])
        XCTAssertEqual(r.seconds, 15)
        XCTAssertNil(PlaybackRequest(camera: "C6N", date: t, from: t, to: end, now: end))
        XCTAssertNil(PlaybackRequest(camera: "C6N", date: t, from: end, to: t, now: end))
    }

    func testSegmentCountAndParallelLimit() throws {
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-16T00:00:00Z"))
        for (seconds, count, streams) in [(300, 1, 1), (301, 2, 2), (2400, 8, 8), (2401, 9, 8)] {
            let end = start.addingTimeInterval(Double(seconds))
            let request = try XCTUnwrap(PlaybackRequest(camera: "C6N", date: start, from: start, to: end,
                                                        now: end.addingTimeInterval(10)))
            XCTAssertEqual(request.segmentCount, count)
            XCTAssertEqual(request.streamLimit, streams)
        }
    }

    func testProgressMessage() throws {
        let line = #"{"type":"playback","phase":"running","progress":0.3,"message":"C6N"}"#
        guard case let .playback(info) = try BackendMessage.decode(Data(line.utf8)) else {
            return XCTFail("missing progress")
        }
        XCTAssertEqual(info.progress, 0.3)
        XCTAssertEqual(info.message, "C6N")
    }

    func testHistory() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        for name in ["C6N_20261216_073000-073015_sample.mp4", "C6N_20261216_060330-060345.mp4",
                     "C6N_20261216_101500-101713_partial.mp4",
                     ".unfinished.mp4", "source.flv"] {
            try Data([1,2]).write(to: dir.appending(path: name))
        }
        try fm.createSymbolicLink(at: dir.appending(path: "alias.mp4"), withDestinationURL: dir.appending(path: "source.flv"))
        let files = PlaybackFile.list(in: dir)
        XCTAssertEqual(files.map(\.title), ["10:15:00 – 10:17:13 · Một phần",
                                           "07:30:00 – 07:30:15 · Mẫu", "06:03:30 – 06:03:45"])
        XCTAssertEqual(files.first?.bytes, 2)
    }
}

final class BackendChoiceTests: XCTestCase {
    func testPythonIsDefaultAndSwiftNeedsTheHiddenKey() {
        XCTAssertFalse(BackendRuntime.usesSwift(environment: [:], stored: nil, swiftOnly: false))
        XCTAssertTrue(BackendRuntime.usesSwift(environment: [:], stored: "swift", swiftOnly: false))
        XCTAssertTrue(BackendRuntime.usesSwift(environment: ["EZVIZ_MONITOR_BACKEND": "swift"], stored: nil, swiftOnly: false))
        XCTAssertFalse(BackendRuntime.usesSwift(environment: ["EZVIZ_MONITOR_BACKEND": "python"], stored: "swift", swiftOnly: false))
        XCTAssertTrue(BackendRuntime.usesSwift(environment: ["EZVIZ_MONITOR_BACKEND": "python"], stored: nil, swiftOnly: true))
        let z = PlaybackRequest.zone, day = ISO8601DateFormatter().date(from: "2026-12-16T00:00:00+07:00")!
        XCTAssertEqual(z.secondsFromGMT(), 7 * 3600)
        let r = PlaybackRequest(camera: "C6N", date: day, from: day + 6 * 3600, to: day + 7 * 3600, now: day + 86400)
        XCTAssertEqual(r?.arguments(.init(executable: URL(fileURLWithPath: "/b"), prefix: [])), ["playback", "C6N", "2026-12-16", "06:00:00", "07:00:00", "--ipc"])
    }
}
