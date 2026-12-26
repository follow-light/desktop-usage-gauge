import SwiftUI

/// Keep the portrait or controls in the upper part of the parked instrument.
struct ThemeBall: View {
    @ObservedObject var store: UsageStore
    let skin: Skin

    private var crop: (size: CGFloat, x: CGFloat, y: CGFloat) {
        switch skin {
        case .mecha: return (83, 49, 31)
        case .eva: return (82, 12, 24)
        case .bujin: return (84, 30, 42)
        case .huolin: return (83, 26, 41)
        case .sakura: return (68, 14, 23)
        case .lavender: return (72, 43, 25)
        case .mint: return (66, 30, -6)
        default: return (60, 30, 30)
        }
    }

    var body: some View {
        let quota = store.hasReading && !store.isRelay
        let money = store.relay.map { $0.money($0.balance, compact: true) }
        let value = !store.hasReading ? "—" : quota ? Fmt.pct(store.session.used) : money ?? "—"
        let timer = !quota ? "" : store.session.idle ? Fmt.tag(store.session) : Fmt.countdown(store.session, now: store.now)
        let caption = !store.hasReading ? store.emptyTitle : !store.fresh ? "非实时" :
            store.shortTitle + (timer.isEmpty ? "" : " " + timer)
        let tint = quota && store.session.used >= 0.8 ? store.session.color : skin.themeAccent
        ZStack {
            skin.themePaper
            if let image = Artwork.image(for: skin) {
                Image(nsImage: image).resizable().interpolation(.high)
                    .frame(width: crop.size, height: crop.size).position(x: crop.x, y: crop.y)
            }
            LinearGradient(stops: [.init(color: .clear, location: 0.31),
                                   .init(color: skin.themePaper.opacity(0.97), location: 0.55),
                                   .init(color: skin.themePaper, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            Text(value).font(.system(size: quota ? 18 : 15, weight: .heavy, design: .rounded))
                .foregroundStyle(skin.themeInk).frame(width: 48).position(x: 30, y: 35)
            Text(caption).font(.system(size: 8, weight: .heavy, design: .rounded))
                .foregroundStyle(skin.themeAccent).frame(width: 38).position(x: 30, y: 48)
            Circle().strokeBorder(skin.themeInk.opacity(0.18), lineWidth: 2.5)
            if quota && store.session.used > 0 {
                Circle().inset(by: 1.5).trim(from: 0, to: store.session.used)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: ParkedBall.side, height: ParkedBall.side)
        .lineLimit(1).minimumScaleFactor(0.55)
        .monospacedDigit()
        .clipShape(Circle())
        .stale(!store.fresh && store.hasReading)
    }
}
