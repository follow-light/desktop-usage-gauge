import SwiftUI

/// The guard and wrapped hilt are separate from the blade, so 0% still reads as empty.
private struct BujinBlade: View {
    let used: Double
    let color: Color

    var body: some View {
        let blade = Path { p in
            p.move(to: CGPoint(x: 33, y: 4))
            p.addQuadCurve(to: CGPoint(x: 154, y: 0), control: CGPoint(x: 115, y: 5))
            p.addLine(to: CGPoint(x: 144, y: 7))
            p.addQuadCurve(to: CGPoint(x: 33, y: 10), control: CGPoint(x: 110, y: 11))
            p.closeSubpath()
        }
        ZStack(alignment: .topLeading) {
            blade.fill(Color(rgb: 0x414953))
                .overlay(alignment: .leading) {
                    Rectangle().fill(color).frame(width: 121 * used, height: 12).offset(x: 33)
                }
                .mask(blade)
            blade.stroke(Color(rgb: 0xdce4e9), lineWidth: 0.8)
            Path { p in
                p.move(to: CGPoint(x: 33, y: 8.7))
                p.addQuadCurve(to: CGPoint(x: 145, y: 5.5), control: CGPoint(x: 110, y: 9.7))
                p.addLine(to: CGPoint(x: 154, y: 0))
            }.stroke(.white.opacity(0.85), lineWidth: 1)
            RoundedRectangle(cornerRadius: 1).fill(Color(rgb: 0x21282d))
                .frame(width: 30, height: 5).offset(y: 4.5)
                .overlay(RoundedRectangle(cornerRadius: 1).stroke(.white.opacity(0.6), lineWidth: 0.7).offset(y: 4.5))
            ForEach(0..<5, id: \.self) { index in
                Rectangle().fill(color).frame(width: 2.6, height: 2.6)
                    .rotationEffect(.degrees(45)).position(x: CGFloat(4 + index * 5), y: 7)
            }
            RoundedRectangle(cornerRadius: 1).fill(.white).frame(width: 3, height: 14).offset(x: 30)
        }
        .frame(width: 154, height: 14)
        .allowsHitTesting(false)
    }
}

private struct EnergyWing: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: 0, y: 0))
            p.addLine(to: CGPoint(x: r.width, y: 0.28 * r.height))
            p.addLine(to: CGPoint(x: r.width * 0.82, y: r.height))
            p.addLine(to: CGPoint(x: r.width * 0.26, y: 0.73 * r.height))
            p.addLine(to: CGPoint(x: r.width * 0.74, y: 0.67 * r.height))
            p.addLine(to: CGPoint(x: r.width * 0.13, y: 0.43 * r.height))
            p.closeSubpath()
        }
    }
}

extension ThemeFace {
    /// Keep the ears, black compound eyes, silver cheeks and the V of the breastplate clear.
    func tycoon(_ q: QuotaReadout) -> some View {
        ZStack {
            LinearGradient(stops: [.init(color: paper.opacity(0.91), location: 0.17),
                                   .init(color: .clear, location: 0.4),
                                   .init(color: .clear, location: 0.6),
                                   .init(color: paper.opacity(0.91), location: 0.83)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(height: 55)
                .mask(LinearGradient(colors: [.clear, .black, .black, .black, .black],
                                     startPoint: .top, endPoint: .bottom))
                .position(x: 88, y: 84)
            label(q.caption, small, accent, x: 35, y: 76, width: 55)
            label(q.value, 25, meter(q.window.used, normal: ink), x: 35, y: 95,
                  width: 54, weight: .heavy)
            label(q.secondTag, small, accent, x: 141, y: 76, width: 55)
            label(q.secondValue, 23, q.secondary.map { meter($0.used, normal: ink) } ?? ink,
                  x: 141, y: 95, width: 54, weight: .heavy)
            BujinBlade(used: q.window.used, color: meter(q.window.used)).position(x: 88, y: 115)
            if let secondary = q.secondary {
                let reset = secondary.idle ? q.secondReset : Fmt.resetTime(secondary.resetsAt)
                let rightDay = secondary.idle ? "" : String(q.secondReset.dropLast(reset.count))
                label(q.clock ?? q.reset, 17, ink, x: 45, y: 133, width: 75, design: .monospaced)
                label(reset, 17, ink, x: 131, y: 133, width: 75, design: .monospaced)
                label(q.day + " " + q.countdown, small - 0.5, accent, x: 45, y: 148, width: 77)
                label(secondary.idle ? "" : rightDay + Fmt.countdown(secondary, now: store.now),
                      small - 0.5, accent, x: 131, y: 148, width: 77)
                Rectangle().fill(ink.opacity(0.28)).frame(width: 1, height: 21).position(x: 88, y: 139)
            } else {
                let y: CGFloat = q.detail.isEmpty ? 137 : 131
                label(q.reset, 19, ink, x: 88, y: y, width: 150, design: .monospaced)
                label(q.countdown, 13, accent, x: 88, y: y + 17, width: 120)
            }
            label(q.detail, small - 1, Color(rgb: 0xc6cdd5), x: 88, y: 162, width: 151)
        }
    }

    private func wing(_ q: QuotaReadout) -> some View {
        let shape = EnergyWing()
        return shape.fill(Color(rgb: 0x731817))
            .overlay(alignment: .trailing) {
                Rectangle().fill(LinearGradient(colors: [Color(rgb: 0xf87b16), meter(q.window.used)],
                                                 startPoint: .leading, endPoint: .trailing))
                    .frame(width: 51 * q.window.used)
            }
            .mask(shape)
            .overlay(shape.stroke(accent, lineWidth: 0.9))
            .frame(width: 51, height: 15)
    }

    func inferno(_ q: QuotaReadout) -> some View {
        ZStack {
            veil(from: 76, to: 108)
            wing(q).position(x: 30, y: 113)
            wing(q).scaleEffect(x: -1).position(x: 146, y: 113)
            label(q.caption, small, Color(rgb: 0x9beaff), x: 88, y: 94, width: 82, weight: .heavy)
                .background(Capsule().fill(paper.opacity(0.89)).frame(width: 68, height: 16).position(x: 88, y: 94))
            label(q.value, 27, meter(q.window.used, normal: Color(rgb: 0xfff0cb)),
                  x: 88, y: 114, width: 65, weight: .heavy, design: .serif)
            let when = q.clock == nil ? q.reset : "↻ " + q.reset + "   " + q.countdown
            label(when, 14, ink, x: 88, y: 135, width: 156)
            label(q.secondLine, small + 0.5, q.secondary.map { meter($0.used) } ?? accent,
                  x: 88, y: q.detail.isEmpty ? 154 : 151, width: 156)
            label(q.detail, small - 1, Color(rgb: 0xffd7c7), x: 88, y: 162, width: 150)
        }
    }
}
