import XCTest
@testable import EZVIZBackend

/// Cùng bộ mẫu với tests/unit/test_shared_cases.py: hai bản phải ra cùng cấu hình và cùng câu lỗi (100 SC-S02).
final class SharedCasesTests: XCTestCase {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func dump(_ c: Config) -> JSONValue {
        func types(_ t: AlarmTypes) -> JSONValue {
            if case let .only(list) = t { return .array(list.map(JSONValue.int)) }
            return .string("all")
        }
        let s = c.schedule, k = c.clips
        let inside = c.dataDir.hasPrefix(c.project + "/")
        return .object([
            "data_dir": .string(inside ? String(c.dataDir.dropFirst(c.project.count + 1)) : c.dataDir),
            "retention_days": .int(c.retentionDays),
            "media_retention_days": .int(c.mediaRetentionDays),
            "schedule": .array([.string(Schedule.hhmm(s.openStart)), .string(Schedule.hhmm(s.openEnd)), .int(s.dailyJobDelayMinutes),
                                .int(s.alarmPollSeconds), .int(s.statusPollSeconds), .int(s.sdCheckHours), .int(s.snapshotMinutes),
                                .int(s.doorSnapshotSeconds)]),
            "abnormal": .array([types(c.abnormalTypes), .int(c.notifyGroupSeconds)]),
            "person": types(c.personTypes),
            "clips": .array([.bool(k.enabled), .int(k.preSeconds), .int(k.postSeconds), .int(k.mergeGapSeconds), .int(k.maxSeconds),
                             .int(k.maxConcurrent), .int(k.height), .int(k.fps), .bool(k.keepSource)]),
            "min_free_gb": .double(c.minFreeGB),
            "notify": .array([.bool(c.notifyMacOS), .bool(c.notifyTelegram)]),
            "playback_auto": .bool(c.playbackAuto),
            "cameras": .array(c.cameras.map {
                .array([.string($0.name), .string($0.serial), .int($0.channel), .bool($0.door), .string($0.doorDescription),
                        .bool($0.enabled), .opt($0.snapshotSeconds), .int($0.snapshotInterval(s)), .bool($0.autoPlayback)])
            }),
            "auto_playback": .strings(c.autoPlaybackCameras.map(\.name)),
        ])
    }

    func testSharedCases() throws {
        let data = try Data(contentsOf: Self.repo.appendingPathComponent("tests/shared/config_cases.json"))
        let cases = try XCTUnwrap(JSONValue.parse(data).array)
        XCTAssertGreaterThanOrEqual(cases.count, 50)
        for item in cases {
            let name = item["name"]?.string ?? "?"
            let project = try TempProject()
            try project.write("config.toml", XCTUnwrap(item["toml"]?.string))
            do {
                let config = try Config.load(project: project.path)
                XCTAssertNil(item["error_field"]?.string, "\(name): phải báo lỗi")
                XCTAssertEqual(dump(config).data(), item["expect"]?.data(), name)
            } catch let error as ConfigError {
                XCTAssertEqual(error.field, item["error_field"]?.string, "\(name): \(error)")
                if let text = item["error"]?.string {
                    XCTAssertEqual(error.description, text, name)
                } else {
                    XCTAssertTrue(error.message.hasPrefix("sai cú pháp TOML: "), "\(name): \(error)")
                }
            }
        }
    }
}

/// Thư mục tạm có đường dẫn thật (không qua symlink), tự xoá.
final class TempProject {
    let path: String

    init() throws {
        let dir = NSTemporaryDirectory() + "ezviz-backend-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        path = Paths.resolve(dir)
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }

    func write(_ name: String, _ text: String) throws {
        let url = URL(fileURLWithPath: path + "/" + name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
}
