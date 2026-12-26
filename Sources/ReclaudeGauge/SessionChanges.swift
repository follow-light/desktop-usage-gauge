import CoreServices
import Foundation

/// One recursive invalidation signal for the sessions directory, independent of
/// session count. The callback deliberately ignores event paths and contents.
final class SessionChanges {
    private final class Flag {
        private let lock = NSLock()
        private var dirty = true

        func mark() { lock.withLock { dirty = true } }
        func take() -> Bool {
            lock.withLock {
                defer { dirty = false }
                return dirty
            }
        }
    }

    private let stream: FSEventStreamRef
    private let flag = Flag()

    init?(root: URL) {
        guard FileManager.default.fileExists(atPath: root.path) else { return nil }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(flag).toOpaque(),
            retain: { ptr in
                guard let ptr else { return nil }
                return UnsafeRawPointer(Unmanaged<Flag>.fromOpaque(ptr).retain().toOpaque())
            },
            release: { ptr in
                if let ptr { Unmanaged<Flag>.fromOpaque(ptr).release() }
            },
            copyDescription: nil)
        let paths = [root.resolvingSymlinksInPath().path] as CFArray
        guard let created = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            if let info { Unmanaged<Flag>.fromOpaque(info).takeUnretainedValue().mark() }
        }, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)) else { return nil }
        FSEventStreamSetDispatchQueue(created, DispatchQueue(label: "local.reclaude-gauge.sessions", qos: .utility))
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return nil
        }
        stream = created
    }

    func takeChange() -> Bool { flag.take() }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
