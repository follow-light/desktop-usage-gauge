import Foundation
import CoreFoundation
import CryptoKit

/// Only names and stable IDs reach the menu. Credentials stay in the reader.
struct RelayChoice: Equatable, Identifiable {
    let id: String
    let title: String
}

/// Amounts reported by a relay, never inferred from local tokens or balance changes.
struct RelayReport: Equatable {
    let choice: RelayChoice
    var balance: Double?
    var todayCost: Double?
    var yesterdayCost: Double?
    var unit: String
    var balanceTitle = "账户余额"
    var todayTokens: Double?
    var todayRequests: Double?
    var at: Date = Date()
    var costsEstimated = false
    var todayTitle: String { costsEstimated ? "今日估算" : "今日花费" }
    var yesterdayTitle: String { costsEstimated ? "昨日估算" : "昨日花费" }

    /// Yesterday's partial sample is neither today's spending nor a final daily total.
    func validForDisplay(at now: Date) -> Self {
        guard !Calendar.current.isDate(at, inSameDayAs: now) else { return self }
        var result = self
        result.todayCost = nil
        result.yesterdayCost = nil
        result.todayRequests = nil
        result.todayTokens = nil
        return result
    }

    func money(_ amount: Double?, compact: Bool = false) -> String {
        guard let amount, amount.isFinite else { return "未提供" }
        let value = compact && abs(amount) >= 1000
            ? String(format: "%.1fk", amount / 1000)
            : String(format: "%.2f", amount)
        switch unit.uppercased() {
        case "USD", "$": return "$" + value
        case "CNY", "RMB", "¥": return "¥" + value
        case "": return value
        default: return value + " " + unit
        }
    }
}

