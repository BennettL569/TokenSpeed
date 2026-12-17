import SwiftUI
import TokenSpeedCore

/// The total speed, and one little indicator for each running task in the colour of its speed.
struct FloatingBar: View {
    private static let mostTasks = 6

    let store: SpeedStore

    private var rate: Int { Int(store.snapshot.totalRate.rounded()) }
    private var tasks: [TaskSnapshot] { store.snapshot.tasks.filter { $0.phase != .finished } }
    private var isWorking: Bool { store.snapshot.generatingCount > 0 }
    private var tier: SpeedTier? { rate > 0 ? SpeedTier(rate: Double(rate)) : nil }

    var body: some View {
        HStack(spacing: 9) {
            StatusDot(color: tier?.color ?? (tasks.isEmpty ? Palette.tertiary : Palette.sky), isPulsing: isWorking, size: 7)
            if tasks.isEmpty {
                Text("空闲").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.secondary)
            } else {
                HStack(alignment: .lastTextBaseline, spacing: 3) {
                    RollingNumber(value: rate, size: 19).foregroundStyle(tier?.textColor ?? Palette.secondary)
                    Text("toks/s").font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(Palette.secondary)
                }
                HStack(spacing: 5) {
                    ForEach(tasks.prefix(Self.mostTasks)) { task in
                        PixelIndicator(phase: task.phase, color: task.indicatorColor, isAnimated: store.showsFloatingBar)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                    if tasks.count > Self.mostTasks {
                        Text(verbatim: "+\(tasks.count - Self.mostTasks)").font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(Palette.tertiary)
                    }
                }
            }
        }
        .fixedSize()
        .padding(.leading, 14)
        .padding(.trailing, 13)
        .frame(height: 34)
        .background {
            Capsule().fill(LinearGradient(colors: [Palette.ground, Palette.skyMiddle], startPoint: .top, endPoint: .bottom))
                .shadow(color: Color(hex: 0x1C3A57).opacity(0.22), radius: 9, y: 4)
                .shadow(color: Color(hex: 0x1C3A57).opacity(0.16), radius: 1, y: 0.5)
        }
        .overlay { Capsule().strokeBorder(.white.opacity(0.85)) }
        .opacity(tasks.isEmpty ? 0.8 : 1)
        .contentShape(.capsule)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.list, value: tasks.map(\.id))
        .animation(Motion.fade, value: tier)
        .environment(\.colorScheme, .light)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tasks.isEmpty ? "TokenSpeed，空闲" : "TokenSpeed，每秒 \(rate) 个 token，\(tasks.count) 个任务")
    }
}
