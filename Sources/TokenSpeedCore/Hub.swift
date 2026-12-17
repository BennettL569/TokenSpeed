import Foundation

/// Runs the sources, feeds the monitor, publishes snapshots.
///
/// Files, plugins, the CodeX service and the clock all arrive through one queue and are handled one
/// after another, in order, so no source needs to know about the others.
public actor Hub {
    private enum Input: Sendable {
        case files([String])
        case plugin(PluginEvent)
        case codex(CodexDaemonClient.Event)
        case counters([CodexCount])
        case tick
        case receiver(Bool)
    }

    public static let defaultPort: UInt16 = 47391

    private let paths: Paths
    private let endpoint: PluginEndpoint
    private var monitor = SessionMonitor()
    private var estimator: TokenEstimator
    private var speeds: SpeedBook
    private var speedsAreSaved = true
    private var claude: ClaudeSource
    private var codex: CodexSource
    private var kimi: KimiSource
    private var openCode: OpenCodeSource
    private var deepSeek: DeepSeekSource
    private var openCodeRoots: [String: String] = [:]
    /// Pieces of the request under way, by thread: as the background service and as the counters tell it.
    private var codexDeltas: [String: Double] = [:]
    private var codexPieces: [String: Double] = [:]
    /// When each client last sent counters.
    private var codexCountedAt: [String: TimeInterval] = [:]
    /// What streams right now, by client and model.
    private var codexReplies: [String: CodexReplies] = [:]
    /// Pieces of the last reply that had the counters to itself, to learn how many tokens a piece is.
    private var codexEnded: [String: (pieces: Int, at: TimeInterval)] = [:]
    private var unregisteredClaude: [String: TimeInterval] = [:]
    private var ticks = 0
    private var published: Snapshot?

    public nonisolated let snapshots: AsyncStream<Snapshot>
    private let output: AsyncStream<Snapshot>.Continuation
    private let inputs: AsyncStream<Input>
    private let input: AsyncStream<Input>.Continuation

    /// Nil until the port was tried.
    private var isReceiving: Bool?

    public init(paths: Paths = Paths()) {
        self.paths = paths
        endpoint = PluginEndpoint.load(support: paths.support)
        estimator = TokenEstimator(corrections: Self.loadCorrections(paths))
        speeds = (try? Data(contentsOf: Self.speedsFile(paths))).flatMap { try? JSONDecoder().decode(SpeedBook.self, from: $0) } ?? SpeedBook()
        claude = ClaudeSource(home: paths.claude)
        codex = CodexSource(home: paths.codex)
        kimi = KimiSource(cliHome: paths.kimi, desktopSupport: paths.kimiDesktop)
        openCode = OpenCodeSource(database: paths.openCodeDatabase)
        deepSeek = DeepSeekSource(home: paths.deepSeek)
        (snapshots, output) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
        (inputs, input) = AsyncStream.makeStream(of: Input.self)
    }

    /// Runs until the surrounding task is cancelled.
    public func run() async {
        let input = input
        let watcher = DirectoryWatcher(folders: claude.watchedFolders + codex.watchedFolders + kimi.watchedFolders) { input.yield(.files($0)) }
        let daemon = CodexDaemonClient(socketPath: paths.codex + "/app-server-control/app-server-control.sock") { input.yield(.codex($0)) }
        let makeServer = { [endpoint] in
            try? IngestServer(port: endpoint.port, token: endpoint.token) { report in
                switch report {
                case .plugin(let event): input.yield(.plugin(event))
                case .codex(let counts): input.yield(.counters(counts))
                }
            } onState: { input.yield(.receiver($0)) }
        }
        var server = makeServer()
        let clock = Task {
            while !Task.isCancelled {
                input.yield(.tick)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer {
            clock.cancel()
            server?.stop()
            daemon.stop()
            output.finish()
        }

        monitor.runningSurfaces = ProcessScanner.runningSurfaces()
        let now = Date().timeIntervalSince1970
        // Picks up turns that were already running.
        apply(codex.discover(now: now, within: 3600) + kimi.start(now: now))
        for await item in inputs {
            if Task.isCancelled { return }
            if case .tick = item, ticks % 50 == 49 {
                if watcher.refresh() { apply(kimi.start(now: Date().timeIntervalSince1970)) }
                if isReceiving == false {
                    server?.stop()
                    server = makeServer()
                }
            }
            handle(item, daemon: daemon)
        }
    }

    private func handle(_ item: Input, daemon: CodexDaemonClient) {
        let now = Date().timeIntervalSince1970
        switch item {
        case .files(let files):
            for path in Set(files) {
                if path.hasPrefix(paths.codex) { apply(codex.filesChanged(path)) }
                else if path.hasPrefix(paths.claude) { apply(claude.filesChanged(path)) }
                else { apply(kimi.filesChanged(path)) }
            }
            daemon.follow(codexThreadsToFollow(at: now))
        case .plugin(let event): receive(event)
        case .codex(let event): receive(event, at: now)
        case .counters(let counts): counts.forEach(receive)
        case .receiver(let ready): isReceiving = ready
        case .tick:
            tick(now: now)
            daemon.follow(codexThreadsToFollow(at: now))
            publish(now: now)
        }
    }

    /// Five times a second; the slow work is spread over the ticks.
    private func tick(now: TimeInterval) {
        defer { ticks += 1 }
        if ticks % 3 == 0 { apply(claude.refresh(now: now)) }
        let readsAll = ticks % 5 == 0
        apply(claude.poll())
        apply(codex.poll(all: readsAll) { monitor.isRunning($0) })
        apply(kimi.poll(all: readsAll) { monitor.isRunning($0) })
        if ticks % 10 == 6 { apply(codex.discover(now: now, within: 120)) }
        if ticks % 10 == 1 { monitor.runningSurfaces = ProcessScanner.runningSurfaces() }
        if ticks % 10 == 2 {
            apply(codex.refresh(now: now, running: monitor.runningSessions(of: .codex), surfaces: monitor.runningSurfaces[.codex] ?? []))
            apply(kimi.refresh(now: now, running: monitor.runningSessions(of: .kimi), surfaces: monitor.runningSurfaces[.kimi] ?? []))
            apply(deepSeek.refresh(now: now, running: monitor.runningSessions(of: .deepSeek)))
        }
        if ticks % 5 == 3 {
            apply(openCode.refresh(now: now, running: monitor.runningSessions(of: .openCode), surfaces: monitor.runningSurfaces[.openCode] ?? []))
        }
        // A run that isn't registered can end without saying so when it is killed.
        for (session, seen) in unregisteredClaude where now - seen > 600 {
            unregisteredClaude[session] = nil
            apply([.discard(SessionKey(.claude, session))])
        }
        if ticks % 300 == 299 { saveSpeeds() }
        if ticks % 3000 == 2999 {
            monitor.prune(at: now)
            speeds.prune(at: now)
        }
    }

    private func apply(_ events: [MonitorEvent]) {
        for event in events {
            if case .requestEnded(let key, let stream, _, _) = event, key.tool == .codex {
                codexDeltas[stream] = nil
                codexPieces[stream] = nil
            }
            monitor.apply(event)
            if case .requestEnded(let key, _, let result?, let time) = event, let model = monitor.model(of: key),
               speeds.record(result, tool: key.tool, model: model, at: time) { speedsAreSaved = false }
        }
        learnCodexPieces()
    }

    private func publish(now: TimeInterval) {
        var snapshot = monitor.snapshot(at: now, speeds: speeds)
        snapshot.isPortTaken = isReceiving == false
        guard snapshot != published else { return }
        published = snapshot
        output.yield(snapshot)
    }

    // MARK: CodeX service

    /// The service streams the replies themselves, though only their pieces are counted here. Numbers alone
    /// are better: a client whose counters arrive is not listened to any more.
    private func codexThreadsToFollow(at now: TimeInterval) -> Set<String> {
        guard !codex.activeTerminalThreads.isEmpty else { return [] }
        let counted = Set(codexCountedAt.filter { now - $0.value < 900 }.keys)
        return Set(codex.activeTerminalThreads.keys.filter { !counted.contains(codex.client(of: $0) ?? "") })
    }

    private func receive(_ event: CodexDaemonClient.Event, at now: TimeInterval) {
        switch event {
        case .delta(let thread):
            guard let root = codex.activeTerminalThreads[thread] else { return }
            codexDeltas[thread, default: 0] += 1
            progress(thread: thread, root: root, at: now)
        case .thinking(let thread):
            guard let root = codex.activeTerminalThreads[thread] else { return }
            monitor.apply(.progress(SessionKey(.codex, root), stream: thread, tokens: nil, phase: .thinking, at: now))
        case .attention(let thread, let waiting):
            guard let root = codex.activeTerminalThreads[thread] else { return }
            monitor.apply(.attention(SessionKey(.codex, root), waiting, at: now))
        }
    }

    // MARK: CodeX counters

    private struct CodexReplies {
        var open = 0
        var pieces = 0
        /// Another reply streamed at the same time, so the pieces can't be told apart.
        var isShared = false
        var reportedAt: TimeInterval = 0
    }

    /// The counters don't say which session they belong to. Nearly always only one is at work (90% of the
    /// time and more); when there are several, each gets an equal share. CodeX can also ask the same
    /// model for things no session shows: their share is left out.
    private func receive(_ count: CodexCount) {
        codexCountedAt[CodexSource.label(count.originator)] = count.to
        let threads = codex.threadsAtWork(originator: count.originator, model: count.model, since: count.from + 0.1)
        let name = Self.codexName(count.originator, count.model)
        var replies = codexReplies[name] ?? CodexReplies()
        // An interrupted reply never reports its end. It shows in the log, or at the latest as a silence.
        if codex.takeInterruption(of: count.originator) || count.from - replies.reportedAt > 2 { replies = CodexReplies() }
        replies.reportedAt = count.to
        let before = replies.open
        replies.open = max(0, before + count.started - count.ended)
        replies.pieces += count.pieces
        if max(before, replies.open, count.started, count.ended, threads.count) > 1 { replies.isShared = true }
        let sharers = max(threads.count, before, replies.open)
        if count.ended > 0 {
            codexEnded[name] = replies.isShared ? nil : (replies.pieces, count.to)
            replies.pieces = 0
            replies.isShared = replies.isShared && replies.open > 0
        }
        codexReplies[name] = replies
        learnCodexPieces()

        for (thread, root) in threads {
            if count.pieces > 0 {
                codexPieces[thread, default: 0] += estimator.tokens(pieces: Double(count.pieces) / Double(sharers), model: count.model)
                progress(thread: thread, root: root, at: count.to)
            } else if count.isThinking {
                monitor.apply(.progress(SessionKey(.codex, root), stream: thread, tokens: nil, phase: .thinking, at: count.to))
            }
        }
    }

    private static func codexName(_ originator: String, _ model: String) -> String { CodexSource.label(originator) + " " + CodexSource.label(model) }

    /// The service sees only the text of a reply, the counters also the commands and code in it.
    private func progress(thread: String, root: String, at time: TimeInterval) {
        let tokens = max(codexDeltas[thread] ?? 0, codexPieces[thread] ?? 0)
        monitor.apply(.progress(SessionKey(.codex, root), stream: thread, tokens: tokens, phase: .writing, at: time))
    }

    /// Once both the counters and the log have told of a reply's end, in whichever order.
    private func learnCodexPieces() {
        guard let finished = codex.lastFinished else { return }
        let name = Self.codexName(finished.originator, finished.model)
        guard let ended = codexEnded[name], abs(ended.at - finished.at) < 1.5 else { return }
        codexEnded[name] = nil
        if estimator.learn(exact: finished.visibleTokens, pieces: ended.pieces, model: finished.model) { saveCorrections() }
    }

    // MARK: Plugins

    private func receive(_ event: PluginEvent) {
        let at = event.at / 1000
        guard let key = identify(event, at: at) else { return }
        let stream = event.stream ?? "main"
        switch event.event {
        case .busy: monitor.apply(.running(key, at: at))
        case .idle:
            unregisteredClaude[event.session] = nil
            // Claude's registry decides when a registered session is done: background agents may still run.
            if key.tool != .claude || claude.description(ofSession: event.session) == nil { monitor.apply(.stopped(key, at: at)) }
        case .ask: monitor.apply(.attention(key, true, at: at))
        case .answered: monitor.apply(.attention(key, false, at: at))
        case .start: monitor.apply(.requestStarted(key, stream: stream, model: event.model, at: at))
        case .progress:
            let isThinking = event.thinking == true
            monitor.apply(.progress(key, stream: stream, tokens: event.units.isEmpty ? nil : estimator.tokens(event.units, model: event.model),
                                    phase: isThinking && event.units.isEmpty ? .thinking : .writing, at: at))
        case .end:
            if let sample = event.sample,
               estimator.learn(exact: sample.tokens, units: TextUnits(latin: sample.latin, cjk: sample.cjk, toolCalls: sample.tools), model: event.model) {
                saveCorrections()
            }
            let began = (event.first ?? event.started).map { $0 / 1000 }
            let result = event.output.flatMap { output in began.map { RequestResult(outputTokens: output, seconds: at - $0) } }
            monitor.apply(.describe(key, model: event.model))
            apply([.requestEnded(key, stream: stream, result: result, at: at)])
        }
    }

    private func identify(_ event: PluginEvent, at: TimeInterval) -> SessionKey? {
        switch event.tool {
        case "claude":
            claude.pluginReported(session: event.session)
            let key = SessionKey(.claude, event.session)
            let known = claude.description(ofSession: event.session)
            if known == nil { unregisteredClaude[event.session] = at }
            if !monitor.hasTitle(key) { monitor.apply(known ?? .describe(key, surface: .cli, title: event.folder)) }
            return key
        case "opencode":
            openCode.pluginReported(session: event.session)
            let known = openCodeRoots[event.session]
            let root = known ?? openCode.info(of: event.session)?.root ?? event.session
            openCodeRoots[event.session] = root
            let key = SessionKey(.openCode, root)
            // Titles are written a moment after the first reply starts, so look again at each request.
            if known == nil || event.event == .start || event.event == .end {
                monitor.apply(.describe(key, surface: event.surface == "desktop" ? .desktop : .cli, title: openCode.info(of: root)?.title))
            }
            // A subagent going idle doesn't end the session it works for.
            if event.event == .idle, root != event.session {
                monitor.apply(.requestEnded(key, stream: event.stream ?? event.session, result: nil, at: at))
                return nil
            }
            return key
        case "deepseek":
            deepSeek.pluginReported(session: event.session, pid: event.pid)
            let key = SessionKey(.deepSeek, event.session)
            if !monitor.isRunning(key) || !monitor.hasTitle(key) {
                monitor.apply(.describe(key, surface: event.surface == "desktop" ? .desktop : .cli, title: deepSeek.title(ofSession: event.session) ?? event.folder))
            }
            return key
        default: return nil
        }
    }

    // MARK: Usual speeds

    private static func speedsFile(_ paths: Paths) -> URL { URL(filePath: paths.support).appending(path: "speeds.json") }

    /// Once a minute at most: model names, times and rates.
    private func saveSpeeds() {
        guard !speedsAreSaved, let data = try? JSONEncoder().encode(speeds) else { return }
        speedsAreSaved = (try? data.write(to: Self.speedsFile(paths), options: .atomic)) != nil
    }

    // MARK: Learned corrections

    private static func correctionsFile(_ paths: Paths) -> URL { URL(filePath: paths.support).appending(path: "corrections.json") }

    private static func loadCorrections(_ paths: Paths) -> [String: TokenEstimator.Correction] {
        // Version 1.0 also learned from replies with hidden thinking, which made every number too high.
        try? FileManager.default.removeItem(atPath: paths.support + "/calibration.json")
        return (try? Data(contentsOf: correctionsFile(paths))).flatMap { try? JSONDecoder().decode([String: TokenEstimator.Correction].self, from: $0) } ?? [:]
    }

    private func saveCorrections() {
        guard let data = try? JSONEncoder().encode(estimator.corrections) else { return }
        try? data.write(to: Self.correctionsFile(paths), options: .atomic)
    }
}
