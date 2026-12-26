import SwiftUI

// The cockpit is the only face that uses the automotive scale. Its dial retains the
// activity trace, plan pointer, weekly share diamond and projected lockout interval.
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
                .frame(width: 5, height: 4.5)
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

extension ThemeFace {
    func cockpit(_ q: QuotaReadout) -> some View {
        ZStack {
            cockpitDial(q).frame(width: 71, height: 71).position(x: 124, y: 69)
            HStack(spacing: 4) {
                WindowBadge(window: q.window, size: 10, color: accent)
                if let pace = q.pace {
                    Text(pace).font(.num(9, .heavy)).foregroundStyle(paper)
                        .padding(.horizontal, 3).frame(height: 12)
                        .background(pace == "✓" ? Color(rgb: 0x56e9a1) :
                                        pace.hasPrefix("+") ? Color(rgb: 0xffab43) : Color(rgb: 0x7adeff),
                                    in: RoundedRectangle(cornerRadius: 2))
                }
            }
            .frame(width: 52).position(x: 124, y: 54)
            label(q.value, 23, meter(q.window.used, normal: ink), x: 124, y: 73,
                  width: 57, weight: .heavy)
            let longReset = q.secondary != nil && q.day != "今天"
            label(longReset ? q.reset : q.clock ?? q.reset,
                  longReset ? 12 : 15, ink, x: 124, y: 92, width: 65, design: .monospaced)
            label(q.countdown, 12.5, accent, x: 124, y: 108, width: 76, design: .monospaced)

            // Lower console with an enamel lip that follows the shoulder.
            Path { p in
                p.move(to: CGPoint(x: 0, y: 108))
                p.addLine(to: CGPoint(x: 57, y: 108))
                p.addLine(to: CGPoint(x: 69, y: 119))
                p.addLine(to: CGPoint(x: 176, y: 119))
                p.addLine(to: CGPoint(x: 176, y: 176))
                p.addLine(to: CGPoint(x: 0, y: 176))
                p.closeSubpath()
            }.fill(paper.opacity(0.93))
            Path { p in
                p.move(to: CGPoint(x: 0, y: 108))
                p.addLine(to: CGPoint(x: 57, y: 108))
                p.addLine(to: CGPoint(x: 69, y: 119))
                p.addLine(to: CGPoint(x: 176, y: 119))
            }.stroke(Color(rgb: 0xe9effd), lineWidth: 2)
            Slats(count: 6).fill(accent).frame(width: 40, height: 6).position(x: 29, y: 116)

            let used = q.secondary?.used ?? 1 - q.window.used
            let other = q.secondary == nil ? (q.day.isEmpty ? "" : q.day + "重置") : q.secondReset
            let y: CGFloat = q.detail.isEmpty ? 140 : 133
            label(q.secondTag + " " + q.secondValue, 14, ink, x: 42, y: y, width: 63, align: .leading, weight: .heavy)
            label(other, small, ink, x: 120, y: y, width: 89, align: .trailing)
            let cells = Cells(count: q.secondary?.cells ?? q.window.cells, gap: 2, radius: 0.5)
            cells.fill(ink.opacity(0.17))
                .overlay(alignment: .leading) {
                    Rectangle().fill(q.secondary?.color ?? Color(rgb: 0x72d9ff)).frame(width: 154 * used)
                }
                .mask(cells)
                .frame(width: 154, height: 5)
                .overlay(alignment: .leading) {
                    if let week = q.secondary, !week.idle {
                        let offset = 154 * week.planned(at: store.now)
                        Rectangle().fill(ink).frame(width: 1.5, height: 9)
                            .offset(x: offset - 0.75)
                    }
                }
                .position(x: 88, y: y + 14)
            label(q.detail, small, Color(rgb: 0xc7e2ff), x: 88, y: 161, width: 154, align: .leading)
            if store.fresh, let warning = q.warning, warning != q.detail {
                label(warning.replacingOccurrences(of: "今天 ", with: ""), 10, accent, x: 38, y: 97, width: 71)
                    .background(warningBacking)
            }
        }
    }

    private var warningBacking: some View {
        RoundedRectangle(cornerRadius: 3).fill(paper.opacity(0.9))
            .frame(width: 74, height: 14).position(x: 38, y: 97)
    }

    private func cockpitDial(_ q: QuotaReadout) -> some View {
        let s = q.window, now = store.now
        let n = 20, lit = s.used * Double(n)
        let tone = s.color
        let peak = max(s.activity.max() ?? 0, 0.0001)
        return ZStack {
            if store.fresh && !quiet && !snapshot && !s.idle {
                Sweep(accent: Color(rgb: 0x62defc)).frame(width: 88, height: 88)
            }
            ScaleTicks(count: 40, majorEvery: 10, minor: 1.5, major: 3)
                .stroke(ink.opacity(0.52), lineWidth: 0.8).frame(width: 85, height: 85)
            ScaleTicks(count: 40, majorEvery: 10, minor: 2, major: 3, within: Tone.criticalAt...1)
                .stroke(Tone.heat(1), lineWidth: 1.3).frame(width: 85, height: 85)
            if !s.activity.isEmpty {
                Spokes(turns: s.activity.indices.map { TechScale.turn((Double($0) + 0.5) / Double(s.activity.count)) },
                       lengths: s.activity.map { $0 > 0 ? 0.8 + 3.5 * CGFloat($0 / peak) : 0 }, inset: 4.5)
                    .stroke(tone.opacity(0.75), lineWidth: 1.2)
            }
            LitArc(count: n, lit: lit, part: .rest, thickness: 6).fill(ink.opacity(0.13))
            if store.fresh, let dry = s.dryPoint(at: now) {
                let from = max(Int(lit.rounded()), Int(dry * Double(n)))
                LEDArc(count: n, range: from..<n, thickness: 6).fill(tone.opacity(0.27))
            }
            LitArc(count: n, lit: lit, thickness: 6).fill(tone)
            LitArc(count: n, lit: lit, part: .head, thickness: 6).fill(ink.opacity(0.5))
            if !s.idle {
                let turn = TechScale.turn(s.planned(at: now))
                RingNeedle(turn: turn, length: 8, width: 2.7).foregroundStyle(paper)
                RingNeedle(turn: turn, length: 9, width: 1.3).foregroundStyle(ink)
                Bug(turn: turn, radius: 42)
            }
            if let share = s.share {
                let turn = TechScale.turn(share)
                RingNeedle(turn: turn, length: 8, width: 1.5).foregroundStyle(.cyan)
                ShareMark(turn: turn, radius: 29).foregroundStyle(.cyan)
            }
        }
        .animation(quiet || snapshot ? nil : .easeOut(duration: 0.45), value: s.used)
    }
}

private struct Sweep: View {
    let accent: Color

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let angle = context.date.timeIntervalSinceReferenceDate.rounded(.down) * 6
            Circle()
                .trim(from: 0, to: 0.12)
                .stroke(AngularGradient(colors: [.clear, accent.opacity(0.85)], center: .center,
                                        startAngle: .zero, endAngle: .degrees(43.2)),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(angle - 133.2))
                .animation(.linear(duration: 1), value: angle)
                .mask(ScaleSector())
        }
    }
}
