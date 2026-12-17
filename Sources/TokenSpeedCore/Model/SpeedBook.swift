import Foundation

/// What speed is usual for each model, from its requests of the last days, and whether it is off that now.
public struct SpeedBook: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var at: TimeInterval
        var rate: Double
    }

    /// Shorter replies say more about the wait for the first word than about speed.
    static let minimumTokens = 200
    static let recentCount = 8
    static let recentSpan: TimeInterval = 1800
    static let history: TimeInterval = 7 * 86400
    static let capacity = 300
    /// Requests that make a habit.
    static let usualCount = 40

    private(set) var entries: [String: [Entry]] = [:]

    public init() {}

    private static func name(_ tool: Tool, _ model: String) -> String { tool.rawValue + "/" + model }

    /// Returns true when the request counted.
    @discardableResult
    mutating func record(_ result: RequestResult, tool: Tool, model: String, at time: TimeInterval) -> Bool {
        guard result.outputTokens >= Self.minimumTokens, let rate = result.rate else { return false }
        let name = Self.name(tool, model)
        var list = entries[name] ?? []
        // After a start the last hour of the logs is read once more.
        guard !list.contains(where: { $0.at == time }) else { return false }
        list.insert(Entry(at: time, rate: rate), at: (list.lastIndex { $0.at < time } ?? -1) + 1)
        entries[name] = Array(list.filter { time - $0.at < Self.history }.suffix(Self.capacity))
        return true
    }

    mutating func prune(at now: TimeInterval) {
        entries = entries.filter { now - ($0.value.last?.at ?? 0) < Self.history }
    }

    /// The model's speed now over its usual one, 0.6 being 40% slower. Nil while it is nothing special: some
    /// models vary a lot, so it has to leave the middle half of what that model does, not a fixed margin.
    func pace(tool: Tool, model: String, at now: TimeInterval) -> Double? {
        guard let list = entries[Self.name(tool, model)] else { return nil }
        let recent = list.suffix(Self.recentCount).filter { now - $0.at < Self.recentSpan }.map(\.rate).sorted()
        let usual = list.filter { now - $0.at >= Self.recentSpan && now - $0.at < Self.history }.map(\.rate).sorted()
        guard recent.count == Self.recentCount, usual.count >= Self.usualCount else { return nil }
        let current = (recent[recent.count / 2 - 1] + recent[recent.count / 2]) / 2
        let pace = current / usual[usual.count / 2]
        let isSlow = current < usual[usual.count / 4] && pace < 0.8
        let isFast = current > usual[usual.count * 3 / 4] && pace > 1.2
        return isSlow || isFast ? pace : nil
    }
}
