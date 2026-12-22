import SwiftUI
import AppKit

// MARK: - Formatting (always in the system time zone)

enum Fmt {
    /// 2h08 / 38m — a duration that can't be read as a clock time
    static func left(_ t: TimeInterval) -> String {
        let m = Int(t.rounded(.up)) / 60
        return m >= 60 ? String(format: "%dh%02d", m / 60, m % 60) : "\(m)m"
    }

    /// 3d 5h / 19h 20m
    static func span(_ t: TimeInterval) -> String {
        let m = Int(t) / 60
        let d = m / 1440, h = (m / 60) % 24, mm = m % 60
        return d > 0 ? "\(d)d \(h)h" : "\(h)h \(mm)m"
    }

    private static func roundedPercent(_ v: Double) -> Int { Int((v * 100).rounded()) }
    static func pct(_ v: Double) -> String { "\(roundedPercent(v))%" }
    static func remainingPct(used: Double) -> String { "\(100 - roundedPercent(used))%" }

    /// 5H / 7D — names a window by its length, so it works for any metric in the config.
    static func tag(_ w: UsageWindow) -> String {
        if w.length.truncatingRemainder(dividingBy: 3600) != 0 { return "\(Int(w.length / 60))M" }
        let h = max(1, Int((w.length / 3600).rounded()))
        return h >= 24 && h % 24 == 0 ? "\(h / 24)D" : "\(h)H"
    }

    static func countdown(_ w: UsageWindow, now: Date) -> String {
        guard !w.idle else { return "待同步" }
        let t = w.remaining(at: now)
        return t >= 86400 ? span(t) : left(t)
    }

    private static let clockF: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let weekdayF: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "EEE"
        return f
    }()

    /// 16:30
    static func clock(_ d: Date) -> String { clockF.string(from: d) }

    /// 今天 16:30 / 明天 09:00 / 周四 09:00
    static func dayClock(_ d: Date, now: Date) -> String {
        let cal = Calendar.current
        let day: String
        if cal.isDate(d, inSameDayAs: now) { day = "今天" }
        else if let t = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: t) { day = "明天" }
        else if d.timeIntervalSince(now) > 6 * 86400 {
            let c = cal.dateComponents([.month, .day], from: d)   // a weekday alone would be ambiguous
            day = "\(c.month ?? 0)-\(c.day ?? 0)"
        }
        else { day = weekdayF.string(from: d) }
        return "\(day) \(clock(d))"
    }
}

// MARK: - Cells
//
// The track *is* the window: left edge = it opened, right edge = it resets, one cell per hour (or day).
// Fill = quota used. Needle = now. Hatched tail = the stretch you'd spend locked out at this pace.

struct Cells: Shape {
    var count: Int
    var gap: CGFloat = 2
    var radius: CGFloat = 2.5

    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = (r.width - gap * CGFloat(count - 1)) / CGFloat(count)
        for i in 0..<count {
            let cell = CGRect(x: r.minX + CGFloat(i) * (w + gap), y: r.minY, width: w, height: r.height)
            p.addRoundedRect(in: cell, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        }
        return p
    }
}

// MARK: - Ring pieces (angles in turns: 0 = 12 o'clock, clockwise)

/// Activity spokes for the dial: one per slot, growing inward from the arc, longer = more spent then.
struct Spokes: Shape {
    var turns: [Double]
    var lengths: [CGFloat]
    var inset: CGFloat

    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), r0 = min(r.width, r.height) / 2 - inset
        for (t, len) in zip(turns, lengths) where len > 0 {
            let a = t * 2 * .pi - .pi / 2
            p.move(to: CGPoint(x: c.x + cos(a) * r0, y: c.y + sin(a) * r0))
            p.addLine(to: CGPoint(x: c.x + cos(a) * (r0 - len), y: c.y + sin(a) * (r0 - len)))
        }
        return p
    }
}

/// Outlined badge (5H / 7D / FABLE): reads as a label, never as a number.
struct WindowBadge: View {
    let text: String
    var size: CGFloat = 8
    var color: Color = .secondary

    init(text: String, size: CGFloat = 8, color: Color = .secondary) {
        self.text = text
        self.size = size
        self.color = color
    }

    init(window: UsageWindow, size: CGFloat = 8, color: Color = .secondary) {
        self.init(text: Fmt.tag(window), size: size, color: color)
    }

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .heavy, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, size * 0.35)
            .padding(.vertical, size * 0.08)
            .overlay(RoundedRectangle(cornerRadius: size * 0.3).strokeBorder(color, lineWidth: 1))
    }
}

struct RingNeedle: View {
    var turn: Double
    var length: CGFloat
    var width: CGFloat = 2.5

    var body: some View {
        GeometryReader { g in
            let r = min(g.size.width, g.size.height) / 2
            let a = Angle.degrees(turn * 360 - 90)
            Capsule()
                .frame(width: width, height: length)
                .rotationEffect(a + .degrees(90))
                .position(x: g.size.width / 2 + cos(a.radians) * r,
                          y: g.size.height / 2 + sin(a.radians) * r)
        }
    }
}

// MARK: - Surfaces

private struct SnapshotModeKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// ImageRenderer can't draw NSVisualEffectView; swap in a solid fill when snapshotting.
    var snapshotMode: Bool {
        get { self[SnapshotModeKey.self] }
        set { self[SnapshotModeKey.self] = newValue }
    }
}

/// Hover that works even when our app is not active (SwiftUI's onHover may not).
struct HoverArea: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let v = TrackingView()
        v.onChange = onChange
        return v
    }
    func updateNSView(_ nsView: TrackingView, context: Context) { nsView.onChange = onChange }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds,
                                           options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self))
        }
        override func mouseEntered(with event: NSEvent) { onChange?(true) }
        override func mouseExited(with event: NSEvent) { onChange?(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil } // let drags reach the window
    }
}

extension View {
    /// Not a fresh reading: drain the colour from the usage. Countdown and reset clock stay crisp —
    /// a reset time doesn't go out of date.
    /// The filter only exists while stale: a filter renders the whole view offscreen, and scaled
    /// that way text goes soft.
    @ViewBuilder func stale(_ on: Bool) -> some View {
        if on { saturation(0) } else { self }
    }
}

extension Font {
    static func num(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
