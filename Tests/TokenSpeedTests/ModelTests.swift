import Foundation
import Testing
@testable import TokenSpeedCore

private let key = SessionKey(.claude, "s1")

/// Feeds a stream that writes `rate` tokens per second and returns the meter.
private func meter(rate: Double, seconds: Double, every interval: Double = 0.2) -> RateMeter {
    var meter = RateMeter()
    var time = 0.0
    while time <= seconds + 0.001 {
        meter.record(tokens: time * rate, at: 100 + time)
        time += interval
    }
    return meter
}

@Suite struct RateMeterTests {
    @Test(arguments: [10.0, 50, 240]) func `a steady stream reads as its rate`(rate: Double) throws {
        let value = try #require(meter(rate: rate, seconds: 5).rate(at: 105.1))
        #expect(abs(value - rate) < rate * 0.01)
    }

    @Test func `the first moments give no number`() {
        #expect(meter(rate: 50, seconds: 0.2).rate(at: 100.2) == nil)
        #expect(RateMeter().rate(at: 100) == nil)
    }

    @Test func `a stream that stops falls to zero`() throws {
        let meter = meter(rate: 50, seconds: 5)
        let soon = try #require(meter.rate(at: 106))
        #expect(soon < 30)
        #expect(try #require(meter.rate(at: 108)) == 0)
    }

    @Test func `only the last two seconds count`() throws {
        var meter = meter(rate: 10, seconds: 10)
        for step in 1...15 { meter.record(tokens: 100 + Double(step) * 20, at: 110 + Double(step) * 0.2) }
        #expect(abs(try #require(meter.rate(at: 113)) - 100) < 1)
    }

    @Test func `counts never go down`() {
        var meter = RateMeter()
        meter.record(tokens: 100, at: 1)
        meter.record(tokens: 40, at: 2)
        #expect(meter.total == 100)
    }
}

@Suite struct SpeedTierTests {
    @Test(arguments: zip([0.0, 19.4, 19.6, 49.4, 49.6, 99.4, 99.6, 900], [SpeedTier.slow, .slow, .medium, .medium, .fast, .fast, .blazing, .blazing]))
    func `bands start at 20, 50 and 100 of the number shown`(rate: Double, tier: SpeedTier) {
        #expect(SpeedTier(rate: rate) == tier)
    }
}

@Suite struct TokenEstimatorTests {
    @Test func `CJK and Latin characters are counted apart`() {
        #expect(TextUnits(counting: "修复 bug，OK") == TextUnits(latin: 6, cjk: 3))
    }

    @Test func `exact counts correct an unknown model quickly`() {
        var estimator = TokenEstimator()
        let units = TextUnits(latin: 1200)
        for _ in 0..<4 { estimator.learn(exact: 400, units: units, model: "m") }
        #expect(abs(estimator.tokens(units, model: "m") - 400) < 12)
    }

    @Test func `one odd reply barely moves a fitted model`() {
        var estimator = TokenEstimator()
        let units = TextUnits(latin: 1000)
        let before = estimator.tokens(units, model: "claude-opus-5-5")
        estimator.learn(exact: 200, units: units, model: "claude-opus-5-5")
        #expect(abs(estimator.tokens(units, model: "claude-opus-5-5") - before) < before * 0.05)
    }

    @Test func `short replies teach nothing`() {
        var estimator = TokenEstimator()
        estimator.learn(exact: 12, units: TextUnits(latin: 300), model: "m")
        #expect(estimator.corrections.isEmpty)
    }
}

@Suite struct SessionMonitorTests {
    private func task(_ monitor: SessionMonitor, at time: Double) -> TaskSnapshot? { monitor.snapshot(at: time).tasks.first }

    /// A session that has been writing 50 tokens per second since second 10.
    private func writing(until end: Double) -> SessionMonitor {
        var monitor = SessionMonitor()
        monitor.apply(.describe(key, surface: .desktop, title: "任务"))
        monitor.apply(.requestStarted(key, stream: "main", model: "m", at: 9))
        var time = 10.0
        while time <= end {
            monitor.apply(.progress(key, stream: "main", tokens: (time - 10) * 50, phase: .writing, at: time))
            time += 0.25
        }
        return monitor
    }

    @Test func `a request goes from waiting to writing to a tool to done`() throws {
        var monitor = SessionMonitor()
        monitor.apply(.running(key, at: 8))
        #expect(task(monitor, at: 8)?.phase == .waiting)

        monitor = writing(until: 14)
        let live = try #require(task(monitor, at: 14))
        #expect(live.phase == .writing)
        #expect(live.reading?.isLive == true)
        #expect(abs(live.reading!.value - 50) < 1)

        monitor.apply(.requestEnded(key, stream: "main", result: RequestResult(outputTokens: 200, seconds: 5), at: 14))
        #expect(task(monitor, at: 15)?.phase == .tool)
        #expect(task(monitor, at: 15)?.reading == .average(40))

        monitor.apply(.stopped(key, at: 16))
        #expect(task(monitor, at: 17)?.phase == .finished)
        #expect(task(monitor, at: 21) == nil)
    }

    @Test func `hidden thinking shows no live number`() {
        var monitor = SessionMonitor()
        monitor.apply(.requestStarted(key, stream: "main", model: nil, at: 1))
        monitor.apply(.progress(key, stream: "main", tokens: nil, phase: .thinking, at: 2))
        #expect(task(monitor, at: 6)?.phase == .thinking)
        #expect(task(monitor, at: 6)?.phaseSince == 2)
        #expect(task(monitor, at: 6)?.reading == nil)
    }

