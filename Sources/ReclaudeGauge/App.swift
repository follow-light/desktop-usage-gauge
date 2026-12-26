import AppKit
import SwiftUI
import ServiceManagement
import Combine

@main
struct Main {
    static func main() {
        // Always show the Mac's own time zone. A TZ variable inherited from whatever launched us
        // (a terminal, another tool) must not move every clock on the dial.
        unsetenv("TZ")
        tzset()
        NSTimeZone.resetSystemTimeZone()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private lazy var store = UsageStore(provider: .initial())
    private var statusItem: NSStatusItem!
    private var widget: WidgetController?

    private lazy var appearance = WidgetAppearance()
    private var gallery: NSWindow?
    private var statusUpdates: AnyCancellable?
    private lazy var showMenuValue = UserDefaults.standard.bool(forKey: "menuValue")

    func applicationDidFinishLaunching(_ note: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot") {
            let dir = i + 1 < args.count ? args[i + 1] : "snapshots"
            do {
                try Snapshot.render(to: URL(fileURLWithPath: dir))
            } catch {
                fputs("快照导出失败 \(error)\n", stderr)
                exit(EXIT_FAILURE)
            }
            NSApp.terminate(nil)
            return
        }
        // Shares the live reader but leaves the running gauge, preferences and history alone.
        if args.contains("--parse-codex") || args.contains("--parse-recodex") {
            Task {
                do {
                    let report = try await RecodexSource().read()
                    let now = Date()
                    let title = report.plan.map { "Codex · " + $0 } ?? "Codex"
                    print("\(title) · 采样 \(Fmt.dayClock(report.at, now: now))")
                    let limits = report.active(at: now)
                    if limits.isEmpty { print("窗口已结束，等待新用量") }
                    for limit in limits {
                        let reset = limit.reset.map { Fmt.resetTime($0, now: now) } ?? "未提供重置时间"
                        print("\(limit.minutes) min", Fmt.pct(limit.used), reset)
                    }
                } catch { print((error as? SourceError)?.message ?? error.localizedDescription) }
                NSApp.terminate(nil)
            }
            return
        }
        if args.contains("--parse-relay") {
            Task {
                do {
                    let report = try await RelaySource().read(id: RelaySource.automaticID)
                    print("当前中转 · \(report.choice.title)")
                    print("\(report.balanceTitle) · \(report.money(report.balance))")
                    print("\(report.todayTitle) · \(report.money(report.todayCost))")
                    print("\(report.yesterdayTitle) · \(report.money(report.yesterdayCost))")
                } catch { print((error as? SourceError)?.message ?? (error as? RelayHTTPError)?.errorDescription ?? "中转连接失败") }
                NSApp.terminate(nil)
            }
            return
        }
        // Debug aid: check a reclaude usage.json parses (defaults to the selected account's file).
        if let i = args.firstIndex(of: "--parse-usage") {
            do {
                let path: URL
                if i + 1 < args.count { path = URL(fileURLWithPath: args[i + 1]) }
                else if let account = ReclaudeSource.currentAccount() { path = ReclaudeSource.usageFile(for: account) }
                else { throw SourceError.noAccount }
                let r = try ReclaudeSource.parse(Data(contentsOf: path))
                var rows = [("5h", r.session), ("7d", r.weekly)]
                rows += r.models.map { ($0.name, $0.window) }
                for (name, w) in rows {
                    print(name, Fmt.pct(w.used), w.resetsAt.map { Fmt.resetTime($0, now: Date()) } ?? "idle")
                }
            } catch { print("parse failed:", (error as? SourceError)?.message ?? "\(error)") }
            NSApp.terminate(nil)
            return
        }
        // Dry-run a config: parse it and read every command / file metric once, printing what the dial would show.
        if let i = args.firstIndex(of: "--check-config"), i + 1 < args.count {
            Task {
                do {
                    let config = try MeterConfig.load(from: URL(fileURLWithPath: args[i + 1]))
                    for m in config.metrics {
                        if m.isReclaude { print(m.name, "·", m.window, "· reclaude 来源，运行时读取"); continue }
                        do {
                            let (w, _) = try await ExternalSource.read(m)
                            print(m.name, "·", m.window, "·", Fmt.pct(w.used), "·",
                                  w.resetsAt.map { Fmt.resetTime($0, now: Date()) } ?? (w.used == 0 ? "未开窗" : "重置时间未知"))
                        } catch {
                            print(m.name, "· 失败：", (error as? SourceError)?.message ?? "\(error)")
                        }
                    }
                } catch { print("配置文件有误：", error.localizedDescription) }
                NSApp.terminate(nil)
            }
            return
        }
        retireOlderInstances()

        if let i = args.firstIndex(of: "--demo") {
            let name = i + 1 < args.count ? args[i + 1] : ""
            store.apply(Scenario(rawValue: name) ?? .tight)
        }

        if args.contains("--relay") { store.selectRelay(RelaySource.automaticID) }

        store.start()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let img = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent", accessibilityDescription: "用量仪表")
            img?.isTemplate = true
            button.image = img
            button.target = self
            button.action = #selector(showMenu)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        widget = WidgetController(store: store, appearance: appearance,
                                  menu: { [weak self] in self?.makeMenu() },
                                  sourceMenu: { [weak self] in self?.sourceMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) })
        statusUpdates = store.objectWillChange
            .debounce(for: .milliseconds(40), scheduler: RunLoop.main)
            .sink { [weak self] in self?.updateStatus() }
        updateStatus()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let widget { widget.close(); store.stop() }
    }

    /// Only one instrument on screen: the newest launch wins and asks every other copy to quit —
    /// the packaged app and a `swift run` build alike. Debug tools (--snapshot etc.) never get here.
    private func retireOlderInstances() {
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.processIdentifier != me {
            // Includes the pre-rename build (ClaudeMeter), which would otherwise draw a second dial.
            let isMeter = app.bundleIdentifier.map { ["local.reclaude-gauge", "local.claudemeter"].contains($0) }
                ?? ["ReclaudeGauge", "ClaudeMeter"].contains(app.executableURL?.lastPathComponent ?? "")
            guard isMeter else { continue }
            if !app.terminate() { kill(app.processIdentifier, SIGTERM) }
        }
    }

    private func updateStatus() {
        guard let button = statusItem?.button else { return }
        let visible = showMenuValue || widget?.isVisible == false
        let text = visible ? " " + store.menuValue : ""
        if button.title != text {
            statusItem.length = visible ? NSStatusItem.variableLength : NSStatusItem.squareLength
            button.imagePosition = visible ? .imageLeading : .imageOnly
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            button.title = text
        }
        let help = store.helpText
        if button.toolTip != help { button.toolTip = help }
    }

    @objc private func showMenu() {
        guard let button = statusItem.button else { return }
        makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    private func sourceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: "用量来源"))
        for provider in UsageProvider.allCases {
            let item = NSMenuItem(title: provider.title, action: #selector(pickProvider(_:)), keyEquivalent: "")
            item.representedObject = provider.rawValue
            item.target = self
            item.state = store.scenario == nil && store.provider == provider ? .on : .off
            menu.addItem(item)
        }
        let automatic = RelayChoice(id: RelaySource.automaticID, title: "自动跟随当前 Codex")
        let selectedRelay = store.relayChoiceID ?? RelaySource.automaticID
        menu.addItem(submenu("中转账户", ([automatic] + store.relayChoices).map {
            ($0.title, $0.id, $0.id == selectedRelay)
        }, action: #selector(pickRelay(_:))))
        return menu
    }

    private func makeMenu() -> NSMenu {
        let menu = sourceMenu()
        func command(_ title: String, _ action: Selector, key: String = "", on: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        func detail(_ text: String) {
            menu.addItem(NSMenuItem(title: text, action: nil, keyEquivalent: ""))
        }
        if store.scenario == nil {
            let info = [store.sourceTitle, store.account ?? store.planName,
                        store.lastSync.map { "同步于 " + Fmt.dayClock($0, now: store.now) }]
            menu.addItem(.sectionHeader(title: info.compactMap { $0 }.joined(separator: " · ")))
            if store.isRelay, let relay = store.relay {
                detail("\(relay.balanceTitle)   \(relay.money(relay.balance))")
                detail("\(relay.todayTitle)   \(relay.money(relay.todayCost))")
                detail("\(relay.yesterdayTitle)   \(relay.money(relay.yesterdayCost))")
                if relay.unit.isEmpty { detail("服务商未说明金额单位") }
                if let tokens = relay.todayTokens { detail("今日 Token   \(String(format: "%.0f", tokens))") }
                if let requests = relay.todayRequests { detail("今日请求   \(String(format: "%.0f", requests))") }
            } else if store.hasReading {
                for w in store.hasSecondary ? [store.session, store.weekly] : [store.session] {
                    let reset = w.idle ? "" : " · \(Fmt.resetTime(w.resetsAt, now: store.now)) 重置"
                    detail("\(Fmt.tag(w))   已用 \(Fmt.pct(w.used)) · 剩余 \(Fmt.remainingPct(used: w.used))\(reset)")
                }
            }
        }
        if let note = store.note {
            detail(note)
        }
        if store.scenario == nil { command("立即刷新", #selector(refreshNow), key: "r") }
        if store.hasReading { command("复制用量摘要", #selector(copySummary), key: "c") }
        menu.addItem(.separator())
        command("皮肤图库…", #selector(showGallery), key: "g")
        menu.addItem(submenu("快速换肤", Skin.allCases.map { ($0.title, $0.rawValue, $0 == appearance.skin) },
                             action: #selector(pickSkin(_:))))
        menu.addItem(submenu("仪表大小", WidgetSize.allCases.map { ($0.title, $0.rawValue, $0 == appearance.size) },
                             action: #selector(pickSize(_:))))
        command("减少动效", #selector(toggleQuiet), on: appearance.quiet)
        command("菜单栏显示读数", #selector(toggleMenuValue), on: showMenuValue)
        command(widget?.isVisible == true ? "隐藏桌面仪表" : "显示桌面仪表", #selector(toggleWidget))
        command("移回主屏右上角", #selector(resetPosition))
        // Demo data only comes from `--demo`; the menu just offers the way back.
        if let sc = store.scenario {
            let item = NSMenuItem(title: "演示中（\(sc.title)）· 回到实时数据", action: #selector(pickScenario(_:)), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let rec = NSMenuItem(title: "打开 \(store.provider.title) 数据目录", action: #selector(openData), keyEquivalent: "")
        rec.target = self
        menu.addItem(rec)
        let conf = NSMenuItem(title: "打开配置文件", action: #selector(openConfig), keyEquivalent: ",")
        conf.target = self
        menu.addItem(conf)
        if Bundle.main.bundlePath.hasSuffix(".app") {
            let item = NSMenuItem(title: "开机启动", action: #selector(toggleLoginItem), keyEquivalent: "")
            item.target = self
            item.state = SMAppService.mainApp.status == .enabled ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        return menu
    }

    @objc private func copySummary() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(store.summary, forType: .string)
    }

    @objc private func toggleQuiet() { appearance.quiet.toggle() }

    @objc private func toggleMenuValue() {
        showMenuValue.toggle()
        UserDefaults.standard.set(showMenuValue, forKey: "menuValue")
        updateStatus()
    }

    @objc private func toggleWidget() {
        widget?.setVisible(widget?.isVisible != true)
        updateStatus()
    }

    @objc private func resetPosition() {
        widget?.resetPosition()
        updateStatus()
    }

    @objc private func showGallery() {
        if gallery?.isVisible != true && gallery?.isMiniaturized != true {
            let reading: PreviewReading = store.isRelay ? .relay : store.singleLimit ? .single
                : store.models.isEmpty ? .dual : .detailed
            let controller = NSHostingController(rootView: SkinGallery(appearance: appearance, reading: reading))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(controller.view.fittingSize)
            window.title = "Reclaude Gauge"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            gallery = window
        }
        NSApp.activate()
        if gallery?.isMiniaturized == true { gallery?.deminiaturize(nil) }
        gallery?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Drop the 11 previews and fixture stores as soon as the gallery closes.
        if let window = notification.object as? NSWindow, window === gallery { gallery = nil }
    }

    @objc private func pickScenario(_ sender: NSMenuItem) {
        store.apply((sender.representedObject as? String).flatMap(Scenario.init(rawValue:)))
    }

    @objc private func pickProvider(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let provider = UsageProvider(rawValue: raw) {
            store.select(provider)
        }
    }

    private func submenu(_ title: String, _ options: [(title: String, raw: String, on: Bool)], action: Selector) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for o in options {
            let item = NSMenuItem(title: o.title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = o.raw
            item.state = o.on ? .on : .off
            sub.addItem(item)
        }
        parent.submenu = sub
        return parent
    }

    @objc private func pickSkin(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let s = Skin(rawValue: raw) { appearance.skin = s }
    }

    @objc private func pickSize(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let s = WidgetSize(rawValue: raw) { widget?.resize(to: s) }
    }

    @objc private func pickRelay(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { store.selectRelay(id) }
    }

    @objc private func refreshNow() { store.refresh(forceRelay: true, forceScan: true) }

    /// Edits are picked up within a few seconds of saving; no restart needed.
    @objc private func openConfig() {
        MeterConfig.createIfMissing()
        NSWorkspace.shared.open(MeterConfig.url)
    }

    @objc private func openData() {
        NSWorkspace.shared.open(store.provider.directory)
    }

    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSSound.beep()
        }
    }
}
