import SwiftUI

// MARK: - C · Tech instrument
//
// A 270° instrument dial, read like a car's digital cluster:
//   LED blocks       = quota used (one block ≈ 2.5%)
//   ▼ bug + slit     = how far through the plan we are; blocks past the bug = ahead of plan
//   cyan slit + ◆    = the week's share of this window; blocks past it = overdrawing the week
//   +12 / −30 / ✓    = points ahead of / behind / on plan
//   dim-lit blocks   = the stretch you'd be locked out at this pace
//   red ticks        = the critical zone
//   inner spectrum   = when the quota was spent (same time axis as the scale)
//   strip in the gap = the week
//   corner LED       = reading is fresh (pulses) or stale (dark)

enum TechScale {
    /// 0 → 7:30 position, 1 → 4:30, clockwise.
    static let start = 0.625, span = 0.75
    static func turn(_ f: Double) -> Double { start + span * f }
}

/// Curved LED blocks `range` (of `count`) along the 270° scale, as filled sectors `thickness` deep.
/// Built point by point: chaining `addArc` sub-paths makes SwiftUI join the blocks into one band.
struct LEDArc: Shape {
    var count: Int
    var range: Range<Int>
    var thickness: CGFloat
    var gap: Double = 0.0068

    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), R = min(r.width, r.height) / 2
        let ro = R + thickness / 2, ri = R - thickness / 2
        let step = 1.0 / Double(count), n = 6
        func pt(_ t: Double, _ rad: CGFloat) -> CGPoint {
            let a = t * 2 * .pi - .pi / 2
            return CGPoint(x: c.x + cos(a) * rad, y: c.y + sin(a) * rad)
        }
        for i in range.clamped(to: 0..<count) {
            let a = TechScale.turn(Double(i) * step) + gap / 2
            let b = TechScale.turn(Double(i + 1) * step) - gap / 2
            p.move(to: pt(a, ro))
            for k in 1...n { p.addLine(to: pt(a + (b - a) * Double(k) / Double(n), ro)) }
            for k in stride(from: n, through: 0, by: -1) { p.addLine(to: pt(a + (b - a) * Double(k) / Double(n), ri)) }
            p.closeSubpath()
        }
        return p
    }
}

/// The lit part of an LED band, the leading block, or the unlit rest — with a fractional block count
/// so it can animate: blocks light (or go dark) one at a time as the count moves.
struct LitArc: Shape {
    enum Part { case lit, head, rest }
    var count: Int
    var lit: Double
    var part: Part = .lit
    var thickness: CGFloat
    var gap: Double = 0.0068

    var animatableData: Double {
        get { lit }
        set { lit = newValue }
    }

    func path(in r: CGRect) -> Path {
        let l = min(count, max(0, Int(lit.rounded())))
        let range: Range<Int>
        switch part {
        case .lit: range = 0..<l
        case .head: range = max(0, l - 1)..<l
        case .rest: range = l..<count
        }
        return LEDArc(count: count, range: range, thickness: thickness, gap: gap).path(in: r)
    }
}

/// Radial ticks along the scale, drawn inward from the frame's edge.
struct ScaleTicks: Shape {
    var count: Int
    var majorEvery: Int
    var minor: CGFloat = 3
    var major: CGFloat = 6
    /// Only ticks whose position falls in this range.
    var within: ClosedRange<Double> = 0...1

    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), R = min(r.width, r.height) / 2
        for i in 0...count {
            let f = Double(i) / Double(count)
            guard within.contains(f) else { continue }
            let a = TechScale.turn(f) * 2 * .pi - .pi / 2
            let len = i % majorEvery == 0 ? major : minor
            p.move(to: CGPoint(x: c.x + cos(a) * R, y: c.y + sin(a) * R))
            p.addLine(to: CGPoint(x: c.x + cos(a) * (R - len), y: c.y + sin(a) * (R - len)))
        }
        return p
    }
}

