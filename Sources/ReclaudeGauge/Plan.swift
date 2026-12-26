import Foundation

/// When the user actually works. With a plan, a week's pace only moves during these hours: a normal
/// Tuesday afternoon isn't flagged as running ahead, and nights and weekends don't look roomy.
struct WorkPlan: Equatable {
    /// 1 = Monday … 7 = Sunday.
    var days: Set<Int>
    /// Hours the work day starts and ends; `to` ≤ `from` runs past midnight.
    var from: Int
    var to: Int

    /// days: "1-5", "1,3,5", "1-3,6"; hours: "10-19".
    init?(days: String, hours: String) {
        var set = Set<Int>()
        for part in days.split(separator: ",", omittingEmptySubsequences: false) {
            let fields = part.split(separator: "-", omittingEmptySubsequences: false)
            let ends = fields.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard let a = ends.first, let b = ends.last, ends.count == fields.count, ends.count <= 2,
                  (1...7).contains(a), (1...7).contains(b), a <= b else { return nil }
            set.formUnion(a...b)
        }
        let fields = hours.split(separator: "-", omittingEmptySubsequences: false)
        let h = fields.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard !set.isEmpty, fields.count == 2, h.count == 2, (0...23).contains(h[0]), (0...24).contains(h[1]), h[0] != h[1] else { return nil }
        self.days = set
        self.from = h[0]
        self.to = h[1]
    }

    private var shift: TimeInterval {
        TimeInterval((to > from ? to - from : 24 - from + to) * 3600)
    }

    /// Seconds of working time between `a` and `b`.
    func work(from a: Date, to b: Date) -> TimeInterval {
        guard b > a else { return 0 }
        let cal = Calendar.current
        // Start a day early so a shift that runs past midnight is counted.
        guard var day = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: a)) else { return 0 }
        var total: TimeInterval = 0
        while day < b {
            let weekday = (cal.component(.weekday, from: day) + 5) % 7 + 1   // Calendar: 1 = Sunday
            if days.contains(weekday), let start = cal.date(bySettingHour: from, minute: 0, second: 0, of: day) {
                let end = start.addingTimeInterval(shift)
                total += max(0, min(end, b).timeIntervalSince(max(start, a)))
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return total
    }
}

enum Pace {
    /// From config.json; nil = every hour of the day counts the same.
    nonisolated(unsafe) static var plan: WorkPlan?
    /// Within this many points of the plan reads as on plan (✓).
    static let onPlan = 0.03

    /// Working seconds between two moments: by the plan, or all of them when there is none.
    static func work(_ a: Date, _ b: Date) -> TimeInterval {
        plan?.work(from: a, to: b) ?? max(0, b.timeIntervalSince(a))
    }

    /// Today's slice of the week: what today may spend and what it has, both as fractions of the week.
    /// nil when there's no reading from before today to measure from, or today is a day off with nothing spent.
    static func today(_ w: UsageWindow, now: Date) -> DayBudget? {
        guard !w.idle, w.length > 86400 else { return nil }
        let cal = Calendar.current
        let midnight = cal.startOfDay(for: now)
        guard let tomorrow = cal.date(byAdding: .day, value: 1, to: midnight) else { return nil }
        let start = max(midnight, w.startsAt), end = min(tomorrow, w.resetsAt)
        guard let base = w.used(at: start, now: now) else { return nil }
        let left = work(start, w.resetsAt)
        guard left > 0 else { return nil }
        let spent = max(0, w.used - base)
        let todays = work(start, end)
        if todays == 0 && spent < 0.005 { return nil }
        return DayBudget(used: spent, budget: (1 - base) * todays / left)
    }

    /// How far into the headline window the week can afford to go, as a fraction of that window.
    /// Weekly left ÷ working windows left, converted to the window's own scale by how much of the
    /// week this window has cost per point so far. Needs a plan: without one, every hour of the
    /// week would count as a window and the share would be meaninglessly small.
    static func share(session s: UsageWindow, weekly w: UsageWindow, now: Date) -> Double? {
        guard plan != nil, !s.idle, !w.idle, s.used >= 0.03, w.length > s.length,
              let base = w.used(at: s.startsAt, now: now) else { return nil }
        let cost = w.used - base
        guard cost > 0.003 else { return nil }
        let windows = work(s.startsAt, w.resetsAt) / s.length
        guard windows > 0 else { return nil }
        let budget = (1 - base) / max(1, windows)
        let f = s.used * budget / cost
        return f < 1 ? f : nil
    }
}

/// Today's slice of the weekly quota, as fractions of the week.
struct DayBudget: Equatable {
    var used: Double
    var budget: Double
}
