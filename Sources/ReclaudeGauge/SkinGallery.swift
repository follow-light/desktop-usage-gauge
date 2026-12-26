import AppKit
import SwiftUI

@MainActor
final class WidgetAppearance: ObservableObject {
    private let defaults: UserDefaults?
    @Published var skin: Skin {
        didSet { defaults?.set(skin.rawValue, forKey: "skin") }
    }
    @Published var size: WidgetSize {
        didSet { defaults?.set(size.rawValue, forKey: "widgetSize") }
    }
    @Published var quiet: Bool {
        didSet { defaults?.set(quiet, forKey: "quietGauge") }
    }

    init(previewing skin: Skin) {
        defaults = nil
        self.skin = skin
        size = .small
        quiet = true
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        skin = Skin.saved(in: defaults)
        size = defaults.string(forKey: "widgetSize").flatMap(WidgetSize.init(rawValue:)) ?? .small
        quiet = defaults.bool(forKey: "quietGauge")
    }
}

/// The gallery uses fixtures only. Browsing a relay layout must never read credentials
/// or trigger a refresh. All previews use the same clock and never start a timer.
enum PreviewReading: String, CaseIterable, Identifiable {
    case dual = "双窗口"
    case single = "单窗口"
    case relay = "中转余额"
    case detailed = "含模型额度"

    var id: Self { self }

    @MainActor
    func makeStore(at now: Date) -> UsageStore {
        switch self {
        case .detailed:
            return UsageStore(scenario: .tight, now: now, relayChoiceID: nil, historyFile: nil)
        case .relay:
            let store = UsageStore(now: now, provider: .cockpit, relayChoiceID: nil, historyFile: nil)
            store.receiveRelay(.init(choice: .init(id: "demo", title: "中转示例"), balance: 842,
                                     todayCost: 3.28, yesterdayCost: 2.16, unit: "USD", at: now))
            return store
        case .single, .dual:
            let store = UsageStore(now: now, provider: .recodex, relayChoiceID: nil, historyFile: nil)
            let week = RecodexReport.Limit(minutes: 10080, used: 0.32, reset: now.addingTimeInterval(4 * 86400 + 6 * 3600))
            let short = RecodexReport.Limit(minutes: 300, used: 0.61, reset: now.addingTimeInterval(7200))
            store.receive(.init(at: now, limits: self == .single ? [week] : [short, week], plan: nil))
            return store
        }
    }
}

struct SkinGallery: View {
    @ObservedObject var appearance: WidgetAppearance
    @State private var reading: PreviewReading
    private let examples: [PreviewReading: UsageStore]
    private let columns = Array(repeating: GridItem(.fixed(146), spacing: 10), count: 4)

    @MainActor
    init(appearance: WidgetAppearance, reading: PreviewReading, now: Date = Date()) {
        self.appearance = appearance
        _reading = State(initialValue: reading)
        examples = Dictionary(uniqueKeysWithValues: PreviewReading.allCases.map { ($0, $0.makeStore(at: now)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("皮肤图库").font(.title2.bold())
                Spacer()
                Text("模拟数据").font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 2) {
                    ForEach(PreviewReading.allCases) { item in
                        Button {
                            reading = item
                        } label: {
                            Text(item.rawValue)
                                .font(.system(size: 12, weight: reading == item ? .semibold : .regular))
                                .padding(.horizontal, 10)
                                .frame(height: 24)
                                .background(Color.primary.opacity(reading == item ? 0.14 : 0),
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(reading == item ? [.isSelected] : [])
                    }
                }
                .padding(3)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            }
            if let store = examples[reading] {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(Skin.allCases) { skin in
                        GalleryItem(skin: skin, store: store, selected: appearance.skin == skin) {
                            if appearance.skin != skin { appearance.skin = skin }
                        }
                    }
                    VStack(spacing: 8) {
                        ParkedBall(store: store, skin: appearance.skin)
                            .environment(\.snapshotMode, true)
                            .environment(\.colorScheme, .dark)
                            .allowsHitTesting(false)
                        Text("贴边预览").font(.callout.weight(.medium))
                        Text(appearance.skin.title).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: 146, height: 154)
                    .overlay(RoundedRectangle(cornerRadius: 15)
                        .strokeBorder(Color.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                }
            }
        }
        .padding(18)
        .frame(width: 650)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct GalleryItem: View {
    let skin: Skin
    let store: UsageStore
    let selected: Bool
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 7) {
                GaugeView(store: store, skin: skin, size: .small)
                    .environment(\.snapshotMode, true)
                    .environment(\.colorScheme, .dark)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                HStack(spacing: 4) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                    }
                    Text(skin.title).font(.system(size: 12, weight: .semibold))
                }
            }
            .frame(width: 146, height: 154)
            .background(Color.primary.opacity(hovering ? 0.10 : 0.04), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15)
                .strokeBorder(Color.accentColor.opacity(selected ? 1 : 0), lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(skin.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help((selected ? "正在使用 · " : "使用 · ") + skin.motif)
    }
}
