import SwiftUI
import TokenSpeedCore

/// Every supported tool, always, with its surfaces and running tasks below it.
struct ToolList: View {
    let store: SpeedStore

    @Namespace private var highlight
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(store.snapshot.tools.enumerated()), id: \.element.id) { index, tool in
                ToolSection(tool: tool, isBlind: store.isBlind(to: tool.tool), isOpen: store.isOpen, hovered: $hovered, highlight: highlight)
                    .modifier(Entrance(index: index, isOpen: store.isOpen))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .onHover { if !$0 { withAnimation(Motion.glide) { hovered = nil } } }
        .animation(Motion.list, value: store.snapshot.structure)
    }
}

/// Sections settle into place one after another when the panel opens.
private struct Entrance: ViewModifier {
    var index: Int
    var isOpen: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isOpen ? 1 : 0)
            .blur(radius: isOpen || reduceMotion ? 0 : 4)
            .offset(y: isOpen || reduceMotion ? 0 : 10)
            .animation(isOpen ? Motion.list.delay(0.05 + Double(index) * Motion.stagger) : Motion.close, value: isOpen)
    }
}

private struct ToolSection: View {
    var tool: ToolSnapshot
    /// Nothing but its dot is known until the plugin is installed.
    var isBlind: Bool
    var isOpen: Bool
    @Binding var hovered: String?
    var highlight: Namespace.ID

    private var summary: String {
        guard tool.tool.isSupported else { return "暂不支持" }
        guard tool.isRunning else { return "未启动" }
        guard !isBlind else { return "装插件后显示任务" }
        let count = tool.tasks.count { $0.phase != .finished }
        return count == 0 ? "空闲" : "\(count) 个任务"
    }

    private var dotColor: Color {
        guard tool.tool.isSupported else { return Palette.hairline }
        return tool.isRunning ? Palette.running : Palette.stopped
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                StatusDot(color: dotColor, isPulsing: isOpen && tool.tasks.contains { $0.phase.isGenerating })
                Text(tool.tool.displayName)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(tool.isRunning ? Palette.ink : Palette.secondary)
                Spacer()
                Text(summary)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.tertiary)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .modifier(HoverHighlight(id: tool.tool.rawValue, hovered: $hovered, namespace: highlight))
            .accessibilityElement(children: .combine)

            if tool.isRunning {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(tool.surfaces.enumerated()), id: \.element.id) { index, surface in
                        SurfaceBranch(tool: tool.tool, surface: surface, isBlind: isBlind, isLast: index == tool.surfaces.count - 1, isOpen: isOpen, hovered: $hovered, highlight: highlight)
                    }
                }
                .padding(.bottom, 4)
                .transition(RowTransition())
            }
        }
    }
}

private struct SurfaceBranch: View {
    var tool: Tool
    var surface: SurfaceSnapshot
    var isBlind: Bool
    var isLast: Bool
    var isOpen: Bool
    @Binding var hovered: String?
    var highlight: Namespace.ID

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: surface.surface == .desktop ? "macwindow" : "terminal")
                    .font(.system(size: 10.5, weight: .medium))
                    .frame(width: 14)
                Text(surface.surface.displayName).font(.system(size: 12.5, weight: .medium))
                Spacer()
                if surface.tasks.isEmpty {
                    Text(!surface.isRunning ? "未启动" : isBlind ? "已启动" : "空闲").font(.system(size: 11)).foregroundStyle(Palette.tertiary)
                }
            }
            .foregroundStyle(surface.isRunning ? Palette.secondary : Palette.tertiary)
            .padding(.leading, 38)
            .padding(.trailing, 12)
            .frame(height: 26)
            .background(alignment: .leading) { TreeLine(x: 16, reach: 14, continues: !isLast).stroke(Palette.hairline, lineWidth: 1.2) }

            ForEach(Array(surface.tasks.enumerated()), id: \.element.id) { index, task in
                TaskRow(tool: tool, task: task, isOpen: isOpen, hovered: $hovered, highlight: highlight)
                    .background(alignment: .leading) {
                        ZStack {
                            if !isLast { TreeLine(x: 16, reach: 0, continues: true).stroke(Palette.hairline, lineWidth: 1.2) }
                            TreeLine(x: 45, reach: 10, continues: index < surface.tasks.count - 1).stroke(Palette.hairline, lineWidth: 1.2)
                        }
                    }
                    .transition(RowTransition())
            }
        }
    }
}

