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
    @Published var hidden = false
    var onHover: (Bool) -> Void = { _ in }
}

/// The instrument, or the ball it shrinks to while parked at an edge.
struct DockableWidget: View {
    let store: UsageStore
    @ObservedObject var dock: WidgetDock
    @ObservedObject var appearance: WidgetAppearance
    @Environment(\.accessibilityReduceMotion) private var systemQuiet

    var body: some View {
        ZStack {
            if dock.hidden {
                Color.clear
            } else if dock.ball {
                ParkedBall(store: store, skin: appearance.skin)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            } else {
                GaugeView(store: store, skin: appearance.skin, size: appearance.size)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: dock.edge == .left ? .leading : .trailing)
        .background { HoverArea { dock.onHover($0) } }
        .environment(\.quietGauge, systemQuiet || appearance.quiet)
        .transaction { transaction in
            if systemQuiet || appearance.quiet { transaction.disablesAnimations = true; transaction.animation = nil }
        }
    }
}

/// Use one AppKit menu for both the parked ball and the status item, including control-click.
private final class GaugePanel: NSPanel {
    var makeMenu: (() -> NSMenu?)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
           let view = contentView, let menu = makeMenu?() {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        } else {
            super.sendEvent(event)
        }
    }
}

/// Drag the instrument to the left or right screen edge and let go: it shrinks to a ball there.
/// Point at the ball and the instrument opens; move away and it shrinks again. Drag it off the edge to get the instrument back.
@MainActor
final class WidgetController {
    private let panel: GaugePanel
    private let appearance: WidgetAppearance
    private let dock = WidgetDock()
    private var side: CGFloat { appearance.size.side }
    private var quiet: Bool { appearance.quiet || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var centreY: CGFloat = 0
    private var quietUntil = Date.distantPast
    private var settling: DispatchWorkItem?
    private var leaveWork: DispatchWorkItem?
    private var moveObserver: NSObjectProtocol?
    private var displayObserver: NSObjectProtocol?

    private static let reach: CGFloat = 18, margin: CGFloat = 6

    init(store: UsageStore, appearance: WidgetAppearance, menu: @escaping () -> NSMenu?,
         sourceMenu: @escaping () -> Void) {
        self.appearance = appearance
        let size = NSSize(width: appearance.size.side, height: appearance.size.side)
        panel = GaugePanel(contentRect: NSRect(origin: .zero, size: size),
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
        panel.makeMenu = menu
        let host = NSHostingView(rootView: DockableWidget(store: store, dock: dock, appearance: appearance)
            .environment(\.showSourceMenu, sourceMenu))
        host.sizingOptions = []          // the window changes size under the view, not the other way round
        panel.contentView = host

        if !panel.setFrameUsingName("ReclaudeGauge.widget"), let screen = NSScreen.screens.first {
            let vf = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: vf.maxX - size.width - 24, y: vf.maxY - size.height - 24))
        }
        let d = UserDefaults.standard
        if let edge = WidgetDock.Edge(rawValue: d.string(forKey: "widgetDock") ?? "") {
            dock.edge = edge
            dock.ball = true
            centreY = d.object(forKey: "widgetDockY") != nil ? d.double(forKey: "widgetDockY") : panel.frame.midY
        }
        panel.setFrameAutosaveName("ReclaudeGauge.widget")
        fitDisplay()
        panel.orderFrontRegardless()

        dock.onHover = { [weak self] inside in self?.hover(inside) }
        let center = NotificationCenter.default
        moveObserver = center.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.moved() }
        }
        displayObserver = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitDisplay() }
        }
    }

    var isVisible: Bool { panel.isVisible }

    func setVisible(_ visible: Bool) {
        // Drop the sweep and face while only the menu bar needs to update.
        dock.hidden = !visible
        if visible {
            panel.orderFrontRegardless()
        } else {
            if let edge = dock.edge, !dock.ball { collapse(edge, y: centreY) }
            panel.orderOut(nil)
        }
    }

    func resize(to size: WidgetSize) {
        guard size != appearance.size else { return }
        appearance.size = size
        guard !dock.ball, let vf = area else { return }
        let old = panel.frame
        let target = frame(ball: false) ?? Self.fittedFrame(side: size.side, topRight: NSPoint(x: old.maxX, y: old.maxY), in: vf)
        move(to: target)
    }

    static func fittedFrame(side: CGFloat, topRight: NSPoint, in area: NSRect) -> NSRect {
        NSRect(x: min(max(area.minX, topRight.x - side), area.maxX - side),
               y: min(max(area.minY, topRight.y - side), area.maxY - side),
               width: side, height: side)
    }

    /// Keep the saved corner when an external display disappears or its usable area changes.
    private func fitDisplay() {
        guard let vf = area else { return }
        settling?.cancel()
        settling = nil
        let corner = NSPoint(x: panel.frame.maxX, y: panel.frame.maxY)
        let target = frame(ball: dock.ball) ?? Self.fittedFrame(side: side, topRight: corner, in: vf)
        guard target != panel.frame else { return }
        quietUntil = Date().addingTimeInterval(0.05)
        panel.setFrame(target, display: panel.isVisible)
    }

    func resetPosition() {
        guard let vf = NSScreen.screens.first?.visibleFrame else { return }
        settling?.cancel()
        settling = nil
        leaveWork?.cancel()
        dock.ball = false
        dock.edge = nil
        UserDefaults.standard.removeObject(forKey: "widgetDock")
        UserDefaults.standard.removeObject(forKey: "widgetDockY")
        move(to: Self.fittedFrame(side: side, topRight: NSPoint(x: vf.maxX - 24, y: vf.maxY - 24), in: vf))
        setVisible(true)
    }

    func close() {
        settling?.cancel()
        leaveWork?.cancel()
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        panel.orderOut(nil)
    }

    // MARK: Docking

    private var area: NSRect? { (panel.screen ?? NSScreen.screens.first)?.visibleFrame }

    private func frame(ball: Bool) -> NSRect? {
        guard let vf = area, let edge = dock.edge else { return nil }
        let d = ball ? ParkedBall.side : side, m = Self.margin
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
        leaveWork?.cancel(); leaveWork = nil
        centreY = y
        UserDefaults.standard.set(edge.rawValue, forKey: "widgetDock")
        UserDefaults.standard.set(Double(y), forKey: "widgetDockY")
        withAnimation(quiet ? nil : .easeOut(duration: 0.2)) {
            dock.edge = edge
            dock.ball = true
        }
        if let f = frame(ball: true) { move(to: f) }
    }

    private func hover(_ inside: Bool) {
        leaveWork?.cancel()
        guard let edge = dock.edge else { return }
        if inside && dock.ball && !dock.hidden {
            withAnimation(quiet ? nil : .easeOut(duration: 0.2)) { dock.ball = false }
            if let f = frame(ball: false) { move(to: f) }
        } else if !inside && !dock.ball {
            // Tracking areas are recreated during a resize. Re-check the pointer once
            // the animation finishes, and defer again only while the user is dragging.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.dock.edge == edge, !self.dock.ball else { return }
                if Date() < self.quietUntil || NSEvent.pressedMouseButtons != 0 || self.settling != nil {
                    self.hover(false)
                } else if !self.panel.frame.contains(NSEvent.mouseLocation) {
                    self.collapse(edge, y: self.centreY)
                }
            }
            leaveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        }
    }

    private func release() {
        leaveWork?.cancel(); leaveWork = nil
        UserDefaults.standard.removeObject(forKey: "widgetDock")
        let wasBall = dock.ball
        withAnimation(quiet ? nil : .easeOut(duration: 0.2)) {
            dock.edge = nil
            dock.ball = false
        }
        if wasBall {
            let f = panel.frame
            if let vf = area {
                move(to: Self.fittedFrame(side: side, topRight: NSPoint(x: f.midX + side / 2, y: f.midY + side / 2), in: vf))
            }
        }
    }

    private func move(to f: NSRect) {
        quietUntil = Date().addingTimeInterval(quiet ? 0.05 : 0.35)
        if quiet {
            panel.setFrame(f, display: true)
            panel.invalidateShadow()
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(f, display: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.panel.invalidateShadow() }
    }
}
