import SwiftUI

/// A route across the train window. Stops divide hours or days, and the position is quota used.
private struct StationLine: View {
    let window: UsageWindow
    let tint: Color
    var body: some View {
        GeometryReader { g in
            let width = g.size.width
            let stops = window.cells
            Capsule().fill(tint.opacity(0.2)).frame(height: 2.5)
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: width * window.used, height: 2.5)
                }
                .position(x: width / 2, y: 5)
            ForEach(0...stops, id: \.self) { i in
                let f = Double(i) / Double(stops)
                Circle().fill(f <= window.used ? tint : Color(rgb: 0xe8b7c6))
                    .frame(width: 5, height: 5)
                    .position(x: width * f, y: 5)
            }
            Circle().fill(.white).overlay(Circle().stroke(tint, lineWidth: 2.5))
                .frame(width: 6, height: 6).position(x: width * window.used, y: 5)
        }
        .frame(height: 10)
    }
}

/// The bolt is the moving end of the scale. Gold lozenges divide the arc into quarters.
private struct ElectroArc: View {
    let used: Double
    let tint: Color

    private func point(_ fraction: Double) -> CGPoint {
        let angle = (0.375 + fraction * 0.75) * 2 * Double.pi
        return CGPoint(x: 33 + 33 * cos(angle), y: 33 + 33 * sin(angle))
    }

    var body: some View {
        let end = used * 0.75
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(tint.opacity(0.27), lineWidth: 2.5)
                .rotationEffect(.degrees(135))
            if used > 0 {
                let band = Circle().trim(from: 0, to: end)
                band.stroke(Color(rgb: 0x8e4dff).opacity(0.38), lineWidth: 6)
                    .rotationEffect(.degrees(135))
                band.stroke(LinearGradient(colors: [tint, .white, tint],
                                             startPoint: .leading, endPoint: .trailing),
                            style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    .rotationEffect(.degrees(135))
            }
            ForEach(1...3, id: \.self) { index in
                let fraction = Double(index) / 4
                if abs(fraction - used) > 0.06 {
                    Rectangle().fill(Color(rgb: 0xf3d69d)).frame(width: 4.1, height: 4.1)
                        .rotationEffect(.degrees(45)).position(point(fraction))
                }
            }
            if used > 0 {
                Image(systemName: "bolt.fill").font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(.white).position(point(used))
            }
        }
        .frame(width: 66, height: 66)
    }
}

/// A single path keeps the LCD crisp and avoids hundreds of SwiftUI views per number.
private struct PixelNumber: Shape {
    let value: String
    private static let glyphs: [Character: [UInt8]] = [
        "0": [14, 17, 19, 21, 25, 17, 14], "1": [4, 12, 4, 4, 4, 4, 14],
        "2": [14, 17, 1, 2, 4, 8, 31], "3": [30, 1, 1, 14, 1, 1, 30],
        "4": [2, 6, 10, 18, 31, 2, 2], "5": [31, 16, 16, 30, 1, 1, 30],
        "6": [14, 16, 16, 30, 17, 17, 14], "7": [31, 1, 2, 4, 8, 8, 8],
        "8": [14, 17, 17, 14, 17, 17, 14], "9": [14, 17, 17, 15, 1, 1, 14],
        "%": [25, 25, 2, 4, 8, 19, 19]
    ]

    func path(in r: CGRect) -> Path {
        let cell = min(r.width / CGFloat(max(1, value.count * 6 - 1)), r.height / 7)
        var p = Path()
        for (index, c) in value.enumerated() {
            guard let rows = Self.glyphs[c] else { continue }
            for (y, row) in rows.enumerated() {
                for x in 0..<5 where row & (16 >> x) != 0 {
                    p.addRect(CGRect(x: CGFloat(index * 6 + x) * cell, y: r.midY + (CGFloat(y) - 3.5) * cell,
                                     width: cell * 0.96, height: cell * 0.96))
                }
            }
        }
        return p
    }
}