/// The 270° the scale covers, as a pie slice reaching past the frame — a mask that keeps the bottom gap clear.
struct ScaleSector: Shape {
    func path(in r: CGRect) -> Path {
        let c = CGPoint(x: r.midX, y: r.midY), R = max(r.width, r.height)
        var p = Path()
        p.move(to: c)
        p.addArc(center: c, radius: R, startAngle: .degrees(TechScale.turn(0) * 360 - 90),
                 endAngle: .degrees(TechScale.turn(1) * 360 - 90), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// Small triangle sitting on the scale, pointing at the centre.
struct Bug: View {
    var turn: Double
    var radius: CGFloat

    var body: some View {
        GeometryReader { g in
            let a = turn * 2 * .pi
            Triangle()
                .frame(width: 8, height: 7)
                .rotationEffect(.radians(a))
                .position(x: g.size.width / 2 + sin(a) * radius,
                          y: g.size.height / 2 - cos(a) * radius)
        }
    }
}

struct Triangle: Shape {
    /// Apex at the bottom.
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.closeSubpath()
        }
    }
}

/// Small diamond inside the arc marking the week's share of this window.
struct ShareMark: View {
    var turn: Double
    var radius: CGFloat

    var body: some View {
        GeometryReader { g in
            let a = turn * 2 * .pi
            Rectangle()
                .frame(width: 4, height: 4)
                .rotationEffect(.degrees(45))
                .position(x: g.size.width / 2 + sin(a) * radius,
                          y: g.size.height / 2 - cos(a) * radius)
        }
    }
}

/// +12 ahead of plan (orange) · −30 well behind it (cyan: there's room to use more) · ✓ on plan.
struct PaceChip: View {
    var deviation: Double
    var size: CGFloat

    var body: some View {
        let p = Int((deviation * 100).rounded())
        let (text, fill): (String?, Color) =
            p > Int(Pace.onPlan * 100) ? ("+\(p)", Look.over)
            : p < -Int((Tone.tightGap * 100).rounded()) ? ("−\(-p)", Look.roomy)
            : (nil, Tone.heat(0))
        Group {
            if let text { Text(text).font(.num(size, .heavy)) }
            else { Image(systemName: "checkmark").font(.system(size: size * 0.85, weight: .black)) }
        }
        .foregroundStyle(Color.black.opacity(0.82))
        .padding(.horizontal, size * 0.3)
        .frame(minHeight: size * 1.3)
        .background(RoundedRectangle(cornerRadius: size * 0.25).fill(fill))
        .fixedSize()
    }
}

/// Shrinks the 176pt design for the smaller sizes. At full size it's left out entirely: even an
/// identity scale effect is a transform, and layers rendered offscreen under one get resampled.
private struct DesignScale: ViewModifier {
    var scale: CGFloat
    @ViewBuilder func body(content: Content) -> some View {
        if scale == 1 { content } else { content.scaleEffect(scale) }
    }
}

struct TechGaugeView: View {
    @ObservedObject var store: UsageStore
    var size: WidgetSize = .large
    /// False for a moment after the dial appears: the bands and readouts then sweep up from zero.
    @State private var booted = false
    @Environment(\.snapshotMode) private var snapshotMode

    /// What a band shows: nothing until the boot sweep, then the real value.
    private func shown(_ v: Double) -> Double { booted || snapshotMode ? v : 0 }

    /// Once a second, used to let the leading LED block breathe in step with the status lamp.
    private var tick: Bool { Int(store.now.timeIntervalSinceReferenceDate) % 2 == 0 }

    var body: some View {
        let s = store.session, w = store.weekly, now = store.now
        let tint = store.fresh ? s.color(at: now) : nil

        ZStack {
            MechaPlate(tint: tint)
            statusLED
                .position(Look.statusLEDAt)

            ZStack {
                sweep(now: now, tone: s.color(at: now))
                    .frame(width: 162 * k, height: 162 * k)
                    .opacity(store.fresh ? 1 : 0)
                mainDial(s, now: now)
            }
            // Shrunk to fit the recess by drawing it smaller, not by scaling a rendered layer
            // (that resamples the LED band and its glow, and they go soft).
            .offset(y: Look.dialLift)
            // Text stays out of the scale effect so it's drawn at its own size, not resampled.
            if !store.hasReading {
                VStack(spacing: 4) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 19))
                    Text(store.sourceTitle).font(.num(13, .heavy))
                    Text("等待用量").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Look.text)
                .offset(y: Look.dialLift)
            } else if store.singleLimit {
                singleCentre(s, now: now)
            } else {
                centre(s, now: now)
                    .offset(y: Look.dialLift - 2)
            }

