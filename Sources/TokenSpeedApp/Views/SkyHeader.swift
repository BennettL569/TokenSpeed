import SwiftUI
import TokenSpeedCore

/// The sky at the top of the panel. The faster tokens come in, the faster the clouds pass, and the
/// last minute of speed is the horizon the list sits on.
struct SkyHeader: View {
    static let height: CGFloat = 172

    let store: SpeedStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var rate: Int { Int(store.snapshot.totalRate.rounded()) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            SkyCanvas(store: store, isStill: reduceMotion)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("TokenSpeed").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                    Spacer()
                    ActivityPill(count: store.snapshot.runningCount)
                    OptionsMenu(store: store)
                }
                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    RollingNumber(value: rate, size: 58)
                        .foregroundStyle(Palette.ink)
                    Text("toks/s")
                        .font(.system(size: 16, weight: .medium, design: .rounded))
                        .foregroundStyle(Palette.secondary)
                }
                .padding(.top, 8)
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .padding(.top, 14)
        }
        .frame(height: Self.height)
    }
}

/// How many tasks are running, with a dot that breathes while any is.
private struct ActivityPill: View {
    var count: Int

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(color: count > 0 ? Palette.running : Palette.tertiary, isPulsing: count > 0, size: 6)
            Text(count > 0 ? "\(count) 个任务进行中" : "没有进行中的任务")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(count > 0 ? SpeedTier.fast.textColor : Palette.secondary)
                .contentTransition(.numericText(value: Double(count)))
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(.white.opacity(0.72), in: .capsule)
        .animation(Motion.list, value: count)
    }
}

/// Sky, clouds and the speed curve.
private struct SkyCanvas: View {
    let store: SpeedStore
    var isStill: Bool

    @State private var wind = Wind()

    /// Nothing but the clouds moves once the curve is flat.
    private var isFlat: Bool { store.history.allSatisfy { $0 == 0 } }

