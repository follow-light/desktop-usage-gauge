import SwiftUI

struct Slats: Shape {
    let count: Int

    func path(in r: CGRect) -> Path {
        let offset = r.height * 0.48
        let step = (r.width - offset) / CGFloat(count)
        let gap = min(1.8, step * 0.3)
        var path = Path()
        for i in 0..<count {
            let x = r.minX + step * CGFloat(i)
            path.move(to: CGPoint(x: x, y: r.maxY))
            path.addLine(to: CGPoint(x: x + offset, y: r.minY))
            path.addLine(to: CGPoint(x: x + offset + step - gap, y: r.minY))
            path.addLine(to: CGPoint(x: x + step - gap, y: r.maxY))
            path.closeSubpath()
        }
        return path
    }
}

/// A seven-segment clock with chamfered ends. Its source is the actual formatted reset time.
private struct SegmentClock: Shape {
    let clock: String
    private static let masks = [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f]

    func path(in r: CGRect) -> Path {
        var p = Path()
        func segment(x: CGFloat, y: CGFloat, vertical: Bool) {
            for (i, pt) in [(0.0, 0.0), (0.95, -0.93), (6.05, -0.93), (7, 0), (6.05, 0.93), (0.95, 0.93)].enumerated() {
                let point = CGPoint(x: x + (vertical ? pt.1 : pt.0), y: y + (vertical ? pt.0 : pt.1))
                if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
            }
            p.closeSubpath()
        }
        var x: CGFloat = 1
        for character in clock {
            if let d = character.wholeNumberValue {
                let bits = Self.masks[d]
                if bits & 1 != 0 { segment(x: x + 0.5, y: 1, vertical: false) }
                if bits & 2 != 0 { segment(x: x + 8, y: 1.5, vertical: true) }
                if bits & 4 != 0 { segment(x: x + 8, y: 9.5, vertical: true) }
                if bits & 8 != 0 { segment(x: x + 0.5, y: 17, vertical: false) }
                if bits & 16 != 0 { segment(x: x, y: 9.5, vertical: true) }
                if bits & 32 != 0 { segment(x: x, y: 1.5, vertical: true) }
                if bits & 64 != 0 { segment(x: x + 0.5, y: 9, vertical: false) }
                x += 11.5
            } else {
                for y in [5.0, 11.0] { p.addRect(CGRect(x: x, y: y, width: 2.1, height: 2.1)) }
                x += 4
            }
        }
        return p.applying(CGAffineTransform(scaleX: r.width / 49, y: r.height / 18))
    }
}

extension ThemeFace {
    func command(_ q: QuotaReadout) -> some View {
        let orange = Color(rgb: 0xff843c)
        let lamp = meter(q.window.used)
        return ZStack {
            veil(from: 103, to: 139)
            label(q.caption, 12, accent, x: 51, y: 37, width: 80, align: .leading, weight: .heavy)
            label(q.value, 33, lamp, x: 51, y: 61, width: 80,
                  align: .leading, weight: .black, design: .monospaced)
            if let clock = q.clock {
                SegmentClock(clock: clock).fill(orange)
                    .frame(width: 82, height: 26).position(x: 52, y: 97)
                label(q.day + "重置  " + q.countdown, small, orange,
                      x: 67, y: 121, width: 112, align: .leading)
            } else {
                label(q.reset, 14, orange, x: 52, y: 92, width: 82, align: .leading)
                if q.secondary != nil {
                    label("剩余 " + q.left, small, ink, x: 52, y: 115, width: 82, align: .leading)
                }
            }
            let slats = Slats(count: 22)
            slats.fill(Color(rgb: 0x4f246f))
                .overlay(alignment: .leading) {
                    Rectangle().fill(lamp).frame(width: 156 * q.window.used)
                }
                .mask(slats)
                .frame(width: 156, height: 9)
                .overlay(alignment: .leading) {
                    if !q.window.idle {
                        Triangle().fill(ink).frame(width: 7, height: 5)
                            .offset(x: 156 * q.window.planned(at: store.now) - 3.5, y: -7)
                    }
                }
                .position(x: 89, y: 135)
            label(q.secondTag + " " + q.secondValue, 14,
                  q.secondary.map { meter($0.used, normal: ink) } ?? ink, x: 42, y: q.detail.isEmpty ? 155 : 150,
                  width: 63, align: .leading, weight: .heavy, design: .monospaced)
            label(q.secondReset, small, ink, x: 122, y: q.detail.isEmpty ? 155 : 150, width: 86, align: .trailing)
            if !q.detail.isEmpty {
                label(q.detail, small - 0.5, Color(rgb: 0xe3c6ff), x: 88, y: 162.5, width: 142, align: .leading)
            }
        }
    }
}
