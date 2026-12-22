import Foundation

enum UsageProvider: String, CaseIterable {
    case recodex, reclaude

    /// The raw value remains `recodex` for existing UserDefaults and history files.
    /// The displayed name follows the official Codex client supported by this source.
    var title: String { self == .recodex ? "Codex" : "Reclaude" }
    var other: Self { self == .recodex ? .reclaude : .recodex }
    var directory: URL { self == .recodex ? RecodexSource.directory : ReclaudeSource.root }

    static func initial(defaults: UserDefaults = .standard) -> Self {
        if let value = defaults.string(forKey: "usageProvider"), let saved = Self(rawValue: value) {
            return saved
        }
        // Preserve existing custom metrics. The Codex client writes sessions locally.
        let fm = FileManager.default
        let installed = fm.fileExists(atPath: RecodexSource.directory.path)
            || fm.fileExists(atPath: "/Applications/ReCodex.app")
            || fm.fileExists(atPath: fm.homeDirectoryForCurrentUser.appendingPathComponent(".recodex").path)
        return installed && MeterConfig.stamp == nil ? .recodex : .reclaude
    }
}

/// A plan may provide just one weekly limit, or two windows in either order.
struct RecodexReport: Equatable {
    struct Limit: Equatable {
        let minutes: Int
        let used: Double
        let reset: Date?
    }

    let at: Date
    let limits: [Limit]
    let plan: String?
    /// Provider ID from session metadata. It keeps quotas from multiple Codex providers separate.
    let provider: String?

    init(at: Date, limits: [Limit], plan: String?, provider: String? = nil) {
        self.at = at
        self.limits = limits
        self.plan = plan
        self.provider = provider
    }

    var resetCount: Int { limits.count { $0.reset != nil } }

    func active(at now: Date) -> [Limit] {
        limits.filter { ($0.reset ?? .distantFuture) > now }
    }

    /// Some events omit reset times. Only reuse a confirmed reset in the same rollout,
    /// with the same plan, window and percentage. Never reintroduce an absent window.
    func fillingResets(from earlier: Self) -> Self? {
        guard earlier.provider == provider, earlier.plan == plan, earlier.at <= at,
              at.timeIntervalSince(earlier.at) <= 1800,
              limits.map(\.minutes) == earlier.limits.map(\.minutes),
              limits.map(\.used) == earlier.limits.map(\.used) else { return nil }
        let filled = zip(limits, earlier.limits).map { limit, previous -> Limit in
            guard limit.reset == nil, let reset = previous.reset, reset > at else { return limit }
            return previous
        }
        return Self(at: at, limits: filled, plan: plan, provider: provider)
    }
}