    var body: some View {
        ZStack {
            LinearGradient(stops: [
                .init(color: Palette.skyTop, location: 0), .init(color: Palette.skyMiddle, location: 0.6), .init(color: Palette.ground, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !store.isOpen || isStill)) { timeline in
                let distance = wind.blow(to: timeline.date.timeIntervalSinceReferenceDate, rate: store.history.last ?? 0)
                ZStack(alignment: .topLeading) {
                    ForEach(Cloud.all.indices, id: \.self) { index in
                        let cloud = Cloud.all[index]
                        CloudView(width: cloud.width).opacity(cloud.opacity).offset(x: cloud.x(after: distance), y: cloud.y)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !store.isOpen || isStill || isFlat)) { timeline in
                let elapsed = timeline.date.timeIntervalSinceReferenceDate - store.lastSampleAt
                let history = store.history
                Canvas { context, size in
                    drawHorizon(context, size, history: history, progress: isStill ? 1 : min(1, max(0, elapsed / SpeedStore.sampleInterval)))
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private func drawHorizon(_ context: GraphicsContext, _ size: CGSize, history: [Double], progress: Double) {
        let tallest = size.height * 0.34
        let base = size.height - 3
        let scale = wind.scale(for: history.max() ?? 0)
        let step = size.width / CGFloat(history.count - 2)
        // The newest point slides in from the right edge while the next one is on its way.
        let points = history.enumerated().map { index, rate in
            CGPoint(x: (CGFloat(index) - progress) * step, y: base - CGFloat(rate / scale) * tallest)
        }
        let curve = Path(smoothThrough: points)
        var ground = curve
        ground.addLine(to: CGPoint(x: size.width + step, y: size.height + 1))
        ground.addLine(to: CGPoint(x: -step, y: size.height + 1))
        ground.closeSubpath()
        context.fill(ground, with: .linearGradient(
            Gradient(colors: [Palette.ground.opacity(0.55), Palette.ground]),
            startPoint: CGPoint(x: 0, y: base - tallest), endPoint: CGPoint(x: 0, y: base)
        ))
        // Height is speed, so a vertical gradient colours the line by speed band.
        let position = { (rate: Double) in min(1, max(0, rate / scale)) }
        var stops: [Gradient.Stop] = [.init(color: Palette.hairline, location: position(3)), .init(color: SpeedTier.slow.color, location: position(12))]
        for (tier, bound) in zip(SpeedTier.allCases, SpeedTier.lowerBounds).dropFirst() {
            stops.append(.init(color: tier.color, location: position(bound)))
        }
        context.stroke(curve, with: .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: 0, y: base), endPoint: CGPoint(x: 0, y: base - tallest)),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }
}

/// How far the clouds have drifted. Speed changes ease in, so they never jump.
private final class Wind {
    private var distance: Double = 0
    private var speed: Double = 6
    private var ceiling: Double = 120
    private var last: TimeInterval?

    /// Moves the clouds on and returns how far they have come.
    func blow(to now: TimeInterval, rate: Double) -> Double {
        // After the panel was closed, carry on from where the clouds were.
        let elapsed = min(max(0, now - (last ?? now)), 0.1)
        last = now
        let target = 6 + min(rate, 400) * 0.28
        speed += (target - speed) * min(1, elapsed * 1.6)
        distance += speed * elapsed
        return distance
    }

    /// The rate at the top of the curve, following the highest point smoothly.
    func scale(for highest: Double) -> Double {
        ceiling += (max(120, highest * 1.12) - ceiling) * 0.06
        return max(ceiling, highest)
    }
}

private struct Cloud {
    var start, depth: Double
    var y, width: CGFloat
    var opacity: Double

    static let all = [
        Cloud(start: 0.34, depth: 0.45, y: 22, width: 92, opacity: 0.7),
        Cloud(start: 0.62, depth: 1, y: 52, width: 150, opacity: 0.95),
        Cloud(start: 0.86, depth: 0.65, y: 30, width: 112, opacity: 0.85),
        Cloud(start: 0.12, depth: 0.8, y: 84, width: 128, opacity: 0.8),
    ]

    /// Drifts right and comes back in from the left.
    func x(after distance: Double) -> CGFloat {
        let span = PanelView.width + width * 2
        return (start * span + distance * depth).truncatingRemainder(dividingBy: span) - width
    }

    /// One shape, one unit wide: a flat base with four puffs on it.
    static let shape = Path { path in
        for (x, y, width, height) in [
            (0.50, 0.270, 0.92, 0.120), (0.22, 0.225, 0.30, 0.170), (0.41, 0.150, 0.34, 0.270), (0.62, 0.175, 0.30, 0.230), (0.80, 0.235, 0.26, 0.140),
        ] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            path.addEllipse(in: CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height))
        }
    }
}

/// Drawn once; only its position changes from frame to frame.
private struct CloudView: View {
    var width: CGFloat

    var body: some View {
        Cloud.shape.applying(CGAffineTransform(scaleX: width, y: width))
            .fill(.white)
            .frame(width: width, height: width * 0.36)
            .blur(radius: width * 0.028)
            .drawingGroup()
    }
}

private extension Path {
    /// A smooth curve through evenly spaced points that never overshoots them (monotone cubic).
    init(smoothThrough points: [CGPoint]) {
        self.init()
        guard points.count > 1 else { return }
        let slopes = zip(points, points.dropFirst()).map { ($1.y - $0.y) / ($1.x - $0.x) }
        let tangents = points.indices.map { index -> CGFloat in
            guard index > 0, index < slopes.count else { return slopes[min(index, slopes.count - 1)] }
            let (before, after) = (slopes[index - 1], slopes[index])
            return before * after <= 0 ? 0 : 2 * before * after / (before + after)
        }
        move(to: points[0])
        for index in slopes.indices {
            let (a, b) = (points[index], points[index + 1])
            let third = (b.x - a.x) / 3
            addCurve(to: b, control1: CGPoint(x: a.x + third, y: a.y + tangents[index] * third),
                     control2: CGPoint(x: b.x - third, y: b.y - tangents[index + 1] * third))
        }
    }
}
