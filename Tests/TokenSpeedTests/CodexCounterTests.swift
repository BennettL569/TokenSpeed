import Foundation
import Testing
@testable import TokenSpeedCore

@Suite struct CodexMeterTests {
    private func point(_ kind: String, _ count: String, originator: String = "codex_exec", from: String = "1000000000", to: String = "1500000000") -> String {
        let label = { (key: String, value: String) in #"{"key":"\#(key)","value":{"stringValue":"\#(value)"}}"# }
        return #"{"attributes":[\#(label("kind", kind)),\#(label("originator", originator)),\#(label("model", "m"))],"startTimeUnixNano":"\#(from)","timeUnixNano":"\#(to)","asInt":\#(count)}"#
    }

    private func report(_ name: String, _ points: [String], temporality: Int = 1) -> Data {
        Data(#"{"resourceMetrics":[{"resource":{"attributes":[]},"scopeMetrics":[{"metrics":[{"name":"codex.process.start","sum":{"dataPoints":[]}},{"name":"\#(name)","sum":{"aggregationTemporality":\#(temporality),"dataPoints":[\#(points.joined(separator: ","))]}}]}]}]}"#.utf8)
    }

    @Test func `adds up text, commands and code for each client`() throws {
        let counts = try #require(CodexMeter.counts(in: report("codex.websocket.event", [
            point("response.output_text.delta", #""7""#), point("response.function_call_arguments.delta", "18"),
            point("response.custom_tool_call_input.delta", "5"), point("response.created", "2"), point("response.completed", "1"), point("response.failed", "1"), point("codex.rate_limits", "3"),
            point("response.output_text.delta", "4", originator: "Codex Desktop"),
        ])))
        #expect(counts == [
            CodexCount(originator: "codex_exec", model: "m", pieces: 30, started: 2, ended: 2, from: 1, to: 1.5),
            CodexCount(originator: "Codex Desktop", model: "m", pieces: 4, from: 1, to: 1.5),
        ])
    }

    @Test func `thinking is a phase, not tokens`() throws {
        let counts = try #require(CodexMeter.counts(in: report("codex.sse_event", [point("response.reasoning_summary_text.delta", "9")])))
        #expect(counts.first?.pieces == 0)
        #expect(counts.first?.isThinking == true)
    }

    @Test func `running totals and other reports say nothing`() throws {
        #expect(try #require(CodexMeter.counts(in: report("codex.websocket.event", [point("response.output_text.delta", "7")], temporality: 2))).isEmpty)
        #expect(CodexMeter.counts(in: Data(#"{"resourceLogs":[]}"#.utf8)) == nil)
        #expect(CodexMeter.counts(in: Data("x".utf8)) == nil)
    }

    @Test func `learns how many tokens a piece is`() {
        var estimator = TokenEstimator()
        #expect(estimator.tokens(pieces: 10, model: "m") == 10)
        for _ in 0..<40 { estimator.learn(exact: 600, pieces: 500, model: "m") }
        #expect(abs(estimator.tokens(pieces: 10, model: "m") - 12) < 0.2)
        #expect(estimator.tokens(TextUnits(latin: 100), model: "m") == TokenEstimator().tokens(TextUnits(latin: 100), model: "m"))
    }
}

@Suite struct CodexSettingsTests {
    static let line = CodexSettings.exporter(port: 47391, token: "abc")

    @Test(arguments: [
        "model = \"a\"\n", "", "model = \"a\"\n\n[tui]\ntheme = \"x\"\n", "[otel]\nenvironment = \"dev\"\n\n[tui]\n", "# only a note\n",
        "text = \"\"\"\n[otel]\nmetrics_exporter = 1\n\"\"\"\n", "[[skills.config]]\nname = \"a\"\n", "[mcp_servers.\"a.b\"]\nargs = [\"x\"] # y\n",
    ])
    func `adding and removing leaves everything else as it was`(text: String) throws {
        let added = try #require(CodexSettings.adding(Self.line, to: text))
        #expect(CodexSettings.isPresent(in: added))
        #expect(added.components(separatedBy: "\n").count { $0 == "[otel]" } <= (text.contains("[otel]") ? text.contains("\"\"\"") ? 2 : 1 : 1))
        #expect(CodexSettings.removing(from: added) == text)
        #expect(CodexSettings.adding(Self.line, to: added) == added)
        let renewed = try #require(CodexSettings.adding(CodexSettings.exporter(port: 1, token: "new"), to: added))
        #expect(!renewed.contains("abc") && renewed.contains("\"new\""))
    }

    @Test(arguments: [
        "[otel]\nmetrics_exporter = \"none\"\n", "[otel.metrics_exporter.otlp-http]\nendpoint = \"x\"\n", "otel = { environment = \"x\" }\n",
        "otel.environment = \"x\"\n", "[ \"otel\" ]\nmetrics_exporter.otlp-http.endpoint = \"x\"\n",
    ])
    func `never replaces counters that go elsewhere`(text: String) {
        #expect(CodexSettings.adding(Self.line, to: text) == nil)
        #expect(CodexSettings.removing(from: text) == text)
    }

    @Test func `survives what CodeX adds around it`() throws {
        let added = try #require(CodexSettings.adding(Self.line, to: "model = \"a\"\n"))
        let more = "\n[projects.\"/tmp/x\"]\ntrust_level = \"trusted\"\n"
        #expect(CodexSettings.removing(from: added + more) == "model = \"a\"\n" + more)
        let filled = added.replacingOccurrences(of: "[otel]\n", with: "[otel]\nenvironment = \"dev\"\n")
        #expect(CodexSettings.removing(from: filled).contains("[otel]\nenvironment = \"dev\"\n"))
    }

    @Test func `the timing joins what is in the file`() throws {
        for text in ["", "A=1\n", "A=1\n# x\nB=2\n"] {
            let added = try #require(CodexSettings.addingTiming(to: text))
            #expect(CodexSettings.isTimely(added))
            #expect(CodexSettings.value(of: "OTEL_METRIC_EXPORT_INTERVAL", in: added) == "500")
            #expect(CodexSettings.addingTiming(to: added) == added)
            #expect(CodexSettings.removingTiming(from: added) == text)
            #expect(CodexSettings.removingTiming(from: added + "C=3\n") == text + "C=3\n")
        }
        let own = "export OTEL_METRIC_EXPORT_INTERVAL = '250'\n"
        let added = try #require(CodexSettings.addingTiming(to: own))
        #expect(CodexSettings.isTimely(added) && CodexSettings.value(of: "OTEL_METRIC_EXPORT_INTERVAL", in: added) == "250")
        #expect(CodexSettings.removingTiming(from: added) == own)
        #expect(CodexSettings.addingTiming(to: "OTEL_METRIC_EXPORT_INTERVAL=60000\n") == nil)
        #expect(!CodexSettings.isTimely("OTEL_METRIC_EXPORT_INTERVAL_X=5\n"))
    }
}