            // Below the arc, stacked like fuel gauges: the week's reset clock over the strips' far end,
            // then the week, then the first per-model limit (which resets with the week).
            VStack(spacing: rowGap) {
                if store.hasReading && store.hasSecondary {
                    VStack(spacing: 1) {
                        resetLabel(w, now: now)
                        gaugeRow(w, label: Fmt.tag(w), now: now, chip: true, today: showsToday)
                    }
                }
                if showsToday, let t = store.today {
                    todayRow(t)
                }
                if store.hasReading, let m = store.models.first {
                    gaugeRow(m.window, label: String(m.name.uppercased().prefix(6)), now: now)
                }
            }
            .offset(y: rowsOffset)
            // Keep the switch above the full-size dial geometry for hit testing.
            providerSwitch
                .position(x: 81, y: 7)
        }
        .frame(width: 176, height: 176)
        .stale(!store.fresh)
        .modifier(DesignScale(scale: size.scale))
        .frame(width: size.side, height: size.side)
        .help(store.note ?? "\(store.sourceTitle) · 右键切换用量来源")
        .onAppear {
            guard !booted else { return }
            withAnimation(.easeOut(duration: 1.1).delay(0.15)) { booted = true }
        }
    }

    // MARK: Pieces

    private var providerSwitch: some View {
        let label = store.sourceTitle.uppercased()
        let accent = store.provider == .recodex ? Color(red: 0.49, green: 0.91, blue: 1)
                                                : Color(red: 1, green: 0.73, blue: 0.44)
        return Button {
            store.select(store.provider.other)
        } label: {
            HStack(spacing: 3) {
                Text(label).font(.num(8.5, .heavy))
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 7, weight: .heavy))
            }
            .foregroundStyle(accent)
            .frame(width: 58, height: 10.5)
            .background(RoundedRectangle(cornerRadius: 2).fill(Look.palette.vent))
            .frame(width: 62, height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("用量来源 \(store.sourceTitle)，切换到 \(store.provider.other.title)")
        .help("切换到 \(store.provider.other.title)")
    }

    /// A single window owns the dial. Never synthesize a 5h allowance or a reset clock.
    private func singleCentre(_ s: UsageWindow, now: Date) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                WindowBadge(window: s, size: 10, color: Look.accent)
                Text("已用").font(.system(size: 10, weight: .bold)).foregroundStyle(Look.text)
            }
            Text(Fmt.pct(shown(s.used)))
                .font(.num(29, .heavy))
                .foregroundStyle(s.color(at: now))
                .contentTransition(.numericText(value: s.used))
                .lineLimit(1).minimumScaleFactor(0.8).frame(width: 80, height: 31)
            HStack(spacing: 4) {
                Text("剩余 \(Fmt.remainingPct(used: shown(s.used)))")
                    .font(.num(11, .bold))
                    .foregroundStyle(Look.text)
                if !s.idle { PaceChip(deviation: s.deviation(at: now), size: 8) }
            }
        }
        .offset(y: Look.dialLift - 2)
        .overlay {
            if !s.idle {
                VStack(spacing: 2) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 9, weight: .heavy))
                        Text(Fmt.dayClock(s.resetsAt, now: now)).font(.num(11, .bold))
                    }
                    .foregroundStyle(Look.text)
                    Text(Fmt.countdown(s, now: now))
                        .font(.num(13, .heavy)).foregroundStyle(Look.accent)
                }
                .fixedSize()
                .offset(y: 53)
            }
        }
        .animation(.easeOut(duration: 0.4), value: s.used)
    }

    private var statusLED: some View {
        let on = store.fresh
        let blink = Int(store.now.timeIntervalSinceReferenceDate) % 2 == 0
        return Circle()
            .fill(on ? Color(red: 0.30, green: 1.0, blue: 0.62) : Color.white.opacity(0.18))
            .frame(width: 4.5, height: 4.5)
            .shadow(color: on ? Color(red: 0.30, green: 1.0, blue: 0.62) : .clear, radius: 3)
            .opacity(on && !blink ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.5), value: blink)
            .background {
                // On the armour the lamp needs a socket to sit in.
                Circle().fill(Color(white: 0.15)).frame(width: 7.5, height: 7.5)
            }
    }

    /// The dial's size inside the recess.
    private let k = Look.dialScale

    private func mainDial(_ s: UsageWindow, now: Date) -> some View {
        let tone = s.color(at: now)
        let n = Look.leds
        let lit = min(n, Int((s.used * Double(n)).rounded()))
        let litNow = shown(s.used) * Double(n)
        let e = s.planned(at: now)
        let band = Look.band * k, gap = Look.ledGap

        return ZStack {
            // Scale: cyan ticks, red through the critical zone
            ScaleTicks(count: 40, majorEvery: 10, minor: 3 * k, major: 6 * k, within: 0...Tone.criticalAt)
                .stroke(Look.tick, lineWidth: 1)
                .frame(width: 152 * k, height: 152 * k)
            ScaleTicks(count: 40, majorEvery: 10, minor: 3 * k, major: 6 * k, within: Tone.criticalAt...1)
                .stroke(Tone.heat(1), lineWidth: 1.4)
                .frame(width: 152 * k, height: 152 * k)

            // Inner spectrum: when it was spent
            spectrum(s, tone: tone)
                .frame(width: 124 * k, height: 124 * k)

            // LED band
            ZStack {
                LitArc(count: n, lit: litNow, part: .rest, thickness: band, gap: gap)
                    .fill(Color.white.opacity(0.07))
                if !s.idle, let dry = s.dryPoint(at: now) {
                    let from = max(lit, Int((dry * Double(n)).rounded(.down)))
                    LEDArc(count: n, range: from..<n, thickness: band, gap: gap)
                        .fill(tone.opacity(0.22))
                }
                LitArc(count: n, lit: litNow, thickness: band, gap: gap)
                    .fill(LinearGradient(colors: [tone.opacity(0.55), tone], startPoint: .bottomLeading, endPoint: .topTrailing))
                LitArc(count: n, lit: litNow, part: .head, thickness: band, gap: gap)
                    .fill(Color.white.opacity(tick ? 0.7 : 0.3))   // hot leading block, breathing
                    .animation(.easeInOut(duration: 0.9), value: tick)
                if !s.idle {
                    RingNeedle(turn: TechScale.turn(e), length: band + 2, width: 4)
                        .blendMode(.destinationOut)
                }
            }
            .compositingGroup()
            .frame(width: 124 * k, height: 124 * k)

            if !s.idle {
                RingNeedle(turn: TechScale.turn(e), length: band + 4, width: 1.6)
                    .foregroundStyle(Color.white)
                    .frame(width: 124 * k, height: 124 * k)
                Bug(turn: TechScale.turn(e), radius: 73 * k)
                    .foregroundStyle(Color.white)
            }

            if let share = s.share {
                RingNeedle(turn: TechScale.turn(share), length: band + 2, width: 1.4)
                    .foregroundStyle(Look.roomy)
                    .frame(width: 124 * k, height: 124 * k)
                ShareMark(turn: TechScale.turn(share), radius: 49 * k)
                    .foregroundStyle(Look.roomy)
            }
        }
        .animation(.easeOut(duration: 0.6), value: s.used)
    }

    private func spectrum(_ s: UsageWindow, tone: Color) -> some View {
        let n = Double(s.activity.count)
        let peak = max(s.activity.max() ?? 0, 0.0001)
        return Spokes(turns: s.activity.indices.map { TechScale.turn((Double($0) + 0.5) / n) },
                      lengths: s.activity.map { $0 > 0 ? 1.5 + 7 * CGFloat($0 / peak) : 0 },
                      inset: (Look.band / 2 + 3.5) * k)
            .stroke(tone.opacity(0.7), style: StrokeStyle(lineWidth: 1.6, lineCap: .butt))
    }

    /// Seconds sweep round the outside — the only thing that moves every second.
    private func sweep(now: Date, tone: Color) -> some View {
        let secs = now.timeIntervalSinceReferenceDate.rounded(.down)
        let deg = secs / 60 * 360
        let tail = 0.12
        return Circle()
            .trim(from: 0, to: tail)
            .stroke(AngularGradient(colors: [.clear, Look.accent.opacity(0.85)], center: .center,
                                    startAngle: .zero, endAngle: .degrees(tail * 360)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .rotationEffect(.degrees(-90 - tail * 360))
            .shadow(color: Look.accent.opacity(0.8), radius: 2)
            .rotationEffect(.degrees(deg))
            .animation(.linear(duration: 1), value: deg)
            .mask(ScaleSector())   // stays over the scale; the open bottom belongs to the rows
    }

    /// Today's row needs room the small size doesn't have.
    private var showsToday: Bool { !size.compact && store.hasSecondary && store.today != nil }

    private var rowGap: CGFloat { showsToday && !store.models.isEmpty ? 2 : 3 }

    /// Rows sit under the arc's open end, inside the display recess.
    private var rowsOffset: CGFloat {
        let lines = (store.hasSecondary ? 2 : 0) + (store.models.isEmpty ? 0 : 1) + (showsToday ? 1 : 0)
        if lines >= 4 { return 50 }
        return lines >= 3 ? (size.compact ? 52 : 53) : 54
    }

    /// Column widths shared by the rows and the reset label, so the label lines up with the strips' end.
    /// The chip column only exists where there's room for it; `shift` keeps the strips on the centre line.
    private var cols: (badge: CGFloat, strip: CGFloat, pct: CGFloat, chip: CGFloat, shift: CGFloat) {
        let c: (CGFloat, CGFloat, CGFloat, CGFloat) = size.compact ? (40, 52, 28, 0) : (34, 52, 24, 18)
        let right = c.2 + (c.3 > 0 ? 5 + c.3 : 0)
        return (c.0, c.1, c.2, c.3, (right - c.0) / 2)
    }

    @ViewBuilder private func chipColumn(_ content: some View) -> some View {
        if cols.chip > 0 { content.frame(width: cols.chip, alignment: .leading) }
    }

    /// ↻ 周二 18:00 — the strips are the week's time axis, so the reset clock sits over their right end.
    private func resetLabel(_ w: UsageWindow, now: Date) -> some View {
        let c = cols
        return HStack(spacing: 5) {
            Color.clear.frame(width: c.badge, height: 1)
            HStack(spacing: 3) {
                if !w.idle {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: size.compact ? 9 : 7.5, weight: .heavy))
                    Text(Fmt.dayClock(w.resetsAt, now: now))
                        .font(.num(size.compact ? 10.5 : 9, .bold))
                }
            }
            .foregroundStyle(Look.text.opacity(0.92))   // not the accent: that colour belongs to the 5h readout above
            .fixedSize()
            .frame(width: c.strip, alignment: .trailing)
            Color.clear.frame(width: c.pct, height: 1)
            chipColumn(Color.clear.frame(height: 1))
        }
        .offset(x: c.shift)
    }

    /// [7D] ▮▮▮▮▯▯▯ 64% — badge column is fixed so the strips line up under each other.
    private func gaugeRow(_ w: UsageWindow, label: String, now: Date, chip: Bool = false, today: Bool = false) -> some View {
        let c = cols
        let width = c.strip, height: CGFloat = 5
        let tone = w.color(at: now)
        let cells = Cells(count: w.cells, gap: 2, radius: 0.8)
        let plan = w.planned(at: now)
        let cellW = (width - 2 * CGFloat(w.cells - 1)) / CGFloat(w.cells)
        let day = min(w.cells - 1, Int(w.elapsed(at: now) * Double(w.cells)))
        return HStack(spacing: 5) {
            WindowBadge(text: label, size: size.compact ? 9 : 8, color: Look.accent)
                .frame(width: c.badge, alignment: .trailing)
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    cells.fill(Color.white.opacity(0.09))
                    Rectangle().fill(tone)
                        .frame(width: width * shown(w.used))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .mask(cells)
                    if !w.idle {
                        Rectangle().frame(width: 3).offset(x: width * plan - 1.5)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
                if today {
                    // Today's cell, tied to the 今日 row below.
                    RoundedRectangle(cornerRadius: 1)
                        .strokeBorder(Color.white.opacity(0.75), lineWidth: 0.6)
                        .frame(width: cellW + 1.6, height: height + 1.6)
                        .offset(x: CGFloat(day) * (cellW + 2) - 0.8)
                }
                if !w.idle {
                    Rectangle().fill(Color.white)
                        .frame(width: 1.4, height: height + 5)
                        .offset(x: width * plan - 0.7)
                }
            }
            .frame(width: width, height: height)
            Text(Fmt.pct(shown(w.used)))
                .font(.num(size.compact ? 10.5 : 9.5, .heavy))
                .contentTransition(.numericText(value: w.used))
                .foregroundStyle(tone)
                .frame(width: c.pct, alignment: .leading)
            chipColumn(Group {
                if chip && !w.idle { PaceChip(deviation: w.deviation(at: now), size: 7.5) }
                else { Color.clear.frame(height: 1) }
            })
        }
        // Badge column is wider than the % column: shift so the strip itself sits on the centre line.
        .offset(x: c.shift)
        .animation(.easeOut(duration: 0.5), value: w.used)
    }

    /// [今日] ▬▬▬▭ 剩 6% — today's slice of the week, so the week's plan reads as "how much is left today".
    private func todayRow(_ t: DayBudget) -> some View {
        let c = cols
        let ratio = t.budget > 0 ? t.used / t.budget : (t.used > 0 ? 2 : 0)
        let left = t.budget - t.used
        // Under half a point either way rounds to 0%: "剩 0%" / "超 0%" read as nonsense, so call it used up.
        let spentOut = abs(left) < 0.005
        let over = !spentOut && left < 0
        let tone = over ? Tone.heat(1) : Tone.heat(min(1, ratio) * 0.6)
        let text = spentOut ? "用完" : (over ? "超 " : "剩 ") + Fmt.pct(abs(left))
        // Today's budget is a pace, not a cap: going over borrows from the days left.
        let help = spentOut
            ? "今天按节奏分到的额度已用完；再用会从后几天匀，后几天的额度相应变少"
            : over
                ? "今天已超出按节奏分到的额度 \(Fmt.pct(-left))（整周额度），超出部分从后几天匀，后几天的额度相应变少"
                : "今天按节奏还能用整周额度的 \(Fmt.pct(left))"
        return HStack(spacing: 5) {
            WindowBadge(text: "今日", size: 7.5, color: Look.accent)
                .frame(width: c.badge, alignment: .trailing)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.09))
                Rectangle().fill(tone)
                    .frame(width: c.strip * min(1, shown(ratio)))
                RoundedRectangle(cornerRadius: 1).strokeBorder(Color.white.opacity(0.75), lineWidth: 0.6)
            }
            .frame(width: c.strip, height: 5)
            .clipShape(RoundedRectangle(cornerRadius: 1))
            Text(text)
                .font(.num(9, .heavy))
                .foregroundStyle(tone)
                .fixedSize()
                .frame(width: c.pct + (c.chip > 0 ? 5 + c.chip : 0), alignment: .leading)
        }
        .help(help)
        .offset(x: c.shift)
        .animation(.easeOut(duration: 0.5), value: t.used)
    }

    /// [5H] 16% / 20:20 / 3h36 — the reset clock is the headline, time left under it.
    private func centre(_ s: UsageWindow, now: Date) -> some View {
        let tone = s.color(at: now)
        return VStack(spacing: 1) {
            HStack(spacing: 4) {
                WindowBadge(window: s, size: size.compact ? 10 : 8.5, color: Look.accent)
                Text(Fmt.pct(shown(s.used)))
                    .font(.num(size.compact ? 13 : 11, .heavy))
                    .foregroundStyle(tone)
                    .contentTransition(.numericText(value: s.used))
                if !s.idle {
                    PaceChip(deviation: s.deviation(at: now), size: size.compact ? 9.5 : 8)
                }
            }
            if !s.idle {
                Text(Fmt.clock(s.resetsAt))
                    .font(.num(24, .bold))
                    .foregroundStyle(Look.text)
                    .contentTransition(.numericText())
                    .frame(height: 25)
                Text(Fmt.countdown(s, now: now))
                    .font(.num(11.5, .bold))
                    .foregroundStyle(Look.accent)
                    .contentTransition(.numericText(countsDown: true))
            } else if store.provider == .reclaude {
                Text("未开窗").font(.system(size: 13, weight: .bold)).foregroundStyle(Look.text)
            }
            // Only when running ahead: when it runs out at the recent pace, if that's before the reset.
            if s.tone(at: now) != .calm, let dry = s.dryDate(at: now) {
                Text("≈\(Fmt.clock(dry)) 用完")
                    .font(.num(size.compact ? 9 : 8, .heavy))
                    .foregroundStyle(Look.over)
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 2).fill(Look.over.opacity(0.16)))
                    .padding(.top, 1)
            }
        }
        .offset(y: -2)
        .animation(.snappy(duration: 0.45), value: Fmt.clock(s.resetsAt))
        .animation(.snappy(duration: 0.45), value: Fmt.left(s.remaining(at: now)))
    }
}

