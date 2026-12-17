import Foundation

/// OpenCode. Titles and finished requests come from its database; with the plugin installed the
/// plugin reports sessions live and the database is only asked for titles.
struct OpenCodeSource {
    let database: String
    private var counted: [String: String] = [:]
    private var pluginSessions: Set<String> = []

    init(database: String) { self.database = database }

    mutating func pluginReported(session: String) { pluginSessions.insert(session) }

    struct Info { var root: String; var title: String? }

    /// The session a subagent belongs to, with its title.
    func info(of session: String) -> Info? {
        guard let reader = SQLiteReader(path: database) else { return nil }
        var id = session
        for _ in 0..<5 {
            let row = reader.query("SELECT parent_id, title FROM session WHERE id = ?", [.text(id)]) { ($0.string(0), $0.string(1)) }.first
            guard let row else { return nil }
            guard let parent = row.0 else { return Info(root: id, title: Self.ownTitle(row.1)) }
            id = parent
        }
        return nil
    }

    /// Nil for the placeholder a session has until OpenCode thinks of a name.
    private static func ownTitle(_ title: String?) -> String? {
        title.flatMap { $0.hasPrefix("New session - ") ? nil : $0 }
    }

    private struct Latest {
        var session, message: String
        var root: String?
        var title: String?
        var role, finish, model: String?
        var output: Int
        var created: TimeInterval
        var completed, textEnd, toolStart: TimeInterval?
        var failed: Bool
        var updated: TimeInterval
    }

    /// One look at the newest message of every session touched lately.
    mutating func refresh(now: TimeInterval, running: [SessionKey], surfaces: Set<Surface>) -> [MonitorEvent] {
        // `opencode run` quits right after its reply, so the last result may only be read once it is gone.
        guard !surfaces.isEmpty || !running.isEmpty else { return [] }
        guard let reader = SQLiteReader(path: database) else { return [] }
        let rows = reader.query("""
            SELECT s.id, s.parent_id, s.title, m.id, m.time_created,
                   json_extract(m.data,'$.role'), json_extract(m.data,'$.finish'), json_extract(m.data,'$.modelID'),
                   coalesce(json_extract(m.data,'$.tokens.output'),0) + coalesce(json_extract(m.data,'$.tokens.reasoning'),0),
                   json_extract(m.data,'$.time.completed'), json_extract(m.data,'$.error') IS NOT NULL,
                   (SELECT max(json_extract(p.data,'$.time.end')) FROM part p WHERE p.message_id = m.id AND json_extract(p.data,'$.type') IN ('text','reasoning')),
                   (SELECT min(json_extract(p.data,'$.state.time.start')) FROM part p WHERE p.message_id = m.id AND json_extract(p.data,'$.type') = 'tool'),
                   max(s.time_updated, m.time_updated)
            FROM session s JOIN message m ON m.id = (SELECT id FROM message WHERE session_id = s.id ORDER BY time_created DESC, id DESC LIMIT 1)
            WHERE s.time_updated > ?
            """, [.int(Int64((now - 1800) * 1000))]) { row -> Latest? in
            guard let session = row.string(0), let message = row.string(3), let created = row.double(4) else { return nil }
            return Latest(session: session, message: message, root: row.string(1), title: Self.ownTitle(row.string(2)), role: row.string(5),
                          finish: row.string(6), model: row.string(7), output: row.int(8) ?? 0, created: created / 1000,
                          completed: row.double(9).map { $0 / 1000 }, textEnd: row.double(11).map { $0 / 1000 },
                          toolStart: row.double(12).map { $0 / 1000 }, failed: row.int(10) == 1, updated: (row.double(13) ?? 0) / 1000)
        }
        // With both surfaces open the database doesn't say which one a session runs in.
        let surface: Surface = surfaces.contains(.cli) ? .cli : .desktop
        var events: [MonitorEvent] = []
        var alive: Set<String> = []
        for row in rows where !pluginSessions.contains(row.session) {
            let key = SessionKey(.openCode, row.root ?? row.session)
            let isOver = row.failed || (row.completed != nil && row.finish != "tool-calls")
            if isOver {
                if running.contains(key), row.root == nil {
                    events += finished(row, key) + [.stopped(key, at: row.completed ?? now)]
                    alive.insert(key.id)
                }
                continue
            }
            guard !surfaces.isEmpty else { continue }
            alive.insert(key.id)
            if row.root == nil { events.append(.describe(key, surface: surface, title: row.title, model: row.model)) }
            if row.completed != nil {
                events += finished(row, key)
            } else if counted[row.session] != row.message + "+" {
                counted[row.session] = row.message + "+"
                events.append(.requestStarted(key, stream: row.session, model: row.model, at: row.created))
            }
        }
        for key in running where !alive.contains(key.id) && (surfaces.isEmpty || !pluginSessions.contains(key.id)) { events.append(.discard(key)) }
        return events
    }

    private mutating func finished(_ row: Latest, _ key: SessionKey) -> [MonitorEvent] {
        guard counted[row.session] != row.message else { return [] }
        counted[row.session] = row.message
        // `completed` may include the tools' running time; the text parts and the first tool don't.
        let end = [row.textEnd, row.toolStart].compactMap { $0 }.max() ?? row.completed ?? row.created
        return [.requestEnded(key, stream: row.session, result: RequestResult(outputTokens: row.output, seconds: end - row.created), at: end)]
    }
}
