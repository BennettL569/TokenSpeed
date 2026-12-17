import Foundation

public struct SessionKey: Hashable, Sendable {
    public var tool: Tool
    public var id: String

    public init(_ tool: Tool, _ id: String) {
        self.tool = tool
        self.id = id
    }
}

/// How a finished request went. `seconds` covers what the tool can time reliably.
public struct RequestResult: Sendable, Equatable {
    public var outputTokens: Int
    public var seconds: TimeInterval

    public init(outputTokens: Int, seconds: TimeInterval) {
        self.outputTokens = outputTokens
        self.seconds = seconds
    }

    /// Nil for replies too small or too quick to say anything about speed.
    public var rate: Double? {
        guard outputTokens >= 10, seconds >= 0.3 else { return nil }
        return Double(outputTokens) / seconds
    }
}

/// What the sources report, in one vocabulary for every tool.
public enum MonitorEvent: Sendable {
    /// A session exists; nil fields leave what is known alone.
    case describe(SessionKey, surface: Surface? = nil, title: String? = nil, model: String? = nil)
    case running(SessionKey, at: TimeInterval)
    case stopped(SessionKey, at: TimeInterval)
    /// Drops the session without showing it as finished (its process is gone, its log went stale).
    case discard(SessionKey)
    /// The agent waits for the person, or stopped waiting.
    case attention(SessionKey, Bool, at: TimeInterval)
    case requestStarted(SessionKey, stream: String, model: String?, at: TimeInterval)
    /// `tokens` is the estimate so far for this request, nil when only the phase is known.
    case progress(SessionKey, stream: String, tokens: Double?, phase: Phase, at: TimeInterval)
    case requestEnded(SessionKey, stream: String, result: RequestResult?, at: TimeInterval)
    /// A better measurement of the request that ended last.
    case corrected(SessionKey, RequestResult)
}

/// The state of every known session. A plain value: events in, snapshots out, time passed in,
/// so the whole thing can be tested without a clock or a file.
public struct SessionMonitor: Sendable {
    /// How long a finished task stays visible.
    static let linger: TimeInterval = 4
    /// Without new text for this long a stream no longer counts as writing.
    static let stall: TimeInterval = 2.5

    struct Stream: Sendable {
        var startedAt: TimeInterval
        var phase: Phase = .waiting
        var phaseSince: TimeInterval
        var meter = RateMeter()
        var lastTextAt: TimeInterval?
    }

    struct Session: Sendable {
        var surface: Surface?
        var title: String?
        var model: String?
        var isRunning = false
        var needsAttention = false
        var startedAt: TimeInterval = 0
        var finishedAt: TimeInterval?
        var idleSince: TimeInterval = 0
        var lastEventAt: TimeInterval = 0
        var streams: [String: Stream] = [:]
        /// False until the turn's first request goes out.
        var hasRequested = false
        var lastAverage: Double?
        var outputTokens = 0
    }

    private(set) var sessions: [SessionKey: Session] = [:]
    /// Surfaces whose process is running.
    public var runningSurfaces: [Tool: Set<Surface>] = [:]

    public init() {}

    public func isRunning(_ key: SessionKey) -> Bool { sessions[key]?.isRunning ?? false }
    public func model(of key: SessionKey) -> String? { sessions[key]?.model }
    public func hasTitle(_ key: SessionKey) -> Bool { sessions[key]?.title != nil }
    public func lastEvent(_ key: SessionKey) -> TimeInterval? { sessions[key]?.lastEventAt }
    public func runningSessions(of tool: Tool) -> [SessionKey] {
        sessions.filter { $0.key.tool == tool && $0.value.isRunning }.map(\.key)
    }

    public mutating func apply(_ event: MonitorEvent) {
        switch event {
        case .describe(let key, let surface, let title, let model):
            update(key) { session in
                if let surface { session.surface = surface }
                if let title, !title.isEmpty { session.title = title }
                if let model { session.model = model }
            }
        case .running(let key, let time):
            update(key) { $0.start(at: time) }
        case .stopped(let key, let time):
            guard sessions[key]?.isRunning == true else { return }
            update(key) { session in
                session.isRunning = false
                session.needsAttention = false
                session.streams = [:]
                session.finishedAt = time
            }
        case .discard(let key):
            sessions[key] = nil
        case .attention(let key, let waiting, let time):
            guard sessions[key]?.needsAttention != waiting else { return }
            update(key) { session in
                if waiting { session.start(at: time) }
                session.needsAttention = waiting
                session.idleSince = time
            }
        case .requestStarted(let key, let stream, let model, let time):
            update(key) { session in
                session.start(at: time)
                session.needsAttention = false
                if let model { session.model = model }
                // The log can announce a request after its first words were already seen live.
                if let current = session.streams[stream], (current.lastTextAt ?? 0) > time { return }
                session.streams[stream] = Stream(startedAt: time, phaseSince: time)
                session.hasRequested = true
                session.lastEventAt = time
            }
        case .progress(let key, let stream, let tokens, let phase, let time):
            update(key) { session in
                session.start(at: time)
                session.needsAttention = false
                var current = session.streams[stream] ?? Stream(startedAt: time, phaseSince: time)
                if current.phase != phase {
                    current.phase = phase
                    current.phaseSince = time
                }
                if let tokens, tokens > current.meter.total || current.lastTextAt == nil {
                    current.meter.record(tokens: tokens, at: time)
                    current.lastTextAt = time
                }
                session.streams[stream] = current
                session.hasRequested = true
                session.lastEventAt = time
            }
        case .requestEnded(let key, let stream, let result, let time):
            update(key) { session in
                session.streams[stream] = nil
                if session.streams.isEmpty { session.idleSince = time }
                if let result {
                    session.outputTokens += result.outputTokens
                    if let rate = result.rate { session.lastAverage = rate }
                }
                session.lastEventAt = time
            }
        case .corrected(let key, let result):
            update(key) { if let rate = result.rate { $0.lastAverage = rate } }
        }
    }