/// At the screen edge, keep the source, headline usage and available timing information.
struct TechBall: View {
    @ObservedObject var store: UsageStore
    static let side: CGFloat = 60

    var body: some View {
        let s = store.session, now = store.now
        let tone = s.color(at: now)
        let n = 20
        let lit = min(n, Int((s.used * Double(n)).rounded()))
        let ring: CGFloat = 40
        let c = Look.palette
        let navy = LinearGradient(colors: c.display, startPoint: .top, endPoint: .bottom)

        ZStack {
            // Armour collar with a display set into it
                Circle().fill(LinearGradient(colors: c.armor,
                                             startPoint: .top, endPoint: .bottom))
                Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 1)
                Circle().fill(navy).frame(width: 50, height: 50)
                Circle().strokeBorder(LinearGradient(colors: [Color.black.opacity(0.6), c.armorEdge],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    .frame(width: 51, height: 51)
                Rectangle().fill(c.trim)
                    .frame(width: 8, height: 2.5)
                    .offset(y: -27.5)
            ZStack {
                LEDArc(count: n, range: lit..<n, thickness: 4, gap: 0.012).fill(Color.white.opacity(0.1))
                LEDArc(count: n, range: 0..<lit, thickness: 4, gap: 0.012).fill(tone)
            }
            .frame(width: ring, height: ring)
            VStack(spacing: -1) {
                if !store.hasReading {
                    Text("等待").font(.system(size: 10, weight: .bold)).foregroundStyle(Look.text)
                } else {
                    Text(store.singleLimit || s.idle ? Fmt.tag(s) : Fmt.pct(s.used))
                        .font(.num(8.5, .heavy)).foregroundStyle(store.singleLimit ? Look.text : tone)
                    Text(store.singleLimit || s.idle ? Fmt.pct(s.used) : Fmt.clock(s.resetsAt))
                        .font(.num(11, .bold)).foregroundStyle(store.singleLimit ? tone : Look.text)
                    if !s.idle {
                        Text(Fmt.countdown(s, now: now).replacingOccurrences(of: " ", with: ""))
                            .font(.num(8, .bold)).foregroundStyle(Look.accent)
                    }
                }
            }
            Text(store.provider == .recodex ? "CODEX" : "CLAUDE")
                .font(.num(6, .heavy)).foregroundStyle(Look.text)
                .offset(y: 19)
        }
        .frame(width: Self.side, height: Self.side)
        .stale(!store.fresh)
        .help(store.note ?? "\(store.sourceTitle) · 右键切换用量来源")
        .animation(.easeOut(duration: 0.5), value: s.used)
    }
}
