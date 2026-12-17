import Foundation

/// An agent product. A desktop app and its CLI are one tool with two surfaces.
public enum Tool: String, CaseIterable, Sendable, Identifiable {
    case claude, codex, openCode, kimi, deepSeek, antigravity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "CodeX"
        case .openCode: "OpenCode"
        case .kimi: "Kimi"
        case .deepSeek: "DeepSeek Harness"
        case .antigravity: "Antigravity"
        }
    }

    /// For a button.
    public var shortName: String { self == .deepSeek ? "DeepSeek" : displayName }

    /// Antigravity keeps its place in the list but nothing of it is read.
    public var isSupported: Bool { self != .antigravity }
}

public enum Surface: String, CaseIterable, Sendable, Identifiable {
    case desktop, cli

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .desktop: "Desktop"
        case .cli: "CLI"
        }
    }
}

/// What a running task is doing right now.
public enum Phase: Sendable, Equatable {
    /// The request is out and nothing has come back yet.
    case waiting
    case thinking
    case writing
    /// The model is done for now; a tool it asked for is running.
    case tool
    /// The agent waits for the person (a permission prompt, a question).
    case attention
    case finished

    /// True while the model itself is working, so a rate means something now.
    public var isGenerating: Bool { self == .waiting || self == .thinking || self == .writing }
}

/// The four speed bands the colours follow, slowest first.
public enum SpeedTier: Int, CaseIterable, Sendable {
    case slow, medium, fast, blazing

    /// Lower bounds in tokens per second, in case order.
    public static let lowerBounds: [Double] = [0, 20, 50, 100]

    /// Judges the rounded rate, the one people see: 99.6 reads as 100 and belongs with it.
    public init(rate: Double) {
        let index = Self.lowerBounds.lastIndex { rate.rounded() >= $0 } ?? 0
        self = SpeedTier(rawValue: index) ?? .slow
    }
}

/// A rate and how it was obtained.
public enum Reading: Sendable, Equatable {
    /// Measured while the text streams.
    case live(Double)
    /// The last finished request, from the tool's own token count.
    case average(Double)

    public var value: Double {
        switch self {
        case .live(let value), .average(let value): value
        }
    }

    public var isLive: Bool { if case .live = self { true } else { false } }
}