    private mutating func update(_ key: SessionKey, _ change: (inout Session) -> Void) {
        var session = sessions[key] ?? Session()
        change(&session)
        sessions[key] = session
    }

    /// Forgets sessions that ended a while ago, so the dictionary doesn't grow for weeks.
    public mutating func prune(at now: TimeInterval) {
        sessions = sessions.filter { _, session in
            session.isRunning || now - max(session.finishedAt ?? 0, session.lastEventAt) < 3600
        }
    }

    // MARK: Snapshot

    public func snapshot(at now: TimeInterval, speeds: SpeedBook = SpeedBook()) -> Snapshot {
        var tools: [ToolSnapshot] = []
        for tool in Tool.allCases {
            let running = tool.isSupported ? runningSurfaces[tool] ?? [] : []
            let mine = sessions.filter { $0.key.tool == tool }
                .compactMap { key, session in session.snapshot(key: key, at: now) }
                .map { task in
                    var task = task
                    task.pace = task.model.flatMap { speeds.pace(tool: tool, model: $0, at: now) }
                    return task
                }
                // Started first stays on top, so rows don't jump when a rate changes.
                .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
            let surfaces = Surface.allCases.map { surface in
                let tasks = mine.filter { $0.surface == surface }
                return SurfaceSnapshot(
                    surface: surface,
                    isRunning: running.contains(surface) || tasks.contains { $0.phase != .finished },
                    tasks: tasks
                )
            }
            tools.append(ToolSnapshot(tool: tool, surfaces: surfaces))
        }
        return Snapshot(tools: tools)
    }
}

private extension SessionMonitor.Session {
    mutating func start(at time: TimeInterval) {
        guard !isRunning else { return }
        isRunning = true
        startedAt = time
        idleSince = time
        finishedAt = nil
        hasRequested = false
        outputTokens = 0
        lastEventAt = max(lastEventAt, time)
    }

    func snapshot(key: SessionKey, at now: TimeInterval) -> TaskSnapshot? {
        if !isRunning {
            guard let finishedAt, now - finishedAt < SessionMonitor.linger else { return nil }
        }
        // A stream that went quiet still belongs to the request, but it isn't writing.
        let writing = streams.values.filter {
            $0.phase == .writing && now - ($0.lastTextAt ?? 0) < SessionMonitor.stall
        }
        let rates = writing.compactMap { $0.meter.rate(at: now) }
        let reading: Reading? = rates.isEmpty ? lastAverage.map(Reading.average) : .live(rates.reduce(0, +))

        let phase: Phase
        let since: TimeInterval
        if !isRunning {
            (phase, since) = (.finished, finishedAt ?? now)
        } else if needsAttention {
            (phase, since) = (.attention, idleSince)
        } else if let first = writing.min(by: { $0.phaseSince < $1.phaseSince }) {
            (phase, since) = (.writing, first.phaseSince)
        } else if let thinking = streams.values.filter({ $0.phase == .thinking }).min(by: { $0.phaseSince < $1.phaseSince }) {
            (phase, since) = (.thinking, thinking.phaseSince)
        } else if let first = streams.values.min(by: { $0.phaseSince < $1.phaseSince }) {
            (phase, since) = (.waiting, first.phaseSince)
        } else {
            (phase, since) = (hasRequested ? .tool : .waiting, idleSince)
        }
        return TaskSnapshot(
            id: "\(key.tool.rawValue)/\(key.id)",
            surface: surface ?? .cli,
            title: title ?? "未命名任务",
            model: model,
            phase: phase,
            phaseSince: since,
            startedAt: startedAt,
            reading: reading,
            streams: streams.count,
            outputTokens: outputTokens
        )
    }
}
