import Foundation

/// Vòng lặp theo giờ thật: job theo chu kỳ, nhận ra Mac vừa thức dậy, heartbeat (001 R9).
final class Scheduler {
    typealias Work = () async throws -> Void
    private static let log = Log("monitor.scheduler")
    static let maxBackoff: TimeInterval = 15 * 60

    private final class Job {
        let name: String, interval: TimeInterval, skipOnWake: Bool, work: Work
        var nextRun: Date
        var backoff: TimeInterval = 0
        init(name: String, interval: TimeInterval, skipOnWake: Bool, nextRun: Date, work: @escaping Work) {
            self.name = name; self.interval = interval; self.skipOnWake = skipOnWake; self.nextRun = nextRun; self.work = work
        }
    }

    private let clock: Clock
    private let dataDir: String
    private let wakeAfter: TimeInterval
    /// Gọi khi gặp lỗi xác thực hoặc giới hạn lượt gọi, và gọi với nil khi đã hết lỗi.
    private let onAPIError: (EzvizError?) async -> Void
    private var jobs: [Job] = []
    private var wakeHandlers: [(String, Work)] = []
    private var lastTick: Date?
    private var lastHeartbeat: Date?

    init(clock: Clock, dataDir: String, wakeAfter: TimeInterval, onAPIError: @escaping (EzvizError?) async -> Void) {
        self.clock = clock
        self.dataDir = dataDir
        self.wakeAfter = wakeAfter
        self.onAPIError = onAPIError
    }

    func add(_ name: String, every seconds: TimeInterval, skipOnWake: Bool = false, now: Bool = true, _ work: @escaping Work) {
        let start = now ? clock.now() : clock.now().addingTimeInterval(seconds)
        jobs.append(Job(name: name, interval: seconds, skipOnWake: skipOnWake, nextRun: start, work: work))
    }

    func onWake(_ name: String, _ work: @escaping Work) { wakeHandlers.append((name, work)) }

    func heartbeat() throws {
        let now = clock.now()
        try FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
        try Files.write(dataDir + "/.heartbeat", ShopTime.iso(now) + "\n")
        lastHeartbeat = now
    }

    func tick() async {
        let now = clock.now()
        let woke = lastTick.map { now.timeIntervalSince($0) > wakeAfter } ?? false
        lastTick = now
        if lastHeartbeat.map({ now.timeIntervalSince($0) >= 60 }) ?? true {
            do { try heartbeat() } catch { Self.log.error("Không ghi được heartbeat vào \(dataDir): \(error)") }
        }
        if woke {
            Self.log.info("Mac vừa thức dậy: chạy bắt kịp trước")
            for (name, work) in wakeHandlers {
                do { try await work() } catch { Self.log.error("\(name) lỗi: \(error)") }
            }
            for job in jobs where job.skipOnWake { job.nextRun = now.addingTimeInterval(job.interval) }
        }
        for job in jobs where now >= job.nextRun {
            if Task.isCancelled { return }
            let ok = await run(job)
            job.nextRun = now.addingTimeInterval(ok ? job.interval : max(job.interval, job.backoff))
        }
    }

    private func run(_ job: Job) async -> Bool {
        do {
            try await job.work()
        } catch let error as EzvizError where error.kind == .auth || error.kind == .rateLimit {
            job.backoff = min(Self.maxBackoff, max(job.interval, job.backoff > 0 ? job.backoff * 2 : job.interval * 2))
            Self.log.warning("Job \(job.name) gặp lỗi EZVIZ \(error); giãn chu kỳ tới \(Self.span(job.backoff))")
            await onAPIError(error)
            return false
        } catch {
            if !Task.isCancelled { Self.log.error("Job \(job.name) lỗi (\(type(of: error)): \(error)); sẽ thử lại ở chu kỳ sau") }
            return true
        }
        if job.backoff > 0 {
            job.backoff = 0
            if !jobs.contains(where: { $0.backoff > 0 }) { await onAPIError(nil) }
        }
        return true
    }

    /// "0:02:00" như timedelta của Python.
    static func span(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}
