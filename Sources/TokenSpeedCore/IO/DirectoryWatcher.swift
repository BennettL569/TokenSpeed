import CoreServices
import Foundation

/// Reports changed files under a few folders, through FSEvents. Costs nothing while nothing changes.
final class DirectoryWatcher {
    private final class Box {
        let handler: @Sendable ([String]) -> Void
        init(_ handler: @escaping @Sendable ([String]) -> Void) { self.handler = handler }
    }

    private let folders: [String]
    private let latency: TimeInterval
    private let handler: @Sendable ([String]) -> Void
    private let queue = DispatchQueue(label: "app.tokenspeed.files")
    private var watched: [String] = []
    private var stream: FSEventStreamRef?

    init(folders: [String], latency: TimeInterval = 0.08, handler: @escaping @Sendable ([String]) -> Void) {
        self.folders = folders
        self.latency = latency
        self.handler = handler
        refresh()
    }

    /// Takes in folders that have appeared since, as when a tool is installed while the app runs.
    /// Returns whether there were any.
    @discardableResult
    func refresh() -> Bool {
        let existing = folders.filter { FileManager.default.fileExists(atPath: $0) }
        guard existing != watched else { return false }
        stop()
        watched = existing
        start()
        return true
    }

    private func start() {
        // FSEvents reports real paths, while callers know a folder by the name they gave, which may be a link.
        let roots = watched.map { (given: $0, real: Self.realPath($0)) }
        guard !roots.isEmpty else { return }
        let box = Box { [handler] paths in
            handler(paths.map { path in
                guard let root = roots.first(where: { path.hasPrefix($0.real + "/") }) else { return path }
                return root.given + path.dropFirst(root.real.count)
            })
        }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: nil,
            release: { info in info.map { Unmanaged<Box>.fromOpaque($0).release() } },
            copyDescription: nil
        )
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes
        stream = FSEventStreamCreate(nil, { _, info, _, paths, _, _ in
            guard let info, let paths = unsafeBitCast(paths, to: CFArray.self) as? [String] else { return }
            Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().handler(paths)
        }, &context, roots.map(\.real) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    private func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }

    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
