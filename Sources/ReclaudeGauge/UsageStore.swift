import Foundation
import SwiftUI
import AppKit

/// One rate-limit window (5h session or 7d weekly).
struct UsageWindow {
    var used: Double          // 0...1
    var resetsAt: Date
    var length: TimeInterval  // full window length
    /// Quota spent per slot (10 min for the 5h window, 1 day for the week). Sums to `used`.
    var activity: [Double] = []
    /// Recorded (time fraction, used) points. Empty = derive the trace from `activity` (demo data).
    var samples: [CGPoint] = []
    /// No window is open yet (nothing used since the last reset): the countdown holds at full length.
    var idle = false
    /// How far into this window the week can afford to go (headline window only). nil = unknown or no plan.
    var share: Double?

    func remaining(at now: Date) -> TimeInterval { max(0, resetsAt.timeIntervalSince(now)) }

    /// Fraction of the window's time that has already passed — the "pace" tick.
    func elapsed(at now: Date) -> Double {
        min(1, max(0, 1 - remaining(at: now) / length))
    }

    var startsAt: Date { resetsAt.addingTimeInterval(-length) }

    /// How many cells the track is cut into: one per hour for short windows, one per day for a week,
    /// one per week beyond that.
    var cells: Int {
        if length > 86400 {
            let d = Int((length / 86400).rounded())
            return d <= 10 ? d : max(2, Int((Double(d) / 7).rounded()))
        }
        let h = max(1, Int((length / 3600).rounded()))
        return h <= 12 ? h : 6
    }

    /// Slots the activity record is kept in: 30 for short windows, one per cell otherwise.
    var slots: Int { length > 86400 ? cells : 30 }

    func date(at fraction: Double) -> Date { startsAt.addingTimeInterval(length * fraction) }

    /// Where in the window the quota runs dry if the current pace holds. nil = it lasts until reset.
    func dryPoint(at now: Date) -> Double? {
        let e = elapsed(at: now)
        guard tone(at: now) != .calm, used > e else { return nil }
        return min(1, e / used)
    }

    /// Cumulative usage over the window so far, as (time fraction, used fraction) points.
    func trace(at now: Date) -> [CGPoint] {
        let e = elapsed(at: now), n = Double(activity.count)
        if !samples.isEmpty {
            return samples.filter { Double($0.x) < e } + [CGPoint(x: e, y: used)]
        }
        var pts = [CGPoint.zero]
        var acc = 0.0
        for (i, a) in activity.enumerated() {
            let end = Double(i + 1) / n
            if end >= e { break }
            acc = min(used, acc + a)
            pts.append(CGPoint(x: end, y: acc))
        }
        pts.append(CGPoint(x: e, y: used))
        return pts
    }

    /// Usage at any point of the window: recorded before now, projected at the current pace after.
    func value(at f: Double, now: Date) -> Double {
        let e = elapsed(at: now)
        if f >= e { return e > 0.001 ? min(1, used + (f - e) * used / e) : used }
        let pts = trace(at: now)
        guard let j = pts.firstIndex(where: { Double($0.x) >= f }) else { return used }
        guard j > 0 else { return Double(pts[0].y) }
        let a = pts[j - 1], b = pts[j]
        let t = b.x > a.x ? (CGFloat(f) - a.x) / (b.x - a.x) : 0
        return Double(a.y + (b.y - a.y) * t)
    }

    /// How far through its plan the window is — the ▼ bug. Windows longer than a day follow the
    /// work plan when there is one; shorter ones, and weeks without a plan, follow the clock.
    func planned(at now: Date) -> Double {
        guard length > 86400, Pace.plan != nil else { return elapsed(at: now) }
        let total = Pace.work(startsAt, resetsAt)
        guard total > 0 else { return elapsed(at: now) }
        return min(1, max(0, Pace.work(startsAt, min(now, resetsAt)) / total))
    }

    /// What should be used by now: the plan, or the week's share of this window if that's tighter.
    func target(at now: Date) -> Double { min(planned(at: now), share ?? 1) }

    /// Points ahead of (+) or behind (−) the plan.
    func deviation(at now: Date) -> Double { idle ? 0 : used - target(at: now) }

