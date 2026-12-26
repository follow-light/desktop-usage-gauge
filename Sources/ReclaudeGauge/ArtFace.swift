import SwiftUI

private extension Skin {
    var ink: Color {
        switch self {
        case .crane: return Color(red: 0.12, green: 0.18, blue: 0.20)
        case .coast: return Color(red: 0.05, green: 0.19, blue: 0.29)
        default: return .white
        }
    }

    var highlight: Color {
        switch self {
        case .orbit: return Color(red: 0.45, green: 0.85, blue: 1)
        case .coast: return Color(red: 0.01, green: 0.40, blue: 0.49)
        case .crane: return Color(red: 0.66, green: 0.18, blue: 0.10)
        default: return Color(red: 0.58, green: 0.94, blue: 0.81)
        }
    }

    var paper: Color {
        switch self {
        case .crane: return Color(red: 1, green: 0.94, blue: 0.84)
        case .coast: return Color(red: 0.98, green: 0.99, blue: 0.96)
        default: return Color(red: 0.03, green: 0.055, blue: 0.11)
        }
    }

    func meterColor(_ used: Double) -> Color {
        if used >= Tone.criticalAt { return self == .crane || self == .coast ? Color(red: 0.76, green: 0.10, blue: 0.13) : Tone.heat(1) }
        if used >= 0.8 { return self == .crane || self == .coast ? Color(red: 0.70, green: 0.31, blue: 0.02) : Tone.heat(0.80) }
        return self == .crane ? Color(red: 0.08, green: 0.34, blue: 0.34) : highlight
    }
}

/// All text and tracks are native. The artwork contains no numbers and never receives live data.
struct ArtFace: View {
    @ObservedObject var store: UsageStore
    let skin: Skin
    let compact: Bool

    private var headline: UsageWindow { store.session }
    private var ink: Color { skin.ink }
    private var accent: Color { skin.highlight }
    private var meter: Color { skin.meterColor(headline.used) }
    private var detailSize: CGFloat { compact ? 12 : 10.5 }
    private var secondary: UsageWindow? { store.hasSecondary && store.hasReading ? store.weekly : nil }
    private var isQuota: Bool { !store.isRelay && store.hasReading }

    var body: some View {
        let radius: CGFloat = skin == .crane ? 14 : (skin == .focus ? 39 : 23)
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack(alignment: .topLeading) {
            skin.paper
            if let image = Artwork.image(for: skin) {
                Image(nsImage: image).resizable().interpolation(.high).accessibilityHidden(true)
            }
            switch skin {
            case .orbit: orbit
            case .crane: crane
            case .coast: coast
            default: focus
            }
        }
        .frame(width: 176, height: 176)
        .foregroundStyle(ink)
        .lineLimit(1)
        .minimumScaleFactor(0.68)
        .monospacedDigit()
        .clipShape(outline)
        .overlay(outline.strokeBorder(ink.opacity(0.18), lineWidth: 1))
        .stale(!store.fresh && store.hasReading)
    }

