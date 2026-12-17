import Foundation
import SQLite3
import Testing
@testable import TokenSpeedCore

/// A folder that disappears with the test.
private final class Sandbox {
    let path: String

    init() throws {
        path = FileManager.default.temporaryDirectory.appending(path: "tokenspeed-\(UUID().uuidString)").path(percentEncoded: false)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }

    @discardableResult
    func write(_ relative: String, _ lines: [String], append: Bool = false) throws -> String {
        let file = path + "/" + relative
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let data = Data(lines.map { $0 + "\n" }.joined().utf8)
        if append, let handle = FileHandle(forWritingAtPath: file) {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
        } else {
            try data.write(to: URL(filePath: file))
        }
        return file
    }
}

private func play(_ events: [MonitorEvent], into monitor: inout SessionMonitor) { events.forEach { monitor.apply($0) } }

/// Seconds since 1970 of 2026-12-15T10:00:00Z.
private let ten = 1_797_328_800.0

@Suite struct JSONLTailTests {
    @Test func `hands out each complete line once`() throws {
        let sandbox = try Sandbox()
        let file = try sandbox.write("a.jsonl", ["one", "two"])
        var tail = JSONLTail(path: file)
        #expect(tail.newLines().map { String(decoding: $0, as: UTF8.self) } == ["one", "two"])
        #expect(tail.newLines().isEmpty)
        #expect(!tail.hasNews)

        let handle = try #require(FileHandle(forWritingAtPath: file))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("thr".utf8))
        #expect(tail.hasNews)
        #expect(tail.newLines().isEmpty)
        try handle.write(contentsOf: Data("ee\nfour\n".utf8))
        #expect(tail.newLines().map { String(decoding: $0, as: UTF8.self) } == ["three", "four"])
    }

    @Test func `starts over when a file is replaced`() throws {
        let sandbox = try Sandbox()
        let file = try sandbox.write("a.jsonl", ["a long first line", "b"])
        var tail = JSONLTail(path: file)
        _ = tail.newLines()
        try sandbox.write("a.jsonl", ["new"])
        #expect(tail.newLines().map { String(decoding: $0, as: UTF8.self) } == ["new"])
    }
}

@Suite struct DirectoryWatcherTests {
    @Test(.timeLimit(.minutes(1))) func `names changed files by the folder it was given, even through a link`() async throws {
        let sandbox = try Sandbox()
        try FileManager.default.createDirectory(atPath: sandbox.path + "/real", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: sandbox.path + "/link", withDestinationPath: sandbox.path + "/real")
        let (changes, continuation) = AsyncStream.makeStream(of: [String].self)
        let watcher = DirectoryWatcher(folders: [sandbox.path + "/later", sandbox.path + "/link"]) { continuation.yield($0) }
        #expect(!watcher.refresh())
        try sandbox.write("real/a.jsonl", ["x"])
        for await paths in changes where paths.contains(sandbox.path + "/link/a.jsonl") { break }

        // A folder that only appears now is taken in at the next refresh.
        try sandbox.write("later/first.jsonl", ["x"])
        #expect(watcher.refresh())
        try sandbox.write("later/b.jsonl", ["x"])
        for await paths in changes where paths.contains(sandbox.path + "/later/b.jsonl") { break }
    }
}

@Suite struct CodexSourceTests {
    private func line(_ second: Double, _ type: String, _ payload: String) -> String {
        let stamp = Date(timeIntervalSince1970: ten + second).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        return #"{"timestamp":"\#(stamp)","type":"\#(type)","payload":{\#(payload)}}"#
    }

    private func log(_ name: String, _ meta: String, _ sandbox: Sandbox, _ lines: [String]) throws -> String {
        try sandbox.write("sessions/2026/12/15/rollout-\(name).jsonl", [line(0, "session_meta", meta)] + lines)
    }

