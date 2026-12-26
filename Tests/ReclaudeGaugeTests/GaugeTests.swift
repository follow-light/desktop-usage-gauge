import Combine
import SwiftUI
import XCTest
@testable import ReclaudeGauge

final class GaugeTests: XCTestCase {
    private var root: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Gauge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testCountdownDoesNotEndEarly() {
        XCTAssertEqual(Fmt.left(-1), "0m")
        XCTAssertEqual(Fmt.left(0), "0m")
        XCTAssertEqual(Fmt.left(0.1), "<1m")
        XCTAssertEqual(Fmt.left(59.9), "<1m")
        XCTAssertEqual(Fmt.left(60), "1m")
        XCTAssertEqual(Fmt.left(60.1), "2m")
        XCTAssertEqual(Fmt.left(3601), "1h01")
        XCTAssertEqual(Fmt.span(86_400), "1d 0h")
        let idle = UsageWindow(used: 0.26, resetsAt: now, length: 300, idle: true)
        XCTAssertEqual(idle.remaining(at: now.addingTimeInterval(900)), 300)
        XCTAssertEqual(idle.elapsed(at: now), 0)
        XCTAssertNil(idle.dryDate(at: now))
    }

    @MainActor
    func testReclaudeUsesExactResetInstantForUsageAndHistory() async throws {
        let sampleAt = now
        let reset = now.addingTimeInterval(20.7)
        let history = root.appendingPathComponent("history.json")
        let sample = UsageReading(session: .init(used: 0.62, resetsAt: reset),
                                  weekly: .init(used: 0.31, resetsAt: now.addingTimeInterval(10000)))
        let store = UsageStore(now: now, relayChoiceID: nil, readClaude: { ("sample", sample, sampleAt) },
                               historyFile: history)
        store.refresh()
        await store.refreshTask?.value
        XCTAssertEqual(store.session.used, 0.62)
        XCTAssertEqual(store.session.resetsAt, reset)
        XCTAssertEqual(Fmt.countdown(store.session, now: now), "<1m")
        XCTAssertEqual(History.load(from: history).logs["reclaude:five_hour|5 小时"]?.resetsAt, reset)
        XCTAssertFalse(store.advanceClock(to: reset.addingTimeInterval(-0.1)))
        XCTAssertTrue(store.advanceClock(to: reset))
        XCTAssertTrue(store.session.idle)
        XCTAssertEqual(store.session.used, 0)
        XCTAssertEqual(Fmt.resetTime(now.addingTimeInterval(59.7)), Fmt.clock(now.addingTimeInterval(60)))
        XCTAssertEqual(Fmt.resetTime(now.addingTimeInterval(42)), Fmt.clock(now))
    }

    func testProjectionUsesTheSameRecentRateForTheArcAndTime() throws {
        let length = 18000.0
        let start = now.addingTimeInterval(-7200)
        var window = UsageWindow(used: 0.61, resetsAt: start.addingTimeInterval(length), length: length)
        window.samples = [CGPoint(x: 0.30, y: 0.40), CGPoint(x: 0.40, y: 0.61)]
        let dry = try XCTUnwrap(window.dryDate(at: now))
        let fraction = try XCTUnwrap(window.dryPoint(at: now))
        XCTAssertEqual(dry.timeIntervalSince(now), 0.39 * 1800 / 0.21, accuracy: 0.01)
        XCTAssertEqual(fraction, dry.timeIntervalSince(start) / length, accuracy: 0.00001)
        window.samples[0].y = 0.61
        XCTAssertNil(window.dryDate(at: now))
        XCTAssertNil(window.dryPoint(at: now))
        window.idle = true
        window.used = 1
        XCTAssertNil(window.dryPoint(at: now))
    }

