import XCTest
@testable import EZVIZBackend

final class FakeClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ text: String) { value = ShopTime.parse(text)! }
    override func now() -> Date { lock.withLock { value } }
    /// "2026-12-15T09:00:00" hoặc chỉ giờ "09:00:00" của ngày đang đứng.
    func set(_ text: String) {
        let full = text.count == 8 ? today + "T" + text : text
        lock.withLock { value = ShopTime.parse(full)! }
    }
    func advance(_ seconds: Double) { lock.withLock { value += seconds } }
}

struct NetworkDown: Error {}

extension HTTPTransport {
    func stream(_: String, timeout _: TimeInterval) async throws -> HTTPStream { throw NetworkDown() }
    func reachable(_: String) async -> Bool { true }
}

/// EZVIZ, máy chủ ảnh và Telegram giả (bản Python: tests/conftest.py).
final class FakeWorld: HTTPTransport, @unchecked Sendable {
    static let secrets = ["FAKEAPPKEY1234abcd", "FAKESECRET5678wxyz", "123456:FAKEBOTTOKENzzzz", "987654321", "at.FAKEACCESSTOKEN0001", "PICTOKEN123"]
    private let lock = NSRecursiveLock()
    private let clock: Clock
    private var alarms: [String: [(id: String, ms: Int, row: Record)]] = [:]
    var online = ["SERIALC6N": true, "SERIALH3C": true]
    var disk = ["SERIALC6N": (1, "0"), "SERIALH3C": (1, "0")]
    var networkDown = false, telegramDown = false
    var brokenPics: Set<String> = []
    var nextCodes: [String: [String]] = [:]  // đường dẫn → mã lỗi trả lần tới
    private(set) var calls: [(path: String, form: [String: String])] = []
    private(set) var telegram: [(method: String, text: String, files: Int)] = []

    init(clock: Clock) { self.clock = clock }

    @discardableResult
    func alarm(_ serial: String, _ when: Date, type: Int = 10010, name: String = "Che ống kính", pic: Bool = true, encrypted: Bool = false) -> String {
        lock.withLock {
            let id = String(format: "AL%05d", alarms.values.map(\.count).reduce(0, +) + 1), ms = Int(when.timeIntervalSince1970 * 1000)
            let url = pic ? "https://pics.example/\(id).jpg?Expires=1&token=PICTOKEN123" + (encrypted ? "&isEncrypted=1" : "") : ""
            alarms[serial, default: []].append((id, ms, [
                "alarmId": .string(id), "alarmName": .string(name), "alarmType": .int(type), "alarmTime": .int(ms), "channelNo": .int(1),
                "isEncrypt": .int(encrypted ? 1 : 0), "deviceSerial": .string(serial), "alarmPicUrl": .string(url),
            ]))
            return id
        }
    }
    @discardableResult
    func alarm(_ serial: String, _ when: String, type: Int = 10010, pic: Bool = true, encrypted: Bool = false) -> String {
        alarm(serial, ShopTime.parse(when)!, type: type, pic: pic, encrypted: encrypted)
    }

    func asked(_ path: String, _ serial: String? = nil) -> Int {
        lock.withLock { calls.filter { $0.path == path && (serial == nil || $0.form["deviceSerial"] == serial) }.count }
    }
    func clearTelegram() { lock.withLock { telegram = [] } }

    private func body(_ value: JSONValue) -> Data { value.data() }
    private func ok(_ data: JSONValue, total: Int? = nil) -> Data {
        body(.object(["code": .string("200"), "data": data, "page": .object(["total": .int(total ?? 0)])]))
    }

    func post(_ url: String, form: [String: String]) async throws -> (status: Int, body: Data) {
        if url.hasPrefix(Telegram.api) { return try sent(url, form, files: 0) }
        return try lock.withLock {
            if networkDown { throw NetworkDown() }
            let path = URL(string: url)!.path
            calls.append((path, form))
            if let code = nextCodes[path]?.first {
                nextCodes[path]!.removeFirst()
                return (200, body(.object(["code": .string(code), "msg": .string("fake error")])))
            }
            let serial = form["deviceSerial"] ?? ""
            switch path {
            case "/api/lapp/token/get":
                return (200, ok(.object(["accessToken": .string("at.FAKEACCESSTOKEN0001"), "areaDomain": .string("https://vung.test"),
                                         "expireTime": .int(clock.ms + 7 * 86_400_000)])))
            case "/api/lapp/device/list":
                let rows = online.sorted { $0.key < $1.key }.map { serial, on in
                    JSONValue.object(["deviceSerial": .string(serial), "deviceName": .string("Cam"), "deviceType": .string("CS"),
                                      "status": .int(on ? 1 : 0), "isEncrypt": .int(0)])
                }
                return (200, ok(.array(rows), total: rows.count))
            case "/api/lapp/alarm/device/list":
                let from = Int(form["startTime"]!)!, to = Int(form["endTime"]!)!
                let rows = (alarms[serial] ?? []).filter { $0.ms >= from && $0.ms <= to }.sorted { $0.ms > $1.ms }
                let page = Int(form["pageStart"]!)!, size = Int(form["pageSize"]!)!
                return (200, ok(.array(rows.dropFirst(page * size).prefix(size).map { .object($0.row) }), total: rows.count))
            case "/api/lapp/device/status/get":
                let (num, state) = disk[serial]!
                return (200, ok(.object(["diskNum": .int(num), "diskState": .string(state)])))
            case "/api/lapp/device/capture":
                return (200, ok(.object(["picUrl": .string("https://pics.example/capture.jpg?token=PICTOKEN123")])))
            default: return (404, Data())
            }
        }
    }

