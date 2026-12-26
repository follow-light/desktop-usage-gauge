import Foundation
import Darwin
import CoreFoundation

/// What to show and where each number comes from. Order is rank: the first metric is the headline
/// (dial arc, big countdown, menu bar), the second is the inner ring, the rest are thin rows.
///
/// ~/Library/Application Support/ReclaudeGauge/config.json — no file means the reclaude defaults below.
/// Where the app keeps its own files (config, history).
enum AppPaths {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReclaudeGauge", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
}

struct MeterConfig: Codable {
    struct Metric: Codable, Equatable {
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
        try config.validate()
        return config
    }

    /// Reject ranges that cannot be drawn or scheduled, keeping the last valid config.
    /// Report the field only; paths and command arguments may contain private data.
    func validate() throws {
        func invalid(_ message: String) -> NSError {
            NSError(domain: "ReclaudeGauge.Configuration", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard !metrics.isEmpty else { throw invalid("metrics 至少需要一个指标") }
        guard (0...100).contains(tight ?? 10) else { throw invalid("tight 应在 0 至 100 之间") }
        guard (0...100).contains(critical ?? 95) else { throw invalid("critical 应在 0 至 100 之间") }
        if let plan, plan.workPlan == nil { throw invalid("plan 的星期或时段格式不正确") }
        for (index, m) in metrics.enumerated() {
            let field = "metrics[\(index)]"
            guard Self.length(m.window) != nil else { throw invalid("\(field).window 应为 1 分钟至 365 天的有效时长") }
            guard !m.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid("\(field).name 不能为空") }
            if m.isReclaude {
                let prefix = "reclaude:seven_day_"
                guard m.source == "reclaude:five_hour" || m.source == "reclaude:seven_day"
                    || (m.source.hasPrefix(prefix) && !m.source.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces).isEmpty)
                else { throw invalid("\(field).source 不是可识别的 Reclaude 额度") }
                continue
            }
            let input = m.source == "command" ? m.command : (m.source == "file" ? m.path : nil)
            guard let input, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw invalid("\(field) 的来源或参数不完整")
            }
        }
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
        let seconds: TimeInterval
        switch unit {
        case "m": seconds = n * 60
        case "h": seconds = n * 3600
        case "d": seconds = n * 86400
        case "w": seconds = n * 7 * 86400
        default: return nil
        }
        guard (60...31_536_000).contains(seconds) else { return nil }
        return seconds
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
            data = try await run(command)
            taken = Date()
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
        func num(_ k: String) -> Double? {
            guard let n = obj[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        let used: Double
        if let p = num("used_percentage") ?? num("utilization") ?? num("percent") { used = p / 100 }
        else if let u = num("used"), let l = num("limit"), l > 0 { used = u / l }
        else { throw SourceError.source("缺少 used_percentage") }

        var resets: Date?
        if let t = num("resets_at"), t > 0 && t < 1e11 { resets = Date(timeIntervalSince1970: t) }
        else if let s = obj["resets_at"] as? String { resets = ReclaudeSource.date(s) }
        return .init(used: min(1, max(0, used)), resetsAt: resets)
    }

    /// A child of the shell can keep stdout open after the shell exits. A blocking
    /// read-to-EOF would then outlive both the timeout and a change of data source.
    static func run(_ command: String, timeout: Duration = .seconds(10)) async throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let reader = output.fileHandleForReading
        let fd = reader.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            throw SourceError.source("无法读取命令输出")
        }
        do { try process.run() } catch { throw SourceError.source("命令没跑起来") }
        defer {
            try? reader.close()
            if process.isRunning {
                // Only signal a group if this Process leads its own group.
                let pid = process.processIdentifier
                if pid > 1 { kill(getpgid(pid) == pid ? -pid : pid, SIGKILL) }
            }
        }
        let deadline = ContinuousClock.now + timeout
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw SourceError.source("命令执行超时") }
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                guard data.count + count <= 1024 * 1024 else { throw SourceError.source("命令输出超过 1 MiB") }
                data.append(buffer, count: count)
                continue
            }
            if count == 0 {
                if !process.isRunning { break }
            } else if errno != EAGAIN && errno != EINTR {
                throw SourceError.source("无法读取命令输出")
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard process.terminationStatus == 0 else {
            throw SourceError.source("命令退出码 \(process.terminationStatus)")
        }
        return data
    }
}