    @Test func `times each request, not the tools between them`() throws {
        let sandbox = try Sandbox()
        let file = try log("a", #""id":"t1","session_id":"t1","originator":"Codex Desktop""#, sandbox, [
            line(1, "event_msg", #""type":"task_started""#),
            line(4, "response_item", #""type":"function_call","call_id":"c1""#),
            line(4, "response_item", #""type":"function_call","call_id":"c2""#),
            line(5, "token_usage_record", #""model":"gpt","usage":{"output_tokens":200}"#),
        ])
        var source = CodexSource(home: sandbox.path)
        var monitor = SessionMonitor()
        play(source.filesChanged(file), into: &monitor)
        var task = try #require(monitor.snapshot(at: ten + 5).tasks.first)
        #expect(task.surface == .desktop)
        #expect(task.phase == .tool)
        #expect(task.reading == .average(50))
        // Only terminal sessions can be followed live.
        #expect(source.activeTerminalThreads.isEmpty)

        // The second request starts when the last of both calls is back, 25 seconds later.
        try sandbox.write("sessions/2026/12/15/rollout-a.jsonl", [line(6, "response_item", #""type":"function_call_output","call_id":"c1""#)], append: true)
        play(source.poll(all: false) { monitor.isRunning($0) }, into: &monitor)
        #expect(monitor.snapshot(at: ten + 7).tasks.first?.phase == .tool)
        try sandbox.write("sessions/2026/12/15/rollout-a.jsonl", [
            line(30, "response_item", #""type":"function_call_output","call_id":"c2""#),
            line(40, "token_usage_record", #""usage":{"output_tokens":300}"#),
        ], append: true)
        play(source.poll(all: false) { monitor.isRunning($0) }, into: &monitor)
        task = try #require(monitor.snapshot(at: ten + 40).tasks.first)
        #expect(task.reading == .average(30))
        #expect(task.outputTokens == 500)

        try sandbox.write("sessions/2026/12/15/rollout-a.jsonl", [line(41, "event_msg", #""type":"task_complete""#)], append: true)
        play(source.poll(all: true) { monitor.isRunning($0) }, into: &monitor)
        #expect(monitor.snapshot(at: ten + 41).tasks.first?.phase == .finished)
    }

    @Test func `a subagent belongs to the session that started it`() throws {
        let sandbox = try Sandbox()
        let parent = try log("p", #""id":"p","session_id":"p","originator":"codex-tui""#, sandbox, [line(1, "event_msg", #""type":"task_started""#)])
        let child = try log("c", #""id":"c","session_id":"p","parent_thread_id":"p","originator":"codex-tui""#, sandbox, [
            line(2, "event_msg", #""type":"task_started""#), line(5, "event_msg", #""type":"task_complete""#),
        ])
        var source = CodexSource(home: sandbox.path)
        var monitor = SessionMonitor()
        play(source.filesChanged(parent) + source.filesChanged(child), into: &monitor)
        let tasks = monitor.snapshot(at: ten + 6).tasks
        #expect(tasks.count == 1)
        #expect(tasks.first?.phase == .waiting)
        #expect(source.activeTerminalThreads == ["p": "p"])
    }

    @Test func `knows whose model is at work`() throws {
        let sandbox = try Sandbox()
        let file = try log("w", #""id":"w","originator":"Codex Desktop""#, sandbox, [
            line(0, "event_msg", #""type":"task_started""#),
            line(0, "turn_context", #""model":"m""#),
        ])
        var source = CodexSource(home: sandbox.path)
        _ = source.filesChanged(file)
        #expect(source.threadsAtWork(originator: "Codex Desktop", model: "m", since: ten + 1) == ["w": "w"])
        // New sessions are named by another model at the same time.
        #expect(source.threadsAtWork(originator: "Codex Desktop", model: "other", since: ten + 1).isEmpty)
        // The counters can't hold a space.
        #expect(source.threadsAtWork(originator: "Codex_Desktop", model: "m", since: ten + 1) == ["w": "w"])
        #expect(source.threadsAtWork(originator: "codex_exec", model: "m", since: ten + 1).isEmpty)
        #expect(source.threadsAtWork(originator: "Codex Desktop", model: "m", since: ten - 1).isEmpty)

        // While one call of two is written the model is still at work; once the reply ended, the tools are.
        _ = try sandbox.write(String(file.dropFirst(sandbox.path.count + 1)), [line(2, "response_item", #""type":"function_call","call_id":"1""#)], append: true)
        _ = source.filesChanged(file)
        #expect(!source.threadsAtWork(originator: "Codex Desktop", model: "m", since: ten + 2).isEmpty)
        _ = try sandbox.write(String(file.dropFirst(sandbox.path.count + 1)), [
            #"{"timestamp":"2026-12-15T10:00:03.000Z","type":"token_usage_record","payload":{"model":"m","usage":{"output_tokens":120,"reasoning_output_tokens":20}}}"#,
        ], append: true)
        _ = source.filesChanged(file)
        #expect(source.threadsAtWork(originator: "Codex Desktop", model: "m", since: ten + 9).isEmpty)
        #expect(source.lastFinished == .init(originator: "Codex Desktop", model: "m", visibleTokens: 100, at: ten + 3))
    }

    @Test func `a turn whose app is gone is dropped`() throws {
        let sandbox = try Sandbox()
        let file = try log("a", #""id":"t1","session_id":"t1","originator":"codex_exec""#, sandbox, [line(1, "event_msg", #""type":"task_started""#)])
        var source = CodexSource(home: sandbox.path)
        var monitor = SessionMonitor()
        play(source.filesChanged(file), into: &monitor)
        #expect(monitor.runningSessions(of: .codex).count == 1)
        play(source.refresh(now: ten + 5, running: monitor.runningSessions(of: .codex), surfaces: [.desktop]), into: &monitor)
        #expect(monitor.snapshot(at: ten + 5).tasks.isEmpty)
    }
}

@Suite struct KimiSourceTests {
    @Test func `reads both surfaces and skips title sessions`() throws {
        let sandbox = try Sandbox()
        func wire(_ second: Double, _ rest: String) -> String { #"{"time":\#(Int((ten + second) * 1000)),\#(rest)}"# }
        let step = [
            wire(0, #""type":"turn.prompt""#),
            wire(1, #""type":"context.append_loop_event","event":{"type":"step.begin"}"#),
            wire(11, #""type":"context.append_loop_event","event":{"type":"step.end","usage":{"output":240},"llmFirstTokenLatencyMs":7000,"llmServerDecodeMs":1000}"#),
        ]
        let desktop = "desktop/daimon-share/daimon/runtime/kimi-code/home/sessions/wd/"
        let files = [
            try sandbox.write("cli/sessions/wd/session_1/agents/main/wire.jsonl", step),
            try sandbox.write(desktop + "conv-1/agents/main/wire.jsonl", step),
            try sandbox.write(desktop + "ctitle-1/agents/main/wire.jsonl", step),
        ]
        try sandbox.write(desktop + "conv-1/state.json", [#"{"cwd":"/x/Paper","custom":{"conversationKey":"k:1"}}"#])
        try sandbox.write("desktop/kimi-agent/conversation-titles.json", [#"{"k:1":"排版"}"#])
        try sandbox.write("cli/sessions/wd/session_1/state.json", [#"{"title":"写脚本"}"#])
        var source = KimiSource(cliHome: sandbox.path + "/cli", desktopSupport: sandbox.path + "/desktop")
        var monitor = SessionMonitor()
        for file in files { play(source.filesChanged(file), into: &monitor) }
        play(source.refresh(now: ten + 12, running: monitor.runningSessions(of: .kimi), surfaces: [.cli, .desktop]), into: &monitor)
        let tasks = monitor.snapshot(at: ten + 12).tasks
        #expect(tasks.map(\.title) == ["排版", "写脚本"])
        #expect(tasks.map(\.surface) == [.desktop, .cli])
        // The wait counts: the server may deliver a whole step at once.
        #expect(tasks.allSatisfy { $0.reading == .average(30) })
    }

    @Test func `the rate is there as soon as the model is done, not after its tools`() throws {
        let sandbox = try Sandbox()
        func wire(_ second: Double, _ rest: String) -> String { #"{"time":\#(Int((ten + second) * 1000)),\#(rest)}"# }
        let begin = #""type":"context.append_loop_event","event":{"type":"step.begin"}"#
        func usage(_ output: Int) -> String { #""type":"usage.record","model":"k3","usageScope":"turn","usage":{"output":\#(output)}"# }
        let file = try sandbox.write("cli/sessions/wd/session_1/agents/main/wire.jsonl", [
            wire(0, #""type":"turn.prompt""#), wire(0, usage(9999)), wire(1, begin), wire(11, usage(400)),
        ])
        var source = KimiSource(cliHome: sandbox.path + "/cli", desktopSupport: sandbox.path + "/desktop")
        var monitor = SessionMonitor()
        play(source.filesChanged(file), into: &monitor)
        var task = try #require(monitor.snapshot(at: ten + 12).tasks.first)
        #expect(task.phase == .tool)
        #expect(task.reading == .average(40))
        #expect(task.model == "k3")

        // The step ends with its tool a minute later; that must not count again.
        try sandbox.write("cli/sessions/wd/session_1/agents/main/wire.jsonl", [
            wire(71, #""type":"context.append_loop_event","event":{"type":"step.end","usage":{"output":400},"llmFirstTokenLatencyMs":9000,"llmServerDecodeMs":1000}"#),
            wire(71, begin),
        ], append: true)
        play(source.poll(all: false) { monitor.isRunning($0) }, into: &monitor)
        task = try #require(monitor.snapshot(at: ten + 72).tasks.first)
        #expect(task.phase == .waiting)
        #expect(task.outputTokens == 400)
    }
}

@Suite struct OpenCodeSourceTests {
    private func run(_ sql: String, in file: String) {
        var database: OpaquePointer?
        #expect(sqlite3_open(file, &database) == SQLITE_OK)
        #expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(database)
    }

    /// A session whose newest reply is still being written.
    private func database(_ sandbox: Sandbox) -> String {
        let file = sandbox.path + "/opencode.db"
        run("""
            CREATE TABLE session (id TEXT, parent_id TEXT, title TEXT, time_updated INTEGER);
            CREATE TABLE message (id TEXT, session_id TEXT, data TEXT, time_created INTEGER, time_updated INTEGER);
            CREATE TABLE part (id TEXT, message_id TEXT, data TEXT);
            INSERT INTO session VALUES ('s', NULL, 'New session - 2026-12-15T10:00:00.000Z', \(Int(ten * 1000)));
            INSERT INTO message VALUES ('m', 's', '{"role":"assistant","modelID":"x","tokens":{"output":0}}', \(Int(ten * 1000)), \(Int(ten * 1000)));
            """, in: file)
        return file
    }

    private func finish(_ file: String) {
        run("""
            UPDATE session SET title = '修复登录';
            UPDATE message SET data = '{"role":"assistant","modelID":"x","finish":"stop","tokens":{"output":300},"time":{"completed":\(Int(ten * 1000) + 12000)}}';
            INSERT INTO part VALUES ('p', 'm', '{"type":"text","time":{"end":\(Int(ten * 1000) + 10000)}}');
            """, in: file)
    }

    @Test func `the last reply counts even when the program is already gone`() throws {
        let sandbox = try Sandbox()
        let file = database(sandbox)
        var source = OpenCodeSource(database: file)
        var monitor = SessionMonitor()
        play(source.refresh(now: ten + 1, running: [], surfaces: [.cli]), into: &monitor)
        #expect(monitor.snapshot(at: ten + 1).tasks.first?.phase == .waiting)
        #expect(monitor.snapshot(at: ten + 1).tasks.first?.title == "未命名任务")

        finish(file)
        play(source.refresh(now: ten + 12, running: monitor.runningSessions(of: .openCode), surfaces: []), into: &monitor)
        let task = try #require(monitor.snapshot(at: ten + 12).tasks.first)
        #expect(task.phase == .finished)
        // Until the text ended, not until OpenCode had wrapped the message up.
        #expect(task.reading == .average(30))
    }

    @Test func `a reply cut off with the program is dropped`() throws {
        let sandbox = try Sandbox()
        var source = OpenCodeSource(database: database(sandbox))
        var monitor = SessionMonitor()
        play(source.refresh(now: ten + 1, running: [], surfaces: [.cli]), into: &monitor)
        play(source.refresh(now: ten + 3, running: monitor.runningSessions(of: .openCode), surfaces: []), into: &monitor)
        #expect(monitor.snapshot(at: ten + 3).tasks.isEmpty)
    }

    @Test func `a subagent leads to the session it works for`() throws {
        let sandbox = try Sandbox()
        let file = database(sandbox)
        finish(file)
        run("INSERT INTO session VALUES ('child', 's', 'Child', 0);", in: file)
        let info = try #require(OpenCodeSource(database: file).info(of: "child"))
        #expect(info.root == "s")
        #expect(info.title == "修复登录")
    }
}

@Suite struct ClaudeSourceTests {
    private func stamp(_ second: Double) -> String {
        Date(timeIntervalSince1970: ten + second).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private func register(_ status: String, _ sandbox: Sandbox, at second: Double) throws {
        try sandbox.write("sessions/1.json", [
            #"{"pid":\#(ProcessInfo.processInfo.processIdentifier),"sessionId":"s1","name":"监控","entrypoint":"claude-desktop","status":"\#(status)","statusUpdatedAt":\#(Int((ten + second) * 1000))}"#,
        ])
        // The registry is only read again when the file's date changes.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: ten + second)], ofItemAtPath: sandbox.path + "/sessions/1.json")
    }

    @Test func `registry gives the state, transcript gives the speed`() throws {
        let sandbox = try Sandbox()
        func reply(_ id: String, _ second: Double, _ tokens: Int) -> String {
            #"{"type":"assistant","timestamp":"\#(stamp(second))","message":{"id":"\#(id)","model":"claude-x","usage":{"output_tokens":\#(tokens)}}}"#
        }
        try sandbox.write("projects/p/s1.jsonl", [
            #"{"type":"api-request","timestamp":"\#(stamp(-100))"}"#, reply("old", -90, 5000),
            #"{"type":"api-request","timestamp":"\#(stamp(1))"}"#,
            // One reply, two blocks: each line has its own time and the whole reply's count.
            reply("m1", 2, 400), reply("m1", 5, 400),
        ])
        try register("busy", sandbox, at: 0)
        var source = ClaudeSource(home: sandbox.path)
        var monitor = SessionMonitor()
        play(source.refresh(now: ten + 6), into: &monitor)
        let task = try #require(monitor.snapshot(at: ten + 6).tasks.first)
        #expect(task.title == "监控")
        #expect(task.surface == .desktop)
        #expect(task.outputTokens == 400)
        #expect(task.reading == .average(100))

        // A block that arrives later stretches the same reply; its tokens don't count twice.
        try sandbox.write("projects/p/s1.jsonl", [reply("m1", 9, 400)], append: true)
        play(source.poll(), into: &monitor)
        #expect(monitor.snapshot(at: ten + 9).tasks.first?.reading == .average(50))
        #expect(monitor.snapshot(at: ten + 9).tasks.first?.outputTokens == 400)

        try register("waiting", sandbox, at: 7)
        play(source.refresh(now: ten + 8), into: &monitor)
        #expect(monitor.snapshot(at: ten + 8).tasks.first?.phase == .attention)
        try register("idle", sandbox, at: 9)
        play(source.refresh(now: ten + 10), into: &monitor)
        #expect(monitor.snapshot(at: ten + 10).tasks.first?.phase == .finished)
    }
}

@Suite struct DeepSeekSourceTests {
    @Test func `takes titles from the harness and ends what died`() throws {
        let sandbox = try Sandbox()
        try sandbox.write("storages/session_projcache/sessions/s1.json", [#"{"version":7,"record":{"rows":{"title":{"ver":1,"seq":16,"val":"写一首诗"}}}}"#])
        var source = DeepSeekSource(home: sandbox.path)
        #expect(source.title(ofSession: "s1") == "写一首诗")
        #expect(source.title(ofSession: "s2") == nil)
        #expect(source.title(ofSession: "../sessions/s1") == nil)

        var monitor = SessionMonitor()
        let alive = SessionKey(.deepSeek, "s1"), dead = SessionKey(.deepSeek, "s2")
        play([.running(alive, at: ten), .running(dead, at: ten)], into: &monitor)
        source.pluginReported(session: "s1", pid: ProcessInfo.processInfo.processIdentifier)
        // Above macOS's highest process number.
        source.pluginReported(session: "s2", pid: 999_999)
        play(source.refresh(now: ten + 1, running: [alive, dead]), into: &monitor)
        #expect(monitor.isRunning(alive))
        #expect(!monitor.isRunning(dead))
        #expect(monitor.snapshot(at: ten + 1).tasks.first { $0.phase != .finished }?.title == "写一首诗")
    }
}

@Suite struct ProcessScannerTests {
    @Test(arguments: [
        ("/Applications/Claude.app/Contents/MacOS/Claude", "claude desktop"),
        ("/Users/a/.local/share/claude/versions/2/claude.app/Contents/MacOS/claude", "claude cli"),
        ("/Users/a/Library/Application Support/Claude/claude-code/2/claude.app/Contents/MacOS/claude", nil),
        ("/Applications/ChatGPT.app/Contents/MacOS/ChatGPT", "codex desktop"),
        ("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", nil),
        ("/Users/a/.codex/packages/app-server-daemon/releases/1/bin/codex", nil),
        ("/usr/local/lib/node_modules/@openai/codex/bin/codex", "codex cli"),
        ("/Applications/OpenCode.app/Contents/MacOS/OpenCode", "openCode desktop"),
        ("/Users/a/.opencode/bin/opencode", "openCode cli"),
        ("/Applications/Kimi.app/Contents/MacOS/Kimi", "kimi desktop"),
        ("/Applications/Antigravity.app/Contents/MacOS/Antigravity", nil),
    ] as [(String, String?)])
    func `tells surfaces apart by path`(path: String, expected: String?) {
        let found = ProcessScanner.classify(path: path) { ["codex"] }
        #expect(found.map { "\($0.0.rawValue) \($0.1.rawValue)" } == expected)
    }

    @Test func `an app-server is not a terminal session`() {
        #expect(ProcessScanner.classify(path: "/usr/local/bin/codex") { ["codex", "app-server", "--listen", "stdio://"] } == nil)
    }

    @Test(arguments: [
        ("/Applications/DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness", ["/Applications/DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness"], "desktop"),
        ("/Applications/DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness", ["x", "--expose-internals", "/A/app.asar/dsh/node_modules/@deepseek-ai/dsh-desktop-host/lib/cli.js", "web"], "cli"),
        ("/usr/local/bin/node", ["node", "/usr/local/bin/dsh", "web"], "cli"),
        ("/usr/local/bin/node", ["node", "--expose-internals", "/usr/local/lib/node_modules/@deepseek-ai/dsh/lib/bin.js"], "cli"),
        ("/usr/local/bin/node", ["node", "/work/server.js", "/usr/local/bin/dsh"], nil),
    ] as [(String, [String], String?)])
    func `finds DeepSeek Harness by what its program runs`(path: String, arguments: [String], expected: String?) {
        let found = ProcessScanner.classify(path: path) { arguments }
        #expect(found?.1.rawValue == expected)
        #expect(found == nil || found?.0 == .deepSeek)
    }

    @Test func `reads its own path and arguments`() throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        #expect(ProcessScanner.allPIDs().contains(pid))
        #expect(try #require(ProcessScanner.executablePath(of: pid)).hasPrefix("/"))
        #expect(ProcessScanner.arguments(of: pid).count == CommandLine.arguments.count)
    }
}

@Suite struct WireTests {
    @Test func `takes one HTTP request at a time off the buffer`() throws {
        var buffer = Data("POST /v1/events HTTP/1.1\r\nContent-Length: 2\r\nX-TokenSpeed-Token: t\r\n\r\n{}POST /next HTTP/1.1\r\nContent-Le".utf8)
        let request = try #require(HTTPRequest(consuming: &buffer))
        #expect(request.path == "/v1/events")
        #expect(request.headers["x-tokenspeed-token"] == "t")
        #expect(request.body == Data("{}".utf8))
        #expect(HTTPRequest(consuming: &buffer) == nil)
        buffer.append(Data("ngth: 0\r\n\r\n".utf8))
        #expect(HTTPRequest(consuming: &buffer)?.path == "/next")
    }

    @Test func `a plugin says which part of a reply can teach token weights`() throws {
        let end = #"{"tool":"claude","session":"s","event":"end","at":2000,"first":1000,"latin":300,"cjk":0,"tools":1,"output":900"#
        // Version 1.0 plugins don't say, and their counts may include thinking nobody saw.
        #expect(try JSONDecoder().decode(PluginEvent.self, from: Data((end + #","hidden":false}"#).utf8)).sample == nil)
        let event = try JSONDecoder().decode(PluginEvent.self, from: Data((end + #","sample":{"tokens":150,"latin":300,"cjk":0,"tools":1}}"#).utf8))
        #expect(event.sample?.tokens == 150)
        #expect(event.output == 900)
    }

    @Test func `rejects oversized bodies`() {
        var buffer = Data("POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n".utf8)
        #expect(HTTPRequest(consuming: &buffer) == nil)
        #expect(buffer.isEmpty)
    }

    @Test(arguments: [5, 126, 70_000]) func `reads server frames of every length`(count: Int) throws {
        let payload = Data(repeating: 0x61, count: count)
        var frame = Data([0x81])
        if count < 126 { frame.append(UInt8(count)) }
        else if count < 65536 { frame.append(126); withUnsafeBytes(of: UInt16(count).bigEndian) { frame.append(contentsOf: $0) } }
        else { frame.append(127); withUnsafeBytes(of: UInt64(count).bigEndian) { frame.append(contentsOf: $0) } }
        var partial = Data((frame + payload).dropLast())
        #expect(WebSocketFrame(consuming: &partial) == nil)
        var whole = frame + payload + Data([0x8A])
        let result = try #require(WebSocketFrame(consuming: &whole))
        #expect(result.payload == payload && result.isFinal && result.opcode == 1)
        #expect(whole == Data([0x8A]))
    }
}

@Suite struct PluginInstallerTests {
    private static let resources = URL(filePath: #filePath).appending(path: "../../../Plugins").standardizedFileURL

    @Test func `finds the newest command inside the desktop app's folder`() throws {
        let sandbox = try Sandbox()
        let installer = PluginInstaller(paths: Paths(environment: [:], home: sandbox.path), resources: Self.resources)
        #expect(installer.bundledClaude(in: sandbox.path) == nil)
        for version in ["claude-code-fixed/a", "claude-code/2.1.9/x1", "claude-code/2.1.10/x2"] {
            let file = try sandbox.write(version + "/claude.app/Contents/MacOS/claude", ["#!/bin/sh"])
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
        }
        #expect(installer.bundledClaude(in: sandbox.path)?.contains("/2.1.10/x2/") == true)
    }

    @Test func `installs, notices changes and removes the OpenCode plugin`() async throws {
        let sandbox = try Sandbox()
        var paths = Paths(environment: [:], home: sandbox.path)
        paths.support = sandbox.path + "/support"
        let installer = PluginInstaller(paths: paths, resources: Self.resources)
        #expect(installer.status(of: .openCode) == .toolMissing)
        #expect(installer.status(of: .claude) == .toolMissing)

        try FileManager.default.createDirectory(atPath: paths.openCodeConfig, withIntermediateDirectories: true)
        #expect(installer.status(of: .openCode) == .notInstalled)
        try await installer.install(.openCode)
        #expect(installer.status(of: .openCode) == .installed)
        let file = paths.openCodeConfig + "/plugins/tokenspeed.js"
        let text = try String(contentsOfFile: file, encoding: .utf8)
        #expect(!text.contains("TOKENSPEED_TOKEN"))
        #expect(text.contains(PluginEndpoint.load(support: paths.support).token))

        try (text + "// older").write(toFile: file, atomically: true, encoding: .utf8)
        #expect(installer.status(of: .openCode) == .outdated)
        try await installer.uninstall(.openCode)
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    @Test func `turns CodeX's counters on and off again`() async throws {
        let sandbox = try Sandbox()
        let paths = Paths(environment: ["CODEX_HOME": sandbox.path + "/codex", "TOKENSPEED_HOME": sandbox.path + "/support"], home: sandbox.path)
        let installer = PluginInstaller(paths: paths, resources: URL(filePath: sandbox.path))
        #expect(installer.status(of: .codex) == .toolMissing)
        let config = try sandbox.write("codex/config.toml", ["model = \"a\"", "", "[tui]", "theme = \"x\""])
        let before = try String(contentsOfFile: config, encoding: .utf8)
        #expect(installer.status(of: .codex) == .notInstalled)

        try await installer.install(.codex)
        #expect(installer.status(of: .codex) == .installed)
        try FileManager.default.removeItem(atPath: sandbox.path + "/codex/.env")
        #expect(installer.status(of: .codex) == .outdated)
        try await installer.install(.codex)
        #expect(installer.status(of: .codex) == .installed)

        try await installer.uninstall(.codex)
        #expect(try String(contentsOfFile: config, encoding: .utf8) == before)
        #expect(!FileManager.default.fileExists(atPath: sandbox.path + "/codex/.env"))
        #expect(installer.status(of: .codex) == .notInstalled)

        try sandbox.write("codex/config.toml", ["[otel]", "metrics_exporter = \"none\""])
        await #expect(throws: PluginInstaller.Failure.self) { try await installer.install(.codex) }
        #expect(!FileManager.default.fileExists(atPath: sandbox.path + "/codex/.env"))
    }

    @Test func `installs, repairs and removes the DeepSeek Harness plugin`() async throws {
        let sandbox = try Sandbox()
        let paths = Paths(environment: [:], home: sandbox.path)
        let installer = PluginInstaller(paths: paths, resources: Self.resources)
        #expect(installer.status(of: .deepSeek) == .toolMissing)
        try FileManager.default.createDirectory(atPath: paths.deepSeek, withIntermediateDirectories: true)
        #expect(installer.status(of: .deepSeek) == .notInstalled)

        try await installer.install(.deepSeek)
        #expect(installer.status(of: .deepSeek) == .installed)
        let settings = paths.deepSeek + "/cordis.patch.yml", folder = paths.deepSeek + "/tokenspeed"
        #expect(try String(contentsOfFile: settings, encoding: .utf8) == HarnessPatch.entry)
        #expect(try !String(contentsOfFile: folder + "/tokenspeed.mjs", encoding: .utf8).contains("TOKENSPEED_TOKEN"))

        // Settings that name a plugin which isn't there would keep the harness from starting.
        try FileManager.default.removeItem(atPath: folder)
        #expect(installer.status(of: .deepSeek) == .outdated)
        try await installer.install(.deepSeek)
        #expect(installer.status(of: .deepSeek) == .installed)

        try await installer.uninstall(.deepSeek)
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.deepSeek).isEmpty)
    }

    @Test func `leaves DeepSeek Harness settings it can't extend alone`() async throws {
        let sandbox = try Sandbox()
        let paths = Paths(environment: [:], home: sandbox.path)
        let installer = PluginInstaller(paths: paths, resources: Self.resources)
        let settings = try sandbox.write(".dsh/cordis.patch.yml", ["[{id: a, disabled: true}]"])
        await #expect(throws: PluginInstaller.Failure.self) { try await installer.install(.deepSeek) }
        #expect(try String(contentsOfFile: settings, encoding: .utf8) == "[{id: a, disabled: true}]\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.deepSeek) == ["cordis.patch.yml"])
    }

    @Test func `keeps a linked settings file a link`() async throws {
        let sandbox = try Sandbox()
        let paths = Paths(environment: [:], home: sandbox.path)
        let installer = PluginInstaller(paths: paths, resources: Self.resources)
        let real = try sandbox.write("dotfiles/dsh.yml", ["- id: a", "  disabled: true"])
        try FileManager.default.createDirectory(atPath: paths.deepSeek, withIntermediateDirectories: true)
        let link = paths.deepSeek + "/cordis.patch.yml"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        try await installer.install(.deepSeek)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == real)
        #expect(try String(contentsOfFile: real, encoding: .utf8).hasPrefix("- id: a\n  disabled: true\n# >>> TokenSpeed\n"))
        try await installer.uninstall(.deepSeek)
        #expect(try String(contentsOfFile: real, encoding: .utf8) == "- id: a\n  disabled: true\n")
    }
}

@Suite struct HarnessPatchTests {
    @Test(arguments: [
        "- id: a\n  disabled: true\n",
        "# mine\n- insert:\n    - id: b\n      name: ./b.mjs\n# the end\n",
        "-\n  id: a\n",
    ]) func `adding and removing leaves everything else as it was`(text: String) throws {
        let extended = try #require(HarnessPatch.adding(to: text))
        #expect(HarnessPatch.isPresent(in: extended))
        #expect(extended.hasPrefix(text))
        #expect(HarnessPatch.adding(to: extended) == extended)
        #expect(HarnessPatch.removing(from: extended) == text)
    }

    @Test func `an empty list makes room and comes back`() throws {
        let extended = try #require(HarnessPatch.adding(to: "# Your patch layer\n[]\n"))
        #expect(extended == "# Your patch layer\n" + HarnessPatch.entry)
        #expect(HarnessPatch.removing(from: extended) == "# Your patch layer\n[]\n")
        #expect(HarnessPatch.adding(to: "") == HarnessPatch.entry)
        #expect(HarnessPatch.removing(from: HarnessPatch.entry) == "")
    }

    @Test(arguments: ["[{id: a}]\n", "  - id: a\n", "id: a\n", "- id: a\n...\n", "---\n- id: a\n", "- insert:\n  - id: tokenspeed\n    name: ./tokenspeed/tokenspeed.mjs\n"])
    func `refuses what it can't be sure about`(text: String) {
        #expect(HarnessPatch.adding(to: text) == nil)
    }
}
