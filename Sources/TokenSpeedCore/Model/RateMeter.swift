import Foundation

/// Tokens per second over the last couple of seconds, from cumulative counts.
public struct RateMeter: Sendable, Equatable {
    /// How far back the rate looks.
    public static let window: TimeInterval = 2
    /// No rate until this much has been seen: the first few chunks often arrive in a burst.
    static let minimumSpan: TimeInterval = 0.4
    /// Plugins report every fifth of a second, CodeX every half. Only a longer silence counts as slowing down.
    static let silence: TimeInterval = 0.8

    private struct Sample: Sendable, Equatable {
        var time: TimeInterval
        var tokens: Double
    }

    private var samples: [Sample] = []

    public init() {}

    public var total: Double { samples.last?.tokens ?? 0 }

    /// Records the cumulative count at a moment. Counts never go down.
    public mutating func record(tokens: Double, at time: TimeInterval) {
        let tokens = max(tokens, total)
        if let last = samples.last, time <= last.time {
            samples[samples.count - 1].tokens = tokens
            return
        }
        samples.append(Sample(time: time, tokens: tokens))
        // Keep one sample older than the window as the baseline.
        let cutoff = time - Self.window
        if let baseline = samples.lastIndex(where: { $0.time <= cutoff }), baseline > 0 {
            samples.removeFirst(baseline)
        }
    }

    /// The rate at `time`, or nil before there is enough to tell.
    public func rate(at time: TimeInterval) -> Double? {
        // One sample is a start, not a speed.
        guard samples.count > 1, let first = samples.first, let last = samples.last else { return nil }
        let end = time - last.time > Self.silence ? time : last.time
        let start = max(first.time, end - Self.window)
        guard end - start >= Self.minimumSpan else { return nil }
        return max(0, total - tokens(at: start)) / (end - start)
    }

    /// The cumulative count at a moment, interpolated between samples.
    private func tokens(at time: TimeInterval) -> Double {
        guard let after = samples.firstIndex(where: { $0.time >= time }) else { return total }
        guard after > 0 else { return samples[0].tokens }
        let (a, b) = (samples[after - 1], samples[after])
        return a.tokens + (b.tokens - a.tokens) * (time - a.time) / (b.time - a.time)
    }
}