/// Read only session metadata and quota events. I/O and decoding stay off the UI thread.
actor RecodexSource {
    static var directory: URL {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return home.appendingPathComponent("sessions", isDirectory: true)
    }

    private struct CachedFile {
        let modified: Date
        let size: Int
        let report: RecodexReport?
    }

    private let root: URL
    private var cache: [URL: CachedFile] = [:]

    init(root: URL = RecodexSource.directory) {
        self.root = root
    }

    func read() throws -> RecodexReport {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw SourceError.source("找不到 Codex 会话目录，请先完成一次 Codex 请求")
        }
        // A restored or copied file can have an earlier mtime than its quota event.
        // Use metadata only to invalidate the cache. Compare event times across sessions.
        let resourceKeys = Set(keys)
        // A single Codex directory can contain sessions from several providers.
        // Keep the latest event for each provider before choosing the reading to show.
        var reportsByProvider: [String: RecodexReport] = [:]
        var nextCache: [URL: CachedFile] = [:]
        for case let url as URL in items where url.pathExtension == "jsonl" && url.lastPathComponent.hasPrefix("rollout-") {
            try Task.checkCancellation()
            guard let attrs = try? url.resourceValues(forKeys: resourceKeys), attrs.isRegularFile == true,
                  let modified = attrs.contentModificationDate, let size = attrs.fileSize else { continue }
            let report: RecodexReport?
            if let cached = cache[url], cached.modified == modified, cached.size == size {
                report = cached.report
            } else {
                guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
                defer { try? handle.close() }
                do { report = try Self.readFile(handle, size: size) }
                catch is CancellationError { throw CancellationError() }
                catch { continue }  // A rotating file must not hide another valid session.
            }
            nextCache[url] = CachedFile(modified: modified, size: size, report: report)
            if let report {
                let key = report.provider ?? ""
                if report.at > (reportsByProvider[key]?.at ?? .distantPast) {
                    reportsByProvider[key] = report
                }
            }
        }
        cache = nextCache
        guard !reportsByProvider.isEmpty else { throw SourceError.source("暂无 Codex 额度，请先发送一条消息") }

        // Events without a reset are still useful, but they cannot identify the
        // active server-side window. Prefer a provider with at least one future
        // reset, then fall back to the newest event when no provider is reliable.
        let reports = Array(reportsByProvider.values)
        let reliable = reports.filter { report in
            report.limits.contains { limit in
                guard let reset = limit.reset else { return false }
                return reset > report.at
            }
        }
        return (reliable.isEmpty ? reports : reliable).max { $0.at < $1.at }!
    }

    private struct Metadata: Decodable {
        struct Payload: Decodable { let model_provider: String? }

        let type: String
        let payload: Payload?
    }

    private static func normalizedProvider(_ value: String?) -> String? {
        guard let value else { return nil }
        let provider = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return provider.isEmpty ? nil : provider
    }

    private static func readFile(_ handle: FileHandle, size: Int) throws -> RecodexReport? {
        // Codex clients share this folder and publish the default limit_id = codex.
        var header = Data()
        while header.count < 1024 * 1024 {
            guard let block = try handle.read(upToCount: 32 * 1024), !block.isEmpty else { return nil }
            header.append(block.prefix { $0 != 10 })
            if block.contains(10) { break }
        }
        // The directory is Codex's own session store. `model_provider` is deliberately
        // not used as a whitelist because relays and custom providers can use any ID.
        guard let meta = try? JSONDecoder().decode(Metadata.self, from: header),
              meta.type == "session_meta" else { return nil }
        let provider = normalizedProvider(meta.payload?.model_provider)

        // Work backwards in chunks. Ignore an incomplete last record and reassemble split lines.
        let start = max(header.count + 1, size - 4 * 1024 * 1024)
        var end = size
        var carry = Data()
        var latest: RecodexReport?
        let marker = Data("\"rate_limits\"".utf8)
        while end > start {
            try Task.checkCancellation()
            let offset = max(start, end - 64 * 1024)
            try handle.seek(toOffset: UInt64(offset))
            guard var block = try handle.read(upToCount: end - offset) else { break }
            block.append(carry)
            let lines = block.split(separator: 10, omittingEmptySubsequences: false)
            let first = offset == header.count + 1 ? 0 : 1
            for line in lines.dropFirst(first).reversed() where !line.isEmpty && line.count <= 32 * 1024 {
                guard line.range(of: marker) != nil, let event = parseEvent(line, provider: provider) else { continue }
                if let recent = latest {
                    guard let filled = recent.fillingResets(from: event) else { return recent }
                    latest = filled
                } else {
                    latest = event
                }
                if let latest, latest.limits.allSatisfy({ $0.reset != nil }) { return latest }
            }
            carry = Data(lines[0].prefix(32 * 1024))
            end = offset
        }
        return latest
    }

    private struct Limits: Decodable {
        private enum Key: String, CodingKey {
            case limit_id, plan_type, primary, secondary, used_percent, window_minutes, resets_at
        }
        let plan: String?
        let windows: [RecodexReport.Limit]

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            let id = try fields.decodeIfPresent(String.self, forKey: .limit_id)
            plan = try? fields.decode(String.self, forKey: .plan_type)
            guard id == nil || id == "codex" else { windows = []; return }
            // An incomplete primary must not hide a valid secondary (or vice versa).
            var valid: [RecodexReport.Limit] = []
            for key in [Key.primary, .secondary] {
                guard let w = try? fields.nestedContainer(keyedBy: Key.self, forKey: key),
                      let minutes = try? w.decode(Int.self, forKey: .window_minutes),
                      let percent = try? w.decode(Double.self, forKey: .used_percent),
                      (1...525600).contains(minutes), (0...100).contains(percent),
                      !valid.contains(where: { $0.minutes == minutes }) else { continue }
                let seconds = try? w.decode(Double.self, forKey: .resets_at)
                let reset = seconds.flatMap { $0 > 0 && $0 < 1e11 ? Date(timeIntervalSince1970: $0) : nil }
                valid.append(.init(minutes: minutes, used: percent / 100, reset: reset))
            }
            windows = valid.sorted { $0.minutes < $1.minutes }
        }
    }

    private struct Event: Decodable {
        struct Payload: Decodable {
            let type: String
            let rate_limits: Limits?
        }
        let timestamp: String
        let type: String
        let payload: Payload
    }

    static func parseEvent(_ data: Data, provider: String? = nil) -> RecodexReport? {
        guard let event = try? JSONDecoder().decode(Event.self, from: data),
              event.type == "event_msg",
              ["token_count", "codex.rate_limits"].contains(event.payload.type),
              let rateLimits = event.payload.rate_limits,
              let time = ReclaudeSource.date(event.timestamp) else { return nil }
        let r = rateLimits
        guard !r.windows.isEmpty else { return nil }
        return RecodexReport(at: time, limits: r.windows, plan: r.plan,
                             provider: normalizedProvider(provider))
    }
}
