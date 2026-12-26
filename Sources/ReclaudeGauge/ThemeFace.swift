import SwiftUI

/// One interpretation of the data for all seven compositions. No synthetic window or clock
/// is generated when a provider reports only a percentage, a balance, or no reading at all.
struct QuotaReadout {
    let window: UsageWindow
    let value: String
    let caption: String
    let left: String
    let reset: String
    let countdown: String
    let clock: String?
    let secondary: UsageWindow?
    let secondTag: String
    let secondValue: String
    let secondReset: String
    let detail: String
    let warning: String?
    let hasExtra: Bool
    let pace: String?

    var secondLine: String { secondTag + " " + secondValue + (secondReset.isEmpty ? "" : "   " + secondReset) }
    var day: String { clock.map { String(reset.dropLast($0.count)).trimmingCharacters(in: .whitespaces) } ?? "" }

    @MainActor
    init?(_ store: UsageStore) {
        guard store.hasReading, !store.isRelay else { return nil }
        let w = store.session
        window = w
        let tag = Fmt.tag(w)
        value = Fmt.pct(w.used)
        let status = !store.fresh ? "已用" : w.used >= 1 ? "用完" : w.used >= Tone.criticalAt ? "告急" : "已用"
        caption = tag + " " + status
        left = Fmt.remainingPct(used: w.used)

        func resetLabel(_ window: UsageWindow) -> String {
            if window.idle {
                return store.provider == .reclaude && window.used == 0 ? "未开窗" : "重置未知"
            }
            return Fmt.resetTime(window.resetsAt, now: store.now)
        }

        reset = resetLabel(w)
        countdown = w.idle ? "" : Fmt.countdown(w, now: store.now)
        clock = w.idle ? nil : Fmt.resetTime(w.resetsAt)
        secondary = store.hasSecondary ? store.weekly : nil
        secondTag = secondary.map(Fmt.tag) ?? "剩余"
        secondValue = secondary.map { Fmt.pct($0.used) } ?? left
        secondReset = secondary.map(resetLabel) ?? ""
        let delta = Int((w.deviation(at: store.now) * 100).rounded())
        if !store.fresh || w.idle {
            pace = nil
        } else if delta > Int(Pace.onPlan * 100) {
            pace = "+\(delta)"
        } else if delta < -Int((Tone.tightGap * 100).rounded()) {
            pace = "−\(-delta)"
        } else {
            pace = "✓"
        }

        if !store.fresh {
            warning = "非实时" + (store.lastSync.map { " · " + Fmt.dayClock($0, now: store.now) } ?? "")
        } else if w.used >= 1 {
            warning = "额度已用完"
        } else if w.tone(at: store.now) != .calm, let dry = w.dryDate(at: store.now) {
            warning = "约 " + Fmt.dayClock(dry, now: store.now) + " 用完"
        } else {
            warning = nil
        }

        let model = store.models.first.map { String($0.name.prefix(8)).uppercased() + " " + Fmt.pct($0.window.used) }
        let daily = store.today.map { "今日" + $0.label }
        let extras = [model, daily].compactMap { $0 }.joined(separator: "   ")
        hasExtra = !extras.isEmpty || warning != nil
        if !store.fresh {
            detail = warning ?? "非实时"
        } else if !extras.isEmpty {
            detail = extras
        } else if let warning {
            detail = warning
        } else if store.hasSecondary {
            detail = "\(tag) 剩余 \(left)"
        } else {
            detail = ""
        }
    }
}

extension Skin {
    var themeAccent: Color {
        switch self {
        case .mecha: return Color(rgb: 0xffd252)
        case .eva: return Color(rgb: 0xb5fb42)
        case .bujin: return Color(rgb: 0xc1ff37)
        case .huolin: return Color(rgb: 0xffd982)
        case .sakura: return Color(rgb: 0x9e3358)
        case .lavender: return Color(rgb: 0xd2b6ff)
        case .mint: return Color(rgb: 0x146453)
        default: return .white
        }
    }

    var themeInk: Color {
        switch self {
        case .sakura: return Color(rgb: 0x653043)
        case .mint: return Color(rgb: 0x103e38)
        case .lavender: return Color(rgb: 0xfaf4ff)
        default: return .white
        }
    }

    var themePaper: Color {
        switch self {
        case .sakura: return Color(rgb: 0xfff3f8)
        case .mint: return Color(rgb: 0xc3f6c8)
        case .mecha: return Color(rgb: 0x041534)
        case .huolin: return Color(rgb: 0x320308)
        case .lavender: return Color(rgb: 0x120733)
        default: return Color(rgb: 0x06070a)
        }
    }

    var lightTheme: Bool { self == .sakura || self == .mint }
}

/// Match the pre-rendered rim so the desktop shows through at the corners.
private struct ThemeOutline: Shape {
    let angular: Bool

