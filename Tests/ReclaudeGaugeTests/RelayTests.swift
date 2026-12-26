import XCTest
@testable import ReclaudeGauge

final class RelayTests: XCTestCase {
    private let choice = RelayChoice(id: "fixture", title: "测试中转")
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RelayTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        RelayProtocol.handler = nil
    }

    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func write(_ value: String, _ name: String) throws {
        try Data(value.utf8).write(to: root.appendingPathComponent(name))
    }

    private func current(_ provider: String = "first", token: String = "test-key-a") throws {
        try write("""
        model_provider = "\(provider)"
        [model_providers.first]
        name = "First"
        base_url = "https://first.invalid/v1"
        [model_providers.second]
        name = "Second"
        base_url = "https://second.invalid/v1"
        """, "config.toml")
        let data = try JSONSerialization.data(withJSONObject: ["OPENAI_API_KEY": token])
        try data.write(to: root.appendingPathComponent("auth.json"))
    }

    private func source() -> RelaySource {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RelayProtocol.self]
        return RelaySource(root: root, codexRoot: root, session: URLSession(configuration: config))
    }

    func testUsagePreservesExactAmountsZeroAndUnit() throws {
        let report = try RelaySource.parseUsage(object(#"{"balance":"842.125","unit":"USD","usage":{"today":{"cost":0,"actual_cost":0,"requests":2,"total_tokens":100},"yesterday":{"cost":"158.375","actual_cost":"12.5"}}}"#), choice: choice)
        XCTAssertEqual(report.balance, 842.125)
        XCTAssertEqual(report.todayCost, 0)
        XCTAssertEqual(report.yesterdayCost, 12.5)
        XCTAssertEqual(report.todayRequests, 2)
        XCTAssertEqual(report.money(report.balance), "$842.12")
        XCTAssertEqual(report.money(0), "$0.00")
    }

    func testUsageReadsYesterdayFromDailyUsage() throws {
        let at = Date()
        let calendar = Calendar.current
        let yesterday = calendar.date(byAdding: .day, value: -1, to: at)!
        let components = calendar.dateComponents([.year, .month, .day], from: yesterday)
        let date = String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!)
        let report = try RelaySource.parseUsage(object("""
        {"balance":842,"unit":"USD","daily_usage":[
          {"date":"\(date)","cost":2.16,"actual_cost":2.11}
        ],"usage":{"today":{"cost":1.95,"actual_cost":1.23}}}
        """), choice: choice, at: at)
        XCTAssertEqual(report.todayCost, 1.23)
        XCTAssertEqual(report.yesterdayCost, 2.11)
    }

    func testMissingCostsAndUnitsAreNotInvented() throws {
        let report = try RelaySource.parseUsage(object(#"{"balance":842}"#), choice: choice)
        XCTAssertNil(report.todayCost)
        XCTAssertNil(report.yesterdayCost)
        XCTAssertEqual(report.money(report.todayCost), "未提供")
        XCTAssertEqual(report.money(report.balance), "842.00")
        XCTAssertThrowsError(try RelaySource.parseUsage(object(#"{"usage":{"today":{"requests":5}}}"#), choice: choice))
    }

    func testQuotaOnlyIsNamedKeyBalance() throws {
        let report = try RelaySource.parseUsage(object(#"{"quota":{"remaining":0,"unit":"CNY"}}"#), choice: choice)
        XCTAssertEqual(report.balance, 0)
        XCTAssertEqual(report.balanceTitle, "Key 余额")
        XCTAssertEqual(report.money(report.balance), "¥0.00")
    }

    func testBooleanNonfiniteAndEmptyValuesAreRejected() {
        XCTAssertNil(RelaySource.number(true))
        XCTAssertNil(RelaySource.number("NaN"))
        XCTAssertNil(RelaySource.number("inf"))
        XCTAssertNil(RelaySource.number(" "))
        XCTAssertNil(RelaySource.number(Double.infinity))
        XCTAssertEqual(RelaySource.number("0.125"), 0.125)
    }

    func testBillingDisplayDoesNotMixUnitsOrRawQuota() throws {
        let report = try RelaySource.parseBilling(
            subscription: ["hard_limit_usd": 999],
            usage: ["total_usage": 1500],
            token: ["data": ["display": ["unit": "CNY", "remaining": 842, "used": 158], "remain_quota": 999999]],
            choice: choice)
        XCTAssertEqual(report.balance, 842)
        XCTAssertNil(report.yesterdayCost)
        XCTAssertNil(report.todayCost)
        XCTAssertEqual(report.unit, "CNY")
        let partial = try RelaySource.parseBilling(subscription: ["hard_limit_usd": 999], usage: ["total_usage": 1500],
            token: ["data": ["display": ["unit": "CNY", "remaining": 842]]], choice: choice)
        XCTAssertNil(partial.yesterdayCost)
    }

    func testLegacyBillingHasUnknownUnitAndNoFakeUnlimitedBalance() throws {
        let report = try RelaySource.parseBilling(subscription: ["hard_limit_usd": 1000], usage: ["total_usage": 15800],
                                                 token: nil, choice: choice)
        XCTAssertEqual(report.balance, 842)
        XCTAssertNil(report.yesterdayCost)
        XCTAssertEqual(report.unit, "")
        XCTAssertThrowsError(try RelaySource.parseBilling(
            subscription: ["hard_limit_usd": 100000000, "soft_limit_usd": 100000000, "system_hard_limit_usd": 100000000],
            usage: ["total_usage": 15800], token: nil, choice: choice))
    }

    func testIncompleteBillingCannotTurnLimitIntoBalance() {
        XCTAssertThrowsError(try RelaySource.parseBilling(subscription: ["hard_limit_usd": 1000], usage: [:],
                                                         token: nil, choice: choice))
    }

    func testCockpitBudgetAndDailyReadiness() throws {
        let connection: [String: Any] = ["budget": ["remainingMicrousd": 842_000_000]]
        let report = try RelaySource.parseCockpit(connection: connection,
            yesterday: ["ready": true, "summary": ["estimatedCostUsd": 158]],
            today: ["ready": false, "summary": ["estimatedCostUsd": 0]], choice: choice)
        XCTAssertEqual(report.balance, 842)
        XCTAssertEqual(report.balanceTitle, "Key 预算余额")
        XCTAssertEqual(report.yesterdayCost, 158)
        XCTAssertNil(report.todayCost)
        let ready = try RelaySource.parseCockpit(connection: connection, yesterday: nil,
            today: ["ready": true, "summary": ["estimatedCostUsd": 0]], choice: choice)
        XCTAssertEqual(ready.todayCost, 0)
    }

    func testOnlySecureOriginsAndLoopbackAreAccepted() {
        for text in ["https://relay.invalid/v1", "http://127.0.0.1:8888/v1", "http://localhost/v1"] {
            XCTAssertNoThrow(try RelaySource.validatedBase(text))
        }
        for text in ["http://relay.invalid", "https://key@relay.invalid", "https://relay.invalid?key=secret",
                     "https://relay.invalid/#secret", "file:///tmp/data", "https:///v1"] {
            XCTAssertThrowsError(try RelaySource.validatedBase(text))
        }
    }

    func testSettingsSelectActiveProviderAndProfile() throws {
        try current()
        let settings = try RelaySource.settings(String(contentsOf: root.appendingPathComponent("config.toml")))
        XCTAssertEqual(settings.base, "https://first.invalid/v1")
        let profile = try RelaySource.settings("""
        profile = "work"
        model_provider = "ignored"
        [profiles.work]
        model_provider = "second"
        [model_providers.second]
        base_url = 'https://second.invalid/v1'
        env_key = "TEST_RELAY_KEY"
        """)
        XCTAssertEqual(profile.provider, "second")
        XCTAssertEqual(profile.env, "TEST_RELAY_KEY")
    }

    func testBrokenProfileOrEnvBindingDoesNotFallBackToAuthFile() async throws {
        try current()
        let settings = """
        model_provider = "first"
        [model_providers.first]
        base_url = 'https://first.invalid/v1'
        """
        for text in ["profile = 'missing'\n" + settings, settings + "\nenv_key = 123",
                     settings + "\nenv_key = \"unterminated", settings + "\nenv_key = 'one' 'two'",
                     settings + "\nenv_key = 'one'\nenv_key = 'two'"] {
            try write(text, "config.toml")
            let (_, selected) = await source().inspect(id: RelaySource.automaticID)
            XCTAssertThrowsError(try selected.get())
        }
        let parsed = try RelaySource.settings(settings + "\n'env_key' = 'KEY_NAME' # allowed")
        XCTAssertEqual(parsed.env, "KEY_NAME")
    }

    func testAutomaticBindingChangesWithProviderOrKeyWithoutRegistry() async throws {
        try current()
        let reader = source()
        let first = try await reader.resolve(id: RelaySource.automaticID)
        XCTAssertEqual(first.title, "First")
        XCTAssertFalse(first.id.contains("test-key"))
        try current(token: "test-key-b")
        let otherKey = try await reader.resolve(id: RelaySource.automaticID)
        XCTAssertNotEqual(first.id, otherKey.id)
        try current("second", token: "test-key-b")
        let otherProvider = try await reader.resolve(id: RelaySource.automaticID)
        XCTAssertNotEqual(otherKey.id, otherProvider.id)
    }

    func testAutomaticRequestsUseOnlyCurrentOriginAndKey() async throws {
        try current()
        RelayProtocol.handler = { request in
            XCTAssertEqual(request.url?.host, "first.invalid")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key-a")
            return request.url?.path == "/v1/usage" ? (200, #"{"balance":842,"unit":"USD","usage":{"today":{"cost":3.28},"yesterday":{"cost":2.16}}}"#) : (404, "{}")
        }
        let report = try await source().read(id: RelaySource.automaticID)
        XCTAssertEqual(report.balance, 842)
        XCTAssertEqual(report.todayCost, 3.28)
        XCTAssertEqual(report.yesterdayCost, 2.16)
    }

    func testCockpitQueriesYesterdayAsThePreviousLocalDay() async throws {
        try current()
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart)!
        let todayMillis = Int64(todayStart.timeIntervalSince1970 * 1000)
        let yesterdayMillis = Int64(yesterdayStart.timeIntervalSince1970 * 1000)
        RelayProtocol.handler = { request in
            guard let url = request.url else { return (404, "{}") }
            if url.path == "/v1/cockpit/connection" {
                return (200, #"{"product":"cockpit-tools","protocolVersion":1,"budget":{"remainingMicrousd":842000000}}"#)
            }
            guard url.path == "/v1/cockpit/stats",
                  let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let start = query.first(where: { $0.name == "startAt" })?.value,
                  let end = query.first(where: { $0.name == "endAt" })?.value else {
                return (404, "{}")
            }
            if start == String(yesterdayMillis) && end == String(todayMillis) {
                return (200, #"{"ready":true,"summary":{"estimatedCostUsd":2.16}}"#)
            }
            if start == String(todayMillis) {
                return (200, #"{"ready":true,"summary":{"estimatedCostUsd":3.28}}"#)
            }
            return (400, "{}")
        }
        let report = try await source().read(id: RelaySource.automaticID)
        XCTAssertEqual(report.balance, 842)
        XCTAssertEqual(report.todayCost, 3.28)
        XCTAssertEqual(report.yesterdayCost, 2.16)
    }

    func testHTTPFailureNeverIncludesResponseOrCredentials() async throws {
        try current()
        RelayProtocol.handler = { _ in (401, #"{"error":"test-key-a private server details"}"#) }
        do {
            _ = try await source().read(id: RelaySource.automaticID)
            XCTFail("Expected an authorization failure")
        } catch {
            let message = error.localizedDescription
            XCTAssertFalse(message.contains("test-key-a"))
            XCTAssertFalse(message.contains("private server"))
            XCTAssertEqual((error as? RelayHTTPError)?.status, 401)
        }
    }

    @MainActor
    func testResultFromAccountChangedDuringRequestIsDiscarded() async throws {
        try current()
        RelayProtocol.handler = { [self] request in
            guard request.url?.path == "/v1/usage" else { return (404, "{}") }
            if request.url?.host == "first.invalid" {
                try? current("second", token: "test-key-b")
                return (200, #"{"balance":842,"unit":"USD"}"#)
            }
            return (200, #"{"balance":50,"unit":"USD"}"#)
        }
        let store = UsageStore(provider: .cockpit, relaySource: source(), relayChoiceID: nil, historyFile: nil)
        store.refresh()
        await store.refreshTask?.value
        XCTAssertNil(store.relay)
        XCTAssertFalse(store.hasReading)
        store.refresh()
        await store.refreshTask?.value
        XCTAssertEqual(store.relay?.balance, 50)
    }

    @MainActor
    func testFailedQueryKeepsLastSampleWithoutPretendingToSync() async throws {
        try current()
        RelayProtocol.handler = { request in
            request.url?.path == "/v1/usage" ? (200, #"{"balance":842,"unit":"USD"}"#) : (404, "{}")
        }
        let store = UsageStore(provider: .cockpit, relaySource: source(), relayChoiceID: nil, historyFile: nil)
        store.refresh()
        await store.refreshTask?.value
        let sampledAt = store.lastSync
        RelayProtocol.handler = { _ in (401, "{}") }
        store.refresh(forceRelay: true)
        await store.refreshTask?.value
        XCTAssertEqual(store.lastSync, sampledAt)
        XCTAssertEqual(store.relay?.balance, 842)
        XCTAssertFalse(store.fresh)
        XCTAssertNotNil(store.note)
    }

    @MainActor
    func testStoreAutomaticallySwitchesClearsAndThrottlesQueries() async throws {
        try current()
        var calls = 0
        RelayProtocol.handler = { request in
            calls += 1
            guard request.url?.path == "/v1/usage" else { return (404, "{}") }
            return (200, request.url?.host == "first.invalid" ? #"{"balance":842,"unit":"USD"}"# : #"{"balance":50,"unit":"USD"}"#)
        }
        let store = UsageStore(provider: .cockpit, relaySource: source(), relayChoiceID: nil, historyFile: nil)
        store.refresh()
        await store.refreshTask?.value
        XCTAssertEqual(store.relay?.balance, 842)
        let initialCalls = calls
        store.refresh()
        await store.refreshTask?.value
        XCTAssertEqual(calls, initialCalls)
        try current("second", token: "test-key-b")
        store.refresh()
        await store.refreshTask?.value
        XCTAssertEqual(store.relay?.balance, 50)
        XCTAssertEqual(store.account, "Second")
        try write(#"{"auth_mode":"chatgpt"}"#, "auth.json")
        store.refresh()
        await store.refreshTask?.value
        XCTAssertNil(store.relay)
        XCTAssertFalse(store.hasReading)
        XCTAssertFalse(store.fresh)
        XCTAssertEqual(calls, initialCalls + 2)
    }

    func testDeniedOrThrottledProbeStopsImmediately() async throws {
        try current()
        for status in [301, 401, 403, 429] {
            var calls = 0
            RelayProtocol.handler = { _ in
                calls += 1
                return (status, "{}")
            }
            do {
                _ = try await source().read(id: RelaySource.automaticID)
                XCTFail("Expected HTTP \(status)")
            } catch let error as RelayHTTPError {
                XCTAssertEqual(error.status, status)
            }
            XCTAssertEqual(calls, 1)
        }
    }

    func testOptionalStatsRespectRefusalsAndMissingEndpoints() async throws {
        try current()
        for status in [302, 401, 403, 429, 404] {
            var calls = 0
            RelayProtocol.handler = { request in
                calls += 1
                if request.url?.lastPathComponent == "connection" {
                    return (200, #"{"product":"cockpit-tools","protocolVersion":1,"quotaDisplay":{"balanceUsd":42}}"#)
                }
                return (status, "{}")
            }
            do {
                let result = try await source().read(id: RelaySource.automaticID)
                XCTAssertEqual(status, 404)
                XCTAssertEqual(result.balance, 42)
                XCTAssertNil(result.todayCost)
                XCTAssertNil(result.yesterdayCost)
            } catch let error as RelayHTTPError {
                XCTAssertNotEqual(status, 404)
                XCTAssertEqual(error.status, status)
            }
            XCTAssertEqual(calls, status == 404 ? 3 : 2)
        }
    }

    func testConfiguredIntegrationSkipsProbeAndKeepsKeyOutOfTitle() async throws {
        try current()
        try write(#"[{"id":"p","name":"alias-test-key-a","baseUrl":"https://first.invalid/v1","integrationType":"sub2api","apiKeys":[{"id":"key1","name":"test-key-a","apiKey":"test-key-a"}]}]"#, "codex_model_providers.json")
        let reader = source()
        let (choices, selected) = await reader.inspect(id: RelaySource.automaticID)
        XCTAssertEqual(choices.map(\.title), ["中转服务 · Key 1"])
        XCTAssertEqual(try selected.get().title, "中转服务")
        var paths: [String] = []
        RelayProtocol.handler = { request in
            paths.append(request.url?.path ?? "")
            return (200, #"{"balance":42}"#)
        }
        let result = try await reader.read(id: RelaySource.automaticID)
        XCTAssertEqual(paths, ["/v1/usage"])
        XCTAssertEqual(result.balance, 42)
    }

    @MainActor
    func testFailedQueryDuringAccountSwitchDropsPreviousBalance() async throws {
        try current()
        RelayProtocol.handler = { request in
            request.url?.path == "/v1/usage" ? (200, #"{"balance":842}"#) : (404, "{}")
        }
        let store = UsageStore(provider: .cockpit, relaySource: source(), relayChoiceID: nil, historyFile: nil)
        store.refresh()
        await store.refreshTask?.value
        XCTAssertEqual(store.relay?.balance, 842)
        RelayProtocol.handler = { [self] _ in
            try? current("second", token: "test-key-b")
            return (429, "{}")
        }
        store.refresh(forceRelay: true)
        await store.refreshTask?.value
        XCTAssertNil(store.relay)
        XCTAssertNil(store.lastSync)
        XCTAssertNil(store.account)
        XCTAssertFalse(store.fresh)
    }
}

private final class RelayProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = Self.handler?(request) ?? (404, "{}")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
