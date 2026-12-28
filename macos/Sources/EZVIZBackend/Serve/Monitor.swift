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
    let auto: AutoPlayback
    private let grouper: AbnormalGrouper
    private let closedMedia: ClosedMedia

    struct Options {
        var clock = Clock()
        var http: HTTPTransport = SystemHTTP()
        var mac: (String, String) -> Void = MacNotifier.show
        var playback = PlaybackLink()
        /// Thay bộ tải video và bộ cắt clip thật trong test.
        var playbackRunner: AutoPlayback.Runner?
        var clips: ClipSource?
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
        let slots = StreamSlots(folder: paths.stateDir + "/playback-slots"), client = c.client
        let auto = AutoPlayback(c, runner: options.playbackRunner ?? AutoPlayback.sdCard(client: client, slots: slots, minFreeGB: config.minFreeGB),
                                changed: options.playback.changed)
        self.auto = auto
        var link = options.playback
        link.isDownloading = { options.playback.isDownloading($0) || auto.isDownloading($0) }
        link.busyFolder = { options.playback.busyFolder($0) || auto.isBusy(folder: $0) }
        cleanup = Cleanup(c, busy: link.busyFolder)
        let daily = DailyJob(c, clips: options.clips ?? .sdCard(client: client, slots: slots, settings: config.clips))
        self.daily = daily
        closedMedia = ClosedMedia(c, playback: link, cleared: { try daily.closedChanged([$0]) })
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
        try auto.start()
        s.add("auto_playback", every: AutoPlayback.everySeconds, auto.tick)
        s.onWake("auto_playback", auto.onWake)
        s.add("closed_media", every: ClosedMedia.everySeconds, closedMedia.tick)
        // Mỗi ngày hỏi một lần; chạy mỗi giờ chỉ để biết đã sang ngày mới chưa.
        s.add("media_cleanup", every: 3600, cleanup.check)
        s.onWake("media_cleanup", cleanup.check)
    }

    /// Dừng tải video và cắt clip, giữ phần đã xong.
    func stop() async {
        await auto.stop()
        await daily.stop()
    }

    func writeReadme() throws { try ChatGPTReadme.write(c.config, closedDays: closed.forReadme()) }
}
