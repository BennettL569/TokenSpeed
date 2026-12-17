import Foundation

/// CodeX, from the session logs both surfaces write. Gives the speed of each finished request;
/// `CodexMeter` adds the live numbers, and `CodexDaemonClient` those of terminal sessions without it.
struct CodexSource {
    private struct Log {
        var tail: JSONLTail
        var thread: String
        var root: String
        var surface: Surface
        var originator: String
        /// The model the turn asks for, and the one that answered last.
        var model: String?
        var servedModel: String?
        var requestStartedAt: TimeInterval?
        /// Set while the model works, unlike `requestStartedAt` not while tools run.
        var openSince: TimeInterval?
        var pendingCalls: Set<String> = []
        var lastLineAt: TimeInterval = 0
    }

    let home: String
    private var logs: [String: Log] = [:]
    private var titles: [String: (title: String, checkedAt: TimeInterval)] = [:]

    init(home: String) { self.home = home }

    var watchedFolders: [String] { [home + "/sessions"] }

    /// Threads with a turn under way that a terminal started: the ones the daemon may know live.
    private(set) var activeTerminalThreads: [String: String] = [:]

    private var stateDatabase: SQLiteReader? {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        let version = { (name: String) in Int(name.dropFirst("state_".count).dropLast(".sqlite".count)) ?? 0 }
        return files.filter { $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }
            .max { version($0) < version($1) }
            .flatMap { SQLiteReader(path: home + "/" + $0) }
    }

    /// The threads whose model was at work from `time` on, for one client and model: [thread: session].
    func threadsAtWork(originator: String, model: String, since time: TimeInterval) -> [String: String] {
        let atWork = logs.values.filter { log in
            let models = [log.model, log.servedModel].compactMap { $0.map(Self.label) }
            return Self.label(log.originator) == Self.label(originator) && (log.openSince ?? .infinity) <= time
                && (models.isEmpty || models.contains(Self.label(model)))
        }
        return Dictionary(atWork.map { ($0.thread, $0.root) }) { first, _ in first }
    }

    /// The client a thread belongs to, as its counters spell it.
    func client(of thread: String) -> String? { logs.values.first { $0.thread == thread }.map { Self.label($0.originator) } }

