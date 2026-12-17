import SwiftUI
import TokenSpeedCore

/// Green while the software is open, red while it isn't. Sends out a ring while it is working.
struct StatusDot: View {
    var color: Color
    var isPulsing: Bool
    var size: CGFloat = 8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .background {
                Circle().fill(color.opacity(0.2)).padding(-size * 0.38)
            }
            .background {
                if isPulsing && !reduceMotion {
                    Circle()
                        .fill(color)
                        .phaseAnimator([false, true]) { ring, isOut in
                            ring.scaleEffect(isOut ? 2.9 : 1).opacity(isOut ? 0 : 0.4)
                        } animation: { isOut in
                            isOut ? .easeOut(duration: 1.5) : .linear(duration: 0.01)
                        }
                }
            }
            .animation(Motion.list, value: color)
    }
}

/// A tiny dot matrix that shows what a task is doing: a wave while text streams, a breathing square
/// while the model thinks, a dot running round while a tool works.
struct PixelIndicator: View {
    var phase: Phase
    var color: Color
    var isAnimated: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let grid = 5
    private static let size: CGFloat = 14
    private static let ring = [(1, 1), (2, 1), (3, 1), (3, 2), (3, 3), (2, 3), (1, 3), (1, 2)]
    private static let check: Set<[Int]> = [[0, 2], [1, 3], [2, 4], [3, 3], [3, 2], [4, 1], [4, 0]]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !isAnimated || reduceMotion || phase == .finished)) { timeline in
            let time = reduceMotion ? 0.4 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let cell = size.width / CGFloat(Self.grid)
                for x in 0..<Self.grid {
                    for y in 0..<Self.grid {
                        let level = brightness(x, y, time)
                        let dot = CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: cell).insetBy(dx: cell * 0.15, dy: cell * 0.15)
                        context.fill(Path(roundedRect: dot, cornerRadius: cell * 0.18), with: .color(color.opacity(0.14 + 0.86 * level)))
                    }
                }
            }
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityHidden(true)
    }

    private func brightness(_ x: Int, _ y: Int, _ time: TimeInterval) -> Double {
        switch phase {
        case .writing:
            // A wave travelling right, filling each column from the bottom.
            let crest = (sin(time * 7 - Double(x) * 1.1) + 1) / 2 * Double(Self.grid)
            return Double(Self.grid - y) <= crest ? 1 : 0
        case .thinking:
            let distance = Double(max(abs(x - 2), abs(y - 2)))
            return pow((sin(time * 3.4 - distance * 1.5) + 1) / 2, 2)
        case .waiting:
            let isEdge = max(abs(x - 2), abs(y - 2)) == 2
            return isEdge ? (sin(time * 3) + 1) / 2 * 0.8 : 0
        case .tool:
            guard let index = Self.ring.firstIndex(where: { $0 == (x, y) }) else { return 0 }
            let head = (time * 9).truncatingRemainder(dividingBy: Double(Self.ring.count))
            let behind = (head - Double(index) + Double(Self.ring.count)).truncatingRemainder(dividingBy: Double(Self.ring.count))
            return max(0, 1 - behind / 4)
        case .attention:
            let isMark = x == 2 && y != 3
            return isMark ? 0.55 + 0.45 * sin(time * 4) : 0
        case .finished:
            return Self.check.contains([x, y]) ? 1 : 0
        }
    }
}

extension TaskSnapshot {
    /// The colour of its speed while it writes, otherwise of what it is doing.
    var indicatorColor: Color {
        switch phase {
        case .writing: reading.map { SpeedTier(rate: $0.value).color } ?? Palette.sky
        case .attention: SpeedTier.medium.color
        case .finished: Palette.running
        case .waiting, .thinking: Palette.sky
        case .tool: Palette.tertiary
        }
    }
}

/// Text with a light passing over it, for work without a measurable speed.
struct ShimmerText: View {
    var text: String
    var isAnimated: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isAnimated || reduceMotion)) { timeline in
            let position = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8 * 2 - 0.5
            Text(text).foregroundStyle(reduceMotion ? AnyShapeStyle(Palette.secondary) : AnyShapeStyle(LinearGradient(
                colors: [Palette.tertiary, Palette.sky, Palette.tertiary],
                startPoint: UnitPoint(x: position - 0.35, y: 0.5), endPoint: UnitPoint(x: position + 0.35, y: 0.5)
            )))
        }
    }
}

/// How far a model is off its usual speed. Only there when that is worth a look.
struct PaceLabel: View {
    /// 0.6 is 40% slower than usual.
    var pace: Double

    private var isSlower: Bool { pace < 1 }
    private var percent: Int { Int((abs(pace - 1) * 100).rounded()) }

    var body: some View {
        HStack(spacing: 1.5) {
            Image(systemName: isSlower ? "arrow.down" : "arrow.up").font(.system(size: 8, weight: .heavy))
            Text(verbatim: pace >= 3 ? "×\(Int(pace.rounded()))" : "\(percent)%").font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
        }
        .foregroundStyle((isSlower ? SpeedTier.slow : .fast).textColor)
        .fixedSize()
        .help(isSlower ? "最近 8 次请求比这个模型平时慢 \(percent)%" : "最近 8 次请求比这个模型平时快 \(percent)%")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isSlower ? "比平时慢 \(percent)%" : "比平时快 \(percent)%")
    }
}

/// A rate in its speed colour.
struct RateBadge: View {
    var reading: Reading?
    /// False while a tool runs or the agent waits: the number is the last one, not the current one.
    var isCurrent: Bool

    private var tier: SpeedTier? { reading.map { SpeedTier(rate: $0.value) } }

    var body: some View {
        HStack(spacing: 3) {
            if case .average = reading, isCurrent {
                Text("平均").font(.system(size: 9.5, weight: .medium)).opacity(0.75)
            }
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                if let reading {
                    Text(verbatim: "\(Int(reading.value.rounded()))")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: reading.value))
                } else {
                    Text(verbatim: "–").font(.system(size: 13.5, weight: .bold, design: .rounded))
                }
                Text("toks/s").font(.system(size: 10.5, weight: .medium, design: .rounded)).opacity(0.8)
            }
        }
        .foregroundStyle(tier?.textColor ?? Palette.tertiary)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background((tier?.color ?? Palette.tertiary).opacity(0.13), in: .capsule)
        .opacity(isCurrent ? 1 : 0.5)
        .animation(Motion.list, value: reading)
        .animation(Motion.fade, value: isCurrent)
        .fixedSize()
    }
}
