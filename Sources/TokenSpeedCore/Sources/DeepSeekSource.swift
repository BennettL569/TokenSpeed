import Foundation

/// DeepSeek Harness. Everything about speed comes from the plugin: the session logs are compressed in a
/// way macOS can't read, so without the plugin only the dot is known.
struct DeepSeekSource {
    let home: String
    /// Which process reports a session.
    private var processes: [String: Int32] = [:]

    init(home: String) { self.home = home }

    mutating func pluginReported(session: String, pid: Int32?) { processes[session] = pid }

    /// The harness keeps a summary of every session next to its log; the title is in there.
    func title(ofSession id: String) -> String? {
        guard !id.contains("/") else { return nil }
        let title = JSONObject(contentsOf: home + "/storages/session_projcache/sessions/\(id).json")?
            .object("record")?.object("rows")?.object("title")?.string("val")
        return title.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Ends sessions whose process is gone: a command that quits right after its reply may not get to say so.
    mutating func refresh(now: TimeInterval, running: [SessionKey]) -> [MonitorEvent] {
        var events: [MonitorEvent] = []
        for key in running {
            if let pid = processes[key.id], !ProcessScanner.isAlive(pid) {
                processes[key.id] = nil
                events.append(.stopped(key, at: now))
            } else {
                events.append(.describe(key, title: title(ofSession: key.id)))
            }
        }
        return events
    }
}
