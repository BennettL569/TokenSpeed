import Foundation

/// Kimi Code, CLI and desktop app. Both write the same event log in different folders. A step is one
/// request and the tools it asks for; its usage is written the moment the model is done, so the rate
/// appears then.
struct KimiSource {
    private struct Log {
        var tail: JSONLTail
        var session: String
        var folder: String
        var agent: String
        var surface: Surface
        var lastLineAt: TimeInterval = 0
        /// Set while the model works on a step.
        var requestedAt: TimeInterval?
    }

    private let roots: [(path: String, surface: Surface)]
    private let desktopTitles: String
    private var logs: [String: Log] = [:]

    init(cliHome: String, desktopSupport: String) {
        roots = [
            (cliHome + "/sessions", .cli),
            (desktopSupport + "/daimon-share/daimon/runtime/kimi-code/home/sessions", .desktop),
        ]
        desktopTitles = desktopSupport + "/kimi-agent/conversation-titles.json"
    }

    var watchedFolders: [String] { roots.map(\.path) }

    mutating func start(now: TimeInterval) -> [MonitorEvent] {
        var events: [MonitorEvent] = []
        for root in roots {
            // <root>/<workspace>/<session>/agents/<agent>/wire.jsonl
            for workspace in subfolders(root.path) {
                for session in subfolders(workspace) {
                    for agent in subfolders(session + "/agents") {
                        let path = agent + "/wire.jsonl"
                        guard let modified = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date,
                              now - modified.timeIntervalSince1970 < 3600 else { continue }
                        events += filesChanged(path)
                    }
                }
            }
        }
        return events
    }

    private func subfolders(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }.map { path + "/" + $0 }
    }

    mutating func refresh(now: TimeInterval, running: [SessionKey], surfaces: Set<Surface>) -> [MonitorEvent] {
        var events: [MonitorEvent] = []
        for key in running {
            let mine = logs.values.filter { $0.session == key.id }
            let last = mine.map(\.lastLineAt).max() ?? 0
            guard let log = mine.first, surfaces.contains(log.surface), now - last < 1800 else {
                events.append(.discard(key))
                continue
            }
            events.append(.describe(key, title: title(of: log)))
        }
        logs = logs.filter { now - $0.value.lastLineAt < 7200 }
        return events
    }

    /// Reads what known logs gained since the last call; only those of running sessions unless `all`.
    mutating func poll(all: Bool, isRunning: (SessionKey) -> Bool) -> [MonitorEvent] {
        let paths = logs.filter { (all || isRunning(SessionKey(.kimi, $0.value.session))) && $0.value.tail.hasNews }.map(\.key)
        return paths.sorted().flatMap { filesChanged($0) }
    }

    private func title(of log: Log) -> String? {
        guard let state = JSONObject(contentsOf: log.folder + "/state.json") else { return nil }
        if let title = state.string("title"), !title.isEmpty { return title }
        if let conversation = state.object("custom")?.string("conversationKey"),
           let title = JSONObject(contentsOf: desktopTitles)?.string(conversation), !title.isEmpty { return title }
        if let prompt = state.string("lastPrompt")?.split(whereSeparator: \.isNewline).first { return String(prompt.prefix(80)) }
        return state.string("cwd").map { ($0 as NSString).lastPathComponent }
    }

    mutating func filesChanged(_ path: String) -> [MonitorEvent] {
        guard path.hasSuffix("/wire.jsonl"), var log = logs[path] ?? open(path) else { return [] }
        let key = SessionKey(.kimi, log.session)
        var events: [MonitorEvent] = [.describe(key, surface: log.surface)]
        for line in log.tail.newLines() {
            guard line.count < 1 << 20, let entry = JSONObject(line), let time = entry.milliseconds("time") else { continue }
            log.lastLineAt = time
            let event = entry.object("event")
            switch (entry.string("type"), event?.string("type")) {
            case ("turn.prompt", _):
                events.append(.running(key, at: time))
            case ("turn.ended", _):
                events.append(.requestEnded(key, stream: log.agent, result: nil, at: time))
                if log.agent == "main" { events.append(.stopped(key, at: time)) }
            case ("usage.record", _):
                // Outside a step it is the bill for something else, like naming the session.
                guard let start = log.requestedAt else { continue }
                log.requestedAt = nil
                let result = entry.object("usage")?.int("output").map { RequestResult(outputTokens: $0, seconds: time - start) }
                events.append(.describe(key, model: entry.string("model")))
                events.append(.requestEnded(key, stream: log.agent, result: result, at: time))
            case ("interaction.request", _):
                events.append(.attention(key, true, at: time))
            case ("interaction.resolved", _):
                events.append(.attention(key, false, at: time))
            case (_, "step.begin"):
                log.requestedAt = time
                events.append(.requestStarted(key, stream: log.agent, model: nil, at: time))
            case (_, "step.end"):
                guard log.requestedAt != nil else { continue }
                log.requestedAt = nil
                events.append(.requestEnded(key, stream: log.agent, result: event.flatMap(Self.result), at: time))
            default: continue
            }
        }
        logs[path] = log
        return events
    }

    /// For a step without a usage record. First-token wait plus decoding: the desktop app's server often
    /// delivers a whole step at once, so decoding alone can read as thousands of tokens per second.
    private static func result(_ step: JSONObject) -> RequestResult? {
        guard let output = step.object("usage")?.int("output"), let wait = step.double("llmFirstTokenLatencyMs") else { return nil }
        let decode = step.double("llmServerDecodeMs") ?? step.double("llmStreamDurationMs") ?? 0
        return RequestResult(outputTokens: output, seconds: (wait + decode) / 1000)
    }

    private func open(_ path: String) -> Log? {
        guard let root = roots.first(where: { path.hasPrefix($0.path + "/") }) else { return nil }
        let parts = path.dropFirst(root.path.count + 1).split(separator: "/")
        // The desktop app names conversations in throwaway sessions of their own.
        guard parts.count == 5, !parts[1].hasPrefix("ctitle-") else { return nil }
        return Log(tail: JSONLTail(path: path), session: String(parts[1]),
                   folder: "\(root.path)/\(parts[0])/\(parts[1])", agent: String(parts[3]), surface: root.surface)
    }
}
