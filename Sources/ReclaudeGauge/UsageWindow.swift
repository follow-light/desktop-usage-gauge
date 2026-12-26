import SwiftUI

/// One rate-limit window (5h session or 7d weekly).
struct UsageWindow: Equatable {
    var used: Double          // 0...1
    var resetsAt: Date
    var length: TimeInterval  // full window length
    /// Known usage deltas per slot. Unobserved time stays empty.
    var activity: [Double] = []
    /// Recorded (time fraction, used) points, in chronological order.
    var samples: [CGPoint] = []
    /// There is no confirmed reset time. The percentage may still be meaningful.
    var idle = false
    /// How far into this window the week can afford to go (headline window only). nil = unknown or no plan.
    var share: Double?

    func remaining(at now: Date) -> TimeInterval { idle ? length : max(0, resetsAt.timeIntervalSince(now)) }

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
            return d <= 10 ? d : min(14, max(2, Int((Double(d) / 7).rounded())))
        }
        let h = max(1, Int((length / 3600).rounded()))
        return h <= 12 ? h : 6
    }

    /// Slots the activity record is kept in: 30 for short windows, one per cell otherwise.
    var slots: Int { length > 86400 ? cells : 30 }

    /// Where in the window the quota runs dry if the current pace holds. nil = it lasts until reset.
    func dryPoint(at now: Date) -> Double? {
        // The shaded interval and the projected clock use the same sample range.
        guard used < 1, tone(at: now) != .calm, let date = dryDate(at: now) else { return nil }
        return min(1, max(0, date.timeIntervalSince(startsAt) / length))
    }

    /// How far through its plan the window is — the ▼ bug. Windows longer than a day follow the
    /// work plan when there is one; shorter ones, and weeks without a plan, follow the clock.
    func planned(at now: Date) -> Double {
        guard !idle, length > 86400, Pace.plan != nil else { return elapsed(at: now) }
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
        // Empty activity buckets are not evidence of zero spend before the first sample.
        return samples.last(where: { Double($0.x) <= f }).map { Double($0.y) }
    }

    /// When it runs out at the recent pace (the last 45 minutes of readings, else the window's average).
    /// nil = it lasts until reset.
    func dryDate(at now: Date) -> Date? {
        guard !idle else { return nil }
        guard used < 1 else { return now }
        let start = startsAt
        let since = (now.timeIntervalSince(start) - 45 * 60) / length
        let rate: Double
        if let first = samples.first(where: { $0.x >= since }),
           now.timeIntervalSince(start) - first.x * length >= 10 * 60 {
            rate = (used - first.y) / (now.timeIntervalSince(start) - first.x * length)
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
    var color: Color {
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
}

struct ModelUsage: Identifiable, Equatable {
    var name: String
    var window: UsageWindow
    var id: String { name }
}
