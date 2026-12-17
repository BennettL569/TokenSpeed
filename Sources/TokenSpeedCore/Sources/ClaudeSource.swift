import Foundation

/// Claude Code, both surfaces. `~/.claude/sessions` says which sessions are busy and what they are
/// called; the transcript gives the speed of each finished request. With the plugin installed the
/// live numbers come from there instead and the transcript is left alone.
struct ClaudeSource {
    private struct Registered {
        var modified: Date
        var session: String
        var pid: Int32
        var status: String
        var since: TimeInterval
        var entrypoint: String
        var name: String?
        var directory: String?
    }

    private struct Transcript {
        var tail: JSONLTail
        var session: String
        var stream: String
        var lastInputAt: TimeInterval?
        var reply: Reply?
    }

    /// One reply is written as several lines, one per block, each with the block's own time and all
    /// with the whole reply's token count. The last line's time is when the reply ended.
    private struct Reply {
        var id: String
        var startedAt: TimeInterval?
        var endedAt: TimeInterval
        var outputTokens: Int?
        var isReported = false

        var result: RequestResult? {
            guard let startedAt, let outputTokens else { return nil }
            return RequestResult(outputTokens: outputTokens, seconds: endedAt - startedAt)
        }
    }

    let home: String
    private var registered: [String: Registered] = [:]
    private var transcripts: [String: Transcript] = [:]
    /// When each busy session's current turn began.
    private var turns: [String: TimeInterval] = [:]
    /// Sessions whose plugin has reported; their transcript would only repeat it.
    private var pluginSessions: Set<String> = []

    init(home: String) { self.home = home }

    var watchedFolders: [String] { [home + "/projects"] }

    /// Reads the session registry. Cheap: unchanged files are not opened again.
    mutating func refresh(now: TimeInterval) -> [MonitorEvent] {
        let folder = home + "/sessions"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        var seen: Set<String> = []
        var events: [MonitorEvent] = []
        for name in names where name.hasSuffix(".json") {
            let path = folder + "/" + name
            guard let modified = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date else { continue }
            seen.insert(path)
            if registered[path]?.modified != modified, let file = JSONObject(contentsOf: path),
               let session = file.string("sessionId"), let pid = file.int("pid") {
                registered[path] = Registered(
                    modified: modified, session: session, pid: Int32(pid),
                    status: file.string("status") ?? "idle",
                    since: file.milliseconds("statusUpdatedAt") ?? now,
                    entrypoint: file.string("entrypoint") ?? "cli",
                    name: file.string("name"), directory: file.string("cwd")
                )
            }
        }
        registered = registered.filter { seen.contains($0.key) }

        var busy: Set<String> = []
        for entry in registered.values where entry.status == "busy" || entry.status == "waiting" {
            guard ProcessScanner.isAlive(entry.pid) else { continue }
            busy.insert(entry.session)
            let key = SessionKey(.claude, entry.session)
            events.append(description(of: entry))
            if turns[entry.session] == nil {
                turns[entry.session] = min(entry.since, now)
                events.append(.running(key, at: min(entry.since, now)))
                if !pluginSessions.contains(entry.session) { events += openTranscripts(of: entry.session) }
            }
            events.append(.attention(key, entry.status == "waiting", at: entry.since))
        }
        for (session, _) in turns where !busy.contains(session) {
            turns[session] = nil
            transcripts = transcripts.filter { $0.value.session != session }
            events.append(.stopped(SessionKey(.claude, session), at: now))
        }
        return events
    }

    mutating func pluginReported(session: String) { pluginSessions.insert(session) }

    /// Name and surface of a registered session. Nil for a `claude -p` run that isn't in the registry;
    /// its plugin still reports it.
    func description(ofSession session: String) -> MonitorEvent? {
        registered.values.first { $0.session == session }.map(description)
    }

    private func description(of entry: Registered) -> MonitorEvent {
        .describe(SessionKey(.claude, entry.session), surface: entry.entrypoint == "claude-desktop" ? .desktop : .cli,
                  title: entry.name ?? entry.directory.map { ($0 as NSString).lastPathComponent })
    }

    mutating func filesChanged(_ path: String) -> [MonitorEvent] {
        guard path.hasSuffix(".jsonl"), let (session, _) = identify(path),
              turns[session] != nil, !pluginSessions.contains(session) else { return [] }
        return read(path)
    }

    /// Reads what the open transcripts gained since the last call.
    mutating func poll() -> [MonitorEvent] {
        transcripts.filter { !pluginSessions.contains($0.value.session) && $0.value.tail.hasNews }.map(\.key).sorted().flatMap { read($0) }
    }

    /// `<project>/<session>.jsonl`, or `<project>/<session>/subagents/…/agent-x.jsonl`.
    private func identify(_ path: String) -> (session: String, stream: String)? {
        let prefix = home + "/projects/"
        guard path.hasPrefix(prefix) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/")
        if parts.count == 2 { return (String(parts[1].dropLast(".jsonl".count)), "main") }
        guard parts.count >= 4, parts[2] == "subagents", let file = parts.last else { return nil }
        return (String(parts[1]), String(file.dropLast(".jsonl".count)))
    }

    private mutating func openTranscripts(of session: String) -> [MonitorEvent] {
        let projects = home + "/projects"
        for project in (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? [] {
            let path = "\(projects)/\(project)/\(session).jsonl"
            if FileManager.default.fileExists(atPath: path) { return read(path) }
        }
        return []
    }

    private mutating func read(_ path: String) -> [MonitorEvent] {
        guard let (session, stream) = identify(path) else { return [] }
        var transcript = transcripts[path] ?? Transcript(tail: JSONLTail(path: path), session: session, stream: stream)
        let key = SessionKey(.claude, session)
        // Requests from before this turn would count towards the wrong task run.
        let earliest = (turns[session] ?? 0) - 2
        var events: [MonitorEvent] = []
        func report() {
            guard let reply = transcript.reply, !reply.isReported, reply.endedAt >= earliest else { return }
            transcript.reply?.isReported = true
            events.append(.requestEnded(key, stream: stream, result: reply.result, at: reply.endedAt))
        }
        for line in transcript.tail.newLines() {
            let isRequest = line.contains(#""type":"api-request""#)
            let isReply = line.contains(#""type":"assistant""#)
            let isInput = !isRequest && !isReply && line.contains(#""type":"user""#)
            guard isRequest || isReply || isInput, let entry = JSONObject(line), let time = entry.time("timestamp") else { continue }
            switch entry.string("type") {
            case "api-request":
                report()
                transcript.lastInputAt = time
                if time >= earliest { events.append(.requestStarted(key, stream: stream, model: nil, at: time)) }
            case "user":
                report()
                transcript.lastInputAt = time
            case "assistant":
                guard let message = entry.object("message"), let id = message.string("id") else { continue }
                if transcript.reply?.id == id {
                    transcript.reply?.endedAt = time
                    // The rest of a reply that was already reported: only its speed changes.
                    if transcript.reply?.isReported == true, let result = transcript.reply?.result { events.append(.corrected(key, result)) }
                } else {
                    report()
                    transcript.reply = Reply(id: id, startedAt: transcript.lastInputAt, endedAt: time, outputTokens: message.object("usage")?.int("output_tokens"))
                    events.append(.describe(key, model: message.string("model")))
                }
            default: continue
            }
        }
        report()
        transcripts[path] = transcript
        return events
    }
}
