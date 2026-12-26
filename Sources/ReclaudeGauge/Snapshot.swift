import SwiftUI
import AppKit

/// `ReclaudeGauge --snapshot <dir>` renders one design board per scenario (for review without running the app).
@MainActor
enum Snapshot {
    static func render(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 14, minute: 32))!
        for skin in Artwork.skins where Artwork.image(for: skin) == nil {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: skin.rawValue + ".jpg"])
        }
        for skin in Skin.allCases where skin.illustratedTheme && Artwork.frame(for: skin) == nil {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: skin.rawValue + "-frame.png"])
        }
        let relay = PreviewReading.relay.makeStore(at: now)
        try save(Board(store: relay), to: dir.appendingPathComponent("relay.png"))
        let missing = UsageStore(now: now, provider: .cockpit, relayChoiceID: nil, historyFile: nil)
        missing.receiveRelay(.init(choice: .init(id: "demo", title: "中转示例"), balance: 842,
                                  todayCost: nil, yesterdayCost: nil, unit: "USD", at: now))
        try save(Board(store: missing), to: dir.appendingPathComponent("relay-balance-only.png"))
        let codex = UsageStore(now: now, provider: .recodex, relayChoiceID: nil, historyFile: nil)
        let week = RecodexReport.Limit(minutes: 10080, used: 0.32, reset: now.addingTimeInterval(4 * 86400 + 6 * 3600))
        codex.receive(.init(at: now, limits: [week], plan: nil))
        try save(Board(store: codex), to: dir.appendingPathComponent("recodex.png"))
        let usageOnly = RecodexReport.Limit(minutes: 10080, used: 1, reset: nil)
        codex.receive(.init(at: now, limits: [usageOnly], plan: nil))
        try save(Board(store: codex), to: dir.appendingPathComponent("recodex-no-reset.png"))
        let short = RecodexReport.Limit(minutes: 300, used: 0.61, reset: now.addingTimeInterval(7200))
        codex.receive(.init(at: now, limits: [short, week], plan: nil))
        try save(Board(store: codex), to: dir.appendingPathComponent("recodex-dual.png"))
        for scenario in Scenario.allCases {
            let store = UsageStore(scenario: scenario, now: now, relayChoiceID: nil, historyFile: nil)
            try save(Board(store: store), to: dir.appendingPathComponent("\(scenario.rawValue).png"))
        }
        let demo = PreviewReading.detailed.makeStore(at: now)
        for skin in Skin.allCases {
            let store = skin.illustratedTheme ? demo : codex
            try save(Board(store: store, skin: skin), to: dir.appendingPathComponent("skin-\(skin.rawValue).png"))
        }
        let preview = WidgetAppearance(previewing: .lavender)
        try save(SkinGallery(appearance: preview, reading: .dual, now: now), to: dir.appendingPathComponent("gallery.png"))
        let empty = UsageStore(now: now, provider: .recodex, relayChoiceID: nil, historyFile: nil)
        let stale = UsageStore(now: now, provider: .recodex, relayChoiceID: nil, historyFile: nil)
        stale.receive(.init(at: now.addingTimeInterval(-2000), limits: [short, week], plan: nil))
        let full = UsageStore(now: now, provider: .recodex, relayChoiceID: nil, historyFile: nil)
        full.receive(.init(at: now, limits: [usageOnly], plan: nil))
        try save(CollectionBoard(stores: [codex, relay, PreviewReading.single.makeStore(at: now)]),
             to: dir.appendingPathComponent("collection.png"))
        try save(CollectionBoard(stores: [demo, missing, full, empty, stale]),
             to: dir.appendingPathComponent("states.png"))
        let themes = Skin.allCases.filter(\.illustratedTheme)
        for (suffix, group) in [("armor", Array(themes.prefix(4))), ("soft", Array(themes.dropFirst(4)))] {
            try save(CollectionBoard(stores: [codex, demo, relay, PreviewReading.single.makeStore(at: now)],
                                     skins: group), to: dir.appendingPathComponent("themes-\(suffix).png"))
            try save(CollectionBoard(stores: [empty, stale, full, missing], skins: group),
                     to: dir.appendingPathComponent("states-\(suffix).png"))
        }
        try save(CollectionBoard(stores: [codex], skins: [.sakura, .lavender]),
                 to: dir.appendingPathComponent("portraits.png"))
        try save(ThemeBoard(store: codex), to: dir.appendingPathComponent("themes.png"))
        print("snapshots → \(dir.path)")
    }

    private static func save<V: View>(_ view: V, to url: URL) throws {
        let r = ImageRenderer(content: view
            .environment(\.colorScheme, .dark)
            .environment(\.snapshotMode, true))
        r.scale = 2
        guard let image = r.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        try png.write(to: url, options: .atomic)
    }
}

/// Large, medium, small, and the parked ball.
private struct Board: View {
    let store: UsageStore
    var skin: Skin = .mecha

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            GaugeView(store: store, skin: skin)
            GaugeView(store: store, skin: skin, size: .medium)
            GaugeView(store: store, skin: skin, size: .small)
            ParkedBall(store: store, skin: skin)
        }
        .padding(28)
        .background {
            ZStack {
                Color(red: 0.04, green: 0.05, blue: 0.08)
                RadialGradient(colors: [Color(red: 0.08, green: 0.30, blue: 0.42).opacity(0.7), .clear],
                               center: UnitPoint(x: 0.2, y: 0.0), startRadius: 0, endRadius: 420)
                RadialGradient(colors: [Color(red: 0.30, green: 0.16, blue: 0.46).opacity(0.6), .clear],
                               center: UnitPoint(x: 0.9, y: 1.0), startRadius: 0, endRadius: 380)
            }
        }
    }
}

private struct CollectionBoard: View {
    let stores: [UsageStore]
    var skins = Skin.allCases.filter { !$0.illustratedTheme }

    var body: some View {
        HStack(spacing: 24) {
            ForEach(skins) { skin in
                VStack(spacing: 20) {
                    Text(skin.title).font(.system(size: 14, weight: .semibold))
                    ForEach(stores.indices, id: \.self) { i in
                        GaugeView(store: stores[i], skin: skin)
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(28)
        .background(Color(red: 0.055, green: 0.07, blue: 0.11))
    }
}

private struct ThemeBoard: View {
    let store: UsageStore

    var body: some View {
        let skins = Skin.allCases.filter(\.illustratedTheme)
        return VStack(spacing: 20) {
            HStack(spacing: 22) {
                ForEach(skins.prefix(4)) { tile($0) }
            }
            HStack(spacing: 22) {
                ForEach(skins.dropFirst(4)) { tile($0) }
                VStack(spacing: 7) {
                    HStack(spacing: 6) {
                        ForEach(skins.prefix(3)) { ParkedBall(store: store, skin: $0) }
                    }
                    HStack(spacing: 6) {
                        ForEach(skins.dropFirst(3).prefix(3)) { ParkedBall(store: store, skin: $0) }
                    }
                    ParkedBall(store: store, skin: .mint)
                }.frame(width: 176)
            }
        }
        .padding(28)
        .background(Color(rgb: 0x101421))
    }

    private func tile(_ skin: Skin) -> some View {
        VStack(spacing: 9) {
            GaugeView(store: store, skin: skin)
            Text(skin.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
        }
    }
}
