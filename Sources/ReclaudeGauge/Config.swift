import Foundation

/// What to show and where each number comes from. Order is rank: the first metric is the headline
/// (dial arc, big countdown, menu bar), the second is the inner ring, the rest are thin rows.
///
/// ~/Library/Application Support/ReclaudeGauge/config.json — no file means the reclaude defaults below.
/// Where the app keeps its own files (config, history).
enum AppPaths {
    static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReclaudeGauge", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
}

struct MeterConfig: Codable {
    struct Metric: Codable {
        var name: String
        /// Window length: "5h", "7d", "30m", "2w".
        var window: String
        /// "reclaude:five_hour" · "reclaude:seven_day" · "reclaude:seven_day_<model>" · "command" · "file"
        var source: String
        /// source = command: a shell command that prints a reading as JSON.
        var command: String?
        /// source = file: a JSON file holding a reading (optionally under `key`).
        var path: String?
        var key: String?

        var length: TimeInterval { MeterConfig.length(window) ?? 5 * 3600 }
        var isReclaude: Bool { source.hasPrefix("reclaude:") }
    }

    var metrics: [Metric]
    /// Also show any per-model weekly allowance reclaude reports (e.g. Fable).
    var models: Bool?
    /// Seconds between polls of commands and files. reclaude's file is checked every few seconds. Default 300.
    var refresh: Double?
    /// Seconds after which a reading is no longer shown as current. Default 1800.
    var staleAfter: Double?
    /// Amber when used% runs this many points ahead of time elapsed. Default 10.
    var tight: Double?
    /// Red at this used%. Default 95.
    var critical: Double?
    /// Working hours, e.g. { "days": "1-5", "hours": "10-19" }. With it the week's pace only moves during
    /// work time and the 5h dial shows the week's share. None = every hour counts the same.
    var plan: Plan?

    struct Plan: Codable {
        var days: String?
        var hours: String?
        var workPlan: WorkPlan? { WorkPlan(days: days ?? "1-5", hours: hours ?? "10-19") }
    }

    static let standard = MeterConfig(
        metrics: [
            Metric(name: "5 小时", window: "5h", source: "reclaude:five_hour"),
            Metric(name: "7 天", window: "7d", source: "reclaude:seven_day"),
        ],
        models: true, refresh: 300, staleAfter: 1800, tight: 10, critical: 95)

    static var url: URL { AppPaths.dir.appendingPathComponent("config.json") }

    static var stamp: Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// The config on disk, or the defaults when there is none. Throws only for a file that's there but wrong.
    static func load(from file: URL? = nil) throws -> MeterConfig {
        let url = file ?? Self.url
        guard FileManager.default.fileExists(atPath: url.path) else { return standard }
        let config = try JSONDecoder().decode(MeterConfig.self, from: Data(contentsOf: url))
        guard !config.metrics.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return config
    }

    /// Writes the defaults out so there is something to edit.
    static func createIfMissing() {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try? enc.encode(standard).write(to: url, options: .atomic)
    }

    static func length(_ s: String) -> TimeInterval? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        guard let unit = t.last, let n = Double(t.dropLast()), n > 0 else { return nil }
        switch unit {
        case "m": return n * 60
        case "h": return n * 3600
        case "d": return n * 86400
        case "w": return n * 7 * 86400
        default: return nil
        }
    }
}

/// Readings from anything that isn't reclaude: a command's output or a file, as JSON —
///   { "used_percentage": 25, "resets_at": 1795072045 }
/// `used_percentage` may instead be `utilization`, `percent`, or `used` + `limit`; `resets_at` is Unix seconds or an ISO 8601 string.
enum ExternalSource {
    /// Returns the reading and when it was taken (a file's modification time; now for a command).
    static func read(_ m: MeterConfig.Metric) async throws -> (UsageReading.Window, Date) {
        let data: Data
        var taken = Date()
        if m.source == "command", let command = m.command {
            data = try await Task.detached { try run(command) }.value
        } else if m.source == "file", let path = m.path {
            let full = (path as NSString).expandingTildeInPath
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: full)) else {
                throw SourceError.source("读不到文件")
            }
            data = d
            if let m = (try? FileManager.default.attributesOfItem(atPath: full))?[.modificationDate] as? Date { taken = m }
        } else {
            throw SourceError.source("来源没配完整")
        }
        return (try parse(data, key: m.key), taken)
    }

    static func parse(_ data: Data, key: String?) throws -> UsageReading.Window {
        guard var node = try? JSONSerialization.jsonObject(with: data) else {
            throw SourceError.source("输出不是 JSON")
        }
        // `key` is a dotted path; a number steps into an array: "usage.limits.2".
        for part in (key ?? "").split(separator: ".") {
            if let dict = node as? [String: Any], let next = dict[String(part)] { node = next }
            else if let list = node as? [Any], let i = Int(part), list.indices.contains(i) { node = list[i] }
            else { throw SourceError.source("没有 \(key ?? "") 这一段") }
        }
        if node is NSNull { return .init(used: 0, resetsAt: nil) }   // window not open
        guard let obj = node as? [String: Any] else { throw SourceError.source("\(key ?? "输出") 不是一个对象") }
        func num(_ k: String) -> Double? { (obj[k] as? NSNumber)?.doubleValue }
        let used: Double
        if let p = num("used_percentage") ?? num("utilization") ?? num("percent") { used = p / 100 }
        else if let u = num("used"), let l = num("limit"), l > 0 { used = u / l }
        else { throw SourceError.source("缺少 used_percentage") }

        var resets: Date?
        if let t = num("resets_at") { resets = Date(timeIntervalSince1970: t) }
        else if let s = obj["resets_at"] as? String { resets = ReclaudeSource.date(s) }
        return .init(used: min(1, max(0, used)), resetsAt: resets)
    }

    private static func run(_ command: String) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw SourceError.source("命令没跑起来") }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw SourceError.source("命令退出码 \(p.terminationStatus)") }
        return data
    }
}
