import SwiftUI
import AppKit

enum WidgetSize: String, CaseIterable {
    case small, medium, large

    var side: CGFloat {
        switch self {
        case .small: return 108
        case .medium: return 140
        case .large: return 176
        }
    }
    var scale: CGFloat { side / 176 }
    var compact: Bool { self == .small }

    var title: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }
}

@MainActor
final class WidgetDock: ObservableObject {
    enum Edge: String { case left, right }
    @Published var edge: Edge?
    @Published var ball = false
    var onHover: (Bool) -> Void = { _ in }
}

/// The instrument, or the ball it shrinks to while parked at an edge.
struct DockableWidget: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var dock: WidgetDock
    var size: WidgetSize

    var body: some View {
        ZStack {
            if dock.ball {
                TechBall(store: store)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            } else {
                TechGaugeView(store: store, size: size)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: dock.edge == .left ? .leading : .trailing)
        .background { HoverArea { dock.onHover($0) } }
        .contextMenu {
            ForEach(UsageProvider.allCases, id: \.self) { provider in
                Button {
                    store.select(provider)
                } label: {
                    if store.provider == provider && store.scenario == nil {
                        Label(provider.title, systemImage: "checkmark")
                    } else {
                        Text(provider.title)
                    }
                }
            }
            Divider()
            Button("立即刷新") { store.refresh() }
        }
    }
}

/// Drag the instrument to the left or right screen edge and let go: it shrinks to a ball there.
/// Point at the ball and the instrument opens; move away and it shrinks again. Drag it off the edge to get the instrument back.
@MainActor
final class WidgetController {
    private let panel: NSPanel
    private let dock = WidgetDock()
    private let side: CGFloat
    private var centreY: CGFloat = 0
    private var quietUntil = Date.distantPast
    private var settling: DispatchWorkItem?
    private var watch: Timer?
    private var observer: NSObjectProtocol?

    private static let reach: CGFloat = 18, margin: CGFloat = 6

    init(store: UsageStore, size widgetSize: WidgetSize) {
        side = widgetSize.side
        let size = NSSize(width: side, height: side)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Always there: above other apps' windows, on every Space, and over full-screen apps too.
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: DockableWidget(store: store, dock: dock, size: widgetSize))
        host.sizingOptions = []          // the window changes size under the view, not the other way round
        panel.contentView = host

        if panel.setFrameUsingName("ReclaudeGauge.widget") {
            // Saved at another size: keep the top-right corner where the user left it.
            let old = panel.frame
            panel.setFrame(NSRect(x: old.maxX - size.width, y: old.maxY - size.height,
                                  width: size.width, height: size.height), display: false)
        } else if let screen = NSScreen.main {
            let vf = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: vf.maxX - size.width - 24, y: vf.maxY - size.height - 24))
        }
        let d = UserDefaults.standard
        if let edge = WidgetDock.Edge(rawValue: d.string(forKey: "widgetDock") ?? "") {
            dock.edge = edge
            dock.ball = true
            centreY = d.object(forKey: "widgetDockY") != nil ? d.double(forKey: "widgetDockY") : panel.frame.midY
            if let f = frame(ball: true) { panel.setFrame(f, display: false) }
        }
        panel.setFrameAutosaveName("ReclaudeGauge.widget")
        panel.orderFrontRegardless()

        dock.onHover = { [weak self] inside in if inside { self?.peek() } }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.moved() }
        }
    }

    func close() {
        settling?.cancel()
        watch?.invalidate()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        panel.orderOut(nil)
    }

    // MARK: Docking

    private var area: NSRect? { (panel.screen ?? NSScreen.main)?.visibleFrame }

    private func frame(ball: Bool) -> NSRect? {
        guard let vf = area, let edge = dock.edge else { return nil }
        let d = ball ? TechBall.side : side, m = Self.margin
        let x = edge == .left ? vf.minX + m : vf.maxX - m - d
        let y = min(max(centreY - d / 2, vf.minY + m), vf.maxY - m - d)
        return NSRect(x: x, y: y, width: d, height: d)
    }

    private func moved() {
        guard Date() > quietUntil else { return }      // our own resize, not a drag
        settleSoon()
    }

    private func settleSoon() {
        settling?.cancel()
        settling = nil
        let work = DispatchWorkItem { [weak self] in self?.settle() }
        settling = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// The drag has ended: park at an edge if it was dropped there, otherwise be a dial.
    private func settle() {
        guard NSEvent.pressedMouseButtons == 0 else { return settleSoon() }
        settling = nil
        guard let vf = area else { return }
        let f = panel.frame
        if f.minX - vf.minX < Self.reach {
            collapse(.left, y: f.midY)
        } else if vf.maxX - f.maxX < Self.reach {
            collapse(.right, y: f.midY)
        } else if dock.edge != nil {
            release()
        }
    }

    private func collapse(_ edge: WidgetDock.Edge, y: CGFloat) {
        watch?.invalidate(); watch = nil
        centreY = y
        UserDefaults.standard.set(edge.rawValue, forKey: "widgetDock")
        UserDefaults.standard.set(Double(y), forKey: "widgetDockY")
        withAnimation(.easeOut(duration: 0.2)) {
            dock.edge = edge
            dock.ball = true
        }
        if let f = frame(ball: true) { move(to: f) }
    }

    private func peek() {
        guard dock.edge != nil, dock.ball else { return }
        withAnimation(.easeOut(duration: 0.2)) { dock.ball = false }
        if let f = frame(ball: false) { move(to: f) }
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.leaveCheck() }
        }
    }

    private func leaveCheck() {
        guard let edge = dock.edge, !dock.ball else { watch?.invalidate(); watch = nil; return }
        guard Date() > quietUntil, NSEvent.pressedMouseButtons == 0, settling == nil,
              !panel.frame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) else { return }
        collapse(edge, y: centreY)
    }

    private func release() {
        watch?.invalidate(); watch = nil
        UserDefaults.standard.removeObject(forKey: "widgetDock")
        let wasBall = dock.ball
        withAnimation(.easeOut(duration: 0.2)) {
            dock.edge = nil
            dock.ball = false
        }
        if wasBall {
            let f = panel.frame
            move(to: NSRect(x: f.midX - side / 2, y: f.midY - side / 2, width: side, height: side))
        }
    }

    private func move(to f: NSRect) {
        quietUntil = Date().addingTimeInterval(0.45)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(f, display: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.panel.invalidateShadow() }
    }
}