    func testValidateUnrenderableConfig() throws {
        try MeterConfig.standard.validate()
        for raw in ["1e309h", "nanm", "0m", "-5h", "1y", "0.5m", "720w"] {
            XCTAssertNil(MeterConfig.length(raw), raw)
        }
        XCTAssertEqual(MeterConfig.length(" 2W "), 14 * 86400)
        for level in [-1.0, 101, .nan] {
            var broken = MeterConfig.standard
            broken.critical = level
            XCTAssertThrowsError(try broken.validate())
        }
        var broken = MeterConfig.standard
        broken.metrics[0].window = "wrong"
        XCTAssertThrowsError(try broken.validate())
        broken.metrics[0] = .init(name: "A", window: "5h", source: "file", path: " ")
        XCTAssertThrowsError(try broken.validate())
        for source in ["reclaude:five_our", "reclaude:seven_day_"] {
            broken.metrics[0] = .init(name: "A", window: "5h", source: source)
            XCTAssertThrowsError(try broken.validate())
        }
        let annual = UsageWindow(used: 0.5, resetsAt: now, length: 365 * 86400)
        XCTAssertLessThan(annual.cells * 2, 52, "A long window still needs space between cells")
    }

    func testPlanRejectsBrokenRangesAndCountsOvernightShifts() throws {
        for days in ["1-x", "1,,3", "abc", "1-3-5", "1-", "0-7"] {
            XCTAssertNil(WorkPlan(days: days, hours: "9-17"), days)
        }
        XCTAssertNil(WorkPlan(days: "1-5", hours: "9-bad-17"))
        let plan = try XCTUnwrap(WorkPlan(days: "1-5", hours: "22-2"))
        let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 26)))
        XCTAssertEqual(plan.work(from: date, to: date.addingTimeInterval(4 * 3600)), 7200)
    }

    func testNoBooleansOrMissingBillableNumbers() {
        XCTAssertThrowsError(try ExternalSource.parse(Data(#"{"used_percentage":false}"#.utf8), key: nil))
        XCTAssertThrowsError(try ReclaudeSource.parse(Data(#"{"five_hour":{"utilization":true}}"#.utf8)))
        XCTAssertThrowsError(try ReclaudeSource.parse(Data(#"{"available":false,"five_hour":null}"#.utf8)))
        let valid = Data(#"{"usage":{"limits":[{"used":0,"limit":100}]}}"#.utf8)
        XCTAssertEqual(try ExternalSource.parse(valid, key: "usage.limits.0").used, 0)
        XCTAssertThrowsError(try ExternalSource.parse(valid, key: "usage.limits.2"))
    }

    func testCommandOutputAndFailureBounds() async throws {
        let metric = MeterConfig.Metric(name: "demo", window: "5h", source: "command",
                                       command: #"printf '%s' '{"percent":39}'"#)
        let (reading, _) = try await ExternalSource.read(metric)
        XCTAssertEqual(reading.used, 0.39)
        for (command, reason) in [("exit 7", "命令退出码 7"),
                                  ("head -c 1048577 /dev/zero", "命令输出超过 1 MiB")] {
            do {
                _ = try await ExternalSource.run(command)
                XCTFail("Unexpected success")
            } catch let error as SourceError {
                XCTAssertEqual(error.message, reason)
            }
        }
    }

    func testCommandHonorsTimeoutAndSourceSwitchCancellation() async throws {
        let started = ContinuousClock.now
        do {
            _ = try await ExternalSource.run("exec 1>&-; exec /bin/sleep 4", timeout: .milliseconds(90))
            XCTFail("Expected timeout after closing stdout")
        } catch let error as SourceError {
            XCTAssertEqual(error.message, "命令执行超时")
        }
        let job = Task { try await ExternalSource.run("exec /bin/sleep 4") }
        try await Task.sleep(for: .milliseconds(80))
        job.cancel()
        do {
            _ = try await job.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertLessThan(started.duration(to: .now), .seconds(3))
    }

    func testReclaudeSkipsUnchangedFilesAndHandlesAccountChange() async throws {
        let reader = ReclaudeSource.Reader(directory: root)
        let current = root.appendingPathComponent("current")
        for (account, percent) in [("first", 36), ("second", 61)] {
            try Data(account.utf8).write(to: current)
            let url = ReclaudeSource.usageFile(for: account, in: root)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let body = #"{"fetched_at_ms":1800000000000,"usage":{"five_hour":{"utilization":\#(percent),"resets_at":"2027-01-15T11:59:59.999Z"}}}"#
            try Data(body.utf8).write(to: url)
            for _ in 0..<12 {
                let (selected, reading, at) = try await reader.read()
                XCTAssertEqual(selected, account)
                XCTAssertEqual(reading.session.used, Double(percent) / 100)
                XCTAssertNotNil(reading.session.resetsAt)
                XCTAssertEqual(at, now)
            }
        }
        let count = await reader.decodeCount
        XCTAssertEqual(count, 2)
        try Data("../other".utf8).write(to: current)
        XCTAssertNil(ReclaudeSource.currentAccount(in: root))
    }

    @MainActor
    func testCorrectedReadingAtSameInstantReplacesOneSample() async throws {
        let history = root.appendingPathComponent("history.json")
        let sampleAt = now
        var sample = UsageReading(session: .init(used: 0.42, resetsAt: now.addingTimeInterval(1000)),
                                  weekly: .init(used: 0, resetsAt: nil))
        let store = UsageStore(now: now, relayChoiceID: nil, readClaude: { ("sample", sample, sampleAt) },
                               historyFile: history)
        for used in [0.42, 0.57, 0.57] {
            sample.session.used = used
            store.refresh()
            await store.refreshTask?.value
            XCTAssertEqual(store.session.used, used)
            let log = try XCTUnwrap(History.load(from: history).logs["reclaude:five_hour|5 小时"])
            XCTAssertEqual(log.samples.map(\.used), [used])
        }
    }

    func testHistoryTracksScopeAndSkipsUnchangedReadings() {
        var log = History.Log()
        let reset = now.addingTimeInterval(900)
        XCTAssertTrue(log.record(used: 0.31, resetsAt: reset, at: now, scope: "A"))
        XCTAssertFalse(log.record(used: 0.31, resetsAt: reset, at: now, scope: "A"))
        XCTAssertFalse(log.record(used: 0.31, resetsAt: reset, at: now.addingTimeInterval(1), scope: "A"))
        XCTAssertTrue(log.record(used: 0.33, resetsAt: reset, at: now.addingTimeInterval(2), scope: "A"))
        XCTAssertEqual(log.samples.count, 2)
        XCTAssertTrue(log.record(used: 0.80, resetsAt: reset, at: now, scope: "B"))
        XCTAssertEqual(log.samples.map(\.used), [0.80])
        XCTAssertTrue(log.record(used: 0.82, resetsAt: reset.addingTimeInterval(3600), at: now, scope: "B"))
        XCTAssertEqual(log.samples.map(\.used), [0.82])
    }

    @MainActor
    func testNoRepeatedHistoryWritesAndNoProviderSpikes() throws {
        let file = root.appendingPathComponent("history.json")
        let store = UsageStore(now: now, provider: .recodex, historyFile: file)
        let limit = RecodexReport.Limit(minutes: 300, used: 0.31, reset: now.addingTimeInterval(900))
        let report = RecodexReport(at: now, limits: [limit], plan: nil, provider: "first-private-provider")
        store.receive(report)
        let previous = now.addingTimeInterval(-3600)
        try FileManager.default.setAttributes([.modificationDate: previous], ofItemAtPath: file.path)
        store.receive(report)
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attrs[.modificationDate] as? Date, previous)
        store.receive(.init(at: now.addingTimeInterval(10), limits: [.init(minutes: 300, used: 0.99, reset: limit.reset)],
                            plan: nil, provider: "second-private-provider"))
        XCTAssertEqual(store.session.samples.count, 1)
        XCTAssertTrue(store.session.activity.allSatisfy { $0 == 0 })
        XCTAssertFalse(try String(contentsOf: file).contains("private-provider"))
    }

    @MainActor
    func testQuietMinuteAndExactStaleBoundary() {
        let store = PreviewReading.dual.makeStore(at: now)
        var changes = 0
        let token = store.objectWillChange.sink { changes += 1 }
        defer { token.cancel() }
        for second in 1...59 { store.advanceClock(to: now.addingTimeInterval(Double(second))) }
        XCTAssertEqual(changes, 0)
        store.advanceClock(to: now.addingTimeInterval(60))
        XCTAssertEqual(changes, 1)
        store.advanceClock(to: now.addingTimeInterval(1799))
        XCTAssertTrue(store.fresh)
        store.advanceClock(to: now.addingTimeInterval(1800))
        XCTAssertFalse(store.fresh)
        XCTAssertTrue(store.summary.contains("非实时"))
        XCTAssertTrue(store.menuValue.contains("!"))
        XCTAssertTrue(store.advanceClock(to: now.addingTimeInterval(7200)))
        XCTAssertTrue(store.singleLimit)
        XCTAssertEqual(Fmt.tag(store.session), "7D")
    }

    @MainActor
    func testRelayDoesNotRedrawToIndicateEverySecond() {
        let store = PreviewReading.relay.makeStore(at: now)
        var changes = 0
        let token = store.objectWillChange.sink { changes += 1 }
        defer { token.cancel() }
        for second in 1...300 { store.advanceClock(to: now.addingTimeInterval(Double(second))) }
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(store.menuValue, "$842.00")
        XCTAssertTrue(store.summary.contains("昨日花费 $2.16"))
        XCTAssertFalse(store.summary.contains("中转示例"))
    }

    @MainActor
    func testMidnightHidesOldDailySpendUntilAConfirmedSampleArrives() throws {
        let midnight = Calendar.current.startOfDay(for: now)
        let store = PreviewReading.relay.makeStore(at: midnight.addingTimeInterval(-1))
        XCTAssertTrue(store.fresh)
        XCTAssertEqual(store.relay?.todayCost, 3.28)
        store.advanceClock(to: midnight)
        XCTAssertFalse(store.fresh)
        XCTAssertEqual(store.relay?.balance, 842)
        XCTAssertNil(store.relay?.todayCost)
        XCTAssertNil(store.relay?.yesterdayCost)
        XCTAssertFalse(store.summary.contains("3.28"))
        XCTAssertEqual(store.helpText.components(separatedBy: "上次同步").count, 2)
        XCTAssertTrue(store.helpText.contains("昨天"))
        var sample = try XCTUnwrap(store.relay)
        sample.at = midnight
        sample.todayCost = 0
        sample.yesterdayCost = 5.00
        store.receiveRelay(sample)
        XCTAssertEqual(store.relay?.todayCost, 0)
        XCTAssertTrue(store.fresh)
    }

    @MainActor
    func testGalleryDoesNotStartDataSourcesOrChangeSavedSkin() throws {
        let name = "GaugeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("eva", forKey: "skin")
        let appearance = WidgetAppearance(defaults: defaults)
        XCTAssertEqual(appearance.skin, .eva)
        XCTAssertEqual(appearance.size, .small)
        XCTAssertEqual(Set(Skin.allCases.map(\.id)).count, Skin.allCases.count)
        for skin in Skin.allCases {
            XCTAssertFalse(skin.title.isEmpty)
            XCTAssertEqual(Skin(rawValue: skin.rawValue), skin)
        }
        XCTAssertEqual(Skin.allCases.filter(\.illustratedTheme),
                       [.mecha, .eva, .bujin, .huolin, .sakura, .lavender, .mint])
        XCTAssertEqual(Set(Artwork.skins), Set(Skin.allCases).subtracting([.focus]))
        XCTAssertNil(Artwork.image(for: .focus))
        XCTAssertEqual(Set(Skin.allCases.map(\.motif)).count, Skin.allCases.count)
        for skin in Artwork.skins {
            let image = try XCTUnwrap(Artwork.image(for: skin))
            XCTAssertEqual(image.representations.first?.pixelsWide, 528)
            XCTAssertEqual(image.representations.first?.pixelsHigh, 528)
        }
        for kind in PreviewReading.allCases {
            let store = kind.makeStore(at: now)
            XCTAssertTrue(store.hasReading)
            XCTAssertNil(store.refreshTask)
        }
        XCTAssertEqual(Skin.saved(in: defaults), .eva)
        appearance.skin = .coast
        appearance.quiet = true
        appearance.size = .large
        let restored = WidgetAppearance(defaults: defaults)
        XCTAssertEqual(restored.skin, .coast)
        XCTAssertTrue(restored.quiet)
        XCTAssertEqual(restored.size, .large)
        defaults.set("obsolete", forKey: "skin")
        XCTAssertEqual(Skin.saved(in: defaults), .mecha)
    }

    @MainActor
    func testExistingThemeIDsAndArtworkCache() throws {
        let suite = "GaugeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for key in ["mecha", "eva", "bujin", "huolin", "sakura", "lavender", "mint"] {
            defaults.set(key, forKey: "skin")
            let skin = WidgetAppearance(defaults: defaults).skin
            XCTAssertEqual(skin.rawValue, key)
            let first = try XCTUnwrap(Artwork.image(for: skin))
            XCTAssertTrue(first === Artwork.image(for: skin))
            let frame = try XCTUnwrap(Artwork.frame(for: skin))
            XCTAssertTrue(frame === Artwork.frame(for: skin))
            let rep = try XCTUnwrap(frame.representations.first as? NSBitmapImageRep)
            XCTAssertEqual(rep.pixelsWide, 528)
            XCTAssertEqual(rep.pixelsHigh, 528)
            XCTAssertEqual(rep.colorAt(x: 264, y: 264)?.alphaComponent, 0)
            XCTAssertEqual(rep.colorAt(x: 6, y: 264)?.alphaComponent, 1)
        }
        XCTAssertEqual(Skin.lavender.title, "雷电将军")
        XCTAssertTrue(Skin.bujin.motif.contains("太狸"))
    }

    @MainActor
    func testThemedQuotaLabelsDoNotManufacturePeriodsOrTimers() throws {
        let store = UsageStore(now: now, provider: .recodex, historyFile: nil)
        XCTAssertNil(QuotaReadout(store))
        XCTAssertNil(QuotaReadout(PreviewReading.relay.makeStore(at: now)))
        store.receive(.init(at: now, limits: [.init(minutes: 10080, used: 0.325, reset: nil)], plan: nil))
        var info = try XCTUnwrap(QuotaReadout(store))
        XCTAssertEqual(info.caption, "7D 已用")
        XCTAssertEqual(info.value, "33%")
        XCTAssertEqual(info.secondLine, "剩余 67%")
        XCTAssertNil(info.clock)
        XCTAssertTrue(info.countdown.isEmpty)
        XCTAssertNil(info.pace)
        XCTAssertEqual(info.reset, "重置未知")

        let dual = PreviewReading.dual.makeStore(at: now)
        info = try XCTUnwrap(QuotaReadout(dual))
        XCTAssertEqual(info.countdown, "2h00")
        XCTAssertEqual(info.secondTag, "7D")
        XCTAssertEqual(info.secondValue, "32%")
        XCTAssertEqual(info.clock, Fmt.resetTime(dual.session.resetsAt))
        XCTAssertTrue(info.secondReset.hasSuffix(Fmt.resetTime(dual.weekly.resetsAt)))
        dual.fresh = false
        info = try XCTUnwrap(QuotaReadout(dual))
        XCTAssertTrue(info.detail.contains("非实时"))
        XCTAssertNil(info.pace)
    }

    @MainActor
    func testResizingCannotLosePanelOnAnotherDisplay() {
        let frame = NSRect(x: -1440, y: -72, width: 1440, height: 800)
        for size in WidgetSize.allCases {
            for point in [NSPoint(x: -1490, y: 952), NSPoint(x: 224, y: -920), NSPoint(x: -660, y: 352)] {
                let fit = WidgetController.fittedFrame(side: size.side, topRight: point, in: frame)
                XCTAssertTrue(frame.contains(fit))
                XCTAssertEqual(fit.width, size.side)
            }
        }
    }
}
