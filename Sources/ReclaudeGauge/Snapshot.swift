import SwiftUI
import AppKit

/// `ReclaudeGauge --snapshot <dir>` renders one design board per scenario (for review without running the app).
@MainActor
enum Snapshot {
    static func render(to dir: URL) {
        Skin.current = .mecha
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        let codex = UsageStore(now: now, provider: .recodex, historyFile: nil)
        let week = RecodexReport.Limit(minutes: 10080, used: 0.32, reset: now.addingTimeInterval(4 * 86400 + 6 * 3600))
        codex.receive(.init(at: now, limits: [week], plan: nil))
        save(Board(store: codex), to: dir.appendingPathComponent("recodex.png"))
        let usageOnly = RecodexReport.Limit(minutes: 10080, used: 1, reset: nil)
        codex.receive(.init(at: now, limits: [usageOnly], plan: nil))
        save(Board(store: codex), to: dir.appendingPathComponent("recodex-no-reset.png"))
        let short = RecodexReport.Limit(minutes: 300, used: 0.61, reset: now.addingTimeInterval(7200))
        codex.receive(.init(at: now, limits: [short, week], plan: nil))
        save(Board(store: codex), to: dir.appendingPathComponent("recodex-dual.png"))
        for scenario in Scenario.allCases {
            let store = UsageStore(scenario: scenario)
            save(Board(store: store), to: dir.appendingPathComponent("\(scenario.rawValue).png"))
        }
        // Every other skin, on one scenario.
        for skin in Skin.allCases where skin != .mecha {
            Skin.current = skin
            save(Board(store: UsageStore(scenario: .tight)), to: dir.appendingPathComponent("skin-\(skin.rawValue).png"))
        }
        print("snapshots → \(dir.path)")
    }

    private static func save<V: View>(_ view: V, to url: URL) {
        let r = ImageRenderer(content: view
            .environment(\.colorScheme, .dark)
            .environment(\.snapshotMode, true))
        r.scale = 2
        guard let img = r.nsImage,
              let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }
}

/// Large, medium, small, and the parked ball.
private struct Board: View {
    let store: UsageStore

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            TechGaugeView(store: store)
            TechGaugeView(store: store, size: .medium)
            TechGaugeView(store: store, size: .small)
            TechBall(store: store)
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
