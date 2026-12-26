import Foundation
import CoreFoundation

struct UsageReading: Equatable {
    struct Window: Equatable {
        var used: Double      // 0...1
        var resetsAt: Date?   // nil = no window open
    }
    /// A weekly allowance scoped to one model family (e.g. "Fable"), when the account has one.
    struct Model: Equatable {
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
    static func currentAccount(in directory: URL = root) -> String? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("current")),
              let id = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty, id != ".", id != "..", !id.contains("/") else { return nil }
        return id
    }

    static func usageFile(for account: String, in directory: URL = root) -> URL {
        directory.appendingPathComponent("accounts", isDirectory: true)
            .appendingPathComponent(account, isDirectory: true)
            .appendingPathComponent("usage.json")
    }

    /// File access stays off the main thread. Check 'current' every time, but decode
    /// usage.json only when it was changed, replaced or the selected account changed.
    actor Reader {
        private let directory: URL
        private struct Stamp: Equatable {
            let account: String
            let modified: Date
            let size: Int
            let inode: UInt64
        }
        private var cached: (Stamp, UsageReading, Date)?
        private(set) var decodeCount = 0

        init(directory: URL = ReclaudeSource.root) { self.directory = directory }

        func read() throws -> (account: String, reading: UsageReading, at: Date) {
            let fm = FileManager.default
            guard fm.fileExists(atPath: directory.path) else { throw SourceError.notInstalled }
            guard let account = currentAccount(in: directory) else { throw SourceError.noAccount }
            let file = usageFile(for: account, in: directory)
            guard let attrs = try? fm.attributesOfItem(atPath: file.path),
                  let modified = attrs[.modificationDate] as? Date else { throw SourceError.noUsage }
            let stamp = Stamp(account: account, modified: modified,
                              size: (attrs[.size] as? NSNumber)?.intValue ?? -1,
                              inode: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
            if let (last, reading, time) = cached, stamp == last { return (account, reading, time) }
            guard let data = try? Data(contentsOf: file) else { throw SourceError.noUsage }
            decodeCount += 1
            let (reading, time) = try decode(data)
            let at = time ?? modified
            cached = (stamp, reading, at)
            return (account, reading, at)
        }
    }

    // MARK: Parsing

    /// Accepts reclaude's usage.json, or just the usage object inside it.
    static func parse(_ data: Data) throws -> UsageReading { try decode(data).0 }

    private static func decode(_ data: Data) throws -> (UsageReading, Date?) {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SourceError.badResponse }
        if top["available"] as? Bool == false { throw SourceError.unavailable }
        let at = number(top["fetched_at_ms"]).flatMap { $0 > 0 && $0 < 1e14 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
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
                  let pct = number(limit["percent"]) else { continue }
            add(name, .init(used: clamp(pct / 100), resetsAt: (limit["resets_at"] as? String).flatMap(date)))
        }
        // …and as seven_day_<model>.
        for key in root.keys.filter({ $0.hasPrefix("seven_day_") }).sorted() {
            guard root[key] is [String: Any], let w = window(root[key]) else { continue }
            add(String(key.dropFirst("seven_day_".count)).capitalized, w)
        }
        return (UsageReading(session: five, weekly: seven, models: models), at)
    }

    private static func number(_ input: Any?) -> Double? {
        guard let n = input as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    private static func window(_ any: Any?) -> UsageReading.Window? {
        if any == nil || any is NSNull { return .init(used: 0, resetsAt: nil) }   // window not open
        guard let d = any as? [String: Any], let pct = number(d["utilization"]) else { return nil }
        return .init(used: clamp(pct / 100), resetsAt: (d["resets_at"] as? String).flatMap(date))
    }

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    static func date(_ s: String) -> Date? {
        (try? Date(s, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(s, strategy: .iso8601))
    }
}
