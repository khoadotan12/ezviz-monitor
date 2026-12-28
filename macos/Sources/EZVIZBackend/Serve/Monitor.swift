import Foundation

/// Nối các thành phần giám sát và đăng ký lịch chạy (bản Python: app.py).
final class Monitor {
    let c: Context
    let scheduler: Scheduler
    let snapshots: Snapshots
    let alarms: Alarms
    let health: Health
    let closed: ClosedDays
    let cleanup: Cleanup
    let daily: DailyJob
    private let grouper: AbnormalGrouper
    private let closedMedia: ClosedMedia

    struct Options {
        var clock = Clock()
        var http: HTTPTransport = SystemHTTP()
        var mac: (String, String) -> Void = MacNotifier.show
        var playback = PlaybackLink()
        var freeGB: (() -> Double?)?
    }

    init(paths: Paths, options: Options = Options()) throws {
        let secrets = try Secrets.load(project: paths.project)
        let config = try Config.load(project: paths.project)
        let clock = options.clock
        let state = try StateStore(path: paths.stateDB, today: clock.today)
        let closed = ClosedDays(state: state, clock: clock)
        let telegram = config.notifyTelegram && !secrets.telegramToken.isEmpty && !secrets.telegramChat.isEmpty
            ? Telegram(token: secrets.telegramToken, chat: secrets.telegramChat, http: options.http) : nil
        let dispatcher = Dispatcher(clock: clock, state: state, dataDir: config.dataDir, mac: config.notifyMacOS ? options.mac : nil,
                                    telegram: telegram)
        c = Context(config: config, clock: clock, state: state, events: try EventsLog(path: config.dataDir + "/events.jsonl"),
                    media: MediaStore(dataDir: config.dataDir, http: options.http), modes: Modes(config: config, isClosed: closed.isClosed),
                    client: EzvizClient(secrets: secrets, http: options.http, store: state, nowMS: { clock.ms }),
                    dispatcher: dispatcher, freeGB: options.freeGB ?? DataFolder(config.dataDir).exactFreeGB)
        self.closed = closed
        grouper = AbnormalGrouper(dispatcher, clock: clock, seconds: config.notifyGroupSeconds)
        snapshots = Snapshots(c)
        alarms = Alarms(c, grouper: grouper)
        health = Health(c)
        cleanup = Cleanup(c, busy: options.playback.busyFolder)
        let daily = DailyJob(c)
        self.daily = daily
        closedMedia = ClosedMedia(c, playback: options.playback, cleared: { try daily.closedChanged([$0]) })
        let alert = APIAlert(dispatcher)
        scheduler = Scheduler(clock: clock, dataDir: config.dataDir, wakeAfter: Double(2 * config.schedule.alarmPollSeconds),
                              onAPIError: alert.report)
    }

    func registerJobs() throws {
        let s = scheduler, schedule = c.config.schedule
        s.add("flush_outbox", every: 30) { [c] in try await c.dispatcher.flushOutbox() }
        // Bắt kịp chạy trước vòng lặp, nên lượt hỏi đầu tiên chờ một chu kỳ.
        s.add("poll_alarms", every: Double(schedule.alarmPollSeconds), skipOnWake: true, now: false, alarms.poll)
        s.add("check_online", every: Double(schedule.statusPollSeconds), health.checkOnline)
        s.add("flush_groups", every: 5, grouper.flush)
        s.add("retry_images", every: 600, now: false, alarms.retryImages)
        s.add("snapshots", every: Snapshots.tickSeconds, snapshots.tick)
        s.add("check_sd", every: Double(schedule.sdCheckHours) * 3600, health.checkSD)
        s.add("check_disk", every: 600, health.checkDisk)
        try daily.recover()
        s.add("daily_job", every: 60, now: false, daily.tick)
        s.onWake("catchup") { [alarms] in try await alarms.catchUp() }
        s.add("closed_media", every: ClosedMedia.everySeconds, closedMedia.tick)
        // Mỗi ngày hỏi một lần; chạy mỗi giờ chỉ để biết đã sang ngày mới chưa.
        s.add("media_cleanup", every: 3600, cleanup.check)
        s.onWake("media_cleanup", cleanup.check)
    }

    func writeReadme() throws { try ChatGPTReadme.write(c.config, closedDays: closed.forReadme()) }
}