    /// Used at an earlier moment, from the recorded trace. 0 before the window opened; nil when nothing
    /// was recorded that far back (the app wasn't running), so callers don't guess.
    func used(at d: Date, now: Date) -> Double? {
        let f = d.timeIntervalSince(startsAt) / length
        if f <= 0 { return 0 }
        if f >= elapsed(at: now) { return used }
        if !samples.isEmpty {
            return samples.last(where: { Double($0.x) <= f }).map { Double($0.y) }
        }
        return activity.isEmpty ? nil : value(at: f, now: now)
    }

    /// When it runs out at the recent pace (the last 45 minutes of readings, else the window's average).
    /// nil = it lasts until reset.
    func dryDate(at now: Date) -> Date? {
        guard !idle else { return nil }
        guard used < 1 else { return now }
        let recent = samples.map { (t: startsAt.addingTimeInterval(Double($0.x) * length), used: Double($0.y)) }
        var rate: Double
        if let first = recent.first(where: { now.timeIntervalSince($0.t) <= 45 * 60 }),
           now.timeIntervalSince(first.t) >= 10 * 60 {
            rate = (used - first.used) / now.timeIntervalSince(first.t)
        } else {
            let spent = min(now, resetsAt).timeIntervalSince(startsAt)
            guard spent > 60 else { return nil }
            rate = used / spent
        }
        guard rate > 0 else { return nil }
        let d = now.addingTimeInterval((1 - used) / rate)
        return d < resetsAt ? d : nil
    }

    func tone(at now: Date) -> Tone {
        if used >= Tone.criticalAt { return .critical }
        if deviation(at: now) > Tone.tightGap { return .tight }
        return .calm
    }

    /// Colour follows the used percentage: green when empty, through yellow and orange, red when full.
    /// Pace is shown by the deviation badge and projection details, so it does not recolour low usage.
    func color(at now: Date) -> Color {
        Tone.heat(min(max(used, 0), 1))
    }
}

enum Tone: Equatable {
    case calm, tight, critical

    /// Thresholds, overridable from config.json.
    nonisolated(unsafe) static var tightGap = 0.10
    nonisolated(unsafe) static var criticalAt = 0.95

    private static let stops: [(at: Double, rgb: (Double, Double, Double))] = [
        (0.00, (0.22, 0.80, 0.46)),
        (0.50, (0.93, 0.80, 0.24)),
        (0.80, (0.98, 0.60, 0.20)),
        (0.95, (0.96, 0.30, 0.30)),
        (1.00, (0.96, 0.30, 0.30)),
    ]

    static func heat(_ v: Double) -> Color {
        let hi = stops.firstIndex { $0.at >= v } ?? stops.count - 1
        guard hi > 0 else { let c = stops[0].rgb; return Color(red: c.0, green: c.1, blue: c.2) }
        let a = stops[hi - 1], b = stops[hi]
        let t = (v - a.at) / (b.at - a.at)
        return Color(red: a.rgb.0 + (b.rgb.0 - a.rgb.0) * t,
                     green: a.rgb.1 + (b.rgb.1 - a.rgb.1) * t,
                     blue: a.rgb.2 + (b.rgb.2 - a.rgb.2) * t)
    }