    /// How CodeX writes a name in its counters: "Codex Desktop" becomes "Codex_Desktop".
    static func label(_ name: String) -> String {
        String(name.unicodeScalars.map { scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || (48...57).contains(scalar.value) || "._-/".unicodeScalars.contains(scalar)) ? Character(scalar) : "_"
        })
    }

    /// Tokens of the reply a thread finished last that CodeX streamed visibly, for checking the counters.
    struct Finished: Sendable, Equatable {
        var originator: String
        var model: String
        var visibleTokens: Int
        var at: TimeInterval
    }

    private(set) var lastFinished: Finished?
    private var interrupted: Set<String> = []

    /// True once after a reply of this client was cut off.
    mutating func takeInterruption(of originator: String) -> Bool { interrupted.remove(Self.label(originator)) != nil }

    mutating func refresh(now: TimeInterval, running: [SessionKey], surfaces: Set<Surface>) -> [MonitorEvent] {
        var events: [MonitorEvent] = []
        for key in running {
            let mine = logs.values.filter { $0.root == key.id }
            let last = mine.map(\.lastLineAt).max() ?? 0
            let surface = mine.first?.surface ?? .cli
            // A crash leaves the turn open in the log forever.
            if !surfaces.contains(surface) || now - last > 1800 {
                events.append(.discard(key))
                activeTerminalThreads = activeTerminalThreads.filter { $0.value != key.id }
            } else if let title = title(of: key.id, now: now) {
                events.append(.describe(key, title: title))
            }
        }
        logs = logs.filter { now - $0.value.lastLineAt < 7200 }
        return events
    }

    /// Reads what known logs gained since the last call; only those of running sessions unless `all`.
    mutating func poll(all: Bool, isRunning: (SessionKey) -> Bool) -> [MonitorEvent] {
        let paths = logs.filter { (all || isRunning(SessionKey(.codex, $0.value.root))) && $0.value.tail.hasNews }.map(\.key)
        return paths.sorted().flatMap { filesChanged($0) }
    }

    /// Finds threads that came alive lately: a turn in an old session writes to an old log.
    mutating func discover(now: TimeInterval, within seconds: TimeInterval) -> [MonitorEvent] {
        let recent = stateDatabase?.query(
            "SELECT rollout_path FROM threads WHERE updated_at_ms > ? ORDER BY updated_at_ms DESC LIMIT 20",
            [.int(Int64((now - seconds) * 1000))]
        ) { $0.string(0) } ?? []
        return recent.filter { logs[$0] == nil }.flatMap { filesChanged($0) }
    }

    private mutating func title(of thread: String, now: TimeInterval) -> String? {
        if let known = titles[thread], now - known.checkedAt < 10 { return known.title }
        let row = stateDatabase?.query("SELECT name, title, cwd FROM threads WHERE id = ?", [.text(thread)]) { row -> String? in
            let candidates = [row.string(0), row.string(1), row.string(2).map { ($0 as NSString).lastPathComponent }]
            return candidates.compactMap { $0?.split(whereSeparator: \.isNewline).first.map(String.init) }.first { !$0.isEmpty }
        }.first
        guard let row else { return titles[thread]?.title }
        titles[thread] = (String(row.prefix(80)), now)
        return titles[thread]?.title
    }

    mutating func filesChanged(_ path: String) -> [MonitorEvent] {
        guard path.hasSuffix(".jsonl"), (path as NSString).lastPathComponent.hasPrefix("rollout-") else { return [] }
        guard var log = logs[path] ?? open(path) else { return [] }
        let key = SessionKey(.codex, log.root)
        var events: [MonitorEvent] = [.describe(key, surface: log.surface)]
        for line in log.tail.newLines() {
            guard line.count < 1 << 20 || line.contains(#""type":"token_usage_record""#), let entry = JSONObject(line),
                  let time = entry.time("timestamp"), let payload = entry.object("payload") else { continue }
            log.lastLineAt = time
            switch (entry.string("type"), payload.string("type")) {
            case ("turn_context", _):
                log.model = payload.string("model") ?? log.model
                events.append(.describe(key, model: payload.string("model")))
            case ("event_msg", "task_started"):
                log.pendingCalls = []
                log.requestStartedAt = time
                log.openSince = time
                if log.surface == .cli { activeTerminalThreads[log.thread] = log.root }
                events.append(.requestStarted(key, stream: log.thread, model: nil, at: time))
            case ("event_msg", "task_complete"), ("event_msg", "turn_aborted"):
                if payload.string("type") == "turn_aborted" { interrupted.insert(Self.label(log.originator)) }
                log.requestStartedAt = nil
                log.openSince = nil
                activeTerminalThreads[log.thread] = nil
                events.append(.requestEnded(key, stream: log.thread, result: nil, at: time))
                if log.thread == log.root { events.append(.stopped(key, at: time)) }
            case ("response_item", "function_call"), ("response_item", "custom_tool_call"), ("response_item", "local_shell_call"):
                if let call = payload.string("call_id") { log.pendingCalls.insert(call) }
            case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"):
                if let call = payload.string("call_id") { log.pendingCalls.remove(call) }
                // The next request goes out once the last of the parallel calls is back.
                guard log.pendingCalls.isEmpty else { continue }
                log.requestStartedAt = time
                log.openSince = time
                events.append(.requestStarted(key, stream: log.thread, model: nil, at: time))
            case ("token_usage_record", _):
                let result = log.requestStartedAt.flatMap { start in
                    payload.object("usage")?.int("output_tokens").map { RequestResult(outputTokens: $0, seconds: time - start) }
                }
                if log.requestStartedAt == nil { events.append(.running(key, at: time)) }
                // Without a tool call in between, the next request follows this one directly.
                log.requestStartedAt = time
                log.openSince = log.pendingCalls.isEmpty ? time : nil
                log.servedModel = payload.string("model")
                if let usage = payload.object("usage"), let output = usage.int("output_tokens") {
                    lastFinished = Finished(originator: log.originator, model: payload.string("model") ?? log.model ?? "",
                                            visibleTokens: output - (usage.int("reasoning_output_tokens") ?? 0), at: time)
                }
                events.append(.describe(key, model: payload.string("model")))
                events.append(.requestEnded(key, stream: log.thread, result: result, at: time))
            default: continue
            }
        }
        logs[path] = log
        return events
    }

    private func open(_ path: String) -> Log? {
        guard let first = JSONLTail.firstLine(of: path), let meta = JSONObject(first)?.object("payload"),
              let thread = meta.string("id") else { return nil }
        let originator = meta.string("originator") ?? ""
        return Log(
            tail: JSONLTail(path: path), thread: thread,
            // Subagents carry the id of the session that started them.
            root: meta.string("session_id") ?? meta.string("parent_thread_id") ?? thread,
            surface: originator.localizedCaseInsensitiveContains("desktop") ? .desktop : .cli,
            originator: originator
        )
    }
}