    // The pilot's line of sight and the readout sit at the same height.
    private var orbit: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(stops: [.init(color: skin.paper.opacity(0.95), location: 0),
                                   .init(color: skin.paper.opacity(0.80), location: 0.33),
                                   .init(color: .clear, location: 0.63)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.37),
                                   .init(color: skin.paper.opacity(0.72), location: 0.63),
                                   .init(color: skin.paper, location: 1)], startPoint: .top, endPoint: .bottom)
            SourceButton(store: store, foreground: .white).offset(x: 7, y: 4)
            VStack(alignment: .leading, spacing: 0) {
                caption
                value(size: 39, design: .rounded)
                if isQuota { resetLine }
            }
            .frame(width: 88, height: 81, alignment: .topLeading)
            .offset(x: 13, y: 33)
            if store.isRelay && store.hasReading {
                account.frame(width: 148, alignment: .leading).offset(x: 13, y: 98)
            }
            if isQuota {
                track(segmented: true).frame(width: 150, height: 6).offset(x: 13, y: 112)
            }
            footer.frame(width: 150, height: 41).offset(x: 13, y: 124)
        }
    }

    // The reading stays on the paper, below the bird's beak, away from the red sun.
    private var crane: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(stops: [.init(color: .clear, location: 0.64),
                                   .init(color: skin.paper.opacity(0.84), location: 0.83),
                                   .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            SourceButton(store: store, foreground: ink).offset(x: 6, y: 5)
            VStack(alignment: .leading, spacing: 0) {
                caption
                value(size: 36, design: .serif)
            }
            .frame(width: 73, alignment: .leading)
            .offset(x: 12, y: 34)
            if store.isRelay && store.hasReading {
                account.frame(width: 135, alignment: .leading).offset(x: 12, y: 94)
            }
            if isQuota {
                resetLine.frame(width: 151, alignment: .leading).offset(x: 12, y: 93)
                track(segmented: false).frame(width: 152, height: 3).offset(x: 12, y: 113)
            }
            footer.frame(width: 152, height: 37).offset(x: 12, y: 119)
        }
    }

    // A train ticket. The unbroken upper half shows the landscape even at 108 pt.
    private var coast: some View {
        ZStack(alignment: .topLeading) {
            SourceButton(store: store, foreground: .white, background: ink.opacity(0.83)).offset(x: 9, y: 5)
            UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14)
                .fill(skin.paper)
                .frame(height: 83)
                .offset(y: 93)
            HStack(spacing: 5) {
                VStack(alignment: .leading, spacing: -2) {
                    caption
                    value(size: 27, design: .rounded)
                }
                .frame(width: store.isRelay ? 95 : 72, alignment: .leading)
                Spacer(minLength: 0)
                if isQuota {
                    VStack(alignment: .trailing, spacing: 3) {
                        resetLine
                        track(segmented: false).frame(height: 4)
                    }
                    .frame(width: 72)
                } else if store.isRelay, store.hasReading {
                    account.frame(width: 51, alignment: .trailing)
                }
            }
            .frame(width: 151, height: 41)
            .offset(x: 12, y: 96)
            Path { p in
                p.move(to: CGPoint(x: 7, y: 140))
                p.addLine(to: CGPoint(x: 169, y: 140))
            }
            .stroke(ink.opacity(0.26), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            footer.frame(width: 152, height: 31).offset(x: 12, y: 141)
        }
    }

    // A quiet dial with one ring per real quota. Never turn a money amount into a percentage.
    private var focus: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 0.12, green: 0.18, blue: 0.21),
                                    Color(red: 0.038, green: 0.059, blue: 0.083)],
                           center: .topLeading, startRadius: 0, endRadius: 205)
            if isQuota {
                ring(headline, width: 8, diameter: 149, color: meter)
                if let secondary {
                    ring(secondary, width: 4, diameter: 129, color: secondRing)
                }
            }
            VStack(spacing: 1) {
                SourceButton(store: store, foreground: ink)
                caption
                value(size: store.isRelay ? 30 : 36, design: .rounded)
                if isQuota { resetLine }
                if store.isRelay && store.hasReading { account }
            }
            .frame(width: isQuota ? 108 : 150)
            .offset(y: store.isRelay ? -18 : -6)
            if store.isRelay || !store.hasReading {
                footer.frame(width: 138, height: 36).offset(y: 43)
            } else if let secondary {
                HStack(spacing: 5) {
                    Circle().fill(secondRing).frame(width: 6, height: 6)
                    Text(Fmt.tag(secondary))
                    Text(Fmt.pct(secondary.used)).foregroundStyle(secondRing)
                }
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .offset(y: 63)
            } else {
                Text("剩余 " + Fmt.remainingPct(used: headline.used))
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(meter)
                    .offset(y: 63)
            }
        }
        .frame(width: 176, height: 176)
    }

    private var secondRing: Color {
        guard let secondary, secondary.used >= 0.8 || secondary.used >= Tone.criticalAt else {
            return Color(red: 0.54, green: 0.73, blue: 1)
        }
        return skin.meterColor(secondary.used)
    }

    private func ring(_ window: UsageWindow, width: CGFloat, diameter: CGFloat, color: Color) -> some View {
        let stroke = StrokeStyle(lineWidth: width, lineCap: .round)
        return ZStack {
            Circle().trim(from: 0, to: 0.75).stroke(ink.opacity(0.11), style: stroke)
            if window.used > 0 {
                Circle().trim(from: 0, to: 0.75 * window.used)
                    .stroke(color, style: stroke)
            }
        }
        .rotationEffect(.degrees(135))
        .frame(width: diameter, height: diameter)
    }

    // MARK: Live readings

    private var account: some View {
        Text(store.fresh ? store.relay?.choice.title ?? "当前账户" : "非实时余额")
            .font(.system(size: detailSize, weight: .medium))
            .foregroundStyle(ink.opacity(0.86))
            .truncationMode(.middle)
    }

    private var caption: some View {
        let title = store.isRelay ? (store.relay?.balanceTitle ?? "中转余额")
            : !store.hasReading ? "额度"
            : "\(Fmt.tag(headline))  " + (!store.fresh ? "非实时" : headline.used >= 1 ? "用完" : headline.used >= Tone.criticalAt ? "告急" : "已用")
        return Text(title)
            .font(.system(size: detailSize, weight: .bold, design: .rounded))
            .foregroundStyle(isQuota && headline.used >= Tone.criticalAt ? meter : accent)
    }

    private func value(size: CGFloat, design: Font.Design) -> some View {
        let money = store.relay.map { $0.money($0.balance) } ?? "待同步"
        let text = store.hasReading ? (store.isRelay ? money : Fmt.pct(headline.used)) : store.emptyTitle
        let number = Text(String(text.dropLast())).font(.system(size: size, weight: .bold, design: design))
        let percent = Text("%").font(.system(size: size * 0.68, weight: .bold, design: design))
        return (isQuota ? number + percent : Text(text))
            .font(.system(size: !store.hasReading ? 17 : store.isRelay ? min(size, 27) : size,
                          weight: design == .serif ? .bold : .heavy, design: design))
            .tracking(-0.9)
            .foregroundStyle(ink)
            .minimumScaleFactor(0.42)
            .frame(height: size * 1.12)
            .contentTransition(.numericText())
    }

    @ViewBuilder private var resetLine: some View {
        if headline.idle {
            Text(store.provider == .reclaude && headline.used == 0 ? "未开窗" : "重置时间未知")
                .font(.system(size: detailSize, weight: .medium))
        } else {
            let reset = Fmt.resetTime(headline.resetsAt, now: store.now)
            let time = Fmt.countdown(headline, now: store.now)
            if skin == .crane {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise")
                    Text(reset)
                    Spacer(minLength: 2)
                    Text(time).foregroundStyle(accent)
                }
                .font(.system(size: detailSize, weight: .semibold))
            } else if skin == .orbit {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                    Text(reset)
                }
                .font(.system(size: detailSize, weight: .bold))
            } else {
                VStack(spacing: 1) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                        Text(reset)
                    }
                    Text(time).foregroundStyle(accent)
                }
                .font(.system(size: detailSize, weight: .semibold))
            }
        }
    }

    private func track(segmented: Bool) -> some View {
        GeometryReader { g in
            let mask = Cells(count: segmented ? 20 : 1, gap: 1.8, radius: segmented ? 0.8 : 2)
            mask.fill(ink.opacity(0.14))
                .overlay(alignment: .leading) {
                    Rectangle().fill(meter)
                        .frame(width: g.size.width * headline.used)
                }
                .mask(mask)
                .overlay(alignment: .leading) {
                    if !headline.idle {
                        Capsule().fill(ink)
                            .frame(width: 1.5, height: g.size.height + 4)
                            .offset(x: g.size.width * headline.planned(at: store.now) - 0.75)
                    }
                }
        }
    }

    @ViewBuilder private var footer: some View {
        if !store.hasReading {
            Text(store.emptyTitle == "同步中" ? "正在读取最新数据…" : store.note ?? "等待首次同步")
                .lineLimit(2).multilineTextAlignment(.leading)
                .font(.system(size: detailSize, weight: .medium))
                .frame(maxWidth: .infinity, alignment: skin == .focus ? .center : .leading)
        } else if let relay = store.relay, store.isRelay {
            HStack(spacing: 6) {
                cost(relay.todayTitle, relay.money(relay.todayCost))
                Rectangle().fill(ink.opacity(0.18)).frame(width: 1, height: 22)
                cost(relay.yesterdayTitle, relay.money(relay.yesterdayCost))
            }
        } else {
            VStack(spacing: skin == .coast ? 0 : 2) {
                HStack(spacing: 4) {
                    if let secondary {
                        Text(Fmt.tag(secondary)).foregroundStyle(accent)
                        Text(Fmt.pct(secondary.used)).fontWeight(.heavy)
                        Spacer(minLength: 1)
                        if !secondary.idle {
                            Text(Fmt.resetTime(secondary.resetsAt, now: store.now) + " 重置")
                                .font(.system(size: detailSize, weight: .medium))
                        }
                    } else {
                        Text("剩余")
                        Text(Fmt.remainingPct(used: headline.used)).fontWeight(.heavy)
                        Spacer(minLength: 1)
                        if skin == .orbit && !headline.idle { Text(Fmt.countdown(headline, now: store.now)).foregroundStyle(accent) }
                    }
                }
                .font(.system(size: detailSize + 1, weight: .bold, design: .rounded))
                HStack(spacing: 4) {
                    if !store.fresh {
                        Text("上次同步 " + (store.lastSync.map { Fmt.dayClock($0, now: store.now) } ?? "未知"))
                    } else if let model = store.models.first {
                        Text(model.name.uppercased()).truncationMode(.tail)
                        Text(Fmt.pct(model.window.used))
                            .fontWeight(.bold).fixedSize()
                        Spacer(minLength: 1)
                        if let today = store.today { Text("今日" + today.label).fixedSize() }
                    } else {
                        if skin == .orbit, secondary != nil, !headline.idle {
                            Text("距重置 " + Fmt.countdown(headline, now: store.now))
                        } else if secondary != nil {
                            Text(Fmt.tag(headline) + " 剩余 " + Fmt.remainingPct(used: headline.used))
                        }
                        Spacer(minLength: 1)
                        if headline.used >= 1 {
                            Text("额度已用完")
                        } else if headline.tone(at: store.now) != .calm, let dry = headline.dryDate(at: store.now) {
                            Text("约 " + Fmt.clock(dry) + " 用完")
                        } else if let today = store.today {
                            Text("今日" + today.label)
                        } else if skin == .orbit, secondary != nil {
                            Text("剩 " + Fmt.remainingPct(used: headline.used))
                        }
                    }
                }
                .font(.system(size: detailSize, weight: .medium))
                .foregroundStyle(ink.opacity(0.82))
            }
        }
    }

    private func cost(_ name: String, _ amount: String) -> some View {
        VStack(spacing: 0) {
            Text(name).font(.system(size: detailSize, weight: .medium))
            Text(amount).font(.system(size: 14, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.55).foregroundStyle(accent)
        }
        .frame(maxWidth: .infinity)
    }
}