    func path(in rect: CGRect) -> Path {
        let scale = rect.width / 176
        if !angular { return RoundedRectangle(cornerRadius: 22 * scale).path(in: rect) }
        let d = 11 * scale, x = rect.maxX, y = rect.maxY
        var path = Path()
        path.addLines([CGPoint(x: rect.minX + d, y: rect.minY), CGPoint(x: x - d, y: rect.minY),
                       CGPoint(x: x, y: rect.minY + d), CGPoint(x: x, y: y - d),
                       CGPoint(x: x - d, y: y), CGPoint(x: rect.minX + d, y: y),
                       CGPoint(x: rect.minX, y: y - d), CGPoint(x: rect.minX, y: rect.minY + d)])
        path.closeSubpath()
        return path
    }
}

/// Locations use a fixed 176 pt canvas. The live source control is above all illustration layers.
struct ThemeFace: View {
    @ObservedObject var store: UsageStore
    let skin: Skin
    let compact: Bool
    @Environment(\.snapshotMode) var snapshot
    @Environment(\.quietGauge) var quiet

    var ink: Color { skin.themeInk }
    var accent: Color { skin.themeAccent }
    var paper: Color { skin.themePaper }
    var small: CGFloat { compact ? 12 : 11 }

    func meter(_ used: Double, normal: Color? = nil) -> Color {
        if used >= Tone.criticalAt { return Color(rgb: skin.lightTheme ? 0xaf142f : 0xff655d) }
        if used >= 0.8 { return Color(rgb: skin.lightTheme ? 0x97420a : 0xffab43) }
        return normal ?? accent
    }

    private var switchPoint: CGPoint {
        switch skin {
        case .mecha: return CGPoint(x: 125, y: 14)
        case .bujin: return CGPoint(x: 36, y: 15)
        case .lavender: return CGPoint(x: 130, y: 15)
        case .mint: return CGPoint(x: 51, y: 26)
        default: return CGPoint(x: 43, y: 16)
        }
    }

    var body: some View {
        ZStack {
            paper
            if let image = Artwork.image(for: skin) {
                Image(nsImage: image).resizable().interpolation(.high)
                    .accessibilityHidden(true).allowsHitTesting(false)
            }
            if let info = QuotaReadout(store) {
                switch skin {
                case .mecha: cockpit(info)
                case .eva: command(info)
                case .bujin: tycoon(info)
                case .huolin: inferno(info)
                case .sakura: blossom(info)
                case .lavender: shogun(info)
                case .mint: handheld(info)
                default: EmptyView()
                }
            } else if store.isRelay, let report = store.relay {
                balance(report)
            } else {
                empty
            }
            SourceButton(store: store, foreground: ink,
                         background: skin.lightTheme ? .clear : paper.opacity(0.74),
                         compact: skin == .bujin)
                .position(switchPoint)
        }
        .frame(width: 176, height: 176)
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .monospacedDigit()
        .foregroundStyle(ink)
        .overlay {
            if let frame = Artwork.frame(for: skin) {
                Image(nsImage: frame).resizable().interpolation(.high)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .clipShape(ThemeOutline(angular: skin.hasCutCorners))
        .stale(!store.fresh && store.hasReading)
    }

    /// Position the type by its centre except where a design has a shared left margin.
    func label(_ text: String, _ size: CGFloat, _ color: Color, x: CGFloat, y: CGFloat,
               width: CGFloat, align: Alignment = .center, weight: Font.Weight = .bold,
               design: Font.Design = .rounded) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight, design: design))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.62)
            .frame(width: width, alignment: align)
            .position(x: x, y: y)
    }

    var springSky: some View {
        LinearGradient(stops: [.init(color: paper.opacity(0.7), location: 0.34),
                               .init(color: paper.opacity(0.68), location: 0.44),
                               .init(color: .clear, location: 0.56)],
                       startPoint: .leading, endPoint: .trailing)
    }

    func veil(from: CGFloat, to: CGFloat) -> some View {
        LinearGradient(stops: [.init(color: .clear, location: from / 176),
                               .init(color: paper.opacity(0.96), location: to / 176)],
                       startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
    }

    private var empty: some View {
        let centre: CGFloat = skin == .mint ? 69 : 137
        return ZStack {
            if skin != .mint { veil(from: 81, to: 122) }
            label(store.emptyTitle, 19, ink, x: 88, y: centre - 10, width: 138, weight: .heavy)
            Text(store.emptyTitle == "同步中" ? store.sourceTitle : store.note ?? "等待首次同步")
                .font(.system(size: small, weight: .medium))
                .foregroundStyle(ink.opacity(0.85))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(width: 140, height: 31)
                .position(x: 88, y: centre + 16)
        }
    }
}