extension ThemeFace {
    func blossom(_ q: QuotaReadout) -> some View {
        let tint = meter(q.window.used, normal: Color(rgb: 0xc53a60))
        let extra = q.hasExtra
        let when = q.clock == nil ? q.reset : q.day + "重置"
        return ZStack {
            springSky
            veil(from: 112, to: 149)
            label(q.caption, 13, accent, x: 50, y: 39, width: 76, align: .leading)
            label(q.value, 35, meter(q.window.used, normal: ink), x: 47, y: 64,
                  width: 72, align: .leading, weight: .heavy)
            StationLine(window: q.window, tint: tint)
                .frame(width: 65).position(x: 47, y: 91)
            if let clock = q.clock {
                label(clock, 21, ink, x: 52, y: 111, width: 80, align: .leading, weight: .semibold)
            }
            label(when + "  " + q.countdown, small, accent, x: 62, y: 130, width: 100, align: .leading)
            let y: CGFloat = extra ? 147 : 153
            label(q.secondTag + " " + q.secondValue, 14, q.secondary.map { meter($0.used, normal: ink) } ?? ink,
                  x: 44, y: y, width: 64, align: .leading, weight: .heavy)
            label(q.secondReset, small + 0.5, ink, x: 121, y: y, width: 84, align: .trailing)
            if extra {
                label(q.detail, small - 1, accent, x: 88, y: 162, width: 151, align: .leading)
            }
        }
    }

    func shogun(_ q: QuotaReadout) -> some View {
        let tint = meter(q.window.used)
        let extra = q.hasExtra
        return ZStack {
            ElectroArc(used: q.window.used, tint: tint).position(x: 130, y: 65)
            label(q.caption, small, tint, x: 130, y: 52, width: 50)
            label(q.value, 25, meter(q.window.used, normal: ink), x: 130, y: 72,
                  width: 58, weight: .bold, design: .serif)
            label(q.clock ?? q.reset, q.clock == nil ? 14 : 21, ink,
                  x: 130, y: 102, width: 76, weight: .semibold, design: .serif)
            label(q.day + "  " + q.countdown, small, accent, x: 130, y: 119, width: 77)
            LinearGradient(stops: [.init(color: .clear, location: 0.71),
                                   .init(color: paper.opacity(0.80), location: 0.81),
                                   .init(color: paper.opacity(0.7), location: extra ? 0.96 : 0.86),
                                   .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            let y: CGFloat = extra ? 142 : 145
            label(q.secondTag + " " + q.secondValue, 15,
                  q.secondary.map { meter($0.used, normal: ink) } ?? ink,
                  x: 44, y: y, width: 64, align: .leading, design: .serif)
            label(q.secondReset, small + 0.5, ink, x: 121, y: y, width: 84, align: .trailing)
            if extra {
                label(q.detail, small - 1, accent, x: 88, y: 162, width: 151, align: .leading)
            }
        }
    }

    func handheld(_ q: QuotaReadout) -> some View {
        let tint = meter(q.window.used, normal: ink)
        let extra = q.hasExtra
        return ZStack {
            label(q.caption, 12, ink, x: 121, y: 26, width: 68, align: .trailing, design: .monospaced)
            PixelNumber(value: q.value).fill(tint)
                .frame(width: 86, height: 30).position(x: 64, y: 51)
            let blocks = Cells(count: 6, gap: 1.6, radius: 0)
            blocks.fill(ink.opacity(0.18))
                .overlay(alignment: .leading) {
                    Rectangle().fill(tint).frame(width: 34 * q.window.used)
                }.mask(blocks)
                .frame(width: 34, height: 13)
                .padding(2.5)
                .overlay(Rectangle().stroke(ink, lineWidth: 1.8))
                .overlay(alignment: .trailing) { Rectangle().fill(ink).frame(width: 3, height: 7).offset(x: 4) }
                .position(x: 130, y: 51)
            let time = q.clock == nil ? q.reset : q.reset + "  " + q.countdown
            label(time, 12.5, ink, x: 88, y: extra ? 73 : 77, width: 135, design: .monospaced)
            label(q.secondLine, 12,
                  q.secondary.map { meter($0.used, normal: ink) } ?? ink,
                  x: 88, y: extra ? 87 : 96, width: 135, design: .monospaced)
            if extra {
                label(q.detail, 10.5, accent, x: 88, y: 101, width: 134, design: .monospaced)
            } else {
                Rectangle().fill(ink.opacity(0.35)).frame(width: 133, height: 1.1).position(x: 88, y: 86)
            }
        }
    }
}
