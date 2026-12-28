import XCTest
@testable import EZVIZBackend

/// Cloud EZVIZ giả: trả lời theo hàng đợi cho từng đường dẫn, ghi lại các lần gọi.
private actor FakeCloud: HTTPTransport {
    private var replies: [String: [String]]
    private(set) var calls: [(path: String, form: [String: String])] = []

    init(_ replies: [String: [String]]) { self.replies = replies }

    func post(_ url: String, form: [String: String]) async throws -> (status: Int, body: Data) {
        let path = URL(string: url)!.path
        calls.append((path, form))
        guard var queue = replies[path], let first = queue.first else { return (404, Data()) }
        if queue.count > 1 { queue.removeFirst(); replies[path] = queue }
        return (200, Data(first.utf8))
    }

    func get(_ url: String) async throws -> HTTPReply { HTTPReply(status: 404, body: Data()) }
    func upload(_ url: String, form: [String: String], files: [UploadFile]) async throws -> (status: Int, body: Data) { (404, Data()) }

    func count(_ path: String) -> Int { calls.filter { $0.path == path }.count }
}

final class EzvizClientTests: XCTestCase {
    private let tokenPath = "/api/lapp/token/get", listPath = "/api/lapp/device/list"
    private let secrets = Secrets(appKey: "FAKEAPPKEY1234abcd", appSecret: "FAKESECRET5678wxyz", apiBase: "https://api.test")

    private func token(_ name: String, expire: Int = 4_000_000_000_000) -> String {
        #"{"code":"200","data":{"accessToken":"\#(name)","areaDomain":"https://vung.test/","expireTime":\#(expire)}}"#
    }
    private func devices(_ range: Range<Int>, total: Int) -> String {
        let rows = range.map { #"{"deviceSerial":"S\#($0)","deviceName":"Cam \#($0)","deviceType":"CS-C6N","status":1,"isEncrypt":0}"# }
        return #"{"code":"200","page":{"total":\#(total)},"data":[\#(rows.joined(separator: ","))]}"#
    }

    func testReadsAllPagesWithOneToken() async throws {
        let cloud = FakeCloud([tokenPath: [token("token-gia-1")], listPath: [devices(0..<50, total: 52), devices(50..<52, total: 52)]])
        let list = try await EzvizClient(secrets: secrets, http: cloud).devices()
        XCTAssertEqual(list.count, 52)
        XCTAssertEqual(list[51], Device(serial: "S51", name: "Cam 51", model: "CS-C6N", online: true, encrypted: false))
        let calls = await cloud.calls
        XCTAssertEqual(calls.map { $0.form["pageStart"] }, [nil, "0", "1"])
    }

    func testExpiredTokenIsRenewedOnce() async throws {
        let cloud = FakeCloud([tokenPath: [token("token-gia-1"), token("token-gia-2")],
                               listPath: [#"{"code":"10002","msg":"accessToken expired"}"#, devices(0..<1, total: 1)]])
        let list = try await EzvizClient(secrets: secrets, http: cloud).devices()
        XCTAssertEqual(list.count, 1)
        let calls = await cloud.calls
        XCTAssertEqual(calls.last?.form["accessToken"], "token-gia-2")
        XCTAssertEqual(calls.count, 4)
    }

    func testRateLimitStopsCallingForAWhile() async throws {
        let cloud = FakeCloud([tokenPath: [token("token-gia-1")], listPath: [#"{"code":"10029","msg":"too fast"}"#]])
        let client = EzvizClient(secrets: secrets, http: cloud, nowMS: { 1_000_000 })
        for expected in ["10029", "backoff"] {
            do {
                _ = try await client.devices()
                XCTFail("phải báo lỗi")
            } catch let error as EzvizError {
                XCTAssertEqual(error.kind, .rateLimit)
                XCTAssertEqual(error.code, expected)
            }
        }
        let asked = await cloud.count(listPath)
        XCTAssertEqual(asked, 1)
    }

    func testConnectionReportsWrongSecretWithoutLeakingIt() async throws {
        let project = try TempProject()
        try project.write(".env", "EZVIZ_APP_KEY=FAKEAPPKEY1234abcd\nEZVIZ_APP_SECRET=FAKESECRET5678wxyz\n")
        let cloud = FakeCloud([tokenPath: [#"{"code":"10030","msg":"FAKESECRET5678wxyz"}"#]])
        let result = await SettingsReport.testConnection(project: project.path, http: cloud)
        XCTAssertEqual(result["ok"], .bool(false))
        let text = String(decoding: JSONValue.object(result).data(), as: UTF8.self)
        XCTAssertTrue(text.contains("[10030] appKey và appSecret không khớp nhau"))
        XCTAssertFalse(text.contains("FAKESECRET5678wxyz"))
    }

    func testHTTPErrorHasNoURL() async throws {
        let project = try TempProject()
        try project.write(".env", "EZVIZ_APP_KEY=FAKEAPPKEY1234abcd\nEZVIZ_APP_SECRET=FAKESECRET5678wxyz\n")
        let result = await SettingsReport.testConnection(project: project.path, http: FakeCloud([:]))
        XCTAssertEqual(result["error"], .string("không kết nối được EZVIZ: HTTP 404"))
    }

    func testFormEncoding() {
        XCTAssertEqual(String(decoding: SystemHTTP.encode(["b": "a+b &=", "a": "ố"]), as: UTF8.self), "a=%E1%BB%91&b=a%2Bb%20%26%3D")
    }
}