    func get(_ url: String) async throws -> HTTPReply {
        try lock.withLock {
            if networkDown { throw NetworkDown() }
            let id = (URL(string: url)!.lastPathComponent as NSString).deletingPathExtension
            return brokenPics.contains(id) ? HTTPReply(status: 500, body: Data()) : HTTPReply(status: 200, body: Data("jpg-\(id)".utf8))
        }
    }

    func upload(_ url: String, form: [String: String], files: [UploadFile]) async throws -> (status: Int, body: Data) {
        try sent(url, form, files: files.count)
    }

    private func sent(_ url: String, _ form: [String: String], files: Int) throws -> (status: Int, body: Data) {
        try lock.withLock {
            if telegramDown { throw NetworkDown() }
            let caption = form["media"].flatMap { try? JSONValue.parse(Data($0.utf8)) }?.array?.first?["caption"]?.string
            telegram.append((String(url.split(separator: "/").last!), form["text"] ?? form["caption"] ?? caption ?? "", files))
            return (200, body(.object(["ok": .bool(true), "result": .object([:])])))
        }
    }
}

/// Một project tạm và các tiến trình giám sát giả chạy trên đó.
class MonitorCase: XCTestCase {
    static let today = "2026-12-15", tomorrow = "2026-12-16"
    var project: TempProject!
    var clock: FakeClock!
    var world: FakeWorld!
    var titles: [String] = []
    var freeGB = 100.0
    private var open: [Monitor] = []

    var toml: String {
        """
        data_dir = "data"
        [schedule]
        open_start = "06:00"
        open_end = "12:00"
        [abnormal]
        alarm_types = "all"
        notify_group_seconds = 60
        [clips]
        enabled = false
        [playback]
        auto = false
        [[cameras]]
        name = "C6N"
        serial = "SERIALC6N"
        door = true
        [[cameras]]
        name = "H3C"
        serial = "SERIALH3C"

        """
    }
    var data: String { project.path + "/data" }
    var paths: Paths { Paths(project: project.path, stateDir: project.path + "/state", logDir: project.path + "/logs") }

    override func setUpWithError() throws {
        project = try TempProject()
        try project.write(".env", "EZVIZ_APP_KEY=FAKEAPPKEY1234abcd\nEZVIZ_APP_SECRET=FAKESECRET5678wxyz\n"
            + "TELEGRAM_BOT_TOKEN=123456:FAKEBOTTOKENzzzz\nTELEGRAM_CHAT_ID=987654321\n")
        try project.write("config.toml", toml)
        clock = FakeClock("2026-12-15T22:00:00")
        world = FakeWorld(clock: clock)
        titles = []
    }

    override func tearDown() { open.forEach { $0.c.state.close() } }

    func edit(_ old: String, _ new: String) throws {
        let text = try String(contentsOfFile: project.path + "/config.toml", encoding: .utf8)
        XCTAssertTrue(text.contains(old))
        try project.write("config.toml", text.replacingOccurrences(of: old, with: new))
    }

    var playbackRunner: AutoPlayback.Runner?
    var clips: ClipSource?

    func options(_ playback: PlaybackLink = .init()) -> Monitor.Options {
        .init(clock: clock, http: world, mac: { [unowned self] title, _ in titles.append(title) }, playback: playback,
              playbackRunner: playbackRunner, clips: clips, freeGB: { [unowned self] in freeGB })
    }

    /// Tạo tiến trình mới trên cùng project và state, như khởi động lại.
    func make(register: Bool = false, playback: PlaybackLink = .init()) throws -> Monitor {
        let m = try Monitor(paths: paths, options: options(playback))
        open.append(m)
        if register { try m.registerJobs() }
        return m
    }

    func started() async throws -> Monitor {
        let m = try make(register: true)
        try await m.alarms.catchUp()
        await m.scheduler.tick()
        return m
    }

    func run(_ m: Monitor, _ seconds: Int, step: Int = 5) async {
        for _ in 0..<seconds / step {
            clock.advance(Double(step))
            await m.scheduler.tick()
        }
    }

    func lines() -> [Record] {
        ((try? String(contentsOfFile: data + "/events.jsonl", encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { (try? JSONValue.parse(Data($0.utf8)))?.object }
    }
    func latest(_ type: String, _ camera: String? = nil) -> [Record] {
        var order: [String] = [], byID: [String: Record] = [:]
        for r in lines() { if byID.updateValue(r, forKey: r.text("id")!) == nil { order.append(r.text("id")!) } }
        return order.compactMap { byID[$0] }.filter { $0.text("type") == type && (camera == nil || $0.text("camera") == camera) }
    }
    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: data + "/" + relative) }
    func titled(_ prefix: String) -> [String] { titles.filter { $0.hasPrefix(prefix) } }

    /// File giả trong thư mục dữ liệu, giờ lưu cho trước (mặc định một giờ trước theo giờ thật).
    @discardableResult
    func touch(_ relative: String, saved: Date = Date().addingTimeInterval(-3600)) throws -> String {
        try project.write("data/" + relative, "0123456789")
        try FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: data + "/" + relative)
        return relative
    }

    func assertThrows<T>(_ part: String, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> T) async {
        do {
            _ = try await body()
            XCTFail("phải báo lỗi", file: file, line: line)
        } catch { XCTAssertTrue("\(error)".contains(part), "\(error)", file: file, line: line) }
    }
}