/// Read Cockpit's provider registry, then query only the explicitly selected Key's service.
/// Encrypted account stores are deliberately not opened or decrypted.
actor RelaySource {
    static let automaticID = "__codex_current__"
    static var directory: URL {
        let fm = FileManager.default
        if let path = ProcessInfo.processInfo.environment["COCKPIT_TOOLS_DATA_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        let home = fm.homeDirectoryForCurrentUser
        let modern = home.appendingPathComponent(".cockpit_tools", isDirectory: true)
        return fm.fileExists(atPath: modern.appendingPathComponent("codex_model_providers.json").path)
            ? modern : home.appendingPathComponent(".antigravity_cockpit", isDirectory: true)
    }

    private struct Key: Decodable {
        let id: String
        let name: String?
        let apiKey: String
    }

    private struct Provider: Decodable {
        let id: String
        let name: String
        let baseUrl: String
        let apiKeys: [Key]
        let integrationType: String?
    }

    /// Never forward bearer credentials to a redirect target, even on the same host.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private let root: URL
    private let codexRoot: URL
    private let injectedSession: URLSession?
    private lazy var session: URLSession = injectedSession ?? Self.makeSession()
    private let redirectGuard = NoRedirect()

    init(root: URL = RelaySource.directory, codexRoot: URL = RecodexSource.directory.deletingLastPathComponent(),
         session: URLSession? = nil) {
        self.root = root
        self.codexRoot = codexRoot
        self.injectedSession = session
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.urlCache = nil
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }

    private func providers() throws -> [Provider] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("codex_model_providers.json")),
              let providers = try? JSONDecoder().decode([Provider].self, from: data) else {
            throw SourceError.source("读不到 Cockpit 中转配置，请先在 Cockpit Tools 中添加服务商和 Key")
        }
        return providers
    }

    private func serviceName(_ name: String, token: String) -> String {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty || (!token.isEmpty && title.contains(token)) ? "中转服务" : String(title.prefix(40))
    }

    private func choice(_ provider: Provider, _ key: Key, index: Int) -> RelayChoice {
        let token = key.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = key.name.flatMap { name in
            !name.isEmpty && !name.contains(token) ? name : nil
        } ?? "Key \(index + 1)"
        return RelayChoice(id: provider.id + ":" + key.id,
                           title: serviceName(provider.name, token: token) + " · " + String(label.prefix(40)))
    }

    /// The list and selected identity come from one read. Keep API keys
    /// inside the actor and never cache the registry between configuration checks.
    func inspect(id: String) -> (choices: [RelayChoice], selection: Result<RelayChoice, Error>) {
        let registry = (try? providers()) ?? []
        let choices: [RelayChoice] = registry.flatMap { provider in
            provider.apiKeys.enumerated().compactMap { index, key in
                key.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil : choice(provider, key, index: index)
            }
        }
        return (choices, Result { try target(id: id, registry: registry).choice })
    }

    private struct Target {
        let choice: RelayChoice
        let base: URL
        let token: String
        let integration: String?
    }

    /// A small, conservative TOML reader for Codex's string settings. Unrecognized syntax fails
    /// closed instead of falling back to a different provider's credentials.
    static func settings(_ text: String) throws -> (provider: String, name: String, base: String, env: String?) {
        let invalid = SourceError.source("Codex 服务商或认证配置无法识别，请核对配置")
        var sections: [String: [String: String]] = [:]
        var section = ""
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                guard let end = trimmed.firstIndex(of: "]") else { throw invalid }
                section = trimmed[trimmed.index(after: trimmed.startIndex)..<end].trimmingCharacters(in: .whitespaces)
                guard !section.isEmpty else { throw invalid }
                if sections[section] == nil { sections[section] = [:] }
                continue
            }
            guard let equal = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<equal].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let relevant = (section.isEmpty && ["model_provider", "profile"].contains(key))
                || (section.hasPrefix("profiles.") && key == "model_provider")
                || (section.hasPrefix("model_providers.") && ["name", "base_url", "env_key"].contains(key))
            guard relevant else { continue }
            let raw = trimmed[trimmed.index(after: equal)...].trimmingCharacters(in: .whitespaces)
            guard let quote = raw.first, quote == "\"" || quote == "'" else { throw invalid }
            var value = "", escaped = false, closed = false
            var rest = raw.dropFirst()
            while let char = rest.popFirst() {
                if escaped {
                    switch char {
                    case "\"", "\\": value.append(char)
                    case "n": value.append("\n")
                    case "t": value.append("\t")
                    default: throw SourceError.source("Codex 配置包含无法识别的字符串，请核对配置")
                    }
                    escaped = false
                } else if quote == "\"", char == "\\" { escaped = true }
                else if char == quote { closed = true; break }
                else { value.append(char) }
            }
            let suffix = rest.trimmingCharacters(in: .whitespaces)
            guard closed, suffix.isEmpty || suffix.hasPrefix("#"), sections[section]?[key] == nil else { throw invalid }
            sections[section, default: [:]][key] = value
        }
        let top = sections[""] ?? [:]
        func table(_ family: String, _ name: String) -> [String: String]? {
            let prefix = family + "."
            return sections[prefix + name] ?? sections[prefix + "\"" + name + "\""] ?? sections[prefix + "'" + name + "'"]
        }
        let profile = top["profile"].flatMap { table("profiles", $0) }
        guard top["profile"] == nil || profile != nil else { throw invalid }
        guard let provider = profile?["model_provider"] ?? top["model_provider"],
              let fields = table("model_providers", provider),
              let base = fields["base_url"] else {
            throw SourceError.source("当前 Codex 未配置可识别的三方服务商")
        }
        return (provider, fields["name"] ?? provider, base, fields["env_key"])
    }

    private func target(id: String, registry: [Provider]? = nil) throws -> Target {
        if id == Self.automaticID {
            guard let text = try? String(contentsOf: codexRoot.appendingPathComponent("config.toml"), encoding: .utf8) else {
                throw SourceError.source("读不到当前 Codex 配置")
            }
            let active = try Self.settings(text)
            let base = try Self.validatedBase(active.base)
            let token: String
            if let env = active.env {
                guard let value = ProcessInfo.processInfo.environment[env], !value.isEmpty else {
                    throw SourceError.source("当前 Codex Key 来自环境变量 \(env)，仪表进程中未设置该变量")
                }
                token = value.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                struct Auth: Decodable { let OPENAI_API_KEY: String? }
                guard let data = try? Data(contentsOf: codexRoot.appendingPathComponent("auth.json")),
                      let auth = try? JSONDecoder().decode(Auth.self, from: data),
                      let value = auth.OPENAI_API_KEY, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw SourceError.source("当前 Codex 没有 API Key，请切换到 Codex 额度来源查看订阅用量")
                }
                token = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let providers = registry ?? (try? providers()) ?? []
            let match = providers.first { provider in
                provider.baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    && provider.apiKeys.contains { $0.apiKey.trimmingCharacters(in: .whitespacesAndNewlines) == token }
            }
            // Hash only for in-memory identity checks. No credential or fingerprint is saved.
            let digest = SHA256.hash(data: Data((base.absoluteString + "\0" + token).utf8))
                .map { String(format: "%02x", $0) }.joined()
            return Target(choice: RelayChoice(id: digest, title: serviceName(match?.name ?? active.name, token: token)),
                          base: base, token: token, integration: match?.integrationType)
        }
        for provider in try registry ?? providers() {
            for (index, key) in provider.apiKeys.enumerated() {
                let selected = choice(provider, key, index: index)
                if selected.id == id {
                    let base = try Self.validatedBase(provider.baseUrl)
                    let digest = SHA256.hash(data: Data((base.absoluteString + "\0" + key.apiKey).utf8))
                        .map { String(format: "%02x", $0) }.joined()
                    return Target(choice: RelayChoice(id: digest, title: selected.title), base: base,
                                  token: key.apiKey, integration: provider.integrationType)
                }
            }
        }
        throw SourceError.source("所选中转 Key 已移除，请重新选择中转账户")
    }

    func resolve(id: String) throws -> RelayChoice { try target(id: id).choice }

    func read(id: String) async throws -> RelayReport {
        let target = try target(id: id)
        let selected = target.choice
        let base = target.base
        let token = target.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw SourceError.source("所选 Key 为空，请在 Cockpit Tools 中更新") }
        if target.integration == "new_api" {
            return try await newAPI(base, token: token, choice: selected)
        }
        if target.integration == "sub2api" {
            return try await sub2API(base, token: token, choice: selected)
        }
        let probe = try await optionalJSON(Self.cockpitURL(base, resource: "connection"), token: token)
        if let connection = probe,
           ["cockpit-tools", "cockpit-statusline"].contains(connection["product"] as? String ?? ""),
           Self.number(connection["protocolVersion"]) == 1 {
            let calendar = Calendar.current
            let todayStart = calendar.startOfDay(for: Date())
            let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart)!
            let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart)!
            let yesterday = try await optionalJSON(Self.cockpitURL(base, resource: "stats", query: [
                URLQueryItem(name: "startAt", value: String(Int64(yesterdayStart.timeIntervalSince1970 * 1000))),
                URLQueryItem(name: "endAt", value: String(Int64(todayStart.timeIntervalSince1970 * 1000)))
            ]), token: token)
            let today = try await optionalJSON(Self.cockpitURL(base, resource: "stats", query: [
                URLQueryItem(name: "startAt", value: String(Int64(todayStart.timeIntervalSince1970 * 1000))),
                URLQueryItem(name: "endAt", value: String(Int64(tomorrowStart.timeIntervalSince1970 * 1000)))
            ]), token: token)
            try Task.checkCancellation()
            return try Self.parseCockpit(connection: connection, yesterday: yesterday, today: today, choice: selected)
        }
        try Task.checkCancellation()
        do { return try await sub2API(base, token: token, choice: selected) }
        catch let error as RelayHTTPError where error.stopsProbing { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { return try await newAPI(base, token: token, choice: selected) }
    }

    static func cockpitURL(_ base: URL, resource: String, query: [URLQueryItem] = []) -> URL {
        let prefix = base.path.hasSuffix("/v1") ? "cockpit/" : "v1/cockpit/"
        var components = URLComponents(url: base.appendingPathComponent(prefix + resource), resolvingAgainstBaseURL: false)!
        components.queryItems = query.isEmpty ? nil : query
        return components.url!
    }

    static func parseCockpit(connection: [String: Any], yesterday: [String: Any]?, today: [String: Any]?,
                             choice: RelayChoice) throws -> RelayReport {
        let budget = connection["budget"] as? [String: Any] ?? [:]
        let display = connection["quotaDisplay"] as? [String: Any] ?? [:]
        let previousDay = yesterday?["ready"] as? Bool == true ? yesterday?["summary"] as? [String: Any] ?? [:] : [:]
        let daily = today?["ready"] as? Bool == true ? today?["summary"] as? [String: Any] ?? [:] : [:]
        let accountBalance = number(display["balanceUsd"])
        return try useful(RelayReport(
            choice: choice, balance: accountBalance ?? number(budget["remainingMicrousd"]).map { $0 / 1_000_000 },
            todayCost: number(daily["estimatedCostUsd"]), yesterdayCost: number(previousDay["estimatedCostUsd"]),
            unit: "USD", balanceTitle: accountBalance == nil ? "Key 预算余额" : "账户余额",
            todayTokens: number(daily["totalTokens"]), todayRequests: number(daily["requestCount"]), costsEstimated: true))
    }

    static func validatedBase(_ text: String) throws -> URL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)) else {
            throw SourceError.source("余额接口需要 HTTPS 地址（本机回环地址可使用 HTTP）")
        }
        return url
    }

    /// A missing optional endpoint may leave a field blank. A refusal, redirect,
    /// cancellation or rate limit must stop the entire sequence of requests.
    private func optionalJSON(_ url: URL, token: String) async throws -> [String: Any]? {
        do { return try await json(url, token: token) }
        catch let error as RelayHTTPError where error.stopsProbing { throw error }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private func json(_ url: URL, token: String) async throws -> [String: Any] {
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // A streaming read bounds memory even if a server sends a very large response.
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectGuard)
        guard let response = response as? HTTPURLResponse else {
            throw SourceError.source("余额接口没有返回 HTTP 响应")
        }
        guard response.statusCode == 200 else { throw RelayHTTPError(status: response.statusCode) }
        guard response.expectedContentLength <= 1024 * 1024 else { throw SourceError.source("余额接口响应过大") }
        var data = Data()
        if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in bytes {
            guard data.count < 1024 * 1024 else { throw SourceError.source("余额接口响应过大") }
            data.append(byte)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["success"] as? Bool) != false else {
            throw SourceError.source("余额接口没有返回有效的账单数据")
        }
        return object
    }

    private func sub2API(_ base: URL, token: String, choice: RelayChoice) async throws -> RelayReport {
        var candidates = [base.appendingPathComponent("usage")]
        if base.path.isEmpty || base.path == "/" {
            candidates.append(base.appendingPathComponent("v1/usage"))
        }
        var lastError: Error = SourceError.source("服务商未提供余额接口")
        for url in candidates {
            do { return try Self.parseUsage(try await json(url, token: token), choice: choice) }
            catch let error as RelayHTTPError where error.stopsProbing { throw error }
            catch is CancellationError { throw CancellationError() }
            catch { lastError = error }
        }
        throw lastError
    }

    private func newAPI(_ base: URL, token: String, choice: RelayChoice) async throws -> RelayReport {
        let subscription = try await json(base.appendingPathComponent("dashboard/billing/subscription"), token: token)
        var usage: [String: Any] = [:]
        do { usage = try await json(base.appendingPathComponent("dashboard/billing/usage"), token: token) }
        catch let error as RelayHTTPError where error.status == 404 { /* Usage stays unknown. */ }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        var path = base.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path == "v1" { path = "" }
        else if path.hasSuffix("/v1") { path = String(path.dropLast(3)) }
        components.path = "/" + (path.isEmpty ? "" : path + "/") + "api/usage/token/"
        let tokenUsage = try await optionalJSON(components.url!, token: token)
        try Task.checkCancellation()
        return try Self.parseBilling(subscription: subscription, usage: usage, token: tokenUsage, choice: choice)
    }

    static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
            return number.doubleValue
        }
        guard let text = value as? String, let number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              number.isFinite else { return nil }
        return number
    }

    private static func localDay(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    static func parseUsage(_ object: [String: Any], choice: RelayChoice, at: Date = Date()) throws -> RelayReport {
        let body = object["data"] as? [String: Any] ?? object
        let quota = body["quota"] as? [String: Any] ?? [:]
        let usage = body["usage"] as? [String: Any] ?? [:]
        let today = usage["today"] as? [String: Any] ?? [:]
        let yesterday = (usage["yesterday"] as? [String: Any])
            ?? (usage["previous_day"] as? [String: Any])
            ?? (usage["previousDay"] as? [String: Any])
            ?? [:]
        let dailyUsage = body["daily_usage"] as? [[String: Any]] ?? []
        let yesterdayDay = Calendar.current.date(byAdding: .day, value: -1, to: at).map(localDay)
        let yesterdayFromDaily = dailyUsage.first { $0["date"] as? String == yesterdayDay }
        let balance = number(body["balance"]) ?? number(body["remaining"])
        let remaining = number(quota["remaining"])
        let report = RelayReport(choice: choice, balance: balance ?? remaining,
                                 todayCost: number(today["actual_cost"]) ?? number(today["cost"]),
                                 yesterdayCost: number(yesterday["actual_cost"])
                                     ?? number(yesterday["cost"])
                                     ?? number(yesterdayFromDaily?["actual_cost"])
                                     ?? number(yesterdayFromDaily?["cost"]),
                                 unit: body["unit"] as? String ?? quota["unit"] as? String ?? "",
                                 balanceTitle: balance == nil && remaining != nil ? "Key 余额" : "账户余额",
                                 todayTokens: number(today["total_tokens"]), todayRequests: number(today["requests"]), at: at)
        return try useful(report)
    }

    static func parseBilling(subscription: [String: Any], usage: [String: Any], token: [String: Any]?,
                             choice: RelayChoice, at: Date = Date()) throws -> RelayReport {
        let data = token?["data"] as? [String: Any] ?? [:]
        let display = data["display"] as? [String: Any]
        let displayUnit = (display?["unit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let balance: Double?
        let spent: Double?
        let unit: String
        if !displayUnit.isEmpty, let display {
            // A coherent display block wins. Never mix raw quota integers with money.
            unit = displayUnit
            spent = number(display["used"])
            balance = number(display["remaining"]) ?? number(display["total"]).flatMap { total in spent.map { total - $0 } }
        } else {
            unit = ""
            spent = number(usage["total_usage"]).map { $0 / 100 }
            let limit = number(subscription["hard_limit_usd"]) ?? number(subscription["soft_limit_usd"])
                ?? number(subscription["system_hard_limit_usd"])
            let unlimited = (data["unlimited_quota"] as? Bool) == true
                || (limit == 100_000_000 && number(subscription["soft_limit_usd"]) == limit
                    && number(subscription["system_hard_limit_usd"]) == limit)
            balance = unlimited ? nil : limit.flatMap { limit in spent.map { limit - $0 } }
        }
        return try useful(RelayReport(choice: choice, balance: balance, todayCost: nil, yesterdayCost: nil,
                                      unit: unit, balanceTitle: "Key 余额", at: at))
    }

    private static func useful(_ report: RelayReport) throws -> RelayReport {
        guard report.balance != nil || report.todayCost != nil || report.yesterdayCost != nil else {
            throw SourceError.source("服务商未提供余额或花费，请在 Cockpit Tools 中核对该 Key 的用量接口")
        }
        return report
    }
}

struct RelayHTTPError: LocalizedError {
    let status: Int
    var stopsProbing: Bool { (300..<400).contains(status) || [401, 403, 429].contains(status) }
    var errorDescription: String? {
        switch status {
        case 401, 403: return "余额查询未授权，请在 Cockpit Tools 中检查所选 Key"
        case 429: return "余额查询被限流，稍后重试"
        case 300..<400: return "余额接口发生重定向，已停止查询，请核对服务商地址"
        default: return "余额接口返回 HTTP \(status)"
        }
    }
}
