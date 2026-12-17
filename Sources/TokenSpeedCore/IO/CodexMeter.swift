import Foundation

/// How much CodeX streamed since its last report, for one kind of client and one model.
///
/// CodeX counts every piece of a reply it receives, including the commands and code it writes, and can
/// send those counters to an address of the person's choice (`[otel] metrics_exporter`). They hold
/// numbers and names only, never text.
struct CodexCount: Sendable, Equatable {
    /// Which client the sessions belong to: "Codex_Desktop", "codex_exec", …
    var originator: String
    var model: String
    /// Pieces of text, commands and code; one is about one token.
    var pieces = 0
    var isThinking = false
    /// Replies that began and ended, however they ended.
    var started = 0
    var ended = 0
    /// The time the counts cover.
    var from: TimeInterval
    var to: TimeInterval
}

enum CodexMeter {
    private static let counters: Set<String> = ["codex.websocket.event", "codex.sse_event"]

    /// Reads one OTLP/JSON report. Nil when it isn't one.
    static func counts(in body: Data) -> [CodexCount]? {
        guard let report = JSONObject(body), report.raw["resourceMetrics"] != nil else { return nil }
        var counts: [CodexCount] = []
        let metrics = report.array("resourceMetrics").flatMap { $0.array("scopeMetrics") }.flatMap { $0.array("metrics") }
        for metric in metrics where counters.contains(metric.string("name") ?? "") {
            // 1 is "since the last report"; a running total would be counted again and again.
            guard let sum = metric.object("sum"), sum.int("aggregationTemporality") == 1 else { continue }
            for point in sum.array("dataPoints") {
                var labels: [String: String] = [:]
                for label in point.array("attributes") {
                    if let key = label.string("key") { labels[key] = label.object("value")?.string("stringValue") }
                }
                guard let kind = labels["kind"], let originator = labels["originator"], let number = integer(point.raw["asInt"]),
                      let from = integer(point.raw["startTimeUnixNano"]), let to = integer(point.raw["timeUnixNano"]) else { continue }
                var count = CodexCount(originator: originator, model: labels["model"] ?? "", from: Double(from) / 1e9, to: Double(to) / 1e9)
                if kind.hasPrefix("response.reasoning") { count.isThinking = true }
                else if kind.hasSuffix(".delta") { count.pieces = number }
                else if kind == "response.created" { count.started = number }
                else if ["response.completed", "response.failed", "response.incomplete"].contains(kind) { count.ended = number }
                else { continue }
                if let index = counts.firstIndex(where: { $0.originator == count.originator && $0.model == count.model }) {
                    counts[index].pieces += count.pieces
                    counts[index].started += count.started
                    counts[index].ended += count.ended
                    counts[index].isThinking = counts[index].isThinking || count.isThinking
                    counts[index].from = min(counts[index].from, count.from)
                    counts[index].to = max(counts[index].to, count.to)
                } else {
                    counts.append(count)
                }
            }
        }
        return counts
    }

    /// OTLP/JSON writes 64-bit integers as strings.
    private static func integer(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue ?? (value as? String).flatMap(Int.init)
    }
}
