import Foundation

public struct TaskSnapshot: Sendable, Equatable, Identifiable {
    public var id: String
    public var surface: Surface
    public var title: String
    public var model: String?
    public var phase: Phase
    public var phaseSince: TimeInterval
    public var startedAt: TimeInterval
    public var reading: Reading?
    /// Requests in flight at once: the main loop plus its subagents.
    public var streams: Int
    public var outputTokens: Int
    /// The model's speed lately over its usual one; nil while that is nothing special.
    public var pace: Double?

    public init(id: String, surface: Surface, title: String, model: String? = nil, phase: Phase, phaseSince: TimeInterval, startedAt: TimeInterval, reading: Reading?, streams: Int = 1, outputTokens: Int = 0, pace: Double? = nil) {
        self.id = id
        self.surface = surface
        self.title = title
        self.model = model
        self.phase = phase
        self.phaseSince = phaseSince
        self.startedAt = startedAt
        self.reading = reading
        self.streams = streams
        self.outputTokens = outputTokens
        self.pace = pace
    }
}

public struct SurfaceSnapshot: Sendable, Equatable, Identifiable {
    public var surface: Surface
    public var isRunning: Bool
    public var tasks: [TaskSnapshot]

    public var id: Surface { surface }

    public init(surface: Surface, isRunning: Bool, tasks: [TaskSnapshot]) {
        self.surface = surface
        self.isRunning = isRunning
        self.tasks = tasks
    }
}

public struct ToolSnapshot: Sendable, Equatable, Identifiable {
    public var tool: Tool
    public var surfaces: [SurfaceSnapshot]

    public var id: Tool { tool }
    /// Green dot: either surface is open.
    public var isRunning: Bool { surfaces.contains(where: \.isRunning) }
    public var tasks: [TaskSnapshot] { surfaces.flatMap(\.tasks) }

    public init(tool: Tool, surfaces: [SurfaceSnapshot]) {
        self.tool = tool
        self.surfaces = surfaces
    }
}

public struct Snapshot: Sendable, Equatable {
    public var tools: [ToolSnapshot]
    /// Another program holds the port the plugins report to, so nothing is live until it lets go.
    public var isPortTaken = false

    public static let empty = SessionMonitor().snapshot(at: 0)

    public init(tools: [ToolSnapshot]) { self.tools = tools }

    public var tasks: [TaskSnapshot] { tools.flatMap(\.tasks) }
    public var runningCount: Int { tasks.count { $0.phase != .finished } }
    public var generatingCount: Int { tasks.count { $0.phase.isGenerating } }

    /// Sum over the tasks whose model is working right now. Tasks running a tool don't count.
    public var totalRate: Double {
        tasks.filter(\.phase.isGenerating).compactMap(\.reading?.value).reduce(0, +)
    }
}