/// The line that ties a row to the one above it: down, then a rounded turn to the right.
private struct TreeLine: Shape {
    var x: CGFloat
    /// How far the turn goes to the right; 0 draws only the line passing by.
    var reach: CGFloat
    var continues: Bool

    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius: CGFloat = 6
        if continues {
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        if reach > 0 {
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.midY - radius))
            path.addQuadCurve(to: CGPoint(x: x + radius, y: rect.midY), control: CGPoint(x: x, y: rect.midY))
            path.addLine(to: CGPoint(x: x + reach, y: rect.midY))
        }
        return path
    }
}

private struct TaskRow: View {
    var tool: Tool
    var task: TaskSnapshot
    var isOpen: Bool
    @Binding var hovered: String?
    var highlight: Namespace.ID

    private var isCurrent: Bool { task.phase.isGenerating }

    var body: some View {
        HStack(spacing: 8) {
            PixelIndicator(phase: task.phase, color: task.indicatorColor, isAnimated: isOpen)
            Text(task.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(task.phase == .finished ? Palette.secondary : Palette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            if task.streams > 1 {
                Text("×\(task.streams)").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(Palette.tertiary)
            }
            Spacer(minLength: 4)
            TaskStatus(task: task, showsDetail: hovered == task.id, isOpen: isOpen)
                .layoutPriority(1)
            if let pace = task.pace, isCurrent {
                PaceLabel(pace: pace)
                    .layoutPriority(2)
                    .transition(.opacity)
            }
            RateBadge(reading: task.reading, isCurrent: isCurrent)
                .layoutPriority(2)
        }
        .padding(.leading, 58)
        .padding(.trailing, 8)
        .frame(height: 30)
        .animation(Motion.fade, value: task.pace == nil)
        .modifier(HoverHighlight(id: task.id, hovered: $hovered, namespace: highlight, inset: 52))
        .accessibilityElement(children: .combine)
    }
}

/// What the task is doing and for how long; the model's name while the pointer is on the row.
private struct TaskStatus: View {
    var task: TaskSnapshot
    var showsDetail: Bool
    var isOpen: Bool

    private var label: String? {
        switch task.phase {
        case .waiting: "生成中"
        case .thinking: "思考中"
        case .writing: nil
        case .tool: "运行工具"
        case .attention: "等你确认"
        case .finished: "完成"
        }
    }

    var body: some View {
        Group {
            if showsDetail, let model = task.model {
                Text(model).foregroundStyle(Palette.secondary).frame(maxWidth: 130, alignment: .trailing).lineLimit(1)
            } else if let label {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let seconds = Int(timeline.date.timeIntervalSince1970 - task.phaseSince)
                    let text = task.phase == .finished || seconds < 2 ? label : "\(label) \(Self.duration(seconds))"
                    switch task.phase {
                    case .waiting, .thinking: ShimmerText(text: text, isAnimated: isOpen)
                    case .attention: Text(text).foregroundStyle(SpeedTier.medium.textColor)
                    default: Text(text).foregroundStyle(Palette.tertiary)
                    }
                }
            }
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .fixedSize()
        .transition(.opacity)
        .animation(Motion.fade, value: showsDetail)
    }

    static func duration(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds)s" : "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}

/// One highlight shared by all rows: it glides to the row under the pointer.
private struct HoverHighlight: ViewModifier {
    var id: String
    @Binding var hovered: String?
    var namespace: Namespace.ID
    var inset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .background {
                if hovered == id {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Palette.highlight)
                        .matchedGeometryEffect(id: "highlight", in: namespace)
                        .padding(.leading, inset)
                }
            }
            .contentShape(.rect)
            .onHover { inside in
                if inside { withAnimation(Motion.glide) { hovered = id } }
            }
    }
}
