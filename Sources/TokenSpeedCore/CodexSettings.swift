import Foundation

/// The settings that make CodeX report its counters here twice a second: the address in
/// `config.toml`, and the timing in `.env`, which CodeX reads from the same folder at every start.
///
/// CodeX rewrites `config.toml` itself and may add tables anywhere, so what was added is recognised
/// line by line, never as a block with an end.
enum CodexSettings {
    static let note = "# TokenSpeed"
    /// Milliseconds between two reports.
    static let interval = (name: "OTEL_METRIC_EXPORT_INTERVAL", value: 500)
    /// How long CodeX waits for an answer. Without it, `codex exec` would take 20 seconds longer to end
    /// if the app ever hung.
    static let timeout = (name: "OTEL_EXPORTER_OTLP_METRICS_TIMEOUT", value: 300)
    private static let key = "metrics_exporter"

    static func exporter(port: UInt16, token: String) -> String {
        #"\#(key) = { otlp-http = { endpoint = "http://127.0.0.1:\#(port)/v1/metrics", protocol = "json", headers = { x-tokenspeed-token = "\#(token)" } } }"#
    }

    // MARK: config.toml

    static func isPresent(in text: String) -> Bool { text.components(separatedBy: "\n").contains(where: isOurs) }

    /// Nil when counters already go somewhere else, or when the file says it in a way this can't extend.
    static func adding(_ line: String, to text: String) -> String? {
        var lines = removing(from: text).components(separatedBy: "\n")
        let layout = layout(of: lines)
        guard !layout.contains(where: { $0.table == "" && ($0.key == "otel" || $0.key?.hasPrefix("otel.") == true) }),
              !layout.contains(where: { $0.table == "otel" && ($0.key == key || $0.key?.hasPrefix(key + ".") == true) }),
              !layout.contains(where: { $0.header == "otel.\(key)" || $0.header?.hasPrefix("otel.\(key).") == true }) else { return nil }
        if let header = layout.firstIndex(where: { $0.header == "otel" }) {
            lines.insert(contentsOf: [note, line], at: header + 1)
            return lines.joined(separator: "\n")
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return (lines + (lines.isEmpty ? [] : [""]) + [note, "[otel]", line, ""]).joined(separator: "\n")
    }

    /// The text as it was before. Unchanged when nothing of ours is in it.
    static func removing(from text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let index = lines.firstIndex(where: isOurs) else { return text }
        lines.remove(at: index)
        if index > 0, lines[index - 1] == note { lines.remove(at: index - 1) }
        // The table goes too when nothing else is in it.
        let layout = layout(of: lines)
        if let header = layout.firstIndex(where: { $0.header == "otel" }) {
            let end = layout[(header + 1)...].firstIndex { $0.header != nil } ?? lines.count
            if lines[(header + 1)..<end].allSatisfy({ $0.allSatisfy(\.isWhitespace) }) {
                var start = header
                if start > 0, lines[start - 1] == note { start -= 1 }
                lines.removeSubrange(start...header)
                if start > 0, lines[start - 1].isEmpty, start < lines.count { lines.remove(at: start - 1) }
            }
        }
        let rest = lines.joined(separator: "\n")
        return rest.allSatisfy(\.isWhitespace) ? "" : rest
    }

    private static func isOurs(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix(key) && line.contains("x-tokenspeed-token")
    }

    private struct Line {
        /// The table the line belongs to, "" before the first one.
        var table: String
        /// Set on a line that opens a table.
        var header: String?
        var key: String?
    }

    /// Enough TOML to tell tables and keys from the inside of long strings.
    private static func layout(of lines: [String]) -> [Line] {
        var table = ""
        var quote: String?
        return lines.map { line in
            if let open = quote {
                if line.contains(open) { quote = nil }
                return Line(table: table)
            }
            let text = line.trimmingCharacters(in: .whitespaces)
            for mark in [#"""""#, "'''"] where line.components(separatedBy: mark).count % 2 == 0 { quote = mark }
            if text.hasPrefix("[") , !text.hasPrefix("[["), let end = text.firstIndex(of: "]"), text[text.index(after: end)...].allSatisfy({ $0.isWhitespace }) || text[end...].contains("#") {
                table = plain(text[text.index(after: text.startIndex)..<end])
                return Line(table: table, header: table)
            }
            if text.hasPrefix("[[") {
                table = plain(text.drop { $0 == "[" }.prefix { $0 != "]" })
                return Line(table: table, header: table)
            }
            guard !text.hasPrefix("#"), let equals = text.firstIndex(of: "=") else { return Line(table: table) }
            return Line(table: table, key: plain(text[..<equals]))
        }
    }

    /// `[ "otel" . x ]` and `[otel.x]` name the same table.
    private static func plain(_ name: some StringProtocol) -> String {
        String(name.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" })
    }

    // MARK: .env

    /// The last value the file gives a variable.
    static func value(of variable: String, in text: String) -> String? {
        text.components(separatedBy: .newlines).compactMap { line in
            var line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = line.dropFirst(7).trimmingCharacters(in: .whitespaces) }
            guard let equals = line.firstIndex(of: "="), line[..<equals].trimmingCharacters(in: .whitespaces) == variable else { return nil }
            return line[line.index(after: equals)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
        }.last
    }

    /// Whether the file makes CodeX report often enough to be live, and not wait for an answer.
    static func isTimely(_ text: String) -> Bool {
        guard let interval = value(of: interval.name, in: text).flatMap(Int.init) else { return false }
        return interval <= 1000 && value(of: timeout.name, in: text) != nil
    }

    /// Nil when the file already asks for an interval too long to be live.
    static func addingTiming(to text: String) -> String? {
        let text = removingTiming(from: text)
        if let current = value(of: interval.name, in: text), (Int(current) ?? .max) > 1000 { return nil }
        let missing = [interval, timeout].filter { value(of: $0.name, in: text) == nil }
        guard !missing.isEmpty else { return text }
        return text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + ([note] + missing.map { "\($0.name)=\($0.value)" }).joined(separator: "\n") + "\n"
    }

    static func removingTiming(from text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        while let start = lines.firstIndex(of: note) {
            let end = lines[(start + 1)...].firstIndex { line in ![interval, timeout].contains { line == "\($0.name)=\($0.value)" } } ?? lines.count
            lines.removeSubrange(start..<end)
        }
        return lines.joined(separator: "\n")
    }
}
