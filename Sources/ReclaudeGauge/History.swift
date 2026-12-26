import Foundation

/// What we've seen of each open window, kept on disk so the burn chart survives a relaunch.
/// The API only reports the current value, so this is the only source of "when was it spent".
struct History: Codable {
    struct Sample: Codable { var t: Date; var used: Double }

    struct Log: Codable {
        /// A provider/account change must not become a usage spike. Only the opaque
        /// context identifier is persisted, never account names or relay credentials.
        var scope: String?
        var resetsAt: Date?
        var samples: [Sample] = []

        @discardableResult
        mutating func record(used: Double, resetsAt new: Date, at: Date, scope nextScope: String? = nil) -> Bool {
            if scope != nextScope || resetsAt.map({ abs(new.timeIntervalSince($0)) > 90 }) == true {
                samples.removeAll(keepingCapacity: true)
            }
            let changed = resetsAt != new || scope != nextScope
            scope = nextScope
            resetsAt = new
            if let last = samples.last {
                if at == last.t, last.used != used {
                    samples[samples.count - 1].used = used
                    return true
                }
                guard at > last.t else { return changed }
                if abs(last.used - used) < 0.0005 && at.timeIntervalSince(last.t) < 300 { return changed }
            }
            samples.append(Sample(t: at, used: used))
            return true
        }
    }

    /// One log per metric.
    var logs: [String: Log] = [:]

    static var url: URL {
        AppPaths.dir.appendingPathComponent("history.json")
    }

    static func load(from url: URL) -> History {
        guard let data = try? Data(contentsOf: url),
              let h = try? JSONDecoder().decode(History.self, from: data) else { return History() }
        return h
    }

    func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
