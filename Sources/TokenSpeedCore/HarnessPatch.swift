import Foundation

/// The entry that loads the plugin, inside `cordis.patch.yml`, DeepSeek Harness's own file for a person's
/// settings. The harness refuses to start when that file is malformed, so it is only extended where the
/// result is certain to be valid, and everything else in it stays as it was.
enum HarnessPatch {
    static let plugin = "./tokenspeed/tokenspeed.mjs"
    private static let opening = "# >>> TokenSpeed"
    private static let closing = "# <<< TokenSpeed"
    static let entry = """
        \(opening)
        - insert:
            - id: tokenspeed
              name: \(plugin)
        \(closing)

        """

    static func isPresent(in text: String) -> Bool {
        content(of: text).contains { $0.contains(plugin) }
    }

    /// Nil when the file isn't a plain list, the only form that can be extended without a YAML parser.
    static func adding(to text: String) -> String? {
        guard var lines = removing(from: text)?.components(separatedBy: "\n") else { return nil }
        let content = content(of: lines.joined(separator: "\n"))
        switch content.first {
        case nil: break
        case "[]" where content.count == 1: lines.removeAll { $0.trimmingCharacters(in: .whitespaces) == "[]" }
        case let first? where first == "-" || first.hasPrefix("- "):
            guard !content.contains(where: { $0.hasPrefix("---") || $0.hasPrefix("...") }) else { return nil }
        default: return nil
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return (lines + [entry]).joined(separator: "\n")
    }

    /// The text without the entry: empty when nothing else was in it, nil when the entry can't be told from the rest.
    static func removing(from text: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        while let start = lines.firstIndex(of: opening), let end = lines[start...].firstIndex(of: closing) {
            lines.removeSubrange(start...end)
        }
        let rest = lines.joined(separator: "\n")
        guard !isPresent(in: rest) else { return nil }
        if rest.allSatisfy(\.isWhitespace) { return "" }
        // A file with nothing but comments isn't a list; the harness writes an empty one as `[]`.
        return content(of: rest).isEmpty ? rest.trimmingCharacters(in: .newlines) + "\n[]\n" : rest
    }

    /// The lines that aren't blank or comments.
    private static func content(of text: String) -> [String] {
        text.components(separatedBy: .newlines).filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty && !trimmed.hasPrefix("#")
        }
    }
}
