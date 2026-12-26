import Foundation
import XCTest
@testable import ReclaudeGauge

final class RecodexTests: XCTestCase {
    private var root: URL!
    private let now = Date(timeIntervalSince1970: 1797840000)
    private let week = #"{"used_percent":12.5,"window_minutes":10080,"resets_at":1798400000}"#
    private let short = #"{"used_percent":64,"window_minutes":300,"resets_at":1797842400}"#
    private let noReset = #"{"used_percent":12.5,"window_minutes":10080,"resets_at":null}"#

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func event(_ primary: String, second: String = "null", id: String = "codex",
                       offset: Double = 0, plan: String = "prolite") -> String {
        let time = ISO8601DateFormatter().string(from: now.addingTimeInterval(offset))
        return #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"\#(id)","primary":\#(primary),"secondary":\#(second),"plan_type":"\#(plan)"}}}"#
    }

    @discardableResult
    private func write(_ lines: [String], provider: String = "recodex", file: String = "a") throws -> URL {
        let metadata = #"{"type":"session_meta","payload":{"model_provider":"\#(provider)"}}"#
        let url = root.appendingPathComponent("rollout-\(file).jsonl")
        try ([metadata] + lines).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func parse(_ row: String) throws -> RecodexReport {
        try XCTUnwrap(RecodexSource.parseEvent(Data(row.utf8)))
    }

    func testFreshInstallNeverContactsRelayUntilSelected() throws {
        let suite = "Gauge-Provider-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNotEqual(UsageProvider.initial(defaults: defaults), .cockpit)
        defaults.set(UsageProvider.cockpit.rawValue, forKey: "usageProvider")
        XCTAssertEqual(UsageProvider.initial(defaults: defaults), .cockpit)
    }

    func testWeeklyOnlyInEitherSlotAndActualWindowSizes() throws {
        for row in [event(week), event("null", second: week)] {
            let report = try parse(row)
            XCTAssertEqual(report.at, now)
            XCTAssertEqual(report.plan, "prolite")
            XCTAssertEqual(report.limits, [.init(minutes: 10080, used: 0.125, reset: Date(timeIntervalSince1970: 1798400000))])
        }
        let duo = try parse(event(week, second: short))
        XCTAssertEqual(duo.limits.map(\.minutes), [300, 10080])
        XCTAssertEqual(duo.limits.first?.used, 0.64)
        XCTAssertEqual(duo.active(at: now.addingTimeInterval(2400)).map(\.minutes), [10080])
        XCTAssertTrue(duo.active(at: now.addingTimeInterval(604800)).isEmpty)
        XCTAssertEqual(try parse(event(short)).limits.count, 1)
        XCTAssertNil(try parse(event(noReset)).limits[0].reset)
    }

    func testRejectsUnrelatedEventsAndMalformedLimits() {
        for row in [event("null"), event(week, id: "other"), event("{}"),
                    event(week.replacingOccurrences(of: "10080", with: "0")),
                    event(week.replacingOccurrences(of: "12.5", with: "112")),
                    event(week).replacingOccurrences(of: "event_msg", with: "response_item"),
                    event(week).replacingOccurrences(of: "token_count", with: "message"), "broken"] {
            XCTAssertNil(RecodexSource.parseEvent(Data(row.utf8)))
        }
    }

    func testPartialWindowNeverRestoresOldFiveHourLimit() async throws {
        let source = RecodexSource(root: root)
        let partial = #"{"used_percent":null,"window_minutes":300}"#
        try write([event(short, second: week), event(partial, second: week, offset: 30)])
        let report = try await source.read(at: now)
        XCTAssertEqual(report.at, now.addingTimeInterval(30))
        XCTAssertEqual(report.limits.map(\.minutes), [10080])
        XCTAssertEqual(try parse(event(week, second: "{}")).limits.map(\.minutes), [10080])
        let badReset = week.replacingOccurrences(of: "1798400000", with: #""unknown""#)
        let limit = try XCTUnwrap(parse(event(badReset)).limits.first)
        XCTAssertEqual(limit.used, 0.125)
        XCTAssertNil(limit.reset)
    }

    func testUsesEventTimeEvenWhenFileModificationOrderIsReversed() async throws {
        let source = RecodexSource(root: root)
        let first = try write([event(short, second: week)], file: "older")
        let second = try write([event(week, offset: 60)], file: "newer")
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: first.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-30)], ofItemAtPath: second.path)
        let newest = try await source.read(at: now)
        XCTAssertEqual(newest.at, now.addingTimeInterval(60))
        XCTAssertEqual(newest.limits.map(\.minutes), [10080])
    }

    func testAtomicReplacementWithSameDateAndLengthInvalidatesCachedQuota() async throws {
        let source = RecodexSource(root: root)
        for percent in [64, 79] {
            let url = try write([event(short.replacingOccurrences(of: ":64,", with: ":\(percent),"))])
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
            let result = try await source.read(at: now)
            XCTAssertEqual(result.limits.first?.used, Double(percent) / 100)
        }
    }

    func testRoundedPercentagesAddUp() {
        let used = 0.125
        XCTAssertEqual(Fmt.pct(used), "13%")
        XCTAssertEqual(Fmt.remainingPct(used: used), "87%")
        XCTAssertEqual(Fmt.remainingPct(used: 1), "0%")
        XCTAssertEqual(Fmt.remainingPct(used: 0), "100%")
    }

    func testDefaultCriticalThresholdIs95Percent() {
        XCTAssertEqual(MeterConfig.standard.critical, 95)
        XCTAssertEqual(Tone.criticalAt, 0.95)
    }

    func testUsageColorFollowsPercentageWhenPaceIsTight() {
        let at = Date(timeIntervalSince1970: 1_797_840_000)
        let window = UsageWindow(used: 0.26, resetsAt: at.addingTimeInterval(85), length: 100)

        XCTAssertEqual(window.tone(at: at), .tight)
        XCTAssertEqual(window.color, Tone.heat(0.26))
    }

    func testReaderIsolatesProvidersChoosesNewestEventAndHandlesPartialWrites() async throws {
        let source = RecodexSource(root: root)
        let relayFile = try write([event(short, offset: 120)], provider: "codex_local_access", file: "relay")
        let relay = try await source.read(at: now)
        XCTAssertEqual(relay.limits.map(\.minutes), [300])
        try FileManager.default.removeItem(at: relayFile)
        try write([event(week, offset: 42), event(short, id: "other"), "{\"type\":"], file: "new")
        try write([event(short)], file: "old")
        let first = try await source.read(at: now)
        XCTAssertEqual(first.at, now.addingTimeInterval(42))
        XCTAssertEqual(first.limits.map(\.minutes), [10080])
        let cached = try await source.read(at: now)
        XCTAssertEqual(cached, first)
        try write([event(short, second: week, offset: 64)], file: "old")
        let updated = try await source.read(at: now)
        XCTAssertEqual(updated.limits.map(\.minutes), [300, 10080])
    }

    func testReaderAcceptsAnyCodexProvider() async throws {
        let source = RecodexSource(root: root)
        try write([event(week, offset: 12)], provider: "custom_relay", file: "custom")

        let report = try await source.read(at: now)

        XCTAssertEqual(report.at, now.addingTimeInterval(12))
        XCTAssertEqual(report.limits.map(\.minutes), [10080])
    }

    func testReaderPrefersProviderWithResetOverNewerUsageOnlyEvent() async throws {
        let source = RecodexSource(root: root)
        try write([event(week, offset: 10)], provider: "recodex", file: "with-reset")
        try write([event(noReset, offset: 20)], provider: "codex_local_access", file: "without-reset")

        let report = try await source.read(at: now)

        XCTAssertEqual(report.provider, "recodex")
        XCTAssertEqual(report.at, now.addingTimeInterval(10))
        XCTAssertEqual(report.limits.first?.used, 0.125)
        XCTAssertNotNil(report.limits.first?.reset)
    }

    func testReaderUsesProviderWithoutResetWhenItIsTheOnlySource() async throws {
        let source = RecodexSource(root: root)
        try write([event(noReset, offset: 12)], provider: "custom_relay", file: "usage-only")

        let report = try await source.read(at: now)

        XCTAssertEqual(report.provider, "custom_relay")
        XCTAssertEqual(report.limits.first?.used, 0.125)
        XCTAssertNil(report.limits.first?.reset)
    }

    func testNullRateLimitsEventsAreIgnored() throws {
        let row = #"{"timestamp":"2026-12-22T00:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":null}}"#

        XCTAssertNil(RecodexSource.parseEvent(Data(row.utf8)))
    }

    func testOfficialRateLimitEventKindIsAccepted() throws {
        let row = event(week).replacingOccurrences(of: "token_count", with: "codex.rate_limits")

        XCTAssertEqual(try parse(row).limits.map(\.minutes), [10080])
    }

    func testSplitEventAndSameSessionResetRecovery() async throws {
        let source = RecodexSource(root: root)
        try write([event(week), event(noReset, offset: 5), String(repeating: "x", count: 65420)])
        let recovered = try await source.read(at: now)
        XCTAssertEqual(recovered.at, now.addingTimeInterval(5))
        XCTAssertEqual(recovered.limits[0].reset, Date(timeIntervalSince1970: 1798400000))
        for earlier in [event(week, offset: -1801), event(week, plan: "different"), event(week, second: short),
                        event(week.replacingOccurrences(of: "12.5", with: "1")),
                        event(week.replacingOccurrences(of: "1798400000", with: "1797840000"))] {
            try write([earlier, event(noReset)])
            let reading = try await source.read(at: now)
            XCTAssertNil(reading.limits[0].reset)
            XCTAssertEqual(reading.limits.map(\.minutes), [10080])
        }
    }

    @MainActor
    func testNoInventedWindowsAndStaleness() throws {
        let store = UsageStore(now: now, provider: .recodex, historyFile: nil)
        store.receive(try parse(event(week)))
        XCTAssertTrue(store.fresh)
        XCTAssertTrue(store.singleLimit)
        XCTAssertFalse(store.hasSecondary)
        XCTAssertEqual(Fmt.tag(store.session), "7D")
        XCTAssertEqual(store.session.used, 0.125)
        XCTAssertEqual(store.session.resetsAt, Date(timeIntervalSince1970: 1798400000))
        store.receive(try parse(event(noReset)))
        XCTAssertTrue(store.session.idle)
        XCTAssertEqual(store.session.used, 0.125)
        store.receive(try parse(event(short, second: week, offset: -1900)))
        XCTAssertTrue(store.hasSecondary)
        XCTAssertFalse(store.fresh)
        XCTAssertNotNil(store.note)
        store.now = now.addingTimeInterval(604800)
        store.receive(try parse(event(week)))
        XCTAssertFalse(store.hasReading)
        XCTAssertFalse(store.hasSecondary)
        XCTAssertFalse(store.fresh)
    }

    @MainActor
    func testSwitchPersistsClearsAndKeepsHistoriesSeparate() async throws {
        let suite = "GaugeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = root.appendingPathComponent("history.json")
        let claude = try ReclaudeSource.parse(Data(#"{"usage":{"five_hour":{"utilization":38},"seven_day":{"utilization":82},"seven_day_fable":{"utilization":53}}}"#.utf8))
        let current = Date()
        let reset = Int(current.timeIntervalSince1970 + 120000)
        let liveWeek = week.replacingOccurrences(of: "1798400000", with: String(reset))
        try write([event(liveWeek, offset: current.timeIntervalSince(now))])
        let store = UsageStore(recodex: RecodexSource(root: root),
                               readClaude: { ("account", claude, current) }, historyFile: history)
        store.refresh()
        await store.refreshTask?.value
        XCTAssertEqual(store.account, "account")
        XCTAssertEqual(store.models.first?.window.used, 0.53)
        store.select(.recodex, defaults: defaults)
        XCTAssertNil(store.account)
        XCTAssertTrue(store.models.isEmpty)
        XCTAssertFalse(store.hasReading)
        await store.refreshTask?.value
        XCTAssertTrue(store.hasReading)
        XCTAssertFalse(store.hasSecondary)
        XCTAssertEqual(store.session.used, 0.125)
        XCTAssertEqual(UsageProvider.initial(defaults: defaults), .recodex)
        store.select(.reclaude, defaults: defaults)
        await store.refreshTask?.value
        XCTAssertEqual(store.session.used, 0.38)
        XCTAssertEqual(store.weekly.used, 0.82)
        XCTAssertEqual(store.models.count, 1)
        XCTAssertEqual(UsageProvider.initial(defaults: defaults), .reclaude)
        let logs = History.load(from: history).logs
        XCTAssertEqual(logs["recodex:10080m"]?.samples.first?.used, 0.125)
        XCTAssertNotNil(logs["reclaude:five_hour|5 小时"])
        store.select(.recodex, defaults: defaults)
        let oldTask = store.refreshTask
        store.select(.reclaude, defaults: defaults)
        await oldTask?.value
        await store.refreshTask?.value
        XCTAssertEqual(store.session.used, 0.38)
        XCTAssertEqual(store.provider, .reclaude)
    }

    func testExpiredProviderDoesNotHideUsableQuotaFromAnotherProvider() async throws {
        let source = RecodexSource(root: root)
        try write([event(short)], provider: "old", file: "one")
        try write([event(noReset, offset: 10)], provider: "new", file: "two")
        let first = try await source.read(at: now)
        XCTAssertEqual(first.provider, "old")
        let second = try await source.read(at: now.addingTimeInterval(2400))
        XCTAssertEqual(second.provider, "new")
        let expired = short.replacingOccurrences(of: "1797842400", with: "1797840100")
        try write([event(expired, offset: 80)], provider: "third", file: "three")
        let latest = try await source.read(at: now.addingTimeInterval(2400))
        XCTAssertEqual(latest.provider, "new")
    }

    func testCleanDirectorySkipsRescansUntilFallbackOrManualRefresh() async throws {
        for index in 0..<64 {
            try write([event(week, offset: Double(index))], file: String(index))
        }
        let source = RecodexSource(root: root)
        let expected = try await source.read(at: now, background: true)
        for tick in 1...11 {
            let cached = try await source.read(at: now.addingTimeInterval(Double(tick * 5)), background: true)
            XCTAssertEqual(cached, expected)
        }
        let count = await source.scanCount
        XCTAssertEqual(count, 1)
        _ = try await source.read(at: now.addingTimeInterval(60), background: true)
        let fallback = await source.scanCount
        XCTAssertEqual(fallback, 2)
        try write([event(short, offset: 70)], file: "last")
        let manual = try await source.read(at: now.addingTimeInterval(70))
        XCTAssertEqual(manual.at, now.addingTimeInterval(70))
        let afterManual = await source.scanCount
        XCTAssertEqual(afterManual, 3)
    }

    func testDirectoryChangeInvalidatesCachedReportsBeforeFallback() async throws {
        let nested = root.appendingPathComponent("2026/12/23")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try write([event(week)], file: "a")
        let source = RecodexSource(root: root)
        _ = try await source.read(at: now, background: true)
        let file = try write([event(short, offset: 15)], file: "b")
        try FileManager.default.moveItem(at: file, to: nested.appendingPathComponent(file.lastPathComponent))
        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 50_000_000)
            let refreshed = try await source.read(at: now.addingTimeInterval(15), background: true)
            if refreshed.at == now.addingTimeInterval(15) { return }
        }
        XCTFail("Missed an update in a nested session directory")
    }
}