struct ArtBall: View {
    @ObservedObject var store: UsageStore
    let skin: Skin

    var body: some View {
        let s = store.session
        let color = store.isRelay ? skin.highlight : skin.meterColor(s.used)
        ZStack {
            Circle().fill(skin.paper)
            Circle().strokeBorder(skin.ink.opacity(0.14), lineWidth: 3)
            if store.hasReading && !store.isRelay && s.used > 0 {
                Circle().inset(by: 1.5).trim(from: 0, to: s.used)
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 0) {
                Text(!store.fresh && store.hasReading ? "非实时" : store.shortTitle)
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                Text(store.hasReading ? (store.isRelay ? store.relay.map { $0.money($0.balance, compact: true) } ?? "—" : Fmt.pct(s.used)) : "等待")
                    .font(.system(size: store.isRelay ? 14 : 16, weight: .heavy, design: .rounded))
                    .minimumScaleFactor(0.5).lineLimit(1).frame(width: 49)
                if store.hasReading {
                    Text(store.isRelay ? "余额" : s.idle ? Fmt.tag(s) : Fmt.countdown(s, now: store.now))
                        .font(.num(8, .bold)).foregroundStyle(skin.highlight)
                        .lineLimit(1).minimumScaleFactor(0.7).frame(width: 39)
                }
            }
            .foregroundStyle(skin.ink)
        }
        .stale(!store.fresh)
    }
}
