import Network
import XCTest
@testable import EZVIZBackend

/// Luồng HTTP thật qua một máy chủ trên máy này.
final class HTTPStreamTests: XCTestCase {
    /// Trả header ngay; gửi nội dung khi đã có đủ `together` kết nối. `/stall` gửi một phần rồi im lặng.
    private final class LocalServer: @unchecked Sendable {
        private let listener: NWListener, queue = DispatchQueue(label: "server"), together: Int
        private var waiting: [NWConnection] = []
        private(set) var closed = 0
        init(together: Int) throws {
            self.together = together
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
        }
        func start() async -> UInt16 {
            listener.newConnectionHandler = { [self] c in
                c.start(queue: queue)
                c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, _, _ in
                    let request = String(decoding: data ?? Data(), as: UTF8.self)
                    let status = request.contains("/busy") ? "503 Busy" : "200 OK"
                    c.send(content: Data("HTTP/1.1 \(status)\r\nContent-Type: video/x-flv\r\nContent-Length: 5\r\nConnection: close\r\n\r\n\(request.contains("/stall") ? "vi" : request.contains("/busy") ? "video" : "")".utf8), completion: .idempotent)
                    if request.contains("/stall") || request.contains("/busy") {
                        c.receive(minimumIncompleteLength: 1, maximumLength: 1) { [self] _, _, _, _ in closed += 1 }
                        return
                    }
                    waiting.append(c)
                    if waiting.count >= together { waiting.forEach { $0.send(content: Data("video".utf8), completion: .idempotent) } }
                }
            }
            return await withCheckedContinuation { done in
                listener.stateUpdateHandler = { [listener] in if case .ready = $0 { done.resume(returning: listener.port!.rawValue) } }
                listener.start(queue: queue)
            }
        }
        var closedCount: Int { queue.sync { closed } }
        func stop() { listener.cancel() }
    }

    func testEightConnectionsToOneHostRunTogether() async throws {
        let server = try LocalServer(together: 8), http = SystemHTTP(timeout: 10), url = "http://127.0.0.1:\(await server.start())/a"
        defer { server.stop() }
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    let stream = try await http.stream(url, timeout: 5)
                    var body = Data()
                    for try await chunk in stream.chunks { body += chunk }
                    return "\(stream.status) " + String(decoding: body, as: UTF8.self)
                }
            }
            for try await text in group { XCTAssertEqual(text, "200 video") }
        }
    }

    func testStatusTimeoutCancelAndUnreachable() async throws {
        let server = try LocalServer(together: 1), http = SystemHTTP(timeout: 10), base = "http://127.0.0.1:\(await server.start())"
        let busy = try await http.stream(base + "/busy", timeout: 5)
        XCTAssertEqual(busy.status, 503)
        busy.cancel()
        let slow = try await http.stream(base + "/stall?sign=PRIVATE", timeout: 1)
        do { for try await _ in slow.chunks {}; XCTFail("phải hết giờ") } catch {
            XCTAssertEqual((error as? NetworkError)?.kind, .timeout)
            XCTAssertFalse("\(error)".contains("PRIVATE"))
        }
        let task = Task { for try await _ in try await http.stream(base + "/stall", timeout: 30).chunks {} }
        try await Task.sleep(for: .milliseconds(200))
        let before = server.closedCount
        task.cancel()
        _ = try? await task.value
        for _ in 0..<100 where server.closedCount == before { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertGreaterThan(server.closedCount, before)
        var reached = await http.reachable(base + "/busy")
        XCTAssertTrue(reached)
        server.stop()
        reached = await http.reachable("http://127.0.0.1:1/")
        XCTAssertFalse(reached)
    }
}
