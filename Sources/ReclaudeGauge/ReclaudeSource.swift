import Foundation

struct UsageReading {
    struct Window {
        var used: Double      // 0...1
        var resetsAt: Date?   // nil = no window open
    }
    /// A weekly allowance scoped to one model family (e.g. "Fable"), when the account has one.
    struct Model {
        var name: String
        var window: Window
    }
    var session: Window
    var weekly: Window
    var models: [Model] = []
}

enum SourceError: Error {
    case notInstalled, noAccount, noUsage, unavailable, badResponse, source(String)

    var message: String {
        switch self {
        case .notInstalled: return "没找到 reclaude（~/.rec/claude），先运行 rec login"
        case .noAccount:    return "reclaude 还没有选中账号"
        case .noUsage:      return "reclaude 还没拉到用量，打开一次 rec 即可"
        case .unavailable:  return "reclaude 报告用量暂不可用"
        case .badResponse:  return "reclaude 用量文件的格式变了"
        case .source(let s): return s
        }
    }
}

/// Reads the usage reclaude already keeps for the selected account:
///   ~/.rec/claude/current              → account id
///   ~/.rec/claude/accounts/<id>/usage.json
/// reclaude fetches the numbers itself, so we never touch tokens or the network.
enum ReclaudeSource {
    static var root: URL {
        if let custom = ProcessInfo.processInfo.environment["RECLAUDE_HOME"] {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".rec/claude", isDirectory: true)
    }

    /// The account reclaude currently has selected.
    static func currentAccount() -> String? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("current")),
              let id = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty else { return nil }
        return id
    }

    static func usageFile(for account: String) -> URL {
        root.appendingPathComponent("accounts", isDirectory: true)
            .appendingPathComponent(account, isDirectory: true)
            .appendingPathComponent("usage.json")
    }

    /// The selected account's reading and when reclaude fetched it.
    static func read() throws -> (account: String, reading: UsageReading, at: Date) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { throw SourceError.notInstalled }
        guard let account = currentAccount() else { throw SourceError.noAccount }
        let file = usageFile(for: account)
        guard let data = try? Data(contentsOf: file) else { throw SourceError.noUsage }
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SourceError.badResponse }
        if top["available"] as? Bool == false { throw SourceError.unavailable }

        let reading = try parse(data)
        var at = ((try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date) ?? Date()
        if let ms = (top["fetched_at_ms"] as? NSNumber)?.doubleValue { at = Date(timeIntervalSince1970: ms / 1000) }
        return (account, reading, at)
    }

    // MARK: Parsing

    /// Accepts reclaude's usage.json, or just the `usage` object inside it.
    static func parse(_ data: Data) throws -> UsageReading {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SourceError.badResponse }
        let root = top["usage"] as? [String: Any] ?? top
        guard root.keys.contains("five_hour") || root.keys.contains("seven_day"),
              let five = window(root["five_hour"]), let seven = window(root["seven_day"])
        else { throw SourceError.badResponse }

        var models: [UsageReading.Model] = []
        func add(_ name: String, _ w: UsageReading.Window) {
            guard !models.contains(where: { $0.name.lowercased() == name.lowercased() }) else { return }
            models.append(.init(name: name, window: w))
        }
        // Per-model weekly allowances listed under `limits` (carry the display name, e.g. "Fable")…
        for limit in root["limits"] as? [[String: Any]] ?? [] where limit["kind"] as? String == "weekly_scoped" {
            guard let model = (limit["scope"] as? [String: Any])?["model"] as? [String: Any],
                  let name = model["display_name"] as? String,
                  let pct = (limit["percent"] as? NSNumber)?.doubleValue else { continue }
            add(name, .init(used: clamp(pct / 100), resetsAt: (limit["resets_at"] as? String).flatMap(date)))
        }
        // …and as seven_day_<model>.
        for key in root.keys.filter({ $0.hasPrefix("seven_day_") }).sorted() {
            guard root[key] is [String: Any], let w = window(root[key]) else { continue }
            add(String(key.dropFirst("seven_day_".count)).capitalized, w)
        }
        return UsageReading(session: five, weekly: seven, models: models)
    }

    private static func window(_ any: Any?) -> UsageReading.Window? {
        if any == nil || any is NSNull { return .init(used: 0, resetsAt: nil) }   // window not open
        guard let d = any as? [String: Any], let pct = (d["utilization"] as? NSNumber)?.doubleValue else { return nil }
        return .init(used: clamp(pct / 100), resetsAt: (d["resets_at"] as? String).flatMap(date))
    }

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