    var color: Color {
        switch self {
        case .calm:     return Color(red: 0.24, green: 0.78, blue: 0.66)
        case .tight:    return Color(red: 0.98, green: 0.66, blue: 0.20)
        case .critical: return Color(red: 0.96, green: 0.36, blue: 0.36)
        }
    }
}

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
    typealias ClaudeReader = () throws -> (account: String, reading: UsageReading, at: Date)
    private let readClaude: ClaudeReader
    private var report: RecodexReport?
    var planName: String? { report?.plan }
    var hasReading: Bool { scenario != nil || lastSync != nil }
    var singleLimit: Bool { provider == .recodex && scenario == nil && !hasSecondary }
    var sourceTitle: String { scenario == nil ? provider.title : "演示" }
    @Published var now = Date()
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
    private var fileStamp = Date.distantPast
    private var lastAttempt = Date.distantPast
    private var nextAttempt = Date.distantPast
    private(set) var refreshTask: Task<Void, Never>?
    private let historyFile: URL?
    private var history: History

    static let fiveHours: TimeInterval = 5 * 3600
    static let sevenDays: TimeInterval = 7 * 86400

    private var pollEvery: TimeInterval { max(30, config.refresh ?? 300) }
    private var staleAfter: TimeInterval { max(60, config.staleAfter ?? 1800) }
    private var usesReclaude: Bool { config.metrics.contains { $0.isReclaude } }

    init(scenario: Scenario? = nil, now: Date = Date(), provider: UsageProvider = .reclaude,
         recodex: RecodexSource = RecodexSource(), readClaude: @escaping ClaudeReader = ReclaudeSource.read,
         historyFile: URL? = History.url) {
        self.provider = provider
        self.recodex = recodex
        self.readClaude = readClaude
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
        if scenario == nil { UserDefaults.standard.set(provider.rawValue, forKey: "usageProvider") }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        loadConfig()
        if scenario == nil { compose(); refresh() }
    }

    private func tick() {
        now = Date()
        if scenario != nil {
            // Demo: a window that ran out restarts empty.
            if session.remaining(at: now) <= 0 {
                session = UsageWindow(used: 0, resetsAt: now.addingTimeInterval(Self.fiveHours), length: Self.fiveHours)
            }
            if weekly.remaining(at: now) <= 0 {
                weekly = UsageWindow(used: 0, resetsAt: now.addingTimeInterval(Self.sevenDays), length: Self.sevenDays)
            }
            return
        }
        if session.idle { session.resetsAt = now.addingTimeInterval(session.length) }
        if weekly.idle { weekly.resetsAt = now.addingTimeInterval(weekly.length) }

        if Int(now.timeIntervalSince1970) % 5 == 0 {
            if MeterConfig.stamp != configStamp { loadConfig(); compose(); refresh() }
            if provider == .reclaude { readFile() }
        }
        judge()
        let rolledOver = (!session.idle && session.remaining(at: now) <= 0) || (!weekly.idle && weekly.remaining(at: now) <= 0)
        if rolledOver { compose() }
        if now >= nextAttempt || (rolledOver && now.timeIntervalSince(lastAttempt) >= 30) { refresh() }
    }

    // MARK: Config

    private func loadConfig() {
        configStamp = MeterConfig.stamp
        do {
            config = try MeterConfig.load()
            configError = nil
        } catch {
            configError = "配置文件有误，沿用之前的设置"   // keep whatever we had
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
        refreshTask?.cancel()
        refreshTask = nil
        provider = newProvider
        scenario = nil
        now = Date()
        account = nil
        report = nil
        fileStamp = .distantPast
        readings.removeAll()
        reclaudeError = nil
        recodexError = nil
        externalError = nil
        compose()
        refresh()
    }

    func refresh() {
        guard scenario == nil, refreshTask == nil else { return }
        lastAttempt = Date()
        if provider == .recodex {
            nextAttempt = lastAttempt.addingTimeInterval(5)
            refreshTask = Task {
                defer { if !Task.isCancelled { refreshTask = nil } }
                do {
                    let result = try await recodex.read()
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
        readFile()
        let specs = config.metrics
        refreshTask = Task {
            defer { if !Task.isCancelled { refreshTask = nil } }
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

    func receive(_ result: RecodexReport) {
        guard provider == .recodex, scenario == nil else { return }
        recodexError = nil
        report = result
        compose()
    }

    /// reclaude fetches usage on its own and keeps it in a file — cheap to check every few seconds.
    private func readFile() {
        guard scenario == nil, provider == .reclaude, usesReclaude else { return }
        do {
            let (acct, reading, at) = try readClaude()
            if acct != account {
                // Switched accounts in reclaude: what we held belongs to someone else.
                account = acct
                readings = readings.filter { !$0.key.hasPrefix("reclaude:") }
                fileStamp = .distantPast
            }
            let changed = reclaudeError != nil
            reclaudeError = nil
            guard at > fileStamp else { if changed { judge() }; return }
            fileStamp = at
            hold(reading, at: at)
            compose()
        } catch {
            let why = (error as? SourceError)?.message ?? error.localizedDescription
            if why != reclaudeError {
                reclaudeError = why
                account = nil
                fileStamp = .distantPast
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
                      (held.window.resetsAt ?? .distantFuture) > Date() else { continue }
                specs.append(.init(name: held.name ?? key, window: "7d", source: key))
            }
        }

        var windows: [UsageWindow] = []
        for (i, m) in specs.enumerated() {
            let key = m.isReclaude ? m.source : "metric:\(i)"
            if i == 0 { lastSync = readings[key]?.at }
            guard let held = readings[key] else {
                // Nothing read yet: show an empty window, and leave its history alone.
                windows.append(UsageWindow(used: 0, resetsAt: Date().addingTimeInterval(m.length), length: m.length, idle: true))
                continue
            }
            windows.append(window(held.window, length: m.length,
                                  log: &history.logs[m.source + "|" + m.name, default: History.Log()],
                                  at: held.at))
        }
        present(windows, names: specs.map(\.name))
    }

    private func present(_ windows: [UsageWindow], names: [String]) {
        if let historyFile, !windows.isEmpty { history.save(to: historyFile) }
        session = windows.first ?? UsageWindow(used: 0, resetsAt: now.addingTimeInterval(Self.sevenDays),
                                               length: Self.sevenDays, idle: true)
        hasSecondary = windows.count > 1
        weekly = hasSecondary ? windows[1]
            : UsageWindow(used: 0, resetsAt: now.addingTimeInterval(Self.sevenDays), length: Self.sevenDays, idle: true)
        if hasSecondary { session.share = Pace.share(session: session, weekly: weekly, now: now) }
        models = zip(names, windows).dropFirst(2).map { ModelUsage(name: $0.0, window: $0.1) }
        judge()
    }

    /// Fresh = the headline reading is recent enough to stand behind. Otherwise say why, once, in words.
    private func judge() {
        guard scenario == nil else { return }
        // Only the Reclaude layout has an optional, locally calculated daily budget.
        let t = provider == .reclaude && hasSecondary ? Pace.today(weekly, now: now) : nil
        if t != today { today = t }
        let ok = lastSync.map { now.timeIntervalSince($0) < staleAfter } ?? false
        fresh = ok
        if ok && configError == nil { note = nil; return }
        let fallback = lastSync != nil ? "用量已过期" : (report != nil ? "窗口已结束，等待新用量" : "等待用量同步")
        let why = configError ?? sourceError ?? fallback
        note = (ok ? nil : lastSync).map { "\(why) · 上次同步 \(Fmt.dayClock($0, now: now))" } ?? why
    }

    static func toMinute(_ d: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / 60).rounded() * 60)
    }

    private func window(_ r: UsageReading.Window, length: TimeInterval,
                        log: inout History.Log, at: Date) -> UsageWindow {
        // The service reports resets a hair before the minute (20:39:59.7): round so it reads 20:40.
        let reset = provider == .recodex ? r.resetsAt : r.resetsAt.map(Self.toMinute)
        guard let resetsAt = reset, resetsAt > now else {
            if provider != .recodex { log = History.Log() }
            return UsageWindow(used: r.resetsAt == nil ? r.used : 0,
                               resetsAt: now.addingTimeInterval(length), length: length, idle: true)
        }
        log.record(used: r.used, resetsAt: resetsAt, at: at)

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
            return (w(0.94, 38 * 60 + 5, fiveHours),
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

struct ModelUsage: Identifiable {
    var name: String
    var window: UsageWindow
    var id: String { name }
}

/// What we've seen of each open window, kept on disk so the burn chart survives a relaunch.
/// The API only reports the current value, so this is the only source of "when was it spent".
struct History: Codable {
    struct Sample: Codable { var t: Date; var used: Double }

    struct Log: Codable {
        var resetsAt: Date?
        var samples: [Sample] = []

        mutating func record(used: Double, resetsAt new: Date, at: Date) {
            if let old = resetsAt, abs(new.timeIntervalSince(old)) > 90 { samples = [] }   // a new window opened
            resetsAt = new
            if let last = samples.last {
                if at <= last.t { return }
                if abs(last.used - used) < 0.0005, at.timeIntervalSince(last.t) < 300 { return }
            }
            samples.append(Sample(t: at, used: used))
        }
    }

    /// One log per metric.
    var logs: [String: Log] = [:]

    static var url: URL {
        AppPaths.dir.appendingPathComponent("history.json")
    }

    static func load(from url: URL) -> History {
        guard let data = try? Data(contentsOf: url),
              let h = try? JSONDecoder().decode(History.self, from: data) else { return History() }
        return h
    }

    func save(to url: URL) {
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: url, options: .atomic) }
    }
}
