import SwiftUI
import AppKit

/// SwiftPM and the signed app put their resources in different bundles. Resolve each
/// image once, keeping only the 3× widget assets in memory, never the original artwork.
@MainActor
enum Artwork {
    static let skins = Skin.allCases.filter { $0 != .focus }
    private static var images: [String: NSImage] = [:]

    static func image(for skin: Skin) -> NSImage? {
        guard skins.contains(skin) else { return nil }
        return asset(skin.rawValue, extension: "jpg")
    }

    static func frame(for skin: Skin) -> NSImage? {
        guard skin.illustratedTheme else { return nil }
        return asset(skin.rawValue + "-frame", extension: "png")
    }

    private static func asset(_ name: String, extension ext: String) -> NSImage? {
        if let cached = images[name] { return cached }
        let url: URL?
        if Bundle.main.bundleURL.pathExtension == "app" {
            url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Artwork")
        } else {
            url = Bundle.module.url(forResource: name, withExtension: ext)
        }
        guard let url, let image = NSImage(contentsOf: url) else { return nil }
        images[name] = image
        return image
    }
}

/// Avoid an identity transform that would resample the full-size artwork and fine type.
private struct DesignScale: ViewModifier {
    let scale: CGFloat
    @ViewBuilder func body(content: Content) -> some View {
        if scale == 1 { content } else { content.scaleEffect(scale) }
    }
}

/// The same entry points are used by the desktop, gallery and snapshot exporter.
struct GaugeView: View {
    @ObservedObject var store: UsageStore
    var skin: Skin
    var size: WidgetSize = .large

    var body: some View {
        let summary = store.helpText
        Group {
            if skin.illustratedTheme {
                ThemeFace(store: store, skin: skin, compact: size.compact)
            } else {
                ArtFace(store: store, skin: skin, compact: size.compact)
            }
        }
        .frame(width: 176, height: 176)
        .modifier(DesignScale(scale: size.scale))
        .frame(width: size.side, height: size.side)
        .help(summary)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(summary)
    }
}

struct ParkedBall: View {
    @ObservedObject var store: UsageStore
    var skin: Skin
    static let side: CGFloat = 60

    var body: some View {
        let summary = store.helpText
        Group {
            if skin.illustratedTheme {
                ThemeBall(store: store, skin: skin)
            } else {
                ArtBall(store: store, skin: skin)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .help(summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
    }
}

extension UsageStore {
    var shortTitle: String {
        if scenario != nil { return "演示" }
        switch provider {
        case .recodex: return "CODEX"
        case .reclaude: return "CLAUDE"
        case .cockpit: return "中转"
        }
    }

    var menuValue: String {
        guard hasReading else { return "—" }
        let value = isRelay ? relay.map { $0.money($0.balance, compact: true) } ?? "—" : Fmt.pct(session.used)
        return fresh ? value : value + " !"
    }

    /// No account names, keys or URLs in the text that can be copied to the clipboard.
    var summary: String {
        var lines = [sourceTitle]
        if isRelay, let relay {
            lines.append("\(relay.balanceTitle) \(relay.money(relay.balance))")
            lines.append("\(relay.todayTitle) \(relay.money(relay.todayCost)) · \(relay.yesterdayTitle) \(relay.money(relay.yesterdayCost))")
        } else if hasReading {
            func describe(_ w: UsageWindow, name: String) -> String {
                let quota = "\(name) 已用 \(Fmt.pct(w.used)) · 剩余 \(Fmt.remainingPct(used: w.used))"
                guard !w.idle else { return quota + (provider == .reclaude && w.used == 0 ? " · 未开窗" : " · 重置时间未知") }
                return quota + " · \(Fmt.resetTime(w.resetsAt, now: now)) 重置（\(Fmt.countdown(w, now: now))）"
            }
            lines.append(describe(session, name: Fmt.tag(session)))
            if fresh, session.used < 1, session.tone(at: now) != .calm, let dry = session.dryDate(at: now) {
                lines.append("预计 \(Fmt.dayClock(dry, now: now)) 用完")
            }
            if hasSecondary { lines.append(describe(weekly, name: Fmt.tag(weekly))) }
            if let today { lines.append("今日 " + today.label) }
            for model in models { lines.append(describe(model.window, name: model.name)) }
        }
        if !fresh, hasReading { lines.append("非实时读数") }
        if let lastSync { lines.append("上次同步 " + Fmt.dayClock(lastSync, now: now)) }
        return lines.joined(separator: "\n")
    }

    var helpText: String {
        if let note { return note + (hasReading ? "\n" + summary : "") }
        return summary
    }

    var emptyTitle: String {
        if note?.hasPrefix("正在") == true { return "同步中" }
        if isRelay { return "余额不可用" }
        return note?.contains("窗口已结束") == true ? "窗口已结束" : "等待用量"
    }
}

extension DayBudget {
    var label: String {
        let left = budget - used
        if abs(left) < 0.005 { return "已用完" }
        return (left > 0 ? "剩 " : "超 ") + Fmt.pct(abs(left))
    }
}

private struct SourceMenuKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var showSourceMenu: () -> Void {
        get { self[SourceMenuKey.self] }
        set { self[SourceMenuKey.self] = newValue }
    }
}

/// Let the user choose the destination directly. Cycling through relay mode would
/// make a network request even when the user only wants to see Reclaude.
struct SourceButton: View {
    @ObservedObject var store: UsageStore
    var foreground: Color
    var background: Color = .clear
    var compact = false
    @Environment(\.showSourceMenu) private var showMenu
    @State private var hovering = false

    var body: some View {
        Button(action: showMenu) {
            HStack(spacing: compact ? 2 : 4) {
                Circle().fill(store.fresh ? Color(red: 0.2, green: 0.82, blue: 0.56) : foreground.opacity(0.5))
                    .frame(width: compact ? 4 : 5, height: compact ? 4 : 5)
                Text(store.shortTitle)
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .heavy, design: .rounded))
                    .tracking(compact ? 0.3 : 0.6)
                if !store.fresh && store.hasReading {
                    Image(systemName: "clock.badge.exclamationmark").font(.system(size: compact ? 8 : 10, weight: .bold))
                } else {
                    Image(systemName: "chevron.down").font(.system(size: compact ? 6 : 8, weight: .heavy))
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 3 : 6)
            .frame(height: compact ? 14 : 18)
            .background(background, in: RoundedRectangle(cornerRadius: compact ? 2 : 7))
            .background(foreground.opacity(hovering ? 0.14 : 0), in: RoundedRectangle(cornerRadius: compact ? 2 : 7))
            .frame(minWidth: 64, minHeight: compact ? 20 : 25)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("用量来源 \(store.sourceTitle)，点击选择来源")
        .help("选择用量来源")
    }
}
