import Foundation
import Combine
import CryptoKit
import AppKit

enum Scenario: String, CaseIterable, Identifiable {
    case easy, roomy, tight, overdraw, critical
    var id: String { rawValue }

    var title: String {
        switch self {
        case .easy: return "计划内"
        case .roomy: return "有余量"
        case .tight: return "超计划"
        case .overdraw: return "透支周额度"
        case .critical: return "告急"
        }
    }
}

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var provider: UsageProvider
    private let recodex: RecodexSource
    private let relaySource: RelaySource
    @Published private(set) var relay: RelayReport?
    @Published private(set) var relayChoices: [RelayChoice] = []
    @Published private(set) var relayChoiceID: String?
    private var relayError: String?
    private var relayBinding: String?
    private var nextRelayFetch = Date.distantPast
    var isRelay: Bool { provider == .cockpit && scenario == nil }
    typealias ClaudeReader = () async throws -> (account: String, reading: UsageReading, at: Date)
    private let readClaude: ClaudeReader
    private var report: RecodexReport?
    var planName: String? { report?.plan }
    var hasReading: Bool { scenario != nil || (isRelay ? relay != nil : lastSync != nil) }
    var singleLimit: Bool { provider == .recodex && scenario == nil && !hasSecondary }
    var sourceTitle: String { scenario != nil ? "演示" : provider == .cockpit ? "中转" : provider.title }
    // Animation time is local to the sweep. Only visible clock boundaries invalidate the face.
    var now: Date
    /// The sole limit, shorter ReCodex window, or first configured Reclaude metric.
    @Published var session: UsageWindow
    /// The second metric: inner ring, second gauge.
    @Published var weekly: UsageWindow
    /// Everything after that: thin named rows.
    @Published var models: [ModelUsage] = []
    @Published var hasSecondary = true
    /// nil = live data; otherwise a canned demo scenario.
    @Published var scenario: Scenario?
    /// False while what's on screen is not a fresh reading (never synced, or too old).
    @Published var fresh = true
    /// Why we're not fresh, in words — the one place the UI needs a sentence.
    @Published var note: String?
    /// Today's slice of the weekly quota. nil = can't tell (no reading from before today).
    @Published var today: DayBudget?

    private struct Held {
        var window: UsageReading.Window
        var at: Date
        var name: String?
    }

    private var timer: Timer?
    private var running = false
    private var nextFileCheck = Date.distantPast
    private var wakeObserver: NSObjectProtocol?
    private var config = MeterConfig.standard
    private var configStamp: Date?
    private var configError: String?
    /// Newest reading per source key ("reclaude:five_hour", "metric:2", …).
    private var readings: [String: Held] = [:]
    private(set) var lastSync: Date?
    private var externalError: String?   // from command / file metrics
    private var reclaudeError: String?   // from reclaude's usage file
    private var recodexError: String?
    private var sourceError: String? { provider == .recodex ? recodexError : reclaudeError ?? externalError }
    /// The reclaude account the held readings belong to; a switch drops them.
    @Published private(set) var account: String?
    private var lastFile: (at: Date, reading: UsageReading)?
    private var lastAttempt = Date.distantPast
    private var nextAttempt = Date.distantPast
    private(set) var refreshTask: Task<Void, Never>?
    private let historyFile: URL?
    private var history: History
    private var historyChanged = false

    static let fiveHours: TimeInterval = 5 * 3600
    static let sevenDays: TimeInterval = 7 * 86400

    private var pollEvery: TimeInterval { max(30, config.refresh ?? 300) }
    private var staleAfter: TimeInterval { max(60, config.staleAfter ?? 1800) }
    private var usesReclaude: Bool { config.metrics.contains { $0.isReclaude } }

    init(scenario: Scenario? = nil, now: Date = Date(), provider: UsageProvider = .reclaude,
         recodex: RecodexSource = RecodexSource(), relaySource: RelaySource = RelaySource(),
         relayChoiceID: String? = UserDefaults.standard.string(forKey: "relayAccountID"), readClaude: ClaudeReader? = nil,
         historyFile: URL? = History.url) {
        self.provider = provider
        self.recodex = recodex
        self.relaySource = relaySource
        self.relayChoiceID = relayChoiceID
        let claude = ReclaudeSource.Reader()
        self.readClaude = readClaude ?? { try await claude.read() }
        self.historyFile = historyFile
        self.history = historyFile.map { History.load(from: $0) } ?? History()
        self.scenario = scenario
        self.now = now
        if let scenario {
            (session, weekly) = UsageStore.mock(scenario, now: now)
            models = UsageStore.mockModels(weekly)
            today = UsageStore.mockToday(scenario)
        } else {
            session = UsageWindow(used: 0, resetsAt: now.addingTimeInterval(Self.fiveHours), length: Self.fiveHours, idle: true)
            weekly = UsageWindow(used: 0, resetsAt: now.addingTimeInterval(Self.sevenDays), length: Self.sevenDays, idle: true)
            fresh = false
            note = "正在同步…"
        }
    }

    func apply(_ s: Scenario?) {
        scenario = s
        now = Date()
        if let s {
            (session, weekly) = UsageStore.mock(s, now: now)
            models = UsageStore.mockModels(weekly)
            today = UsageStore.mockToday(s)
            hasSecondary = true
            fresh = true
            note = nil
        } else {
            compose()
            refresh()
        }
    }

    func start() {
        guard !running else { return }
        running = true
        if scenario == nil { UserDefaults.standard.set(provider.rawValue, forKey: "usageProvider") }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll(afterWake: true) }
        }
        loadConfig()
        nextFileCheck = Date().addingTimeInterval(5)
        if scenario == nil { compose(); refresh() }
        scheduleTick()
    }

    func stop() {
        running = false
        timer?.invalidate()
        timer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Wake for actual deadlines. The next countdown minute may not line up with the
    /// wall clock, especially when a service supplies a reset timestamp with seconds.
    private func scheduleTick() {
        guard running else { return }
        timer?.invalidate()
        let date = Date()
        let seconds = date.timeIntervalSinceReferenceDate
        var delay = 60 - seconds.truncatingRemainder(dividingBy: 60)
        if scenario == nil {
            delay = min(delay, nextFileCheck.timeIntervalSince(date))
            if refreshTask == nil { delay = min(delay, nextAttempt.timeIntervalSince(date)) }
            if fresh, let lastSync { delay = min(delay, staleAfter - date.timeIntervalSince(lastSync)) }
        }
        if !isRelay {
            for window in [session, weekly] where !window.idle {
                let remaining = window.remaining(at: date)
                let remainder = remaining.truncatingRemainder(dividingBy: 60)
                let boundary = remaining <= 60 ? remaining : (remainder == 0 ? 60 : remainder)
                delay = min(delay, remaining == 60 ? 0.1 : boundary)
            }
            for model in models where !model.window.idle {
                delay = min(delay, model.window.remaining(at: date))
            }
        }
        let next = Timer(fire: date.addingTimeInterval(max(0.1, delay)), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        next.tolerance = 0.1
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func poll(afterWake: Bool = false) {
        guard running else { return }
        let date = Date()
        let rolledOver = advanceClock(to: date)
        defer { scheduleTick() }
        guard scenario == nil else { return }
        let checkFiles = afterWake || date >= nextFileCheck || nextFileCheck.timeIntervalSince(date) > 5
        if checkFiles {
            nextFileCheck = date.addingTimeInterval(5)
            if MeterConfig.stamp != configStamp {
                loadConfig()
                compose()
                nextAttempt = .distantPast
            }
        }
        if date >= nextAttempt || afterWake || (rolledOver && date.timeIntervalSince(lastAttempt) >= 30) {
            refresh(forceScan: afterWake)
        } else if checkFiles && provider == .reclaude && usesReclaude && refreshTask == nil {
            refreshTask = Task {
                defer { finishRefresh() }
                await readFile()
            }
        }
    }

    @discardableResult
    func advanceClock(to date: Date) -> Bool {
        let prior = now
        now = date
        let minuteChanged = floor(date.timeIntervalSinceReferenceDate / 60) != floor(prior.timeIntervalSinceReferenceDate / 60)
        let active = isRelay ? [] : [session, weekly].filter { !$0.idle }
        let countdownChanged = active.contains {
            let current = $0.remaining(at: date), previous = $0.remaining(at: prior)
            return (current < 60) != (previous < 60) || ceil(current / 60) != ceil(previous / 60)
        }
        if minuteChanged && !Calendar.current.isDate(prior, inSameDayAs: date) {
            if isRelay {
                if let relay { self.relay = relay.validForDisplay(at: date) }
                nextRelayFetch = .distantPast
                nextAttempt = .distantPast
            }
            if scenario == nil { compose() }
        }
        if !active.isEmpty && (minuteChanged || countdownChanged) { objectWillChange.send() }
        if scenario != nil {
            if session.remaining(at: date) == 0 {
                session = UsageWindow(used: 0, resetsAt: date.addingTimeInterval(Self.fiveHours), length: Self.fiveHours)
            }
            if weekly.remaining(at: date) == 0 {
                weekly = UsageWindow(used: 0, resetsAt: date.addingTimeInterval(Self.sevenDays), length: Self.sevenDays)
                models = Self.mockModels(weekly)
            }
            return false
        }
        let rolled = active.contains { $0.resetsAt <= date }
            || models.contains { !$0.window.idle && $0.window.resetsAt <= date }
        if rolled { compose() } else { judge() }
        return rolled
    }

    // MARK: Config

    private func loadConfig() {
        configStamp = MeterConfig.stamp
        do {
            let next = try MeterConfig.load()
            if next.metrics != config.metrics && provider == .reclaude {
                // Old external inputs were keyed by index. Reordering must not paint
                // a balance from the previous file under a different metric name.
                refreshTask?.cancel()
                refreshTask = nil
                readings.removeAll()
                account = nil
                lastFile = nil
                reclaudeError = nil
                externalError = nil
            }
            config = next
            configError = nil
        } catch {
            let reason = (error as NSError).domain == "ReclaudeGauge.Configuration" ? error.localizedDescription : "配置文件格式有误"
            configError = reason + "，沿用之前的设置"   // keep whatever we had
        }
        Tone.tightGap = (config.tight ?? 10) / 100
        Tone.criticalAt = (config.critical ?? 95) / 100
        Pace.plan = config.plan?.workPlan
    }

    // MARK: Sources

    /// Switch only the gauge. No account, model or provider settings in either client are changed.
    func select(_ newProvider: UsageProvider, defaults: UserDefaults = .standard) {
        defaults.set(newProvider.rawValue, forKey: "usageProvider")
        guard provider != newProvider || scenario != nil else { refresh(); return }
        switchSource(to: newProvider)
    }

    func selectRelay(_ id: String, defaults: UserDefaults = .standard) {
        relayChoiceID = id == RelaySource.automaticID ? nil : id
        defaults.set(relayChoiceID, forKey: "relayAccountID")
        defaults.set(UsageProvider.cockpit.rawValue, forKey: "usageProvider")
        switchSource(to: .cockpit)
    }

    private func switchSource(to newProvider: UsageProvider) {
        refreshTask?.cancel()
        refreshTask = nil
        provider = newProvider
        scenario = nil
        now = Date()
        account = nil
        relay = nil
        relayBinding = nil
        relayError = nil
        report = nil
        lastFile = nil
        readings.removeAll()
        reclaudeError = nil
        recodexError = nil
        externalError = nil
        compose()
        refresh()
    }

    func receiveRelay(_ result: RelayReport) {
        guard isRelay, relayBinding == nil || result.choice.id == relayBinding else { return }
        relayBinding = result.choice.id
        relay = result.validForDisplay(at: now)
        relayError = nil
        account = result.choice.title
        compose()
    }

    private func discardChangedRelay() {
        relay = nil
        relayBinding = nil
        account = nil
        relayError = nil
        compose()
        nextAttempt = .distantPast
    }

    func refresh(forceRelay: Bool = false, forceScan: Bool = false) {
        guard scenario == nil, refreshTask == nil else { return }
        lastAttempt = Date()
        if running { now = lastAttempt }
        if isRelay {
            nextAttempt = lastAttempt.addingTimeInterval(5)
            refreshTask = Task {
                defer { finishRefresh() }
                var resolvedDuringRefresh = false
                let id = relayChoiceID ?? RelaySource.automaticID
                do {
                    let (choices, selected) = await relaySource.inspect(id: id)
                    guard !Task.isCancelled, isRelay else { return }
                    if relayChoices != choices { relayChoices = choices }
                    let resolved = try selected.get()
                    resolvedDuringRefresh = true
                    let changed = relayBinding != resolved.id
                    if changed {
                        relay = nil
                        relayBinding = resolved.id
                        relayError = nil
                        account = resolved.title
                        compose()
                    }
                    guard forceRelay || changed || Date() >= nextRelayFetch else { return }
                    nextRelayFetch = Date().addingTimeInterval(pollEvery)
                    let result = try await relaySource.read(id: id)
                    guard !Task.isCancelled, isRelay else { return }
                    let current = try await relaySource.resolve(id: id)
                    guard !Task.isCancelled, isRelay else { return }
                    guard current.id == result.choice.id, current.id == relayBinding else {
                        discardChangedRelay()
                        return
                    }
                    receiveRelay(result)
                } catch {
                    guard !Task.isCancelled, isRelay else { return }
                    if resolvedDuringRefresh {
                        // A failed request can also race with an account switch. Only
                        // keep a stale balance if the current identity still matches.
                        let current = try? await relaySource.resolve(id: id)
                        guard !Task.isCancelled, isRelay else { return }
                        guard current?.id == relayBinding else { discardChangedRelay(); return }
                    } else if relayBinding != nil {
                        relay = nil
                        relayBinding = nil
                        account = nil
                    }
                    nextRelayFetch = Date().addingTimeInterval(60)
                    let reason = (error as? SourceError)?.message ?? (error as? RelayHTTPError)?.errorDescription ?? "余额接口连接失败，请稍后刷新"
                    if relayError != reason || lastSync != relay?.at {
                        relayError = reason
                        compose()
                    }
                }
            }
            return
        }
        if provider == .recodex {
            nextAttempt = lastAttempt.addingTimeInterval(5)
            refreshTask = Task {
                defer { finishRefresh() }
                do {
                    let result = try await recodex.read(at: now, background: !forceScan)
                    guard !Task.isCancelled, scenario == nil else { return }
                    if result != report || recodexError != nil {
                        receive(result)
                    }
                } catch {
                    guard !Task.isCancelled, scenario == nil else { return }
                    let reason = (error as? SourceError)?.message ?? error.localizedDescription
                    if recodexError != reason {
                        recodexError = reason
                        report = nil
                        compose()
                    }
                }
            }
            return
        }
        nextAttempt = lastAttempt.addingTimeInterval(pollEvery)
        let specs = config.metrics
        refreshTask = Task {
            defer { finishRefresh() }
            await readFile()
            guard !Task.isCancelled, specs.contains(where: { !$0.isReclaude }) else { return }
            var errors: [String] = []
            for (i, m) in specs.enumerated() where !m.isReclaude {
                guard !Task.isCancelled else { return }
                do {
                    let (w, taken) = try await ExternalSource.read(m)
                    guard !Task.isCancelled else { return }
                    readings["metric:\(i)"] = Held(window: w, at: taken, name: nil)
                } catch {
                    errors.append("\(m.name)：\((error as? SourceError)?.message ?? error.localizedDescription)")
                }
            }
            guard !Task.isCancelled, scenario == nil else { return }
            externalError = errors.first
            compose()
        }
    }

    private func finishRefresh() {
        guard !Task.isCancelled else { return }
        refreshTask = nil
        scheduleTick()
    }

    func receive(_ result: RecodexReport) {
        guard provider == .recodex, scenario == nil else { return }
        recodexError = nil
        report = result
        compose()
    }

    /// reclaude fetches usage on its own and keeps it in a file — cheap to check every few seconds.
    private func readFile() async {
        guard scenario == nil, provider == .reclaude, usesReclaude else { return }
        do {
            let (acct, reading, at) = try await readClaude()
            guard !Task.isCancelled, scenario == nil, provider == .reclaude else { return }
            if acct != account {
                // Switched accounts in reclaude: what we held belongs to someone else.
                account = acct
                readings = readings.filter { !$0.key.hasPrefix("reclaude:") }
                lastFile = nil
            }
            let changed = reclaudeError != nil
            reclaudeError = nil
            // A rewritten sample may correct the quota without changing fetched_at_ms.
            if let lastFile, at < lastFile.at || (at == lastFile.at && reading == lastFile.reading) {
                if changed { judge() }
                return
            }
            lastFile = (at, reading)
            hold(reading, at: at)
            compose()
        } catch {
            guard !Task.isCancelled, scenario == nil, provider == .reclaude else { return }
            let why = (error as? SourceError)?.message ?? error.localizedDescription
            if why != reclaudeError {
                reclaudeError = why
                account = nil
                lastFile = nil
                readings = readings.filter { !$0.key.hasPrefix("reclaude:") }
                compose()
            }
        }
    }

    /// Files a reclaude reading under its source keys.
    private func hold(_ r: UsageReading, at: Date) {
        readings = readings.filter { !$0.key.hasPrefix("reclaude:") }
        func put(_ key: String, _ w: UsageReading.Window, name: String? = nil) {
            readings[key] = Held(window: w, at: at, name: name)
        }
        put("reclaude:five_hour", r.session)
        put("reclaude:seven_day", r.weekly)
        for m in r.models {
            put("reclaude:seven_day_" + m.name.lowercased(), m.window, name: m.name)
        }
    }

    /// Turns config + held readings into what the views draw.
    private func compose() {
        guard scenario == nil else { return }
        if isRelay {
            hasSecondary = false
            models = []
            today = nil
            lastSync = relay?.at
            judge()
            return
        }
        if provider == .recodex {
            let limits = report?.active(at: now) ?? []
            lastSync = limits.isEmpty ? nil : report?.at
            var windows: [UsageWindow] = []
            if let report {
                for limit in limits {
                    let key = "recodex:\(limit.minutes)m"
                    windows.append(window(.init(used: limit.used, resetsAt: limit.reset),
                                          length: Double(limit.minutes) * 60,
                                          log: &history.logs[key, default: History.Log()], at: report.at))
                }
            }
            present(windows, names: [])
            return
        }
        var specs = config.metrics
        if config.models ?? false, usesReclaude {
            for key in readings.keys.sorted() where key.hasPrefix("reclaude:seven_day_") {
                guard !specs.contains(where: { $0.source == key }), let held = readings[key],
                      (held.window.resetsAt ?? .distantFuture) > now else { continue }
                specs.append(.init(name: held.name ?? key, window: "7d", source: key))
            }
        }

        var windows: [UsageWindow] = []
        for (i, m) in specs.enumerated() {
            let key = m.isReclaude ? m.source : "metric:\(i)"
            if i == 0 { lastSync = readings[key]?.at }
            guard let held = readings[key] else {
                // Nothing read yet: show an empty window, and leave its history alone.
                windows.append(UsageWindow(used: 0, resetsAt: now.addingTimeInterval(m.length), length: m.length, idle: true))
                continue
            }
            windows.append(window(held.window, length: m.length,
                                  log: &history.logs[m.source + "|" + m.name, default: History.Log()],
                                  at: held.at))
        }
        present(windows, names: specs.map(\.name))
    }

    private func present(_ windows: [UsageWindow], names: [String]) {
        if historyChanged, let historyFile {
            do {
                try history.save(to: historyFile)
                historyChanged = false
            } catch {
                // Keep the in-memory history. Another valid update will retry the write.
            }
        }
        session = windows.first ?? UsageWindow(used: 0, resetsAt: now.addingTimeInterval(Self.sevenDays),
                                               length: Self.sevenDays, idle: true)
        hasSecondary = windows.count > 1
        weekly = hasSecondary ? windows[1]
            : UsageWindow(used: 0, resetsAt: now.addingTimeInterval(Self.sevenDays), length: Self.sevenDays, idle: true)
        if hasSecondary { session.share = Pace.share(session: session, weekly: weekly, now: now) }
        models = zip(names, windows).dropFirst(2).map { ModelUsage(name: $0.0, window: $0.1) }
        let budget = provider == .reclaude && hasSecondary ? Pace.today(weekly, now: now) : nil
        if today != budget { today = budget }
        judge()
    }

    /// Fresh = the headline reading is recent enough to stand behind. Otherwise say why, once, in words.
    private func judge() {
        guard scenario == nil else { return }
        let error = isRelay ? relayError : sourceError
        let changedDay = isRelay && lastSync.map { !Calendar.current.isDate($0, inSameDayAs: now) } == true
        let current = !changedDay && lastSync.map { now.timeIntervalSince($0) < staleAfter } == true && error == nil
        if fresh != current { fresh = current }
        if current && configError == nil {
            if note != nil { note = nil }
            return
        }
        let fallback: String
        if changedDay {
            fallback = "账单日期已变，等待同步"
        } else if isRelay {
            fallback = lastSync == nil ? "正在读取中转余额…" : "余额已过期"
        } else {
            fallback = lastSync != nil ? "用量已过期" : (report != nil ? "窗口已结束，等待新用量" : "等待用量同步")
        }
        let why = configError ?? error ?? fallback
        if note != why { note = why }
    }

    private func window(_ r: UsageReading.Window, length: TimeInterval,
                        log: inout History.Log, at: Date) -> UsageWindow {
        guard let resetsAt = r.resetsAt, resetsAt > now else {
            if provider != .recodex && log.resetsAt != nil {
                log = History.Log()
                historyChanged = true
            }
            return UsageWindow(used: r.resetsAt == nil ? r.used : 0,
                               resetsAt: now.addingTimeInterval(length), length: length, idle: true)
        }
        let identity = provider == .recodex ? report?.provider : account
        let scope = identity.map { Data(SHA256.hash(data: Data($0.utf8))).base64EncodedString() }
        if log.record(used: r.used, resetsAt: resetsAt, at: at, scope: scope) { historyChanged = true }

        var w = UsageWindow(used: r.used, resetsAt: resetsAt, length: length)
        let start = w.startsAt, slots = w.slots
        w.samples = log.samples.map { CGPoint(x: $0.t.timeIntervalSince(start) / length, y: $0.used) }
            .filter { $0.x >= 0 }
        var act = [Double](repeating: 0, count: slots)
        for (a, b) in zip(log.samples, log.samples.dropFirst()) {
            let f = b.t.timeIntervalSince(start) / length
            let i = min(slots - 1, max(0, Int(f * Double(slots))))
            act[i] += max(0, b.used - a.used)
        }
        w.activity = act
        return w
    }

    // MARK: Demo data

    static func mockModels(_ weekly: UsageWindow) -> [ModelUsage] {
        var w = weekly
        w.used = (weekly.used * 0.47 * 100).rounded() / 100
        w.activity = []
        return [ModelUsage(name: "Fable", window: w)]
    }

    static func mock(_ s: Scenario, now: Date) -> (UsageWindow, UsageWindow) {
        func w(_ used: Double, _ inSec: TimeInterval, _ len: TimeInterval) -> UsageWindow {
            let slots = len > 86400 ? 7 : 30
            let e = 1 - inSec / len
            var act = (0..<slots).map { i -> Double in
                let start = Double(i) / Double(slots)
                guard start < e else { return 0 }
                let cover = min(1, (e - start) * Double(slots))
                let x = Double(i) + used * 10
                let burst = pow(abs(sin(x * 1.31)), 3) * (sin(x * 0.37) > -0.3 ? 1 : 0.05)
                return cover * (0.08 + burst)
            }
            let sum = act.reduce(0, +)
            if sum > 0 { act = act.map { $0 / sum * used } }
            return UsageWindow(used: used, resetsAt: now.addingTimeInterval(inSec), length: len, activity: act)
        }
        func shared(_ s: UsageWindow, _ share: Double) -> UsageWindow { var s = s; s.share = share; return s }
        switch s {
        case .easy:
            return (shared(w(0.28, 3 * 3600 + 41 * 60 + 12, fiveHours), 0.55),
                    w(0.38, 4 * 86400 + 6 * 3600, sevenDays))
        case .roomy:
            return (shared(w(0.18, 39 * 60, fiveHours), 0.55),
                    w(0.22, 3 * 86400, sevenDays))
        case .tight:
            return (shared(w(0.71, 2 * 3600 + 8 * 60 + 40, fiveHours), 0.62),
                    w(0.78, 2 * 86400 + 3 * 3600, sevenDays))
        case .overdraw:
            return (shared(w(0.62, 1 * 3600 + 30 * 60, fiveHours), 0.48),
                    w(0.58, 3 * 86400 + 20 * 3600, sevenDays))
        case .critical:
            return (w(0.96, 38 * 60 + 5, fiveHours),
                    w(0.88, 19 * 3600 + 20 * 60, sevenDays))
        }
    }

    static func mockToday(_ s: Scenario) -> DayBudget? {
        switch s {
        case .easy: return DayBudget(used: 0.06, budget: 0.12)
        case .roomy: return DayBudget(used: 0.03, budget: 0.12)
        case .tight: return DayBudget(used: 0.15, budget: 0.12)
        case .overdraw: return DayBudget(used: 0.13, budget: 0.14)
        case .critical: return DayBudget(used: 0.10, budget: 0.08)
        }
    }
}