    @Test func `subagents add up in their session's row`() throws {
        var monitor = writing(until: 14)
        monitor.apply(.requestStarted(key, stream: "agent-1", model: nil, at: 10))
        for step in 0...16 {
            monitor.apply(.progress(key, stream: "agent-1", tokens: Double(step) * 7.5, phase: .writing, at: 10 + Double(step) * 0.25))
        }
        let both = try #require(task(monitor, at: 14))
        #expect(both.streams == 2)
        #expect(abs(both.reading!.value - 80) < 2)
        #expect(monitor.snapshot(at: 14).tasks.count == 1)
    }

    @Test func `a request announced late keeps what was already seen live`() throws {
        var monitor = writing(until: 14)
        monitor.apply(.requestStarted(key, stream: "main", model: nil, at: 9.5))
        #expect(abs(try #require(task(monitor, at: 14)?.reading).value - 50) < 1)
    }

    @Test func `only tasks whose model is working count towards the total`() {
        var monitor = writing(until: 14)
        let other = SessionKey(.codex, "c1")
        monitor.apply(.requestStarted(other, stream: "c1", model: nil, at: 1))
        monitor.apply(.requestEnded(other, stream: "c1", result: RequestResult(outputTokens: 300, seconds: 10), at: 11))
        #expect(abs(monitor.snapshot(at: 14).totalRate - 50) < 1)
        // Its next request is out: the last average is the best guess until it ends.
        monitor.apply(.requestStarted(other, stream: "c1", model: nil, at: 13))
        #expect(abs(monitor.snapshot(at: 14).totalRate - 80) < 1)
    }

    @Test func `waiting for the person shows as such until it is over`() {
        var monitor = writing(until: 12)
        monitor.apply(.requestEnded(key, stream: "main", result: nil, at: 12))
        monitor.apply(.attention(key, true, at: 13))
        #expect(task(monitor, at: 14)?.phase == .attention)
        monitor.apply(.attention(key, false, at: 15))
        #expect(task(monitor, at: 16)?.phase == .tool)
    }

    @Test func `the dot is green when either surface is open`() throws {
        var monitor = SessionMonitor()
        monitor.runningSurfaces = [.kimi: [.desktop], .antigravity: [.desktop]]
        let tools = monitor.snapshot(at: 0).tools
        #expect(tools.map(\.tool) == Tool.allCases)
        #expect(try #require(tools.first { $0.tool == .kimi }).isRunning)
        #expect(try #require(tools.first { $0.tool == .claude }).isRunning == false)
        // Antigravity isn't read, so it never claims to run.
        #expect(try #require(tools.first { $0.tool == .antigravity }).isRunning == false)
    }
}

@Suite struct SpeedBookTests {
    private func book(usual: [Double], recent: [Double], now: TimeInterval = 1_000_000) -> SpeedBook {
        var book = SpeedBook()
        for (index, rate) in usual.enumerated() { book.record(.init(outputTokens: 1000, seconds: 1000 / rate), tool: .claude, model: "m", at: now - 80_000 + Double(index)) }
        for (index, rate) in recent.enumerated() { book.record(.init(outputTokens: 1000, seconds: 1000 / rate), tool: .claude, model: "m", at: now - 100 + Double(index)) }
        return book
    }

    private let steady = (0..<60).map { 90 + Double($0 % 21) }

    @Test func `tells when a model is off its usual speed`() throws {
        let slow = try #require(book(usual: steady, recent: Array(repeating: 60, count: 8)).pace(tool: .claude, model: "m", at: 1_000_000))
        #expect(abs(slow - 0.6) < 0.02)
        let fast = try #require(book(usual: steady, recent: Array(repeating: 150, count: 8)).pace(tool: .claude, model: "m", at: 1_000_000))
        #expect(abs(fast - 1.5) < 0.02)
        #expect(book(usual: steady, recent: Array(repeating: 92, count: 8)).pace(tool: .claude, model: "m", at: 1_000_000) == nil)
    }

    @Test func `keeps quiet about a model that always varies`() {
        let wild = (0..<60).map { $0 % 2 == 0 ? 40.0 : 160 }
        #expect(book(usual: wild, recent: Array(repeating: 60, count: 8)).pace(tool: .claude, model: "m", at: 1_000_000) == nil)
    }

    @Test func `needs enough to compare`() {
        #expect(book(usual: Array(steady.prefix(30)), recent: Array(repeating: 60, count: 8)).pace(tool: .claude, model: "m", at: 1_000_000) == nil)
        #expect(book(usual: steady, recent: Array(repeating: 60, count: 5)).pace(tool: .claude, model: "m", at: 1_000_000) == nil)
        // An hour later it is no longer about now.
        #expect(book(usual: steady, recent: Array(repeating: 60, count: 8)).pace(tool: .claude, model: "m", at: 1_003_600) == nil)
        var twice = SpeedBook()
        twice.record(.init(outputTokens: 500, seconds: 5), tool: .kimi, model: "m", at: 7)
        twice.record(.init(outputTokens: 500, seconds: 5), tool: .kimi, model: "m", at: 7)
        #expect(twice.entries["kimi/m"]?.count == 1)
        var short = SpeedBook()
        short.record(.init(outputTokens: 150, seconds: 2), tool: .claude, model: "m", at: 0)
        #expect(short.entries.isEmpty)
    }
}
